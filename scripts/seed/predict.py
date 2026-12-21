"""Run the existing D7 model on the D8 region, without changing rules."""
import json, os, requests, time
from pathlib import Path
import subprocess
session=requests.Session()
session.trust_env=False
cookies=json.loads(Path(f'/run/user/{os.getuid()}/wisdom-campus-d8.session').read_text())
session.cookies.update(cookies)
base='http://127.0.0.1:8080/api/fault-predictions/runs'
area=int(subprocess.check_output(['docker','compose','exec','-T','db','psql','-U','postgres','-d','campus_ops_db','-Atc',"select id from app.regions where region_code='D8_USST'"]))
for kind in ('FACILITY_RISK','REGION_FORECAST'):
    r=session.post(base,headers={'X-XSRF-TOKEN':cookies['XSRF-TOKEN'],'Idempotency-Key':f'd8-{kind}-{area}-history80'},
        json=dict(runType=kind,scopeType='REGION',regionId=area,simulation=False),timeout=20,allow_redirects=False)
    r.raise_for_status()
    run=r.json()['data']['id']
    for _ in range(24):
        res=session.get(base+'/'+str(run),timeout=5,allow_redirects=False)
        res.raise_for_status()
        data=res.json()['data']
        if data['status'] not in ('QUEUED','RUNNING'): break
        time.sleep(1)
    print(kind,run,data['status'],data.get('snapshotCount'))
