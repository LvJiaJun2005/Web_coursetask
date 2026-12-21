"""Generate the dashboard overview from the same boundaries and buildings as Leaflet."""
import json
from pathlib import Path

base = Path(__file__).resolve().parents[2] / 'frontend'
public = base / 'public'
palette = dict(campus='#c0ebce', green='#90ce97', water='#88cef1', road='#ffc46d',
               path='#fff', building='#fda975', housing='#a698d2', sport='#58bca8', reference='#f4ab79')


def project(x, y):
    return f'{(x-121.54)*80000:.1f},{(31.30-y)*94000:.1f}'


features = json.loads((public / 'usst-main.geojson').read_text())['features']
features.extend(json.loads((base / 'src/views/campusReference.json').read_text()))
paths = ['<svg xmlns="http://www.w3.org/2000/svg" viewBox="220 425 1100 360" preserveAspectRatio="xMidYMid slice">',
         '<title>军工路南北校区及周边 · © OpenStreetMap contributors · ODbL</title>',
         '<rect x="-500" y="-500" width="3000" height="2500" fill="#d6edda"/>']
for kind, color in palette.items():
    if kind == 'campus':
        continue
    for feature in features:
        if feature['properties']['kind'] != kind:
            continue
        geometry = feature['geometry']
        line = geometry['type'] == 'LineString'
        coords = geometry['coordinates'] if line else geometry['coordinates'][0]
        vertices = ' '.join(project(*xy) for xy in coords)
        if line:
            paths.append(f'<polyline points="{vertices}" fill="none" stroke="{color}" stroke-width="{5 if kind=="road" else 2}" stroke-linejoin="round"/>')
        else:
            paths.append(f'<polygon points="{vertices}" fill="{color}" stroke="white" stroke-width="1.6"/>')
(public / 'campus-preview.svg').write_text(''.join(paths)+'</svg>', encoding='utf8')
