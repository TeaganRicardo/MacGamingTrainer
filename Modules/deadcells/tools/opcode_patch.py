"""Emit local HashLink instructions without relocating stock branch targets incorrectly."""

def instruction(op):
    return op.op, {
        key: [getattr(item, "value", item) for item in arg.value] if isinstance(arg.value, list) else arg.value
        for key, arg in op.df.items()
    }


def expect(function, index, name, **args):
    if instruction(function.ops[index]) != (name, args):
        raise ValueError(f"The pinned Dead Cells opcode seam {function.findex.value}:{index} changed.")


def splice(function, anchor, instructions):
    """Insert at the existing branch target; preserve every other destination."""
    length = len(instructions)
    for index, op in enumerate(function.ops):
        if op.op in ("Switch", "Trap"):
            # Neither stock Switch straddles these seams. Don't reinterpret
            # variable-length switch/trap offsets if the pinned body changes.
            offsets = ([op.df["offset"].value] if op.op == "Trap" else
                       [*(field.value for field in op.df["offsets"].value), op.df["end"].value])
            if any((index >= anchor) != (index + 1 + offset > anchor) for offset in offsets):
                raise ValueError("A native Dead Cells switch/trap crosses the insertion seam.")
        offset = op.df.get("offset")
        if offset is None:
            continue
        target = index + 1 + offset.value
        offset.value += length * (int(target > anchor) - int(index >= anchor))
    function.ops[anchor:anchor] = instructions
    function.debuginfo.value[anchor:anchor] = [function.debuginfo.value[anchor]] * length
    for _, position in function.assigns:
        if position.value > anchor:
            position.value += length
    function.nops.value = len(function.ops)
    function.nregs.value = len(function.regs)


class OpcodeBlock:
    """Name destinations while emitting HashLink's relative branch offsets."""

    def __init__(self, function, encode):
        self.function = function
        self.encode = encode
        self.ops = []
        self.branches = []
        self.labels = {}

    def reg(self, kind):
        regs = self.function.regs
        regs.append(type(regs[0])(kind))
        return len(regs) - 1

    def emit(self, op, **args):
        self.ops.append(self.encode(op, args))

    def jump(self, op, label, **args):
        self.branches.append((len(self.ops), label))
        self.emit(op, **args, offset=0)

    def mark(self, label):
        self.labels[label] = len(self.ops)

    def finish(self):
        for index, label in self.branches:
            self.ops[index].df["offset"].value = self.labels[label] - index - 1
        return self.ops

    def field(self, kind, obj, field):
        result = self.reg(kind)
        self.emit("Field", dst=result, obj=obj, field=field)
        return result

    def global_(self, kind, global_index):
        result = self.reg(kind)
        self.emit("GetGlobal", dst=result, **{"global": global_index})
        return result

    def call(self, kind, fun, *args):
        result = self.reg(kind)
        self.emit(f"Call{len(args)}", dst=result, fun=fun, **{f"arg{i}": v for i, v in enumerate(args)})
        return result

    def const(self, kind, ptr):
        result = self.reg(kind)
        self.emit("Int" if kind == 3 else "Float", dst=result, ptr=ptr)
        return result

    def binary(self, name, kind, left, right):
        result = self.reg(kind)
        self.emit(name, dst=result, a=left, b=right)
        return result

    def array_read(self, array, index, result, width, absent):
        size = self.field(3, array, 0)
        self.jump("JUGte", absent, a=index, b=size)
        data = self.field(14, array, 1)
        byte_index = self.binary("Shl", 3, index, width)
        self.emit("GetMem", dst=result, bytes=data, index=byte_index)
