"""Waive the cell cost only at the native Collector and Legendary Forge."""

from crashlink.core import tIndex

COLLECTOR_CAN_INVEST = 14745
COLLECTOR_TRY_INVEST = 14754
FORGE_TRY_INVEST = 14700
CELL_INVESTMENT_FUNCTIONS = (COLLECTOR_CAN_INVEST, COLLECTOR_TRY_INVEST, FORGE_TRY_INVEST)


def _insert_optional_skip(function, index, target, flag, enabled_global, encode):
    """When enabled, jump across one known native wallet check/debit."""
    prefix = (
        encode('GetGlobal', {'dst': flag, 'global': enabled_global}),
        encode('JTrue', {'cond': flag, 'offset': target - index}),
    )
    for position, operation in enumerate(function.ops):
        offset = operation.df.get('offset')
        if offset is None:
            continue
        destination = position + 1 + offset.value
        if position < index < destination:
            offset.value += len(prefix)
        elif destination <= index <= position:
            offset.value -= len(prefix)
    function.ops[index:index] = prefix
    function.debuginfo.value[index:index] = [function.debuginfo.value[index]] * len(prefix)
    for _name, position in function.assigns:
        if position.value > index:
            position.value += len(prefix)
    function.nops.value = len(function.ops)


def _signature(operation):
    return operation.op, {key: value.value for key, value in operation.df.items()}


def install_cell_investment_guards(code, encode, enabled_global):
    # Both admission conditions continue to run their actual progression
    # eligibility checks. Free investments retain the native change/cooldown/
    # post-transaction UI but do not touch the wallet or actual-spent ledger.
    definitions = (
        (
            COLLECTOR_CAN_INVEST,
            'ui.CollectorPanel.canInvest',
            24,
            ((18, 19, ('JSGte', {'a': 10, 'b': 8, 'offset': 3})),),
        ),
        (
            COLLECTOR_TRY_INVEST,
            'ui.CollectorPanel.tryInvest',
            327,
            ((69, 70, ('Call3', {'dst': 1, 'fun': 1983, 'arg0': 21, 'arg1': 2, 'arg2': 22})),),
        ),
        (
            FORGE_TRY_INVEST,
            'ui.ForgeLegendary.onTryToInvest',
            440,
            (
                (36, 37, ('Call3', {'dst': 2, 'fun': 1983, 'arg0': 4, 'arg1': 3, 'arg2': 15})),
                (7, 10, ('JSLt', {'a': 7, 'b': 3, 'offset': 2})),
            ),
        ),
    )
    for identifier, method, original_size, sites in definitions:
        function = code.fn(identifier)
        if (
            code.full_func_name(function) != method
            or len(function.ops) != original_size
            or any(op.op in ('Switch', 'Trap') for op in function.ops)
            or any(_signature(function.ops[position]) != witness for position, _, witness in sites)
        ):
            raise ValueError(f'The native Dead Cells cell investment site was not found: {method}.')
        flag = len(function.regs)
        function.regs.append(tIndex(7))
        function.nregs.value = len(function.regs)
        for position, target, _ in sites:  # descending source offsets
            _insert_optional_skip(function, position, target, flag, enabled_global, encode)
