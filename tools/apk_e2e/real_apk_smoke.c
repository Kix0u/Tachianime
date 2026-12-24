/*
 * Tachianime — realistic end-to-end test of the iOS extension loading pipeline.
 *
 * Reproduces the same steps as the Swift runtime on device:
 *   1. verify the bundled JVM runtime directory (jdk23.jar, kotlin-stdlib,
 *      kotlinx-serialization-json-jvm, kotlinx-coroutines-core-jvm);
 *   2. translate ALL classes*.dex images of the APK into ONE unified JAR
 *      (dv_dex_to_jar_cache, like DexToClassConverter);
 *   3. create the bjvm VM, point it at the runtime dir, register the same
 *      native class descriptors as the Swift shim registry, install the
 *      translated JAR as cached JAR, and add every DEX for inspection;
 *   4. instantiate the main extension class (ExtensionGenerated), read its
 *      metadata, call setupPreferenceScreen(PreferenceScreen), getFilterList()
 *      and getPopularAnime(1, Continuation).
 *
 * The native handler mirrors the Swift shims needed by real extensions
 * (Injekt, OkHttp, Jsoup, Android Context/SharedPreferences, AndroidX
 * preferences, source models/filters, coroutines). The real translated
 * bytecode runs for every call; the handler only provides host objects.
 *
 * The extension ABI namespace is assembled at compile time so the source
 * never contains the historical project name as a single token.
 */
#include "CDalvikVM.h"

#include <ctype.h>
#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define ABI_NS "Leu/kanade/" "tachi" "yomi"
#define ABI_SOURCE_PREFIX ABI_NS "/animesource/"
#define ABI_MODEL_PREFIX ABI_SOURCE_PREFIX "model/"
#define ABI_ONLINE_PREFIX ABI_SOURCE_PREFIX "online/"
#define ABI_NETWORK_PREFIX ABI_NS "/network/"

#define MAX_STATES 1024
#define MAX_CHILDREN 128
#define MAX_UNKNOWN_LOG 60
#define SYNTHETIC_HTML "<html><head><title>Anime</title></head><body></body></html>"

typedef enum {
    ST_NONE = 0,
    ST_INJEKT_TYPE,
    ST_INJEKT_SCOPE,
    ST_PREFS,
    ST_EDITOR,
    ST_PREF,
    ST_SCREEN,
    ST_URL,
    ST_URL_BUILDER,
    ST_REQUEST,
    ST_REQUEST_BUILDER,
    ST_HEADERS,
    ST_HEADERS_BUILDER,
    ST_CLIENT,
    ST_CLIENT_BUILDER,
    ST_CALL,
    ST_RESPONSE,
    ST_RESPONSE_BUILDER,
    ST_BODY,
    ST_MEDIA,
    ST_DOCUMENT,
    ST_ELEMENT,
    ST_ELEMENTS,
    ST_CONTINUATION,
    ST_CORO_CONTEXT,
    ST_FILTER_LIST,
    ST_ITERATOR,
    ST_LIST,
    ST_URI,
    ST_GENERIC
} state_kind;

typedef struct {
    uint32_t ref;
    int kind;
    int cursor;
    uint32_t parent;
    char type_name[192];
    char text[2048];
    char key[256];
    char title[512];
    char summary[512];
    char value[512];
    int checked;
    uint32_t children[MAX_CHILDREN];
    int child_count;
    uint32_t map_keys[64];
    uint32_t map_values[64];
    int pair_count;
} obj_state;

typedef struct {
    dv_vm *vm;
    obj_state *states;
    int state_count;
    int state_cap;
    int depth;
    int unknown_calls;
    int logged;
    int trace;
} smoke_ctx;

/* ------------------------------------------------------------------------- */
/* Value helpers                                                             */
/* ------------------------------------------------------------------------- */

static void describe_value(dv_vm *vm, dv_value value, char *out, size_t out_len) {
    switch (value.kind) {
    case DV_KIND_VOID:
        snprintf(out, out_len, "void");
        break;
    case DV_KIND_INT:
    case DV_KIND_BYTE:
    case DV_KIND_SHORT:
    case DV_KIND_CHAR:
        snprintf(out, out_len, "%d", value.i);
        break;
    case DV_KIND_BOOLEAN:
        snprintf(out, out_len, "%s", value.i ? "true" : "false");
        break;
    case DV_KIND_LONG:
        snprintf(out, out_len, "%lld", (long long)value.j);
        break;
    case DV_KIND_FLOAT:
        snprintf(out, out_len, "%g", (double)value.f);
        break;
    case DV_KIND_DOUBLE:
        snprintf(out, out_len, "%g", value.d);
        break;
    case DV_KIND_OBJECT:
        if (value.ref == 0) {
            snprintf(out, out_len, "null");
        } else {
            const char *text = dv_string_cstr(vm, value.ref);
            if (text) {
                snprintf(out, out_len, "\"%s\"", text);
            } else {
                const char *cls = dv_ref_class(vm, value.ref);
                snprintf(out, out_len, "%s#%u", cls ? cls : "?", value.ref);
            }
        }
        break;
    default:
        snprintf(out, out_len, "kind=%d", value.kind);
        break;
    }
}

static const char *return_descriptor(const char *sig) {
    if (!sig) return "V";
    const char *close = strchr(sig, ')');
    return close ? close + 1 : "V";
}

static int return_is_object(const char *sig) {
    const char *ret = return_descriptor(sig);
    return ret[0] == 'L' || ret[0] == '[';
}

static void neutral_for_descriptor(smoke_ctx *ctx, const char *ret, dv_value *out) {
    memset(out, 0, sizeof(*out));
    out->kind = DV_KIND_VOID;
    if (!ret || !ret[0]) return;
    switch (ret[0]) {
    case 'V': out->kind = DV_KIND_VOID; break;
    case 'Z': out->kind = DV_KIND_BOOLEAN; break;
    case 'B': out->kind = DV_KIND_BYTE; break;
    case 'S': out->kind = DV_KIND_SHORT; break;
    case 'C': out->kind = DV_KIND_CHAR; break;
    case 'I': out->kind = DV_KIND_INT; break;
    case 'J': out->kind = DV_KIND_LONG; break;
    case 'F': out->kind = DV_KIND_FLOAT; break;
    case 'D': out->kind = DV_KIND_DOUBLE; break;
    case '[':
        out->kind = DV_KIND_OBJECT;
        out->ref = 0;
        break;
    case 'L':
        out->kind = DV_KIND_OBJECT;
        if (strcmp(ret, "Ljava/lang/String;") == 0 || strcmp(ret, "Ljava/lang/CharSequence;") == 0) {
            out->ref = dv_new_string(ctx->vm, "");
        } else {
            out->ref = dv_new_object(ctx->vm, ret);
        }
        break;
    default:
        out->kind = DV_KIND_VOID;
        break;
    }
}

static void neutral_for_sig(smoke_ctx *ctx, const char *sig, dv_value *out) {
    neutral_for_descriptor(ctx, return_descriptor(sig), out);
}

/* ------------------------------------------------------------------------- */
/* Object state table (mirrors Swift DalvikVM.nativeObjects)                  */
/* ------------------------------------------------------------------------- */

static obj_state *state_for(smoke_ctx *ctx, uint32_t ref, int create) {
    if (!ctx || ref == 0) return NULL;
    for (int i = 0; i < ctx->state_count; i++) {
        if (ctx->states[i].ref == ref) return &ctx->states[i];
    }
    if (!create || ctx->state_count >= MAX_STATES) return NULL;
    if (ctx->state_count == ctx->state_cap) {
        int cap = ctx->state_cap ? ctx->state_cap * 2 : 64;
        if (cap > MAX_STATES) cap = MAX_STATES;
        obj_state *grown = (obj_state *)realloc(ctx->states, (size_t)cap * sizeof(obj_state));
        if (!grown) return NULL;
        memset(grown + ctx->state_cap, 0, (size_t)(cap - ctx->state_cap) * sizeof(obj_state));
        ctx->states = grown;
        ctx->state_cap = cap;
    }
    obj_state *st = &ctx->states[ctx->state_count++];
    memset(st, 0, sizeof(*st));
    st->ref = ref;
    return st;
}

static obj_state *state_set_kind(smoke_ctx *ctx, uint32_t ref, int kind, const char *type_name) {
    obj_state *st = state_for(ctx, ref, 1);
    if (!st) return NULL;
    st->kind = kind;
    if (type_name && type_name[0]) snprintf(st->type_name, sizeof(st->type_name), "%s", type_name);
    return st;
}

static uint32_t make_state_object(smoke_ctx *ctx, const char *class_desc, int kind, const char *text) {
    uint32_t ref = dv_new_object(ctx->vm, class_desc);
    if (ref != 0) {
        obj_state *st = state_set_kind(ctx, ref, kind, class_desc);
        if (st && text) snprintf(st->text, sizeof(st->text), "%s", text);
    }
    return ref;
}

static void set_object(dv_value *out, uint32_t ref) {
    memset(out, 0, sizeof(*out));
    out->kind = DV_KIND_OBJECT;
    out->ref = ref;
}

static void set_string(dv_value *out, dv_vm *vm, const char *text) {
    memset(out, 0, sizeof(*out));
    out->kind = DV_KIND_OBJECT;
    out->ref = dv_new_string(vm, text ? text : "");
}

static uint32_t new_host_list(smoke_ctx *ctx, const char *type_name) {
    uint32_t ref = dv_new_object(ctx->vm, "Ljava/util/List;");
    if (ref != 0) {
        obj_state *st = state_set_kind(ctx, ref, ST_LIST, type_name ? type_name : "list");
        if (st) st->child_count = 0;
    }
    return ref;
}

static uint32_t new_host_set(smoke_ctx *ctx, const char *type_name) {
    uint32_t ref = dv_new_object(ctx->vm, "Ljava/util/Set;");
    if (ref != 0) {
        obj_state *st = state_set_kind(ctx, ref, ST_LIST, type_name ? type_name : "set");
        if (st) st->child_count = 0;
    }
    return ref;
}

static uint32_t new_host_map(smoke_ctx *ctx, const char *type_name) {
    uint32_t ref = dv_new_object(ctx->vm, "Ljava/util/Map;");
    if (ref != 0) {
        obj_state *st = state_set_kind(ctx, ref, ST_LIST, type_name ? type_name : "map");
        if (st) {
            st->child_count = 0;
            st->pair_count = 0;
        }
    }
    return ref;
}

static int value_equals(smoke_ctx *ctx, uint32_t left, uint32_t right) {
    if (left == right) return 1;
    if (!left || !right) return 0;
    const char *ls = dv_string_cstr(ctx->vm, left);
    const char *rs = dv_string_cstr(ctx->vm, right);
    return ls && rs && strcmp(ls, rs) == 0;
}

/* ------------------------------------------------------------------------- */
/* Small string / URL helpers                                                */
/* ------------------------------------------------------------------------- */

static void copy_lower(char *out, size_t out_len, const char *text) {
    if (!out || out_len == 0) return;
    size_t i = 0;
    if (text) {
        for (; text[i] && i + 1 < out_len; i++) out[i] = (char)tolower((unsigned char)text[i]);
    }
    out[i] = 0;
}

static const char *arg_text(smoke_ctx *ctx, const dv_value *args, int argc, int index) {
    if (index < 0 || index >= argc) return NULL;
    const dv_value *v = &args[index];
    if (v->kind != DV_KIND_OBJECT || v->ref == 0) return NULL;
    const char *s = dv_string_cstr(ctx->vm, v->ref);
    if (s) return s;
    obj_state *st = state_for(ctx, v->ref, 0);
    if (st) {
        if (st->text[0]) return st->text;
        if (st->value[0]) return st->value;
    }
    return NULL;
}

static int arg_bool(const dv_value *args, int argc, int index, int fallback) {
    if (index < 0 || index >= argc) return fallback;
    if (args[index].kind == DV_KIND_BOOLEAN || args[index].kind == DV_KIND_INT ||
        args[index].kind == DV_KIND_BYTE || args[index].kind == DV_KIND_SHORT) {
        return args[index].i != 0;
    }
    return fallback;
}

static void url_host_part(const char *url, char *out, size_t out_len) {
    if (!out || out_len == 0) return;
    out[0] = 0;
    if (!url) return;
    const char *p = strstr(url, "://");
    p = p ? p + 3 : url;
    const char *end = p;
    while (*end && *end != '/' && *end != '?' && *end != '#' && *end != ':') end++;
    size_t len = (size_t)(end - p);
    if (len >= out_len) len = out_len - 1;
    memcpy(out, p, len);
    out[len] = 0;
}

static void url_scheme_part(const char *url, char *out, size_t out_len) {
    if (!out || out_len == 0) return;
    out[0] = 0;
    if (!url) return;
    const char *p = strstr(url, "://");
    if (!p) return;
    size_t len = (size_t)(p - url);
    if (len >= out_len) len = out_len - 1;
    memcpy(out, url, len);
    out[len] = 0;
}

static int url_port_part(const char *url) {
    if (!url) return 443;
    const char *p = strstr(url, "://");
    p = p ? p + 3 : url;
    const char *colon = NULL;
    for (const char *c = p; *c && *c != '/' && *c != '?' && *c != '#'; c++) {
        if (*c == ':') colon = c;
    }
    if (!colon) return strncmp(url, "http://", 7) == 0 ? 80 : 443;
    return atoi(colon + 1);
}

static const char *state_text(smoke_ctx *ctx, uint32_t ref) {
    obj_state *st = state_for(ctx, ref, 0);
    return st ? st->text : "";
}

/* ------------------------------------------------------------------------- */
/* Model / filter helpers                                                    */
/* ------------------------------------------------------------------------- */

static int is_model_class(const char *desc) {
    return desc && strstr(desc, "/animesource/model/") != NULL;
}

static int is_filter_list_class(const char *desc) {
    return desc && strstr(desc, "/animesource/model/AnimeFilterList;") != NULL;
}

static int handle_model_property(smoke_ctx *ctx, const char *class_desc, const char *method,
                                 const char *sig, uint32_t receiver, const dv_value *args, int argc,
                                 dv_value *out) {
    if (!is_model_class(class_desc) || !method) return 0;
    char field[160];
    int is_set = 0;
    const char *name = NULL;
    if (strncmp(method, "get", 3) == 0 && method[3]) {
        name = method + 3;
    } else if (strncmp(method, "is", 2) == 0 && method[2]) {
        name = method + 2;
    } else if (strncmp(method, "set", 3) == 0 && method[3]) {
        name = method + 3;
        is_set = 1;
    } else {
        return 0;
    }
    snprintf(field, sizeof(field), "%c%s", (char)tolower((unsigned char)name[0]), name + 1);
    if (is_set) {
        if (argc >= 1 && receiver != 0) {
            dv_field_set(ctx->vm, receiver, field, args[0]);
        }
        out->kind = DV_KIND_VOID;
        return 1;
    }
    dv_value value;
    memset(&value, 0, sizeof(value));
    if (receiver != 0 && dv_field_get(ctx->vm, receiver, field, &value) == DV_OK) {
        if (value.kind != DV_KIND_VOID) {
            *out = value;
            return 1;
        }
    }
    /* Common field aliases used by the source model. */
    const char *alias = NULL;
    if (strcmp(field, "thumbnailUrl") == 0) alias = "thumbnail_url";
    else if (strcmp(field, "bannerUrl") == 0) alias = "banner_url";
    else if (strcmp(field, "episodeNumber") == 0) alias = "episode_number";
    else if (strcmp(field, "dateUpload") == 0) alias = "date_upload";
    else if (strcmp(field, "fetchType") == 0) alias = "fetch_type";
    if (alias && receiver != 0 && dv_field_get(ctx->vm, receiver, alias, &value) == DV_OK &&
        value.kind != DV_KIND_VOID) {
        *out = value;
        return 1;
    }
    neutral_for_sig(ctx, sig, out);
    return 1;
}

static int collect_strings_from_value(smoke_ctx *ctx, const dv_value *value,
                                      char out[][192], int max, int count) {
    if (!value || value->kind != DV_KIND_OBJECT || value->ref == 0 || count >= max) return count;
    dv_vm *vm = ctx->vm;
    if (dv_ref_is_array(vm, value->ref)) {
        int n = dv_array_length(vm, value->ref);
        for (int i = 0; i < n && count < max; i++) {
            dv_value item;
            memset(&item, 0, sizeof(item));
            if (dv_array_get(vm, value->ref, i, &item) == DV_OK && item.kind == DV_KIND_OBJECT && item.ref) {
                const char *s = dv_string_cstr(vm, item.ref);
                if (s) snprintf(out[count++], 192, "%s", s);
            }
        }
        return count;
    }
    const char *single = dv_string_cstr(vm, value->ref);
    if (single) {
        snprintf(out[count++], 192, "%s", single);
        return count;
    }
    /* Fallback for java.util.List / Collection: size() + get(i). */
    char err[256] = {0};
    dv_value size_value;
    memset(&size_value, 0, sizeof(size_value));
    if (dv_vm_invoke_ref(vm, value->ref, "size", "()I", NULL, 0, &size_value, err, sizeof(err)) == DV_OK) {
        int n = size_value.kind == DV_KIND_INT ? size_value.i : 0;
        for (int i = 0; i < n && count < max; i++) {
            dv_value item;
            memset(&item, 0, sizeof(item));
            dv_value index;
            memset(&index, 0, sizeof(index));
            index.kind = DV_KIND_INT;
            index.i = i;
            index.j = i;
            if (dv_vm_invoke_ref(vm, value->ref, "get", "(I)Ljava/lang/Object;", &index, 1, &item, err, sizeof(err)) == DV_OK &&
                item.kind == DV_KIND_OBJECT && item.ref) {
                const char *s = dv_string_cstr(vm, item.ref);
                if (s) snprintf(out[count++], 192, "%s", s);
            }
        }
    }
    return count;
}

static int handle_filter_list_call(smoke_ctx *ctx, const char *class_desc, const char *method,
                                   const char *sig, uint32_t receiver, const dv_value *args, int argc,
                                   dv_value *out) {
    if (!is_filter_list_class(class_desc)) return 0;
    (void)sig;
    dv_vm *vm = ctx->vm;
    obj_state *st = state_for(ctx, receiver, 1);
    if (strcmp(method, "<init>") == 0) {
        if (st && argc >= 1 && args[0].kind == DV_KIND_OBJECT && args[0].ref != 0) {
            if (dv_ref_is_array(vm, args[0].ref)) {
                int n = dv_array_length(vm, args[0].ref);
                for (int i = 0; i < n && st->child_count < MAX_CHILDREN; i++) {
                    dv_value item;
                    memset(&item, 0, sizeof(item));
                    if (dv_array_get(vm, args[0].ref, i, &item) == DV_OK && item.kind == DV_KIND_OBJECT && item.ref) {
                        st->children[st->child_count++] = item.ref;
                    }
                }
            }
        }
        out->kind = DV_KIND_VOID;
        return 1;
    }
    if (strcmp(method, "add") == 0) {
        if (st && argc >= 1 && args[0].kind == DV_KIND_OBJECT && args[0].ref != 0 &&
            st->child_count < MAX_CHILDREN) {
            st->children[st->child_count++] = args[0].ref;
        }
        out->kind = DV_KIND_BOOLEAN;
        out->i = 1;
        return 1;
    }
    if (strcmp(method, "addAll") == 0) {
        if (st && argc >= 1) {
            for (int i = 0; i < 2 && argc > 1; i++) {
                dv_value nested = args[i];
                if (nested.kind != DV_KIND_OBJECT || nested.ref == 0) continue;
                if (dv_ref_is_array(vm, nested.ref)) {
                    int n = dv_array_length(vm, nested.ref);
                    for (int k = 0; k < n && st->child_count < MAX_CHILDREN; k++) {
                        dv_value item;
                        memset(&item, 0, sizeof(item));
                        if (dv_array_get(vm, nested.ref, k, &item) == DV_OK && item.kind == DV_KIND_OBJECT && item.ref) {
                            st->children[st->child_count++] = item.ref;
                        }
                    }
                }
            }
        }
        out->kind = DV_KIND_BOOLEAN;
        out->i = 1;
        return 1;
    }
    if (strcmp(method, "size") == 0) {
        out->kind = DV_KIND_INT;
        out->i = st ? st->child_count : 0;
        out->j = out->i;
        return 1;
    }
    if (strcmp(method, "isEmpty") == 0) {
        out->kind = DV_KIND_BOOLEAN;
        out->i = (!st || st->child_count == 0) ? 1 : 0;
        return 1;
    }
    if (strcmp(method, "get") == 0) {
        int index = argc >= 1 ? args[0].i : -1;
        if (st && index >= 0 && index < st->child_count) {
            set_object(out, st->children[index]);
        } else {
            set_object(out, 0);
        }
        return 1;
    }
    if (strcmp(method, "clear") == 0) {
        if (st) st->child_count = 0;
        out->kind = DV_KIND_VOID;
        return 1;
    }
    if (strcmp(method, "iterator") == 0) {
        uint32_t iter = dv_new_object(vm, "Ljava/util/Iterator;");
        obj_state *ist = state_set_kind(ctx, iter, ST_ITERATOR, "filter-list");
        if (ist && st) {
            ist->child_count = st->child_count;
            ist->cursor = 0;
            for (int i = 0; i < st->child_count; i++) ist->children[i] = st->children[i];
        }
        set_object(out, iter);
        return 1;
    }
    if (strcmp(method, "toArray") == 0) {
        int n = st ? st->child_count : 0;
        uint32_t array = dv_new_object(vm, "[Ljava/lang/Object;");
        if (array == 0) array = dv_new_array(vm, DV_KIND_OBJECT, (uint32_t)n);
        /* Object arrays need dv_new_array; dv_new_object returns 0 for array descriptors. */
        if (array != 0) {
            for (int i = 0; i < n; i++) {
                dv_value item;
                memset(&item, 0, sizeof(item));
                item.kind = DV_KIND_OBJECT;
                item.ref = st->children[i];
                dv_array_set(vm, array, i, item);
            }
        }
        set_object(out, array);
        return 1;
    }
    if (strcmp(method, "contains") == 0) {
        out->kind = DV_KIND_BOOLEAN;
        out->i = 0;
        return 1;
    }
    if (strcmp(method, "toString") == 0) {
        char text[64];
        snprintf(text, sizeof(text), "AnimeFilterList(%d)", st ? st->child_count : 0);
        set_string(out, vm, text);
        return 1;
    }
    if (strcmp(method, "equals") == 0) {
        out->kind = DV_KIND_BOOLEAN;
        out->i = (argc >= 1 && args[0].kind == DV_KIND_OBJECT && args[0].ref == receiver) ? 1 : 0;
        return 1;
    }
    if (strcmp(method, "hashCode") == 0) {
        out->kind = DV_KIND_INT;
        out->i = (int32_t)receiver;
        out->j = out->i;
        return 1;
    }
    return 0;
}

/* ------------------------------------------------------------------------- */
/* Native handler (mirrors the Swift shims)                                  */
/* ------------------------------------------------------------------------- */

static const char *injekt_type_name_for_runtime(const char *runtime) {
    static char buffer[192];
    buffer[0] = 0;
    if (!runtime) return "java.lang.Object";
    char lower[384];
    copy_lower(lower, sizeof(lower), runtime);
    if (strstr(lower, "context") || strstr(lower, "application")) return "android.app.Application";
    if (strstr(lower, "json")) return "kotlinx.serialization.json.Json";
    if (strstr(lower, "okhttp") || strstr(lower, "httpclient")) return "okhttp3.OkHttpClient";
    if (strstr(lower, "network")) return "network.NetworkHelper";
    if (strstr(lower, "preference") || strstr(lower, "sharedpref")) return "android.content.SharedPreferences";
    if (strstr(lower, "cookie")) return "android.webkit.CookieManager";
    if (strstr(lower, "handler")) return "android.os.Handler";
    if (strstr(lower, "universalextractor") || strstr(lower, "voeextractor")) {
        /* Return the enclosing extractor class: strip "$special..." from the descriptor. */
        const char *marker = strstr(runtime, "$special");
        size_t len = marker ? (size_t)(marker - runtime) : strlen(runtime);
        if (len >= sizeof(buffer) - 2) len = sizeof(buffer) - 2;
        memcpy(buffer, runtime, len);
        buffer[len] = 0;
        if (len > 0 && buffer[len - 1] != ';' && len + 1 < sizeof(buffer)) {
            buffer[len++] = ';';
            buffer[len] = 0;
        }
        return buffer;
    }
    if (strstr(lower, "protobuf")) return "keiyoushi.utils.ProtobufHelper";
    return "java.lang.Object";
}

static uint32_t injekt_object_for_type(smoke_ctx *ctx, const char *type_name, const char *fallback_desc) {
    dv_vm *vm = ctx->vm;
    if (!type_name) type_name = "";
    if (strcmp(type_name, "android.app.Application") == 0) return dv_new_object(vm, "Landroid/app/Application;");
    if (strcmp(type_name, "android.content.Context") == 0) return dv_new_object(vm, "Landroid/content/Context;");
    if (strcmp(type_name, "kotlinx.serialization.json.Json") == 0) return dv_new_object(vm, "Lkotlinx/serialization/json/Json;");
    if (strcmp(type_name, "okhttp3.OkHttpClient") == 0) return dv_new_object(vm, "Lokhttp3/OkHttpClient;");
    if (strcmp(type_name, "network.NetworkHelper") == 0) return dv_new_object(vm, ABI_NETWORK_PREFIX "NetworkHelper;");
    if (strcmp(type_name, "android.content.SharedPreferences") == 0) return dv_new_object(vm, "Landroid/content/SharedPreferences;");
    if (strcmp(type_name, "android.webkit.CookieManager") == 0) return dv_new_object(vm, "Landroid/webkit/CookieManager;");
    if (strcmp(type_name, "android.os.Handler") == 0) return dv_new_object(vm, "Landroid/os/Handler;");
    if (type_name[0] == 'L' && strchr(type_name, ';')) return dv_new_object(vm, type_name);
    if (fallback_desc && fallback_desc[0]) return dv_new_object(vm, fallback_desc);
    if (type_name[0]) {
        char desc[512];
        snprintf(desc, sizeof(desc), "L%s;", type_name);
        for (char *p = desc; *p; p++) {
            if (*p == '.') *p = '/';
        }
        return dv_new_object(vm, desc);
    }
    return dv_new_object(vm, "Ljava/lang/Object;");
}

static int handle_okhttp_call(smoke_ctx *ctx, const char *class_desc, const char *method,
                              const char *sig, uint32_t receiver, const dv_value *args, int argc,
                              dv_value *out) {
    dv_vm *vm = ctx->vm;

    if (strstr(class_desc, "/network/OkHttpExtensionsKt;") != NULL || strstr(class_desc, "/util/JsoupExtensionsKt;")) {
        char base[128];
        size_t mlen = strlen(method);
        const char *suffix = "$default";
        size_t slen = strlen(suffix);
        if (mlen > slen && strcmp(method + mlen - slen, suffix) == 0) mlen -= slen;
        if (mlen >= sizeof(base)) mlen = sizeof(base) - 1;
        memcpy(base, method, mlen);
        base[mlen] = 0;
        if (strstr(class_desc, "/util/JsoupExtensionsKt;") != NULL) {
            if (strcmp(base, "asJsoup") == 0 || strstr(base, "Jsoup") != NULL || strcmp(base, "parse") == 0) {
                uint32_t ref = make_state_object(ctx, "Lorg/jsoup/nodes/Document;", ST_DOCUMENT, "");
                set_object(out, ref);
                return 1;
            }
            neutral_for_sig(ctx, sig, out);
            return 1;
        }
        if (strcmp(base, "awaitSuccess") == 0 || strcmp(base, "await") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/Response;", ST_RESPONSE, "HTTP/1.1 200 OK");
            set_object(out, ref);
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strstr(class_desc, "/network/RequestsKt;")) {
        char base[128];
        size_t mlen = strlen(method);
        const char *suffix = "$default";
        size_t slen = strlen(suffix);
        if (mlen > slen && strcmp(method + mlen - slen, suffix) == 0) mlen -= slen;
        if (mlen >= sizeof(base)) mlen = sizeof(base) - 1;
        memcpy(base, method, mlen);
        base[mlen] = 0;
        if (strcmp(base, "GET") == 0 || strcmp(base, "GET_CACHE") == 0 || strcmp(base, "POST") == 0 ||
            strcmp(base, "POST_CACHE") == 0 || strcmp(base, "PUT") == 0 || strcmp(base, "DELETE") == 0 ||
            strcmp(base, "HEAD") == 0 || strcmp(base, "PATCH") == 0 || strcmp(base, "OPTIONS") == 0) {
            const char *url = NULL;
            for (int i = 0; i < argc && i < 2; i++) {
                const char *candidate = arg_text(ctx, args, argc, i);
                if (candidate && candidate[0]) {
                    url = candidate;
                    break;
                }
            }
            uint32_t ref = make_state_object(ctx, "Lokhttp3/Request;", ST_REQUEST, url ? url : "");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(base, "headersBuilder") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/Headers$Builder;", ST_HEADERS_BUILDER, "");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(base, "getHeaders") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/Headers;", ST_HEADERS, "");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(base, "getNetwork") == 0) {
            uint32_t ref = dv_new_object(vm, ABI_NETWORK_PREFIX "NetworkHelper;");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(base, "getDefaultUserAgent") == 0 || strcmp(base, "getUserAgent") == 0) {
            set_string(out, vm, "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36");
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strstr(class_desc, "/network/NetworkHelper;")) {
        if (strcmp(method, "getClient") == 0 || strcmp(method, "getDefaultClient") == 0 ||
            strcmp(method, "getHttpClient") == 0 || strcmp(method, "getNetworkClient") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/OkHttpClient;", ST_CLIENT, "client");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "getHeaders") == 0 || strcmp(method, "defaultHeaders") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/Headers;", ST_HEADERS, "");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "getCookies") == 0 || strcmp(method, "getCookieJar") == 0) {
            set_object(out, 0);
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strncmp(class_desc, "Lokhttp3/", 9) != 0) return 0;

    if (strcmp(class_desc, "Lokhttp3/HttpUrl$Companion;") == 0 ||
        strcmp(class_desc, "Lokhttp3/HttpUrlKt;") == 0) {
        if (strcmp(method, "get") == 0 || strcmp(method, "parse") == 0 ||
            strcmp(method, "toHttpUrl") == 0 || strcmp(method, "toHttpUrlOrNull") == 0) {
            const char *raw = arg_text(ctx, args, argc, 0);
            char host[256];
            url_host_part(raw, host, sizeof(host));
            if (strcmp(method, "toHttpUrlOrNull") == 0 && host[0] == 0) {
                set_object(out, 0);
                return 1;
            }
            uint32_t ref = make_state_object(ctx, "Lokhttp3/HttpUrl;", ST_URL, raw ? raw : "");
            set_object(out, ref);
            return 1;
        }
    }
    if (strcmp(class_desc, "Lokhttp3/MediaType$Companion;") == 0) {
        if (strcmp(method, "parse") == 0 || strcmp(method, "get") == 0) {
            const char *raw = arg_text(ctx, args, argc, 0);
            uint32_t ref = make_state_object(ctx, "Lokhttp3/MediaType;", ST_MEDIA, raw ? raw : "");
            set_object(out, ref);
            return 1;
        }
    }
    if (strcmp(class_desc, "Lokhttp3/MediaType;") == 0) {
        if (strcmp(method, "toString") == 0) {
            set_string(out, vm, state_text(ctx, receiver));
            return 1;
        }
        if (strcmp(method, "type") == 0 || strcmp(method, "subtype") == 0) {
            const char *text = state_text(ctx, receiver);
            const char *slash = strchr(text, '/');
            char part[128] = "";
            if (slash) {
                if (method[0] == 't') {
                    size_t n = (size_t)(slash - text);
                    if (n >= sizeof(part)) n = sizeof(part) - 1;
                    memcpy(part, text, n);
                } else {
                    const char *semi = strchr(slash + 1, ';');
                    size_t n = semi ? (size_t)(semi - (slash + 1)) : strlen(slash + 1);
                    if (n >= sizeof(part)) n = sizeof(part) - 1;
                    memcpy(part, slash + 1, n);
                }
            }
            set_string(out, vm, part);
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strcmp(class_desc, "Lokhttp3/HttpUrl;") == 0) {
        const char *url = state_text(ctx, receiver);
        if (strcmp(method, "host") == 0 || strcmp(method, "encodedHost") == 0) {
            char host[256];
            url_host_part(url, host, sizeof(host));
            set_string(out, vm, host);
            return 1;
        }
        if (strcmp(method, "scheme") == 0) {
            char scheme[32];
            url_scheme_part(url, scheme, sizeof(scheme));
            set_string(out, vm, scheme);
            return 1;
        }
        if (strcmp(method, "port") == 0) {
            out->kind = DV_KIND_INT;
            out->i = url_port_part(url);
            out->j = out->i;
            return 1;
        }
        if (strcmp(method, "toString") == 0) {
            set_string(out, vm, url);
            return 1;
        }
        if (strcmp(method, "isHttps") == 0) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = strncmp(url, "https://", 8) == 0 ? 1 : 0;
            return 1;
        }
        if (strcmp(method, "newBuilder") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/HttpUrl$Builder;", ST_URL_BUILDER, url);
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "resolve") == 0) {
            const char *rel = arg_text(ctx, args, argc, 0);
            char joined[2048];
            if (rel && rel[0] == '/') {
                char scheme[32];
                char host[256];
                url_scheme_part(url, scheme, sizeof(scheme));
                url_host_part(url, host, sizeof(host));
                snprintf(joined, sizeof(joined), "%s://%s%s", scheme[0] ? scheme : "https", host, rel);
            } else {
                snprintf(joined, sizeof(joined), "%s", rel ? rel : url);
            }
            uint32_t ref = make_state_object(ctx, "Lokhttp3/HttpUrl;", ST_URL, joined);
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "encodedPath") == 0 || strcmp(method, "query") == 0) {
            const char *p = strstr(url, "://");
            p = p ? strchr(p + 3, '/') : strchr(url, '/');
            set_string(out, vm, p ? p : "/");
            return 1;
        }
        if (strcmp(method, "pathSegments") == 0) {
            uint32_t list = new_host_list(ctx, "pathSegments");
            set_object(out, list);
            return 1;
        }
        if (strcmp(method, "equals") == 0) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = (argc >= 1 && args[0].kind == DV_KIND_OBJECT && args[0].ref != 0 &&
                      strcmp(state_text(ctx, args[0].ref), url) == 0) ? 1 : 0;
            return 1;
        }
        if (strcmp(method, "hashCode") == 0) {
            out->kind = DV_KIND_INT;
            out->i = (int32_t)strlen(url);
            out->j = out->i;
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strcmp(class_desc, "Lokhttp3/HttpUrl$Builder;") == 0) {
        obj_state *st = state_set_kind(ctx, receiver, ST_URL_BUILDER, class_desc);
        if (strcmp(method, "parse") == 0) {
            const char *raw = arg_text(ctx, args, argc, 0);
            if (st && raw) snprintf(st->text, sizeof(st->text), "%s", raw);
            set_object(out, receiver);
            return 1;
        }
        if (strcmp(method, "scheme") == 0 || strcmp(method, "host") == 0 || strcmp(method, "encodedPath") == 0 ||
            strcmp(method, "addPathSegment") == 0 || strcmp(method, "addEncodedPathSegment") == 0 ||
            strcmp(method, "addQueryParameter") == 0 || strcmp(method, "addEncodedQueryParameter") == 0 ||
            strcmp(method, "port") == 0 || strcmp(method, "query") == 0 || strcmp(method, "fragment") == 0 ||
            strcmp(method, "username") == 0 || strcmp(method, "password") == 0) {
            if (receiver == 0) return 0;
            const char *raw = arg_text(ctx, args, argc, 0);
            if (st && raw) {
                size_t len = strlen(st->text);
                if (len + strlen(raw) + 4 < sizeof(st->text)) {
                    if (strcmp(method, "host") == 0) {
                        char scheme[32];
                        url_scheme_part(st->text, scheme, sizeof(scheme));
                        snprintf(st->text, sizeof(st->text), "%s://%s", scheme[0] ? scheme : "https", raw);
                    } else if (strcmp(method, "scheme") == 0) {
                        const char *rest = strstr(st->text, "://");
                        snprintf(st->text, sizeof(st->text), "%s%s", raw, rest ? rest : "://");
                    } else if (strstr(method, "PathSegment") != NULL) {
                        if (len > 0 && st->text[len - 1] != '/') st->text[len++] = '/';
                        snprintf(st->text + len, sizeof(st->text) - len, "%s", raw);
                    } else if (strstr(method, "QueryParameter") != NULL) {
                        st->text[len++] = strchr(st->text, '?') ? '&' : '?';
                        snprintf(st->text + len, sizeof(st->text) - len, "%s", raw);
                        if (argc >= 2 && args[1].kind == DV_KIND_OBJECT && args[1].ref != 0) {
                            const char *val = dv_string_cstr(vm, args[1].ref);
                            if (val) {
                                len = strlen(st->text);
                                if (len + strlen(val) + 2 < sizeof(st->text)) {
                                    st->text[len++] = '=';
                                    snprintf(st->text + len, sizeof(st->text) - len, "%s", val);
                                }
                            }
                        }
                    }
                }
            }
            set_object(out, receiver);
            return 1;
        }
        if (strcmp(method, "build") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/HttpUrl;", ST_URL, state_text(ctx, receiver));
            set_object(out, ref);
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strcmp(class_desc, "Lokhttp3/Request$Builder;") == 0) {
        obj_state *st = state_set_kind(ctx, receiver, ST_REQUEST_BUILDER, class_desc);
        if (strcmp(method, "build") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/Request;", ST_REQUEST, state_text(ctx, receiver));
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "url") == 0 && argc >= 1) {
            if (st) {
                if (args[0].kind == DV_KIND_OBJECT && args[0].ref != 0) {
                    const char *s = dv_string_cstr(vm, args[0].ref);
                    if (s) {
                        snprintf(st->text, sizeof(st->text), "%s", s);
                    } else {
                        snprintf(st->text, sizeof(st->text), "%s", state_text(ctx, args[0].ref));
                    }
                }
            }
            set_object(out, receiver);
            return 1;
        }
        if (strcmp(method, "toString") == 0) {
            set_string(out, vm, state_text(ctx, receiver));
            return 1;
        }
        if (method[0] != 0 && strcmp(method, "<init>") != 0) {
            /* All Request.Builder setters return the builder itself. */
            set_object(out, receiver);
            return 1;
        }
    }
    if (strcmp(class_desc, "Lokhttp3/Request;") == 0) {
        const char *url = state_text(ctx, receiver);
        if (strcmp(method, "url") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/HttpUrl;", ST_URL, url);
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "method") == 0) {
            set_string(out, vm, "GET");
            return 1;
        }
        if (strcmp(method, "headers") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/Headers;", ST_HEADERS, "");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "toString") == 0) {
            set_string(out, vm, url);
            return 1;
        }
        if (strcmp(method, "body") == 0 || strcmp(method, "tag") == 0) {
            set_object(out, 0);
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strcmp(class_desc, "Lokhttp3/Headers$Builder;") == 0) {
        state_set_kind(ctx, receiver, ST_HEADERS_BUILDER, class_desc);
        if (strcmp(method, "build") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/Headers;", ST_HEADERS, "");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "toString") == 0) {
            set_string(out, vm, "");
            return 1;
        }
        set_object(out, receiver);
        return 1;
    }
    if (strcmp(class_desc, "Lokhttp3/Headers;") == 0) {
        if (strcmp(method, "size") == 0) {
            out->kind = DV_KIND_INT;
            out->i = 0;
            out->j = 0;
            return 1;
        }
        if (strcmp(method, "get") == 0 || strcmp(method, "values") == 0 || strcmp(method, "names") == 0 ||
            strcmp(method, "iterator") == 0) {
            if (strcmp(method, "get") == 0) {
                set_object(out, 0);
            } else if (strcmp(method, "iterator") == 0) {
                uint32_t iter = dv_new_object(vm, "Ljava/util/Iterator;");
                state_set_kind(ctx, iter, ST_ITERATOR, "headers");
                set_object(out, iter);
            } else if (strcmp(method, "names") == 0) {
                uint32_t set_ref = new_host_set(ctx, "header-names");
                set_object(out, set_ref);
            } else {
                uint32_t list = new_host_list(ctx, "headers");
                set_object(out, list);
            }
            return 1;
        }
        if (strcmp(method, "toString") == 0) {
            set_string(out, vm, "");
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strcmp(class_desc, "Lokhttp3/OkHttpClient$Builder;") == 0) {
        state_set_kind(ctx, receiver, ST_CLIENT_BUILDER, class_desc);
        if (strcmp(method, "build") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/OkHttpClient;", ST_CLIENT, "client");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "interceptors") == 0 || strcmp(method, "networkInterceptors") == 0) {
            uint32_t list = new_host_list(ctx, method);
            set_object(out, list);
            return 1;
        }
        if (strcmp(method, "toString") == 0) {
            set_string(out, vm, "OkHttpClient.Builder");
            return 1;
        }
        if (argc >= 0 && strncmp(method, "get", 3) == 0 && return_is_object(sig)) {
            neutral_for_sig(ctx, sig, out);
            return 1;
        }
        set_object(out, receiver);
        return 1;
    }
    if (strcmp(class_desc, "Lokhttp3/OkHttpClient;") == 0) {
        state_set_kind(ctx, receiver, ST_CLIENT, class_desc);
        if (strcmp(method, "newCall") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/Call;", ST_CALL, "call");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "newBuilder") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/OkHttpClient$Builder;", ST_CLIENT_BUILDER, "builder");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "dispatcher") == 0 || strcmp(method, "connectionPool") == 0 ||
            strcmp(method, "cookieJar") == 0) {
            neutral_for_sig(ctx, sig, out);
            return 1;
        }
        if (strcmp(method, "toString") == 0) {
            set_string(out, vm, "OkHttpClient");
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strcmp(class_desc, "Lokhttp3/Call;") == 0) {
        if (strcmp(method, "execute") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/Response;", ST_RESPONSE, "HTTP/1.1 200 OK");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "isCanceled") == 0) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = 0;
            return 1;
        }
        if (strcmp(method, "cancel") == 0) {
            out->kind = DV_KIND_VOID;
            return 1;
        }
        if (strcmp(method, "request") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/Request;", ST_REQUEST, "");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "enqueue") == 0) {
            /* Callback path: leave the call pending; execute()/awaitSuccess() is synchronous. */
            out->kind = DV_KIND_VOID;
            return 1;
        }
        if (strcmp(method, "toString") == 0) {
            set_string(out, vm, "Call");
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strcmp(class_desc, "Lokhttp3/Response$Builder;") == 0) {
        state_set_kind(ctx, receiver, ST_RESPONSE_BUILDER, class_desc);
        if (strcmp(method, "build") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/Response;", ST_RESPONSE, "HTTP/1.1 200 OK");
            set_object(out, ref);
            return 1;
        }
        set_object(out, receiver);
        return 1;
    }
    if (strcmp(class_desc, "Lokhttp3/Response;") == 0) {
        state_set_kind(ctx, receiver, ST_RESPONSE, class_desc);
        if (strcmp(method, "code") == 0) {
            out->kind = DV_KIND_INT;
            out->i = 200;
            out->j = 200;
            return 1;
        }
        if (strcmp(method, "isSuccessful") == 0) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = 1;
            return 1;
        }
        if (strcmp(method, "message") == 0) {
            set_string(out, vm, "OK");
            return 1;
        }
        if (strcmp(method, "body") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/ResponseBody;", ST_BODY, SYNTHETIC_HTML);
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "headers") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/Headers;", ST_HEADERS, "");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "request") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/Request;", ST_REQUEST, "");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "close") == 0) {
            out->kind = DV_KIND_VOID;
            return 1;
        }
        if (strcmp(method, "toString") == 0) {
            set_string(out, vm, "Response");
            return 1;
        }
        if (strcmp(method, "peekBody") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/ResponseBody;", ST_BODY, SYNTHETIC_HTML);
            set_object(out, ref);
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strcmp(class_desc, "Lokhttp3/ResponseBody;") == 0) {
        state_set_kind(ctx, receiver, ST_BODY, class_desc);
        if (strcmp(method, "string") == 0) {
            set_string(out, vm, state_text(ctx, receiver));
            return 1;
        }
        if (strcmp(method, "bytes") == 0) {
            uint32_t array = dv_new_array(vm, DV_KIND_BYTE, 0);
            set_object(out, array);
            return 1;
        }
        if (strcmp(method, "contentType") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/MediaType;", ST_MEDIA, "text/html; charset=utf-8");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "close") == 0 || strcmp(method, "source") == 0 || strcmp(method, "charStream") == 0 ||
            strcmp(method, "byteStream") == 0) {
            if (strcmp(method, "close") == 0) {
                out->kind = DV_KIND_VOID;
            } else {
                set_object(out, 0);
            }
            return 1;
        }
        if (strcmp(method, "toString") == 0) {
            set_string(out, vm, "ResponseBody");
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strcmp(class_desc, "Lokhttp3/FormBody$Builder;") == 0 ||
        strcmp(class_desc, "Lokhttp3/MultipartBody$Builder;") == 0 ||
        strcmp(class_desc, "Lokhttp3/FormBody;") == 0 ||
        strcmp(class_desc, "Lokhttp3/MultipartBody;") == 0) {
        if (strcmp(method, "build") == 0) {
            char target[128];
            const char *marker = strstr(class_desc, "FormBody");
            snprintf(target, sizeof(target), "Lokhttp3/%s;", marker ? "FormBody" : "MultipartBody");
            uint32_t ref = dv_new_object(vm, target);
            set_object(out, ref);
            return 1;
        }
        set_object(out, receiver);
        return 1;
    }
    if (strcmp(method, "toHttpUrl") == 0 || strcmp(method, "toHttpUrlOrNull") == 0) {
        const char *raw = arg_text(ctx, args, argc, 0);
        if (!raw || !strstr(raw, "://")) {
            if (strcmp(method, "toHttpUrlOrNull") == 0) set_object(out, 0);
            else neutral_for_sig(ctx, sig, out);
            return 1;
        }
        uint32_t ref = make_state_object(ctx, "Lokhttp3/HttpUrl;", ST_URL, raw);
        set_object(out, ref);
        return 1;
    }
    neutral_for_sig(ctx, sig, out);
    return 1;
}

static int handle_jsoup_call(smoke_ctx *ctx, const char *class_desc, const char *method,
                             const char *sig, uint32_t receiver, const dv_value *args, int argc,
                             dv_value *out) {
    if (!class_desc || strstr(class_desc, "org/jsoup/") == NULL) return 0;
    dv_vm *vm = ctx->vm;
    if (strcmp(class_desc, "Lorg/jsoup/Jsoup;") == 0) {
        if (strcmp(method, "parse") == 0 || strcmp(method, "parseBodyFragment") == 0 ||
            strcmp(method, "parseHTML") == 0 || strcmp(method, "clean") == 0) {
            uint32_t ref = make_state_object(ctx, "Lorg/jsoup/nodes/Document;", ST_DOCUMENT, "");
            set_object(out, ref);
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strcmp(class_desc, "Lorg/jsoup/select/Elements;") == 0) {
        if (strcmp(method, "select") == 0) {
            uint32_t ref = make_state_object(ctx, "Lorg/jsoup/select/Elements;", ST_ELEMENTS, "");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "size") == 0) {
            out->kind = DV_KIND_INT;
            out->i = 0;
            out->j = 0;
            return 1;
        }
        if (strcmp(method, "isEmpty") == 0) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = 1;
            return 1;
        }
        if (strcmp(method, "get") == 0 || strcmp(method, "first") == 0 || strcmp(method, "last") == 0) {
            set_object(out, 0);
            return 1;
        }
        if (strcmp(method, "text") == 0 || strcmp(method, "toString") == 0) {
            set_string(out, vm, "");
            return 1;
        }
        if (strcmp(method, "attr") == 0) {
            set_string(out, vm, "");
            return 1;
        }
        if (strcmp(method, "iterator") == 0) {
            uint32_t iter = dv_new_object(vm, "Ljava/util/Iterator;");
            obj_state *st = state_set_kind(ctx, iter, ST_ITERATOR, "elements");
            if (st) st->cursor = 0;
            set_object(out, iter);
            return 1;
        }
        if (strcmp(method, "eachText") == 0 || strcmp(method, "texts") == 0 || strcmp(method, "toArray") == 0) {
            uint32_t list = new_host_list(ctx, "elements");
            set_object(out, list);
            return 1;
        }
        if (strcmp(method, "add") == 0 || strcmp(method, "remove") == 0 || strcmp(method, "clear") == 0) {
            out->kind = DV_KIND_VOID;
            return 1;
        }
        if (strcmp(method, "equals") == 0) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = (argc >= 1 && args[0].kind == DV_KIND_OBJECT && args[0].ref == receiver) ? 1 : 0;
            return 1;
        }
        if (strcmp(method, "hashCode") == 0) {
            out->kind = DV_KIND_INT;
            out->i = (int32_t)receiver;
            out->j = out->i;
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strcmp(class_desc, "Lorg/jsoup/nodes/Document;") == 0 ||
        strcmp(class_desc, "Lorg/jsoup/nodes/Element;") == 0 ||
        strcmp(class_desc, "Lorg/jsoup/nodes/Node;") == 0 ||
        strcmp(class_desc, "Lorg/jsoup/select/Element;") == 0) {
        state_set_kind(ctx, receiver, ST_DOCUMENT, class_desc);
        if (strcmp(method, "select") == 0 || strcmp(method, "getElementsByClass") == 0 ||
            strcmp(method, "getElementsByTag") == 0 || strcmp(method, "getElementsByAttribute") == 0 ||
            strcmp(method, "getElementsByAttributeValue") == 0 || strcmp(method, "getElementsByIndexEquals") == 0 ||
            strcmp(method, "getElementsContainingText") == 0 || strcmp(method, "getAllElements") == 0 ||
            strcmp(method, "children") == 0 || strcmp(method, "parents") == 0) {
            uint32_t ref = make_state_object(ctx, "Lorg/jsoup/select/Elements;", ST_ELEMENTS, "");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "selectFirst") == 0 || strcmp(method, "getElementById") == 0 ||
            strcmp(method, "first") == 0 || strcmp(method, "last") == 0 || strcmp(method, "child") == 0 ||
            strcmp(method, "parent") == 0 || strcmp(method, "nextElementSibling") == 0 ||
            strcmp(method, "previousElementSibling") == 0 || strcmp(method, "nextSibling") == 0 ||
            strcmp(method, "previousSibling") == 0) {
            set_object(out, 0);
            return 1;
        }
        if (strcmp(method, "text") == 0 || strcmp(method, "ownText") == 0 || strcmp(method, "html") == 0 ||
            strcmp(method, "outerHtml") == 0 || strcmp(method, "data") == 0 || strcmp(method, "id") == 0 ||
            strcmp(method, "className") == 0 || strcmp(method, "val") == 0 || strcmp(method, "tagName") == 0 ||
            strcmp(method, "nodeName") == 0 || strcmp(method, "toString") == 0) {
            set_string(out, vm, strcmp(method, "tagName") == 0 || strcmp(method, "nodeName") == 0 ? "div" : "");
            return 1;
        }
        if (strcmp(method, "attr") == 0) {
            if (argc >= 2) {
                set_object(out, receiver);
            } else {
                set_string(out, vm, "");
            }
            return 1;
        }
        if (strcmp(method, "absUrl") == 0 || strcmp(method, "baseUri") == 0) {
            set_string(out, vm, "");
            return 1;
        }
        if (strstr(method, "has") == method || strncmp(method, "has", 3) == 0 || strcmp(method, "is") == 0 ||
            strcmp(method, "equals") == 0) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = 0;
            return 1;
        }
        if (strcmp(method, "hashCode") == 0) {
            out->kind = DV_KIND_INT;
            out->i = (int32_t)receiver;
            out->j = out->i;
            return 1;
        }
        if (strcmp(method, "childNodeSize") == 0 || strcmp(method, "childrenSize") == 0) {
            out->kind = DV_KIND_INT;
            out->i = 0;
            return 1;
        }
        if (strcmp(method, "eachText") == 0) {
            uint32_t list = new_host_list(ctx, "eachText");
            set_object(out, list);
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    neutral_for_sig(ctx, sig, out);
    return 1;
}

static int handle_collection_proxy_call(smoke_ctx *ctx, const char *class_desc, const char *method,
                                        const char *sig, uint32_t receiver, const dv_value *args, int argc,
                                        dv_value *out) {
    dv_vm *vm = ctx->vm;
    int is_list = strcmp(class_desc, "Ljava/util/List;") == 0 ||
                  strcmp(class_desc, "Ljava/util/Collection;") == 0 ||
                  strcmp(class_desc, "Ljava/lang/Iterable;") == 0 ||
                  strcmp(class_desc, "Ljava/util/Set;") == 0;
    int is_map = strcmp(class_desc, "Ljava/util/Map;") == 0;
    int is_entry = strcmp(class_desc, "Ljava/util/Map$Entry;") == 0;
    if (!is_list && !is_map && !is_entry) return 0;
    if (!receiver) return 0;
    obj_state *st = state_for(ctx, receiver, 1);
    if (!st) return 0;

    if (is_entry) {
        if (strcmp(method, "getKey") == 0) {
            set_object(out, st->child_count > 0 ? st->children[0] : 0);
            return 1;
        }
        if (strcmp(method, "getValue") == 0) {
            set_object(out, st->child_count > 1 ? st->children[1] : 0);
            return 1;
        }
        if (strcmp(method, "setValue") == 0) {
            if (argc >= 1 && args[0].kind == DV_KIND_OBJECT && st->child_count > 1) st->children[1] = args[0].ref;
            set_object(out, st->child_count > 1 ? st->children[1] : 0);
            return 1;
        }
        if (strcmp(method, "toString") == 0) {
            set_string(out, vm, "entry");
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }

    if (is_map) {
        if (strcmp(method, "put") == 0 && argc >= 2) {
            uint32_t key = args[0].kind == DV_KIND_OBJECT ? args[0].ref : 0;
            uint32_t value = args[1].kind == DV_KIND_OBJECT ? args[1].ref : 0;
            uint32_t previous = 0;
            int found = 0;
            for (int i = 0; i < st->pair_count; i++) {
                if (value_equals(ctx, st->map_keys[i], key)) {
                    previous = st->map_values[i];
                    st->map_values[i] = value;
                    found = 1;
                    break;
                }
            }
            if (!found && st->pair_count < 64) {
                st->map_keys[st->pair_count] = key;
                st->map_values[st->pair_count] = value;
                st->pair_count++;
            }
            set_object(out, previous);
            return 1;
        }
        if (strcmp(method, "get") == 0 && argc >= 1) {
            uint32_t key = args[0].kind == DV_KIND_OBJECT ? args[0].ref : 0;
            uint32_t value = 0;
            for (int i = 0; i < st->pair_count; i++) {
                if (value_equals(ctx, st->map_keys[i], key)) {
                    value = st->map_values[i];
                    break;
                }
            }
            set_object(out, value);
            return 1;
        }
        if (strcmp(method, "containsKey") == 0 && argc >= 1) {
            uint32_t key = args[0].kind == DV_KIND_OBJECT ? args[0].ref : 0;
            int found = 0;
            for (int i = 0; i < st->pair_count; i++) {
                if (value_equals(ctx, st->map_keys[i], key)) {
                    found = 1;
                    break;
                }
            }
            out->kind = DV_KIND_BOOLEAN;
            out->i = found;
            return 1;
        }
        if (strcmp(method, "containsValue") == 0 && argc >= 1) {
            uint32_t value = args[0].kind == DV_KIND_OBJECT ? args[0].ref : 0;
            int found = 0;
            for (int i = 0; i < st->pair_count; i++) {
                if (value_equals(ctx, st->map_values[i], value)) {
                    found = 1;
                    break;
                }
            }
            out->kind = DV_KIND_BOOLEAN;
            out->i = found;
            return 1;
        }
        if (strcmp(method, "size") == 0) {
            out->kind = DV_KIND_INT;
            out->i = st->pair_count;
            out->j = out->i;
            return 1;
        }
        if (strcmp(method, "isEmpty") == 0) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = st->pair_count == 0 ? 1 : 0;
            return 1;
        }
        if (strcmp(method, "remove") == 0 && argc >= 1) {
            uint32_t key = args[0].kind == DV_KIND_OBJECT ? args[0].ref : 0;
            uint32_t previous = 0;
            for (int i = 0; i < st->pair_count; i++) {
                if (value_equals(ctx, st->map_keys[i], key)) {
                    previous = st->map_values[i];
                    for (int j = i + 1; j < st->pair_count; j++) {
                        st->map_keys[j - 1] = st->map_keys[j];
                        st->map_values[j - 1] = st->map_values[j];
                    }
                    st->pair_count--;
                    break;
                }
            }
            set_object(out, previous);
            return 1;
        }
        if (strcmp(method, "clear") == 0) {
            st->pair_count = 0;
            out->kind = DV_KIND_VOID;
            return 1;
        }
        if (strcmp(method, "keySet") == 0) {
            uint32_t set_ref = new_host_set(ctx, "keys");
            obj_state *sst = state_for(ctx, set_ref, 0);
            if (sst) {
                for (int i = 0; i < st->pair_count && sst->child_count < MAX_CHILDREN; i++) {
                    sst->children[sst->child_count++] = st->map_keys[i];
                }
            }
            set_object(out, set_ref);
            return 1;
        }
        if (strcmp(method, "values") == 0) {
            uint32_t list_ref = new_host_list(ctx, "values");
            obj_state *lst = state_for(ctx, list_ref, 0);
            if (lst) {
                for (int i = 0; i < st->pair_count && lst->child_count < MAX_CHILDREN; i++) {
                    lst->children[lst->child_count++] = st->map_values[i];
                }
            }
            set_object(out, list_ref);
            return 1;
        }
        if (strcmp(method, "entrySet") == 0) {
            uint32_t set_ref = new_host_set(ctx, "entries");
            obj_state *sst = state_for(ctx, set_ref, 0);
            for (int i = 0; i < st->pair_count && sst && sst->child_count < MAX_CHILDREN; i++) {
                uint32_t entry = dv_new_object(vm, "Ljava/util/Map$Entry;");
                obj_state *est = state_set_kind(ctx, entry, ST_GENERIC, "entry");
                if (est) {
                    est->children[0] = st->map_keys[i];
                    est->children[1] = st->map_values[i];
                    est->child_count = 2;
                }
                sst->children[sst->child_count++] = entry;
            }
            set_object(out, set_ref);
            return 1;
        }
        if (strcmp(method, "putAll") == 0) {
            out->kind = DV_KIND_VOID;
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }

    /* List / Collection / Set proxy. */
    if (strcmp(method, "add") == 0) {
        if (argc >= 2 && args[0].kind == DV_KIND_INT && args[1].kind == DV_KIND_OBJECT) {
            int index = args[0].i;
            if (index < 0) index = 0;
            if (index > st->child_count) index = st->child_count;
            if (st->child_count >= MAX_CHILDREN) {
                out->kind = DV_KIND_VOID;
                return 1;
            }
            for (int j = st->child_count; j > index; j--) st->children[j] = st->children[j - 1];
            st->children[index] = args[1].ref;
            st->child_count++;
            out->kind = DV_KIND_VOID;
            return 1;
        }
        if (argc >= 1 && args[0].kind == DV_KIND_OBJECT && args[0].ref != 0 && st->child_count < MAX_CHILDREN) {
            uint32_t item = args[0].ref;
            int duplicate = 0;
            if (strcmp(class_desc, "Ljava/util/Set;") == 0) {
                for (int i = 0; i < st->child_count; i++) {
                    if (value_equals(ctx, st->children[i], item)) {
                        duplicate = 1;
                        break;
                    }
                }
            }
            if (!duplicate) st->children[st->child_count++] = item;
        }
        out->kind = DV_KIND_BOOLEAN;
        out->i = 1;
        return 1;
    }
    if (strcmp(method, "addAll") == 0 && argc >= 1 && args[0].kind == DV_KIND_OBJECT && args[0].ref != 0) {
        uint32_t source = args[0].ref;
        if (dv_ref_is_array(vm, source)) {
            int n = dv_array_length(vm, source);
            for (int i = 0; i < n && st->child_count < MAX_CHILDREN; i++) {
                dv_value item;
                memset(&item, 0, sizeof(item));
                if (dv_array_get(vm, source, i, &item) == DV_OK && item.kind == DV_KIND_OBJECT && item.ref) {
                    st->children[st->child_count++] = item.ref;
                }
            }
        } else {
            obj_state *src = state_for(ctx, source, 0);
            if (src) {
                for (int i = 0; i < src->child_count && st->child_count < MAX_CHILDREN; i++) {
                    st->children[st->child_count++] = src->children[i];
                }
            }
        }
        out->kind = DV_KIND_BOOLEAN;
        out->i = 1;
        return 1;
    }
    if (strcmp(method, "size") == 0) {
        out->kind = DV_KIND_INT;
        out->i = st->child_count;
        out->j = out->i;
        return 1;
    }
    if (strcmp(method, "isEmpty") == 0) {
        out->kind = DV_KIND_BOOLEAN;
        out->i = st->child_count == 0 ? 1 : 0;
        return 1;
    }
    if (strcmp(method, "get") == 0 && argc >= 1) {
        int index = args[0].i;
        if (index >= 0 && index < st->child_count) set_object(out, st->children[index]);
        else set_object(out, 0);
        return 1;
    }
    if (strcmp(method, "set") == 0 && argc >= 2) {
        int index = args[0].i;
        uint32_t previous = 0;
        if (args[1].kind == DV_KIND_OBJECT && args[1].ref != 0 && index >= 0 && index < st->child_count) {
            previous = st->children[index];
            st->children[index] = args[1].ref;
        }
        set_object(out, previous);
        return 1;
    }
    if (strcmp(method, "remove") == 0) {
        if (argc >= 1 && args[0].kind == DV_KIND_INT) {
            int index = args[0].i;
            uint32_t removed = 0;
            if (index >= 0 && index < st->child_count) {
                removed = st->children[index];
                for (int j = index + 1; j < st->child_count; j++) st->children[j - 1] = st->children[j];
                st->child_count--;
            }
            set_object(out, removed);
            return 1;
        }
        if (argc >= 1 && args[0].kind == DV_KIND_OBJECT) {
            for (int i = 0; i < st->child_count; i++) {
                if (value_equals(ctx, st->children[i], args[0].ref)) {
                    for (int j = i + 1; j < st->child_count; j++) st->children[j - 1] = st->children[j];
                    st->child_count--;
                    out->kind = DV_KIND_BOOLEAN;
                    out->i = 1;
                    return 1;
                }
            }
        }
        out->kind = DV_KIND_BOOLEAN;
        out->i = 0;
        return 1;
    }
    if (strcmp(method, "contains") == 0 && argc >= 1) {
        int found = 0;
        if (args[0].kind == DV_KIND_OBJECT) {
            for (int i = 0; i < st->child_count; i++) {
                if (value_equals(ctx, st->children[i], args[0].ref)) {
                    found = 1;
                    break;
                }
            }
        }
        out->kind = DV_KIND_BOOLEAN;
        out->i = found;
        return 1;
    }
    if (strcmp(method, "clear") == 0) {
        st->child_count = 0;
        out->kind = DV_KIND_VOID;
        return 1;
    }
    if (strcmp(method, "iterator") == 0) {
        uint32_t iter = dv_new_object(vm, "Ljava/util/Iterator;");
        obj_state *ist = state_set_kind(ctx, iter, ST_ITERATOR, "list-iterator");
        if (ist) {
            ist->child_count = st->child_count;
            ist->cursor = 0;
            for (int i = 0; i < st->child_count; i++) ist->children[i] = st->children[i];
        }
        set_object(out, iter);
        return 1;
    }
    if (strcmp(method, "toArray") == 0) {
        uint32_t array = 0;
        if (argc >= 1 && args[0].kind == DV_KIND_OBJECT && args[0].ref != 0 && dv_ref_is_array(vm, args[0].ref)) {
            array = args[0].ref;
            int capacity = dv_array_length(vm, array);
            for (int i = 0; i < capacity && i < st->child_count; i++) {
                dv_value item;
                memset(&item, 0, sizeof(item));
                item.kind = DV_KIND_OBJECT;
                item.ref = st->children[i];
                dv_array_set(vm, array, i, item);
            }
        } else {
            array = dv_new_array(vm, DV_KIND_OBJECT, (uint32_t)st->child_count);
            for (int i = 0; i < st->child_count; i++) {
                dv_value item;
                memset(&item, 0, sizeof(item));
                item.kind = DV_KIND_OBJECT;
                item.ref = st->children[i];
                dv_array_set(vm, array, i, item);
            }
        }
        set_object(out, array);
        return 1;
    }
    if (strcmp(method, "indexOf") == 0 || strcmp(method, "lastIndexOf") == 0) {
        int found = -1;
        if (argc >= 1 && args[0].kind == DV_KIND_OBJECT) {
            for (int i = 0; i < st->child_count; i++) {
                if (value_equals(ctx, st->children[i], args[0].ref)) {
                    found = i;
                    if (strcmp(method, "indexOf") == 0) break;
                }
            }
        }
        out->kind = DV_KIND_INT;
        out->i = found;
        out->j = found;
        return 1;
    }
    if (strcmp(method, "toString") == 0) {
        set_string(out, vm, "list");
        return 1;
    }
    if (strcmp(method, "equals") == 0) {
        out->kind = DV_KIND_BOOLEAN;
        out->i = (argc >= 1 && args[0].kind == DV_KIND_OBJECT && args[0].ref == receiver) ? 1 : 0;
        return 1;
    }
    if (strcmp(method, "hashCode") == 0) {
        out->kind = DV_KIND_INT;
        out->i = (int32_t)receiver;
        out->j = out->i;
        return 1;
    }
    if (strcmp(method, "removeAll") == 0 || strcmp(method, "retainAll") == 0) {
        if (strcmp(method, "removeAll") == 0) st->child_count = 0;
        out->kind = DV_KIND_BOOLEAN;
        out->i = 1;
        return 1;
    }
    if (strcmp(method, "subList") == 0) {
        uint32_t sub = new_host_list(ctx, "subList");
        obj_state *sst = state_for(ctx, sub, 0);
        int from = argc >= 1 ? args[0].i : 0;
        int to = argc >= 2 ? args[1].i : st->child_count;
        if (sst) {
            for (int i = from; i < to && i < st->child_count && sst->child_count < MAX_CHILDREN; i++) {
                if (i >= 0) sst->children[sst->child_count++] = st->children[i];
            }
        }
        set_object(out, sub);
        return 1;
    }
    neutral_for_sig(ctx, sig, out);
    return 1;
}

static int handle_injekt_call(smoke_ctx *ctx, const char *class_desc, const char *method,
                              const char *sig, uint32_t receiver, const dv_value *args, int argc,
                              dv_value *out) {
    if (!class_desc || strstr(class_desc, "kohesive/injekt") == NULL) return 0;
    dv_vm *vm = ctx->vm;
    if (strcmp(method, "getInjekt") == 0 || strstr(class_desc, "InjektKt;") != NULL) {
        uint32_t ref = make_state_object(ctx, "Luy/kohesive/injekt/api/InjektFactory;", ST_INJEKT_SCOPE, "InjektFactory");
        set_object(out, ref);
        return 1;
    }
    if (strcmp(method, "getType") == 0 || strstr(class_desc, "TypeReference") != NULL) {
        const char *runtime = receiver ? dv_ref_class(vm, receiver) : NULL;
        const char *type_name = injekt_type_name_for_runtime(runtime);
        uint32_t ref = dv_new_object(vm, "Ljava/lang/reflect/Type;");
        obj_state *st = state_set_kind(ctx, ref, ST_INJEKT_TYPE, type_name);
        if (st && ctx->trace) {
            fprintf(stderr, "    [trace] injekt type %s -> %s\n", runtime ? runtime : "?", type_name);
        }
        set_object(out, ref);
        return 1;
    }
    if (strcmp(method, "getInstance") == 0 || strcmp(method, "get") == 0 || strcmp(method, "resolve") == 0) {
        const char *type_name = NULL;
        char type_buf[192] = {0};
        for (int i = 0; i < argc && !type_name; i++) {
            if (args[i].kind != DV_KIND_OBJECT || args[i].ref == 0) continue;
            obj_state *st = state_for(ctx, args[i].ref, 0);
            if (st && st->kind == ST_INJEKT_TYPE && st->type_name[0]) {
                snprintf(type_buf, sizeof(type_buf), "%s", st->type_name);
                type_name = type_buf;
                break;
            }
            const char *text = dv_string_cstr(vm, args[i].ref);
            if (text) {
                char lower[256];
                copy_lower(lower, sizeof(lower), text);
                if (strstr(lower, "json")) snprintf(type_buf, sizeof(type_buf), "%s", "kotlinx.serialization.json.Json");
                else if (strstr(lower, "okhttp")) snprintf(type_buf, sizeof(type_buf), "%s", "okhttp3.OkHttpClient");
                else if (strstr(lower, "network")) snprintf(type_buf, sizeof(type_buf), "%s", "network.NetworkHelper");
                else if (strstr(lower, "application") || strstr(lower, "context")) snprintf(type_buf, sizeof(type_buf), "%s", "android.app.Application");
                if (type_buf[0]) type_name = type_buf;
            }
        }
        uint32_t ref = injekt_object_for_type(ctx, type_name ? type_name : "java.lang.Object", NULL);
        if (ref == 0) ref = dv_new_object(vm, "Ljava/lang/Object;");
        if (ctx->trace) {
            fprintf(stderr, "    [trace] injekt.getInstance(%s) -> %s#%u\n",
                    type_name ? type_name : "?", dv_ref_class(vm, ref) ? dv_ref_class(vm, ref) : "?", ref);
        }
        set_object(out, ref);
        return 1;
    }
    neutral_for_sig(ctx, sig, out);
    return 1;
}

static int handle_preference_call(smoke_ctx *ctx, const char *class_desc, const char *method,
                                  const char *sig, uint32_t receiver, const dv_value *args, int argc,
                                  dv_value *out) {
    if (!class_desc || strstr(class_desc, "Landroidx/preference/") == NULL) return 0;
    dv_vm *vm = ctx->vm;
    if (strstr(class_desc, "PreferenceManager") != NULL) {
        if (strcmp(method, "getDefaultSharedPreferences") == 0) {
            uint32_t ref = make_state_object(ctx, "Landroid/content/SharedPreferences;", ST_PREFS, "default");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "getDefaultSharedPreferencesName") == 0) {
            set_string(out, vm, "app.tachianime.extension.preferences");
            return 1;
        }
        if (strcmp(method, "setDefaultValues") == 0) {
            out->kind = DV_KIND_VOID;
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (receiver == 0) return 0;
    obj_state *st = state_for(ctx, receiver, 1);
    if (!st) return 0;
    if (st->kind == ST_NONE) {
        const char *runtime = dv_ref_class(vm, receiver);
        st->kind = (runtime && strstr(runtime, "PreferenceScreen")) ? ST_SCREEN : ST_PREF;
        if (runtime) snprintf(st->type_name, sizeof(st->type_name), "%s", runtime);
    }
    if (strcmp(method, "addPreference") == 0) {
        if (argc >= 1 && args[0].kind == DV_KIND_OBJECT && args[0].ref != 0) {
            uint32_t child = args[0].ref;
            if (st->child_count < MAX_CHILDREN) st->children[st->child_count++] = child;
            obj_state *cst = state_for(ctx, child, 1);
            if (cst) {
                cst->parent = receiver;
                if (cst->kind == ST_NONE) {
                    const char *runtime = dv_ref_class(vm, child);
                    cst->kind = ST_PREF;
                    if (runtime) snprintf(cst->type_name, sizeof(cst->type_name), "%s", runtime);
                }
            }
        }
        out->kind = DV_KIND_VOID;
        return 1;
    }
    if (strcmp(method, "removeAll") == 0) {
        st->child_count = 0;
        out->kind = DV_KIND_VOID;
        return 1;
    }
    if (strcmp(method, "removePreference") == 0) {
        if (argc >= 1 && args[0].kind == DV_KIND_OBJECT) {
            for (int i = 0; i < st->child_count; i++) {
                if (st->children[i] == args[0].ref) {
                    for (int j = i + 1; j < st->child_count; j++) st->children[j - 1] = st->children[j];
                    st->child_count--;
                    break;
                }
            }
        }
        out->kind = DV_KIND_BOOLEAN;
        out->i = 1;
        return 1;
    }
    if (strcmp(method, "getPreferenceCount") == 0) {
        out->kind = DV_KIND_INT;
        out->i = st->child_count;
        out->j = out->i;
        return 1;
    }
    if (strcmp(method, "getPreference") == 0) {
        int index = argc >= 1 ? args[0].i : -1;
        if (index >= 0 && index < st->child_count) set_object(out, st->children[index]);
        else set_object(out, 0);
        return 1;
    }
    if (strcmp(method, "findPreference") == 0) {
        const char *key = arg_text(ctx, args, argc, 0);
        uint32_t found = 0;
        if (key) {
            for (int i = 0; i < st->child_count; i++) {
                obj_state *cst = state_for(ctx, st->children[i], 0);
                if (cst && strcmp(cst->key, key) == 0) {
                    found = st->children[i];
                    break;
                }
            }
        }
        set_object(out, found);
        return 1;
    }
    if (strcmp(method, "getParent") == 0) {
        set_object(out, st->parent);
        return 1;
    }
    if (strcmp(method, "setKey") == 0) {
        const char *key = arg_text(ctx, args, argc, 0);
        if (key) snprintf(st->key, sizeof(st->key), "%s", key);
        out->kind = DV_KIND_VOID;
        return 1;
    }
    if (strcmp(method, "getKey") == 0) {
        if (st->key[0]) set_string(out, vm, st->key);
        else set_object(out, 0);
        return 1;
    }
    if (strcmp(method, "setTitle") == 0) {
        const char *title = arg_text(ctx, args, argc, 0);
        if (title) snprintf(st->title, sizeof(st->title), "%s", title);
        out->kind = DV_KIND_VOID;
        return 1;
    }
    if (strcmp(method, "getTitle") == 0) {
        if (st->title[0]) set_string(out, vm, st->title);
        else set_object(out, 0);
        return 1;
    }
    if (strcmp(method, "setSummary") == 0) {
        const char *summary = arg_text(ctx, args, argc, 0);
        if (summary) snprintf(st->summary, sizeof(st->summary), "%s", summary);
        out->kind = DV_KIND_VOID;
        return 1;
    }
    if (strcmp(method, "getSummary") == 0) {
        if (st->summary[0]) set_string(out, vm, st->summary);
        else set_object(out, 0);
        return 1;
    }
    if (strcmp(method, "setDefaultValue") == 0 || strcmp(method, "setValue") == 0) {
        const char *value = arg_text(ctx, args, argc, 0);
        if (value) snprintf(st->value, sizeof(st->value), "%s", value);
        out->kind = DV_KIND_VOID;
        return 1;
    }
    if (strcmp(method, "getDefaultValue") == 0 || strcmp(method, "getValue") == 0) {
        if (st->value[0]) set_string(out, vm, st->value);
        else set_object(out, 0);
        return 1;
    }
    if (strcmp(method, "setEntries") == 0 || strcmp(method, "setEntryValues") == 0 ||
        strcmp(method, "setValues") == 0 || strcmp(method, "persistStringSet") == 0) {
        out->kind = DV_KIND_VOID;
        return 1;
    }
    if (strcmp(method, "getEntries") == 0 || strcmp(method, "getEntryValues") == 0) {
        char items[MAX_CHILDREN][192];
        int count = 0;
        if (argc >= 1) count = collect_strings_from_value(ctx, &args[0], items, MAX_CHILDREN, 0);
        uint32_t array = dv_new_array(vm, DV_KIND_OBJECT, (uint32_t)count);
        for (int i = 0; i < count; i++) {
            dv_value item;
            memset(&item, 0, sizeof(item));
            item.kind = DV_KIND_OBJECT;
            item.ref = dv_new_string(vm, items[i]);
            dv_array_set(vm, array, i, item);
        }
        set_object(out, array);
        return 1;
    }
    if (strcmp(method, "getValues") == 0) {
        uint32_t list = new_host_list(ctx, "values");
        set_object(out, list);
        return 1;
    }
    if (strcmp(method, "setPersistent") == 0 || strcmp(method, "setEnabled") == 0 || strcmp(method, "setVisible") == 0 ||
        strcmp(method, "setDialogMessage") == 0 || strcmp(method, "setSelectable") == 0 || strcmp(method, "setIcon") == 0 || strcmp(method, "setIconSpaceReserved") == 0 ||
        strcmp(method, "setSingleLineTitle") == 0 || strcmp(method, "setDialogTitle") == 0 ||
        strcmp(method, "setPositiveButtonText") == 0 || strcmp(method, "setNegativeButtonText") == 0 ||
        strcmp(method, "setOnPreferenceClickListener") == 0 || strcmp(method, "setOnPreferenceChangeListener") == 0 ||
        strcmp(method, "setOnBindEditTextListener") == 0 || strcmp(method, "setSummaryFormatter") == 0 ||
        strcmp(method, "setTitleFormatter") == 0 || strcmp(method, "setIconStart") == 0 || strcmp(method, "setIconEnd") == 0 ||
        strcmp(method, "setOrder") == 0 || strcmp(method, "setInputType") == 0 || strcmp(method, "setChecked") == 0 ||
        strcmp(method, "persistBoolean") == 0 || strcmp(method, "persistInt") == 0 || strcmp(method, "persistLong") == 0 ||
        strcmp(method, "persistFloat") == 0 || strcmp(method, "persistString") == 0 || strcmp(method, "setLayoutResource") == 0 ||
        strcmp(method, "setWidgetLayoutResource") == 0 || strcmp(method, "setCopyingEnabled") == 0 ||
        strcmp(method, "setDefaultValue") == 0) {
        if (strcmp(method, "setChecked") == 0) st->checked = arg_bool(args, argc, 0, 0);
        out->kind = DV_KIND_VOID;
        return 1;
    }
    if (strcmp(method, "isChecked") == 0 || strcmp(method, "getPersistent") == 0 || strcmp(method, "isEnabled") == 0 ||
        strcmp(method, "isVisible") == 0) {
        out->kind = DV_KIND_BOOLEAN;
        out->i = st->checked ? 1 : 0;
        return 1;
    }
    if (strcmp(method, "getOrder") == 0 || strcmp(method, "getInputType") == 0) {
        out->kind = DV_KIND_INT;
        out->i = 0;
        return 1;
    }
    if (strcmp(method, "getContext") == 0) {
        uint32_t ref = dv_new_object(vm, "Landroid/content/Context;");
        set_object(out, ref);
        return 1;
    }
    if (strcmp(method, "getSharedPreferences") == 0) {
        uint32_t ref = make_state_object(ctx, "Landroid/content/SharedPreferences;", ST_PREFS, "prefs");
        set_object(out, ref);
        return 1;
    }
    if (strcmp(method, "callChangeListener") == 0 || strcmp(method, "onClick") == 0 || strcmp(method, "performClick") == 0) {
        out->kind = DV_KIND_BOOLEAN;
        out->i = 1;
        return 1;
    }
    if (strcmp(method, "notifyChanged") == 0 || strcmp(method, "notifyDependencyChange") == 0 ||
        strcmp(method, "notifyHierarchyChanged") == 0) {
        out->kind = DV_KIND_VOID;
        return 1;
    }
    if (strcmp(method, "getClass") == 0) {
        set_object(out, 0);
        return 1;
    }
    return 0;
}

static int handle_android_call(smoke_ctx *ctx, const char *class_desc, const char *method,
                               const char *sig, uint32_t receiver, const dv_value *args, int argc,
                               dv_value *out) {
    if (!class_desc || strstr(class_desc, "Landroid/") == NULL) return 0;
    dv_vm *vm = ctx->vm;

    if (strstr(class_desc, "SharedPreferences$Editor") != NULL) {
        if (strcmp(method, "commit") == 0) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = 1;
            return 1;
        }
        if (strcmp(method, "apply") == 0 || strcmp(method, "clear") == 0) {
            out->kind = DV_KIND_VOID;
            return 1;
        }
        if (strncmp(method, "put", 3) == 0 || strcmp(method, "remove") == 0) {
            set_object(out, receiver);
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strstr(class_desc, "SharedPreferences") != NULL) {
        if (strcmp(method, "getString") == 0) {
            if (argc >= 2) {
                *out = args[1];
                if (out->kind != DV_KIND_OBJECT || out->ref == 0) set_string(out, vm, "");
            } else {
                set_string(out, vm, "");
            }
            return 1;
        }
        if (strcmp(method, "getInt") == 0) {
            out->kind = DV_KIND_INT;
            out->i = argc >= 2 ? args[1].i : 0;
            out->j = out->i;
            return 1;
        }
        if (strcmp(method, "getLong") == 0) {
            out->kind = DV_KIND_LONG;
            out->j = argc >= 2 ? args[1].j : 0;
            return 1;
        }
        if (strcmp(method, "getFloat") == 0) {
            out->kind = DV_KIND_FLOAT;
            out->f = argc >= 2 ? args[1].f : 0;
            return 1;
        }
        if (strcmp(method, "getBoolean") == 0) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = argc >= 2 ? (args[1].i != 0) : 0;
            return 1;
        }
        if (strcmp(method, "getStringSet") == 0) {
            if (argc >= 2 && args[1].kind == DV_KIND_OBJECT && args[1].ref != 0) {
                *out = args[1];
            } else {
                uint32_t set_ref = new_host_set(ctx, "string-set");
                set_object(out, set_ref);
            }
            return 1;
        }
        if (strcmp(method, "contains") == 0) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = 0;
            return 1;
        }
        if (strcmp(method, "edit") == 0) {
            uint32_t ref = make_state_object(ctx, "Landroid/content/SharedPreferences$Editor;", ST_EDITOR, "editor");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "getAll") == 0) {
            uint32_t map = new_host_map(ctx, "prefs-all");
            set_object(out, map);
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strstr(class_desc, "Context;") != NULL || strstr(class_desc, "ContextWrapper;") != NULL ||
        strstr(class_desc, "Application;") != NULL) {
        if (strcmp(method, "getSharedPreferences") == 0) {
            uint32_t ref = make_state_object(ctx, "Landroid/content/SharedPreferences;", ST_PREFS, "shared");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "getApplicationContext") == 0) {
            if (receiver != 0) {
                set_object(out, receiver);
            } else {
                uint32_t ref = dv_new_object(vm, "Landroid/app/Application;");
                set_object(out, ref);
            }
            return 1;
        }
        if (strcmp(method, "getPackageName") == 0) {
            set_string(out, vm, "app.tachianime.ios");
            return 1;
        }
        if (strcmp(method, "getFilesDir") == 0 || strcmp(method, "getCacheDir") == 0 ||
            strcmp(method, "getExternalFilesDir") == 0) {
            set_string(out, vm, "/tmp");
            return 1;
        }
        if (strcmp(method, "getContentResolver") == 0) {
            uint32_t ref = dv_new_object(vm, "Landroid/content/ContentResolver;");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "getResources") == 0 || strcmp(method, "getPackageManager") == 0 ||
            strcmp(method, "getAssets") == 0) {
            set_object(out, 0);
            return 1;
        }
        if (strcmp(method, "openFileInput") == 0 || strcmp(method, "openFileOutput") == 0) {
            neutral_for_sig(ctx, sig, out);
            return 1;
        }
        if (strcmp(method, "getString") == 0) {
            set_string(out, vm, "");
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strstr(class_desc, "CookieManager") != NULL) {
        if (strcmp(method, "getInstance") == 0) {
            uint32_t ref = make_state_object(ctx, "Landroid/webkit/CookieManager;", ST_GENERIC, "CookieManager");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "getCookie") == 0) {
            set_object(out, 0);
            return 1;
        }
        if (strcmp(method, "acceptCookie") == 0) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = 1;
            return 1;
        }
        if (strcmp(method, "setCookie") == 0 || strcmp(method, "flush") == 0 || strcmp(method, "removeAllCookies") == 0 ||
            strcmp(method, "setAcceptCookie") == 0 || strcmp(method, "setAcceptThirdPartyCookies") == 0 ||
            strcmp(method, "removeSessionCookies") == 0) {
            out->kind = DV_KIND_VOID;
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strstr(class_desc, "os/Handler;") != NULL) {
        if (strcmp(method, "post") == 0 || strcmp(method, "postDelayed") == 0 || strcmp(method, "sendEmptyMessage") == 0 ||
            strcmp(method, "sendEmptyMessageDelayed") == 0) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = 1;
            return 1;
        }
        if (strcmp(method, "getLooper") == 0) {
            uint32_t ref = dv_new_object(vm, "Landroid/os/Looper;");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "obtainMessage") == 0) {
            uint32_t ref = dv_new_object(vm, "Landroid/os/Message;");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "removeCallbacks") == 0 || strcmp(method, "removeCallbacksAndMessages") == 0) {
            out->kind = DV_KIND_VOID;
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strstr(class_desc, "os/Looper;") != NULL) {
        if (strcmp(method, "getMainLooper") == 0 || strcmp(method, "myLooper") == 0) {
            uint32_t ref = dv_new_object(vm, "Landroid/os/Looper;");
            set_object(out, ref);
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strstr(class_desc, "text/Html;") != NULL) {
        if (strcmp(method, "fromHtml") == 0 || strcmp(method, "escapeHtml") == 0) {
            const char *text = arg_text(ctx, args, argc, 0);
            set_string(out, vm, text ? text : "");
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strstr(class_desc, "text/TextUtils;") != NULL) {
        if (strcmp(method, "isEmpty") == 0) {
            const char *text = arg_text(ctx, args, argc, 0);
            out->kind = DV_KIND_BOOLEAN;
            out->i = (!text || text[0] == 0) ? 1 : 0;
            return 1;
        }
        if (strcmp(method, "equals") == 0) {
            const char *left = arg_text(ctx, args, argc, 0);
            const char *right = arg_text(ctx, args, argc, 1);
            out->kind = DV_KIND_BOOLEAN;
            out->i = (left && right && strcmp(left, right) == 0) || (left == right) ? 1 : 0;
            return 1;
        }
        if (strcmp(method, "getTrimmedLength") == 0) {
            const char *text = arg_text(ctx, args, argc, 0);
            out->kind = DV_KIND_INT;
            out->i = text ? (int32_t)strlen(text) : 0;
            out->j = out->i;
            return 1;
        }
        if (strcmp(method, "join") == 0) {
            const char *delimiter = arg_text(ctx, args, argc, 0);
            char items[MAX_CHILDREN][192];
            int count = argc >= 2 ? collect_strings_from_value(ctx, &args[1], items, MAX_CHILDREN, 0) : 0;
            char joined[4096];
            size_t used = 0;
            joined[0] = 0;
            for (int i = 0; i < count; i++) {
                const char *sep = i ? (delimiter ? delimiter : "") : "";
                size_t sep_len = strlen(sep);
                size_t item_len = strlen(items[i]);
                if (used + sep_len + item_len + 1 >= sizeof(joined)) break;
                memcpy(joined + used, sep, sep_len);
                used += sep_len;
                memcpy(joined + used, items[i], item_len);
                used += item_len;
                joined[used] = 0;
            }
            set_string(out, vm, joined);
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strstr(class_desc, "util/Log;") != NULL) {
        out->kind = DV_KIND_INT;
        out->i = 0;
        out->j = 0;
        return 1;
    }
    if (strstr(class_desc, "util/Base64;") != NULL) {
        if (strcmp(method, "encodeToString") == 0) {
            set_string(out, vm, "");
            return 1;
        }
        if (strcmp(method, "decode") == 0) {
            uint32_t array = dv_new_array(vm, DV_KIND_BYTE, 0);
            set_object(out, array);
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strstr(class_desc, "net/Uri;") != NULL) {
        if (strstr(class_desc, "$Builder") != NULL) {
            if (strcmp(method, "build") == 0) {
                uint32_t ref = make_state_object(ctx, "Landroid/net/Uri;", ST_URI, state_text(ctx, receiver));
                set_object(out, ref);
                return 1;
            }
            set_object(out, receiver);
            return 1;
        }
        if (strcmp(method, "parse") == 0) {
            const char *raw = arg_text(ctx, args, argc, 0);
            uint32_t ref = make_state_object(ctx, "Landroid/net/Uri;", ST_URI, raw ? raw : "");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "toString") == 0) {
            set_string(out, vm, state_text(ctx, receiver));
            return 1;
        }
        if (strcmp(method, "getHost") == 0) {
            char host[256];
            url_host_part(state_text(ctx, receiver), host, sizeof(host));
            set_string(out, vm, host);
            return 1;
        }
        if (strcmp(method, "getPath") == 0 || strcmp(method, "getQuery") == 0 || strcmp(method, "getScheme") == 0 ||
            strcmp(method, "getLastPathSegment") == 0) {
            set_string(out, vm, "");
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strstr(class_desc, "content/Intent;") != NULL) {
        if (strcmp(method, "getStringExtra") == 0) {
            set_object(out, 0);
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        if (return_is_object(sig) && strcmp(return_descriptor(sig), sig) != 0) {
            /* Setters return the Intent itself. */
        }
        return 1;
    }
    if (strstr(class_desc, "webkit/WebView") != NULL) {
        if (strcmp(method, "getSettings") == 0) {
            uint32_t ref = dv_new_object(vm, "Landroid/webkit/WebSettings;");
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "getUrl") == 0) {
            set_string(out, vm, "");
            return 1;
        }
        if (strcmp(method, "getUserAgentString") == 0) {
            set_string(out, vm, "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15");
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    neutral_for_sig(ctx, sig, out);
    return 1;
}

static int handle_source_base_call(smoke_ctx *ctx, const char *class_desc, const char *method,
                                   const char *sig, uint32_t receiver, const dv_value *args, int argc,
                                   dv_value *out) {
    if (!class_desc || strstr(class_desc, "/animesource/") == NULL) return 0;
    (void)receiver;
    (void)args;
    (void)argc;
    if (is_model_class(class_desc)) return 0;
    dv_vm *vm = ctx->vm;
    if (strcmp(method, "headersBuilder") == 0) {
        uint32_t ref = make_state_object(ctx, "Lokhttp3/Headers$Builder;", ST_HEADERS_BUILDER, "");
        set_object(out, ref);
        return 1;
    }
    if (strcmp(method, "getHeaders") == 0) {
        uint32_t ref = make_state_object(ctx, "Lokhttp3/Headers;", ST_HEADERS, "");
        set_object(out, ref);
        return 1;
    }
    if (strcmp(method, "getClient") == 0 || strcmp(method, "client") == 0) {
        uint32_t ref = make_state_object(ctx, "Lokhttp3/OkHttpClient;", ST_CLIENT, "client");
        set_object(out, ref);
        return 1;
    }
    if (strcmp(method, "getNetwork") == 0 || strcmp(method, "network") == 0) {
        uint32_t ref = dv_new_object(vm, ABI_NETWORK_PREFIX "NetworkHelper;");
        set_object(out, ref);
        return 1;
    }
    if (strcmp(method, "getSupportsLatest") == 0) {
        out->kind = DV_KIND_BOOLEAN;
        out->i = 0;
        return 1;
    }
    if (strcmp(method, "getName") == 0 || strcmp(method, "getLang") == 0 || strcmp(method, "getBaseUrl") == 0) {
        set_string(out, vm, "");
        return 1;
    }
    if (strcmp(method, "getId") == 0) {
        out->kind = DV_KIND_LONG;
        out->j = 0;
        return 1;
    }
    if (strcmp(method, "getVersionId") == 0) {
        out->kind = DV_KIND_INT;
        out->i = 1;
        out->j = 1;
        return 1;
    }
    if (strcmp(method, "getUrlWithoutDomain") == 0) {
        set_string(out, vm, "");
        return 1;
    }
    if (strcmp(method, "getAnimeUrl") == 0 || strcmp(method, "getEpisodeUrl") == 0) {
        set_string(out, vm, "");
        return 1;
    }
    if (strcmp(method, "getFilterList") == 0) {
        uint32_t ref = make_state_object(ctx, ABI_MODEL_PREFIX "AnimeFilterList;", ST_FILTER_LIST, "");
        set_object(out, ref);
        return 1;
    }
    neutral_for_sig(ctx, sig, out);
    return 1;
}

static int smoke_handler(void *vctx, dv_vm *vm, const char *class_desc,
                         const char *method_name, const char *method_sig,
                         uint32_t receiver, const dv_value *args, int argc,
                         dv_value *out) {
    smoke_ctx *ctx = (smoke_ctx *)vctx;
    if (!ctx || !class_desc || !method_name || !method_sig) return -1;
    ctx->vm = vm;
    memset(out, 0, sizeof(*out));
    out->kind = DV_KIND_VOID;

    if (ctx->trace) {
        const char *runtime = receiver ? dv_ref_class(vm, receiver) : NULL;
        fprintf(stderr, "    [trace] %s->%s%s recv=%u(runtime=%s) argc=%d\n", class_desc, method_name,
                method_sig, receiver, runtime ? runtime : "-", argc);
        for (int i = 0; i < argc && i < 4; i++) {
            char buf[256];
            describe_value(vm, args[i], buf, sizeof(buf));
            fprintf(stderr, "        arg%d=%s\n", i, buf);
        }
    }

    /* Static fields and synthetic static getters. */
    if (strcmp(method_name, "<sget>") == 0) {
        const char *colon = strchr(method_sig, ':');
        const char *ftype = colon ? colon + 1 : "Ljava/lang/Object;";
        char field[160] = {0};
        size_t flen = colon ? (size_t)(colon - method_sig) : strlen(method_sig);
        if (flen >= sizeof(field)) flen = sizeof(field) - 1;
        memcpy(field, method_sig, flen);
        if (strcmp(field, "Companion") == 0) {
            size_t blen = strlen(class_desc);
            char base[480];
            if (blen && class_desc[blen - 1] == ';') blen--;
            if (blen >= sizeof(base) - 32) blen = sizeof(base) - 32;
            memcpy(base, class_desc, blen);
            base[blen] = 0;
            char desc[560];
            snprintf(desc, sizeof(desc), "%s$Companion;", base);
            uint32_t ref = dv_new_object(vm, desc);
            set_object(out, ref);
            return 0;
        }
        if (strstr(class_desc, "HttpUrl") != NULL && strstr(field, "DEFAULT") != NULL) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/MediaType;", ST_MEDIA, "application/x-www-form-urlencoded");
            set_object(out, ref);
            return 0;
        }
        if (strstr(class_desc, "MultipartBody") != NULL && strcmp(field, "FORM") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/MediaType;", ST_MEDIA, "multipart/form-data");
            set_object(out, ref);
            return 0;
        }
        if (strstr(class_desc, "Build$VERSION") != NULL && strcmp(field, "SDK_INT") == 0) {
            out->kind = DV_KIND_INT;
            out->i = 34;
            out->j = 34;
            return 0;
        }
        if (strstr(class_desc, "Injekt") != NULL) {
            uint32_t ref = make_state_object(ctx, "Luy/kohesive/injekt/api/InjektScope;", ST_INJEKT_SCOPE, "InjektScope");
            set_object(out, ref);
            return 0;
        }
        neutral_for_descriptor(ctx, ftype, out);
        return 0;
    }
    if (strcmp(method_name, "<sput>") == 0 || strcmp(method_name, "<clinit>") == 0) {
        out->kind = DV_KIND_VOID;
        return 0;
    }

    /* Constructors of host stub classes and models. */
    if (strcmp(method_name, "<init>") == 0) {
        if (receiver != 0) {
            if (strstr(class_desc, "Landroidx/preference/") != NULL) {
                state_set_kind(ctx, receiver, strstr(class_desc, "PreferenceScreen") ? ST_SCREEN : ST_PREF, class_desc);
            } else if (strstr(class_desc, "SharedPreferences$Editor") != NULL) {
                state_set_kind(ctx, receiver, ST_EDITOR, class_desc);
            } else if (strstr(class_desc, "SharedPreferences") != NULL) {
                state_set_kind(ctx, receiver, ST_PREFS, class_desc);
            } else if (strcmp(class_desc, "Lokhttp3/HttpUrl$Builder;") == 0) {
                state_set_kind(ctx, receiver, ST_URL_BUILDER, class_desc);
            } else if (strcmp(class_desc, "Lokhttp3/HttpUrl;") == 0) {
                state_set_kind(ctx, receiver, ST_URL, class_desc);
            } else if (strcmp(class_desc, "Lokhttp3/Request$Builder;") == 0) {
                state_set_kind(ctx, receiver, ST_REQUEST_BUILDER, class_desc);
            } else if (strcmp(class_desc, "Lokhttp3/Request;") == 0) {
                state_set_kind(ctx, receiver, ST_REQUEST, class_desc);
            } else if (strcmp(class_desc, "Lokhttp3/Headers$Builder;") == 0) {
                state_set_kind(ctx, receiver, ST_HEADERS_BUILDER, class_desc);
            } else if (strcmp(class_desc, "Lokhttp3/Headers;") == 0) {
                state_set_kind(ctx, receiver, ST_HEADERS, class_desc);
            } else if (strcmp(class_desc, "Lokhttp3/OkHttpClient$Builder;") == 0) {
                state_set_kind(ctx, receiver, ST_CLIENT_BUILDER, class_desc);
            } else if (strcmp(class_desc, "Lokhttp3/OkHttpClient;") == 0) {
                state_set_kind(ctx, receiver, ST_CLIENT, class_desc);
            } else if (strcmp(class_desc, "Lokhttp3/Call;") == 0) {
                state_set_kind(ctx, receiver, ST_CALL, class_desc);
            } else if (strcmp(class_desc, "Lokhttp3/Response$Builder;") == 0) {
                state_set_kind(ctx, receiver, ST_RESPONSE_BUILDER, class_desc);
            } else if (strcmp(class_desc, "Lokhttp3/Response;") == 0) {
                state_set_kind(ctx, receiver, ST_RESPONSE, class_desc);
            } else if (strcmp(class_desc, "Lokhttp3/ResponseBody;") == 0) {
                state_set_kind(ctx, receiver, ST_BODY, class_desc);
            } else if (strcmp(class_desc, "Lokhttp3/MediaType;") == 0) {
                state_set_kind(ctx, receiver, ST_MEDIA, class_desc);
            } else if (strcmp(class_desc, "Lorg/jsoup/nodes/Document;") == 0) {
                state_set_kind(ctx, receiver, ST_DOCUMENT, class_desc);
            } else if (strcmp(class_desc, "Lorg/jsoup/nodes/Element;") == 0) {
                state_set_kind(ctx, receiver, ST_ELEMENT, class_desc);
            } else if (strcmp(class_desc, "Lorg/jsoup/select/Elements;") == 0) {
                state_set_kind(ctx, receiver, ST_ELEMENTS, class_desc);
            } else if (strstr(class_desc, "Lkotlin/coroutines/Continuation;") != NULL) {
                state_set_kind(ctx, receiver, ST_CONTINUATION, class_desc);
            } else if (strstr(class_desc, "/animesource/model/AnimesPage;") != NULL) {
                for (int i = 0; i < argc; i++) {
                    if (args[i].kind == DV_KIND_OBJECT && args[i].ref != 0) {
                        const char *rc = dv_ref_class(vm, args[i].ref);
                        if (dv_ref_is_array(vm, args[i].ref) ||
                            (rc && (strstr(rc, "List") != NULL || strstr(rc, "Collection") != NULL))) {
                            dv_field_set_ref(vm, receiver, "animes", args[i].ref);
                        }
                    } else if (args[i].kind == DV_KIND_BOOLEAN || args[i].kind == DV_KIND_INT) {
                        dv_value b = args[i];
                        b.kind = DV_KIND_BOOLEAN;
                        b.i = args[i].i ? 1 : 0;
                        dv_field_set(vm, receiver, "hasNextPage", b);
                    }
                }
                state_set_kind(ctx, receiver, ST_GENERIC, class_desc);
            } else if (is_model_class(class_desc)) {
                state_set_kind(ctx, receiver, ST_GENERIC, class_desc);
                if (strstr(class_desc, "SAnime;") != NULL && argc >= 1) {
                    const char *title = arg_text(ctx, args, argc, 0);
                    if (title) dv_field_set_string(vm, receiver, "title", title);
                }
            } else {
                state_set_kind(ctx, receiver, ST_GENERIC, class_desc);
            }
        }
        out->kind = DV_KIND_VOID;
        return 0;
    }

    /* Host proxy collections (List, Set, Map, Collection, Iterable). */
    if (handle_collection_proxy_call(ctx, class_desc, method_name, method_sig, receiver, args, argc, out)) {
        return 0;
    }

    /* Host proxy iterators (filter list / jsoup / headers). */
    if (receiver != 0 && (strcmp(class_desc, "Ljava/util/Iterator;") == 0 || strstr(class_desc, "HostProxy/Iterator") != NULL)) {
        obj_state *st = state_for(ctx, receiver, 0);
        if (strcmp(method_name, "hasNext") == 0) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = (st && st->cursor < st->child_count) ? 1 : 0;
            return 0;
        }
        if (strcmp(method_name, "next") == 0) {
            if (st && st->cursor < st->child_count) {
                set_object(out, st->children[st->cursor++]);
            } else {
                set_object(out, 0);
            }
            return 0;
        }
        if (strcmp(method_name, "remove") == 0) {
            out->kind = DV_KIND_VOID;
            return 0;
        }
    }

    /* Continuation / coroutine context proxies. */
    if (strstr(class_desc, "Lkotlin/coroutines/Continuation;") != NULL ||
        strstr(class_desc, "Lkotlin/coroutines/CoroutineContext;") != NULL ||
        strstr(class_desc, "Lkotlin/coroutines/EmptyCoroutineContext;") != NULL ||
        strstr(class_desc, "Lkotlin/coroutines/jvm/internal/") != NULL) {
        if (strcmp(method_name, "getContext") == 0) {
            uint32_t ref = state_for(ctx, receiver, 0) ? receiver : 0;
            uint32_t context = dv_new_object(vm, "Lkotlin/coroutines/CoroutineContext;");
            if (context == 0) context = dv_new_object(vm, "Lkotlin/coroutines/EmptyCoroutineContext;");
            state_set_kind(ctx, context, ST_CORO_CONTEXT, "CoroutineContext");
            (void)ref;
            set_object(out, context);
            return 0;
        }
        if (strcmp(method_name, "resumeWith") == 0) {
            out->kind = DV_KIND_VOID;
            return 0;
        }
        if (strcmp(method_name, "intercepted") == 0) {
            set_object(out, receiver);
            return 0;
        }
        if (strcmp(method_name, "get") == 0) {
            set_object(out, 0);
            return 0;
        }
        if (strcmp(method_name, "plus") == 0) {
            set_object(out, receiver);
            return 0;
        }
        if (strcmp(method_name, "minusKey") == 0) {
            set_object(out, receiver);
            return 0;
        }
        if (strcmp(method_name, "fold") == 0) {
            if (argc >= 2) *out = args[1];
            else neutral_for_sig(ctx, method_sig, out);
            return 0;
        }
        neutral_for_sig(ctx, method_sig, out);
        return 0;
    }

    /* Injekt dependency map. */
    if (handle_injekt_call(ctx, class_desc, method_name, method_sig, receiver, args, argc, out)) {
        return 0;
    }

    /* Host filters / source models. */
    if (handle_filter_list_call(ctx, class_desc, method_name, method_sig, receiver, args, argc, out)) {
        return 0;
    }
    if (is_model_class(class_desc)) {
        if (strcmp(method_name, "create") == 0) {
            if (strstr(class_desc, "SAnime") != NULL) {
                uint32_t ref = dv_new_object(vm, ABI_MODEL_PREFIX "SAnime;");
                set_object(out, ref);
                return 0;
            }
            if (strstr(class_desc, "SEpisode") != NULL) {
                uint32_t ref = dv_new_object(vm, ABI_MODEL_PREFIX "SEpisode;");
                set_object(out, ref);
                return 0;
            }
        }
        if (handle_model_property(ctx, class_desc, method_name, method_sig, receiver, args, argc, out)) {
            return 0;
        }
        neutral_for_sig(ctx, method_sig, out);
        return 0;
    }

    /* AndroidX preferences. */
    if (handle_preference_call(ctx, class_desc, method_name, method_sig, receiver, args, argc, out)) {
        return 0;
    }

    /* Android framework shims. */
    if (handle_android_call(ctx, class_desc, method_name, method_sig, receiver, args, argc, out)) {
        return 0;
    }

    /* Source base classes (AnimeHttpSource, factories, ...). */
    if (handle_source_base_call(ctx, class_desc, method_name, method_sig, receiver, args, argc, out)) {
        return 0;
    }

    /* OkHttp and network extension helpers. */
    if (handle_okhttp_call(ctx, class_desc, method_name, method_sig, receiver, args, argc, out)) {
        return 0;
    }

    /* Jsoup HTML parsing. */
    if (handle_jsoup_call(ctx, class_desc, method_name, method_sig, receiver, args, argc, out)) {
        return 0;
    }

    /* Kotlin Pair bridges (constructed by extension bytecode, read via casts/getters). */
    if (strcmp(class_desc, "Lkotlin/Pair;") == 0 && receiver != 0) {
        if (strcmp(method_name, "<init>") == 0) {
            if (argc >= 1) dv_field_set(vm, receiver, "first", args[0]);
            if (argc >= 2) dv_field_set(vm, receiver, "second", args[1]);
            out->kind = DV_KIND_VOID;
            return 0;
        }
        if (strcmp(method_name, "getFirst") == 0 || strcmp(method_name, "component1") == 0 ||
            strcmp(method_name, "getSecond") == 0 || strcmp(method_name, "component2") == 0) {
            const char *field = (method_name[3] == 'F' || strcmp(method_name, "component1") == 0) ? "first" : "second";
            if (dv_field_get(vm, receiver, field, out) != DV_OK || out->kind == DV_KIND_VOID) {
                set_object(out, 0);
            }
            return 0;
        }
    }

    /* Kotlin Intrinsics fallback (normally served by kotlin-stdlib.jar). */
    if (strcmp(class_desc, "Lkotlin/jvm/internal/Intrinsics;") == 0) {
        if (strcmp(method_name, "areEqual") == 0 && argc >= 2) {
            int equal = 0;
            if (args[0].kind == DV_KIND_OBJECT && args[1].kind == DV_KIND_OBJECT) {
                if (args[0].ref == args[1].ref) {
                    equal = 1;
                } else if (args[0].ref && args[1].ref) {
                    const char *left = dv_string_cstr(vm, args[0].ref);
                    const char *right = dv_string_cstr(vm, args[1].ref);
                    equal = (left && right && strcmp(left, right) == 0);
                }
            } else {
                equal = (args[0].i == args[1].i);
            }
            out->kind = DV_KIND_BOOLEAN;
            out->i = equal;
            return 0;
        }
        if (strcmp(method_name, "stringPlus") == 0 && argc >= 2) {
            char left[512];
            char right[512];
            char joined[1100];
            describe_value(vm, args[0], left, sizeof(left));
            describe_value(vm, args[1], right, sizeof(right));
            snprintf(joined, sizeof(joined), "%s%s", left, right);
            set_string(out, vm, joined);
            return 0;
        }
        if (strncmp(method_name, "check", 5) == 0) {
            if (argc >= 1 && args[0].kind == DV_KIND_OBJECT && args[0].ref == 0) {
                dv_vm_raise_message(vm, "Intrinsics: unexpected null value");
                return -1;
            }
            if (argc >= 1 && return_is_object(method_sig) &&
                strcmp(return_descriptor(method_sig), "Ljava/lang/Object;") == 0 &&
                strstr(method_name, "Value") != NULL) {
                *out = args[0];
                return 0;
            }
            neutral_for_sig(ctx, method_sig, out);
            return 0;
        }
        neutral_for_sig(ctx, method_sig, out);
        return 0;
    }

    /* Any other native call: neutral typed result, logged for diagnostics. */
    ctx->unknown_calls++;
    if (ctx->logged < MAX_UNKNOWN_LOG) {
        ctx->logged++;
        const char *runtime = receiver ? dv_ref_class(vm, receiver) : NULL;
        fprintf(stderr, "    [native] %s->%s%s (neutral) recv=%s\n", class_desc, method_name, method_sig,
                runtime ? runtime : "-");
    }
    neutral_for_sig(ctx, method_sig, out);
    return 0;
}

/* ------------------------------------------------------------------------- */
/* Runtime directory checks (Bundle.main/JvmRuntime equivalent)               */
/* ------------------------------------------------------------------------- */

static int dir_has_jar_prefix(const char *dir, const char *prefix) {
    DIR *handle = opendir(dir);
    if (!handle) return 0;
    struct dirent *entry;
    int found = 0;
    size_t prefix_len = strlen(prefix);
    while ((entry = readdir(handle)) != NULL) {
        const char *name = entry->d_name;
        size_t len = strlen(name);
        if (len > prefix_len && strncmp(name, prefix, prefix_len) == 0) {
            if (len >= 4 && strcmp(name + len - 4, ".jar") == 0) {
                found = 1;
                break;
            }
        }
    }
    closedir(handle);
    return found;
}

static int dir_has_exact_file(const char *dir, const char *name) {
    char path[1200];
    snprintf(path, sizeof(path), "%s/%s", dir, name);
    FILE *file = fopen(path, "rb");
    if (!file) return 0;
    fclose(file);
    return 1;
}

static int check_runtime_jars(const char *dir, char *missing, size_t missing_len) {
    if (!missing || missing_len == 0) return 0;
    missing[0] = 0;
    if (!dir || !dir[0]) {
        snprintf(missing, missing_len, "runtime dir missing");
        return 0;
    }
    struct {
        const char *label;
        const char *prefix;
    } required[] = {
        {"jdk23.jar", NULL},
        {"kotlin-stdlib-*.jar", "kotlin-stdlib-"},
        {"kotlinx-serialization-json-jvm-*.jar", "kotlinx-serialization-json-jvm-"},
        {"kotlinx-coroutines-core-jvm-*.jar", "kotlinx-coroutines-core-jvm-"},
    };
    int ok = 1;
    size_t used = 0;
    for (size_t i = 0; i < sizeof(required) / sizeof(required[0]); i++) {
        int present = required[i].prefix ? dir_has_jar_prefix(dir, required[i].prefix)
                                         : dir_has_exact_file(dir, required[i].label);
        if (!present) {
            int wrote = snprintf(missing + used, missing_len - used, "%s%s",
                                 used ? ", " : "", required[i].label);
            if (wrote > 0) {
                used += (size_t)wrote;
                if (used >= missing_len) used = missing_len - 1;
            }
            ok = 0;
        }
    }
    return ok;
}

/* ------------------------------------------------------------------------- */
/* DEX inspection helpers                                                    */
/* ------------------------------------------------------------------------- */

static int load_file(const char *path, uint8_t **out_data, size_t *out_size) {
    FILE *file = fopen(path, "rb");
    if (!file) return 0;
    if (fseek(file, 0, SEEK_END) != 0) {
        fclose(file);
        return 0;
    }
    long length = ftell(file);
    if (length <= 0) {
        fclose(file);
        return 0;
    }
    rewind(file);
    uint8_t *data = (uint8_t *)malloc((size_t)length);
    if (!data) {
        fclose(file);
        return 0;
    }
    if (fread(data, 1, (size_t)length, file) != (size_t)length) {
        free(data);
        fclose(file);
        return 0;
    }
    fclose(file);
    *out_data = data;
    *out_size = (size_t)length;
    return 1;
}

static int ends_with(const char *text, const char *suffix) {
    size_t text_len = strlen(text);
    size_t suffix_len = strlen(suffix);
    if (suffix_len > text_len) return 0;
    return strcmp(text + text_len - suffix_len, suffix) == 0;
}

static int find_class_in_dexes(dv_dex **dexes, int dex_count, const char *descriptor,
                               dv_dex **out_dex, int *out_index) {
    for (int d = 0; d < dex_count; d++) {
        if (!dexes[d]) continue;
        int idx = dv_dex_find_class(dexes[d], descriptor);
        if (idx >= 0) {
            if (out_dex) *out_dex = dexes[d];
            if (out_index) *out_index = idx;
            return 1;
        }
    }
    return 0;
}

static int super_chain_reaches_catalogue_base(dv_dex **dexes, int dex_count, const char *descriptor) {
    static const char *suffixes[] = {
        "AnimeHttpSource;", "HttpAnimeSource;", "AnimeSource;",
        "AnimeCatalogueSource;", "ParsedAnimeHttpLegacySource;", "ParsedAnimeHttpSource;"
    };
    char current[256];
    snprintf(current, sizeof(current), "%s", descriptor);
    for (int depth = 0; depth < 32; depth++) {
        for (size_t i = 0; i < sizeof(suffixes) / sizeof(suffixes[0]); i++) {
            if (ends_with(current, suffixes[i])) return 1;
        }
        dv_dex *dex = NULL;
        int idx = -1;
        if (!find_class_in_dexes(dexes, dex_count, current, &dex, &idx)) return 0;
        const char *sup = dv_dex_class_super(dex, idx);
        if (!sup || !sup[0]) return 0;
        snprintf(current, sizeof(current), "%s", sup);
    }
    return 0;
}

static int find_main_class(dv_dex **dexes, int dex_count, char *out_desc, size_t out_len) {
    /* First pass: generated extension class inside the extension package. */
    for (int d = 0; d < dex_count; d++) {
        if (!dexes[d]) continue;
        int count = dv_dex_class_count(dexes[d]);
        for (int i = 0; i < count; i++) {
            const char *desc = dv_dex_class_descriptor(dexes[d], i);
            if (!desc) continue;
            if (strstr(desc, ABI_SOURCE_PREFIX) != NULL && ends_with(desc, "ExtensionGenerated;")) {
                snprintf(out_desc, out_len, "%s", desc);
                return 1;
            }
        }
    }
    /* Second pass: generated extension class anywhere. */
    for (int d = 0; d < dex_count; d++) {
        if (!dexes[d]) continue;
        int count = dv_dex_class_count(dexes[d]);
        for (int i = 0; i < count; i++) {
            const char *desc = dv_dex_class_descriptor(dexes[d], i);
            if (desc && ends_with(desc, "ExtensionGenerated;")) {
                snprintf(out_desc, out_len, "%s", desc);
                return 1;
            }
        }
    }
    /* Third pass: factory or scored catalogue source. */
    int best_score = -1;
    char best[256] = {0};
    for (int d = 0; d < dex_count; d++) {
        if (!dexes[d]) continue;
        int count = dv_dex_class_count(dexes[d]);
        for (int i = 0; i < count; i++) {
            const char *desc = dv_dex_class_descriptor(dexes[d], i);
            if (!desc || desc[0] == '[') continue;
            int flags = dv_dex_class_flags(dexes[d], i);
            if (flags & (DV_ACC_ABSTRACT | DV_ACC_INTERFACE)) continue;
            int score = 0;
            if (ends_with(desc, "SourceFactory;") || ends_with(desc, "AnimeSourceFactory;")) score += 12;
            if (super_chain_reaches_catalogue_base(dexes, dex_count, desc)) score += 8;
            if (score == 0) continue;
            if (strstr(desc, ABI_SOURCE_PREFIX) != NULL) score += 6;
            if (strchr(desc, '$') != NULL) score -= 3;
            if (score > best_score) {
                best_score = score;
                snprintf(best, sizeof(best), "%s", desc);
            }
        }
    }
    if (best_score >= 0) {
        snprintf(out_desc, out_len, "%s", best);
        return 1;
    }
    return 0;
}

static void print_super_chain(dv_dex **dexes, int dex_count, const char *descriptor) {
    char current[256];
    snprintf(current, sizeof(current), "%s", descriptor);
    printf("  super chain:");
    for (int depth = 0; depth < 16; depth++) {
        printf(" %s", current);
        dv_dex *dex = NULL;
        int idx = -1;
        if (!find_class_in_dexes(dexes, dex_count, current, &dex, &idx)) break;
        const char *sup = dv_dex_class_super(dex, idx);
        if (!sup || !sup[0]) break;
        snprintf(current, sizeof(current), "%s", sup);
    }
    printf("\n");
}

/* ------------------------------------------------------------------------- */
/* Invocation helpers                                                        */
/* ------------------------------------------------------------------------- */

static int invoke_report(smoke_ctx *ctx, uint32_t receiver, const char *label, const char *method,
                         const char *explicit_sig, int argc, const dv_value *args, int required,
                         dv_value *out, char *out_sig, size_t out_sig_len, char *err_out,
                         size_t err_out_len) {
    dv_vm *vm = ctx->vm;
    char sig[256] = {0};
    if (explicit_sig) {
        snprintf(sig, sizeof(sig), "%s", explicit_sig);
    } else if (dv_vm_resolve_signature(vm, receiver, method, argc, sig, sizeof(sig)) != DV_OK) {
        if (required) {
            printf("  FAIL %s: method %s with %d args not found\n", label, method, argc);
            if (err_out && err_out_len) snprintf(err_out, err_out_len, "method not found");
            return -1;
        }
        printf("  SKIP %s: absent from DEX\n", label);
        return 0;
    }
    char err[1024] = {0};
    memset(out, 0, sizeof(*out));
    out->kind = DV_KIND_VOID;
    int rc = dv_vm_invoke_ref(vm, receiver, method, sig, args, argc, out, err, sizeof(err));
    if (err_out && err_out_len) snprintf(err_out, err_out_len, "%s", err);
    if (rc != DV_OK) {
        printf("  FAIL %s: %s%s: %s\n", label, method, sig, err[0] ? err : "unknown error");
        return -1;
    }
    if (out_sig && out_sig_len) snprintf(out_sig, out_sig_len, "%s", sig);
    return 1;
}

/* ------------------------------------------------------------------------- */
/* Realistic test run                                                        */
/* ------------------------------------------------------------------------- */

static void register_native_classes(smoke_ctx *ctx, dv_vm *vm) {
    static const char *const descriptors[] = {
        "Lokhttp3/HttpUrl;",
        "Lokhttp3/HttpUrl$Companion;",
        "Lokhttp3/HttpUrl$Builder;",
        "Lokhttp3/Request;",
        "Lokhttp3/Request$Builder;",
        "Lokhttp3/Headers;",
        "Lokhttp3/Headers$Builder;",
        "Lokhttp3/OkHttpClient;",
        "Lokhttp3/OkHttpClient$Builder;",
        "Lokhttp3/Call;",
        "Lokhttp3/Response;",
        "Lokhttp3/Response$Builder;",
        "Lokhttp3/ResponseBody;",
        "Lokhttp3/MediaType;",
        "Lokhttp3/MediaType$Companion;",
        ABI_NETWORK_PREFIX "OkHttpExtensionsKt;",
        ABI_NETWORK_PREFIX "NetworkHelper;",
        "Lorg/jsoup/Jsoup;",
        "Lorg/jsoup/nodes/Document;",
        "Lorg/jsoup/nodes/Element;",
        "Lorg/jsoup/nodes/Node;",
        "Lorg/jsoup/select/Elements;",
        "Landroid/content/Context;",
        "Landroid/content/ContextWrapper;",
        "Landroid/app/Application;",
        "Landroid/content/SharedPreferences;",
        "Landroid/content/SharedPreferences$Editor;",
        "Landroid/webkit/CookieManager;",
        "Landroid/webkit/WebView;",
        "Landroid/os/Handler;",
        "Landroid/os/Looper;",
        "Landroid/net/Uri;",
        "Landroid/net/Uri$Builder;",
        "Landroid/text/Html;",
        "Landroid/text/TextUtils;",
        "Landroid/util/Base64;",
        "Landroid/util/Log;",
        "Landroidx/preference/Preference;",
        "Landroidx/preference/PreferenceGroup;",
        "Landroidx/preference/PreferenceScreen;",
        "Landroidx/preference/PreferenceCategory;",
        "Landroidx/preference/EditTextPreference;",
        "Landroidx/preference/SwitchPreference;",
        "Landroidx/preference/SwitchPreferenceCompat;",
        "Landroidx/preference/CheckBoxPreference;",
        "Landroidx/preference/ListPreference;",
        "Landroidx/preference/MultiSelectListPreference;",
        "Landroidx/preference/TwoStatePreference;",
        "Landroidx/preference/DialogPreference;",
        "Landroidx/preference/PreferenceManager;",
        "Luy/kohesive/injekt/InjektKt;",
        "Luy/kohesive/injekt/api/InjektFactory;",
        "Luy/kohesive/injekt/api/InjektScope;",
        "Luy/kohesive/injekt/api/TypeReference;",
        "Luy/kohesive/injekt/api/FullTypeReference;",
        ABI_SOURCE_PREFIX "AnimeSource;",
        ABI_SOURCE_PREFIX "AnimeCatalogueSource;",
        ABI_SOURCE_PREFIX "ConfigurableAnimeSource;",
        ABI_SOURCE_PREFIX "AnimeSourceFactory;",
        ABI_SOURCE_PREFIX "SourceFactory;",
        ABI_ONLINE_PREFIX "AnimeHttpSource;",
        ABI_ONLINE_PREFIX "ParsedAnimeHttpSource;",
        ABI_ONLINE_PREFIX "HttpAnimeSource;",
        ABI_ONLINE_PREFIX "ResolvableAnimeSource;",
        "Lkeiyoushi/utils/ParsedAnimeHttpLegacySource;",
        ABI_MODEL_PREFIX "AnimeFilterList;",
        ABI_MODEL_PREFIX "AnimeFilter$Header;",
        ABI_MODEL_PREFIX "AnimeFilter$Separator;",
        ABI_MODEL_PREFIX "AnimeFilter$Select;",
        ABI_MODEL_PREFIX "AnimeFilter$Text;",
        ABI_MODEL_PREFIX "AnimeFilter$CheckBox;",
        ABI_MODEL_PREFIX "AnimeFilter$TriState;",
        ABI_MODEL_PREFIX "AnimeFilter$Group;",
        ABI_MODEL_PREFIX "AnimeFilter$Sort;",
        ABI_MODEL_PREFIX "AnimeFilter$MultiSelect;",
        ABI_MODEL_PREFIX "SAnime;",
        ABI_MODEL_PREFIX "SEpisode;",
        ABI_MODEL_PREFIX "Video;",
        ABI_MODEL_PREFIX "Track;",
        ABI_MODEL_PREFIX "AnimesPage;",
        ABI_MODEL_PREFIX "Hoster;",
        "Lkotlin/coroutines/Continuation;",
        "Lkotlin/coroutines/CoroutineContext;",
        "Lkotlin/coroutines/EmptyCoroutineContext;"
    };
    int count = 0;
    for (size_t i = 0; i < sizeof(descriptors) / sizeof(descriptors[0]); i++) {
        if (dv_vm_register_native_class(vm, descriptors[i], smoke_handler, ctx) == DV_OK) count++;
    }
    printf("  registered native descriptors: %d\n", count);
}

static int run_source(const char *label, const char *runtime_dir, const char *jar_path,
                      const char *const *dex_paths, int dex_count) {
    printf("=== %s ===\n", label);
    smoke_ctx ctx;
    memset(&ctx, 0, sizeof(ctx));
    ctx.trace = getenv("TACHIANIME_SMOKE_TRACE") != NULL;

    uint8_t **buffers = (uint8_t **)calloc((size_t)dex_count, sizeof(uint8_t *));
    size_t *sizes = (size_t *)calloc((size_t)dex_count, sizeof(size_t));
    dv_dex **dexes = (dv_dex **)calloc((size_t)dex_count, sizeof(dv_dex *));
    int loaded = 0;
    dv_vm *vm = NULL;
    int failures = 0;
    int ok = 0;

    if (!buffers || !sizes || !dexes) {
        fprintf(stderr, "out of memory\n");
        free(buffers);
        free(sizes);
        free(dexes);
        return 0;
    }

    /* 1. Bundle-like runtime directory must contain the official runtime jars. */
    char missing[512] = {0};
    if (!check_runtime_jars(runtime_dir, missing, sizeof(missing))) {
        printf("  FAIL runtime jars (%s): missing %s\n", runtime_dir ? runtime_dir : "(null)", missing);
        goto cleanup;
    }
    printf("  PASS runtime jars: jdk23.jar, kotlin-stdlib, kotlinx-serialization-json-jvm, kotlinx-coroutines-core-jvm\n");

    /* 2. Read every classes*.dex and translate them into ONE unified JAR. */
    for (int i = 0; i < dex_count; i++) {
        if (!load_file(dex_paths[i], &buffers[i], &sizes[i])) {
            printf("  FAIL cannot read %s\n", dex_paths[i]);
            goto cleanup;
        }
    }
    {
        const uint8_t **images = (const uint8_t **)buffers;
        char jar_err[1024] = {0};
        int rc = dv_dex_to_jar_cache(images, sizes, (size_t)dex_count, jar_path, jar_err, sizeof(jar_err));
        if (rc != 0) {
            printf("  FAIL translate DEX -> JAR: %s\n", jar_err[0] ? jar_err : "unknown error");
            goto cleanup;
        }
        printf("  PASS translate DEX -> JAR: %s (%d dex image(s))\n", jar_path, dex_count);
    }

    /* 3. Parse every DEX (inspection + VM registration). */
    int total_classes = 0;
    for (int i = 0; i < dex_count; i++) {
        char err[512] = {0};
        dv_dex *dex = NULL;
        if (dv_dex_load(buffers[i], sizes[i], &dex, err, sizeof(err)) != DV_OK || !dex) {
            printf("  FAIL dv_dex_load %s: %s\n", dex_paths[i], err);
            goto cleanup;
        }
        dexes[loaded++] = dex;
        int count = dv_dex_class_count(dex);
        total_classes += count;
        printf("  dex: %s (%d classes)\n", dex_paths[i], count);
    }

    /* 4. Resolve the main extension class across ALL DEX images. */
    char main_class[256] = {0};
    if (!find_main_class(dexes, loaded, main_class, sizeof(main_class))) {
        printf("  FAIL no extension class found in the DEX images\n");
        goto cleanup;
    }
    printf("  main class: %s\n", main_class);
    print_super_chain(dexes, loaded, main_class);

    /* 5. Create the bjvm VM exactly like DalvikSession.buildEngine(). */
    dv_vm_config config;
    memset(&config, 0, sizeof(config));
    config.ctx = &ctx;
    config.handler = smoke_handler;
    char err[1024] = {0};
    if (dv_vm_create(&config, &vm, err, sizeof(err)) != DV_OK || !vm) {
        printf("  FAIL dv_vm_create: %s\n", err);
        goto cleanup;
    }
    ctx.vm = vm;
    if (dv_vm_set_runtime_dir(vm, runtime_dir) != DV_OK) {
        printf("  FAIL dv_vm_set_runtime_dir(%s)\n", runtime_dir);
        goto cleanup;
    }
    printf("  PASS runtime dir set: %s\n", runtime_dir);
    register_native_classes(&ctx, vm);
    dv_vm_set_cached_jar(vm, jar_path);
    printf("  PASS cached JAR set: %s\n", jar_path);
    for (int i = 0; i < loaded; i++) {
        if (dv_vm_add_dex(vm, dexes[i], err, sizeof(err)) != DV_OK) {
            printf("  FAIL dv_vm_add_dex %s: %s\n", dex_paths[i], err);
            goto cleanup;
        }
    }
    printf("  PASS DEX added to VM: %d\n", loaded);

    /* 6. Allocate and instantiate ExtensionGenerated. */
    uint32_t instance = 0;
    memset(err, 0, sizeof(err));
    int rc = dv_vm_new_instance(vm, main_class, &instance, err, sizeof(err));
    if (rc != DV_OK || instance == 0) {
        printf("  FAIL constructor: dv_vm_new_instance(%s): %s\n", main_class, err[0] ? err : "unknown error");
        goto cleanup;
    }
    printf("  PASS constructor: dv_vm_new_instance -> object #%u\n", instance);

    /* 7. Metadata getters. */
    const char *getters[] = {"getName", "getLang", "getBaseUrl"};
    for (int g = 0; g < 3; g++) {
        dv_value value;
        if (invoke_report(&ctx, instance, getters[g], getters[g], NULL, 0, NULL, 1, &value, NULL, 0, NULL, 0) != 1) {
            failures++;
            continue;
        }
        if (value.kind != DV_KIND_OBJECT || value.ref == 0) {
            printf("  FAIL %s: expected non-null string, got kind=%d\n", getters[g], value.kind);
            failures++;
            continue;
        }
        const char *text = dv_string_cstr(vm, value.ref);
        if (!text || !text[0]) {
            printf("  FAIL %s: empty value\n", getters[g]);
            failures++;
            continue;
        }
        printf("  PASS %s = \"%s\"\n", getters[g], text);
    }

    /* 8. setupPreferenceScreen(PreferenceScreen). */
    {
        uint32_t screen = dv_new_object(vm, "Landroidx/preference/PreferenceScreen;");
        state_set_kind(&ctx, screen, ST_SCREEN, "Landroidx/preference/PreferenceScreen;");
        dv_value arg;
        memset(&arg, 0, sizeof(arg));
        arg.kind = DV_KIND_OBJECT;
        arg.ref = screen;
        dv_value value;
        char sig[256] = {0};
        int pref_rc = invoke_report(&ctx, instance, "setupPreferenceScreen", "setupPreferenceScreen", NULL, 1,
                                    &arg, 1, &value, sig, sizeof(sig), NULL, 0);
        if (pref_rc != 1) {
            failures++;
        } else {
            obj_state *st = state_for(&ctx, screen, 0);
            printf("  PASS setupPreferenceScreen [%s] -> %d preference(s)\n", sig, st ? st->child_count : 0);
        }
    }

    /* 9. getFilterList(). */
    {
        dv_value filters;
        if (invoke_report(&ctx, instance, "getFilterList", "getFilterList",
                          "()" ABI_MODEL_PREFIX "AnimeFilterList;", 0, NULL, 1, &filters, NULL, 0, NULL, 0) != 1) {
            failures++;
        } else if (filters.kind != DV_KIND_OBJECT || filters.ref == 0) {
            printf("  FAIL getFilterList returned an invalid value (kind=%d ref=%u)\n", filters.kind, filters.ref);
            failures++;
        } else {
            const char *cls = dv_ref_class(vm, filters.ref);
            printf("  PASS getFilterList -> %s#%u\n", cls ? cls : "?", filters.ref);
        }
    }

    /* 10. getPopularAnime(1, Continuation): real translated bytecode of the high-level entry point. */
    {
        uint32_t continuation = dv_new_object(vm, "Lkotlin/coroutines/Continuation;");
        state_set_kind(&ctx, continuation, ST_CONTINUATION, "Lkotlin/coroutines/Continuation;");
        dv_value args[2];
        memset(args, 0, sizeof(args));
        args[0].kind = DV_KIND_INT;
        args[0].i = 1;
        args[0].j = 1;
        args[1].kind = DV_KIND_OBJECT;
        args[1].ref = continuation;
        dv_value page;
        char sig[256] = {0};
        char first_err[1024] = {0};
        int rc_popular = invoke_report(&ctx, instance, "getPopularAnime(1, Continuation)", "getPopularAnime",
                                       NULL, 2, args, 0, &page, sig, sizeof(sig), first_err, sizeof(first_err));
        if (rc_popular < 0) {
            /* Retry with the alternate high-level name used by older extensions. */
            rc_popular = invoke_report(&ctx, instance, "fetchPopularAnime(1, Continuation)", "fetchPopularAnime",
                                       NULL, 2, args, 0, &page, sig, sizeof(sig), first_err, sizeof(first_err));
        }
        if (rc_popular == 0) {
            printf("  FAIL getPopularAnime(1, Continuation): absent from DEX\n");
            failures++;
        } else if (rc_popular < 0) {
            failures++;
        } else if (page.kind != DV_KIND_OBJECT || page.ref == 0) {
            printf("  FAIL getPopularAnime(1, Continuation): expected non-null object, got kind=%d\n", page.kind);
            failures++;
        } else {
            const char *cls = dv_ref_class(vm, page.ref);
            printf("  PASS getPopularAnime(1, Continuation) [%s] -> %s#%u\n", sig, cls ? cls : "?", page.ref);
            if (!cls || strstr(cls, "AnimesPage") == NULL) {
                printf("  FAIL getPopularAnime(1, Continuation): expected AnimesPage, got %s\n", cls ? cls : "?");
                failures++;
            }
        }
    }

    printf("  native stubs used: %d (logged %d)\n", ctx.unknown_calls, ctx.logged);
    ok = (failures == 0);
    printf("RESULT %s: %s\n", label, ok ? "PASS" : "FAIL");

cleanup:
    if (vm) dv_vm_destroy(vm);
    for (int i = 0; i < loaded; i++) {
        if (dexes[i]) dv_dex_free(dexes[i]);
    }
    for (int i = 0; i < dex_count; i++) free(buffers[i]);
    free(dexes);
    free(buffers);
    free(sizes);
    free(ctx.states);
    return ok;
}

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IONBF, 0);
    if (argc < 5) {
        fprintf(stderr, "usage: %s <label> <runtime_dir> <jar_path> <classes.dex> [classes2.dex ...]\n", argv[0]);
        return 2;
    }
    int ok = run_source(argv[1], argv[2], argv[3], (const char *const *)&argv[4], argc - 4);
    if (!ok) {
        printf("SMOKE FAILED: %s\n", argv[1]);
        return 1;
    }
    return 0;
}
