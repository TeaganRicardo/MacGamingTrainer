"""Keep the merchant's accepted gold waiver without mutating HashLink types."""

SHOP_ON_ACTIVATE = 18788
SHOP_BUY = 18789
SHOP_PICKUP_RECEIPT = 24538
SHOP_RECEIPT_CAPTURE = 10506
SHOP_BUY_SIGNATURE = 10508
SHOP_BOOTH_TYPE = 7761
SHOP_PURCHASE_FUNCTIONS = (SHOP_ON_ACTIVATE, SHOP_BUY, SHOP_PICKUP_RECEIPT)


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


def install_free_shop_purchases(code, encode, enabled_global, waived_booth_global, make_type):
    activate = code.fn(SHOP_ON_ACTIVATE)
    buy = code.fn(SHOP_BUY)
    receipt = code.fn(SHOP_PICKUP_RECEIPT)
    capture, = code.types[SHOP_RECEIPT_CAPTURE].definition.constructs
    signature = buy.resolve_fun(code)
    if (
        code.full_func_name(activate) != "en.inter.ShopBooth.onActivate"
        or code.full_func_name(buy) != "en.inter.ShopBooth.buy"
        or buy.type.value != SHOP_BUY_SIGNATURE
        or [kind.value for kind in signature.args] != [SHOP_BOOTH_TYPE, 323, 111]
        or [kind.value for kind in capture.params] != [323, SHOP_BOOTH_TYPE]
        or [len(f.ops) for f in (activate, buy, receipt)] != [212, 72, 7]
        or any(op.op in ("Switch", "Trap") for f in (activate, buy, receipt) for op in f.ops)
        or _witness(activate, 22) != ("JSLt", {"a": 11, "b": 15, "offset": 97})
        or _witness(activate, 110) != ("Call3", {"dst": 3, "fun": SHOP_BUY, "arg0": 0, "arg1": 1, "arg2": 18})
        or _witness(activate, 117) != ("InstanceClosure", {"dst": 31, "fun": SHOP_PICKUP_RECEIPT, "obj": 32})
        or _witness(receipt, 0) != ("JFalse", {"cond": 1, "offset": 5})
        or _witness(receipt, 5) != ("Call3", {"dst": 2, "fun": SHOP_BUY, "arg0": 3, "arg1": 4, "arg2": 5})
        or _witness(receipt, 6) != ("Ret", {"ret": 2})
        or _witness(buy, 7) != ("Call3", {"dst": 4, "fun": 1977, "arg0": 1, "arg1": 5, "arg2": 2})
        or _witness(buy, 17) != ("Call3", {"dst": 6, "fun": 819, "arg0": 1, "arg1": 7, "arg2": 5})
        or buy.regs[3].value != 7
    ):
        raise ValueError("The supported native Dead Cells merchant purchase was not found.")

    def alloc_register(function, type_index):
        register = len(function.regs)
        function.regs.append(make_type(type_index))
        function.nregs.value = len(function.regs)
        return register

    # Preserve the accepted-quote ruling across both synchronous (mimic) and
    # asynchronous (Hero.pickItem modal) checkouts using a helper-owned scope
    # global of stock type en.inter.ShopBooth (7761), mutating zero types or
    # function signatures.
    accepted = alloc_register(activate, 7)
    clear = alloc_register(activate, SHOP_BOOTH_TYPE)
    _insert(activate, 23, (
        encode("JFalse", {"cond": accepted, "offset": 2}),
        encode("SetGlobal", {"global": waived_booth_global, "src": 0}),
        encode("JAlways", {"offset": 2}),
        encode("Null", {"dst": clear}),
        encode("SetGlobal", {"global": waived_booth_global, "src": clear}),
    ))
    _insert(activate, 22, (
        encode("GetGlobal", {"dst": accepted, "global": enabled_global}),
        encode("JTrue", {"cond": accepted, "offset": 1}),
    ))

    # Consume the booth-scoped waiver right before the stock gold debit and
    # floating "-cost" text (ops 5..17), leaving FX mode and item teardown
    # intact.
    waived = alloc_register(buy, SHOP_BOOTH_TYPE)
    _insert(buy, 5, (
        encode("GetGlobal", {"dst": waived, "global": waived_booth_global}),
        encode("JNull", {"reg": waived, "offset": 4}),
        encode("JNotEq", {"a": waived, "b": 0, "offset": 3}),
        encode("Null", {"dst": waived}),
        encode("SetGlobal", {"global": waived_booth_global, "src": waived}),
        encode("JAlways", {"offset": 13}),
    ))

    # Release the GC-rooted scope global when an equipment-choice modal cancels
    # (ok == false) without reaching ShopBooth.buy.
    receipt_waived = alloc_register(receipt, SHOP_BOOTH_TYPE)
    receipt_booth = alloc_register(receipt, SHOP_BOOTH_TYPE)
    _insert(receipt, 6, (
        encode("GetGlobal", {"dst": receipt_waived, "global": waived_booth_global}),
        encode("JNull", {"reg": receipt_waived, "offset": 4}),
        encode("EnumField", {"dst": receipt_booth, "value": 0, "construct": 0, "field": 1}),
        encode("JNotEq", {"a": receipt_waived, "b": receipt_booth, "offset": 2}),
        encode("Null", {"dst": receipt_waived}),
        encode("SetGlobal", {"global": waived_booth_global, "src": receipt_waived}),
    ))
