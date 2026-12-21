import argparse, json, signal, sys, time
p=argparse.ArgumentParser(); p.add_argument('--game', required=True); args=p.parse_args()
game=args.game
if game == 'timeout':
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
for raw in sys.stdin:
    req=json.loads(raw)
    rid=req.get('id','')
    cmd=req.get('command','')
    if game == 'timeout':
        time.sleep(5)
        continue
    if game == 'malformed':
        print('not-json-at-all', flush=True)
        time.sleep(1)
        continue
    if game == 'huge':
        sys.stdout.write('x' * 10000)
        sys.stdout.flush()
        time.sleep(1)
        continue
    if game == 'exit':
        sys.exit(7)
    if game.startswith('mixed-profile-'):
        assert cmd == 'load_profile'
        shortcuts = {'layoutVersion': 1, 'future': [18446744073709551615, None, -0.0]}
        result = {'profiles': [{'id': '', 'name': 'Legacy empty ID', 'updatedAt': ''},
                               {'id': 'fixture', 'name': 'Fixture', 'updatedAt': 'now'}],
                  'shortcuts': shortcuts, 'connected': True, 'opaque': {'value': 9007199254740993}}
        if game.endswith('legacy'):
            result['shortcuts'] = 'older uninterpreted shortcut value'
        print(json.dumps({'type':'result', 'id':rid, 'protocolVersion':6, 'moduleProtocolVersion':1,
                          'gameID':game, 'ok':True, 'targetScope':{'kind':'process','pid':42},
                          'result':result}), flush=True)
        continue
    if game.startswith('offline-diagnostics-'):
        assert cmd == 'diagnostics'
        check = {'id':'profile_store', 'name':'profile.label', 'ok':False,
                 'status':'unknown', 'detail':'profile.detail', 'detailArguments':['2']}
        if game.endswith('legacy'):
            check.pop('id')
        report = {'checks':[check], 'passed':0, 'total':1, 'opaque':{'exact':9007199254740993, 'kept':None}}
        result = report if game.endswith('flat') else {'connected':False, 'diagnostics':report}
        print(json.dumps({'type':'result', 'id':rid, 'protocolVersion':6, 'moduleProtocolVersion':1,
                          'gameID':game, 'ok':True, 'result':result}), flush=True)
        continue
    if game.startswith('hello-'):
        assert cmd == 'hello' and req['params'] == {}
        greeting = {'backendVersion':'1.0', 'hostProtocolVersion':6,
                    'game':{'id':game, 'displayName':'Legacy peer'}, 'futureField':{'ignored':True}}
        if game == 'hello-empty':
            greeting = {}
        elif game == 'hello-invalid-version':
            greeting['hostProtocolVersion'] = '6'
        elif game == 'hello-body-mismatch':
            greeting['hostProtocolVersion'] = 7
        elif game == 'hello-wrong-module':
            greeting['game']['id'] = 'other'
        elif game == 'hello-null-game':
            greeting['game'] = None
        elif game == 'hello-blank-version':
            greeting['backendVersion'] = ''
        print(json.dumps({'type':'result', 'id':rid, 'protocolVersion':6, 'moduleProtocolVersion':1,
                          'gameID':game, 'ok':True, 'result':greeting}), flush=True)
        continue
    def reply(reply_id):
        print(json.dumps({
            'type':'result', 'id':reply_id, 'protocolVersion':99 if game == 'mismatch' else 6,
            'moduleProtocolVersion':1, 'gameID':game, 'ok':True,
            'result':{'command':cmd}
        }), flush=True)
    if game == 'wrong_then_right':
        reply('wrong-id')
        time.sleep(0.05)
        reply(rid)
        continue
    if cmd == 'hold':
        time.sleep(0.20)
    elif cmd == 'first':
        time.sleep(0.05)
    reply(rid)
