import runpy,subprocess,json,time,pathlib
from unittest.mock import patch
m=runpy.run_path(str(pathlib.Path(__file__).resolve().parents[1]/'bin/omarchy-dialer'))
targets=m['ring_targets']
s=targets('speaker')
h=targets('headset')
assert s and h and s!=h and targets('both')==s+h and targets('default')==['@DEFAULT_SINK@']
get=lambda what:json.loads(subprocess.check_output(['pactl','-f','json','list',what]))
sinks={x['index']:x['name'] for x in get('sinks')}
def active():
 return [x for x in get('sink-inputs') if x['properties'].get('application.name')=='Omarchy Ringer']
r=m['IncomingRinger']()
for end in ['CALL_ESTABLISHED','CALL_CLOSED']:
 with patch.dict(r.tick.__globals__,ring_settings=lambda:dict(mode='both',volume=0)):
  try:
   r.event(dict(type='CALL_INCOMING',id='dummy'))
   r.tick()
   time.sleep(.25)
   streams=active()
   print('streams:',len(streams),[sinks[x['sink']].split('.')[0] for x in streams])
   assert {sinks[x['sink']] for x in streams}==set(s+h)
   assert all(v['value']==0 for x in streams for v in x['volume'].values())
   r.event(dict(type=end,id='dummy'))
   time.sleep(.15)
   assert not active() and not r.pending
   print(end,'passed')
  finally:r.stop()
