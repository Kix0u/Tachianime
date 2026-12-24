#!/usr/bin/env python3
"""Self-test for the DEX 038/039 dynamic-invocation opcodes in DexToClass.

Converts ``make_dynamic_fixture.py``'s DEX through the real C translator and
checks that:
  * const-method-type (0xff), const-method-handle (0xfe),
    invoke-polymorphic (0xfa) and invoke-polymorphic/range (0xfb) translate to
    real JVM bytecode instead of an UnsupportedOperationException stub;
  * the generated class is a structurally valid version 49 class file;
  * the emitted constant pool references the expected JDK signatures.
"""

import os
import shutil
import subprocess
import sys
import tempfile
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
DEX_TO_CLASS_C = os.path.join(ROOT, "TachianimeKit", "Sources", "CDalvikVM", "DexToClass.c")
DEX_TO_CLASS_H_DIR = os.path.join(ROOT, "TachianimeKit", "Sources", "CDalvikVM")
CC = os.environ.get("CC", "cc")

HARNESS_C = r"""
#include "DexToClass.h"
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    if (argc != 3) {
        fprintf(stderr, "usage: %s <classes.dex> <out.jar>\n", argv[0]);
        return 2;
    }
    FILE *f = fopen(argv[1], "rb");
    if (!f) return 3;
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (n <= 0) return 4;
    uint8_t *buf = (uint8_t *)malloc((size_t)n);
    if (!buf) return 5;
    if (fread(buf, 1, (size_t)n, f) != (size_t)n) return 6;
    fclose(f);
    char err[1024] = {0};
    int rc = dex_to_jar_convert(buf, (size_t)n, argv[2], err, sizeof(err));
    if (rc != 0) fprintf(stderr, "CONVERTER_ERROR: %s\n", err[0] ? err : "(no message)");
    free(buf);
    return rc ? 1 : 0;
}
"""


def main():
    sys.path.insert(0, HERE)
    import make_dynamic_fixture  # noqa: E402

    workdir = tempfile.mkdtemp(prefix="tachianime-dynamic-dex-")
    try:
        dex_path = os.path.join(workdir, "dynamic.dex")
        with open(dex_path, "wb") as handle:
            handle.write(make_dynamic_fixture.build())
        harness_c = os.path.join(workdir, "harness.c")
        harness = os.path.join(workdir, "harness")
        with open(harness_c, "w", encoding="utf-8") as handle:
            handle.write(HARNESS_C)
        build = subprocess.run(
            [CC, "-std=c11", "-O2", "-Wall", "-Wextra", "-Werror", "-I", DEX_TO_CLASS_H_DIR,
             harness_c, DEX_TO_CLASS_C, "-o", harness],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        if build.returncode != 0:
            print("FAIL: harness compilation failed")
            print(build.stdout)
            print(build.stderr, file=sys.stderr)
            return 1

        jar_path = os.path.join(workdir, "dynamic.jar")
        run = subprocess.run([harness, dex_path, jar_path],
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        if run.returncode != 0:
            print("FAIL: converter failed\n%s\n%s" % (run.stdout, run.stderr))
            return 1
        if "UnsupportedOperationException stub" in run.stderr:
            print("FAIL: converter emitted a stub:\n%s" % run.stderr)
            return 1

        with zipfile.ZipFile(jar_path) as archive:
            names = archive.namelist()
            if "Dyn.class" not in names:
                print("FAIL: Dyn.class missing from translated JAR: %s" % names)
                return 1
            data = archive.read("Dyn.class")

        if data[:4] != b"\xCA\xFE\xBA\xBE":
            print("FAIL: Dyn.class has no CAFEBABE magic")
            return 1
        if data[6:8] != b"\x00\x31":
            print("FAIL: Dyn.class is not version 49.0")
            return 1

        required = [
            b"fromMethodDescriptorString",
            b"MethodHandles$Lookup",
            b"findStatic",
            b"invokeExact",
            b"Ljava/lang/invoke/MethodHandle;",
            b"Ljava/lang/String;",
        ]
        missing = [token.decode() for token in required if token not in data]
        if missing:
            print("FAIL: expected bytecode references missing: %s" % ", ".join(missing))
            return 1
        if b"Unimplemented DEX opcode" in data or b"DexToClass:" in data:
            print("FAIL: translated class still contains a converter stub marker")
            return 1

        javap = shutil.which("javap")
        if javap:
            cls_dir = os.path.join(workdir, "classes")
            os.makedirs(cls_dir, exist_ok=True)
            class_path = os.path.join(cls_dir, "Dyn.class")
            with open(class_path, "wb") as handle:
                handle.write(data)
            check = subprocess.run([javap, "-v", class_path],
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            if check.returncode != 0 or "Error:" in (check.stderr or ""):
                print("FAIL: javap rejected Dyn.class: %s" % (check.stderr or check.stdout)[:300])
                return 1

        # Explicit stub diagnostics: invoke-custom (0xfc) and an unused opcode
        # (0x3e) must leave the rest of the class intact and throw with a message
        # naming the class, method and hexadecimal opcode.
        bad_dex = os.path.join(workdir, "dynamic_unsupported.dex")
        bad_jar = os.path.join(workdir, "dynamic_unsupported.jar")
        with open(bad_dex, "wb") as handle:
            handle.write(make_dynamic_fixture.build(include_unsupported=True))
        bad = subprocess.run([harness, bad_dex, bad_jar],
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        if bad.returncode != 0:
            print("FAIL: converter rejected unsupported-opcode fixture instead of stubbing\n%s" % bad.stderr)
            return 1
        expected_markers = [
            "Unimplemented DEX opcode 0xFC in Dyn.custom()V",
            "Unimplemented DEX opcode 0x3E in Dyn.badOpcode()V",
        ]
        missing_markers = [marker for marker in expected_markers if marker not in bad.stderr]
        if missing_markers:
            print("FAIL: stub diagnostics missing: %s\nstderr: %s" % (
                ", ".join(missing_markers), bad.stderr[:800]))
            return 1
        with zipfile.ZipFile(bad_jar) as archive:
            bad_class = archive.read("Dyn.class")
        if b"Unimplemented DEX opcode 0xFC in Dyn.custom()V" not in bad_class or \
                b"Unimplemented DEX opcode 0x3E in Dyn.badOpcode()V" not in bad_class:
            print("FAIL: stub method bodies do not embed their diagnostic message")
            return 1
        if b"fromMethodDescriptorString" not in bad_class:
            print("FAIL: unsupported opcodes broke translation of the remaining methods")
            return 1

        print("dynamic opcode test: OK (0xfe/0xff/0xfa/0xfb -> real bytecode, no stub; "
              "0xfc/0x3e -> explicit opcode diagnostics)")
        return 0
    finally:
        shutil.rmtree(workdir, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
