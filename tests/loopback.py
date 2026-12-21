import tempfile,time,subprocess,runpy,contextlib,pathlib,sys,socket
base=pathlib.Path(__file__).resolve().parents[1]
m=runpy.run_path(str(base/'bin/omarchy-dialer'))
with tempfile.TemporaryDirectory() as d, contextlib.ExitStack() as stack:
 clients=[]
 for i in range(2):
  root=pathlib.Path(d)/str(i)
  root.mkdir()
  codec_order = ';audio_codecs=PCMU/8000/1,PCMA/8000/1' if i == 0 else ''
  (root/'accounts').write_text(f'<sip:test{i}@127.0.0.1>;regint=0{codec_order}\n')
  (root/'config').write_text(f"""net_interface 127.0.0.1
sip_listen 127.0.0.1:{35160+i}
module_path /usr/lib/baresip/modules
module g711.so
module account.so
module menu.so
module ctrl_tcp.so
ctrl_tcp_listen 127.0.0.1:{35440+i}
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
 # Verify the configured priority in the actual outgoing SDP offer. G.711
 # uses static RTP payload types 0 (PCMU) and 8 (PCMA).
 with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as peer:
  peer.bind(('127.0.0.1', 0))
  peer.settimeout(3)
  target = f'sip:offer@127.0.0.1:{peer.getsockname()[1]}'
  assert a.send_command('dial', target)['ok']
  invite, _ = peer.recvfrom(65535)
  assert invite.startswith(b'INVITE ')
  media = next(line for line in invite.splitlines() if line.startswith(b'm=audio '))
  assert media.split()[3:5] == [b'0', b'8'], media
