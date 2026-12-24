#!/usr/bin/env python3
"""Builds a small synthetic DEX image used by the C self-test of CDalvikVM.

The fixture defines these classes:
  * LTest;        static helpers exercising arithmetic, arrays, switches, exceptions,
                  invoke-* variants, fields, 64-bit math and interface dispatch;
  * LBase;        implements LAdder with add() and value();
  * LDerived;     overrides value() and calls super/virtual methods;
  * LAdder;       interface declaring add(II)I and a default method;
  * LFunctional;  interface declaring invoke()Ljava/lang/Object; (functional shape);
  * LLambda;      extends Object, implements LFunctional, declares invoke();
  * LDefaults;    interface with a default method defaultValue();
  * LDefaultImpl; extends Object, implements LDefaults without overriding it;
  * LProvider;    interface declaring get()Ljava/lang/Object;;
  * LBridge;      extends Object, implements LProvider and declares get()String only;
  * LLambdaNative; extends Object, implements the host-provided LNativeIface;
  * LCustomImpl;  extends Object, implements the host-provided LCustomIface.
LNative.twice(I)I, LNativeIface.ping()I and LCustomIface.custom()I are declared in
method tables only and resolved by the host.
"""
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
NO_INDEX = 0xFFFFFFFF


def uleb(value):
    out = bytearray()
    while True:
        byte = value & 0x7F
        value >>= 7
        if value:
            out.append(byte | 0x80)
        else:
            out.append(byte)
            return bytes(out)


def sleb(value):
    out = bytearray()
    while True:
        byte = value & 0x7F
        value >>= 7
        if (value == 0 and not (byte & 0x40)) or (value == -1 and (byte & 0x40)):
            out.append(byte)
            return bytes(out)
        out.append(byte | 0x80)


def u2(v):
    return struct.pack("<H", v & 0xFFFF)


def u4(v):
    return struct.pack("<I", v & 0xFFFFFFFF)


def align(blob, boundary):
    while len(blob) % boundary:
        blob.append(0)


# Opcode helpers -------------------------------------------------------------

def invoke35(op, method_idx, regs):
    count = len(regs)
    c = regs[0] if count > 0 else 0
    d = regs[1] if count > 1 else 0
    e = regs[2] if count > 2 else 0
    f = regs[3] if count > 3 else 0
    g = regs[4] if count > 4 else 0
    unit0 = ((count & 0xF) << 12) | ((g & 0xF) << 8) | (op & 0xFF)
    unit1 = method_idx & 0xFFFF
    unit2 = (f << 12) | (e << 8) | (d << 4) | c
    return [unit0, unit1, unit2]


def invoke3rc(op, method_idx, first, count):
    return [((count & 0xFF) << 8) | (op & 0xFF), method_idx & 0xFFFF, first & 0xFFFF]


def op23x(op, a, b, c):
    return [(a << 8) | (op & 0xFF), (c << 8) | b]


def op22c(op, a, b, idx):
    return [((b & 0xF) << 12) | ((a & 0xF) << 8) | (op & 0xFF), idx & 0xFFFF]


def op22b(op, a, b, lit):
    return [(a << 8) | (op & 0xFF), ((lit & 0xFF) << 8) | (b & 0xFF)]


def op22s(op, a, b, lit):
    return [((b & 0xF) << 12) | ((a & 0xF) << 8) | (op & 0xFF), lit & 0xFFFF]


def op21c(op, a, idx):
    return [(a << 8) | (op & 0xFF), idx & 0xFFFF]


def op21s(op, a, lit):
    return [(a << 8) | (op & 0xFF), lit & 0xFFFF]


def op12x(op, a, b):
    return [((b & 0xF) << 12) | ((a & 0xF) << 8) | (op & 0xFF)]


def op11x(op, a):
    return [(a << 8) | (op & 0xFF)]


def op31c(op, a, idx):
    return [(a << 8) | (op & 0xFF), idx & 0xFFFF]


def const4(a, value):
    return [(((value & 0xF) << 12) | ((a & 0xF) << 8) | 0x12)]


def const_string(a, idx):
    return op21c(0x1A, a, idx)


def const_wide_51l(a, value):
    value &= 0xFFFFFFFFFFFFFFFF
    return [(a << 8) | 0x18,
            value & 0xFFFF, (value >> 16) & 0xFFFF,
            (value >> 32) & 0xFFFF, (value >> 48) & 0xFFFF]


def switch_payload(ident, keys, first_key, targets):
    units = [ident, len(targets)]
    if ident == 0x0100:
        units.append(first_key & 0xFFFF)
        units.append((first_key >> 16) & 0xFFFF)
    else:
        for key in keys:
            units.append(key & 0xFFFF)
            units.append((key >> 16) & 0xFFFF)
    for target in targets:
        units.append(target & 0xFFFF)
        units.append((target >> 16) & 0xFFFF)
    return units


def branch31t(op, reg, offset, next_pc):
    """31t instruction; `offset` is absolute target pc, computed relative to opcode pc."""
    rel = offset - (next_pc - 3)
    return [(reg << 8) | (op & 0xFF), rel & 0xFFFF, (rel >> 16) & 0xFFFF]


# Fixture tables -------------------------------------------------------------

PRIMITIVES = ["V", "I", "J", "D", "Z", "B", "C", "S", "F"]

CLASS_SPECS = [
    dict(name="LTest;", super="Ljava/lang/Object;", flags=0x0001, interfaces=[],
         direct=["add", "fact", "useNative", "sumArray", "tryDiv", "returnString",
                 "<init>", "switchPacked", "switchSparse", "throwCatch", "rangeSum",
                 "filled", "longMath", "doubleMath", "castFail", "bumpCounter",
                 "invokeInterface", "instanceValue", "cmpFloat", "cmpDouble",
                 "negIntMin", "negLongMin", "lambdaCall"],
         virtual=["getX", "setX"],
         static_fields=["counter"], instance_fields=["x"]),
    dict(name="LBase;", super="Ljava/lang/Object;", flags=0x0001, interfaces=["LAdder;"],
         direct=["<init>"], virtual=["value", "add"],
         static_fields=[], instance_fields=[]),
    dict(name="LDerived;", super="LBase;", flags=0x0001, interfaces=[],
         direct=["<init>"], virtual=["value", "callSuper", "callVirtual", "callInterfaceDefault"],
         static_fields=[], instance_fields=[]),
    dict(name="LAdder;", super="Ljava/lang/Object;", flags=0x0601, interfaces=[],
         direct=[], virtual=["add", "defaultValue"],
         static_fields=[], instance_fields=[]),
    dict(name="LFunctional;", super="Ljava/lang/Object;", flags=0x0601, interfaces=[],
         direct=[], virtual=["invoke"],
         static_fields=[], instance_fields=[]),
    dict(name="LLambda;", super="Ljava/lang/Object;", flags=0x0001, interfaces=["LFunctional;"],
         direct=["<init>"], virtual=["invoke"],
         static_fields=[], instance_fields=[]),
    dict(name="LDefaults;", super="Ljava/lang/Object;", flags=0x0601, interfaces=[],
         direct=[], virtual=["defaultValue"],
         static_fields=[], instance_fields=[]),
    dict(name="LDefaultImpl;", super="Ljava/lang/Object;", flags=0x0001, interfaces=["LDefaults;"],
         direct=["<init>"], virtual=[],
         static_fields=[], instance_fields=[]),
    dict(name="LProvider;", super="Ljava/lang/Object;", flags=0x0601, interfaces=[],
         direct=[], virtual=["get"],
         static_fields=[], instance_fields=[]),
    dict(name="LBridge;", super="Ljava/lang/Object;", flags=0x0001, interfaces=["LProvider;"],
         direct=["<init>"], virtual=["get"],
         static_fields=[], instance_fields=[]),
    dict(name="LLambdaNative;", super="Ljava/lang/Object;", flags=0x0001, interfaces=["LNativeIface;"],
         direct=["<init>"], virtual=[],
         static_fields=[], instance_fields=[]),
    dict(name="LCustomImpl;", super="Ljava/lang/Object;", flags=0x0001, interfaces=["LCustomIface;"],
         direct=["<init>"], virtual=[],
         static_fields=[], instance_fields=[]),
]

# method key -> proto (shorty, return, params)
METHOD_PROTOS = {
    ("LTest;", "add"): ("III", "I", ("I", "I")),
    ("LTest;", "fact"): ("II", "I", ("I",)),
    ("LTest;", "useNative"): ("II", "I", ("I",)),
    ("LTest;", "sumArray"): ("I", "I", ()),
    ("LTest;", "tryDiv"): ("III", "I", ("I", "I")),
    ("LTest;", "returnString"): ("L", "Ljava/lang/String;", ()),
    ("LTest;", "<init>"): ("V", "V", ()),
    ("LTest;", "getX"): ("I", "I", ()),
    ("LTest;", "setX"): ("VI", "V", ("I",)),
    ("LTest;", "instanceValue"): ("I", "I", ()),
    ("LNative;", "twice"): ("II", "I", ("I",)),
    ("LTest;", "switchPacked"): ("II", "I", ("I",)),
    ("LTest;", "switchSparse"): ("II", "I", ("I",)),
    ("LTest;", "throwCatch"): ("I", "I", ()),
    ("LTest;", "rangeSum"): ("III", "I", ("I", "I")),
    ("LTest;", "filled"): ("I", "I", ()),
    ("LTest;", "longMath"): ("JJ", "J", ("J",)),
    ("LTest;", "doubleMath"): ("D", "D", ()),
    ("LTest;", "cmpFloat"): ("I", "I", ()),
    ("LTest;", "cmpDouble"): ("I", "I", ()),
    ("LTest;", "castFail"): ("I", "I", ()),
    ("LTest;", "bumpCounter"): ("I", "I", ()),
    ("LTest;", "invokeInterface"): ("I", "I", ()),
    ("LTest;", "negIntMin"): ("I", "I", ()),
    ("LTest;", "negLongMin"): ("J", "J", ()),
    ("LBase;", "<init>"): ("V", "V", ()),
    ("LBase;", "value"): ("I", "I", ()),
    ("LBase;", "add"): ("III", "I", ("I", "I")),
    ("LDerived;", "<init>"): ("V", "V", ()),
    ("LDerived;", "value"): ("I", "I", ()),
    ("LDerived;", "callSuper"): ("I", "I", ()),
    ("LDerived;", "callVirtual"): ("I", "I", ()),
    ("LAdder;", "add"): ("III", "I", ("I", "I")),
    ("LAdder;", "defaultValue"): ("I", "I", ()),
    ("LDerived;", "callInterfaceDefault"): ("I", "I", ()),
    ("LTest;", "lambdaCall"): ("L", "Ljava/lang/String;", ()),
    ("LFunctional;", "invoke"): ("L", "Ljava/lang/Object;", ()),
    ("LLambda;", "<init>"): ("V", "V", ()),
    ("LLambda;", "invoke"): ("L", "Ljava/lang/Object;", ()),
    ("LDefaults;", "defaultValue"): ("I", "I", ()),
    ("LDefaultImpl;", "<init>"): ("V", "V", ()),
    ("LProvider;", "get"): ("L", "Ljava/lang/Object;", ()),
    ("LBridge;", "<init>"): ("V", "V", ()),
    ("LBridge;", "get"): ("L", "Ljava/lang/String;", ()),
    ("LNativeIface;", "ping"): ("I", "I", ()),
    ("LLambdaNative;", "<init>"): ("V", "V", ()),
    ("LCustomIface;", "custom"): ("I", "I", ()),
    ("LCustomImpl;", "<init>"): ("V", "V", ()),
}

FIELDS = [
    ("LTest;", "I", "x"),
    ("LTest;", "I", "counter"),
]

EXTRA_STRINGS = ["hello", "lambda", "bridge"]

EXTRA_TYPES = [
    "Ljava/lang/Object;", "Ljava/lang/String;", "Ljava/lang/ClassCastException;",
    "Ljava/lang/ArithmeticException;", "LNative;", "[I", "LTest;",
    "LNativeIface;", "LCustomIface;",
]


def code_add():
    return dict(regs=2, ins=2, units=op23x(0x90, 0, 0, 1) + op11x(0x0F, 0))


def code_fact(idx):
    units = []
    units += const4(0, 1)                       # v0 = 1
    units += [0x023D, 10]                       # if-lez v2, +10
    units += op22b(0xD8, 1, 2, -1)              # v1 = v2 - 1
    units += invoke35(0x71, idx["fact"], [1])   # fact(v1)
    units += [0x010A]                           # move-result v1
    units += op23x(0x92, 0, 2, 1)               # v0 = v2 * v1
    units += [0x000F]                           # return v0
    return dict(regs=3, ins=1, units=units)


def code_use_native(idx):
    units = []
    units += invoke35(0x71, idx["twice"], [0])
    units += [0x000A]
    units += [0x000F]
    return dict(regs=1, ins=1, units=units)


def code_sum_array(idx, array_type):
    units = []
    units += const4(0, 3)                       # v0 = 3
    units += op22c(0x23, 1, 0, array_type)      # new-array v1, v0, [I
    units += op21s(0x13, 2, 10)                 # const/16 v2, 10
    units += const4(3, 0)                       # v3 = 0
    units += op23x(0x4B, 2, 1, 3)               # aput v2, v1, v3
    units += op21s(0x13, 2, 20)                 # const/16 v2, 20
    units += [0x1312]                           # v3 = 1
    units += op23x(0x4B, 2, 1, 3)
    units += op21s(0x13, 2, 12)                 # const/16 v2, 12
    units += [0x2312]                           # v3 = 2
    units += op23x(0x4B, 2, 1, 3)
    units += const4(0, 0)                       # v0 = 0
    units += const4(3, 0)
    units += op23x(0x44, 2, 1, 3)               # aget v2, v1, v3
    units += [(2 << 12) | (0 << 8) | 0xB0]      # add-int/2addr v0, v2
    units += [0x1312]
    units += op23x(0x44, 2, 1, 3)
    units += [(2 << 12) | (0 << 8) | 0xB0]
    units += [0x2312]
    units += op23x(0x44, 2, 1, 3)
    units += [(2 << 12) | (0 << 8) | 0xB0]
    units += [0x000F]
    return dict(regs=4, ins=0, units=units)


def code_try_div(idx, arith_type):
    units = []
    units += op23x(0x93, 0, 1, 2)               # div-int v0, v1, v2
    units += [0x000F]                           # return v0
    units += [0x000D]                           # move-exception v0
    units += const4(0, -1)                      # v0 = -1
    units += [0x000F]
    handler = uleb(1) + sleb(1) + uleb(arith_type) + uleb(3)  # catch ArithmeticException -> pc 3
    tries = [(0, 2, 1)]
    return dict(regs=3, ins=2, units=units, tries=tries, handlers=handler)


def code_return_string(idx, hello_string):
    units = op21c(0x1A, 0, hello_string) + [0x0011]
    return dict(regs=1, ins=0, units=units)


def code_init(idx, field_x):
    units = const4(0, 7) + op22c(0x59, 0, 1, field_x) + [0x000E]
    return dict(regs=2, ins=1, units=units)


def code_get_x(idx, field_x):
    units = op22c(0x52, 0, 0, field_x) + [0x000F]
    return dict(regs=1, ins=1, units=units)


def code_set_x(idx, field_x):
    units = op22c(0x59, 1, 0, field_x) + [0x000E]
    return dict(regs=2, ins=2, units=units)


def code_instance_value(idx, test_type):
    units = []
    units += op21c(0x22, 0, test_type)          # new-instance v0, LTest;
    units += invoke35(0x70, idx["<init>"], [0])  # invoke-direct {v0}, <init>
    units += invoke35(0x6E, idx["getX"], [0])    # invoke-virtual {v0}, getX
    units += [0x000A]                           # move-result v0
    units += [0x000F]
    return dict(regs=2, ins=0, units=units)


def code_switch(idx, sparse):
    units = []
    # pc0..pc2: switch v1, payload at pc14
    units += branch31t(0x2C if sparse else 0x2B, 1, 14, 3)
    # pc3: default -1
    units += const4(0, -1)
    units += [0x000F]                            # pc4
    units += op21s(0x13, 0, 10)                  # pc5..6
    units += [0x000F]                            # pc7
    units += op21s(0x13, 0, 20)                  # pc8..9
    units += [0x000F]                            # pc10
    units += op21s(0x13, 0, 30)                  # pc11..12
    units += [0x000F]                            # pc13
    if len(units) & 1:
        units += [0x0000]                        # pc14 padding -> payload aligned
    assert len(units) == 14, len(units)
    if sparse:
        units += switch_payload(0x0200, [-5, 7, 100], 0, [5, 8, 11])
    else:
        units += switch_payload(0x0100, [], 1, [5, 8, 11])
    return dict(regs=2, ins=1, units=units)


def code_throw_catch(idx, test_type):
    units = []
    units += op21c(0x22, 0, test_type)          # pc0..1 new-instance v0, LTest;
    units += [0x0027]                           # pc2 throw v0
    units += [0x000D]                           # pc3 move-exception v0
    units += const4(0, 5)                       # pc4
    units += [0x000F]                           # pc5
    handler = uleb(1) + sleb(1) + uleb(test_type) + uleb(3)
    tries = [(0, 3, 1)]
    return dict(regs=2, ins=0, units=units, tries=tries, handlers=handler)


def code_cast_fail(idx, test_type, string_type, cast_error_type):
    units = []
    units += op21c(0x22, 0, test_type)          # pc0..1 new-instance v0, LTest;
    units += op21c(0x1F, 0, string_type)        # pc2..3 check-cast v0, String
    units += const4(0, 1)                       # pc4
    units += [0x000F]                           # pc5
    units += [0x000D]                           # pc6 move-exception v0
    units += const4(0, -1)                      # pc7
    units += [0x000F]                           # pc8
    handler = uleb(1) + sleb(1) + uleb(cast_error_type) + uleb(6)
    tries = [(0, 4, 1)]
    return dict(regs=2, ins=0, units=units, tries=tries, handlers=handler)


def code_range_sum(idx):
    units = []
    units += invoke3rc(0x77, idx["add"], 1, 2)  # invoke-static/range {v1, v2}, add
    units += [0x000A]                           # move-result v0
    units += [0x000F]
    return dict(regs=3, ins=2, units=units)


def code_filled(idx, array_type):
    units = []
    units += const4(0, 1)
    units += const4(1, 2)
    units += const4(2, 3)
    units += [0x3024, array_type, 0x0210]       # filled-new-array {v0,v1,v2}, [I
    units += [0x030C]                           # move-result-object v3
    units += const4(4, 0)
    units += op23x(0x44, 0, 3, 4)               # aget v0, v3, v4
    units += op12x(0x21, 1, 3)                  # array-length v1, v3
    units += op23x(0x90, 0, 0, 1)               # add-int v0, v0, v1
    units += [0x000F]
    return dict(regs=5, ins=0, units=units)


def code_long_math(idx):
    units = []
    units += op21s(0x16, 0, 3)                  # const-wide/16 v0, 3
    units += op23x(0x9D, 0, 0, 3)               # mul-long v0, v0, v3
    units += op21s(0x16, 2, 5)                  # const-wide/16 v2, 5
    units += op23x(0x9B, 0, 0, 2)               # add-long v0, v0, v2
    units += [0x0010]                           # return-wide v0
    return dict(regs=5, ins=2, units=units)


def code_double_math(idx):
    units = []
    units += const_wide_51l(0, struct.unpack("<Q", struct.pack("<d", 2.5))[0])
    units += const_wide_51l(2, struct.unpack("<Q", struct.pack("<d", 5.25))[0])
    units += op23x(0xAB, 0, 0, 2)               # add-double v0, v0, v2
    units += [0x0010]                           # return-wide v0
    return dict(regs=4, ins=0, units=units)


def code_cmp_float(idx):
    units = []
    units += op21s(0x15, 0, 0x3F80)             # const/high16 v0, 1.0f
    units += op21s(0x15, 1, 0x4000)             # const/high16 v1, 2.0f
    units += op23x(0x2E, 0, 0, 1)               # cmpg-float v0, v0, v1
    units += [0x000F]
    return dict(regs=2, ins=0, units=units)


def code_cmp_double(idx):
    units = []
    units += const_wide_51l(0, struct.unpack("<Q", struct.pack("<d", 1.5))[0])
    units += const_wide_51l(2, struct.unpack("<Q", struct.pack("<d", 2.5))[0])
    units += op23x(0x2F, 0, 0, 2)               # cmpl-double v0, v0, v2
    units += [0x000F]
    return dict(regs=4, ins=0, units=units)


def code_bump_counter(idx, field_counter):
    units = []
    units += op21c(0x60, 0, field_counter)      # sget v0, counter
    units += const4(1, 1)
    units += op23x(0x90, 0, 0, 1)               # add-int v0, v0, v1
    units += op21c(0x67, 0, field_counter)      # sput v0, counter
    units += [0x000F]
    return dict(regs=2, ins=0, units=units)


def code_invoke_interface(idx, base_type, init_base, iface_add):
    units = []
    units += op21c(0x22, 0, base_type)          # new-instance v0, LBase;
    units += invoke35(0x70, init_base, [0])     # invoke-direct {v0}, LBase.<init>
    units += op21s(0x13, 1, 20)
    units += op21s(0x13, 2, 22)
    units += invoke35(0x72, iface_add, [0, 1, 2])  # invoke-interface {v0,v1,v2}, LAdder.add
    units += [0x030A]                           # move-result v3
    units += [0x030F]                           # return v3
    return dict(regs=4, ins=0, units=units)


def code_neg_int_min():
    # const v0, 0x80000000 ; neg-int v0, v0 ; return v0
    units = op31c(0x14, 0, 0x0000) + [0x8000] + [0x007B] + [0x000F]
    return dict(regs=2, ins=0, units=units)


def code_neg_long_min():
    # const-wide v0, 0x8000000000000000 ; neg-long v0, v0 ; return-wide v0
    units = const_wide_51l(0, 0x8000000000000000) + [0x007D] + [0x0010]
    return dict(regs=2, ins=0, units=units)


def code_ctor():
    return dict(regs=1, ins=1, units=[0x000E])


def code_base_value():
    return dict(regs=1, ins=1, units=const4(0, 5) + [0x000F])


def code_base_add():
    return dict(regs=3, ins=3, units=op23x(0x90, 0, 1, 2) + [0x000F])


def code_derived_value():
    return dict(regs=1, ins=1, units=const4(0, 7) + [0x000F])


def code_call_super(idx):
    units = []
    units += invoke35(0x6F, idx["base_value"], [2])  # invoke-super {v2}, LBase.value
    units += [0x000A]                           # move-result v0
    units += op22b(0xD8, 0, 0, 1)               # add-int/lit8 v0, v0, 1
    units += [0x000F]
    return dict(regs=3, ins=1, units=units)


def code_call_virtual(idx):
    units = []
    units += invoke35(0x6E, idx["base_value"], [1])  # invoke-virtual {v1}, LBase.value
    units += [0x000A]                           # move-result v0
    units += [0x000F]
    return dict(regs=2, ins=1, units=units)


def code_interface_default():
    return dict(regs=1, ins=1, units=op21s(0x13, 0, 9) + [0x000F])


def code_call_interface_default(idx):
    units = []
    units += invoke35(0x6F, idx["iface_default"], [1])  # invoke-super {v1}, LAdder.defaultValue
    units += [0x000A]                           # move-result v0
    units += [0x000F]
    return dict(regs=2, ins=1, units=units)


def code_lambda_call(idx, lambda_type):
    units = []
    units += op21c(0x22, 0, lambda_type)        # new-instance v0, LLambda;
    units += invoke35(0x70, idx["lambda_init"], [0])  # invoke-direct {v0}, <init>
    units += invoke35(0x72, idx["iface_invoke"], [0])  # invoke-interface {v0}, LFunctional.invoke
    units += [0x000C]                           # move-result-object v0
    units += [0x0011]                           # return-object v0
    return dict(regs=1, ins=0, units=units)


def code_lambda_invoke(string_idx):
    units = const_string(0, string_idx) + [0x0011]
    return dict(regs=2, ins=1, units=units)


def code_default_value():
    return dict(regs=1, ins=1, units=op21s(0x13, 0, 11) + [0x000F])


def code_bridge_get(string_idx):
    units = const_string(0, string_idx) + [0x0011]
    return dict(regs=2, ins=1, units=units)


def build():
    strings = set(PRIMITIVES + EXTRA_STRINGS + EXTRA_TYPES)
    for spec in CLASS_SPECS:
        strings.add(spec["name"])
        strings.add(spec["super"])
        strings.update(spec["interfaces"])
        strings.update(spec["direct"])
        strings.update(spec["virtual"])
        strings.update(spec["static_fields"])
        strings.update(spec["instance_fields"])
    for key, (shorty, ret, params) in METHOD_PROTOS.items():
        strings.add(shorty)
        strings.add(ret)
        strings.update(params)
        strings.add(key[1])
        strings.add(key[0])
    for cls, ftype, name in FIELDS:
        strings.add(cls)
        strings.add(ftype)
        strings.add(name)
    strings.add("LNative;")
    strings = sorted(strings)
    sidx = {value: i for i, value in enumerate(strings)}

    types = set(PRIMITIVES + EXTRA_TYPES)
    for spec in CLASS_SPECS:
        types.add(spec["name"])
        types.add(spec["super"])
        types.update(spec["interfaces"])
    for key, (shorty, ret, params) in METHOD_PROTOS.items():
        types.add(ret)
        types.update(params)
    for cls, ftype, name in FIELDS:
        types.add(cls)
        types.add(ftype)
    types = sorted(types, key=lambda value: sidx[value])
    tidx = {value: i for i, value in enumerate(types)}

    # Prototypes sorted by (return type index, parameter type indices).
    proto_map = {}
    for shorty, ret, params in METHOD_PROTOS.values():
        key = (shorty, ret, tuple(params))
        proto_map[key] = None
    protos = sorted(proto_map.keys(), key=lambda item: (tidx[item[1]], tuple(tidx[p] for p in item[2])))
    proto_index = {key: i for i, key in enumerate(protos)}

    method_proto = {}
    for key, (shorty, ret, params) in METHOD_PROTOS.items():
        method_proto[key] = proto_index[(shorty, ret, tuple(params))]

    # Method ids sorted by (class_idx, name_idx, proto_idx).
    method_keys = sorted(METHOD_PROTOS.keys(), key=lambda key: (tidx[key[0]], sidx[key[1]], method_proto[key]))
    midx = {key: i for i, key in enumerate(method_keys)}

    # Field ids sorted by (class_idx, name_idx, type_idx).
    fields = sorted(FIELDS, key=lambda item: (tidx[item[0]], sidx[item[2]], tidx[item[1]]))
    fidx = {(cls, name): i for i, (cls, ftype, name) in enumerate(fields)}

    # Code items.
    field_x = fidx[("LTest;", "x")]
    field_counter = fidx[("LTest;", "counter")]
    code = {
        ("LTest;", "add"): code_add(),
        ("LTest;", "fact"): code_fact({"fact": midx[("LTest;", "fact")]}),
        ("LTest;", "useNative"): code_use_native({"twice": midx[("LNative;", "twice")]}),
        ("LTest;", "sumArray"): code_sum_array({}, tidx["[I"]),
        ("LTest;", "tryDiv"): code_try_div({}, tidx["Ljava/lang/ArithmeticException;"]),
        ("LTest;", "returnString"): code_return_string({}, sidx["hello"]),
        ("LTest;", "<init>"): code_init({}, field_x),
        ("LTest;", "getX"): code_get_x({}, field_x),
        ("LTest;", "setX"): code_set_x({}, field_x),
        ("LTest;", "instanceValue"): code_instance_value(
            {"<init>": midx[("LTest;", "<init>")], "getX": midx[("LTest;", "getX")]},
            tidx["LTest;"],
        ),
        ("LTest;", "switchPacked"): code_switch({}, False),
        ("LTest;", "switchSparse"): code_switch({}, True),
        ("LTest;", "throwCatch"): code_throw_catch({}, tidx["LTest;"]),
        ("LTest;", "rangeSum"): code_range_sum({"add": midx[("LTest;", "add")]}),
        ("LTest;", "filled"): code_filled({}, tidx["[I"]),
        ("LTest;", "longMath"): code_long_math({}),
        ("LTest;", "doubleMath"): code_double_math({}),
        ("LTest;", "cmpFloat"): code_cmp_float({}),
        ("LTest;", "cmpDouble"): code_cmp_double({}),
        ("LTest;", "castFail"): code_cast_fail(
            {}, tidx["LTest;"], tidx["Ljava/lang/String;"],
            tidx["Ljava/lang/ClassCastException;"]),
        ("LTest;", "bumpCounter"): code_bump_counter({}, field_counter),
        ("LTest;", "invokeInterface"): code_invoke_interface(
            {},
            tidx["LBase;"],
            midx[("LBase;", "<init>")],
            midx[("LAdder;", "add")],
        ),
        ("LTest;", "negIntMin"): code_neg_int_min(),
        ("LTest;", "negLongMin"): code_neg_long_min(),
        ("LBase;", "<init>"): code_ctor(),
        ("LBase;", "value"): code_base_value(),
        ("LBase;", "add"): code_base_add(),
        ("LDerived;", "<init>"): code_ctor(),
        ("LDerived;", "value"): code_derived_value(),
        ("LDerived;", "callSuper"): code_call_super({"base_value": midx[("LBase;", "value")]}),
        ("LDerived;", "callVirtual"): code_call_virtual({"base_value": midx[("LBase;", "value")]}),
        ("LDerived;", "callInterfaceDefault"): code_call_interface_default(
            {"iface_default": midx[("LAdder;", "defaultValue")]}),
        ("LAdder;", "defaultValue"): code_interface_default(),
        ("LTest;", "lambdaCall"): code_lambda_call(
            {"lambda_init": midx[("LLambda;", "<init>")],
             "iface_invoke": midx[("LFunctional;", "invoke")]},
            tidx["LLambda;"],
        ),
        ("LLambda;", "<init>"): code_ctor(),
        ("LLambda;", "invoke"): code_lambda_invoke(sidx["lambda"]),
        ("LDefaults;", "defaultValue"): code_default_value(),
        ("LDefaultImpl;", "<init>"): code_ctor(),
        ("LBridge;", "<init>"): code_ctor(),
        ("LBridge;", "get"): code_bridge_get(sidx["bridge"]),
        ("LLambdaNative;", "<init>"): code_ctor(),
        ("LCustomImpl;", "<init>"): code_ctor(),
    }

    # Table sizes for data offset.
    off = 0x70
    string_ids_off = off
    off += 4 * len(strings)
    off = (off + 3) & ~3
    type_ids_off = off
    off += 4 * len(types)
    off = (off + 3) & ~3
    proto_ids_off = off
    off += 12 * len(protos)
    off = (off + 3) & ~3
    field_ids_off = off
    off += 8 * len(fields)
    off = (off + 3) & ~3
    method_ids_off = off
    off += 8 * len(method_keys)
    off = (off + 3) & ~3
    class_defs_off = off
    off += 32 * len(CLASS_SPECS)
    off = (off + 3) & ~3
    data_off = off

    blob = bytearray()

    # String data.
    string_data_offsets = []
    for value in strings:
        string_data_offsets.append(data_off + len(blob))
        blob += uleb(len(value))
        blob += value.encode("utf-8") + b"\x00"

    # Type lists for proto parameters.
    proto_params_off = []
    for shorty, ret, params in protos:
        if not params:
            proto_params_off.append(0)
            continue
        align(blob, 4)
        proto_params_off.append(data_off + len(blob))
        blob += u4(len(params))
        for ptype in params:
            blob += u2(tidx[ptype])

    # Type lists for class interfaces.
    interface_list_off = {}
    for spec in CLASS_SPECS:
        if not spec["interfaces"]:
            continue
        align(blob, 4)
        interface_list_off[spec["name"]] = data_off + len(blob)
        blob += u4(len(spec["interfaces"]))
        for iface in spec["interfaces"]:
            blob += u2(tidx[iface])

    # Code items.
    code_offsets = {}
    for key, info in code.items():
        align(blob, 4)
        code_offsets[key] = data_off + len(blob)
        units = info["units"]
        tries = info.get("tries", [])
        blob += u2(info["regs"]) + u2(info["ins"]) + u2(0) + u2(len(tries))
        blob += u4(0) + u4(len(units))
        for unit in units:
            blob += u2(unit)
        if tries and (len(units) & 1):
            blob += u2(0)
        for start, count, handler_off in tries:
            blob += u4(start) + u2(count) + u2(handler_off)
        if tries:
            blob += info["handlers"]

    # Class data items.
    class_data_off = {}
    for spec in CLASS_SPECS:
        cls = spec["name"]
        entry = bytearray()
        static_fields = sorted((fidx[(cls, name)], 0x0009) for name in spec["static_fields"])
        instance_fields = sorted((fidx[(cls, name)], 0x0001) for name in spec["instance_fields"])
        entry += uleb(len(static_fields))
        entry += uleb(len(instance_fields))
        direct = sorted((midx[(cls, name)], name) for name in spec["direct"])
        virtual = sorted((midx[(cls, name)], name) for name in spec["virtual"])
        entry += uleb(len(direct)) + uleb(len(virtual))
        prev = 0
        for index, flags in static_fields:
            entry += uleb(index - prev) + uleb(flags)
            prev = index
        prev = 0
        for index, flags in instance_fields:
            entry += uleb(index - prev) + uleb(flags)
            prev = index
        prev = 0
        for index, name in direct:
            if spec["flags"] & 0x0200:
                flags = 0x0401
            elif name == "<init>":
                flags = 0x0001
            else:
                flags = 0x0009
            offset = code_offsets.get((cls, name), 0)
            entry += uleb(index - prev) + uleb(flags) + uleb(offset)
            prev = index
        prev = 0
        for index, name in virtual:
            offset = code_offsets.get((cls, name), 0)
            if spec["flags"] & 0x0200:
                flags = 0x0001 if offset != 0 else 0x0401
            else:
                flags = 0x0001
            entry += uleb(index - prev) + uleb(flags) + uleb(offset)
            prev = index
        align(blob, 4)
        class_data_off[cls] = data_off + len(blob)
        blob += entry
    align(blob, 4)

    file_size = data_off + len(blob)

    # Tables.
    header = bytearray(0x70)
    header[0:8] = b"dex\n035\x00"
    header[32:36] = u4(file_size)
    header[36:40] = u4(0x70)
    header[40:44] = u4(0x12345678)
    header[56:60] = u4(len(strings))
    header[60:64] = u4(string_ids_off)
    header[64:68] = u4(len(types))
    header[68:72] = u4(type_ids_off)
    header[72:76] = u4(len(protos))
    header[76:80] = u4(proto_ids_off)
    header[80:84] = u4(len(fields))
    header[84:88] = u4(field_ids_off)
    header[88:92] = u4(len(method_keys))
    header[92:96] = u4(method_ids_off)
    header[96:100] = u4(len(CLASS_SPECS))
    header[100:104] = u4(class_defs_off)
    header[104:108] = u4(len(blob))
    header[108:112] = u4(data_off)

    out = bytearray()
    out += header
    for offset in string_data_offsets:
        out += u4(offset)
    align(out, 4)
    for value in types:
        out += u4(sidx[value])
    align(out, 4)
    for i, (shorty, ret, params) in enumerate(protos):
        out += u4(sidx[shorty]) + u4(tidx[ret]) + u4(proto_params_off[i])
    align(out, 4)
    for cls, ftype, name in fields:
        out += u2(tidx[cls]) + u2(tidx[ftype]) + u4(sidx[name])
    align(out, 4)
    for cls, name in method_keys:
        out += u2(tidx[cls]) + u2(method_proto[(cls, name)]) + u4(sidx[name])
    align(out, 4)
    for spec in CLASS_SPECS:
        interfaces = interface_list_off.get(spec["name"], 0)
        out += u4(tidx[spec["name"]]) + u4(spec["flags"]) + u4(tidx[spec["super"]]) + u4(interfaces)
        out += u4(NO_INDEX) + u4(0) + u4(class_data_off[spec["name"]]) + u4(0)
    assert len(out) == data_off, (len(out), data_off)
    out += blob
    assert len(out) == file_size
    return bytes(out)


if __name__ == "__main__":
    target = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "fixture.dex")
    data = build()
    with open(target, "wb") as handle:
        handle.write(data)
    print(f"fixture written: {target} ({len(data)} bytes)")
