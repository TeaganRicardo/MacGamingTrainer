"""Amplify only native admitted, uncapped Hero damage to ordinary enemies."""

from crashlink.core import tIndex

ENTITY_APPLY_ATTACK = 852
_UNCAPPED = 200


def install_one_hit_guard(code, encode, enabled_global):
    function = code.fn(ENTITY_APPLY_ATTACK)
    ops = function.ops
    if (
        len(ops) != 227
        or code.full_func_name(function) != 'Entity.applyAttackResult'
        or ops[180].df['fun'].value != 854  # Native capped damage branch, kept intact.
        or ops[_UNCAPPED].op != 'GetThis'
        or ops[208].op != 'Sub'
        or ops[208].df['b'].value != 11
        or any(op.op in ('Switch', 'Trap') for op in ops)
    ):
        raise ValueError('The native Dead Cells uncapped damage branch was not found.')

    flag, target, source, hero_class, mob_class, boss_class, weapon, source_team, target_team, kind, temp, zero, cap, life = (
        range(len(function.regs), len(function.regs) + 14)
    )
    function.regs.extend(tIndex(index) for index in (7, 446, 171, 935, 966, 889, 322, 401, 401, 382, 3, 6, 6, 3))
    steps = [
        ('GetGlobal', {'dst': flag, 'global': enabled_global}),
        ('JFalse', {'cond': flag}),
        # Native admission has already applied shields and checked damage.
        # Still require a successful physical attack, not a zeroed or failed hit.
        ('Call1', {'dst': flag, 'fun': 1814, 'arg0': 1}),  # AttackData.isSuccess
        ('JFalse', {'cond': flag}),
        ('Field', {'dst': kind, 'obj': 1, 'field': 13}),  # AttackData.dmgType
        ('JNull', {'reg': kind}),
        ('EnumIndex', {'dst': temp, 'value': kind}),
        ('Int', {'dst': life, 'ptr': 1}),  # Zero; DamageType.Physical is constructor 0.
        ('JNotEq', {'a': temp, 'b': life}),
        ('Field', {'dst': weapon, 'obj': 1, 'field': 8}),  # AttackData.sourceWeapon
        ('JNull', {'reg': weapon}),
        ('Field', {'dst': source, 'obj': 1, 'field': 7}),  # AttackData.source
        # HashLink SafeCast throws on the wrong class. Use stock Std.is
        # before narrowing the target, and test boss membership without a cast.
        ('GetGlobal', {'dst': hero_class, 'global': 369}),  # en.$Hero
        ('Call2', {'dst': flag, 'fun': 6007, 'arg0': source, 'arg1': hero_class}),
        ('JFalse', {'cond': flag}),
        ('GetGlobal', {'dst': mob_class, 'global': 397}),  # en.$Mob
        ('Call2', {'dst': flag, 'fun': 6007, 'arg0': 0, 'arg1': mob_class}),
        ('JFalse', {'cond': flag}),
        ('GetGlobal', {'dst': boss_class, 'global': 341}),  # en.mob.$Boss
        ('Call2', {'dst': flag, 'fun': 6007, 'arg0': 0, 'arg1': boss_class}),
        ('JTrue', {'cond': flag}),
        ('UnsafeCast', {'dst': target, 'src': 0}),
        ('GetThis', {'dst': flag, 'field': 99}),  # Entity.isObstructingTrap
        ('JTrue', {'cond': flag}),
        ('Call1', {'dst': flag, 'fun': 1059, 'arg0': target}),  # Mob.isTrashMob
        ('JFalse', {'cond': flag}),
        ('Field', {'dst': source_team, 'obj': source, 'field': 108}),  # Entity._team
        ('GetThis', {'dst': target_team, 'field': 108}),
        ('JEq', {'a': source_team, 'b': target_team}),
        # A low original hit may enter this branch even on a soft-capped
        # target. Leave that target's original effective damage untouched.
        ('GetThis', {'dst': cap, 'field': 55}),  # dmgSoftCapMin
        ('Float', {'dst': zero, 'ptr': 1}),
        ('JNotGte', {'a': cap, 'b': zero, 'offset': 2}),
        ('GetThis', {'dst': cap, 'field': 56}),  # dmgSoftCapMax
        ('JSGte', {'a': cap, 'b': zero}),
        ('GetThis', {'dst': life, 'field': 51}),  # life
        ('JSGte', {'a': 11, 'b': life}),
        ('Mov', {'dst': 11, 'src': life}),
    ]
    guard = [
        encode(op, {'offset': len(steps) - index - 1, **args} if op.startswith('J') else args)
        for index, (op, args) in enumerate(steps)
    ]
    # A pre-existing branch targeting exactly _UNCAPPED takes the new guard,
    # while all existing branches bypassing the uncapped branch keep doing so.
    for index, op in enumerate(ops):
        offset = op.df.get('offset')
        if offset is None:
            continue
        target_position = index + 1 + offset.value
        if index < _UNCAPPED < target_position:
            offset.value += len(guard)
        elif target_position <= _UNCAPPED <= index:
            offset.value -= len(guard)
    ops[_UNCAPPED:_UNCAPPED] = guard
    function.debuginfo.value[_UNCAPPED:_UNCAPPED] = [function.debuginfo.value[_UNCAPPED]] * len(guard)
    for _name, position in function.assigns:
        if position.value > _UNCAPPED:
            position.value += len(guard)
    function.nops.value = len(ops)
    function.nregs.value = len(function.regs)
