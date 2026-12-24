#!/usr/bin/env python3
"""Full DEX -> JAR coverage check for the Tachianime DexToClass translator.

For every supplied DEX image (one or several ``classes*.dex`` files) the tool
runs the real C translator (``dex_to_jar_convert_multi`` from
``TachianimeKit/Sources/CDalvikVM/DexToClass.c``) into one unified JAR, then
verifies that:

  * the JAR is a valid ZIP archive (CRC check on every entry);
  * 100 % of the ``class_defs`` declared by every DEX image are present as
    exact ``<internal>.class`` entries (descriptor without leading ``L`` and
    trailing ``;``);
  * no entry name is malformed (leading ``L``, trailing ``;``, ``.class.class``
    or duplicate) and every entry is reachable from a DEX descriptor;
  * every ``.class`` file is structurally valid: cafe babe magic, complete
    constant pool, access flags, this/super classes, interfaces, fields,
    methods, ``Code`` attributes and class attributes all parse within bounds
    and the file has no trailing bytes;
  * the main extension classes (``ExtensionGenerated`` and the concrete
    source class, e.g. ``AnimeSama``) are present;
  * DEX ``code_item`` payloads are scanned for undefined opcodes and for
    invoke-custom (0xfc/0xfd), which still requires invokedynamic support;
    invoke-polymorphic (0xfa/0xfb) and const-method-handle/type (0xfe/0xff)
    are lowered by the translator.

``javap`` is used for an extra disassembly pass when it is available; when it
is not installed, the output states that the built-in Python class-file
structural validator is used instead.
"""

import argparse
import glob
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
CC = os.environ.get("CC", "cc")
USER_TAG = str(os.getuid()) if hasattr(os, "getuid") else (os.environ.get("USER") or "user")
DEFAULT_WORK_DIR = os.path.join(tempfile.gettempdir(), "tachianime-dex-coverage-%s" % USER_TAG)
DEX_SOURCE = os.path.join(ROOT, "TachianimeKit", "Sources", "CDalvikVM", "DexToClass.c")
DEX_HEADER_DIR = os.path.join(ROOT, "TachianimeKit", "Sources", "CDalvikVM")

HARNESS_C = r"""
#include "DexToClass.h"
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: %s <out.jar> <classes.dex> [...]\n", argv[0]);
        return 2;
    }
    size_t count = (size_t)(argc - 2);
    const uint8_t **images = (const uint8_t **)calloc(count, sizeof(uint8_t *));
    size_t *sizes = (size_t *)calloc(count, sizeof(size_t));
    if (!images || !sizes) return 3;
    for (size_t i = 0; i < count; i++) {
        FILE *f = fopen(argv[i + 2], "rb");
        if (!f) {
            fprintf(stderr, "cannot open %s\n", argv[i + 2]);
            return 4;
        }
        fseek(f, 0, SEEK_END);
        long n = ftell(f);
        fseek(f, 0, SEEK_SET);
        if (n <= 0) {
            fclose(f);
            fprintf(stderr, "empty DEX %s\n", argv[i + 2]);
            return 5;
        }
        uint8_t *buf = (uint8_t *)malloc((size_t)n);
        if (!buf) return 3;
        if (fread(buf, 1, (size_t)n, f) != (size_t)n) {
            fclose(f);
            fprintf(stderr, "short read %s\n", argv[i + 2]);
            return 6;
        }
        fclose(f);
        images[i] = buf;
        sizes[i] = (size_t)n;
    }
    char err[1024] = {0};
    int rc = dex_to_jar_convert_multi(images, sizes, count, argv[1], err, sizeof(err));
    if (rc != 0) {
        fprintf(stderr, "CONVERTER_ERROR: %s\n", err[0] ? err : "(no message)");
    }
    for (size_t i = 0; i < count; i++) free((void *)images[i]);
    free(images);
    free(sizes);
    return rc ? 1 : 0;
}
"""

# ---------------------------------------------------------------------------
# DEX parsing
# ---------------------------------------------------------------------------

def _uleb128(data, offset):
    result = 0
    shift = 0
    for _ in range(5):
        if offset >= len(data):
            raise ValueError("truncated uleb128")
        byte = data[offset]
        offset += 1
        result |= (byte & 0x7F) << shift
        if not (byte & 0x80):
            return result, offset
        shift += 7
    raise ValueError("uleb128 too long")


# Instruction widths in 16-bit code units, matching the Dalvik bytecode spec.
# Payload pseudo-instructions (0x0100, 0x0200, 0x0300) are handled separately.
_OP_WIDTH = [0] * 256
for _op in (0x00, 0x01, 0x04, 0x07, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x10,
            0x11, 0x12, 0x1D, 0x1E, 0x21, 0x27, 0x28, 0x7B, 0x7C, 0x7D, 0x7E,
            0x7F, 0x80, 0x81, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89,
            0x8A, 0x8B, 0x8C, 0x8D, 0x8E, 0x8F, 0xB0, 0xB1, 0xB2, 0xB3, 0xB4,
            0xB5, 0xB6, 0xB7, 0xB8, 0xB9, 0xBA, 0xBB, 0xBC, 0xBD, 0xBE, 0xBF,
            0xC0, 0xC1, 0xC2, 0xC3, 0xC4, 0xC5, 0xC6, 0xC7, 0xC8, 0xC9, 0xCA,
            0xCB, 0xCC, 0xCD, 0xCE, 0xCF):
    _OP_WIDTH[_op] = 1
for _op in (0x02, 0x05, 0x08, 0x13, 0x15, 0x16, 0x19, 0x1A, 0x1C, 0x1F, 0x20,
            0x22, 0x23, 0x29, 0x2D, 0x2E, 0x2F, 0x30, 0x31, 0x32, 0x33, 0x34,
            0x35, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x3B, 0x3C, 0x3D, 0x44, 0x45,
            0x46, 0x47, 0x48, 0x49, 0x4A, 0x4B, 0x4C, 0x4D, 0x4E, 0x4F, 0x50,
            0x51, 0x52, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5A, 0x5B,
            0x5C, 0x5D, 0x5E, 0x5F, 0x60, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66,
            0x67, 0x68, 0x69, 0x6A, 0x6B, 0x6C, 0x6D, 0x90, 0x91, 0x92, 0x93,
            0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9A, 0x9B, 0x9C, 0x9D, 0x9E,
            0x9F, 0xA0, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6, 0xA7, 0xA8, 0xA9,
            0xAA, 0xAB, 0xAC, 0xAD, 0xAE, 0xAF, 0xD0, 0xD1, 0xD2, 0xD3, 0xD4,
            0xD5, 0xD6, 0xD7, 0xD8, 0xD9, 0xDA, 0xDB, 0xDC, 0xDD, 0xDE, 0xDF,
            0xE0, 0xE1, 0xE2, 0xFE, 0xFF):
    _OP_WIDTH[_op] = 2
for _op in (0x03, 0x06, 0x09, 0x14, 0x17, 0x1B, 0x24, 0x25, 0x26, 0x2A,
            0x2B, 0x2C, 0x6E, 0x6F, 0x70, 0x71, 0x72, 0x74, 0x75, 0x76, 0x77,
            0x78, 0xFC, 0xFD):
    _OP_WIDTH[_op] = 3
for _op in (0xFA, 0xFB):
    _OP_WIDTH[_op] = 4
_OP_WIDTH[0x18] = 5
# Opcodes still rejected explicitly by the translator: invoke-custom needs
# CONSTANT_InvokeDynamic + BootstrapMethods. invoke-polymorphic (0xfa/0xfb)
# and const-method-handle/type (0xfe/0xff) are lowered to real bytecode.
_UNSUPPORTED_OPS = {0xFC, 0xFD}


def parse_dex(path):
    """Returns dict with classes (descriptor -> super), code_off list and opcode issues."""
    with open(path, "rb") as handle:
        data = handle.read()
    if len(data) < 0x70 or data[:4] != b"dex\n":
        raise ValueError("invalid DEX magic in %s" % path)
    string_ids_size, string_ids_off = struct.unpack_from("<II", data, 0x38)
    type_ids_size, type_ids_off = struct.unpack_from("<II", data, 0x40)
    class_defs_size, class_defs_off = struct.unpack_from("<II", data, 0x60)
    if class_defs_off + class_defs_size * 32 > len(data):
        raise ValueError("truncated class_defs in %s" % path)
    if string_ids_off + string_ids_size * 4 > len(data) or type_ids_off + type_ids_size * 4 > len(data):
        raise ValueError("truncated id tables in %s" % path)

    def string_at(index):
        if index >= string_ids_size:
            raise ValueError("string index out of range")
        offset = struct.unpack_from("<I", data, string_ids_off + index * 4)[0]
        _, offset = _uleb128(data, offset)
        end = data.find(b"\x00", offset)
        if end < 0:
            raise ValueError("unterminated string")
        return data[offset:end].decode("utf-8", errors="replace")

    def type_descriptor(type_index):
        if type_index == 0xFFFFFFFF:
            return None
        if type_index >= type_ids_size:
            raise ValueError("type index out of range")
        descriptor_index = struct.unpack_from("<I", data, type_ids_off + type_index * 4)[0]
        return string_at(descriptor_index)

    classes = {}
    code_offsets = []
    seen_code = set()
    for index in range(class_defs_size):
        base = class_defs_off + index * 32
        class_idx, _flags, super_idx, _ifaces, _source, _ann, class_data_off, _static = struct.unpack_from(
            "<IIIIIIII", data, base
        )
        descriptor = type_descriptor(class_idx)
        if descriptor and descriptor not in classes:
            classes[descriptor] = type_descriptor(super_idx)
        if class_data_off:
            try:
                offset = class_data_off
                sf, offset = _uleb128(data, offset)
                inf, offset = _uleb128(data, offset)
                dm, offset = _uleb128(data, offset)
                vm, offset = _uleb128(data, offset)
                for _ in range(sf + inf):
                    _, offset = _uleb128(data, offset)
                    _, offset = _uleb128(data, offset)
                for _ in range(dm + vm):
                    _, offset = _uleb128(data, offset)
                    _, offset = _uleb128(data, offset)
                    code_off, offset = _uleb128(data, offset)
                    if code_off and code_off not in seen_code:
                        seen_code.add(code_off)
                        code_offsets.append(code_off)
            except ValueError as exc:
                raise ValueError("bad class_data for %s: %s" % (descriptor, exc))

    opcode_issues = []
    instruction_bytes = 0
    for code_off in code_offsets:
        if code_off + 16 > len(data):
            opcode_issues.append("code_item out of bounds at 0x%x" % code_off)
            continue
        insns_size = struct.unpack_from("<I", data, code_off + 12)[0]
        insns_start = code_off + 16
        insns_end = insns_start + insns_size * 2
        if insns_end > len(data):
            opcode_issues.append("insns out of bounds at 0x%x" % code_off)
            continue
        insns = data[insns_start:insns_end]
        pc = 0
        while pc < insns_size:
            unit = struct.unpack_from("<H", insns, pc * 2)[0]
            op = unit & 0xFF
            if op == 0x00 and unit in (0x0100, 0x0200, 0x0300):
                # Payload pseudo-instruction (width in 16-bit code units).
                if unit == 0x0100:
                    size = struct.unpack_from("<H", insns, pc * 2 + 2)[0]
                    width = 4 + size * 2
                elif unit == 0x0200:
                    size = struct.unpack_from("<H", insns, pc * 2 + 2)[0]
                    width = 2 + size * 4
                else:
                    elem_width, count = struct.unpack_from("<HI", insns, pc * 2 + 2)
                    width = 4 + (elem_width * count + 1) // 2
                pc += max(width, 1)
                continue
            instruction_bytes += 1
            width = _OP_WIDTH[op]
            if width == 0:
                opcode_issues.append("undefined opcode 0x%02x in code_item 0x%x at pc %d"
                                     % (op, code_off, pc))
                break
            if op in _UNSUPPORTED_OPS:
                opcode_issues.append("translator-unsupported opcode 0x%02x in code_item 0x%x at pc %d"
                                     % (op, code_off, pc))
            if pc + width > insns_size:
                opcode_issues.append("truncated instruction 0x%02x in code_item 0x%x at pc %d"
                                     % (op, code_off, pc))
                break
            pc += width
    return {
        "path": path,
        "size": len(data),
        "classes": classes,
        "code_items": len(code_offsets),
        "instructions": instruction_bytes,
        "opcode_issues": opcode_issues,
    }


# ---------------------------------------------------------------------------
# Class-file structural validator
# ---------------------------------------------------------------------------

class ClassFormatError(Exception):
    pass


class ClassReader:
    def __init__(self, data):
        self.data = data
        self.pos = 0

    def need(self, n):
        if n < 0 or self.pos + n > len(self.data):
            raise ClassFormatError("truncated at offset %d (need %d bytes)" % (self.pos, n))

    def u1(self):
        self.need(1)
        value = self.data[self.pos]
        self.pos += 1
        return value

    def u2(self):
        self.need(2)
        value = struct.unpack_from(">H", self.data, self.pos)[0]
        self.pos += 2
        return value

    def u4(self):
        self.need(4)
        value = struct.unpack_from(">I", self.data, self.pos)[0]
        self.pos += 4
        return value

    def skip(self, n):
        self.need(n)
        self.pos += n


def validate_classfile(data):
    """Validates a JVM class file structurally. Returns (major, cp_count, method_count)."""
    if len(data) < 10:
        raise ClassFormatError("file too short (%d bytes)" % len(data))
    r = ClassReader(data)
    magic = r.u4()
    if magic != 0xCAFEBABE:
        raise ClassFormatError("bad magic 0x%08x" % magic)
    r.u2()  # minor
    major = r.u2()
    if major < 45 or major > 69:
        raise ClassFormatError("unexpected class major version %d" % major)
    cp_count = r.u2()
    if cp_count < 1:
        raise ClassFormatError("constant_pool_count is 0")
    tags = [0] * cp_count
    utf8 = {}
    class_names = {}
    i = 1
    while i < cp_count:
        tag = r.u1()
        tags[i] = tag
        if tag == 1:
            length = r.u2()
            r.need(length)
            utf8[i] = data[r.pos:r.pos + length]
            r.skip(length)
        elif tag in (3, 4):
            r.skip(4)
        elif tag in (5, 6):
            r.skip(8)
            if i + 1 >= cp_count:
                raise ClassFormatError("long/double constant overflows constant pool")
            tags[i + 1] = -1
            i += 1
        elif tag in (7, 8, 16, 19, 20):
            idx = r.u2()
            if tag == 7:
                class_names[i] = idx
        elif tag in (9, 10, 11, 12, 17, 18):
            r.skip(4)
        elif tag == 15:
            r.skip(3)
        else:
            raise ClassFormatError("unknown constant pool tag %d at index %d" % (tag, i))
        i += 1
    for idx, name_index in class_names.items():
        if name_index <= 0 or name_index >= cp_count or tags[name_index] != 1:
            raise ClassFormatError("CONSTANT_Class #%d points to invalid Utf8 #%d" % (idx, name_index))

    def check_utf8(idx, what):
        if idx <= 0 or idx >= cp_count or tags[idx] != 1:
            raise ClassFormatError("%s index %d is not a CONSTANT_Utf8" % (what, idx))

    r.u2()  # access_flags
    this_class = r.u2()
    if this_class <= 0 or this_class >= cp_count or tags[this_class] != 7:
        raise ClassFormatError("invalid this_class #%d" % this_class)
    super_class = r.u2()
    if super_class != 0 and (super_class >= cp_count or tags[super_class] != 7):
        raise ClassFormatError("invalid super_class #%d" % super_class)

    iface_count = r.u2()
    for _ in range(iface_count):
        iface = r.u2()
        if iface <= 0 or iface >= cp_count or tags[iface] != 7:
            raise ClassFormatError("invalid interface index #%d" % iface)

    def read_attributes(allow_code=False):
        count = r.u2()
        for _ in range(count):
            name_idx = r.u2()
            length = r.u4()
            check_utf8(name_idx, "attribute name")
            attr_start = r.pos
            r.need(length)
            name = utf8[name_idx].decode("utf-8", errors="replace")
            if allow_code and name == "Code":
                sub = ClassReader(data[r.pos:r.pos + length])
                sub.u2()  # max_stack
                sub.u2()  # max_locals
                code_len = sub.u4()
                sub.skip(code_len)
                exc_count = sub.u2()
                sub.skip(exc_count * 8)
                sub_attr_count = sub.u2()
                for _ in range(sub_attr_count):
                    sub_name = sub.u2()
                    sub_len = sub.u4()
                    if sub_name <= 0 or sub_name >= cp_count or tags[sub_name] != 1:
                        raise ClassFormatError("invalid Code sub-attribute name #%d" % sub_name)
                    sub.skip(sub_len)
                if sub.pos != length:
                    raise ClassFormatError("Code attribute length mismatch (%d parsed of %d)" % (sub.pos, length))
            r.skip(length)
            if r.pos != attr_start + length:
                raise ClassFormatError("attribute length mismatch")
        return count

    field_count = r.u2()
    for _ in range(field_count):
        r.u2()  # access
        check_utf8(r.u2(), "field name")
        check_utf8(r.u2(), "field descriptor")
        read_attributes(allow_code=False)

    method_count = r.u2()
    for _ in range(method_count):
        r.u2()  # access
        check_utf8(r.u2(), "method name")
        check_utf8(r.u2(), "method descriptor")
        read_attributes(allow_code=True)

    read_attributes(allow_code=False)
    if r.pos != len(data):
        raise ClassFormatError("%d trailing byte(s) after classfile" % (len(data) - r.pos))
    return major, cp_count, method_count


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

def descriptor_to_internal(descriptor):
    if descriptor.startswith("L") and descriptor.endswith(";") and len(descriptor) > 2:
        return descriptor[1:-1]
    return None


def build_harness(work_dir):
    os.makedirs(work_dir, exist_ok=True)
    harness_c = os.path.join(work_dir, "dex_to_jar_harness.c")
    harness_bin = os.path.join(work_dir, "dex_to_jar_harness")
    with open(harness_c, "w", encoding="utf-8") as handle:
        handle.write(HARNESS_C)
    cmd = [CC, "-std=c11", "-O2", "-Wall", "-Wextra", "-I", DEX_HEADER_DIR,
           harness_c, DEX_SOURCE, "-o", harness_bin]
    proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if proc.returncode != 0:
        raise RuntimeError("harness compilation failed:\n%s\n%s" % (proc.stdout, proc.stderr))
    warnings = (proc.stderr or "").strip()
    return harness_bin, warnings


def collect_dex_files(args):
    files = []
    for item in args.dex_file or []:
        files.append(os.path.abspath(item))
    for directory in args.dex_dir or []:
        directory = os.path.abspath(directory)
        matches = sorted(glob.glob(os.path.join(directory, "classes*.dex")))
        files.extend(matches)
    if not files:
        matches = []
        for item in args.paths:
            if os.path.isdir(item):
                matches.extend(sorted(glob.glob(os.path.join(item, "classes*.dex"))))
            else:
                matches.append(os.path.abspath(item))
        files = matches
    seen = set()
    ordered = []
    for path in files:
        if path not in seen:
            seen.add(path)
            ordered.append(path)
    return ordered


def javap_available():
    path = shutil.which("javap")
    if path:
        return path
    for base in ("/usr/lib/jvm", "/opt", "/tmp"):
        if os.path.isdir(base):
            for candidate in glob.glob(os.path.join(base, "**", "bin", "javap"), recursive=True):
                if os.path.isfile(candidate) and os.access(candidate, os.X_OK):
                    return candidate
    return None


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--dex-file", action="append", default=[], help="DEX image to include (repeatable)")
    parser.add_argument("--dex-dir", action="append", default=[], help="directory containing classes*.dex images")
    parser.add_argument("--work-dir", default=DEFAULT_WORK_DIR, help="temporary working directory")
    parser.add_argument("--jar", default=None, help="path of the translated JAR to produce/keep")
    parser.add_argument("--label", default=None, help="label used in the summary")
    parser.add_argument("paths", nargs="*", help="DEX files or directories")
    args = parser.parse_args(argv)

    dex_files = collect_dex_files(args)
    if not dex_files:
        print("FAIL: no DEX file supplied")
        return 2
    for path in dex_files:
        if not os.path.isfile(path):
            print("FAIL: DEX file not found: %s" % path)
            return 2

    work_dir = os.path.abspath(args.work_dir)
    jar_path = os.path.abspath(args.jar) if args.jar else os.path.join(work_dir, "translated.jar")
    os.makedirs(os.path.dirname(jar_path), exist_ok=True)
    if os.path.exists(jar_path):
        os.remove(jar_path)

    label = args.label or os.path.basename(os.path.dirname(dex_files[0])) or "extension"
    print("=== %s ===" % label)
    print("DEX images (%d): %s" % (len(dex_files), ", ".join(
        "%s (%d bytes)" % (os.path.basename(p), os.path.getsize(p)) for p in dex_files)))

    declarations = {}
    per_dex = []
    opcode_issues = []
    total_code_items = 0
    total_instructions = 0
    for path in dex_files:
        try:
            info = parse_dex(path)
        except ValueError as exc:
            print("FAIL: cannot parse DEX %s: %s" % (path, exc))
            return 1
        per_dex.append((os.path.basename(path), len(info["classes"])))
        total_code_items += info["code_items"]
        total_instructions += info["instructions"]
        for issue in info["opcode_issues"]:
            opcode_issues.append("%s: %s" % (os.path.basename(path), issue))
        for descriptor, super_descriptor in info["classes"].items():
            if descriptor not in declarations:
                declarations[descriptor] = super_descriptor
    print("DEX declared classes: %s (unique descriptors: %d)" % (
        ", ".join("%s=%d" % item for item in per_dex), len(declarations)))
    print("DEX code items: %d, instructions: %d" % (total_code_items, total_instructions))

    harness_bin, harness_warnings = build_harness(work_dir)
    if harness_warnings:
        print("Harness compiler warnings:\n%s" % harness_warnings)

    cmd = [harness_bin, jar_path] + dex_files
    proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    stderr_text = (proc.stderr or "").strip()
    if proc.returncode != 0:
        print("FAIL: dex_to_jar_convert_multi exited with %d" % proc.returncode)
        if stderr_text:
            print("Converter stderr:\n%s" % stderr_text)
        return 1
    if stderr_text:
        print("Converter stderr:\n%s" % stderr_text)
    if not os.path.isfile(jar_path):
        print("FAIL: converter reported success but JAR is missing: %s" % jar_path)
        return 1

    failures = []
    try:
        with zipfile.ZipFile(jar_path) as archive:
            bad_entry = archive.testzip()
            if bad_entry is not None:
                failures.append("corrupt JAR entry: %s" % bad_entry)
            infos = archive.infolist()
            entry_names = [info.filename for info in infos]
            name_counts = {}
            for name in entry_names:
                name_counts[name] = name_counts.get(name, 0) + 1
            duplicates = sorted(name for name, count in name_counts.items() if count > 1)
            if duplicates:
                failures.append("duplicate JAR entries (%d): %s" % (len(duplicates), ", ".join(duplicates[:8])))
            class_entries = {}
            for info in infos:
                if not info.filename.endswith(".class"):
                    continue
                if info.file_size == 0:
                    failures.append("zero-byte class entry: %s" % info.filename)
                    continue
                class_entries[info.filename] = archive.read(info)
    except zipfile.BadZipFile as exc:
        print("FAIL: translated JAR is not a valid ZIP: %s" % exc)
        return 1

    declared_internal = {}
    malformed_declared = []
    for descriptor in declarations:
        internal = descriptor_to_internal(descriptor)
        if internal is None:
            malformed_declared.append(descriptor)
            continue
        declared_internal[internal] = descriptor
    if malformed_declared:
        failures.append("malformed DEX class descriptors (%d): %s" % (
            len(malformed_declared), ", ".join(malformed_declared[:8])))

    jar_internal = {}
    for name in class_entries:
        internal = name[:-len(".class")]
        jar_internal[internal] = name
        if (not internal or ";" in internal or name.endswith(".class.class") or "//" in internal
                or internal.startswith("/") or internal.startswith("[")):
            failures.append("malformed JAR class entry path: %s" % name)
        elif internal not in declared_internal:
            failures.append("JAR class entry has no DEX descriptor L%s;: %s" % (internal, name))

    missing = sorted(declared_internal[internal] for internal in declared_internal if internal not in jar_internal)
    if missing:
        failures.append("%d DEX-declared class(es) missing from JAR (e.g. %s)" % (
            len(missing), ", ".join(missing[:8])))
    extra = sorted(internal for internal in jar_internal if internal not in declared_internal)
    if extra:
        failures.append("%d JAR class(es) not declared by any DEX (e.g. %s)" % (
            len(extra), ", ".join(extra[:8])))

    # Structural validation of every class file.
    invalid_classes = []
    major_versions = {}
    total_methods = 0
    for name in sorted(class_entries):
        try:
            major, _cp, method_count = validate_classfile(class_entries[name])
        except ClassFormatError as exc:
            invalid_classes.append("%s: %s" % (name, exc))
            continue
        major_versions[major] = major_versions.get(major, 0) + 1
        total_methods += method_count
    if invalid_classes:
        failures.append("%d structurally invalid class file(s): %s" % (
            len(invalid_classes), "; ".join(invalid_classes[:6])))

    # Main extension classes.
    main_generated = [d for d in declarations if d.endswith("/ExtensionGenerated;")]
    preferred_generated = [d for d in main_generated if "/animeextension/" in d] or main_generated
    extension_generated_present = None
    if preferred_generated:
        main_descriptor = sorted(preferred_generated)[0]
        internal = descriptor_to_internal(main_descriptor)
        extension_generated_present = internal in jar_internal
        if not extension_generated_present:
            failures.append("main class missing from JAR: %s" % main_descriptor)
    else:
        failures.append("no ExtensionGenerated class declared in the DEX images")

    # Concrete source class: literally "AnimeSama" when not obfuscated, otherwise
    # follow the main class superclass chain (R8 renames it, e.g. Leu/.../u1;).
    snake_chain = []
    external_super = None
    if preferred_generated:
        current = sorted(preferred_generated)[0]
        visited = set()
        while current and current not in visited and len(snake_chain) < 64:
            if current not in declarations:
                # Superclass supplied by the runtime/native stubs (ABI class), not a DEX class_def.
                external_super = current
                break
            visited.add(current)
            snake_chain.append(current)
            current = declarations.get(current)
    anime_sama_descriptor = None
    literal_candidates = sorted(d for d in declarations if d.endswith("/AnimeSama;"))
    if literal_candidates:
        anime_sama_descriptor = literal_candidates[0]
    elif len(snake_chain) > 1:
        anime_sama_descriptor = snake_chain[1]
    source_chain_missing = [d for d in snake_chain if descriptor_to_internal(d) not in jar_internal]
    if source_chain_missing:
        failures.append("main class super chain missing from JAR: %s" % ", ".join(source_chain_missing))

    javap = javap_available()
    javap_details = []
    if javap:
        for name in sorted(jar_internal)[:0]:
            pass
        # Validate all class entries with javap -v.
        entries_dir = os.path.join(work_dir, "javap-classes")
        if os.path.isdir(entries_dir):
            shutil.rmtree(entries_dir)
        with zipfile.ZipFile(jar_path) as archive:
            for name in sorted(class_entries):
                archive.extract(name, entries_dir)
        javap_failures = []
        for name in sorted(class_entries):
            path = os.path.join(entries_dir, name)
            p = subprocess.run([javap, "-v", path], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            if p.returncode != 0 or "Error:" in (p.stderr or ""):
                javap_failures.append("%s: %s" % (name, (p.stderr or p.stdout).strip()[:200]))
        if javap_failures:
            failures.append("%d javap validation failure(s): %s" % (len(javap_failures), "; ".join(javap_failures[:5])))
        javap_details.append("javap validation: %s (%d failures)" % (javap, len(javap_failures)))
    else:
        print("javap not available: using the built-in Python class-file structural validator instead.")

    if opcode_issues:
        failures.append("%d DEX opcode anomaly/anomalies: %s" % (
            len(opcode_issues), "; ".join(opcode_issues[:8])))

    print("JAR: %s (%d bytes, %d entries, %d .class entries)" % (
        jar_path, os.path.getsize(jar_path), len(entry_names), len(class_entries)))
    print("JAR class coverage: %d/%d DEX descriptors present (%.1f%%)" % (
        len(declared_internal) - len(missing), len(declared_internal),
        100.0 * (len(declared_internal) - len(missing)) / max(len(declared_internal), 1)))
    print("Class file validation: %d valid, %d invalid, major versions: %s, total methods: %d" % (
        len(class_entries) - len(invalid_classes), len(invalid_classes),
        ", ".join("%d=%d" % item for item in sorted(major_versions.items())), total_methods))
    if preferred_generated:
        print("Main class: %s -> %s" % (sorted(preferred_generated)[0],
                                        "present" if extension_generated_present else "MISSING"))
        chain_text = " -> ".join(snake_chain)
        if external_super:
            chain_text += " -> %s (external ABI superclass, not a DEX class_def)" % external_super
        print("Main superclass chain: %s" % chain_text)
    if literal_candidates:
        print("Concrete source class: %s -> %s" % (
            anime_sama_descriptor,
            "present" if descriptor_to_internal(anime_sama_descriptor) in jar_internal else "MISSING"))
    elif anime_sama_descriptor:
        print("Concrete source class: %s (obfuscated in DEX, no literal AnimeSama; direct superclass of ExtensionGenerated) -> %s" % (
            anime_sama_descriptor,
            "present" if descriptor_to_internal(anime_sama_descriptor) in jar_internal else "MISSING"))
    else:
        print("Concrete source class: not identified")
    for line in javap_details:
        print(line)

    if failures:
        print("FAIL: %s" % label)
        for item in failures:
            print("  - %s" % item)
        return 1
    print("PASS: %s" % label)
    return 0


if __name__ == "__main__":
    sys.exit(main())
