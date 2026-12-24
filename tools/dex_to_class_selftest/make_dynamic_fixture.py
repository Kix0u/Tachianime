#!/usr/bin/env python3
"""Builds a small DEX 039 image exercising the dynamic-invocation opcodes.

The fixture declares one class ``LDyn;`` with methods using:
  * ``const-method-type``  (0xff)  in ``constType``
  * ``const-method-handle``(0xfe)  in ``constHandle``
  * ``invoke-polymorphic`` (0xfa)  in ``poly``
  * ``invoke-polymorphic/range`` (0xfb) in ``polyRange``

It exists only for the DexToClass self-test (see ``dynamic_opcode_test.py``).
"""

import os
import struct
import sys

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


def u2(value):
    return struct.pack("<H", value & 0xFFFF)


def u4(value):
    return struct.pack("<I", value & 0xFFFFFFFF)


def align(blob, boundary):
    while len(blob) % boundary:
        blob.append(0)


def build(include_unsupported=False):
    # (class, name, shorty, return, params)
    method_specs = [
        ("Ljava/lang/Object;", "<init>", "V", "V", ()),
        ("Ljava/lang/invoke/MethodHandle;", "invokeExact", "LL",
         "Ljava/lang/Object;", ("Ljava/lang/Object;",)),
        ("LDyn;", "<init>", "V", "V", ()),
        ("LDyn;", "constHandle", "L", "Ljava/lang/Object;", ()),
        ("LDyn;", "constType", "V", "V", ()),
        ("LDyn;", "helper", "V", "V", ()),
        ("LDyn;", "poly", "LLL", "Ljava/lang/Object;",
         ("Ljava/lang/invoke/MethodHandle;", "Ljava/lang/String;")),
        ("LDyn;", "polyRange", "LLL", "Ljava/lang/Object;",
         ("Ljava/lang/invoke/MethodHandle;", "Ljava/lang/String;")),
    ]
    if include_unsupported:
        # Methods used to verify the explicit "Unimplemented DEX opcode" stub message.
        method_specs += [
            ("LDyn;", "custom", "V", "V", ()),
            ("LDyn;", "badOpcode", "V", "V", ()),
        ]

    # Extra proto (not attached to any method_id) used by const-method-type.
    extra_protos = [
        ("VI", "V", ("I",)),
        ("LL", "Ljava/lang/Object;", ("Ljava/lang/String;",)),
    ]

    strings = {"V", "I", "L", "()V", "LDyn;", "Ljava/lang/Object;", "Ljava/lang/String;",
               "Ljava/lang/invoke/MethodHandle;"}
    all_protos = list(extra_protos)
    for cls, name, shorty, ret, params in method_specs:
        strings.update([cls, name, shorty, ret])
        strings.update(params)
        all_protos.append((shorty, ret, params))
    for shorty, ret, params in extra_protos:
        strings.update([shorty, ret])
        strings.update(params)
    strings = sorted(strings)
    sidx = {value: i for i, value in enumerate(strings)}

    types = sorted({"V", "I", "LDyn;", "Ljava/lang/Object;", "Ljava/lang/String;",
                    "Ljava/lang/invoke/MethodHandle;"}, key=lambda value: sidx[value])
    tidx = {value: i for i, value in enumerate(types)}

    proto_keys = {key: None for key in all_protos}
    protos = sorted(proto_keys.keys(),
                    key=lambda item: (tidx[item[1]], tuple(tidx[p] for p in item[2])))
    pidx = {key: i for i, key in enumerate(protos)}
    method_proto = {
        (cls, name): pidx[(shorty, ret, params)]
        for cls, name, shorty, ret, params in method_specs
    }
    proto_of = {key: i for i, key in enumerate(protos)}

    method_keys = sorted(
        [(cls, name) for cls, name, _s, _r, _p in method_specs],
        key=lambda key: (tidx[key[0]], sidx[key[1]], method_proto[key]),
    )
    midx = {key: i for i, key in enumerate(method_keys)}

    proto_i_void = proto_of[("VI", "V", ("I",))]
    proto_obj = proto_of[("L", "Ljava/lang/Object;", ())]
    proto_str_obj = proto_of[("LL", "Ljava/lang/Object;", ("Ljava/lang/String;",))]
    proto_poly = proto_of[("LLL", "Ljava/lang/Object;",
                           ("Ljava/lang/invoke/MethodHandle;", "Ljava/lang/String;"))]

    helper_idx = midx[("LDyn;", "helper")]
    invoke_exact_idx = midx[("Ljava/lang/invoke/MethodHandle;", "invokeExact")]
    object_init_idx = midx[("Ljava/lang/Object;", "<init>")]

    # regs, ins, units
    code = {
        ("LDyn;", "constType"): (1, 0, [
            (0x00 << 8) | 0xFF, proto_i_void,   # const-method-type v0, (I)V
            0x000E,                             # return-void
        ]),
        ("LDyn;", "constHandle"): (1, 0, [
            (0x00 << 8) | 0xFE, 0,              # const-method-handle v0, #0
            0x0011,                             # return-object v0
        ]),
        ("LDyn;", "poly"): (3, 2, [
            # invoke-polymorphic {v1, v2}, MethodHandle.invokeExact, (String)Object
            (2 << 12) | (0 << 8) | 0xFA, invoke_exact_idx, 0x0021, proto_str_obj,
            0x000C,                             # move-result-object v0
            0x0011,                             # return-object v0
        ]),
        ("LDyn;", "polyRange"): (3, 2, [
            # invoke-polymorphic/range {v1 .. v2}, MethodHandle.invokeExact, (String)Object
            (2 << 8) | 0xFB, invoke_exact_idx, 0x0001, proto_str_obj,
            0x000C,                             # move-result-object v0
            0x0011,                             # return-object v0
        ]),
        ("LDyn;", "helper"): (0, 0, [0x000E]),
        ("LDyn;", "<init>"): (1, 1, [
            (1 << 12) | 0x70, object_init_idx, 0x0000,  # invoke-direct {v0}, Object.<init>
            0x000E,
        ]),
        ("Ljava/lang/Object;", "<init>"): None,  # external reference only, no class_def
        ("Ljava/lang/invoke/MethodHandle;", "invokeExact"): None,
    }
    if include_unsupported:
        code[("LDyn;", "custom")] = (1, 0, [
            # invoke-custom {v0}, call_site@0 (unsupported: explicit stub expected)
            (1 << 12) | 0xFC, 0, 0x0000,
            0x000E,
        ])
        code[("LDyn;", "badOpcode")] = (0, 0, [
            0x003E,   # unused/invalid DEX opcode 0x3e
            0x000E,
        ])

    # Layout.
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
    method_ids_off = off
    off += 8 * len(method_keys)
    off = (off + 3) & ~3
    class_defs_off = off
    off += 32
    off = (off + 3) & ~3
    data_off = off

    blob = bytearray()

    string_data_offsets = []
    first_string_data = None
    for value in strings:
        if first_string_data is None:
            first_string_data = data_off + len(blob)
        string_data_offsets.append(data_off + len(blob))
        encoded = value.encode("utf-8")
        blob += uleb(len(encoded)) + encoded + b"\x00"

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

    code_offsets = {}
    first_code_off = None
    for cls, name in method_keys:
        info = code.get((cls, name))
        if info is None:
            continue
        align(blob, 4)
        regs, ins, units = info
        if first_code_off is None:
            first_code_off = data_off + len(blob)
        code_offsets[(cls, name)] = data_off + len(blob)
        blob += u2(regs) + u2(ins) + u2(0) + u2(0)
        blob += u4(0) + u4(len(units))
        for unit in units:
            blob += u2(unit)

    # Method handles table: one entry, invoke-static LDyn;.helper()V.
    align(blob, 4)
    method_handles_off = data_off + len(blob)
    blob += u2(0x0004) + u2(0) + u2(helper_idx) + u2(0)

    # Class data for LDyn;.
    align(blob, 4)
    class_data_off = data_off + len(blob)
    owned = sorted((midx[("LDyn;", name)], name) for cls, name in method_keys if cls == "LDyn;")
    entry = bytearray()
    entry += uleb(0) + uleb(0) + uleb(len(owned)) + uleb(0)
    prev = 0
    for index, name in owned:
        flags = 0x10001 if name == "<init>" else 0x0009
        entry += uleb(index - prev) + uleb(flags) + uleb(code_offsets[("LDyn;", name)])
        prev = index
    blob += entry

    # Map list (the converter reads method_handle_item through it).
    align(blob, 4)
    map_off = data_off + len(blob)
    map_items = [
        (0x0000, 1, 0),                       # header_item
        (0x0001, len(strings), string_ids_off),
        (0x0002, len(types), type_ids_off),
        (0x0003, len(protos), proto_ids_off),
        (0x0006, 1, class_defs_off),           # class_def_item
        (0x0008, 1, method_handles_off),       # method_handle_item
        (0x1000, 1, map_off),                  # map_list
        (0x2000, 1, class_data_off),           # class_data_item
        (0x2001, len(code_offsets), first_code_off or 0),
        (0x2002, len(strings), first_string_data or 0),
    ]
    blob += u4(len(map_items))
    for item_type, size, item_off in map_items:
        blob += u2(item_type) + u2(0) + u4(size) + u4(item_off)
    align(blob, 4)

    file_size = data_off + len(blob)

    header = bytearray(0x70)
    header[0:8] = b"dex\n039\x00"
    header[32:36] = u4(file_size)
    header[36:40] = u4(0x70)
    header[40:44] = u4(0x12345678)
    header[52:56] = u4(map_off)
    header[56:60] = u4(len(strings))
    header[60:64] = u4(string_ids_off)
    header[64:68] = u4(len(types))
    header[68:72] = u4(type_ids_off)
    header[72:76] = u4(len(protos))
    header[76:80] = u4(proto_ids_off)
    header[80:84] = u4(0)
    header[84:88] = u4(0)
    header[88:92] = u4(len(method_keys))
    header[92:96] = u4(method_ids_off)
    header[96:100] = u4(1)
    header[100:104] = u4(class_defs_off)
    header[104:108] = u4(len(blob))
    header[108:112] = u4(data_off)

    out = bytearray()
    out += header
    for item in string_data_offsets:
        out += u4(item)
    align(out, 4)
    for value in types:
        out += u4(sidx[value])
    align(out, 4)
    for i, (shorty, ret, params) in enumerate(protos):
        out += u4(sidx[shorty]) + u4(tidx[ret]) + u4(proto_params_off[i])
    align(out, 4)
    for cls, name in method_keys:
        out += u2(tidx[cls]) + u2(method_proto[(cls, name)]) + u4(sidx[name])
    align(out, 4)
    # class_def_item for LDyn;
    out += u4(tidx["LDyn;"]) + u4(0x0001) + u4(tidx["Ljava/lang/Object;"])
    out += u4(0) + u4(NO_INDEX) + u4(0) + u4(class_data_off) + u4(0)
    assert len(out) == data_off, (len(out), data_off)
    out += blob
    assert len(out) == file_size
    return bytes(out)


if __name__ == "__main__":
    target = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "dynamic.dex")
    payload = build()
    with open(target, "wb") as handle:
        handle.write(payload)
    print(f"dynamic fixture written: {target} ({len(payload)} bytes)")
