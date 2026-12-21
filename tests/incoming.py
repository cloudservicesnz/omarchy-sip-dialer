import tempfile,time,subprocess,runpy,contextlib,pathlib,sys
base=pathlib.Path(__file__).resolve().parents[1]
m=runpy.run_path(str(base/'bin/omarchy-dialer'))
with tempfile.TemporaryDirectory() as d, contextlib.ExitStack() as stack:
 clients=[]
 for i in range(2):
  root=pathlib.Path(d)/str(i)
  root.mkdir()
  (root/'accounts').write_text(f'<sip:test{i}@127.0.0.1>;regint=0\n')
  (root/'config').write_text(f"""net_interface 127.0.0.1
sip_listen 127.0.0.1:{35160+i}
module_path /usr/lib/baresip/modules
module account.so
module menu.so
ring_aufile none
module ctrl_tcp.so
ctrl_tcp_listen 127.0.0.1:{35440+i}
module g711.so
module aubridge.so
audio_source aubridge,test
audio_player aubridge,test
audio_alert aubridge,test
""")
  p=subprocess.Popen(['baresip','-f',str(root)],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
  stack.callback(p.wait)
  stack.callback(p.kill)
  clients.append(m['BaresipClient'](port=35440+i))
  time.sleep(.4)
  assert p.poll() is None and clients[i].send_command('reginfo')['ok']
 import os,json
 a,b=clients
 home=pathlib.Path(d)
 cfg=home/'.config/omarchy'
 cfg.mkdir(parents=True)
 (cfg/'sip_ringer.json').write_text('{"mode":"both","volume":0}')
 notify=home/'omarchy-notification-send'
 notify.write_text('#!/bin/sh\nexit 0\n')
 notify.chmod(0o700)
 src=(base/'bin/omarchy-dialer').read_text().replace('DEFAULT_PORT = 4444','DEFAULT_PORT = 35441')
 (home/'monitor.py').write_text(src)
 monitor=subprocess.Popen([sys.executable,str(home/'monitor.py'),'monitor'],env=dict(os.environ,HOME=d,PATH=d+':'+os.environ['PATH']))
 stack.callback(monitor.wait)
 stack.callback(monitor.kill)
 time.sleep(.4)
 def count():
  streams=json.loads(subprocess.check_output(['pactl','-f','json','list','sink-inputs']))
  return sum(x['properties'].get('application.name')=='Omarchy Ringer' for x in streams)
 assert count()==0 and monitor.poll() is None
 for answer in (True,False):
  assert a.send_command('dial','sip:test1@127.0.0.1:35161')['ok']
  time.sleep(.45)
  assert count()==2,count()
  if answer:
   assert b.send_command('accept')['ok']
   time.sleep(.3)
   assert count()==0
  assert a.send_command('hangup')['ok']
  time.sleep(.5)
  assert count()==0
  assert monitor.poll() is None
  print('Passed:', 'answered' if answer else 'caller cancelled')
