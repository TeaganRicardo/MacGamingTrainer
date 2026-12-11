"""Remove only the generic hostile mob hit impulse, not native bump effects."""

from crashlink.core import tIndex

HERO_ON_DAMAGE = 2017
_HIT_CALL = 835
_HIT_BYPASSES = (670, 673, 676, 679, 682, 685, 691, 782, 785, 788, 791)


def install_hit_knockback_guard(code, encode, enabled_global):
    function = code.fn(HERO_ON_DAMAGE)
    hit = function.ops[_HIT_CALL]
    offsets = (function.ops[index].df['offset'] for index in _HIT_BYPASSES)
    if (
        len(function.ops) != 840
        or hit.op != 'Call4'
        or {key: item.value for key, item in hit.df.items()}
        != {'dst': 2, 'fun': 2046, 'arg0': 0, 'arg1': 53, 'arg2': 56, 'arg3': 44}
        or any(index + 1 + offset.value != 836 for index, offset in zip(_HIT_BYPASSES, offsets))
    ):
        raise ValueError('The native Dead Cells ordinary-hit bump site was not found.')

    # Use the actual attack source, not a projectile or environmental carrier.
    # A checked HashLink cast throws on a normal Mob that isn't a Boss.
    enabled, source, mob_class, boss_class, source_team, hero_team = range(len(function.regs), len(function.regs) + 6)
    function.regs.extend(tIndex(kind) for kind in (7, 171, 966, 889, 401, 401))
    steps = [
        ('GetGlobal', {'dst': enabled, 'global': enabled_global}),
        ('JFalse', {'cond': enabled}),
        ('Field', {'dst': source, 'obj': 1, 'field': 7}),  # AttackData.source
        ('GetGlobal', {'dst': mob_class, 'global': 397}),  # en.$Mob
        ('Call2', {'dst': enabled, 'fun': 6007, 'arg0': source, 'arg1': mob_class}),
        ('JFalse', {'cond': enabled}),
        ('GetGlobal', {'dst': boss_class, 'global': 341}),  # en.mob.$Boss
        ('Call2', {'dst': enabled, 'fun': 6007, 'arg0': source, 'arg1': boss_class}),
        ('JTrue', {'cond': enabled}),
        ('Field', {'dst': enabled, 'obj': source, 'field': 99}),  # Entity.isObstructingTrap
        ('JTrue', {'cond': enabled}),
        ('Field', {'dst': source_team, 'obj': source, 'field': 108}),  # Entity._team
        ('GetThis', {'dst': hero_team, 'field': 108}),
        ('JEq', {'a': source_team, 'b': hero_team}),
        ('Float', {'dst': 53, 'ptr': 1}),  # Existing impulse X register, 0.0
        ('Float', {'dst': 56, 'ptr': 1}),  # Existing impulse Y register, 0.0
    ]
    guard = [
        encode(op, {**args, 'offset': len(steps) - index - 1} if op.startswith('J') else args)
        for index, (op, args) in enumerate(steps)
    ]
    # Keep the native Hero.bump call, including removal of affect 74. Both
    # Hero.bump.recoilX and Entity.bump.bdx/bdy add to existing motion.
    for index in _HIT_BYPASSES:
        function.ops[index].df['offset'].value += len(guard)
    function.ops[_HIT_CALL:_HIT_CALL] = guard
    function.debuginfo.value[_HIT_CALL:_HIT_CALL] = [function.debuginfo.value[_HIT_CALL]] * len(guard)
    # HashLink debug variable assignments after the insertion shift along
    # with their corresponding stock instructions.
    for _name, position in function.assigns:
        if position.value > _HIT_CALL:
            position.value += len(guard)
    function.nops.value = len(function.ops)
    function.nregs.value = len(function.regs)
