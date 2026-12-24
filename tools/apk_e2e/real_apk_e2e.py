#!/usr/bin/env python3
"""Realistic end-to-end test of the iOS extension loading pipeline on real APKs.

Steps:
  1. download (or reuse) two real public extension APKs and extract EVERY
     root ``classes*.dex`` image (classes.dex, classes2.dex, ...); a small
     synthetic ``classes2.dex`` is appended so multi-DEX merging is always
     exercised even when the real archive ships a single DEX;
  2. compile ``real_apk_smoke.c`` against the C11 engine sources and the
     vendored bjvm objects;
  3. for each extension, run the same loading path as the iOS app:
     verify the bundled JVM runtime jars, merge all DEX images into ONE
     translated JAR (``dv_dex_to_jar_cache``), create the bjvm VM, set the
     runtime dir and cached JAR, add every DEX, instantiate
     ``ExtensionGenerated``, then invoke ``setupPreferenceScreen``,
     ``getFilterList()``, ``getPopularAnime(1, Continuation)`` and
     ``getSearchAnime(1, "naruto", filterList, Continuation)`` through the
     TachianimeContinuation bridge (direct result or COROUTINE_SUSPENDED);
     realistic deterministic HTML fixtures (Anime-Sama and Samehadaku, popular
     and search pages) drive the real Jsoup.parse -> document.select(...) ->
     Elements iteration path; every returned AnimesPage must contain a
     non-empty list of SAnime with non-empty title, url and thumbnail_url;
  4. verify the ArrayList/Jsoup Elements backing fields (non-null Object[]
     elementData and matching size) and that the runtime guard initializes
     fresh Elements/ArrayList instances; record the extension HTTP request
     URLs; require the AnimeHttpSource / ParsedAnimeHttpSource base class;
  5. verify with ``zipfile`` that the translated JAR contains every class
     declared by every DEX image, including the main extension class and its
     DEX-declared superclass chain.

With ``--live`` (or ``TACHIANIME_E2E_LIVE=1``) the driver also fetches the
real public HTML pages over HTTPS (short timeout, fixture fallback) and runs
the extension + Jsoup pipeline against that real HTML in a second pass; the
default CI run stays deterministic with fixtures.

Exit code 0 only when every extension passes every required step.
"""

import argparse
import glob
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import urllib.request
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
CC = os.environ.get("CC", "cc")
USER_TAG = str(os.getuid()) if hasattr(os, "getuid") else (os.environ.get("USER") or "user")
DEFAULT_WORK_DIR = os.path.join(tempfile.gettempdir(), "tachianime-real-apk-e2e-%s" % USER_TAG)
DEFAULT_BINARY = os.path.join(tempfile.gettempdir(), "tachianime-real-apk-smoke-%s" % USER_TAG)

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
REQUIRED_RUNTIME_JARS = [
    ("jdk23.jar", "jdk23.jar"),
    ("kotlin-stdlib-*.jar", "kotlin-stdlib-"),
    ("kotlinx-serialization-json-jvm-*.jar", "kotlinx-serialization-json-jvm-"),
    ("kotlinx-coroutines-core-jvm-*.jar", "kotlinx-coroutines-core-jvm-"),
]


def log(message):
    print("[e2e] %s" % message, flush=True)


def run(command, cwd=ROOT, capture=True, env=None):
    return subprocess.run(
        command,
        cwd=cwd,
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.PIPE if capture else None,
        encoding="utf-8",
        errors="replace",
        env=env,
    )


LIVE_HTML_TARGETS = {
    "fr-source-a": {
        "name": "anime-sama",
        "popular": "https://anime-sama.to/catalogue/",
        "search": "https://anime-sama.to/catalogue/?search=naruto&page=1",
    },
    "id-source-b": {
        "name": "samehadaku",
        "popular": "https://v2.samehadaku.how/daftar-anime-2/page/1/?order=popular",
        "search": "https://v2.samehadaku.how/daftar-anime-2/?title=naruto&type=&status=&order=title",
    },
}
LIVE_UA = "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36"


def fetch_live_html(work_dir, label_log=log):
    """Fetches real HTML pages over HTTPS for the live second pass."""
    live_dir = os.path.join(work_dir, "live")
    os.makedirs(live_dir, exist_ok=True)
    fetched = {}
    for slug, entry in LIVE_HTML_TARGETS.items():
        for kind in ("popular", "search"):
            url = entry[kind]
            path = os.path.join(live_dir, "%s-%s.html" % (entry["name"], kind))
            try:
                request = urllib.request.Request(url, headers={"User-Agent": LIVE_UA})
                with urllib.request.urlopen(request, timeout=20) as response:
                    raw = response.read()
                if not raw:
                    raise RuntimeError("empty response")
                with open(path, "wb") as handle:
                    handle.write(raw)
                fetched[(slug, kind)] = (url, len(raw), path)
                label_log("live HTML fetched: %s (%d bytes) -> %s" % (url, len(raw), os.path.basename(path)))
            except Exception as exc:  # noqa: BLE001 - live network is optional / best effort
                label_log("live HTML unavailable for %s (%s); fixture fallback will be used" % (url, exc))
    return live_dir, fetched


def verify_harness_output(label, stdout_text):
    """Checks the mandatory PASS markers printed by the C harness."""
    problems = []
    required_markers = [
        "PASS source base class:",
        "PASS runtime collection guard:",
        "PASS elements backing fields:",
        "PASS network:",
        "PASS getPopularAnime(1, Continuation):",
        "PASS getSearchAnime(1, \"naruto\", filterList, Continuation):",
    ]
    for marker in required_markers:
        if marker not in stdout_text:
            problems.append("missing harness marker: %s" % marker)
    popular = re.search(r"PASS getPopularAnime\(1, Continuation\): (\d+) SAnime\(s\) returned", stdout_text)
    search = re.search(r"PASS getSearchAnime\(1, \"naruto\", filterList, Continuation\): (\d+) SAnime\(s\) returned", stdout_text)
    if not popular or int(popular.group(1)) <= 0:
        problems.append("getPopularAnime(1) returned no SAnime")
    if not search or int(search.group(1)) <= 0:
        problems.append("getSearchAnime(1, naruto) returned no SAnime")
    if "PASS elements backing fields:" in stdout_text:
        backing = re.search(r"PASS elements backing fields: (\d+) list\(s\), (\d+) element\(s\)", stdout_text)
        if not backing or int(backing.group(1)) <= 0 or int(backing.group(2)) <= 0:
            problems.append("elements backing-field verification count is zero")
    if problems:
        for problem in problems:
            log("%s: FAIL (%s)" % (label, problem))
    return not problems


def bjvm_link_inputs(log_fn):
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
        log_fn("building vendored bjvm objects via tools/bjvm_selftest/build_and_run.sh")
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


# ---------------------------------------------------------------------------
# DEX inspection (class descriptors + superclasses) and JAR verification
# ---------------------------------------------------------------------------

def _uleb128(data, offset):
    result = 0
    shift = 0
    while offset < len(data):
        byte = data[offset]
        offset += 1
        result |= (byte & 0x7F) << shift
        if not (byte & 0x80):
            break
        shift += 7
    return result, offset


def dex_classes(path):
    """Returns {descriptor: superclass_descriptor_or_None} for a DEX image."""
    with open(path, "rb") as handle:
        data = handle.read()
    if len(data) < 0x70 or data[:4] != b"dex\n":
        raise ValueError("invalid DEX magic in %s" % path)
    string_ids_size, string_ids_off = struct.unpack_from("<II", data, 0x38)
    type_ids_size, type_ids_off = struct.unpack_from("<II", data, 0x40)
    class_defs_size, class_defs_off = struct.unpack_from("<II", data, 0x60)
    if string_ids_off + string_ids_size * 4 > len(data) or type_ids_off + type_ids_size * 4 > len(data):
        raise ValueError("truncated DEX tables in %s" % path)
    if class_defs_off + class_defs_size * 32 > len(data):
        raise ValueError("truncated class_defs in %s" % path)

    def string_at(index):
        offset = struct.unpack_from("<I", data, string_ids_off + index * 4)[0]
        _, offset = _uleb128(data, offset)
        end = data.find(b"\x00", offset)
        if end < 0:
            raise ValueError("unterminated string in %s" % path)
        return data[offset:end].decode("utf-8", errors="replace")

    def type_descriptor(type_index):
        if type_index == 0xFFFFFFFF:
            return None
        if type_index >= type_ids_size:
            raise ValueError("type index out of range in %s" % path)
        descriptor_index = struct.unpack_from("<I", data, type_ids_off + type_index * 4)[0]
        return string_at(descriptor_index)

    classes = {}
    for index in range(class_defs_size):
        base = class_defs_off + index * 32
        class_idx, _flags, super_idx = struct.unpack_from("<III", data, base)
        descriptor = type_descriptor(class_idx)
        if descriptor and descriptor not in classes:
            classes[descriptor] = type_descriptor(super_idx)
    return classes


def dex_sort_key(name):
    stem = name[:-4] if name.endswith(".dex") else name
    if stem == "classes":
        return (1, "")
    if stem.startswith("classes") and stem[7:].isdigit():
        return (int(stem[7:]), stem)
    return (10 ** 9, stem)


def make_synthetic_second_dex(work_dir):
    """Builds a small valid second DEX so multi-DEX merging is always exercised."""
    script = os.path.join(ROOT, "tools", "dalvik_selftest", "make_fixture.py")
    if not os.path.isfile(script):
        return None
    target = os.path.join(work_dir, "multi-dex", "classes2.dex")
    os.makedirs(os.path.dirname(target), exist_ok=True)
    proc = run([sys.executable, script, target], capture=True)
    if proc.returncode != 0 or not os.path.isfile(target):
        log("could not generate synthetic classes2.dex: %s" % ((proc.stderr or proc.stdout or "").strip()[:200]))
        return None
    return target


def runtime_missing_jars(runtime_dir):
    missing = []
    if not runtime_dir or not os.path.isdir(runtime_dir):
        return ["runtime directory %s" % runtime_dir]
    for label, prefix in REQUIRED_RUNTIME_JARS:
        if prefix.endswith(".jar"):
            if not os.path.isfile(os.path.join(runtime_dir, prefix)):
                missing.append(label)
        else:
            matches = glob.glob(os.path.join(runtime_dir, prefix + "*.jar"))
            if not matches:
                missing.append(label)
    return missing


def descriptor_to_internal(descriptor):
    if descriptor.startswith("L") and descriptor.endswith(";"):
        return descriptor[1:-1]
    return descriptor


def verify_translated_jar(jar_path, dex_files, label):
    """Checks that every class declared in every DEX exists in the unified JAR."""
    failures = []
    declared = {}
    per_dex = []
    for path in dex_files:
        try:
            classes = dex_classes(path)
        except Exception as exc:  # noqa: BLE001 - report every DEX error
            failures.append("%s: cannot parse DEX %s: %s" % (label, path, exc))
            continue
        per_dex.append((os.path.basename(path), len(classes)))
        for descriptor, superclass in classes.items():
            if descriptor not in declared:
                declared[descriptor] = superclass
    if not os.path.isfile(jar_path):
        failures.append("%s: translated JAR missing: %s" % (label, jar_path))
        return failures, None, None
    try:
        with zipfile.ZipFile(jar_path) as archive:
            bad = archive.testzip()
            if bad is not None:
                failures.append("%s: corrupt JAR entry: %s" % (label, bad))
            jar_classes = {
                name[:-len(".class")]
                for name in archive.namelist()
                if name.endswith(".class")
            }
    except Exception as exc:  # noqa: BLE001 - report every JAR error
        failures.append("%s: cannot open translated JAR: %s" % (label, exc))
        return failures, None, None

    declared_internal = {descriptor_to_internal(descriptor) for descriptor in declared}
    missing = sorted(declared_internal - jar_classes)
    if missing:
        sample = ", ".join(missing[:8])
        failures.append("%s: %d DEX-declared class(es) missing from translated JAR (e.g. %s)"
                        % (label, len(missing), sample))
    extra = len(jar_classes) - len(declared_internal)
    if extra != 0:
        log("%s: note: %d class(es) in JAR not declared by the extracted DEX files" % (label, extra))

    main_candidates = [d for d in declared if d.endswith("/ExtensionGenerated;")]
    preferred = [d for d in main_candidates if "/animeextension/" in d]
    main_class = (preferred or main_candidates or [None])[0]
    chain = []
    if main_class is None:
        failures.append("%s: no ExtensionGenerated class declared in the DEX images" % label)
    else:
        current = main_class
        for _ in range(32):
            chain.append(current)
            parent = declared.get(current)
            if not parent or parent not in declared:
                break
            current = parent
        for entry in chain:
            if descriptor_to_internal(entry) not in jar_classes:
                failures.append("%s: class missing from translated JAR: %s" % (label, entry))
        log("%s: translated JAR has %d classes (DEX declared %d across %s)"
            % (label, len(jar_classes), len(declared_internal),
               ", ".join("%s=%d" % item for item in per_dex)))
        log("%s: main class %s present; super chain: %s"
            % (label, main_class, " -> ".join(chain)))
    return failures, main_class, len(declared_internal)


def check_apk_dex_coverage(source, dex_files, label):
    """Ensures every root classes*.dex of the cached APK was extracted."""
    apk_path = source.get("apk")
    failures = []
    if not apk_path or not os.path.isfile(apk_path):
        return failures
    try:
        with zipfile.ZipFile(apk_path) as archive:
            apk_dex_names = sorted(
                (
                    name
                    for name in archive.namelist()
                    if "/" not in name and name.startswith("classes") and name.endswith(".dex")
                ),
                key=dex_sort_key,
            )
    except Exception as exc:  # noqa: BLE001 - report APK zip errors
        failures.append("%s: cannot inspect APK %s: %s" % (label, apk_path, exc))
        return failures
    extracted_names = sorted((os.path.basename(path) for path in dex_files), key=dex_sort_key)
    if apk_dex_names != extracted_names:
        failures.append("%s: multi-DEX extraction incomplete: APK has %s, extracted %s"
                        % (label, apk_dex_names, extracted_names))
    else:
        log("%s: all APK DEX files extracted: %s" % (label, ", ".join(extracted_names)))
    return failures


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--work-dir", default=DEFAULT_WORK_DIR, help="directory for downloads, manifest and DEX extraction")
    parser.add_argument("--dex-dir", default=None, help="reuse pre-extracted <slug>/classes*.dex trees instead of downloading")
    parser.add_argument("--binary", default=DEFAULT_BINARY, help="path of the compiled smoke harness")
    parser.add_argument("--offline", action="store_true", help="reuse cached APK archives only")
    parser.add_argument("--verbose", action="store_true", help="always print harness stderr and compiler warnings")
    parser.add_argument("--skip-fetch", action="store_true", help="reuse <work-dir>/manifest.json and extracted DEX")
    parser.add_argument("--live", action="store_true",
                        help="also fetch real public HTML over HTTPS and run the parse pipeline on it (env TACHIANIME_E2E_LIVE=1)")
    args = parser.parse_args(argv)
    live_enabled = args.live or str(os.environ.get("TACHIANIME_E2E_LIVE", "")).lower() in ("1", "true", "yes")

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

    runtime_dir = os.environ.get("TACHIANIME_JVM_RUNTIME_DIR") or os.path.join(ROOT, "Resources", "JvmRuntime")
    missing_runtime = runtime_missing_jars(runtime_dir)
    if missing_runtime:
        log("FAILED: JVM runtime jars missing in %s: %s" % (runtime_dir, ", ".join(missing_runtime)))
        log("Run: bash scripts/fetch_jvm_runtime.sh")
        return 1
    log("JVM runtime dir verified (Bundle.main/JvmRuntime equivalent): %s" % runtime_dir)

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

    live_dir = None
    live_fetched = {}
    if live_enabled:
        log("live network mode enabled: fetching real HTML pages for both sources")
        live_dir, live_fetched = fetch_live_html(work_dir)

    jar_dir = os.path.join(work_dir, "jars")
    os.makedirs(jar_dir, exist_ok=True)
    synthetic_second_dex = make_synthetic_second_dex(work_dir)
    failures = []
    for index, source in enumerate(sources):
        label = source.get("label") or source.get("slug") or "extension"
        slug = source.get("slug") or ("source-%d" % (index + 1))
        dex_files = [path for path in source.get("dex", []) if os.path.isfile(path)]
        if not dex_files:
            log("%s: FAILED (no DEX file found)" % label)
            failures.append(label)
            continue
        dex_files = sorted(dex_files, key=lambda path: dex_sort_key(os.path.basename(path)))
        coverage_failures = check_apk_dex_coverage(source, dex_files, label)
        if coverage_failures:
            for message in coverage_failures:
                log(message)
            failures.append(label)
            continue
        version = source.get("version") or "unknown"
        harness_dex_files = list(dex_files)
        if synthetic_second_dex:
            harness_dex_files.append(synthetic_second_dex)
            log("%s: multi-DEX merge check enabled with synthetic classes2.dex (%s)"
                % (label, os.path.basename(synthetic_second_dex)))
        log("running %s (version %s, %d DEX image(s): %s)"
            % (label, version, len(harness_dex_files),
               ", ".join(os.path.basename(p) for p in harness_dex_files)))
        jar_path = os.path.join(jar_dir, "%s.jar" % slug)
        if os.path.exists(jar_path):
            os.remove(jar_path)
        run_env = os.environ.copy()
        run_env["TACHIANIME_JVM_RUNTIME_DIR"] = runtime_dir
        if args.verbose:
            run_env["TACHIANIME_SMOKE_TRACE"] = "1"
        proc = run([binary, label, runtime_dir, jar_path] + harness_dex_files, capture=True, env=run_env)
        for line in (proc.stdout or "").splitlines():
            print("  " + line, flush=True)
        if proc.returncode != 0 or args.verbose:
            error_lines = (proc.stderr or "").splitlines()
            if not args.verbose and len(error_lines) > 30:
                error_lines = error_lines[:15] + ["  ..."] + error_lines[-12:]
            for line in error_lines:
                print("  " + line, file=sys.stderr)
        if proc.returncode != 0:
            log("%s: FAIL (harness exit %d)" % (label, proc.returncode))
            failures.append(label)
            continue
        if not verify_harness_output(label, proc.stdout or ""):
            failures.append(label)
            continue
        jar_failures, _main_class, _declared_count = verify_translated_jar(jar_path, harness_dex_files, label)
        if jar_failures:
            for message in jar_failures:
                log(message)
            failures.append(label)
            continue
        log("%s: PASS (multi-DEX translation, ExtensionGenerated, setupPreferenceScreen, getFilterList, "
            "getPopularAnime(1) + TachianimeContinuation, getSearchAnime(1, naruto), "
            "Elements/ArrayList backing fields, network requests)"
            % label)

        source_live = [(kind, info) for (live_slug, kind), info in live_fetched.items() if live_slug == slug]
        if live_enabled and live_dir and source_live:
            live_jar_path = os.path.join(jar_dir, "%s.live.jar" % slug)
            if os.path.exists(live_jar_path):
                os.remove(live_jar_path)
            live_env = run_env.copy()
            live_env["TACHIANIME_E2E_LIVE_HTML_DIR"] = live_dir
            live_env["TACHIANIME_E2E_LIVE_ALLOW_EMPTY"] = "1"
            live_proc = run([binary, label + " [live]", runtime_dir, live_jar_path] + harness_dex_files,
                            capture=True, env=live_env)
            live_out = live_proc.stdout or ""
            for line in live_out.splitlines():
                print("  [live-run] " + line, flush=True)
            if live_proc.returncode != 0:
                error_lines = (live_proc.stderr or "").splitlines()
                for line in error_lines[:15] + error_lines[-12:]:
                    print("  [live-run] " + line, file=sys.stderr)
                log("%s: FAIL live real-HTML pass (harness exit %d)" % (label, live_proc.returncode))
                failures.append(label + " [live]")
                continue
            if "[live] fetched real HTML" not in live_out:
                log("%s: FAIL live pass did not consume any fetched real HTML" % label)
                failures.append(label + " [live]")
                continue
            if ("PASS runtime collection guard:" not in live_out or
                    "PASS elements backing fields:" not in live_out or
                    "PASS network:" not in live_out or
                    "PASS source base class:" not in live_out):
                log("%s: FAIL live pass missing collection/network/base-class checks" % label)
                failures.append(label + " [live]")
                continue
            live_urls = [info[0] for _kind, info in source_live]
            log("%s: PASS live real-HTML parse pipeline (%d fetched page(s): %s)"
                % (label, len(source_live), ", ".join(live_urls)))

    if failures:
        log("FAILED: %s" % ", ".join(failures))
        return 1
    log("PASS: %d real extension(s) loaded, instantiated and exercised through the iOS bjvm pipeline" % len(sources))
    return 0


if __name__ == "__main__":
    sys.exit(main())
