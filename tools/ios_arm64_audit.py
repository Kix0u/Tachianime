#!/usr/bin/env python3
"""Static audit of the bjvm iOS arm64 build: no JIT, no W+X mappings.

The iOS application links bjvm as an interpreter-only static library. This
check inspects the sources compiled into BjvmEngine, the Xcode project source
list and the Linux self-test source list, and fails if an executable-memory
path or a JIT entry point is reintroduced.
"""

import os
import re
import sys


ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))


def read(path):
    with open(path, "r", encoding="utf-8", errors="replace") as handle:
        return handle.read()


def strip_c_comments(text):
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    text = re.sub(r"//[^\n]*", "", text)
    return text


def compiled_sources():
    vm_dir = os.path.join(ROOT, "Vendor", "bjvm", "vm")
    paths = []
    for name in sorted(os.listdir(vm_dir)):
        if name.endswith(".c") and name != "wasm_trampolines.c":
            paths.append(os.path.join(vm_dir, name))
    natives = os.path.join(ROOT, "Vendor", "bjvm", "natives", "share")
    for current, dirs, files in os.walk(natives):
        dirs.sort()
        for name in sorted(files):
            if name.endswith(".c"):
                paths.append(os.path.join(current, name))
    paths.append(os.path.join(ROOT, "Vendor", "bjvm", "vendor", "stb_ds.c"))
    paths.append(os.path.join(ROOT, "Vendor", "bjvm", "bridge", "tjvm_bridge.c"))
    return paths


def main():
    failures = []

    def fail(message):
        failures.append(message)

    vendored = os.path.join(ROOT, "Vendor", "bjvm")
    for removed in ("vm/dumb_jit.c", "vm/jit_allocator.c"):
        if os.path.exists(os.path.join(vendored, removed)):
            fail("JIT source present: Vendor/bjvm/" + removed)

    config = read(os.path.join(vendored, "vm", "config.h"))
    if not re.search(r"^\s*#\s*define\s+BJVM_INTERPRETER_ONLY\s+1\b", config, flags=re.M):
        fail("Vendor/bjvm/vm/config.h must define BJVM_INTERPRETER_ONLY 1")

    interpreter = read(os.path.join(vendored, "vm", "interpreter2.c"))
    if "#ifdef BJVM_INTERPRETER_ONLY" not in interpreter:
        fail("interpreter2.c does not guard its JIT path with BJVM_INTERPRETER_ONLY")
    if "#define ConsiderJitEntry(thread, method, argz) do { } while (0)" not in interpreter:
        fail("interpreter2.c does not compile ConsiderJitEntry to a no-op in interpreter-only mode")

    project = read(os.path.join(ROOT, "project.yml"))
    match = re.search(r"^  BjvmEngine:\n(.*?)(?=^  Tachianime:)", project, flags=re.M | re.S)
    if not match:
        fail("project.yml: BjvmEngine target not found")
    else:
        block = match.group(1)
        if "wasm_trampolines.c" not in block:
            fail("project.yml: wasm_trampolines.c is not excluded from BjvmEngine")
        if re.search(r"^\s*-\s*path:\s*Vendor/bjvm/vm/wasm\s*$", block, flags=re.M):
            fail("project.yml: Vendor/bjvm/vm/wasm is still a compiled source path")

    build_script = read(os.path.join(ROOT, "tools", "bjvm_selftest", "build_and_run.sh"))
    if "! -name 'wasm_trampolines.c'" not in build_script:
        fail("tools/bjvm_selftest/build_and_run.sh does not exclude wasm_trampolines.c")
    if re.search(r'find\s+"\$VENDOR/vm/wasm"', build_script):
        fail("tools/bjvm_selftest/build_and_run.sh still compiles Vendor/bjvm/vm/wasm")

    sources = compiled_sources()
    for path in sources:
        rel = os.path.relpath(path, ROOT).replace(os.sep, "/")
        code = strip_c_comments(read(path))

        for token in ("mprotect", "MAP_JIT", "pthread_jit", "vm_protect", "mach_vm_protect"):
            if re.search(r"\b" + re.escape(token) + r"\b", code):
                fail(rel + ": forbidden executable-memory API " + token)

        if re.search(r"\binitialize_jit_arena\s*\(", code) and not rel.endswith("interpreter_only.c"):
            fail(rel + ": initialize_jit_arena is called")

        if rel == "Vendor/bjvm/natives/share/sun/nio/fs/UnixNativeDispatcher.c":
            scrubbed = re.sub(r"if\s*\(\s*prot\s*&\s*PROT_EXEC\s*\)", "", code)
            scrubbed = re.sub(r"prot\s*&=\s*~\s*PROT_EXEC\s*;", "", scrubbed)
            scrubbed = re.sub(r"#\s*ifdef\s+PROT_EXEC", "", scrubbed)
            if re.search(r"\bPROT_EXEC\b", scrubbed):
                fail(rel + ": PROT_EXEC is used outside the map0 rejection guard")
            if "prot & PROT_EXEC" not in code or "prot &= ~PROT_EXEC" not in code:
                fail(rel + ": map0 must reject and strip PROT_EXEC")
        elif re.search(r"\bPROT_EXEC\b", code):
            fail(rel + ": PROT_EXEC must not be used in bjvm")

        for mm in re.finditer(r"\bmmap\s*\(", code):
            # Find the end of the call by balancing parentheses.
            depth = 0
            pos = mm.end() - 1
            end = pos
            while end < len(code):
                if code[end] == "(":
                    depth += 1
                elif code[end] == ")":
                    depth -= 1
                    if depth == 0:
                        break
                end += 1
            call = code[mm.start():end + 1]
            if rel == "Vendor/bjvm/vm/classpath.c":
                if "PROT_READ" not in call or "PROT_WRITE" in call:
                    fail(rel + ": JAR mmap must be PROT_READ only")
            elif rel == "Vendor/bjvm/natives/share/sun/nio/fs/UnixNativeDispatcher.c":
                if "PROT_EXEC" in call or "prot | PROT_READ" not in call:
                    fail(rel + ": map0 mmap must use the filtered prot with PROT_READ")
            else:
                fail(rel + ": unexpected mmap call")

    if failures:
        print("iOS arm64 bjvm audit: FAILED")
        for item in failures:
            print("  - " + item)
        return 1
    print(
        "iOS arm64 bjvm audit: OK (%d compiled source files; JIT disabled; no W+X mapping)"
        % len(sources)
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
