"""Generate a deterministic preview without touching application tables."""
import json
from pathlib import Path
import subprocess

data = Path('frontend/public/usst.geojson').read_text(encoding='utf8')
query = """BEGIN READ ONLY;
WITH src AS (SELECT f->'properties'->>'kind' kind, f->'properties'->>'name' label,
 f->'properties'->>'osm' osm, ST_GeomFromGeoJSON(f->'geometry') g
 FROM jsonb_array_elements(('""" + data.replace("'","''") + """'::jsonb)->'features') f),
roads AS (SELECT osm, (ST_Dump(g)).geom line FROM src WHERE kind='road'),
points AS (SELECT osm,ST_LineInterpolatePoint(line,0.5) p FROM roads
 WHERE GeometryType(line)='LINESTRING' AND ST_Length(line::geography)>12),
placed AS (SELECT DISTINCT ON (p) p,points.osm,nearby.label FROM points
 CROSS JOIN LATERAL (SELECT label FROM src WHERE kind='building' AND label IS NOT NULL ORDER BY g <-> p,osm LIMIT 1) nearby
 WHERE ST_Contains((SELECT g FROM src WHERE kind='boundary'),p) ORDER BY p,points.osm)
SELECT json_agg(json_build_object('road',osm,'near',label,'longitude',ST_X(p),'latitude',ST_Y(p)) ORDER BY md5(osm),ST_X(p),ST_Y(p)) FROM placed;
COMMIT;"""
result = subprocess.run(['docker','compose','exec','-T','db','psql','-XqAt','-v','ON_ERROR_STOP=1','-U','postgres','-d','campus_ops_db'], input=query,text=True,capture_output=True,check=True)
points = json.loads(result.stdout)
categories = [('路灯',15),('路面',15),('消防设施',12),('排水口',12),('垃圾桶',10),('安防设施',10),('休闲座椅',10),('指示牌',10)]
items = []
for category,count in categories:
    for i in range(count):
        point = points[len(items)]
        items.append(dict(seedKey=f'USST-D8-{len(items)+1:03}', category=category,
                          name=f'{category} {i+1:02}',locationText=point['near']+'附近道路（模拟位置）',
                          source='OpenStreetMap 道路中点，模拟设施，未经实测',verified=False,**point))
assert len(items)==94
Path('scripts/seed/facilities.json').write_text(json.dumps(items,ensure_ascii=False,indent=2),encoding='utf8')
print(len(items))
