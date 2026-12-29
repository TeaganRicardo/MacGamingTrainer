import argparse, json, signal, sys, time
p=argparse.ArgumentParser(); p.add_argument('--game', required=True); args=p.parse_args()
game=args.game
if game == 'timeout':
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
greeted = False
host_version = 6
module_version = 1
for raw in sys.stdin:
    req=json.loads(raw)
    rid=req.get('id','')
    cmd=req.get('command','')
    if cmd == 'hello':
        assert req['params'] == {} and not greeted
        greeted = True
        if game == 'hello-exit':
            sys.exit(7)
        if game == 'hello-malformed':
            print('not-json', flush=True)
            continue
        if game == 'hello-timeout':
            time.sleep(12)
            continue
        greeting = {'backendVersion':'1.0', 'hostProtocolVersion':6,
                    'game':{'id':game, 'displayName':'Legacy peer'}, 'futureField':{'ignored':True}}
        if game in {'range-v7', 'range-missing-cap'}:
            host_version = 7
            greeting['hostProtocolVersion'] = 7
            greeting['hostProtocolRange'] = {'minimum': 6, 'maximum': 7}
            greeting['capabilities'] = ['file_channel_v1', 'lifecycle_events_v1', 'future_cap_v99']
        elif game == 'range-legacy-v6':
            pass
        elif game == 'range-disjoint':
            greeting['hostProtocolRange'] = {'minimum': 5, 'maximum': 6}
        elif game == 'range-nonmaximal':
            greeting['hostProtocolRange'] = {'minimum': 6, 'maximum': 7}
        elif game == 'range-inverted':
            greeting['hostProtocolRange'] = {'minimum': 7, 'maximum': 6}
        elif game == 'range-null':
            greeting['hostProtocolRange'] = None
        elif game == 'range-fraction-min':
            host_version = 7
            greeting['hostProtocolVersion'] = 7
            greeting['hostProtocolRange'] = {'minimum': 6, 'maximum': 7}
        elif game == 'range-exponent-max':
            host_version = 7
            greeting['hostProtocolVersion'] = 7
            greeting['hostProtocolRange'] = {'minimum': 6, 'maximum': 7}
        elif game in {'module-v2-range-v7', 'module-v2-drift'}:
            host_version = 7
            module_version = 2
            greeting['hostProtocolVersion'] = 7
            greeting['hostProtocolRange'] = {'minimum': 6, 'maximum': 7}
        elif game == 'module-zero':
            module_version = 0
            greeting['hostProtocolRange'] = {'minimum': 6, 'maximum': 6}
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
        elif game == 'hello-refused':
            print(json.dumps({'type':'result', 'id':rid, 'protocolVersion':6, 'moduleProtocolVersion':1,
                              'gameID':game, 'ok':False,
                              'error':{'code':'refused','presentation':'refused'}}), flush=True)
            continue
        reply = json.dumps({'type':'result', 'id':rid, 'protocolVersion':99 if game == 'hello-envelope-mismatch' else host_version,
                            'moduleProtocolVersion':module_version, 'gameID':game, 'ok':True, 'result':greeting})
        # Generate malformed spellings as raw text, not Python values: Python
        # would round the same near-integers before JSON serialization.
        version_vectors = {
            'hello-fraction-host-envelope': ('"protocolVersion": 6', '"protocolVersion": 6.0000000000000001'),
            'hello-fraction-module-envelope': ('"moduleProtocolVersion": 1', '"moduleProtocolVersion": 1.0000000000000001'),
            'hello-fraction-host-body': ('"hostProtocolVersion": 6', '"hostProtocolVersion": 6.0000000000000001'),
            'hello-decimal-host-envelope': ('"protocolVersion": 6', '"protocolVersion": 6.0'),
            'hello-exponent-module-envelope': ('"moduleProtocolVersion": 1', '"moduleProtocolVersion": 1e0'),
            'hello-exponent-host-body': ('"hostProtocolVersion": 6', '"hostProtocolVersion": 6e0'),
            'hello-duplicate-body-version': ('"hostProtocolVersion": 6', '"hostProtocolVersion": 5, "hostProtocolVersion": 6'),
            'hello-duplicate-envelope-version': ('"protocolVersion": 6', '"protocolVersion": 5, "protocolVersion": 6'),
            'range-fraction-min': ('"minimum": 6', '"minimum": 6.0'),
            'range-exponent-max': ('"maximum": 7', '"maximum": 7e0'),
        }
        if game in version_vectors:
            before, after = version_vectors[game]
            assert reply.count(before) == 1
            reply = reply.replace(before, after)
        print(reply, flush=True)
        continue
    assert greeted, 'business command preceded hello'
    assert game not in {'hello-empty','hello-invalid-version','hello-body-mismatch','hello-wrong-module',
                        'hello-null-game','hello-blank-version','hello-refused','hello-envelope-mismatch',
                        'hello-fraction-host-envelope','hello-fraction-module-envelope','hello-fraction-host-body',
                        'hello-decimal-host-envelope','hello-exponent-module-envelope','hello-exponent-host-body',
                        'hello-duplicate-body-version','hello-duplicate-envelope-version','hello-timeout',
                        'range-disjoint','range-nonmaximal','range-inverted','range-null','range-missing-cap',
                        'range-fraction-min','range-exponent-max','module-zero'}, 'sent command after rejected hello'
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
        assert cmd == ('fixture_observe' if game.startswith('offline-diagnostics-passive') else 'diagnostics')
        check = {'id':'profile_store', 'name':'profile.label', 'ok':False,
                 'status':'unknown', 'detail':'profile.detail', 'detailArguments':['2']}
        if game.endswith('legacy'):
            check.pop('id')
        report = {'checks':[check], 'passed':0, 'total':1, 'opaque':{'exact':9007199254740993, 'kept':None}}
        if game.endswith('nested'):
            report['diagnostics'] = {'checks': []}  # Pack-owned data, not a second envelope
        result = report if game.endswith('flat') else {'connected':False, 'diagnostics':report}
        print(json.dumps({'type':'result', 'id':rid, 'protocolVersion':6, 'moduleProtocolVersion':1,
                          'gameID':game, 'ok':True, 'result':result}), flush=True)
        continue
    def reply(reply_id):
        reply_module = 3 if game == 'module-v2-drift' else module_version
        print(json.dumps({
            'type':'result', 'id':reply_id, 'protocolVersion':99 if game == 'mismatch' else host_version,
            'moduleProtocolVersion':reply_module, 'gameID':game, 'ok':True,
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
