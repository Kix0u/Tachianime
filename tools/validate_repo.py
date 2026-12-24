#!/usr/bin/env python3
"""Static validation for the Tachianime repository.

Checks:
  1. Project identity: no reference to unrelated anime applications or their sites.
  2. Valid JSON files.
  3. JavaScript syntax (node --check).
  4. Unfinished markers (TODO, FIXME, "not implemented", "unimplemented") in Swift / JS.
  5. Duplicate top-level Swift type declarations (non-private, across the module) and duplicate
     Swift file names inside one target (Xcode *.stringsdata output collision).
  6. Balanced delimiters in Swift files (comments and string literals ignored).
  7. Required paths and repository layout.
  8. CI workflow and XcodeGen contract tokens.
  9. Pure native extension engine sanity (no bundled demo repository, no JavaScript engine,
     native shims registered, interactive WebView sheet attached at the app root).

Usage: python3 tools/validate_repo.py [--root PATH]
Exit code 0 when no failure is found, 1 otherwise.
"""

import argparse
import json
import os
import re
import shutil
import subprocess
import sys

SKIP_DIRS = {
    ".git", ".build", ".swiftpm", "build", "DerivedData", "node_modules",
    "Payload", "xcuserdata", "Tachianime.xcodeproj", "_reference_anikku", ".review_tmp",
}

# Names are split so that this validator never matches itself.
_IDENTITY_WORDS = [
    "an" + "ikku",
    "tachi" + "manga",
    "ani" + "yomi",
    "tachi" + "yomi",
    "komi" + "kku",
    "mi" + "hon",
]
IDENTITY_PATTERNS = [
    re.compile(r"(?<![A-Za-z0-9])" + re.escape(word) + r"(?![A-Za-z0-9])", re.IGNORECASE)
    for word in _IDENTITY_WORDS
]
_IDENTITY_URLS = [
    "komi" + "kku-app", "ani" + "kku-app", "tachi" + "manga.app",
    "ani" + "yomi.org", "tachi" + "yomi.org", "mi" + "hon.app",
]
IDENTITY_URL_PATTERNS = [re.compile(re.escape(part), re.IGNORECASE) for part in _IDENTITY_URLS]

# Single technical alignment reference, allowed only in docs/ARCHITECTURE.md.
ALLOWED_REFERENCE_URL = "https://github.com/" + "komi" + "kku-app/" + "ani" + "kku"
ALLOWED_REFERENCE_PATH = "docs/ARCHITECTURE.md"

IDENTITY_SUFFIXES = {".md", ".swift", ".js", ".c", ".h", ".yml", ".yaml", ".json", ".plist", ".txt"}
IDENTITY_NAMES = {"README.md", "project.yml"}
IDENTITY_PREFIXES = ("docs/", ".github/")

MARKER_PATTERNS = [
    ("TODO", re.compile(r"\bTODO\b")),
    ("FIXME", re.compile(r"\bFIXME\b")),
    ("not implemented", re.compile(r"not\s+implemented", re.IGNORECASE)),
    ("unimplemented", re.compile(r"\bunimplemented\b", re.IGNORECASE)),
]

REQUIRED_PATHS = [
    "project.yml",
    "README.md",
    "LICENSE",
    ".github/workflows/build-ios.yml",
    "Tachianime/TachianimeApp.swift",
    "Tachianime/Assets.xcassets/AppIcon.appiconset/Contents.json",
    "Tachianime/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png",
    "Tachianime/Assets.xcassets/AccentColor.colorset/Contents.json",
    "Tachianime/Assets.xcassets/LaunchBackground.colorset/Contents.json",
    "TachianimeKit/Package.swift",
    "docs/ARCHITECTURE.md",
    "docs/BUILD.md",
    "docs/EXTENSIONS.md",
    "docs/CONTRACTS.md",
    "TachianimeKit/Sources/TachianimeKit/App/TachianimeRootView.swift",
    "TachianimeKit/Sources/TachianimeKit/App/RootTabView.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/App/AppEnvironment.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Settings/AppSettings.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Models/CoreModels.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Models/ExtensionModels.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Models/JSONValue.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Models/TrackerModels.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Models/DownloadModels.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Models/BackupModels.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Models/PlaybackModels.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Database/AppDatabase.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Database/Migrations.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Database/RecordConformances.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Stores/LibraryStore.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Extensions/ExtensionManager.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Extensions/ExtensionRuntime.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Extensions/ExtensionRepositoryService.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Extensions/HeadlessWebView.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Player/PlayerViewModel.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Player/AVPlayerEngine.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Player/MPVPlayerEngine.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Player/AniSkipService.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Trackers/TrackerManager.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Downloads/DownloadManager.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Downloads/HLSDownloader.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Backup/BackupService.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/DesignSystem/DesignSystem.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Library/LibraryView.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Details/AnimeDetailView.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/PlayerUI/PlayerScreen.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Browse/BrowseHomeView.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Browse/BrowsePreferences.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Browse/BrowseResultsComponents.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Browse/BrowseScreen.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Browse/BrowseSourceScreen.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Browse/BrowseTabComponents.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Browse/ExtensionDetailsScreen.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Browse/ExtensionReposView.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Browse/ExtensionsTabView.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Browse/FeedScreen.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Browse/GlobalSearchScreen.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Browse/MigrationSourcesTabView.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Browse/SourceFilterSheet.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Browse/SourcesTabView.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Browse/Stream6Shared.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Search/GlobalSearchView.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Extensions/ExtensionStoreView.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Extensions/ExtensionBrowseView.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Extensions/ExtensionFilterSheet.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Extensions/ExtensionPreferencesView.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Feed/FeedView.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Downloads/DownloadsView.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/History/HistoryView.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Stats/StatisticsView.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Settings/SettingsView.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Trackers/TrackerSettingsView.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Trackers/TrackingSheetView.swift",
    "TachianimeKit/Sources/TachianimeKit/Features/Backup/BackupView.swift",
    "TachianimeKit/Sources/CDalvikVM/include/CDalvikVM.h",
    "TachianimeKit/Sources/CDalvikVM/DexParser.h",
    "TachianimeKit/Sources/CDalvikVM/DexParser.c",
    "TachianimeKit/Sources/CDalvikVM/DexToClass.h",
    "TachianimeKit/Sources/CDalvikVM/DexToClass.c",
    "TachianimeKit/Sources/CDalvikVM/NativeStubs.h",
    "TachianimeKit/Sources/CDalvikVM/NativeStubs.c",
    "TachianimeKit/Sources/CDalvikVM/JvmBackend.h",
    "TachianimeKit/Sources/CDalvikVM/JvmBackend.c",
    "TachianimeKit/Sources/CDalvikVM/tjvm_bridge.h",
    "Vendor/bjvm/UPSTREAM.md",
    "Vendor/bjvm/LICENSE",
    "Vendor/bjvm/bridge/tjvm_bridge.h",
    "Vendor/bjvm/bridge/tjvm_bridge.c",
    "Vendor/bjvm/vm/bjvm.c",
    "scripts/fetch_jvm_runtime.sh",
    "Resources/JvmRuntime/manifest.json",
    "Resources/JvmRuntime/README.md",
    "Resources/JvmRuntime/.gitignore",
    "TachianimeKit/Sources/TachianimeKit/Core/DalvikVM/ApkExtractor.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/DalvikVM/DalvikExtensionStorage.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/Extensions/JvmExtensionRuntime.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/DalvikVM/DalvikSession.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/DalvikVM/DalvikTypes.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/DalvikVM/DalvikVM.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/DalvikVM/DexToClassConverter.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/DalvikVM/ExtensionSourceShims.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/ExtensionPreferencesBridge.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/KotlinStdlibShims.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/LangCollectionShims.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/LangCoreShims.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/LangJsoupShims.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/LangKotlinExtraShims.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/LangKotlinShims.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/LangMiscJavaShims.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/PlatformAndroidShims.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/PlatformCoroutineShims.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/PlatformCryptoShims.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/PlatformDataImageShims.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/PlatformExtensionSupportShims.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/PlatformExtraShims.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/PlatformInjektShims.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/PlatformNetworkShims.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/PlatformOkHttpShims.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/PlatformOkioShims.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/PlatformPreferenceShims.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/PlatformSerializationShims.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/PlatformWebSupport.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/PlatformWebViewShims.swift",
    "TachianimeKit/Sources/TachianimeKit/Core/ExtensionShims/WebViewBridgeController.swift",
    "Tachianime/Tachianime-Bridging-Header.h",
    "tools/dalvik_selftest/make_fixture.py",
    "tools/dalvik_selftest/selftest.c",
    "tools/dalvik_selftest/parser_selftest.c",
    "tools/bjvm_selftest/build_and_run.sh",
    "tools/dex_to_class_selftest/selftest.c",
    "tools/dex_to_class_selftest/run_selftest.sh",
    "tools/jvm_backend_selftest/run_selftest.sh",
    "tools/apk_e2e/fetch_real_apks.py",
    "tools/apk_e2e/real_apk_smoke.c",
    "tools/apk_e2e/real_apk_e2e.py",
]

WORKFLOW_TOKENS = [
    "macos-26-intel",
    "ubuntu-latest",
    "timeout-minutes: 20",
    "timeout-minutes: 45",
    "Verify engine",
    "actions/cache@v4",
    "-clonedSourcePackagesDirPath .build/SourcePackages",
    "workflow_dispatch",
    "pull_request",
    "branches: [main]",
    "brew install xcodegen",
    "xcodegen generate",
    "-resolvePackageDependencies",
    "-configuration Release",
    "-sdk iphoneos",
    'CODE_SIGN_IDENTITY=""',
    "ARCHS=arm64",
    "-Werror",
    "iPhoneOS SDK",
    "CODE_SIGNING_ALLOWED=NO",
    "CODE_SIGNING_REQUIRED=NO",
    "Payload",
    "Tachianime-unsigned.ipa",
    "Tachianime-unsigned-ipa",
    "actions/checkout@v5",
    "actions/upload-artifact",
    "scripts/fetch_jvm_runtime.sh",
    "--verify-only",
    "Verify bjvm interpreter engine",
    "tools/bjvm_selftest/build_and_run.sh",
    "Verify DEX to class translator",
    "tools/dex_to_class_selftest/run_selftest.sh",
    "Verify JVM backend engine",
    "tools/jvm_backend_selftest/run_selftest.sh",
    "Verify DEX parser self-test",
    "tools/dalvik_selftest/make_fixture.py",
    "tools/dalvik_selftest/parser_selftest.c",
    "DexParser.c",
    "Real APK extension smoke test",
    "tools/apk_e2e/real_apk_e2e.py",
    "JvmRuntime/jdk23.jar",
    "kotlin-stdlib-",
    "kotlinx-serialization-json-jvm-",
    "kotlinx-coroutines-core-jvm-",
]

PROJECT_TOKENS = [
    'iOS: "17.0"',
    'SWIFT_VERSION: "5.0"',
    "TachianimeKit",
    "schemes:",
    "Tachianime:",
    "tachianime",
    "UIBackgroundModes",
    "NSAppTransportSecurity",
    "NSAllowsArbitraryLoads: true",
    "NSFaceIDUsageDescription",
    "ITSAppUsesNonExemptEncryption",
    "CFBundleURLSchemes",
    "SWIFT_OBJC_BRIDGING_HEADER",
    "Tachianime-Bridging-Header.h",
    "Core/DalvikVM",
    "Core/ExtensionShims",
    "Features/Browse",
    "BjvmEngine",
    "Vendor/bjvm/vm",
    "GCC_C_LANGUAGE_STANDARD: gnu2x",
    "Resources/JvmRuntime",
    "buildPhase: resources",
    "libz.tbd",
]

PACKAGE_TOKENS = [
    "CDalvikVM",
    "Sources/CDalvikVM",
    "publicHeadersPath",
]

SWIFT_KEYWORDS = {
    "func", "var", "let", "subscript", "init", "deinit", "override", "final",
    "private", "public", "fileprivate", "internal", "open", "static", "required",
    "convenience", "dynamic", "mutating", "nonmutating", "lazy", "weak", "unowned",
}


def rel(root, path):
    return os.path.relpath(path, root).replace(os.sep, "/")


def walk_files(root):
    result = []
    for current, dirs, files in os.walk(root):
        dirs[:] = sorted(d for d in dirs if d not in SKIP_DIRS)
        for name in sorted(files):
            result.append(os.path.join(current, name))
    return result


def read_text(path):
    with open(path, "rb") as handle:
        data = handle.read()
    if b"\x00" in data[:4096]:
        return None
    return data.decode("utf-8", errors="replace")


# ---------------------------------------------------------------------------
# Swift scanning
# ---------------------------------------------------------------------------

def mask_swift(source):
    """Replaces comments and string literal contents with spaces (newlines kept).

    Returns (masked_text, errors, top_level_types).
    """
    n = len(source)
    out = list(source)
    errors = []

    def blank(start, end):
        for k in range(start, min(end, n)):
            if out[k] != "\n":
                out[k] = " "

    def skip_block_comment(pos):
        depth = 1
        j = pos + 2
        while j < n and depth > 0:
            if source.startswith("/*", j):
                depth += 1
                j += 2
            elif source.startswith("*/", j):
                depth -= 1
                j += 2
            else:
                j += 1
        if depth > 0:
            errors.append((line_of(source, pos), "commentaire bloc non fermé"))
        return j

    def skip_line_comment(pos):
        j = source.find("\n", pos)
        return n if j == -1 else j

    def skip_interpolation(pos):
        # pos points just after the opening parenthesis.
        depth = 1
        j = pos
        while j < n and depth > 0:
            ch = source[j]
            if ch == "/" and j + 1 < n and source[j + 1] == "/":
                j = skip_line_comment(j)
                continue
            if ch == "/" and j + 1 < n and source[j + 1] == "*":
                j = skip_block_comment(j)
                continue
            if ch == "(":
                depth += 1
                j += 1
                continue
            if ch == ")":
                depth -= 1
                j += 1
                continue
            if ch == '"' or ch == "#":
                k = j
                hashes = 0
                while k < n and source[k] == "#":
                    hashes += 1
                    k += 1
                if k < n and source[k] == '"':
                    j = skip_string(k, hashes)
                    continue
            j += 1
        return j

    def skip_string(quote_pos, hashes):
        multiline = source.startswith('"""', quote_pos)
        opener_len = 3 if multiline else 1
        delim = ('"""' if multiline else '"') + ("#" * hashes)
        j = quote_pos + opener_len
        raw = hashes > 0
        while j < n:
            if source.startswith(delim, j):
                return j + len(delim)
            ch = source[j]
            if not multiline and ch == "\n":
                errors.append((line_of(source, quote_pos), "chaîne non fermée"))
                return j
            if raw:
                if ch == "\\" and source.startswith("\\" + ("#" * hashes) + "(", j):
                    j = skip_interpolation(j + 1 + hashes + 1)
                    continue
                j += 1
            else:
                if ch == "\\":
                    nxt = source[j + 1] if j + 1 < n else ""
                    if nxt == "(":
                        j = skip_interpolation(j + 2)
                        continue
                    j += 2
                    continue
                j += 1
        errors.append((line_of(source, quote_pos), "chaîne non fermée"))
        return n

    i = 0
    while i < n:
        ch = source[i]
        if ch == "/" and i + 1 < n and source[i + 1] == "/":
            j = skip_line_comment(i)
            blank(i, j)
            i = j
            continue
        if ch == "/" and i + 1 < n and source[i + 1] == "*":
            j = skip_block_comment(i)
            blank(i, j)
            i = j
            continue
        if ch == '"' or ch == "#":
            k = i
            hashes = 0
            while k < n and source[k] == "#":
                hashes += 1
                k += 1
            if k < n and source[k] == '"':
                end = skip_string(k, hashes)
                blank(i, end)
                i = end
                continue
        i += 1

    masked = "".join(out)
    top_level_types = collect_top_level_types(masked)
    return masked, errors, top_level_types


def line_of(text, offset):
    return text.count("\n", 0, offset) + 1


def collect_top_level_types(masked):
    """Returns list of (name, kind, line, is_private) for depth-0 declarations."""
    decl_re = re.compile(
        r"^[ \t]*(?P<mods>(?:(?:@[A-Za-z_][A-Za-z0-9_]*(?:\([^)]*\))?|public|private|fileprivate|internal|open|final|indirect|nonisolated|package)\s+)*)"
        r"(?P<kind>struct|class|enum|actor|protocol)\s+(?P<name>[A-Za-z_][A-Za-z0-9_]*)"
    )
    result = []
    depth = 0
    for lineno, line in enumerate(masked.split("\n"), start=1):
        if depth == 0:
            match = decl_re.match(line)
            if match:
                name = match.group("name")
                if name not in SWIFT_KEYWORDS:
                    mods = match.group("mods").split()
                    is_private = ("private" in mods) or ("fileprivate" in mods)
                    result.append((name, match.group("kind"), lineno, is_private))
        depth += line.count("{") - line.count("}")
    return result


def check_delimiters(masked, original):
    pairs = {"}": "{", ")": "(", "]": "["}
    stack = []
    errors = []
    for idx, ch in enumerate(masked):
        if ch in "{([":
            stack.append((ch, idx))
        elif ch in "})]":
            if not stack:
                errors.append((line_of(original, idx), "délimiteur fermant inattendu '%s'" % ch))
                continue
            opening, open_idx = stack.pop()
            if opening != pairs[ch]:
                errors.append((
                    line_of(original, idx),
                    "délimiteur '%s' fermé par '%s' (ouvert ligne %d)" % (opening, ch, line_of(original, open_idx)),
                ))
    for opening, open_idx in stack[-5:]:
        errors.append((line_of(original, open_idx), "délimiteur '%s' non fermé" % opening))
    return errors


# ---------------------------------------------------------------------------
# Main validation
# ---------------------------------------------------------------------------

def main():
    parser = argparse.ArgumentParser(description="Validate the Tachianime repository.")
    parser.add_argument("--root", default=None, help="Repository root (default: parent of tools/).")
    args = parser.parse_args()

    root = os.path.abspath(args.root or os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
    files = walk_files(root)
    rel_files = [rel(root, path) for path in files]

    failures = []
    warnings = []

    def fail(category, message):
        failures.append((category, message))

    # 1. Identity -----------------------------------------------------------
    identity_scanned = 0
    for path, rel_path in zip(files, rel_files):
        if rel_path == "tools/validate_repo.py":
            continue
        name = os.path.basename(path)
        ext = os.path.splitext(name)[1].lower()
        eligible = (
            name in IDENTITY_NAMES
            or (rel_path.startswith(IDENTITY_PREFIXES) and ext in IDENTITY_SUFFIXES)
            or ext in {".swift", ".js", ".c", ".h"}
        )
        if not eligible:
            continue
        text = read_text(path)
        if text is None:
            continue
        identity_scanned += 1
        for lineno, line in enumerate(text.split("\n"), start=1):
            scan_line = line
            if rel_path == ALLOWED_REFERENCE_PATH:
                scan_line = scan_line.replace(ALLOWED_REFERENCE_URL, "")
            for pattern in IDENTITY_PATTERNS + IDENTITY_URL_PATTERNS:
                match = pattern.search(scan_line)
                if match:
                    fail("identite", "%s:%d : référence interdite « %s »" % (rel_path, lineno, match.group(0)))
                    break

    # 2. JSON ---------------------------------------------------------------
    json_files = [p for p in files if p.lower().endswith(".json")]
    for path in json_files:
        rel_path = rel(root, path)
        try:
            with open(path, "r", encoding="utf-8") as handle:
                json.load(handle)
        except Exception as exc:  # noqa: BLE001 - report every parse error
            fail("json", "%s : JSON invalide (%s)" % (rel_path, exc))

    # 3. JavaScript ---------------------------------------------------------
    js_files = [p for p in files if p.lower().endswith(".js")]
    node = shutil.which("node")
    if js_files and not node:
        fail("javascript", "node est introuvable : impossible de vérifier la syntaxe JavaScript")
    elif node:
        for path in js_files:
            rel_path = rel(root, path)
            proc = subprocess.run(
                [node, "--check", path],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                timeout=60,
            )
            if proc.returncode != 0:
                detail = (proc.stderr or proc.stdout).strip().splitlines()
                message = " | ".join(detail[:4]) if detail else "code de sortie %d" % proc.returncode
                fail("javascript", "%s : %s" % (rel_path, message))

    # 4. Unfinished markers + 5/6. Swift analysis ----------------------------
    swift_files = [p for p in files if p.lower().endswith(".swift")]
    type_locations = {}
    for path, rel_path in zip(files, rel_files):
        ext = os.path.splitext(path)[1].lower()
        if ext not in {".swift", ".js"}:
            continue
        text = read_text(path)
        if text is None:
            continue

        for marker_name, pattern in MARKER_PATTERNS:
            for lineno, line in enumerate(text.split("\n"), start=1):
                if pattern.search(line):
                    fail("marqueurs", "%s:%d : marqueur inachevé « %s »" % (rel_path, lineno, marker_name))

        if ext != ".swift":
            continue

        masked, mask_errors, top_types = mask_swift(text)
        for lineno, message in mask_errors:
            if "chaîne non fermée" in message:
                warnings.append(("swift", "%s:%d : %s" % (rel_path, lineno, message)))
            else:
                fail("swift", "%s:%d : %s" % (rel_path, lineno, message))

        for lineno, message in check_delimiters(masked, text):
            fail("swift", "%s:%d : %s" % (rel_path, lineno, message))

        for name, kind, lineno, is_private in top_types:
            type_locations.setdefault(name, []).append((rel_path, kind, lineno, is_private))

    for name, entries in sorted(type_locations.items()):
        visible = [entry for entry in entries if not entry[3]]
        if len(visible) >= 2:
            where = ", ".join("%s:%d" % (entry[0], entry[2]) for entry in visible)
            fail("swift", "type de premier niveau dupliqué « %s » : %s" % (name, where))

    # Xcode derives one *.stringsdata per source file from its base name: two Swift files with the
    # same name in one target fail the build with "Multiple commands produce ... .stringsdata".
    for target_root in ("TachianimeKit/Sources/TachianimeKit", "TachianimeKit/Sources/CDalvikVM", "Tachianime"):
        by_name = {}
        for rel_path in rel_files:
            if rel_path.startswith(target_root + "/") and rel_path.lower().endswith(".swift"):
                key = os.path.basename(rel_path).lower()
                by_name.setdefault(key, []).append(rel_path)
        for name, paths in sorted(by_name.items()):
            if len(paths) > 1:
                fail("swift", "nom de fichier Swift dupliqué dans la cible « %s » : %s" % (name, ", ".join(sorted(paths))))

    # 7. Required paths -----------------------------------------------------
    path_set = set(rel_files)
    for required in REQUIRED_PATHS:
        if required not in path_set:
            fail("structure", "fichier requis absent : %s" % required)

    # 8. CI / project contract ---------------------------------------------
    workflow_path = os.path.join(root, ".github", "workflows", "build-ios.yml")
    if os.path.isfile(workflow_path):
        workflow_text = read_text(workflow_path) or ""
        for token in WORKFLOW_TOKENS:
            if token not in workflow_text:
                fail("ci", "workflow : jeton attendu absent « %s »" % token)
        yaml_checked = False
        ruby = shutil.which("ruby")
        if ruby:
            yaml_checked = True
            proc = subprocess.run(
                [ruby, "-ryaml", "-e", "YAML.load_file(ARGV[0])", workflow_path],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                timeout=30,
            )
            if proc.returncode != 0:
                message = " ".join((proc.stderr or proc.stdout).split())[:300]
                fail("ci", "workflow YAML invalide : %s" % message)
        if not yaml_checked:
            try:
                import yaml  # type: ignore

                yaml_checked = True
                with open(workflow_path, "r", encoding="utf-8") as handle:
                    yaml.safe_load(handle)
            except ImportError:
                pass
            except Exception as exc:  # noqa: BLE001
                yaml_checked = True
                fail("ci", "workflow YAML invalide : %s" % str(exc).splitlines()[0][:300])
        if not yaml_checked:
            warnings.append(("ci", "ni ruby ni PyYAML : validation syntaxique YAML du workflow ignorée"))

    project_path = os.path.join(root, "project.yml")
    if os.path.isfile(project_path):
        project_text = read_text(project_path) or ""
        for token in PROJECT_TOKENS:
            if token not in project_text:
                fail("ci", "project.yml : jeton attendu absent « %s »" % token)
        if "TachianimeKit" not in project_text or "package: TachianimeKit" not in project_text:
            fail("ci", "project.yml : la dépendance du paquet local TachianimeKit est incomplète")
        # Granular ATS keys disable NSAllowsArbitraryLoads on iOS 10+, which blocks plain-HTTP sources.
        active_project_lines = [
            line for line in project_text.splitlines() if not line.lstrip().startswith("#")
        ]
        active_project_text = "\n".join(active_project_lines)
        for forbidden in ("NSAllowsArbitraryLoadsForMedia", "NSAllowsArbitraryLoadsInWebContent", "NSAllowsLocalNetworking"):
            if forbidden in active_project_text:
                fail("ci", "project.yml : la clé ATS %s désactive NSAllowsArbitraryLoads sur iOS 10+" % forbidden)

    package_path = os.path.join(root, "TachianimeKit", "Package.swift")
    if os.path.isfile(package_path):
        package_text = read_text(package_path) or ""
        for token in PACKAGE_TOKENS:
            if token not in package_text:
                fail("ci", "Package.swift : jeton attendu absent « %s »" % token)

    # 9. Pure native extension engine --------------------------------------
    sources_dir = os.path.join(root, "TachianimeKit", "Sources")
    legacy_repo = os.path.join(sources_dir, "TachianimeKit", "Resources", "ExtensionRepo")
    if os.path.exists(legacy_repo):
        fail("extensions", "dépôt d'extensions de démonstration encore embarqué : Resources/ExtensionRepo")
    legacy_dalvik = os.path.join(sources_dir, "TachianimeKit", "Core", "Extensions", "Dalvik")
    if os.path.exists(legacy_dalvik):
        fail("extensions", "anciens fichiers Dalvik encore présents : Core/Extensions/Dalvik")
    legacy_runtime = os.path.join(sources_dir, "TachianimeKit", "Core", "DalvikVM", "DalvikRuntime.swift")
    if os.path.exists(legacy_runtime):
        fail("extensions", "ancien chemin DalvikRuntime encore présent : Core/DalvikVM/DalvikRuntime.swift")
    legacy_interpreter = os.path.join(sources_dir, "CDalvikVM", "DalvikInterpreter.c")
    if os.path.exists(legacy_interpreter):
        fail("extensions", "ancien interpréteur DalvikInterpreter encore présent : CDalvikVM/DalvikInterpreter.c")
    extension_runtime_path = os.path.join(sources_dir, "TachianimeKit", "Core", "Extensions", "ExtensionRuntime.swift")
    if os.path.isfile(extension_runtime_path):
        extension_runtime_text = read_text(extension_runtime_path) or ""
        if "JvmExtensionRuntime" not in extension_runtime_text:
            fail("extensions", "ExtensionRuntime.swift : JvmExtensionRuntime n'est pas utilisé")
        if "DalvikRuntime" in extension_runtime_text:
            fail("extensions", "ExtensionRuntime.swift : référence résiduelle à DalvikRuntime")
    converter_path = os.path.join(sources_dir, "TachianimeKit", "Core", "DalvikVM", "DexToClassConverter.swift")
    if os.path.isfile(converter_path):
        converter_text = read_text(converter_path) or ""
        for token in ("verifyTranslatedJar", "classes-translated.classes.txt", "dextoclass-2"):
            if token not in converter_text:
                fail("extensions", "DexToClassConverter.swift : jeton attendu absent « %s »" % token)
    dex_to_class_c_path = os.path.join(sources_dir, "CDalvikVM", "DexToClass.c")
    if os.path.isfile(dex_to_class_c_path):
        if "dex_to_jar_convert_multi" not in (read_text(dex_to_class_c_path) or ""):
            fail("extensions", "DexToClass.c : fusion multi-DEX absente (dex_to_jar_convert_multi)")
    packaged_js = [p for p in rel_files if p.startswith("TachianimeKit/Sources/") and p.lower().endswith(".js")]
    for rel_js in packaged_js:
        fail("extensions", "script JavaScript embarqué dans le paquet : %s" % rel_js)
    embedded_indexes = [p for p in rel_files if p.startswith("TachianimeKit/Sources/") and p.endswith("index.min.json")]
    for rel_index in embedded_indexes:
        fail("extensions", "dépôt index.min.json embarqué dans le paquet : %s" % rel_index)
    for path, rel_path in zip(files, rel_files):
        if not rel_path.endswith(".swift"):
            continue
        text = read_text(path) or ""
        if "JavaScriptCore" in text or re.search(r"\bJSContext\b", text):
            fail("extensions", "%s : moteur JavaScript secondaire interdit" % rel_path)
    okhttp_path = os.path.join(sources_dir, "TachianimeKit", "Core", "ExtensionShims", "PlatformOkHttpShims.swift")
    if os.path.isfile(okhttp_path):
        okhttp_text = read_text(okhttp_path) or ""
        for installer in (
            "installCryptoShims",
            "installOkioShims",
            "installCoroutineShims",
            "installDataImageShims",
            "installExtensionSupportShims",
            "installInjektShims",
            "installNetworkExtensionShims",
            "installPlatformExtraShims",
        ):
            if ("%s(registry: registry" % installer) not in okhttp_text:
                fail("extensions", "shim non enregistré dans installPlatformShims : %s" % installer)
    lang_kotlin_path = os.path.join(sources_dir, "TachianimeKit", "Core", "ExtensionShims", "LangKotlinShims.swift")
    if os.path.isfile(lang_kotlin_path):
        if "installKotlinStdlibShims(registry: registry)" not in (read_text(lang_kotlin_path) or ""):
            fail("extensions", "shim non enregistré : installKotlinStdlibShims")
    header_path = os.path.join(sources_dir, "CDalvikVM", "include", "CDalvikVM.h")
    swift_vm_path = os.path.join(sources_dir, "TachianimeKit", "Core", "DalvikVM", "DalvikVM.swift")
    if os.path.isfile(header_path) and os.path.isfile(swift_vm_path):
        if "dv_vm_resolve_signature" not in (read_text(header_path) or ""):
            fail("extensions", "CDalvikVM.h : dv_vm_resolve_signature absent")
        if "dv_vm_resolve_signature" not in (read_text(swift_vm_path) or ""):
            fail("extensions", "DalvikVM.swift : résolution de signature C non utilisée")
    for rel_path in rel_files:
        lowered = rel_path.lower()
        if rel_path.startswith("TachianimeKit/Sources/") and lowered.endswith((".dex", ".jar", ".apk", ".class")):
            fail("extensions", "binaire d'extension embarqué dans le paquet : %s" % rel_path)
        if rel_path.startswith("tools/") and lowered.endswith((".dex", ".jar", ".apk")):
            fail("extensions", "binaire d'extension versionné dans tools/ : %s" % rel_path)
    if os.path.isfile(workflow_path):
        workflow_text = read_text(workflow_path) or ""
        if "python3 tools/apk_e2e/real_apk_e2e.py" not in workflow_text:
            fail("ci", "workflow : le test de fumée sur extensions réelles n'est pas exécuté")
        if "ubuntu-latest" not in workflow_text or "macos-26-intel" not in workflow_text:
            fail("ci", "workflow : séparation Ubuntu (verify) / macOS (build) absente")
        for jar_token in ("JvmRuntime/jdk23.jar", "kotlin-stdlib-", "kotlinx-serialization-json-jvm-", "kotlinx-coroutines-core-jvm-"):
            if jar_token not in workflow_text:
                fail("ci", "workflow : vérification du JAR runtime absente « %s »" % jar_token)
    root_view_path = os.path.join(sources_dir, "TachianimeKit", "App", "TachianimeRootView.swift")
    if os.path.isfile(root_view_path):
        if ".presentsExtensionWebView()" not in (read_text(root_view_path) or ""):
            fail("extensions", "TachianimeRootView.swift : la feuille WebView interactive n'est pas attachée")
    if os.path.isfile(package_path):
        package_text = read_text(package_path) or ""
        if "JavaScriptCore" in package_text:
            fail("extensions", "Package.swift : dépendance JavaScriptCore interdite")

    # Report ----------------------------------------------------------------
    swift_count = len(swift_files)
    print("Tachianime — validation statique du dépôt")
    print("Racine : %s" % root)
    print(
        "Fichiers analysés : %d Swift, %d JS, %d JSON, %d documents d'identité"
        % (swift_count, len(js_files), len(json_files), identity_scanned)
    )
    print("")

    if failures:
        print("ÉCHECS (%d)" % len(failures))
        for category, message in failures:
            print("  [%s] %s" % (category, message))
        print("")
    if warnings:
        print("AVERTISSEMENTS (%d)" % len(warnings))
        for category, message in warnings:
            print("  [%s] %s" % (category, message))
        print("")

    if not failures and not warnings:
        print("OK — aucune anomalie détectée.")
    elif not failures:
        print("OK — aucune anomalie bloquante (%d avertissement(s))." % len(warnings))
    else:
        print("ÉCHEC — %d anomalie(s) bloquante(s), %d avertissement(s)." % (len(failures), len(warnings)))

    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
