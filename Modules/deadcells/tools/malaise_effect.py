"""Positive-gain interception for an exact Dead Cells gameplay asset."""

from crashlink.core import tIndex

HERO_ADD_INFECTION = 1948
HERO_SET_INFECTION = 1944
HERO_SUB_INFECTION = 1949


def install_malaise_guard(code, encode, enabled_global):
    """Leave the original gain function and every non-positive path intact."""
    function = code.fn(HERO_ADD_INFECTION)
    delta = 1
    original_void = 5
    zero_constant = 1
    try:
        call = function.ops[48]
        last = function.ops[49]
        native_gain = (
            len(function.ops) == 50
            and [reg.value for reg in function.regs[:6]] == [323, 6, 88, 88, 7, 0]
            and call.op == 'Call3'
            and call.df['fun'].value == HERO_SET_INFECTION
            and last.op == 'Ret'
            and last.df['ret'].value == original_void
            and code.floats[zero_constant].value == 0.0
        )
    except IndexError:
        native_gain = False
    if not native_gain:
        raise ValueError('The native Dead Cells positive Malaise gain path was not found.')

    enabled = len(function.regs)
    zero = enabled + 1
    function.regs.extend((tIndex(7), tIndex(6)))
    prefix = [
        encode('GetGlobal', {'dst': enabled, 'global': enabled_global}),
        encode('JFalse', {'cond': enabled, 'offset': 3}),
        encode('Float', {'dst': zero, 'ptr': zero_constant}),
        encode('JNotLt', {'a': zero, 'b': delta, 'offset': 1}),
        encode('Ret', {'ret': original_void}),
    ]
    function.ops[:0] = prefix
    function.debuginfo.value[:0] = [function.debuginfo.value[0]] * len(prefix)
    function.nops.value = len(function.ops)
    function.nregs.value = len(function.regs)
