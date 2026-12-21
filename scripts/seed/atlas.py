"""Build local WGS84 campus maps from OSM XML using read-only PostGIS."""
from pathlib import Path
import xml.etree.ElementTree as ET
import json, subprocess
from collections import Counter

for key,source,sites in [
 ('main','main',{'2411142':'北校区 · 军工路516号','2410532':'南校区 · 军工路334号'}),
 ('basic','basic',{'1570079633':'基础学院 · 军工路1100号'}),
 ('fuxing','2',{'789786817':'复兴路校区 · 复兴中路1195号'})]:
 root=ET.parse('/tmp/d8-'+source+'.osm').getroot()
 nodes={n.get('id'):[float(n.get('lon')),float(n.get('lat'))] for n in root.findall('node')}
 ways={w.get('id'):[nodes[n.get('ref')] for n in w.findall('nd')] for w in root.findall('way')}
 rows=[]
 def add(kind,coords,name,ident,typ='Polygon'):
    rows.append(dict(kind=kind,name=name,osm=ident,g=dict(type=typ,coordinates=[coords] if typ=='Polygon' else coords)))
 for ident,label in sites.items():
    if ident in ways:
        ring=ways[ident]
    else:
        parts=[ways[m.get('ref')] for m in root.find(f"relation[@id='{ident}']").findall("member[@role='outer']")]
        ring=parts.pop().copy()
        while parts:
            for i,p in enumerate(parts):
                if ring[-1] in (p[0],p[-1]):
                    ring.extend((p if p[0]==ring[-1] else p[::-1])[1:])
                    parts.pop(i)
                    break
            else: raise ValueError(ident)
    assert ring[0]==ring[-1]
    osm=('way/' if ident in ways else 'relation/')+ident
    if key=='main':
        ring=json.loads(Path(__file__).with_name('main-boundaries.json').read_text())[osm]['coordinates'][0]
    add('campus',ring,label,osm)
 for e in root:
    t={a.get('k'):a.get('v') for a in e.findall('tag')}
    ident=e.get('id')
    name=t.get('name')
    if e.tag=='node' and (t.get('barrier')=='gate' or t.get('entrance')):
        add('gate',nodes[ident],name,'node/'+ident,'Point')
    if e.tag!='way': continue
    p=ways[ident]
    if len(p)<2: continue
    if 'highway' in t:
        add('path' if t['highway'] in ('steps','footway','path','cycleway') else 'road',p,name,'way/'+ident,'LineString')
    elif len(p)>=4 and p[0]==p[-1]:
        if 'building' in t: k='housing' if t['building'] in ('dormitory','residential','apartments') or '宿舍' in (name or '') else 'building'
        elif t.get('natural')=='water' or 'water' in t: k='water'
        elif t.get('leisure') in ('pitch','track','stadium'): k='sport'
        elif t.get('landuse') in ('grass','forest','meadow') or t.get('natural') in ('wood','grassland') or t.get('leisure') in ('park','garden'): k='green'
        else: continue
        add(k,p,name,'way/'+ident)
 sql="""BEGIN READ ONLY;
 WITH src AS MATERIALIZED (SELECT v-'g' props,ST_GeomFromGeoJSON(v->'g') g FROM jsonb_array_elements('"""+json.dumps(rows,ensure_ascii=False).replace("'","''")+"""'::jsonb) v),
 a AS (SELECT ST_Union(g) area FROM src WHERE props->>'kind'='campus'),
 clipped AS (SELECT props,g,area FROM src,a WHERE ST_IsValid(g) AND g && ST_Expand(area,0.0012))
 SELECT json_agg(json_build_object('type','Feature','properties',props||jsonb_build_object('inside',ST_Intersects(area,g)),'geometry',ST_AsGeoJSON(g)::json)) FROM clipped;
 COMMIT;"""
 out=subprocess.run(['docker','compose','exec','-T','db','psql','-XqAt','-v','ON_ERROR_STOP=1','-U','postgres','-d','campus_ops_db'],input=sql,text=True,capture_output=True,check=True)
 features=json.loads(out.stdout)
 stats=Counter(f['properties']['kind'] for f in features if f['properties']['inside'])
 print(key,stats)
 assert stats['campus']==len(sites)
 Path('frontend/public/usst-'+key+'.geojson').write_text(json.dumps(dict(type='FeatureCollection',attribution='© OpenStreetMap contributors, ODbL 1.0 https://www.openstreetmap.org/copyright',features=features),ensure_ascii=False,separators=(',',':')))


# Keep the workbench preview in sync after rebuilding all three map files.
subprocess.run(['python3', str(Path(__file__).with_name('preview.py'))], check=True)
