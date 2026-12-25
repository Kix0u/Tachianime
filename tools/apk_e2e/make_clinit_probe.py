#!/usr/bin/env python3
"""Builds the generic standard-library <clinit> probe used by the E2E bench.

The probe is a tiny DEX image declaring one class, ``Lclinit/Probe;``, whose
static methods call into the Kotlin/Java runtime classes that extension
``companion object`` initializers commonly touch:

  * ``checkDispatchers``  -> kotlinx.coroutines.Dispatchers.Main/IO/Default
  * ``checkResources``    -> ClassLoader.getResources/getResourceAsStream,
                             ServiceLoader, META-INF/services and .properties
  * ``checkDate``         -> Locale, TimeZone, SimpleDateFormat, java.time
  * ``checkRegex``        -> kotlin.text.Regex and java.util.regex.Pattern
  * ``checkSerialization``-> kotlinx.serialization.json.Json
  * ``checkOkHttp``       -> okhttp3 MediaType/HttpUrl/Headers/RequestBody

The methods return 1 on success and throw ``java.lang.RuntimeException`` when an
assertion fails. Any ``ExceptionInInitializerError`` raised while the JVM
initializes one of those classes propagates to the C harness, which reports the
unwrapped cause chain and fails the run.

A companion ZIP (``write_probe_jar``) provides the probe resources
(``clinit-probe.properties`` and ``META-INF/services/*`` entries) so resource
lookups across the classpath jars are exercised for real.

Usage:
    python3 tools/apk_e2e/make_clinit_probe.py --dex <out.dex> [--jar <out.jar>]
"""

import argparse
import os
import struct
import sys
import zipfile

NO_INDEX = 0xFFFFFFFF
PROBE_CLASS = "Lclinit/Probe;"
PROBE_SUPER = "Ljava/lang/Object;"
RUNTIME_EXCEPTION = "Ljava/lang/RuntimeException;"

PRIMITIVES = ["V", "I", "J", "D", "Z", "B", "C", "S", "F"]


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


def shorty_char(descriptor):
    if descriptor and descriptor[0] in ("L", "["):
        return "L"
    return descriptor[0] if descriptor else "V"


def method_shorty(ret, params):
    return shorty_char(ret) + "".join(shorty_char(p) for p in params)


# ---------------------------------------------------------------------------
# Probe program (symbolic instruction lists; labels are resolved in pass 2)
# ---------------------------------------------------------------------------


def assert_nonnull(reg, message):
    return [("assert_nonnull", reg, message)]


def assert_null(reg, message):
    return [("assert_null", reg, message)]


def assert_true(reg, message):
    return [("assert_true", reg, message)]


def invoke_static(regs, owner, name, sig):
    return [("invoke_static", list(regs), owner, name, sig)]


def invoke_virtual(regs, owner, name, sig):
    return [("invoke_virtual", list(regs), owner, name, sig)]


def invoke_direct(regs, owner, name, sig):
    return [("invoke_direct", list(regs), owner, name, sig)]


def method_check_dispatchers():
    ops = []
    ops += invoke_static([], "Lkotlinx/coroutines/Dispatchers;", "getMain",
                         "()Lkotlinx/coroutines/MainCoroutineDispatcher;")
    ops += [("move_result_object", "v0")]
    ops += assert_nonnull("v0", "Dispatchers.Main is null")
    ops += invoke_static([], "Lkotlinx/coroutines/Dispatchers;", "getIO",
                         "()Lkotlinx/coroutines/CoroutineDispatcher;")
    ops += [("move_result_object", "v0")]
    ops += assert_nonnull("v0", "Dispatchers.IO is null")
    ops += invoke_static([], "Lkotlinx/coroutines/Dispatchers;", "getDefault",
                         "()Lkotlinx/coroutines/CoroutineDispatcher;")
    ops += [("move_result_object", "v0")]
    ops += assert_nonnull("v0", "Dispatchers.Default is null")
    ops += [("const4", "v0", 1), ("return", "v0")]
    return ops


def method_check_resources():
    ops = []
    # ClassLoader.getSystemClassLoader()
    ops += invoke_static([], "Ljava/lang/ClassLoader;", "getSystemClassLoader",
                         "()Ljava/lang/ClassLoader;")
    ops += [("move_result_object", "v0")]
    ops += assert_nonnull("v0", "ClassLoader.getSystemClassLoader is null")

    # A service file and a .properties file shipped by the probe JAR.
    for resource, message in (
        ("META-INF/services/java.nio.charset.spi.CharsetProvider",
         "probe service resource not found"),
        ("clinit-probe.properties", "probe .properties resource not found"),
    ):
        ops += [("const_string", "v1", resource)]
        ops += invoke_virtual(["v0", "v1"], "Ljava/lang/ClassLoader;", "getResourceAsStream",
                              "(Ljava/lang/String;)Ljava/io/InputStream;")
        ops += [("move_result_object", "v2")]
        ops += assert_nonnull("v2", message)

    # Missing resources must return null, not throw NPE or MissingResourceException.
    ops += [("const_string", "v1", "META-INF/absent-clinit-probe.properties")]
    ops += invoke_virtual(["v0", "v1"], "Ljava/lang/ClassLoader;", "getResourceAsStream",
                          "(Ljava/lang/String;)Ljava/io/InputStream;")
    ops += [("move_result_object", "v2")]
    ops += assert_null("v2", "missing resource must be null")
    ops += [("const_string", "v1", "META-INF/absent-clinit-probe.svg")]
    ops += invoke_virtual(["v0", "v1"], "Ljava/lang/ClassLoader;", "getResource",
                          "(Ljava/lang/String;)Ljava/net/URL;")
    ops += [("move_result_object", "v2")]
    ops += assert_null("v2", "missing URL resource must be null")

    # getResources("META-INF/MANIFEST.MF") must enumerate the classpath JARs.
    ops += [("const_string", "v1", "META-INF/MANIFEST.MF")]
    ops += invoke_virtual(["v0", "v1"], "Ljava/lang/ClassLoader;", "getResources",
                          "(Ljava/lang/String;)Ljava/util/Enumeration;")
    ops += [("move_result_object", "v2")]
    ops += assert_nonnull("v2", "getResources returned null")
    ops += invoke_virtual(["v2"], "Ljava/util/Enumeration;", "hasMoreElements", "()Z")
    ops += [("move_result", "v3")]
    ops += assert_true("v3", "getResources enumeration is empty")

    # ServiceLoader over a JDK service provided by sun.nio.cs.StandardCharsets.
    ops += [("const_string", "v1", "java.nio.charset.spi.CharsetProvider")]
    ops += invoke_static(["v1"], "Ljava/lang/Class;", "forName",
                         "(Ljava/lang/String;)Ljava/lang/Class;")
    ops += [("move_result_object", "v2")]
    ops += assert_nonnull("v2", "Class.forName(CharsetProvider) is null")
    ops += invoke_static(["v2"], "Ljava/util/ServiceLoader;", "load",
                         "(Ljava/lang/Class;)Ljava/util/ServiceLoader;")
    ops += [("move_result_object", "v3")]
    ops += assert_nonnull("v3", "ServiceLoader.load returned null")
    ops += invoke_virtual(["v3"], "Ljava/util/ServiceLoader;", "iterator",
                          "()Ljava/util/Iterator;")
    ops += [("move_result_object", "v2")]
    ops += assert_nonnull("v2", "ServiceLoader.iterator returned null")
    ops += invoke_virtual(["v2"], "Ljava/util/Iterator;", "hasNext", "()Z")
    ops += [("move_result", "v3")]
    ops += assert_true("v3", "ServiceLoader found no CharsetProvider")
    ops += invoke_virtual(["v2"], "Ljava/util/Iterator;", "next", "()Ljava/lang/Object;")
    ops += [("move_result_object", "v3")]
    ops += assert_nonnull("v3", "ServiceLoader.next returned null")

    # ServiceLoader over coroutines' MainDispatcherFactory (absent providers are valid).
    ops += [("const_string", "v1", "kotlinx.coroutines.internal.MainDispatcherFactory")]
    ops += invoke_static(["v1"], "Ljava/lang/Class;", "forName",
                         "(Ljava/lang/String;)Ljava/lang/Class;")
    ops += [("move_result_object", "v2")]
    ops += assert_nonnull("v2", "Class.forName(MainDispatcherFactory) is null")
    ops += invoke_static(["v2"], "Ljava/util/ServiceLoader;", "load",
                         "(Ljava/lang/Class;)Ljava/util/ServiceLoader;")
    ops += [("move_result_object", "v3")]
    ops += assert_nonnull("v3", "ServiceLoader.load(MainDispatcherFactory) returned null")
    ops += invoke_virtual(["v3"], "Ljava/util/ServiceLoader;", "iterator",
                          "()Ljava/util/Iterator;")
    ops += [("move_result_object", "v2")]
    ops += assert_nonnull("v2", "MainDispatcherFactory iterator is null")
    ops += invoke_virtual(["v2"], "Ljava/util/Iterator;", "hasNext", "()Z")
    ops += [("move_result", "v3")]

    # System properties used by coroutines' fast service loader.
    ops += [("const_string", "v1", "kotlinx.coroutines.fast.service.loader")]
    ops += invoke_static(["v1"], "Ljava/lang/System;", "getProperty",
                         "(Ljava/lang/String;)Ljava/lang/String;")
    ops += [("move_result_object", "v2")]
    ops += [("const4", "v0", 1), ("return", "v0")]
    return ops


def method_check_date():
    ops = []
    ops += invoke_static([], "Ljava/util/Locale;", "getDefault", "()Ljava/util/Locale;")
    ops += [("move_result_object", "v0")]
    ops += assert_nonnull("v0", "Locale.getDefault is null")
    for field in ("ROOT", "US", "FRANCE"):
        ops += [("sget_object", "v0", "Ljava/util/Locale;", field, "Ljava/util/Locale;")]
        ops += assert_nonnull("v0", "Locale.%s is null" % field)

    for zone in ("UTC", "Europe/Paris"):
        ops += [("const_string", "v1", zone)]
        ops += invoke_static(["v1"], "Ljava/util/TimeZone;", "getTimeZone",
                             "(Ljava/lang/String;)Ljava/util/TimeZone;")
        ops += [("move_result_object", "v0")]
        ops += assert_nonnull("v0", "TimeZone.getTimeZone(%s) is null" % zone)

    ops += [("new_instance", "v0", "Ljava/text/SimpleDateFormat;")]
    ops += [("const_string", "v1", "yyyy-MM-dd")]
    ops += invoke_direct(["v0", "v1"], "Ljava/text/SimpleDateFormat;", "<init>",
                         "(Ljava/lang/String;)V")
    ops += [("new_instance", "v2", "Ljava/util/Date;")]
    ops += invoke_direct(["v2"], "Ljava/util/Date;", "<init>", "()V")
    ops += invoke_virtual(["v0", "v2"], "Ljava/text/SimpleDateFormat;", "format",
                          "(Ljava/util/Date;)Ljava/lang/String;")
    ops += [("move_result_object", "v3")]
    ops += assert_nonnull("v3", "SimpleDateFormat.format is null")

    ops += invoke_static([], "Ljava/time/Instant;", "now", "()Ljava/time/Instant;")
    ops += [("move_result_object", "v0")]
    ops += assert_nonnull("v0", "Instant.now is null")
    ops += invoke_static([], "Ljava/time/ZoneId;", "systemDefault", "()Ljava/time/ZoneId;")
    ops += [("move_result_object", "v0")]
    ops += assert_nonnull("v0", "ZoneId.systemDefault is null")
    ops += [("const_string", "v1", "yyyy-MM-dd")]
    ops += invoke_static(["v1"], "Ljava/time/format/DateTimeFormatter;", "ofPattern",
                         "(Ljava/lang/String;)Ljava/time/format/DateTimeFormatter;")
    ops += [("move_result_object", "v0")]
    ops += assert_nonnull("v0", "DateTimeFormatter.ofPattern is null")
    ops += [("const4", "v0", 1), ("return", "v0")]
    return ops


def method_check_regex():
    ops = []
    ops += [("new_instance", "v0", "Lkotlin/text/Regex;")]
    ops += [("const_string", "v1", "a+b")]
    ops += invoke_direct(["v0", "v1"], "Lkotlin/text/Regex;", "<init>",
                         "(Ljava/lang/String;)V")
    ops += [("const_string", "v2", "aaab")]
    ops += invoke_virtual(["v0", "v2"], "Lkotlin/text/Regex;", "matches",
                          "(Ljava/lang/CharSequence;)Z")
    ops += [("move_result", "v3")]
    ops += assert_true("v3", "kotlin.text.Regex.matches returned false")

    ops += [("const_string", "v1", "a+b")]
    ops += invoke_static(["v1"], "Ljava/util/regex/Pattern;", "compile",
                         "(Ljava/lang/String;)Ljava/util/regex/Pattern;")
    ops += [("move_result_object", "v0")]
    ops += assert_nonnull("v0", "Pattern.compile is null")
    ops += [("const_string", "v2", "aaab")]
    ops += invoke_virtual(["v0", "v2"], "Ljava/util/regex/Pattern;", "matcher",
                          "(Ljava/lang/CharSequence;)Ljava/util/regex/Matcher;")
    ops += [("move_result_object", "v1")]
    ops += assert_nonnull("v1", "Pattern.matcher is null")
    ops += invoke_virtual(["v1"], "Ljava/util/regex/Matcher;", "matches", "()Z")
    ops += [("move_result", "v2")]
    ops += assert_true("v2", "java.util.regex.Matcher.matches returned false")
    ops += [("const4", "v0", 1), ("return", "v0")]
    return ops


def method_check_serialization():
    ops = []
    ops += [("sget_object", "v0", "Lkotlinx/serialization/json/Json;", "Default",
             "Lkotlinx/serialization/json/Json$Default;")]
    ops += assert_nonnull("v0", "Json.Default is null")
    ops += invoke_virtual(["v0"], "Lkotlinx/serialization/json/Json;", "getConfiguration",
                          "()Lkotlinx/serialization/json/JsonConfiguration;")
    ops += [("move_result_object", "v1")]
    ops += assert_nonnull("v1", "Json.Default.configuration is null")
    ops += [("const_string", "v2", "{\"ok\":true}")]
    ops += invoke_virtual(["v0", "v2"], "Lkotlinx/serialization/json/Json;", "parseToJsonElement",
                          "(Ljava/lang/String;)Lkotlinx/serialization/json/JsonElement;")
    ops += [("move_result_object", "v1")]
    ops += assert_nonnull("v1", "Json.Default.parseToJsonElement is null")
    ops += invoke_virtual(["v1"], "Lkotlinx/serialization/json/JsonElement;", "toString",
                          "()Ljava/lang/String;")
    ops += [("move_result_object", "v2")]
    ops += assert_nonnull("v2", "JsonElement.toString is null")
    ops += [("const4", "v0", 1), ("return", "v0")]
    return ops


def method_check_okhttp():
    ops = []
    # MediaType.Companion.parse("application/json")
    ops += [("sget_object", "v0", "Lokhttp3/MediaType;", "Companion",
             "Lokhttp3/MediaType$Companion;")]
    ops += assert_nonnull("v0", "MediaType.Companion is null")
    ops += [("const_string", "v1", "application/json")]
    ops += invoke_virtual(["v0", "v1"], "Lokhttp3/MediaType$Companion;", "parse",
                          "(Ljava/lang/String;)Lokhttp3/MediaType;")
    ops += [("move_result_object", "v2")]
    ops += assert_nonnull("v2", "MediaType.parse is null")

    # HttpUrl.Companion.get("https://example.com/path")
    ops += [("sget_object", "v0", "Lokhttp3/HttpUrl;", "Companion",
             "Lokhttp3/HttpUrl$Companion;")]
    ops += assert_nonnull("v0", "HttpUrl.Companion is null")
    ops += [("const_string", "v1", "https://example.com/path")]
    ops += invoke_virtual(["v0", "v1"], "Lokhttp3/HttpUrl$Companion;", "get",
                          "(Ljava/lang/String;)Lokhttp3/HttpUrl;")
    ops += [("move_result_object", "v3")]
    ops += assert_nonnull("v3", "HttpUrl.get is null")

    # Headers.Companion.of(arrayOf("X-Probe", "ok"))
    ops += [("sget_object", "v0", "Lokhttp3/Headers;", "Companion",
             "Lokhttp3/Headers$Companion;")]
    ops += assert_nonnull("v0", "Headers.Companion is null")
    ops += [("const4", "v1", 2), ("new_array", "v2", "v1", "[Ljava/lang/String;")]
    ops += [("const4", "v3", 0), ("const_string", "v4", "X-Probe"),
            ("aput_object", "v4", "v2", "v3")]
    ops += [("const4", "v3", 1), ("const_string", "v4", "ok"),
            ("aput_object", "v4", "v2", "v3")]
    ops += invoke_virtual(["v0", "v2"], "Lokhttp3/Headers$Companion;", "of",
                          "([Ljava/lang/String;)Lokhttp3/Headers;")
    ops += [("move_result_object", "v3")]
    ops += assert_nonnull("v3", "Headers.of is null")

    # RequestBody.Companion.create(MediaType, "hello=world")
    ops += [("sget_object", "v0", "Lokhttp3/RequestBody;", "Companion",
             "Lokhttp3/RequestBody$Companion;")]
    ops += assert_nonnull("v0", "RequestBody.Companion is null")
    ops += [("const_string", "v1", "hello=world")]
    ops += invoke_virtual(["v0", "v2", "v1"], "Lokhttp3/RequestBody$Companion;", "create",
                          "(Lokhttp3/MediaType;Ljava/lang/String;)Lokhttp3/RequestBody;")
    ops += [("move_result_object", "v3")]
    ops += assert_nonnull("v3", "RequestBody.create is null")
    ops += [("const4", "v0", 1), ("return", "v0")]
    return ops


PROBE_METHODS = [
    ("checkDispatchers", method_check_dispatchers),
    ("checkResources", method_check_resources),
    ("checkDate", method_check_date),
    ("checkRegex", method_check_regex),
    ("checkSerialization", method_check_serialization),
    ("checkOkHttp", method_check_okhttp),
]


# ---------------------------------------------------------------------------
# DEX assembler
# ---------------------------------------------------------------------------


def parse_signature(sig):
    assert sig.startswith("(")
    close = sig.index(")")
    params = []
    i = 1
    while i < close:
        ch = sig[i]
        if ch == "L":
            end = sig.index(";", i)
            params.append(sig[i:end + 1])
            i = end + 1
        elif ch == "[":
            end = i
            while sig[end] == "[":
                end += 1
            if sig[end] == "L":
                end = sig.index(";", end)
                params.append(sig[i:end + 1])
                i = end + 1
            else:
                params.append(sig[i:end + 1])
                i = end + 1
        else:
            params.append(ch)
            i += 1
    return sig[close + 1:], params


def expand_pseudo_ops(ops):
    """Expands assertion pseudo-instructions into basic DEX ops with labels."""
    out = []
    counter = 0
    for op in ops:
        kind = op[0]
        if kind in ("assert_nonnull", "assert_null", "assert_true"):
            counter += 1
            ok_label = "__ok_%d" % counter
            message = op[2]
            reg = op[1]
            if kind == "assert_nonnull":
                branch = ("if_nez", reg, ok_label)
            elif kind == "assert_null":
                branch = ("if_eqz", reg, ok_label)
            else:
                branch = ("if_nez", reg, ok_label)
            out.append(branch)
            out.append(("throw_new", RUNTIME_EXCEPTION, message))
            out.append(("label", ok_label))
        elif kind == "throw_new":
            out.append(("new_instance", "v4", op[1]))
            out.append(("const_string", "v5", op[2]))
            out.append(("invoke_direct", ["v4", "v5"], op[1], "<init>",
                        "(Ljava/lang/String;)V"))
            out.append(("athrow", "v4"))
        else:
            out.append(op)
    # Expand the throw_new placeholders introduced for failed assertions.
    expanded = []
    for op in out:
        if op[0] == "throw_new":
            expanded.append(("new_instance", "v4", op[1]))
            expanded.append(("const_string", "v5", op[2]))
            expanded.append(("invoke_direct", ["v4", "v5"], op[1], "<init>",
                             "(Ljava/lang/String;)V"))
            expanded.append(("athrow", "v4"))
        else:
            expanded.append(op)
    return expanded


def op_size(op):
    kind = op[0]
    if kind in ("label",):
        return 0
    if kind in ("invoke_static", "invoke_virtual", "invoke_direct"):
        return 3
    if kind in ("const_string", "sget_object", "new_instance", "new_array",
                "aput_object", "if_eqz", "if_nez"):
        return 2
    if kind in ("const4", "move_result", "move_result_object", "move_object",
                "return", "athrow"):
        return 1
    raise ValueError("unknown op: %r" % (op,))


def reg_num(name):
    return int(name[1:])


class ProbeDexBuilder:
    def __init__(self):
        self.classes = {}   # method -> (ret, params)
        self.methods = []   # (class, name, sig)
        self.fields = []    # (class, name, type)
        self.strings = set(PRIMITIVES)
        self.types = set(PRIMITIVES)
        self.programs = []

    def add_type(self, descriptor):
        self.types.add(descriptor)
        self.strings.add(descriptor)

    def add_string(self, value):
        self.strings.add(value)

    def add_method_ref(self, owner, name, sig):
        key = (owner, name, sig)
        if key not in self.classes:
            self.classes[key] = parse_signature(sig)
            self.methods.append(key)
            self.add_type(owner)
            self.add_string(name)
            ret, params = self.classes[key]
            self.add_type(ret)
            for param in params:
                self.add_type(param)
            shorty = method_shorty(ret, params)
            self.add_string(shorty)
        return key

    def add_field_ref(self, owner, name, ftype):
        key = (owner, name, ftype)
        if key not in self.fields:
            self.fields.append(key)
            self.add_type(owner)
            self.add_string(name)
            self.add_type(ftype)
        return key

    def collect(self, program):
        for op in program:
            kind = op[0]
            if kind == "const_string":
                self.add_string(op[2])
            elif kind == "sget_object":
                self.add_field_ref(op[2], op[3], op[4])
            elif kind == "new_instance":
                self.add_type(op[2])
            elif kind == "new_array":
                self.add_type(op[3])
            elif kind == "invoke_direct" and op[2] == RUNTIME_EXCEPTION:
                self.add_method_ref(op[2], op[3], op[4])
            elif kind in ("invoke_static", "invoke_virtual", "invoke_direct"):
                self.add_method_ref(op[2], op[3], op[4])
            elif kind == "throw_new":
                self.add_type(op[1])
                self.add_string(op[2])
                self.add_method_ref(op[1], "<init>", "(Ljava/lang/String;)V")

    def build(self):
        self.add_type(PROBE_CLASS)
        self.add_type(PROBE_SUPER)
        self.add_string("<clinit>")
        programs = {}
        for name, fn in PROBE_METHODS:
            ops = expand_pseudo_ops(fn())
            self.collect(ops)
            self.add_method_ref(PROBE_CLASS, name, "()I")
            programs[name] = ops
        self.add_type(RUNTIME_EXCEPTION)
        self.add_method_ref(RUNTIME_EXCEPTION, "<init>", "(Ljava/lang/String;)V")

        strings = sorted(self.strings)
        sidx = {value: i for i, value in enumerate(strings)}
        types = sorted(self.types, key=lambda value: sidx[value])
        tidx = {value: i for i, value in enumerate(types)}

        # Prototypes: (shorty, ret, params) sorted by (ret type index, param type indices).
        proto_set = {}
        for key, (ret, params) in self.classes.items():
            proto_key = (method_shorty(ret, params), ret, tuple(params))
            proto_set[proto_key] = None
        protos = sorted(proto_set.keys(), key=lambda item: (tidx[item[1]], tuple(tidx[p] for p in item[2])))
        proto_index = {key: i for i, key in enumerate(protos)}
        method_proto = {}
        for key, (ret, params) in self.classes.items():
            method_proto[key] = proto_index[(method_shorty(ret, params), ret, tuple(params))]

        method_keys = sorted(self.methods, key=lambda key: (tidx[key[0]], sidx[key[1]], method_proto[key]))
        midx = {key: i for i, key in enumerate(method_keys)}

        field_keys = sorted(self.fields, key=lambda item: (tidx[item[0]], sidx[item[1]], tidx[item[2]]))
        fidx = {key: i for i, key in enumerate(field_keys)}

        # Assemble code units per method.
        code_units = {}
        for name, ops in programs.items():
            # Pass 1: labels and pc positions.
            labels = {}
            pc = 0
            for op in ops:
                if op[0] == "label":
                    labels[op[1]] = pc
                else:
                    pc += op_size(op)
            # Pass 2: encode.
            units = []
            pc = 0
            for op in ops:
                kind = op[0]
                if kind == "label":
                    continue
                if kind == "const4":
                    value = op[2] & 0xF
                    units.append(((value << 12) | ((reg_num(op[1]) & 0xF) << 8) | 0x12))
                elif kind == "const_string":
                    units.append(((reg_num(op[1]) & 0xFF) << 8) | 0x1A)
                    units.append(sidx[op[2]] & 0xFFFF)
                elif kind == "sget_object":
                    field_idx = fidx[(op[2], op[3], op[4])]
                    units.append(((reg_num(op[1]) & 0xFF) << 8) | 0x62)
                    units.append(field_idx & 0xFFFF)
                elif kind == "new_instance":
                    units.append(((reg_num(op[1]) & 0xFF) << 8) | 0x22)
                    units.append(tidx[op[2]] & 0xFFFF)
                elif kind == "new_array":
                    a = reg_num(op[1])
                    b = reg_num(op[2])
                    units.append(((b & 0xF) << 12) | ((a & 0xF) << 8) | 0x23)
                    units.append(tidx[op[3]] & 0xFFFF)
                elif kind == "aput_object":
                    a = reg_num(op[1])
                    b = reg_num(op[2])
                    c = reg_num(op[3])
                    units.append(((a & 0xFF) << 8) | 0x4D)
                    units.append(((c & 0xFF) << 8) | (b & 0xFF))
                elif kind in ("invoke_static", "invoke_virtual", "invoke_direct"):
                    opcode = {"invoke_static": 0x71, "invoke_virtual": 0x6E, "invoke_direct": 0x70}[kind]
                    regs = [reg_num(r) & 0xF for r in op[1]]
                    count = len(regs)
                    g = regs[4] if count > 4 else 0
                    f = regs[3] if count > 3 else 0
                    e = regs[2] if count > 2 else 0
                    d = regs[1] if count > 1 else 0
                    c = regs[0] if count > 0 else 0
                    units.append(((count & 0xF) << 12) | ((g & 0xF) << 8) | opcode)
                    units.append(midx[(op[2], op[3], op[4])] & 0xFFFF)
                    units.append(((f & 0xF) << 12) | ((e & 0xF) << 8) | ((d & 0xF) << 4) | (c & 0xF))
                elif kind == "move_result":
                    units.append(((reg_num(op[1]) & 0xFF) << 8) | 0x0A)
                elif kind == "move_result_object":
                    units.append(((reg_num(op[1]) & 0xFF) << 8) | 0x0C)
                elif kind == "move_object":
                    a = reg_num(op[1])
                    b = reg_num(op[2])
                    units.append(((b & 0xF) << 12) | ((a & 0xF) << 8) | 0x07)
                elif kind == "if_eqz" or kind == "if_nez":
                    opcode = 0x38 if kind == "if_eqz" else 0x39
                    offset = labels[op[2]] - pc
                    units.append(((reg_num(op[1]) & 0xFF) << 8) | opcode)
                    units.append(offset & 0xFFFF)
                elif kind == "return":
                    units.append(((reg_num(op[1]) & 0xFF) << 8) | 0x0F)
                elif kind == "athrow":
                    units.append(((reg_num(op[1]) & 0xFF) << 8) | 0x27)
                else:
                    raise ValueError("cannot encode op: %r" % (op,))
                pc += op_size(op)
            code_units[name] = units

        # Layout: ids tables then data.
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
        field_ids_off = off
        off += 8 * len(field_keys)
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
        for value in strings:
            string_data_offsets.append(data_off + len(blob))
            encoded = value.encode("utf-8")
            blob += uleb(len(encoded))
            blob += encoded + b"\x00"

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
        for name, _fn in PROBE_METHODS:
            align(blob, 4)
            code_offsets[name] = data_off + len(blob)
            units = code_units[name]
            blob += u2(8)          # registers_size: v0..v7
            blob += u2(0)          # ins_size (static, no args)
            blob += u2(6)          # outs_size
            blob += u2(0)          # tries_size
            blob += u4(0)          # debug_info_off
            blob += u4(len(units))
            for unit in units:
                blob += u2(unit)

        # class_data_item: no fields, N direct static methods, no virtual methods.
        align(blob, 4)
        class_data_off = data_off + len(blob)
        direct = sorted((midx[(PROBE_CLASS, name, "()I")], name) for name, _fn in PROBE_METHODS)
        entry = bytearray()
        entry += uleb(0)            # static fields
        entry += uleb(0)            # instance fields
        entry += uleb(len(direct))  # direct methods
        entry += uleb(0)            # virtual methods
        prev = 0
        for index, name in direct:
            entry += uleb(index - prev)
            entry += uleb(0x0009)   # ACC_PUBLIC | ACC_STATIC
            entry += uleb(code_offsets[name])
            prev = index
        blob += entry
        align(blob, 4)

        file_size = data_off + len(blob)
        header = bytearray(0x70)
        header[0:8] = b"dex\n035\x00"
        header[32:36] = u4(file_size)
        header[36:40] = u4(0x70)
        header[40:44] = u4(0x12345678)
        header[56:60] = u4(len(strings))
        header[60:64] = u4(string_ids_off)
        header[64:68] = u4(len(types))
        header[68:72] = u4(type_ids_off)
        header[72:76] = u4(len(protos))
        header[76:80] = u4(proto_ids_off)
        header[80:84] = u4(len(field_keys))
        header[84:88] = u4(field_ids_off)
        header[88:92] = u4(len(method_keys))
        header[92:96] = u4(method_ids_off)
        header[96:100] = u4(1)
        header[100:104] = u4(class_defs_off)
        header[104:108] = u4(len(blob))
        header[108:112] = u4(data_off)

        out = bytearray()
        out += header
        for offset in string_data_offsets:
            out += u4(offset)
        align(out, 4)
        for value in types:
            out += u4(sidx[value])
        align(out, 4)
        for i, (shorty, ret, params) in enumerate(protos):
            out += u4(sidx[shorty]) + u4(tidx[ret]) + u4(proto_params_off[i])
        align(out, 4)
        for cls, name, ftype in field_keys:
            out += u2(tidx[cls]) + u2(tidx[ftype]) + u4(sidx[name])
        align(out, 4)
        for cls, name, sig in method_keys:
            out += u2(tidx[cls]) + u2(method_proto[(cls, name, sig)]) + u4(sidx[name])
        align(out, 4)
        out += u4(tidx[PROBE_CLASS]) + u4(0x0001) + u4(tidx[PROBE_SUPER]) + u4(0)
        out += u4(NO_INDEX) + u4(0) + u4(class_data_off) + u4(0)
        assert len(out) == data_off, (len(out), data_off)
        out += blob
        assert len(out) == file_size
        return bytes(out)


def build_dex():
    return ProbeDexBuilder().build()


def write_probe_jar(path):
    """Writes the classpath probe JAR with service/.properties resources."""
    os.makedirs(os.path.dirname(os.path.abspath(path)) or ".", exist_ok=True)
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        archive.writestr("clinit-probe.properties",
                         "probe.marker=true\nkotlinx.coroutines.fast.service.loader=true\n")
        archive.writestr("META-INF/MANIFEST.MF",
                         "Manifest-Version: 1.0\nCreated-By: Tachianime clinit probe\n\n")
        archive.writestr("META-INF/services/java.nio.charset.spi.CharsetProvider",
                         "sun.nio.cs.StandardCharsets\n")
        archive.writestr("META-INF/services/kotlinx.coroutines.internal.MainDispatcherFactory",
                         "# No JVM main dispatcher provider is bundled with the probe.\n")
        archive.writestr("clinit-probe-marker.txt", "tachianime\n")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--dex", required=True, help="output DEX file for Lclinit/Probe;")
    parser.add_argument("--jar", default=None, help="optional probe resource JAR path")
    args = parser.parse_args(argv)
    data = build_dex()
    os.makedirs(os.path.dirname(os.path.abspath(args.dex)) or ".", exist_ok=True)
    with open(args.dex, "wb") as handle:
        handle.write(data)
    print("clinit probe DEX written: %s (%d bytes)" % (args.dex, len(data)))
    if args.jar:
        write_probe_jar(args.jar)
        print("clinit probe JAR written: %s" % args.jar)
    return 0


if __name__ == "__main__":
    sys.exit(main())
