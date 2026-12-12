"""Waive the cell cost only at the native Collector and Legendary Forge."""

from crashlink.core import tIndex

COLLECTOR_CAN_INVEST = 14745
COLLECTOR_TRY_INVEST = 14754
FORGE_TRY_INVEST = 14700
ITEM_INVEST = 5570
CELL_INVESTMENT_FUNCTIONS = (COLLECTOR_CAN_INVEST, COLLECTOR_TRY_INVEST, FORGE_TRY_INVEST, ITEM_INVEST)


def _insert(function, index, prefix):
    """Keep stock jump targets while inserting before a known native seam."""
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


def _completion_guard(function, progress, scope_global, skip, encode):
    scoped = len(function.regs)
    function.regs.append(tIndex(1960))  # tool.ItemProgress
    return (
        encode('GetGlobal', {'dst': scoped, 'global': scope_global}),
        encode('JEq', {'a': scoped, 'b': progress, 'offset': skip}),
    )


def _signature(operation):
    return operation.op, {key: value.value for key, value in operation.df.items()}


def install_cell_investment_guards(code, encode, enabled_global, completion_global):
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
            skip = target - position
            progress = {COLLECTOR_CAN_INVEST: 1, COLLECTOR_TRY_INVEST: 13}.get(identifier)
            completion = (
                _completion_guard(function, progress, completion_global, skip, encode) if progress is not None else ()
            )
            prefix = (
                encode('GetGlobal', {'dst': flag, 'global': enabled_global}),
                encode('JTrue', {'cond': flag, 'offset': skip + len(completion)}),
                *completion,
            )
            _insert(function, position, prefix)

    invest = code.fn(ITEM_INVEST)
    if (
        code.full_func_name(invest) != 'tool.ItemMetaManager.investOnItemProgress'
        or len(invest.ops) != 31
        or _signature(invest.ops[20]) != ('JSLt', {'a': 4, 'b': 5, 'offset': 8})
        or _signature(invest.ops[22]) != ('SetField', {'obj': 2, 'field': 1, 'src': 4})
        or _signature(invest.ops[26]) != ('SetField', {'obj': 2, 'field': 3, 'src': 6})
    ):
        raise ValueError('The native Dead Cells Collector completion site was not found.')
    # Select the real completion branch for exactly this row; the stock
    # code resets invested cells and marks the original record unlocked.
    _insert(invest, 20, _completion_guard(invest, 2, completion_global, 1, encode))
