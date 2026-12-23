#!/usr/bin/env python3
"""Builds a small synthetic DEX image used by the C self-test of CDalvikVM."""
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


def op11x(op, a):
    return [(a << 8) | (op & 0xFF)]


def const4(a, value):
    return [(((value & 0xF) << 12) | ((a & 0xF) << 8) | 0x12)]


# Fixture description --------------------------------------------------------

STRINGS = [
    "LTest;", "Ljava/lang/Object;", "V", "I", "Ljava/lang/String;", "LNative;", "[I",
    "Ljava/lang/ArithmeticException;", "LTest;",
    "<init>", "add", "fact", "useNative", "sumArray", "tryDiv", "returnString",
    "instanceValue", "twice", "getX", "setX", "x", "hello",
    "V", "III", "II", "I", "L", "VI",
]
TYPES = [
    "LTest;", "Ljava/lang/Object;", "V", "I", "Ljava/lang/String;", "LNative;", "[I",
    "Ljava/lang/ArithmeticException;",
]
PROTOS = [
    ("V", "V", []),
    ("III", "I", [("I",), ("I",)]),
    ("II", "I", [("I",)]),
    ("I", "I", []),
    ("L", "Ljava/lang/String;", []),
    ("VI", "V", [("I",)]),
]
FIELDS = [("LTest;", "I", "x")]

# (class, name, proto index)
METHODS = [
    ("LTest;", "add", 1),
    ("LTest;", "fact", 2),
    ("LTest;", "useNative", 2),
    ("LTest;", "sumArray", 3),
    ("LTest;", "tryDiv", 1),
    ("LTest;", "returnString", 4),
    ("LTest;", "<init>", 0),
    ("LTest;", "getX", 3),
    ("LTest;", "setX", 5),
    ("LTest;", "instanceValue", 3),
    ("LNative;", "twice", 2),
]

ADD_IDX, FACT_IDX, NATIVE_IDX, SUM_IDX, TRY_IDX, STR_IDX, INIT_IDX = range(7)
GETX_IDX, SETX_IDX, INSTANCE_IDX, TWICE_IDX = 7, 8, 9, 10
FIELD_X_IDX = 0


def code_add():
    return dict(regs=2, ins=2, units=op23x(0x90, 0, 0, 1) + op11x(0x0F, 0))


def code_fact():
    units = []
    units += const4(0, 1)                       # v0 = 1
    units += [0x023D, 10]                       # if-lez v2, +10
    units += op22b(0xD8, 1, 2, -1)              # v1 = v2 - 1
    units += invoke35(0x71, FACT_IDX, [1])      # fact(v1)
    units += [0x010A]                           # move-result v1
    units += op23x(0x92, 0, 2, 1)               # v0 = v2 * v1
    units += [0x000F]                           # return v0
    return dict(regs=3, ins=1, units=units)


def code_use_native():
    units = []
    units += invoke35(0x71, TWICE_IDX, [0])
    units += [0x000A]
    units += [0x000F]
    return dict(regs=1, ins=1, units=units)


def code_sum_array(array_type):
    units = []
    units += const4(0, 3)                       # v0 = 3
    units += op22c(0x23, 1, 0, array_type)      # new-array v1, v0, [I
    units += op21c(0x13, 2, 10)                 # const/16 v2, 10
    units += const4(3, 0)                       # v3 = 0
    units += op23x(0x4B, 2, 1, 3)               # aput v2, v1, v3
    units += op21c(0x13, 2, 20)                 # const/16 v2, 20
    units += [0x1312]                           # v3 = 1
    units += op23x(0x4B, 2, 1, 3)
    units += op21c(0x13, 2, 12)                 # const/16 v2, 12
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


def code_try_div(arith_type):
    units = []
    units += op23x(0x93, 0, 1, 2)               # div-int v0, v1, v2
    units += [0x000F]                           # return v0
    units += [0x000D]                           # move-exception v0
    units += const4(0, -1)                      # v0 = -1
    units += [0x000F]
    handler = sleb(1) + uleb(arith_type) + uleb(3)  # catch ArithmeticException -> pc 3
    tries = [(0, 2, 0)]
    return dict(regs=3, ins=2, units=units, tries=tries, handlers=handler)


def code_return_string(hello_string):
    units = op21c(0x1A, 0, hello_string) + [0x0011]
    return dict(regs=1, ins=0, units=units)


def code_init():
    units = const4(0, 7) + op22c(0x59, 0, 1, FIELD_X_IDX) + [0x000E]
    return dict(regs=2, ins=1, units=units)


def code_get_x():
    units = op22c(0x52, 0, 0, FIELD_X_IDX) + [0x000F]
    return dict(regs=1, ins=1, units=units)


def code_set_x():
    units = op22c(0x59, 1, 0, FIELD_X_IDX) + [0x000E]
    return dict(regs=2, ins=2, units=units)


def code_instance_value(test_type):
    units = []
    units += op21c(0x22, 0, test_type)          # new-instance v0, LTest;
    units += invoke35(0x70, INIT_IDX, [0])      # invoke-direct {v0}, <init>
    units += invoke35(0x6E, GETX_IDX, [0])      # invoke-virtual {v0}, getX
    units += [0x000A]                           # move-result v0
    units += [0x000F]
    return dict(regs=2, ins=0, units=units)


def build():
    strings = sorted(set(STRINGS))
    sidx = {value: i for i, value in enumerate(strings)}
    types = sorted(set(TYPES), key=lambda value: sidx[value])
    tidx = {value: i for i, value in enumerate(types)}
    code = {
        ADD_IDX: code_add(),
        FACT_IDX: code_fact(),
        NATIVE_IDX: code_use_native(),
        SUM_IDX: code_sum_array(tidx["[I"]),
        TRY_IDX: code_try_div(tidx["Ljava/lang/ArithmeticException;"]),
        STR_IDX: code_return_string(sidx["hello"]),
        INIT_IDX: code_init(),
        GETX_IDX: code_get_x(),
        SETX_IDX: code_set_x(),
        INSTANCE_IDX: code_instance_value(tidx["LTest;"]),
    }

    # Proto table with parameter type lists
    protos = []
    proto_index = {}
    for shorty, ret, params in PROTOS:
        params_flat = [t for (t,) in params]
        key = (shorty, ret, tuple(params_flat))
        if key in proto_index:
            continue
        proto_index[key] = len(protos)
        protos.append(key)
    method_proto = []
    for cls, name, pidx in METHODS:
        shorty, ret, params = PROTOS[pidx]
        method_proto.append(proto_index[(shorty, ret, tuple(t for (t,) in params))])

    # Table sizes for data offset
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
    off += 8 * len(FIELDS)
    off = (off + 3) & ~3
    method_ids_off = off
    off += 8 * len(METHODS)
    off = (off + 3) & ~3
    class_defs_off = off
    off += 32 * 1
    off = (off + 3) & ~3
    data_off = off

    blob = bytearray()

    # String data
    string_data_offsets = []
    for value in strings:
        string_data_offsets.append(data_off + len(blob))
        blob += uleb(len(value))
        blob += value.encode("utf-8") + b"\x00"

    # Type lists for proto parameters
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

    # Code items
    code_offsets = {}
    for midx, info in code.items():
        align(blob, 4)
        code_offsets[midx] = data_off + len(blob)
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

    # Class data for LTest
    def encoded_method(diff, flags, code_off):
        return uleb(diff) + uleb(flags) + uleb(code_off)

    class_data = bytearray()
    direct = [ADD_IDX, FACT_IDX, NATIVE_IDX, SUM_IDX, TRY_IDX, STR_IDX, INIT_IDX, INSTANCE_IDX]
    virtual = [GETX_IDX, SETX_IDX]
    class_data += uleb(0)            # static fields
    class_data += uleb(1)            # instance fields
    class_data += uleb(len(direct)) + uleb(len(virtual))
    class_data += uleb(0) + uleb(0x1)  # field x, public
    prev = 0
    for midx in direct:
        flags = 0x0009 if midx != INIT_IDX else 0x0001
        class_data += encoded_method(midx - prev, flags, code_offsets[midx])
        prev = midx
    prev = 0
    for midx in virtual:
        class_data += encoded_method(midx - prev, 0x0001, code_offsets[midx])
        prev = midx
    class_data_off = data_off + len(blob)
    blob += class_data
    align(blob, 4)

    file_size = data_off + len(blob)

    # Tables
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
    header[80:84] = u4(len(FIELDS))
    header[84:88] = u4(field_ids_off)
    header[88:92] = u4(len(METHODS))
    header[92:96] = u4(method_ids_off)
    header[96:100] = u4(1)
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
    for cls, ftype, name in FIELDS:
        out += u2(tidx[cls]) + u2(tidx[ftype]) + u4(sidx[name])
    align(out, 4)
    for i, (cls, name, _pidx) in enumerate(METHODS):
        out += u2(tidx[cls]) + u2(method_proto[i]) + u4(sidx[name])
    align(out, 4)
    out += u4(tidx["LTest;"]) + u4(0x1) + u4(tidx["Ljava/lang/Object;"]) + u4(0)
    out += u4(NO_INDEX) + u4(0) + u4(class_data_off) + u4(0)
    assert len(out) == data_off
    out += blob
    assert len(out) == file_size
    return bytes(out)


if __name__ == "__main__":
    target = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "fixture.dex")
    data = build()
    with open(target, "wb") as handle:
        handle.write(data)
    print(f"fixture written: {target} ({len(data)} bytes)")
