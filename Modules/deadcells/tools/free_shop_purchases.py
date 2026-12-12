"""Keep the merchant's accepted gold waiver with the native purchase closure."""

SHOP_ON_ACTIVATE = 18788
SHOP_BUY = 18789
SHOP_PICKUP_RECEIPT = 24538
SHOP_RECEIPT_CAPTURE = 10506
SHOP_BUY_SIGNATURE = 10508
SHOP_PURCHASE_FUNCTIONS = (SHOP_ON_ACTIVATE, SHOP_BUY, SHOP_PICKUP_RECEIPT)
SHOP_PURCHASE_TYPES = (SHOP_RECEIPT_CAPTURE, SHOP_BUY_SIGNATURE)


def _insert(function, index, operations):
    count = len(operations)
    for position, operation in enumerate(function.ops):
        offset = operation.df.get("offset")
        if offset is not None:
            target = position + offset.value + 1
            offset.value += count * (int(index < target) - int(index <= position))
    function.ops[index:index] = operations
    function.debuginfo.value[index:index] = [function.debuginfo.value[index]] * count
    for _, position in function.assigns:
        if index < position.value:
            position.value += count
    function.nops.value = len(function.ops)


def _witness(function, index):
    operation = function.ops[index]
    return operation.op, {name: value.value for name, value in operation.df.items()}


def install_free_shop_purchases(code, encode, enabled_global, make_type):
    activate = code.fn(SHOP_ON_ACTIVATE)
    buy = code.fn(SHOP_BUY)
    receipt = code.fn(SHOP_PICKUP_RECEIPT)
    capture, = code.types[SHOP_RECEIPT_CAPTURE].definition.constructs
    signature = buy.resolve_fun(code)
    if (
        code.full_func_name(activate) != "en.inter.ShopBooth.onActivate"
        or code.full_func_name(buy) != "en.inter.ShopBooth.buy"
        or buy.type.value != SHOP_BUY_SIGNATURE
        or [kind.value for kind in signature.args] != [7761, 323, 111]
        or [kind.value for kind in capture.params] != [323, 7761]
        or [len(f.ops) for f in (activate, buy, receipt)] != [212, 72, 7]
        or any(op.op in ("Switch", "Trap") for f in (activate, buy, receipt) for op in f.ops)
        or _witness(activate, 22) != ("JSLt", {"a": 11, "b": 15, "offset": 97})
        or _witness(activate, 110) != ("Call3", {"dst": 3, "fun": SHOP_BUY, "arg0": 0, "arg1": 1, "arg2": 18})
        or _witness(activate, 117) != ("InstanceClosure", {"dst": 31, "fun": SHOP_PICKUP_RECEIPT, "obj": 32})
        or _witness(receipt, 5) != ("Call3", {"dst": 2, "fun": SHOP_BUY, "arg0": 3, "arg1": 4, "arg2": 5})
        or _witness(buy, 7) != ("Call3", {"dst": 4, "fun": 1977, "arg0": 1, "arg1": 5, "arg2": 2})
        or _witness(buy, 17) != ("Call3", {"dst": 6, "fun": 819, "arg0": 1, "arg1": 7, "arg2": 5})
        or buy.regs[3].value != 7
    ):
        raise ValueError("The supported native Dead Cells merchant purchase was not found.")

    def flag_register(function):
        register = len(function.regs)
        function.regs.append(make_type(7))
        function.nregs.value = len(function.regs)
        return register

    # Both checkout paths carry the same snapshot. The asynchronous path owns
    # it in the native pickup receipt (Hero.pickItem keeps that closure even
    # when it opens an equipment-choice modal).
    accepted = flag_register(activate)
    capture.params.append(make_type(7))
    activate.ops[110] = encode(
        "Call4", {"dst": 3, "fun": SHOP_BUY, "arg0": 0, "arg1": 1, "arg2": 18, "arg3": accepted}
    )
    _insert(activate, 117, (
        encode("SetEnumField", {"value": 32, "field": 2, "src": accepted}),
    ))
    _insert(activate, 22, (
        encode("GetGlobal", {"dst": accepted, "global": enabled_global}),
        encode("JTrue", {"cond": accepted, "offset": 1}),
    ))

    saved = flag_register(receipt)
    receipt.ops[5] = encode(
        "Call4", {"dst": 2, "fun": SHOP_BUY, "arg0": 3, "arg1": 4, "arg2": 5, "arg3": saved}
    )
    _insert(receipt, 5, (
        encode("EnumField", {"dst": saved, "value": 0, "construct": 0, "field": 2}),
    ))

    # The fourth argument occupies the existing bool scratch register. Save
    # it before stock initializes that register with its unrelated FX choice.
    signature.args.append(make_type(7))
    waive = flag_register(buy)
    _insert(buy, 5, (
        encode("JTrue", {"cond": waive, "offset": 13}),
    ))
    _insert(buy, 0, (
        encode("Mov", {"dst": waive, "src": 3}),
    ))
