#!/usr/bin/env python3
"""Builds a tiny Java 5 class file used by the Tachianime bjvm bridge probe.

The class `TjvmProbe` declares real bytecode (`<init>`, `add(II)I`), native
methods (`nativeTwice(I)I`, `nativeGreet()String`, `nativeJoin(String,int)String`)
and two fields (`value`, `staticValue`). It is emitted by hand because the CI
runner does not ship javac; the class file is standard JVMS format (major 49).
"""
import struct
import sys


def u2(v):
    return struct.pack(">H", v & 0xFFFF)


def u4(v):
    return struct.pack(">I", v & 0xFFFFFFFF)


def utf8(s):
    raw = s.encode("utf-8")
    return b"\x01" + u2(len(raw)) + raw


def cls(idx):
    return b"\x07" + u2(idx)


def nat(name_idx, desc_idx):
    return b"\x0c" + u2(name_idx) + u2(desc_idx)


def methodref(cls_idx, nat_idx):
    return b"\x0a" + u2(cls_idx) + u2(nat_idx)


def code_attr(name_idx, max_stack, max_locals, code):
    body = u2(max_stack) + u2(max_locals) + u4(len(code)) + code + u2(0) + u2(0)
    return u2(name_idx) + u4(len(body)) + body


def build():
    cp = []
    cp.append(utf8("TjvmProbe"))          # 1
    cp.append(cls(1))                     # 2
    cp.append(utf8("java/lang/Object"))   # 3
    cp.append(cls(3))                     # 4
    cp.append(utf8("<init>"))             # 5
    cp.append(utf8("()V"))                # 6
    cp.append(nat(5, 6))                  # 7
    cp.append(methodref(4, 7))            # 8
    cp.append(utf8("Code"))               # 9
    cp.append(utf8("add"))                # 10
    cp.append(utf8("(II)I"))              # 11
    cp.append(utf8("nativeTwice"))        # 12
    cp.append(utf8("(I)I"))               # 13
    cp.append(utf8("nativeGreet"))        # 14
    cp.append(utf8("()Ljava/lang/String;"))  # 15
    cp.append(utf8("nativeJoin"))         # 16
    cp.append(utf8("(Ljava/lang/String;I)Ljava/lang/String;"))  # 17
    cp.append(utf8("value"))              # 18
    cp.append(utf8("I"))                  # 19
    cp.append(utf8("staticValue"))        # 20
    cp.append(utf8("SourceFile"))         # 21
    cp.append(utf8("TjvmProbe.java"))     # 22

    out = bytearray()
    out += b"\xca\xfe\xba\xbe" + u2(0) + u2(49)
    out += u2(len(cp) + 1) + b"".join(cp)
    out += u2(0x0021)  # public super
    out += u2(2) + u2(4)  # this, super
    out += u2(0)  # interfaces

    # fields
    out += u2(2)
    out += u2(0x0001) + u2(18) + u2(19) + u2(0)  # value
    out += u2(0x0009) + u2(20) + u2(19) + u2(0)  # staticValue

    # methods
    methods = []
    # <init>: aload_0; invokespecial #8; return
    init_code = b"\x2a\xb7\x00\x08\xb1"
    methods.append(u2(0x0001) + u2(5) + u2(6) + u2(1) + code_attr(9, 1, 1, init_code))
    # add: iload_0; iload_1; iadd; ireturn
    add_code = b"\x1a\x1b\x60\xac"
    methods.append(u2(0x0009) + u2(10) + u2(11) + u2(1) + code_attr(9, 2, 2, add_code))
    # native methods: ACC_PUBLIC | ACC_STATIC | ACC_NATIVE etc.
    methods.append(u2(0x0109) + u2(12) + u2(13) + u2(0))
    methods.append(u2(0x0101) + u2(14) + u2(15) + u2(0))
    methods.append(u2(0x0109) + u2(16) + u2(17) + u2(0))
    out += u2(len(methods)) + b"".join(methods)

    # class attributes: SourceFile
    out += u2(1) + u2(21) + u4(2) + u2(22)
    return bytes(out)


if __name__ == "__main__":
    target = sys.argv[1] if len(sys.argv) > 1 else "TjvmProbe.class"
    data = build()
    with open(target, "wb") as handle:
        handle.write(data)
    print(f"wrote {target} ({len(data)} bytes)")
