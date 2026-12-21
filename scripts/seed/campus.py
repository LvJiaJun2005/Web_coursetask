"""Run from project root with the OSM map XML path as argument."""
import json, subprocess, sys
import xml.etree.ElementTree as ET
from pathlib import Path

root = ET.parse(sys.argv[1]).getroot()
nodes = {n.get('id'): [float(n.get('lon')), float(n.get('lat'))] for n in root.findall('node')}
ways = {w.get('id'): [nodes[n.get('ref')] for n in w.findall('nd')] for w in root.findall('way')}
relation = root.find("relation[@id='2411142']")
parts = [ways[m.get('ref')] for m in relation.findall('member')]
ring = parts.pop()
while parts:
    for i, part in enumerate(parts):
        if ring[-1] in (part[0], part[-1]):
            ring.extend((part if ring[-1] == part[0] else part[::-1])[1:])
            parts.pop(i)
            break
    else:
        raise ValueError('Disconnected boundary')
assert ring[0] == ring[-1]
rows = []
for e in root:
    tags = {t.get('k'):t.get('v') for t in e.findall('tag')}
    ident = e.get('id')
    if e.tag == 'node' and (tags.get('barrier') == 'gate' or tags.get('entrance') or tags.get('highway') == 'gate'):
        kind, geom, coords = 'entrance','Point',nodes[ident]
    elif e.tag == 'way' and 'building' in tags and ways[ident][0] == ways[ident][-1]:
        kind, geom, coords = 'building','Polygon',[ways[ident]]
    elif e.tag == 'way' and 'highway' in tags:
        kind, geom, coords = 'road','LineString',ways[ident]
    else:
        continue
    rows.append(dict(kind=kind,osm=e.tag+'/'+ident,name=tags.get('name'),usage=tags.get('building:use',tags.get('building')),g=dict(type=geom,coordinates=coords)))
boundary = dict(type='Polygon',coordinates=[ring])
def literal(obj):
    return "'" + json.dumps(obj,ensure_ascii=False).replace("'","''") + "'"
sql = f"""BEGIN READ ONLY;
WITH b AS (SELECT ST_GeomFromGeoJSON({literal(boundary)}::jsonb) AS area),
raw AS (SELECT v-'g' AS props,ST_GeomFromGeoJSON(v->'g') AS shape FROM jsonb_array_elements({literal(rows)}::jsonb) v),
features AS (
 SELECT jsonb_build_object('kind','boundary','osm','relation/2411142','name','上海理工大学') props,area AS shape FROM b WHERE ST_IsValid(area)
 UNION ALL SELECT props,ST_Intersection(shape,area) FROM raw,b
 WHERE ST_IsValid(shape) AND ST_Intersects(shape,area) AND ST_Dimension(ST_Intersection(shape,area))=ST_Dimension(shape))
SELECT jsonb_agg(jsonb_build_object('type','Feature','properties',props,'geometry',ST_AsGeoJSON(shape)::jsonb) ORDER BY props->>'osm') FROM features;
COMMIT;"""
result = subprocess.run(['docker','compose','exec','-T','db','psql','-XqAt','-v','ON_ERROR_STOP=1','-U','postgres','-d','campus_ops_db'],input=sql,text=True,capture_output=True,check=True)
features = json.loads(result.stdout)
from collections import Counter
counts = Counter(f['properties']['kind'] for f in features)
print(counts)
assert counts['boundary'] == 1 and counts['building'] and counts['road']
out = Path('frontend/public/usst.geojson')
out.parent.mkdir(exist_ok=True)
out.write_text(json.dumps(dict(type='FeatureCollection',attribution='© OpenStreetMap contributors, ODbL 1.0 https://www.openstreetmap.org/copyright',features=features),ensure_ascii=False),encoding='utf8')
