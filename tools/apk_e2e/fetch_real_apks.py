#!/usr/bin/env python3
"""Download two real, public APK extensions and extract all their DEX files.

The repository index is a public JSON list. Entries are selected by the last
component of their package name (``...animesama`` / ``...samehadaku``); the
APK URL is always built from the ``apk`` field of the index entry, below the
``apk/`` directory that sits next to ``index.min.json``.

Every root ``classes*.dex`` member of the archive (``classes.dex``,
``classes2.dex``, ``classes3.dex``, ...) is extracted, sorted in APK order.

Output layout::

    <out-dir>/dex/<slug>/classes.dex   (plus classes2.dex, ... when present)
    <out-dir>/manifest.json            (source labels, versions, APK path, DEX paths)

``--dex-dir`` reuses already extracted DEX trees (``<dex-dir>/<slug>/classes.dex``)
without any network access. ``--offline`` reuses cached archives in
``<out-dir>/downloads`` and fails when an archive is missing.
"""

import argparse
import hashlib
import json
import os
import re
import shutil
import sys
import urllib.request
import zipfile

DEFAULT_INDEX_URL = "https://raw.githubusercontent.com/yuzono/anime-repo/repo/index.min.json"

# (key matched against the package suffix, neutral directory slug, display label)
SOURCES = [
    ("animesama", "fr-source-a", "Anime-Sama"),
    ("samehadaku", "id-source-b", "Samehadaku"),
]

MAX_ARCHIVE_BYTES = 40 * 1024 * 1024
MAX_DEX_BYTES = 32 * 1024 * 1024
USER_AGENT = "Tachianime-E2E/1.0"
DEX_NAME_RE = re.compile(r"^classes(\d*)\.dex$")


def log(message):
    print("[fetch] %s" % message, flush=True)


def dex_sort_key(name):
    """Sorts classes.dex, classes2.dex, ..., classes10.dex in natural order."""
    match = DEX_NAME_RE.match(name)
    if not match:
        return (10 ** 9, name)
    number = match.group(1)
    return (1 if not number else int(number), name)


def http_get(url, timeout=45):
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(request, timeout=timeout) as response:
        return response.read()


def select_entries(index):
    """Returns {key: entry} for every configured source present in the index."""
    selected = {}
    for key, _slug, _label in SOURCES:
        match = None
        for entry in index:
            if not isinstance(entry, dict):
                continue
            pkg = str(entry.get("pkg", "")).lower()
            apk = str(entry.get("apk", "")).lower()
            name = str(entry.get("name", "")).lower()
            tail = pkg.rsplit(".", 1)[-1] if pkg else ""
            if tail == key or (key in apk and pkg.endswith(key)) or name.endswith(key):
                match = entry
                break
        if match is not None:
            selected[key] = match
    return selected


def apk_url_for(index_url, apk_name):
    base = index_url.rsplit("/", 1)[0]
    return "%s/apk/%s" % (base, apk_name)


def extract_dex(apk_path, slug_dir):
    """Extracts every root classes*.dex into slug_dir in natural order."""
    if os.path.isdir(slug_dir):
        for name in os.listdir(slug_dir):
            if DEX_NAME_RE.match(name):
                os.remove(os.path.join(slug_dir, name))
    os.makedirs(slug_dir, exist_ok=True)
    extracted = []
    with zipfile.ZipFile(apk_path) as archive:
        members = [
            (name, archive.getinfo(name).file_size)
            for name in archive.namelist()
            if "/" not in name and DEX_NAME_RE.match(name)
        ]
        if not members:
            raise RuntimeError("no classes*.dex entry in %s" % apk_path)
        members.sort(key=lambda item: dex_sort_key(item[0]))
        for name, size in members:
            if size <= 0 or size > MAX_DEX_BYTES:
                raise RuntimeError("invalid DEX size for %s: %d" % (name, size))
            target = os.path.join(slug_dir, name)
            with archive.open(name) as source, open(target, "wb") as sink:
                shutil.copyfileobj(source, sink)
            if os.path.getsize(target) == 0:
                raise RuntimeError("empty DEX extracted: %s" % target)
            extracted.append(target)
    return extracted


def has_magic(path):
    try:
        with open(path, "rb") as handle:
            return handle.read(4) == b"dex\n"
    except OSError:
        return False


def sha256_of(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(65536), b""):
            digest.update(chunk)
    return digest.hexdigest()[:16]


def manifest_entry(key, slug, label, entry, dex_paths, apk_path=None):
    return {
        "key": key,
        "slug": slug,
        "label": label,
        "name": entry.get("name") if entry else label,
        "version": entry.get("version") if entry else None,
        "pkg": entry.get("pkg") if entry else None,
        "apk": os.path.abspath(apk_path) if apk_path else None,
        "dex": [os.path.abspath(path) for path in dex_paths],
        "dex_names": [os.path.basename(path) for path in sorted(dex_paths, key=lambda p: dex_sort_key(os.path.basename(p)))],
        "sha256": [sha256_of(path) for path in sorted(dex_paths, key=lambda p: dex_sort_key(os.path.basename(p)))],
        "bytes": [os.path.getsize(path) for path in sorted(dex_paths, key=lambda p: dex_sort_key(os.path.basename(p)))],
    }


def copy_existing_dex(dex_dir, slug, target_dir):
    source_dir = os.path.join(dex_dir, slug)
    if not os.path.isdir(source_dir):
        return None
    candidates = sorted(
        (name for name in os.listdir(source_dir) if DEX_NAME_RE.match(name)),
        key=dex_sort_key,
    )
    if not candidates:
        return None
    os.makedirs(target_dir, exist_ok=True)
    for name in os.listdir(target_dir):
        if DEX_NAME_RE.match(name) and name not in candidates:
            os.remove(os.path.join(target_dir, name))
    copied = []
    for name in candidates:
        source = os.path.join(source_dir, name)
        target = os.path.join(target_dir, name)
        if os.path.abspath(source) != os.path.abspath(target):
            shutil.copyfile(source, target)
        copied.append(target)
    return copied


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out-dir", default="/tmp/tachianime-real-apk-e2e", help="working directory for downloads and extracted DEX")
    parser.add_argument("--index-url", default=DEFAULT_INDEX_URL, help="URL of the public extension index")
    parser.add_argument("--dex-dir", default=None, help="directory containing pre-extracted <slug>/classes*.dex trees (no network)")
    parser.add_argument("--offline", action="store_true", help="reuse cached APK archives only, never download")
    args = parser.parse_args(argv)

    out_dir = os.path.abspath(args.out_dir)
    dex_root = os.path.join(out_dir, "dex")
    downloads_dir = os.path.join(out_dir, "downloads")
    os.makedirs(dex_root, exist_ok=True)
    os.makedirs(downloads_dir, exist_ok=True)

    entries = {}
    index_url = args.index_url

    if not args.dex_dir:
        index_cache = os.path.join(downloads_dir, "index.min.json")
        index_text = None
        if args.offline:
            if not os.path.isfile(index_cache):
                log("offline mode: missing cached index %s" % index_cache)
                return 1
            with open(index_cache, "r", encoding="utf-8") as handle:
                index_text = handle.read()
        else:
            try:
                log("downloading index %s" % index_url)
                raw = http_get(index_url)
                index_text = raw.decode("utf-8")
                with open(index_cache, "wb") as handle:
                    handle.write(raw)
            except Exception as exc:  # noqa: BLE001 - report every network error
                if os.path.isfile(index_cache):
                    log("index download failed (%s); using cached copy" % exc)
                    with open(index_cache, "r", encoding="utf-8") as handle:
                        index_text = handle.read()
                else:
                    log("index download failed: %s" % exc)
                    return 1
        try:
            index = json.loads(index_text)
        except ValueError as exc:
            log("invalid index JSON: %s" % exc)
            return 1
        if not isinstance(index, list):
            log("unexpected index root type")
            return 1
        entries = select_entries(index)
        log("index entries: %d, selected sources: %s" % (len(index), ", ".join(sorted(entries)) or "none"))

    manifest = {"sources": []}
    status = 0
    for key, slug, label in SOURCES:
        target_dir = os.path.join(dex_root, slug)
        if args.dex_dir:
            copied = copy_existing_dex(args.dex_dir, slug, target_dir)
            if not copied:
                log("MISSING pre-extracted DEX for %s in %s" % (label, os.path.join(args.dex_dir, slug)))
                status = 1
                continue
            if not all(has_magic(path) for path in copied):
                log("INVALID DEX magic for %s" % label)
                status = 1
                continue
            manifest["sources"].append(manifest_entry(key, slug, label, None, copied))
            log("%s -> %s" % (label, ", ".join(copied)))
            continue

        entry = entries.get(key)
        if entry is None:
            log("source %s not found in index" % label)
            status = 1
            continue
        apk_name = str(entry.get("apk", ""))
        if not apk_name.lower().endswith(".apk") or "/" in apk_name or "\\" in apk_name or ".." in apk_name:
            log("invalid apk field for %s: %r" % (label, apk_name))
            status = 1
            continue
        apk_path = os.path.join(downloads_dir, apk_name)
        if args.offline:
            if not (os.path.isfile(apk_path) and os.path.getsize(apk_path) > 0):
                log("offline mode: missing cached archive %s" % apk_path)
                status = 1
                continue
        elif not (os.path.isfile(apk_path) and os.path.getsize(apk_path) > 0):
            url = apk_url_for(index_url, apk_name)
            try:
                log("downloading %s v%s" % (label, entry.get("version")))
                raw = http_get(url, timeout=60)
                if len(raw) > MAX_ARCHIVE_BYTES:
                    raise RuntimeError("archive too large: %d bytes" % len(raw))
                with open(apk_path, "wb") as handle:
                    handle.write(raw)
            except Exception as exc:  # noqa: BLE001
                log("download failed for %s: %s" % (label, exc))
                status = 1
                continue
        try:
            dex_paths = extract_dex(apk_path, target_dir)
        except Exception as exc:  # noqa: BLE001
            log("extraction failed for %s: %s" % (label, exc))
            status = 1
            continue
        if not all(has_magic(path) for path in dex_paths):
            log("INVALID DEX magic for %s" % label)
            status = 1
            continue
        manifest["sources"].append(manifest_entry(key, slug, label, entry, dex_paths, apk_path))
        log("%s v%s -> %s" % (label, entry.get("version"),
                              ", ".join("%s (%d bytes)" % (os.path.basename(p), os.path.getsize(p)) for p in dex_paths)))

    manifest_path = os.path.join(out_dir, "manifest.json")
    with open(manifest_path, "w", encoding="utf-8") as handle:
        json.dump(manifest, handle, indent=2, ensure_ascii=False)
        handle.write("\n")
    log("manifest: %s" % manifest_path)
    return status


if __name__ == "__main__":
    sys.exit(main())
