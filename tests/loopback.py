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
module ctrl_tcp.so
ctrl_tcp_listen 127.0.0.1:{35440+i}
module g711.so
module aubridge.so
audio_source aubridge,test
audio_player aubridge,test
audio_alert aubridge,test
""")
  p=subprocess.Popen(['baresip','-f',str(root)],stdout=subprocess.DEVNULL)
  stack.callback(p.wait)
  stack.callback(p.kill)
  clients.append(m['BaresipClient'](port=35440+i))
  time.sleep(.4)
  assert p.poll() is None and clients[i].send_command('reginfo')['ok']
 a,b=clients
 for accept in [False,True]:
  print(a.send_command('dial','sip:test1@127.0.0.1:35161'))
  time.sleep(.3)
  if accept:
   print(b.send_command('accept'))
   time.sleep(.3)
  print(a.send_command('listcalls'))
  assert ("ESTABLISHED" if accept else "RINGING") in a.send_command("listcalls")["data"]
  if 'fixed' in sys.argv:
   f=m['cmd_hangup']
   f.__globals__.update(BaresipClient=lambda:a,CALL_STATE_FILE=d+'/state')
   assert f(None)==0
  else: print(a.send_command('hangup'))
  time.sleep(.3)
  for c in clients:
   r=c.send_command('listcalls')
   print(r)
   assert 'Active calls (0)' in r['data']
