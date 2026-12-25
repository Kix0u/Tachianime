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
     ``ExtensionGenerated``, verify concrete virtual dispatch
     (``getPopularAnime``/``fetchPopularAnime`` resolve to executable
     extension DEX bytecode, never to the native AnimeHttpSource /
     ParsedAnimeHttpSource default shim, with no legacy
     ``popularAnimeRequest(1)`` fallback), then invoke
     ``setupPreferenceScreen``, ``getFilterList()``,
     ``getPopularAnime(1, Continuation)`` and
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
     run the generic standard-library <clinit> probe (Lclinit/Probe; built by
     make_clinit_probe.py with probe resources in a runtime JAR) covering
     Dispatchers, ServiceLoader/classpath resources, Locale/TimeZone/
     SimpleDateFormat/java.time, Regex/Pattern, kotlinx.serialization Json and
     okhttp3 companions, and require that no ExceptionInInitializerError is
     raised (any observed one must carry its failing class and cause chain);
  5. verify with ``zipfile`` that the translated JAR contains every class
     declared by every DEX image, including the main extension class and its
     DEX-declared superclass chain.

By default the harness performs real HTTP(S) requests end to end through the
extension's indexed OkHttp interceptor chain (application then network
interceptors then curl transport). When an extension's site refuses or serves
an unusable challenge/transfer page, ``TACHIANIME_E2E_ALLOW_FIXTURE_FALLBACK``
(default 1) falls back to deterministic fixture HTML so the parse pipeline
stays exercised; the driver still requires at least one successful real HTTP
response per extension. Set ``TACHIANIME_E2E_REAL_HTTP=0`` or pass
``--no-real-http`` to disable the network.

With ``--live`` (or ``TACHIANIME_E2E_LIVE=1``) the driver also fetches the
real public HTML pages over HTTPS (short timeout, fixture fallback) and runs
the extension + Jsoup pipeline against that real HTML in a second pass; the
default CI run stays real-HTTP with deterministic fallback.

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
    "fr-source-c": {
        "name": "voiranime",
        "popular": "https://voiranime.cx/page/1/?s&post_type=wp-manga&m_orderby=trending",
        "search": "https://voiranime.cx/page/1/?s=naruto&post_type=wp-manga",
    },
    "ar-source-d": {
        "name": "anime4up",
        "popular": "https://animee4up.com/%d9%82%d8%a7%d8%a6%d9%85%d8%a9-%d8%a7%d9%84%d8%a7%d9%86%d9%85%d9%8a/page/1/",
        "search": "https://animee4up.com?search_param=animes&s=naruto",
    },
    "en-source-e": {
        "name": "animegg",
        "popular": "https://www.animegg.org/popular-series?sortBy=hits&sortDirection=DESC&ongoing&limit=50&start=0",
        "search": "https://www.animegg.org/search/?q=naruto",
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


def r8_dex_marker_count(dex_files):
    """Counts ``r8-map-id-*`` marker strings across the extracted DEX images."""
    total = 0
    for path in dex_files:
        try:
            with open(path, "rb") as handle:
                total += handle.read().count(b"r8-map-id-")
        except OSError:
            continue
    return total


def verify_harness_output(label, stdout_text, real_http_enabled=True, traits=None):
    """Checks the mandatory PASS markers printed by the C harness."""
    problems = []
    required_markers = [
        "PASS source base class:",
        "PASS concrete virtual dispatch:",
        "PASS concrete virtual dispatch: no native high-level fallback invoked",
        "PASS runtime collection guard:",
        "PASS elements backing fields:",
        "PASS network:",
        "PASS interceptor chain:",
        "PASS headersBuilder:",
        "PASS getPopularAnime(1, Continuation):",
        "PASS getSearchAnime(1, \"naruto\", filterList, Continuation):",
        "PASS clinit guard: no ExceptionInInitializerError",
        "PASS clinit probe: Dispatchers Main/IO/Default",
        "PASS clinit probe: ServiceLoader & classpath resources",
        "PASS clinit probe: Locale/TimeZone/SimpleDateFormat/java.time",
        "PASS clinit probe: kotlin.text.Regex & java.util.regex.Pattern",
        "PASS clinit probe: kotlinx.serialization.json.Json",
        "PASS clinit probe: okhttp3 MediaType/HttpUrl/Headers/RequestBody",
        "PASS clinit probe: 6/6 standard initializer groups",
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
    dispatch_markers = re.findall(
        r"PASS concrete virtual dispatch: (getPopularAnime|fetchPopularAnime) -> ([^\s\[]+)", stdout_text
    )
    if not dispatch_markers:
        problems.append("concrete virtual dispatch declaration for getPopularAnime/fetchPopularAnime is missing")
    for method, declaring in dispatch_markers:
        if (declaring.endswith("AnimeHttpSource;") or declaring.endswith("ParsedAnimeHttpSource;")
                or ("animesource" in declaring and "online" in declaring)):
            problems.append("concrete virtual dispatch for %s resolved to native base class %s"
                            % (method, declaring))
        elif "/animesource/" in declaring:
            problems.append("concrete virtual dispatch for %s resolved to SDK class %s instead of extension bytecode"
                            % (method, declaring))
    chain = re.search(
        r"PASS interceptor chain: runs=(\d+) appInterceptors=(\d+) networkInterceptors=(\d+) maxDepth=(\d+) errors=0",
        stdout_text,
    )
    if not chain:
        problems.append("interceptor chain PASS marker missing details")
    else:
        runs, app_steps, net_steps, max_depth = (int(group) for group in chain.groups())
        if runs <= 0 or (app_steps + net_steps) <= 0:
            problems.append("interceptor chain was not traversed (runs=%d steps=%d)" % (runs, app_steps + net_steps))
        if max_depth <= 0 or max_depth > 32:
            problems.append("interceptor chain depth out of range: %d" % max_depth)
        if (traits or {}).get("add_interceptor_refs") and (app_steps + net_steps) <= 0:
            problems.append("extension declares OkHttp interceptors but none were invoked")
    headers_marker = re.search(r"PASS headersBuilder: ([^\n]+)", stdout_text)
    if not headers_marker:
        problems.append("headersBuilder PASS marker missing")
    else:
        if (traits or {}).get("headers_builder_override") and "override exercised" not in headers_marker.group(1):
            problems.append("headersBuilder() override from DEX was not exercised")
    if (traits or {}).get("suspend_entries"):
        if "via TachianimeContinuation" not in stdout_text:
            problems.append("suspend AnimeHttpSource entry did not use TachianimeContinuation")
    if real_http_enabled:
        real_http = re.search(
            r"PASS real HTTP: successes=(\d+) attempts=(\d+) networkFailures=(\d+) fixtureFallbacks=(\d+)",
            stdout_text,
        )
        if not real_http:
            problems.append("real HTTP PASS marker missing")
        else:
            successes, attempts, failures, fallbacks = (int(group) for group in real_http.groups())
            if successes <= 0 or attempts <= 0:
                problems.append("no real HTTP response completed through the interceptor chain")
            if successes > attempts:
                problems.append("inconsistent real HTTP counters")
            if fallbacks > 0:
                log("%s: INFO %d request(s) parsed deterministic fixture HTML after real HTTP refusal/error (real successes=%d)"
                    % (label, fallbacks, successes))
    if "PASS elements backing fields:" in stdout_text:
        backing = re.search(r"PASS elements backing fields: (\d+) list\(s\), (\d+) element\(s\)", stdout_text)
        if not backing or int(backing.group(1)) <= 0 or int(backing.group(2)) <= 0:
            problems.append("elements backing-field verification count is zero")
    for line in stdout_text.splitlines():
        stripped = line.strip()
        if stripped.startswith("FAIL "):
            problems.append(stripped[:200])
    if problems:
        for problem in problems:
            log("%s: FAIL (%s)" % (label, problem))
    return not problems


def ensure_reentrant_scheduler_object(objects, build_dir, log_fn):
    """Adds the nested native-callback guard to the E2E bjvm link when the vendored
    roundrobin scheduler lacks it. The same guard must be applied to the app runtime:
    without it, invoking an OkHttp interceptor (or headersBuilder) through
    dv_vm_invoke_ref from a native shim re-enters the outer pending call and loops.
    The patch is compiled into the E2E build directory only; Vendor/ is never modified."""
    vendor_src = os.path.join(ROOT, "Vendor", "bjvm", "vm", "roundrobin_scheduler.c")
    if not os.path.isfile(vendor_src):
        return objects
    with open(vendor_src, "r", encoding="utf-8") as handle:
        source = handle.read()
    if "rr_reentrant_depth" in source:
        log_fn("bjvm scheduler already has the nested native-callback guard")
        return objects
    patched = source.replace(
        '#include "exceptions.h"',
        '#include "exceptions.h"\n\nstatic __thread int rr_reentrant_depth = 0;',
        1,
    )
    step_old = "scheduler_status_t rr_scheduler_step(rr_scheduler *scheduler) {\n  impl *impl = scheduler->_impl;\n"
    step_new = (
        "scheduler_status_t rr_scheduler_step(rr_scheduler *scheduler) {\n"
        "  if (rr_reentrant_depth > 0) {\n"
        "    return SCHEDULER_RESULT_DONE;\n"
        "  }\n"
        "  impl *impl = scheduler->_impl;\n"
    )
    if step_old not in patched:
        log_fn("roundrobin_scheduler.c layout changed; nested callback guard not applied")
        return objects
    patched = patched.replace(step_old, step_new, 1)
    call_old = (
        "  pending_call *call = &info->call_queue[0];\n"
        "  future_t fut = call_interpreter(&call->call);\n"
    )
    call_new = (
        "  pending_call *call = &info->call_queue[0];\n"
        "  rr_reentrant_depth++;\n"
        "  future_t fut = call_interpreter(&call->call);\n"
        "  rr_reentrant_depth--;\n"
    )
    if call_old not in patched:
        log_fn("roundrobin_scheduler.c step layout changed; nested callback guard not applied")
        return objects
    patched = patched.replace(call_old, call_new, 1)
    run_old = (
        "execution_record *rr_scheduler_run(rr_scheduler *scheduler, call_interpreter_t call) {\n"
        "  vm_thread *thread = call.args.thread;\n"
        "  thread_info *info = get_or_create_thread_info(scheduler->_impl, thread);\n"
    )
    run_new = (
        "execution_record *rr_scheduler_run(rr_scheduler *scheduler, call_interpreter_t call) {\n"
        "  vm_thread *thread = call.args.thread;\n"
        "  if (rr_reentrant_depth > 0) {\n"
        "    stack_value *args_copy = calloc(method_argc(call.args.method), sizeof(stack_value));\n"
        "    memcpy(args_copy, call.args.args, sizeof(stack_value) * method_argc(call.args.method));\n"
        "    call.args.args = args_copy;\n"
        "    execution_record *rec = calloc(1, sizeof(execution_record));\n"
        "    rec->status = SCHEDULER_RESULT_MORE;\n"
        "    rec->vm = scheduler->vm;\n"
        "    rec->thread = thread;\n"
        "    rec->_impl = scheduler->_impl;\n"
        "    rec->js_handle = -1;\n"
        "    rr_reentrant_depth++;\n"
        "    thread->stack.synchronous_depth++;\n"
        "    future_t fut;\n"
        "    int guard = 0;\n"
        "    do {\n"
        "      fut = call_interpreter(&call);\n"
        "      if (fut.status != FUTURE_READY) {\n"
        "        struct timespec ts = {0, 1000000};\n"
        "        nanosleep(&ts, NULL);\n"
        "      }\n"
        "    } while (fut.status != FUTURE_READY && ++guard < 100000);\n"
        "    thread->stack.synchronous_depth--;\n"
        "    rr_reentrant_depth--;\n"
        "    rec->status = fut.status == FUTURE_READY ? SCHEDULER_RESULT_DONE : SCHEDULER_RESULT_MORE;\n"
        "    rec->returned = call._result;\n"
        "    free(call.args.args);\n"
        "    return rec;\n"
        "  }\n"
        "  thread_info *info = get_or_create_thread_info(scheduler->_impl, thread);\n"
    )
    if run_old not in patched:
        log_fn("roundrobin_scheduler.c run layout changed; nested callback guard not applied")
        return objects
    patched = patched.replace(run_old, run_new, 1)
    patched_path = os.path.join(build_dir, "roundrobin_scheduler_reentrant.c")
    with open(patched_path, "w", encoding="utf-8") as handle:
        handle.write(patched)
    obj_path = os.path.join(build_dir, "roundrobin_scheduler_reentrant.o")
    cmd = [
        CC, "-std=gnu2x", "-g", "-O1", "-fno-omit-frame-pointer", "-w",
        "-I", os.path.join(ROOT, "Vendor", "bjvm", "vm"),
        "-I", os.path.join(ROOT, "Vendor", "bjvm", "vm", "wasm"),
        "-I", os.path.join(ROOT, "Vendor", "bjvm", "vendor"),
        "-I", os.path.join(ROOT, "Vendor", "bjvm", "bridge"),
    ]
    zlib_dir = os.path.join(build_dir, "zlib-1.3.1")
    if os.path.isdir(zlib_dir):
        cmd += ["-I", zlib_dir]
    cmd += ["-c", patched_path, "-o", obj_path]
    proc = run(cmd, capture=True)
    if proc.returncode != 0:
        log_fn("failed to compile nested-callback scheduler guard: %s" % ((proc.stderr or proc.stdout or "").strip()[:300]))
        return objects
    replaced = False
    updated = []
    for obj in objects:
        if os.path.basename(obj).endswith("roundrobin_scheduler.o"):
            updated.append(obj_path)
            replaced = True
        else:
            updated.append(obj)
    if not replaced:
        updated.append(obj_path)
    log_fn("nested native-callback scheduler guard enabled for E2E (Vendor/bjvm roundrobin_scheduler.c lacks it)")
    return updated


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
    objects = ensure_reentrant_scheduler_object(objects, build_dir, log_fn)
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


PROBE_DEX_NAME = "clinit-probe.dex"
PROBE_RUNTIME_DIR_NAME = "runtime-with-probe"


def prepare_clinit_probe(work_dir, runtime_dir):
    """Builds the generic standard-library <clinit> probe DEX and probe JAR.

    A temporary runtime directory mirrors the bundled runtime JARs and adds a
    probe JAR carrying META-INF/services and .properties resources so resource
    loading and ServiceLoader are exercised across the whole classpath.
    """
    probe_dex = os.path.join(work_dir, PROBE_DEX_NAME)
    probe_jar = os.path.join(work_dir, "tachianime-clinit-probe.jar")
    generator = os.path.join(HERE, "make_clinit_probe.py")
    proc = run([sys.executable, generator, "--dex", probe_dex, "--jar", probe_jar], capture=True)
    if proc.returncode != 0 or not os.path.isfile(probe_dex) or not os.path.isfile(probe_jar):
        log("FAILED: cannot build clinit probe: %s" % ((proc.stderr or proc.stdout or "").strip()[:300]))
        return None, None
    probe_runtime = os.path.join(work_dir, PROBE_RUNTIME_DIR_NAME)
    if os.path.isdir(probe_runtime):
        shutil.rmtree(probe_runtime)
    os.makedirs(probe_runtime)
    for name in sorted(os.listdir(runtime_dir)):
        if not name.endswith(".jar"):
            continue
        source = os.path.abspath(os.path.join(runtime_dir, name))
        target = os.path.join(probe_runtime, name)
        try:
            os.symlink(source, target)
        except OSError:
            shutil.copyfile(source, target)
    shutil.copyfile(probe_jar, os.path.join(probe_runtime, os.path.basename(probe_jar)))
    log("clinit probe ready: %s + %s (runtime dir: %s)"
        % (os.path.basename(probe_dex), os.path.basename(probe_jar), probe_runtime))
    return probe_dex, probe_runtime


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
    parser.add_argument("--no-real-http", action="store_true",
                        help="disable the real HTTP transport through the interceptor chain (fixture/live mode)")
    args = parser.parse_args(argv)
    live_enabled = args.live or str(os.environ.get("TACHIANIME_E2E_LIVE", "")).lower() in ("1", "true", "yes")
    real_http_env = str(os.environ.get("TACHIANIME_E2E_REAL_HTTP", "1")).strip().lower()
    real_http_enabled = (not args.no_real_http) and real_http_env not in ("0", "false", "no")
    log("real HTTP end-to-end through indexed interceptor chain: %s" % ("enabled" if real_http_enabled else "disabled"))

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

    probe_dex, probe_runtime_dir = prepare_clinit_probe(work_dir, runtime_dir)
    if not probe_dex or not probe_runtime_dir:
        return 1
    run_runtime_dir = probe_runtime_dir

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
        r8_markers = r8_dex_marker_count(dex_files)
        log("%s: R8-minified DEX marker(s) r8-map-id-*: %d" % (label, r8_markers))
        version = source.get("version") or "unknown"
        harness_dex_files = list(dex_files)
        if synthetic_second_dex:
            harness_dex_files.append(synthetic_second_dex)
            log("%s: multi-DEX merge check enabled with synthetic classes2.dex (%s)"
                % (label, os.path.basename(synthetic_second_dex)))
        harness_dex_files.append(probe_dex)
        log("%s: standard <clinit> probe enabled (%s)" % (label, os.path.basename(probe_dex)))
        log("running %s (version %s, %d DEX image(s): %s)"
            % (label, version, len(harness_dex_files),
               ", ".join(os.path.basename(p) for p in harness_dex_files)))
        jar_path = os.path.join(jar_dir, "%s.jar" % slug)
        if os.path.exists(jar_path):
            os.remove(jar_path)
        run_env = os.environ.copy()
        run_env["TACHIANIME_JVM_RUNTIME_DIR"] = runtime_dir
        run_env["TACHIANIME_E2E_REAL_HTTP"] = "1" if real_http_enabled else "0"
        run_env.setdefault("TACHIANIME_E2E_ALLOW_FIXTURE_FALLBACK", "1")
        if args.verbose:
            run_env["TACHIANIME_SMOKE_TRACE"] = "1"
        proc = run([binary, label, run_runtime_dir, jar_path] + harness_dex_files, capture=True, env=run_env)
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
        if not verify_harness_output(label, proc.stdout or "", real_http_enabled, source.get("traits")):
            failures.append(label)
            continue
        jar_failures, _main_class, _declared_count = verify_translated_jar(jar_path, harness_dex_files, label)
        if jar_failures:
            for message in jar_failures:
                log(message)
            failures.append(label)
            continue
        log("%s: PASS (multi-DEX translation, ExtensionGenerated, concrete virtual dispatch, getFilterList, "
            "getPopularAnime(1) + getSearchAnime(1, naruto) via TachianimeContinuation, "
            "indexed interceptor chain, headersBuilder, real HTTP, Elements/ArrayList backing fields, "
            "standard <clinit> probe 6/6, no ExceptionInInitializerError)"
            % label)

        source_live = [(kind, info) for (live_slug, kind), info in live_fetched.items() if live_slug == slug]
        if live_enabled and live_dir and source_live:
            live_jar_path = os.path.join(jar_dir, "%s.live.jar" % slug)
            if os.path.exists(live_jar_path):
                os.remove(live_jar_path)
            live_env = run_env.copy()
            live_env["TACHIANIME_E2E_REAL_HTTP"] = "0"
            live_env["TACHIANIME_E2E_LIVE_HTML_DIR"] = live_dir
            live_env["TACHIANIME_E2E_LIVE_ALLOW_EMPTY"] = "1"
            live_proc = run([binary, label + " [live]", run_runtime_dir, live_jar_path] + harness_dex_files,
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
                    "PASS source base class:" not in live_out or
                    "PASS interceptor chain:" not in live_out or
                    "PASS headersBuilder:" not in live_out or
                    "PASS clinit guard: no ExceptionInInitializerError" not in live_out or
                    "PASS clinit probe: 6/6 standard initializer groups" not in live_out):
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
