"""Authorize the local seed process via a temporary private session."""
import getpass
import os
import pathlib
import requests
import tempfile

base = 'http://127.0.0.1:8080/api/auth/'
session = requests.Session()
session.trust_env = False
session.get(base+'csrf',timeout=5,allow_redirects=False).raise_for_status()
response = session.post(base+'login',json={'username':'campus-admin','password':getpass.getpass('本地业务管理员密码（输入不回显）: ')},
    headers={'X-XSRF-TOKEN':session.cookies['XSRF-TOKEN']},timeout=10,allow_redirects=False)
if response.status_code != 200 or response.json().get('roleCode') != 'BUSINESS_ADMIN':
    raise SystemExit('登录未通过，请核对本机服务及账号。')
session.get(base+'csrf',timeout=5,allow_redirects=False).raise_for_status()
directory = pathlib.Path('/run/user') / str(os.getuid())
if not directory.is_dir() or directory.stat().st_uid != os.getuid():
    raise SystemExit('缺少用户运行时目录')
import json
with tempfile.NamedTemporaryFile(mode='w',dir=directory,delete=False) as output:
    json.dump(session.cookies.get_dict(),output)
os.replace(output.name,directory/'wisdom-campus-d8.session')
print('本地业务管理员会话已就绪。')
