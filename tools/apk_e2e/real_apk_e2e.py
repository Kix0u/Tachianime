#!/usr/bin/env python3
"""End-to-end smoke test of the Dalvik engine on real extension APKs.

Steps:
  1. download (or reuse) two real public APKs and extract their classes*.dex;
  2. compile ``real_apk_smoke.c`` against the C11 engine sources;
  3. for each extension, instantiate the real source class and call its
     metadata getters, ``getFilterList()`` and the popular catalogue entry point.

Exit code 0 only when every extension passes every required step.
"""

import argparse
import json
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
CC = os.environ.get("CC", "cc")
DEFAULT_WORK_DIR = "/tmp/tachianime-real-apk-e2e"
DEFAULT_BINARY = "/tmp/tachianime-real-apk-smoke"

ENGINE_SOURCES = [
    "tools/apk_e2e/real_apk_smoke.c",
    "TachianimeKit/Sources/CDalvikVM/DexParser.c",
    "TachianimeKit/Sources/CDalvikVM/DexToClass.c",
    "TachianimeKit/Sources/CDalvikVM/NativeStubs.c",
    "TachianimeKit/Sources/CDalvikVM/JvmBackend.c",
]
ENGINE_INCLUDES = [
    "TachianimeKit/Sources/CDalvikVM",
    "TachianimeKit/Sources/CDalvikVM/include",
    "Vendor/bjvm/bridge",
]


def bjvm_link_inputs(log):
    """Builds the vendored JVM objects when needed and returns (objects, libs)."""
    build_dir = os.environ.get("BJVM_BUILD_DIR") or os.path.join(tempfile.gettempdir(), "tachianime-bjvm-selftest")
    obj_dir = os.path.join(build_dir, "obj")
    objects = []
    if os.path.isdir(obj_dir):
        objects = sorted(
            os.path.join(obj_dir, name)
            for name in os.listdir(obj_dir)
            if name.endswith(".o") and name not in ("run_bjvm_selftest.o", "bridge_probe.o")
        )
    if not objects:
        log("building vendored bjvm objects via tools/bjvm_selftest/build_and_run.sh")
        proc = run(["bash", "tools/bjvm_selftest/build_and_run.sh"], capture=True)
        if proc.returncode != 0:
            print(proc.stdout or "")
            print(proc.stderr or "", file=sys.stderr)
            return None, None
        objects = sorted(
            os.path.join(obj_dir, name)
            for name in os.listdir(obj_dir)
            if name.endswith(".o") and name not in ("run_bjvm_selftest.o", "bridge_probe.o")
        )
    zlib = os.path.join(build_dir, "zlib-1.3.1", "libz.a")
    libs = [zlib] if os.path.isfile(zlib) else ["-lz"]
    return objects, libs


def log(message):
    print("[e2e] %s" % message, flush=True)


def run(command, cwd=ROOT, capture=True, env=None):
    return subprocess.run(
        command,
        cwd=cwd,
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.PIPE if capture else None,
        text=True,
        env=env,
    )


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--work-dir", default=DEFAULT_WORK_DIR, help="directory for downloads, manifest and DEX extraction")
    parser.add_argument("--dex-dir", default=None, help="reuse pre-extracted <slug>/classes*.dex trees instead of downloading")
    parser.add_argument("--binary", default=DEFAULT_BINARY, help="path of the compiled smoke harness")
    parser.add_argument("--offline", action="store_true", help="reuse cached APK archives only")
    parser.add_argument("--verbose", action="store_true", help="always print harness stderr and compiler warnings")
    parser.add_argument("--skip-fetch", action="store_true", help="reuse <work-dir>/manifest.json and extracted DEX")
    args = parser.parse_args(argv)

    work_dir = os.path.abspath(args.work_dir)
    os.makedirs(work_dir, exist_ok=True)

    fetch = [sys.executable, os.path.join(HERE, "fetch_real_apks.py"), "--out-dir", work_dir]
    if args.skip_fetch:
        log("reusing existing manifest in %s" % work_dir)
    else:
        if args.dex_dir:
            fetch += ["--dex-dir", os.path.abspath(args.dex_dir)]
        if args.offline:
            fetch.append("--offline")
        log("fetching real extension APKs")
        proc = run(fetch, capture=True)
        for line in (proc.stdout or "").splitlines():
            print("  " + line, flush=True)
        if proc.returncode != 0:
            for line in (proc.stderr or "").splitlines():
                print("  " + line, file=sys.stderr)
            log("FAILED: could not obtain real APK archives")
            return 1

    manifest_path = os.path.join(work_dir, "manifest.json")
    if not os.path.isfile(manifest_path):
        log("FAILED: manifest missing: %s" % manifest_path)
        return 1
    with open(manifest_path, "r", encoding="utf-8") as handle:
        manifest = json.load(handle)
    sources = manifest.get("sources") or []
    if not sources:
        log("FAILED: no source listed in manifest")
        return 1

    binary = os.path.abspath(args.binary)
    os.makedirs(os.path.dirname(binary) or "/tmp", exist_ok=True)
    objects, libs = bjvm_link_inputs(log)
    if objects is None:
        log("FAILED: vendored bjvm objects could not be built")
        return 1
    compile_command = [CC, "-std=c11", "-O2", "-Wall", "-Wextra"]
    for include in ENGINE_INCLUDES:
        compile_command += ["-I", include]
    compile_command += ENGINE_SOURCES + objects + libs + ["-lm", "-lpthread", "-o", binary]
    log("compiling smoke harness: %s" % " ".join([CC, "-std=c11", "-O2", "-Wall", "-Wextra"]))
    proc = run(compile_command, capture=True)
    if proc.returncode != 0:
        print(proc.stdout or "")
        print(proc.stderr or "", file=sys.stderr)
        log("FAILED: engine harness does not compile")
        return 1
    if args.verbose and (proc.stderr or "").strip():
        print(proc.stderr, file=sys.stderr)

    failures = []
    for source in sources:
        label = source.get("label") or source.get("slug") or "extension"
        dex_files = [path for path in source.get("dex", []) if os.path.isfile(path)]
        if not dex_files:
            log("%s: FAILED (no DEX file found)" % label)
            failures.append(label)
            continue
        shas = ", ".join(source.get("sha256") or [])
        version = source.get("version") or "unknown"
        log("running %s (version %s, dex %s)" % (label, version, shas))
        harness_env = os.environ.copy()
        harness_env["TACHIANIME_JVM_RUNTIME_DIR"] = os.path.join(ROOT, "Resources", "JvmRuntime")
        proc = run([binary, label] + dex_files, capture=True, env=harness_env)
        for line in (proc.stdout or "").splitlines():
            print("  " + line, flush=True)
        if proc.returncode != 0 or args.verbose:
            error_lines = (proc.stderr or "").splitlines()
            if not args.verbose and len(error_lines) > 20:
                error_lines = error_lines[:10] + ["  ..."] + error_lines[-8:]
            for line in error_lines:
                print("  " + line, file=sys.stderr)
        if proc.returncode == 0:
            log("%s: PASS" % label)
        else:
            log("%s: FAIL (exit %d)" % (label, proc.returncode))
            failures.append(label)

    if failures:
        log("FAILED: %s" % ", ".join(failures))
        return 1
    log("PASS: %d real extension(s) loaded, instantiated and exercised" % len(sources))
    return 0


if __name__ == "__main__":
    sys.exit(main())
