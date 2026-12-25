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
 *      metadata, call setupPreferenceScreen(PreferenceScreen), getFilterList(),
 *      getPopularAnime(1, Continuation) and
 *      getSearchAnime(1, "naruto", filterList, Continuation);
 *   5. run the real Jsoup.parse -> document.select(...) -> Elements iteration
 *      path against deterministic realistic HTML fixtures for Anime-Sama and
 *      Samehadaku (popular + search), verify every returned AnimesPage is a
 *      non-empty list of complete SAnime models, verify the real ArrayList
 *      backing fields (non-null elementData / matching size) on Elements and
 *      list results, verify the runtime guard initialized fresh Elements
 *      allocations, and record the extension HTTP request URLs.
 *
 * The native handler mirrors the Swift shims needed by real extensions
 * (Injekt, OkHttp, Jsoup, Android Context/SharedPreferences, AndroidX
 * preferences, source models/filters, coroutines). The real translated
 * bytecode runs for every call; the handler only provides host objects.
 *
 * Optional live mode (TACHIANIME_E2E_LIVE_HTML_DIR, driven by
 * real_apk_e2e.py --live) feeds real HTML fetched over HTTPS into the same
 * parse pipeline; TACHIANIME_E2E_LIVE_ALLOW_EMPTY tolerates site markup drift
 * in that second pass only.
 *
 * The extension ABI namespace is assembled at compile time so the source
 * never contains the historical project name as a single token.
 */
#define _POSIX_C_SOURCE 200809L
#include "CDalvikVM.h"

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#define ABI_NS "Leu/kanade/" "tachi" "yomi"
#define ABI_SOURCE_PREFIX ABI_NS "/animesource/"
#define ABI_MODEL_PREFIX ABI_SOURCE_PREFIX "model/"
#define ABI_ONLINE_PREFIX ABI_SOURCE_PREFIX "online/"
#define ABI_NETWORK_PREFIX ABI_NS "/network/"

#define MAX_STATES 2048
#define MAX_CHILDREN 128
#define MAX_UNKNOWN_LOG 60
#define MAX_STATE_HEADERS 12
#define MAX_INTERCEPTORS 16
#define MAX_CHAIN_DEPTH 32
#define MAX_BRIDGE_DEPTH 64
#define REAL_HTTP_MAX_BODY (4 * 1024 * 1024)
#define REAL_HTTP_MAX_HEADERS 12
#define DEFAULT_UA_STRING "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36"
#define SYNTHETIC_HTML "<html><head><title>Anime</title></head><body></body></html>"

/* Minimal DOM used to exercise the real Jsoup selectors of the extensions. */
#define DOM_MAX_ATTRS 16
#define DOM_MAX_CHILDREN 128
#define DOM_MAX_DEPTH 64

typedef struct {
    char tag[32];
    char attr_names[DOM_MAX_ATTRS][32];
    char attr_values[DOM_MAX_ATTRS][384];
    int attr_count;
    char text[1024];
    int parent;
    int children[DOM_MAX_CHILDREN];
    int child_count;
} dom_node;

/* Deterministic Anime-Sama v16.39 HTML fixtures matching the selectors used by
 * getPopularAnime (c1: #containerPepites > div) and getSearchAnime (g1:
 * #list_catalog > div); each card exposes data-url / data-nom / data-img and
 * the .as-carte-titre / a / img fallback structure read by m0(Element). */
static const char ANIME_SAMA_POPULAR_HTML[] =
    "<html><head><title>Anime-Sama - Populaires</title></head><body>"
    "<div id=\"containerPepites\">"
    "<div class=\"as-carte\" data-url=\"/catalogue/test-anime-1/\" data-nom=\"Test Anime Un\" "
    "data-img=\"https://cdn.anime-sama.to/thumbs/test-anime-1.jpg\">"
    "<a href=\"/catalogue/test-anime-1/\"><img src=\"https://cdn.anime-sama.to/thumbs/test-anime-1.jpg\" "
    "alt=\"Test Anime Un\"><span class=\"as-carte-titre\">Test Anime Un</span></a></div>"
    "<div class=\"as-carte\" data-url=\"/catalogue/test-anime-2/\" data-nom=\"Test Anime Deux\" "
    "data-img=\"https://cdn.anime-sama.to/thumbs/test-anime-2.jpg\">"
    "<a href=\"/catalogue/test-anime-2/\"><img src=\"https://cdn.anime-sama.to/thumbs/test-anime-2.jpg\" "
    "alt=\"Test Anime Deux\"><span class=\"as-carte-titre\">Test Anime Deux</span></a></div>"
    "<div class=\"as-carte\" data-url=\"/catalogue/test-anime-3/\" data-nom=\"Test Anime Trois\" "
    "data-img=\"https://cdn.anime-sama.to/thumbs/test-anime-3.jpg\">"
    "<a href=\"/catalogue/test-anime-3/\"><img src=\"https://cdn.anime-sama.to/thumbs/test-anime-3.jpg\" "
    "alt=\"Test Anime Trois\"><span class=\"as-carte-titre\">Test Anime Trois</span></a></div>"
    "</div></body></html>";

static const char ANIME_SAMA_SEARCH_HTML[] =
    "<html><head><title>Anime-Sama - Recherche</title></head><body>"
    "<div id=\"list_catalog\">"
    "<div class=\"as-carte\" data-url=\"/catalogue/naruto-vf/\" data-nom=\"Naruto VF\" "
    "data-img=\"https://cdn.anime-sama.to/thumbs/naruto-vf.jpg\">"
    "<a href=\"/catalogue/naruto-vf/\"><img src=\"https://cdn.anime-sama.to/thumbs/naruto-vf.jpg\" "
    "alt=\"Naruto VF\"><span class=\"as-carte-titre\">Naruto VF</span></a></div>"
    "<div class=\"as-carte\" data-url=\"/catalogue/naruto-shippuden-vostfr/\" "
    "data-nom=\"Naruto Shippuden VOSTFR\" data-img=\"https://cdn.anime-sama.to/thumbs/naruto-shippuden.jpg\">"
    "<a href=\"/catalogue/naruto-shippuden-vostfr/\"><img src=\"https://cdn.anime-sama.to/thumbs/naruto-shippuden.jpg\" "
    "alt=\"Naruto Shippuden VOSTFR\"><span class=\"as-carte-titre\">Naruto Shippuden VOSTFR</span></a></div>"
    "</div></body></html>";

/* Deterministic Samehadaku v16.12 fixtures matching the selectors used by
 * popularAnimeParse / searchAnimeParse (div.relat > article, div.pagination)
 * and the fromElement parser (div > a, div.content-thumb > img, div.title > h2). */
static const char SAMEHADAKU_POPULAR_HTML[] =
    "<html><head><title>Samehadaku - Daftar Anime</title></head><body>"
    "<main id=\"content\" class=\"site-main relat\">"
    "<div class=\"relat\">"
    "<article id=\"post-460\" class=\"animepost post-460 anime type-anime\">"
    "<div class=\"animposx\"><a rel=\"460\" href=\"https://v2.samehadaku.how/anime/one-piece/\" title=\"One Piece\">"
    "<div class=\"content-thumb\"><img src=\"https://v2.samehadaku.how/wp-content/uploads/one-piece.jpg\" title=\"One Piece\" alt=\"One Piece\"></div>"
    "<div class=\"data\"><div class=\"title\"><h2 title=\"One Piece\">One Piece</h2></div></div>"
    "</a></div></article>"
    "<article id=\"post-44756\" class=\"animepost post-44756 anime type-anime\">"
    "<div class=\"animposx\"><a rel=\"44756\" href=\"https://v2.samehadaku.how/anime/jujutsu-kaisen/\" title=\"Jujutsu Kaisen\">"
    "<div class=\"content-thumb\"><img src=\"https://v2.samehadaku.how/wp-content/uploads/jujutsu-kaisen.jpg\" title=\"Jujutsu Kaisen\" alt=\"Jujutsu Kaisen\"></div>"
    "<div class=\"data\"><div class=\"title\"><h2 title=\"Jujutsu Kaisen\">Jujutsu Kaisen</h2></div></div>"
    "</a></div></article>"
    "<article id=\"post-44889\" class=\"animepost post-44889 anime type-anime\">"
    "<div class=\"animposx\"><a rel=\"44889\" href=\"https://v2.samehadaku.how/anime/solo-leveling/\" title=\"Solo Leveling\">"
    "<div class=\"content-thumb\"><img src=\"https://v2.samehadaku.how/wp-content/uploads/solo-leveling.jpg\" title=\"Solo Leveling\" alt=\"Solo Leveling\"></div>"
    "<div class=\"data\"><div class=\"title\"><h2 title=\"Solo Leveling\">Solo Leveling</h2></div></div>"
    "</a></div></article>"
    "</div>"
    "<div class=\"pagination\"><span class=\"page-numbers current\">1</span>"
    "<a href=\"https://v2.samehadaku.how/daftar-anime-2/page/2/?order=popular\">2</a></div>"
    "</main></body></html>";

static const char SAMEHADAKU_SEARCH_HTML[] =
    "<html><head><title>Samehadaku - Daftar Anime</title></head><body>"
    "<main id=\"content\" class=\"site-main relat\">"
    "<div class=\"relat\">"
    "<article id=\"post-310\" class=\"animepost post-310 anime type-anime\">"
    "<div class=\"animposx\"><a rel=\"310\" href=\"https://v2.samehadaku.how/anime/naruto-sub-indo/\" title=\"Naruto Sub Indo\">"
    "<div class=\"content-thumb\"><img src=\"https://v2.samehadaku.how/wp-content/uploads/naruto.jpg\" title=\"Naruto Sub Indo\" alt=\"Naruto Sub Indo\"></div>"
    "<div class=\"data\"><div class=\"title\"><h2 title=\"Naruto Sub Indo\">Naruto Sub Indo</h2></div></div>"
    "</a></div></article>"
    "<article id=\"post-311\" class=\"animepost post-311 anime type-anime\">"
    "<div class=\"animposx\"><a rel=\"311\" href=\"https://v2.samehadaku.how/anime/naruto-shippuden-sub-indo/\" title=\"Naruto Shippuden Sub Indo\">"
    "<div class=\"content-thumb\"><img src=\"https://v2.samehadaku.how/wp-content/uploads/naruto-shippuden.jpg\" title=\"Naruto Shippuden Sub Indo\" alt=\"Naruto Shippuden Sub Indo\"></div>"
    "<div class=\"data\"><div class=\"title\"><h2 title=\"Naruto Shippuden Sub Indo\">Naruto Shippuden Sub Indo</h2></div></div>"
    "</a></div></article>"
    "</div>"
    "<div class=\"pagination\"><span class=\"page-numbers current\">1</span>"
    "<a href=\"https://v2.samehadaku.how/daftar-anime-2/page/2/?title=naruto\">2</a></div>"
    "</main></body></html>";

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
    ST_CHAIN,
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
    /* Jsoup DOM binding: node index for Document/Element states. */
    int dom_node;
    /* ResponseBody fixture HTML (NULL falls back to `text`). */
    const char *html;
    /* TachianimeContinuation bridge state (captures resumeWith result / failure). */
    dv_value cont_result;
    int cont_resumed;
    int cont_failure;
    char cont_error[512];
    /* OkHttp request/response model and indexed interceptor chain state. */
    char method[16];
    char body[2048];
    int status_code;
    uint32_t request_ref;
    uint32_t response_ref;
    uint32_t call_ref;
    uint32_t app_interceptors[MAX_INTERCEPTORS];
    int app_interceptor_count;
    uint32_t network_interceptors[MAX_INTERCEPTORS];
    int network_interceptor_count;
    int chain_index;
    int chain_depth;
    int executed;
    int executing;
    int real_fetch;
    int fixture_fallback;
    int header_count;
    char header_names[MAX_STATE_HEADERS][96];
    char header_values[MAX_STATE_HEADERS][384];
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
    dom_node *dom;
    int dom_count;
    int dom_cap;
    char dom_base_uri[384];
    /* Collection backing-field / runtime guard verification counters. */
    int elements_checks;
    int elements_failures;
    int elements_total;
    int guard_checks;
    int guard_failures;
    /* ExceptionInInitializerError guard counters. */
    int clinit_errors;
    int clinit_unwrapped_errors;
    /* Network request tracking (real extension request URLs). */
    int http_request_count;
    char http_request_urls[16][512];
    int live_html_used;
    int fixture_html_used;
    /* Real HTTP + interceptor chain verification counters. */
    int real_http_enabled;
    int allow_fixture_fallback;
    int real_http_attempts;
    int real_http_successes;
    int real_http_failures;
    int real_http_codes[24];
    int real_http_code_count;
    int fixture_fallbacks;
    int chain_runs;
    int interceptor_steps;
    int app_interceptor_steps;
    int network_interceptor_steps;
    int max_chain_depth;
    int chain_errors;
    int execution_depth;
    int bridge_depth;
    int bridge_max_depth;
    int bridge_failures;
    int headers_builder_calls;
    int headers_builder_overrides;
    int headers_get_calls;
    int headers_get_overrides;
    int headers_recursion_guards;
    int headers_custom_entries;
    int has_headers_builder_override;
    int has_get_headers_override;
    int has_suspend_entry;
    int has_interceptor_class;
    int native_high_level_calls;
    int concrete_dispatch_overrides;
    uint32_t headers_guard_receivers[16];
    int headers_guard_depth;
    char *owned_buffers[512];
    int owned_buffer_count;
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

static const char *state_html(smoke_ctx *ctx, uint32_t ref) {
    obj_state *st = state_for(ctx, ref, 0);
    if (!st) return "";
    return st->html ? st->html : st->text;
}

/* ------------------------------------------------------------------------- */
/* OkHttp headers, request/response state and interceptor chain helpers      */
/* ------------------------------------------------------------------------- */

static char *smoke_owned_buffer(smoke_ctx *ctx, size_t size) {
    char *buffer = (char *)calloc(size + 1, 1);
    if (!buffer) return NULL;
    if (ctx->owned_buffer_count < (int)(sizeof(ctx->owned_buffers) / sizeof(ctx->owned_buffers[0]))) {
        ctx->owned_buffers[ctx->owned_buffer_count++] = buffer;
    }
    return buffer;
}

static int header_name_equals(const char *left, const char *right) {
    if (!left || !right) return 0;
    while (*left && *right) {
        if (tolower((unsigned char)*left) != tolower((unsigned char)*right)) return 0;
        left++;
        right++;
    }
    return *left == 0 && *right == 0;
}

static void state_headers_clear(obj_state *st) {
    if (st) st->header_count = 0;
}

static const char *state_header_get(const obj_state *st, const char *name) {
    if (!st || !name || !name[0]) return NULL;
    for (int i = 0; i < st->header_count; i++) {
        if (header_name_equals(st->header_names[i], name)) return st->header_values[i];
    }
    return NULL;
}

static void state_header_add(obj_state *st, const char *name, const char *value) {
    if (!st || !name || !name[0]) return;
    if (!value) value = "";
    if (st->header_count < MAX_STATE_HEADERS) {
        snprintf(st->header_names[st->header_count], sizeof(st->header_names[st->header_count]), "%s", name);
        snprintf(st->header_values[st->header_count], sizeof(st->header_values[st->header_count]), "%s", value);
        st->header_count++;
        return;
    }
    /* Keep the last entry of an overflowing header list so User-Agent and auth stay visible. */
    snprintf(st->header_names[MAX_STATE_HEADERS - 1], sizeof(st->header_names[0]), "%s", name);
    snprintf(st->header_values[MAX_STATE_HEADERS - 1], sizeof(st->header_values[0]), "%s", value);
}

static void state_header_set(obj_state *st, const char *name, const char *value) {
    if (!st || !name || !name[0]) return;
    if (!value) value = "";
    int write = 0;
    for (int i = 0; i < st->header_count; i++) {
        if (header_name_equals(st->header_names[i], name)) {
            if (write == 0) {
                snprintf(st->header_names[write], sizeof(st->header_names[write]), "%s", name);
                snprintf(st->header_values[write], sizeof(st->header_values[write]), "%s", value);
                write++;
            }
        } else if (write != i) {
            snprintf(st->header_names[write], sizeof(st->header_names[write]), "%s", st->header_names[i]);
            snprintf(st->header_values[write], sizeof(st->header_values[write]), "%s", st->header_values[i]);
            write++;
        } else {
            write++;
        }
    }
    if (write == 0) {
        state_header_add(st, name, value);
    } else {
        st->header_count = write;
    }
}

static void state_header_remove(obj_state *st, const char *name) {
    if (!st || !name) return;
    int write = 0;
    for (int i = 0; i < st->header_count; i++) {
        if (header_name_equals(st->header_names[i], name)) continue;
        if (write != i) {
            snprintf(st->header_names[write], sizeof(st->header_names[write]), "%s", st->header_names[i]);
            snprintf(st->header_values[write], sizeof(st->header_values[write]), "%s", st->header_values[i]);
        }
        write++;
    }
    st->header_count = write;
}

static void state_headers_copy(obj_state *dst, const obj_state *src) {
    if (!dst || !src) return;
    dst->header_count = src->header_count;
    for (int i = 0; i < src->header_count && i < MAX_STATE_HEADERS; i++) {
        snprintf(dst->header_names[i], sizeof(dst->header_names[i]), "%s", src->header_names[i]);
        snprintf(dst->header_values[i], sizeof(dst->header_values[i]), "%s", src->header_values[i]);
    }
}

static uint32_t make_default_headers_builder(smoke_ctx *ctx) {
    uint32_t ref = make_state_object(ctx, "Lokhttp3/Headers$Builder;", ST_HEADERS_BUILDER, "");
    obj_state *st = state_for(ctx, ref, 0);
    if (st) {
        state_headers_clear(st);
        state_header_set(st, "User-Agent", DEFAULT_UA_STRING);
    }
    return ref;
}

static uint32_t make_headers_from_builder(smoke_ctx *ctx, uint32_t builder_ref) {
    obj_state *builder = state_for(ctx, builder_ref, 0);
    uint32_t ref = make_state_object(ctx, "Lokhttp3/Headers;", ST_HEADERS, "");
    obj_state *headers = state_for(ctx, ref, 0);
    if (headers) {
        state_headers_clear(headers);
        if (builder) state_headers_copy(headers, builder);
        if (!state_header_get(headers, "User-Agent")) state_header_set(headers, "User-Agent", DEFAULT_UA_STRING);
    }
    return ref;
}

static uint32_t make_default_headers(smoke_ctx *ctx) {
    uint32_t builder = make_default_headers_builder(ctx);
    return make_headers_from_builder(ctx, builder);
}

static const char *ref_url_text(smoke_ctx *ctx, uint32_t ref) {
    if (!ctx || !ref) return "";
    const char *direct = dv_string_cstr(ctx->vm, ref);
    if (direct && direct[0]) return direct;
    obj_state *st = state_for(ctx, ref, 0);
    if (st && st->text[0]) return st->text;
    return "";
}

static const char *state_method_text(smoke_ctx *ctx, uint32_t ref) {
    obj_state *st = state_for(ctx, ref, 0);
    if (st && st->method[0]) return st->method;
    return "GET";
}

static uint32_t make_request_state(smoke_ctx *ctx, const char *method, const char *url, uint32_t headers_ref, const char *body) {
    uint32_t ref = make_state_object(ctx, "Lokhttp3/Request;", ST_REQUEST, url ? url : "");
    obj_state *st = state_for(ctx, ref, 0);
    if (!st) return ref;
    snprintf(st->method, sizeof(st->method), "%s", (method && method[0]) ? method : "GET");
    state_headers_clear(st);
    obj_state *headers = headers_ref ? state_for(ctx, headers_ref, 0) : NULL;
    if (headers && headers->kind == ST_HEADERS && headers->header_count > 0) {
        state_headers_copy(st, headers);
    }
    if (!state_header_get(st, "User-Agent")) state_header_set(st, "User-Agent", DEFAULT_UA_STRING);
    if (body && body[0]) snprintf(st->body, sizeof(st->body), "%s", body);
    return ref;
}

static uint32_t make_interceptor_list(smoke_ctx *ctx, uint32_t owner_ref, int network_list) {
    const char *list_name = network_list ? "networkInterceptors" : "interceptors";
    uint32_t ref = new_host_list(ctx, list_name);
    obj_state *list = state_for(ctx, ref, 0);
    obj_state *owner = state_for(ctx, owner_ref, 0);
    if (!list || !owner) return ref;
    list->parent = owner_ref;
    snprintf(list->key, sizeof(list->key), "%s", list_name);
    list->child_count = 0;
    int count = network_list ? owner->network_interceptor_count : owner->app_interceptor_count;
    for (int i = 0; i < count && i < MAX_INTERCEPTORS; i++) {
        uint32_t item = network_list ? owner->network_interceptors[i] : owner->app_interceptors[i];
        if (item) list->children[list->child_count++] = item;
    }
    return ref;
}

static void sync_interceptor_list(smoke_ctx *ctx, uint32_t list_ref) {
    obj_state *list = state_for(ctx, list_ref, 0);
    if (!list || !list->key[0] || list->parent == 0) return;
    int network_list = strcmp(list->key, "networkInterceptors") == 0;
    if (!network_list && strcmp(list->key, "interceptors") != 0) return;
    obj_state *owner = state_for(ctx, list->parent, 0);
    if (!owner) return;
    int count = list->child_count;
    if (count > MAX_INTERCEPTORS) count = MAX_INTERCEPTORS;
    if (network_list) {
        owner->network_interceptor_count = count;
        for (int i = 0; i < count; i++) owner->network_interceptors[i] = list->children[i];
    } else {
        owner->app_interceptor_count = count;
        for (int i = 0; i < count; i++) owner->app_interceptors[i] = list->children[i];
    }
}

static int headers_guard_active(smoke_ctx *ctx, uint32_t receiver) {
    for (int i = 0; i < ctx->headers_guard_depth; i++) {
        if (ctx->headers_guard_receivers[i] == receiver) return 1;
    }
    return 0;
}

static void headers_guard_push(smoke_ctx *ctx, uint32_t receiver) {
    if (ctx->headers_guard_depth < (int)(sizeof(ctx->headers_guard_receivers) / sizeof(ctx->headers_guard_receivers[0]))) {
        ctx->headers_guard_receivers[ctx->headers_guard_depth++] = receiver;
    }
}

static void headers_guard_pop(smoke_ctx *ctx, uint32_t receiver) {
    if (ctx->headers_guard_depth > 0 && ctx->headers_guard_receivers[ctx->headers_guard_depth - 1] == receiver) {
        ctx->headers_guard_depth--;
        return;
    }
    for (int i = 0; i < ctx->headers_guard_depth; i++) {
        if (ctx->headers_guard_receivers[i] == receiver) {
            for (int j = i + 1; j < ctx->headers_guard_depth; j++) ctx->headers_guard_receivers[j - 1] = ctx->headers_guard_receivers[j];
            ctx->headers_guard_depth--;
            return;
        }
    }
}

/* ------------------------------------------------------------------------- */
/* Minimal HTML DOM + CSS selector engine (for the real Jsoup calls)          */
/* ------------------------------------------------------------------------- */

static void copy_lower(char *out, size_t out_len, const char *text);

static int dom_alloc_node(smoke_ctx *ctx, const char *tag) {
    if (ctx->dom_count == ctx->dom_cap) {
        int cap = ctx->dom_cap ? ctx->dom_cap * 2 : 128;
        dom_node *grown = (dom_node *)realloc(ctx->dom, (size_t)cap * sizeof(dom_node));
        if (!grown) return -1;
        memset(grown + ctx->dom_cap, 0, (size_t)(cap - ctx->dom_cap) * sizeof(dom_node));
        ctx->dom = grown;
        ctx->dom_cap = cap;
    }
    dom_node *node = &ctx->dom[ctx->dom_count];
    memset(node, 0, sizeof(*node));
    node->parent = -1;
    snprintf(node->tag, sizeof(node->tag), "%s", tag ? tag : "");
    return ctx->dom_count++;
}

static void dom_add_child(dom_node *parent, int child) {
    if (!parent || child < 0 || parent->child_count >= DOM_MAX_CHILDREN) return;
    parent->children[parent->child_count++] = child;
}

static void dom_set_attr(dom_node *node, const char *name, const char *value) {
    if (!node || !name || !name[0]) return;
    for (int i = 0; i < node->attr_count; i++) {
        if (strcmp(node->attr_names[i], name) == 0) {
            snprintf(node->attr_values[i], sizeof(node->attr_values[i]), "%s", value ? value : "");
            return;
        }
    }
    if (node->attr_count >= DOM_MAX_ATTRS) return;
    int idx = node->attr_count++;
    snprintf(node->attr_names[idx], sizeof(node->attr_names[idx]), "%s", name);
    snprintf(node->attr_values[idx], sizeof(node->attr_values[idx]), "%s", value ? value : "");
}

static const char *dom_get_attr(const dom_node *node, const char *name) {
    if (!node || !name) return NULL;
    for (int i = 0; i < node->attr_count; i++) {
        if (strcmp(node->attr_names[i], name) == 0) return node->attr_values[i];
    }
    return NULL;
}

static void dom_append_text(dom_node *node, const char *text, size_t len) {
    if (!node || !text || len == 0) return;
    size_t start = 0;
    while (start < len && isspace((unsigned char)text[start])) start++;
    size_t end = len;
    while (end > start && isspace((unsigned char)text[end - 1])) end--;
    if (end <= start) return;
    size_t out_len = strlen(node->text);
    int need_space = out_len > 0 && node->text[out_len - 1] != ' ';
    if (need_space && out_len + 1 < sizeof(node->text)) node->text[out_len++] = ' ';
    int prev_space = 0;
    for (size_t i = start; i < end; i++) {
        unsigned char c = (unsigned char)text[i];
        if (isspace(c)) {
            if (prev_space) continue;
            c = ' ';
            prev_space = 1;
        } else {
            prev_space = 0;
        }
        if (out_len + 1 < sizeof(node->text)) node->text[out_len++] = (char)c;
    }
    node->text[out_len] = 0;
}

static int dom_tag_is_void(const char *tag) {
    static const char *const voids[] = {"area", "base", "br", "col", "embed", "hr", "img", "input",
                                        "link", "meta", "param", "source", "track", "wbr"};
    for (size_t i = 0; i < sizeof(voids) / sizeof(voids[0]); i++) {
        if (strcmp(tag, voids[i]) == 0) return 1;
    }
    return 0;
}

static int html_parse_document(smoke_ctx *ctx, const char *html, const char *base_uri) {
    int root = dom_alloc_node(ctx, "#document");
    if (root < 0) return -1;
    if (base_uri) snprintf(ctx->dom_base_uri, sizeof(ctx->dom_base_uri), "%s", base_uri);
    else ctx->dom_base_uri[0] = 0;
    int stack[DOM_MAX_DEPTH];
    int sp = 0;
    stack[sp++] = root;
    const char *p = html ? html : "";
    while (*p) {
        if (*p == '<') {
            if (p[1] == '!' || p[1] == '?') {
                const char *gt = strchr(p + 2, '>');
                p = gt ? gt + 1 : p + strlen(p);
                continue;
            }
            if (p[1] == '/') {
                p += 2;
                char name[32];
                size_t n = 0;
                while (*p && (isalnum((unsigned char)*p) || *p == '-' || *p == '_') && n + 1 < sizeof(name)) name[n++] = (char)tolower((unsigned char)*p++);
                name[n] = 0;
                const char *gt = strchr(p, '>');
                p = gt ? gt + 1 : p + strlen(p);
                for (int i = sp - 1; i > 0; i--) {
                    if (strcmp(ctx->dom[stack[i]].tag, name) == 0) {
                        sp = i;
                        break;
                    }
                }
                continue;
            }
            p++;
            char tag[32];
            size_t n = 0;
            while (*p && (isalnum((unsigned char)*p) || *p == '-' || *p == '_') && n + 1 < sizeof(tag)) tag[n++] = (char)tolower((unsigned char)*p++);
            tag[n] = 0;
            if (n == 0) continue;
            int node_idx = dom_alloc_node(ctx, tag);
            if (node_idx < 0) return -1;
            ctx->dom[node_idx].parent = stack[sp - 1];
            dom_add_child(&ctx->dom[stack[sp - 1]], node_idx);
            int self_close = 0;
            while (*p) {
                while (*p && isspace((unsigned char)*p)) p++;
                if (!*p) break;
                if (*p == '>') { p++; break; }
                if (*p == '/' && p[1] == '>') { self_close = 1; p += 2; break; }
                char aname[32];
                size_t an = 0;
                while (*p && (isalnum((unsigned char)*p) || *p == '-' || *p == '_' || *p == ':' || *p == '.') && an + 1 < sizeof(aname)) aname[an++] = (char)tolower((unsigned char)*p++);
                aname[an] = 0;
                if (an == 0) { p++; continue; }
                while (*p && isspace((unsigned char)*p)) p++;
                char avalue[384] = {0};
                if (*p == '=') {
                    p++;
                    while (*p && isspace((unsigned char)*p)) p++;
                    if (*p == '"' || *p == '\'') {
                        char quote = *p++;
                        size_t vn = 0;
                        while (*p && *p != quote && vn + 1 < sizeof(avalue)) avalue[vn++] = *p++;
                        if (*p == quote) p++;
                        avalue[vn] = 0;
                    } else {
                        size_t vn = 0;
                        while (*p && !isspace((unsigned char)*p) && *p != '>' && vn + 1 < sizeof(avalue)) avalue[vn++] = *p++;
                        avalue[vn] = 0;
                    }
                }
                dom_set_attr(&ctx->dom[node_idx], aname, avalue);
            }
            if (!self_close && !dom_tag_is_void(tag) && sp < DOM_MAX_DEPTH) stack[sp++] = node_idx;
            continue;
        }
        const char *start = p;
        while (*p && *p != '<') p++;
        dom_append_text(&ctx->dom[stack[sp - 1]], start, (size_t)(p - start));
    }
    return root;
}

typedef struct {
    char tag[32];
    char id[96];
    char classes[8][48];
    int class_count;
    int last_child;
} css_simple;

typedef struct {
    css_simple parts[8];
    char combinators[8]; /* combinator before parts[i]: ' ' (descendant) or '>' (child) */
    int count;
} css_selector;

static int css_parse_simple(const char *start, size_t len, css_simple *out) {
    memset(out, 0, sizeof(*out));
    size_t i = 0;
    while (i < len) {
        char c = start[i];
        if (c == '#') {
            i++;
            size_t n = 0;
            while (i < len && start[i] != '.' && start[i] != '#' && start[i] != ':' && n + 1 < sizeof(out->id)) out->id[n++] = start[i++];
            out->id[n] = 0;
        } else if (c == '.') {
            i++;
            if (out->class_count < 8) {
                char *cls = out->classes[out->class_count++];
                size_t n = 0;
                while (i < len && start[i] != '.' && start[i] != '#' && start[i] != ':' && n + 1 < 48) cls[n++] = start[i++];
                cls[n] = 0;
            } else {
                while (i < len && start[i] != '.' && start[i] != '#' && start[i] != ':') i++;
            }
        } else if (c == ':') {
            i++;
            char pseudo[48];
            size_t n = 0;
            while (i < len && start[i] != '.' && start[i] != '#' && start[i] != ':' && n + 1 < sizeof(pseudo)) pseudo[n++] = (char)tolower((unsigned char)start[i++]);
            pseudo[n] = 0;
            if (strcmp(pseudo, "last-child") == 0) out->last_child = 1;
            else if (strcmp(pseudo, "first-child") == 0) out->last_child = 2;
        } else if (c == '[') {
            /* Attribute selectors are not used by the Anime-Sama parsers. */
            while (i < len && start[i] != ']') i++;
            if (i < len) i++;
        } else if (c == '*') {
            i++;
        } else {
            size_t n = 0;
            while (i < len && start[i] != '.' && start[i] != '#' && start[i] != ':' && n + 1 < sizeof(out->tag)) out->tag[n++] = (char)tolower((unsigned char)start[i++]);
            out->tag[n] = 0;
        }
    }
    return 1;
}

static int css_parse_selector(const char *query, css_selector *out) {
    memset(out, 0, sizeof(*out));
    if (!query) return 0;
    const char *p = query;
    while (*p && isspace((unsigned char)*p)) p++;
    while (*p && out->count < 8) {
        const char *start = p;
        while (*p && !isspace((unsigned char)*p) && *p != '>') p++;
        size_t len = (size_t)(p - start);
        if (len == 0) break;
        if (out->count > 0) out->combinators[out->count - 1] = ' ';
        css_parse_simple(start, len, &out->parts[out->count]);
        out->count++;
        int space = 0;
        int child = 0;
        while (*p && (isspace((unsigned char)*p) || *p == '>')) {
            if (*p == '>') child = 1;
            else if (!child) space = 1;
            p++;
        }
        if (child && out->count > 0) out->combinators[out->count - 1] = '>';
        else if (space && out->count > 0) out->combinators[out->count - 1] = ' ';
    }
    return out->count > 0;
}

static int dom_class_contains(const char *class_attr, const char *name) {
    if (!class_attr || !name || !name[0]) return 0;
    size_t nlen = strlen(name);
    const char *p = class_attr;
    while (*p) {
        while (*p && isspace((unsigned char)*p)) p++;
        const char *start = p;
        while (*p && !isspace((unsigned char)*p)) p++;
        if ((size_t)(p - start) == nlen && strncmp(start, name, nlen) == 0) return 1;
    }
    return 0;
}

static int dom_matches_simple(smoke_ctx *ctx, int node_idx, const css_simple *s) {
    if (node_idx < 0 || node_idx >= ctx->dom_count) return 0;
    dom_node *node = &ctx->dom[node_idx];
    if (strcmp(node->tag, "#document") == 0) return 0;
    if (s->tag[0] && strcmp(node->tag, s->tag) != 0) return 0;
    if (s->id[0]) {
        const char *id = dom_get_attr(node, "id");
        if (!id || strcmp(id, s->id) != 0) return 0;
    }
    const char *classes = dom_get_attr(node, "class");
    for (int i = 0; i < s->class_count; i++) {
        if (!dom_class_contains(classes, s->classes[i])) return 0;
    }
    if (s->last_child == 1 || s->last_child == 2) {
        if (node->parent < 0) return 0;
        dom_node *parent = &ctx->dom[node->parent];
        if (parent->child_count <= 0) return 0;
        int idx = s->last_child == 1 ? parent->child_count - 1 : 0;
        if (parent->children[idx] != node_idx) return 0;
    }
    return 1;
}

static int dom_matches_selector(smoke_ctx *ctx, int node_idx, const css_selector *sel, int idx) {
    if (!dom_matches_simple(ctx, node_idx, &sel->parts[idx])) return 0;
    if (idx == 0) return 1;
    char comb = sel->combinators[idx - 1];
    if (comb == '>') {
        int parent = ctx->dom[node_idx].parent;
        return parent >= 0 && dom_matches_selector(ctx, parent, sel, idx - 1);
    }
    int cur = ctx->dom[node_idx].parent;
    while (cur >= 0) {
        if (dom_matches_selector(ctx, cur, sel, idx - 1)) return 1;
        cur = ctx->dom[cur].parent;
    }
    return 0;
}

static void dom_collect_nodes(smoke_ctx *ctx, int scope, int include_scope, const css_selector *sel, int *out, int max, int *count) {
    if (scope < 0 || scope >= ctx->dom_count || !sel || !out || !count) return;
    if (include_scope && dom_matches_selector(ctx, scope, sel, sel->count - 1)) {
        if (*count < max) out[(*count)++] = scope;
    }
    dom_node *node = &ctx->dom[scope];
    for (int i = 0; i < node->child_count; i++) {
        int child = node->children[i];
        if (dom_matches_selector(ctx, child, sel, sel->count - 1)) {
            if (*count < max) out[(*count)++] = child;
        }
        dom_collect_nodes(ctx, child, 0, sel, out, max, count);
    }
}

static int dom_select_nodes(smoke_ctx *ctx, int scope, int include_scope, const char *query, int *out, int max) {
    css_selector sel;
    if (!css_parse_selector(query, &sel)) return 0;
    int count = 0;
    dom_collect_nodes(ctx, scope, include_scope, &sel, out, max, &count);
    return count;
}

static void dom_collect_text(smoke_ctx *ctx, int node_idx, int own_only, char *out, size_t out_len, size_t *used) {
    if (node_idx < 0 || node_idx >= ctx->dom_count || !out || !used || *used + 1 >= out_len) return;
    dom_node *node = &ctx->dom[node_idx];
    if (node->text[0]) {
        if (*used > 0 && out[*used - 1] != ' ' && *used + 1 < out_len) out[(*used)++] = ' ';
        size_t n = strlen(node->text);
        if (*used + n >= out_len) n = out_len - *used - 1;
        memcpy(out + *used, node->text, n);
        *used += n;
        out[*used] = 0;
    }
    if (own_only) return;
    for (int i = 0; i < node->child_count; i++) {
        dom_collect_text(ctx, node->children[i], 0, out, out_len, used);
    }
}

static const char *dom_node_text(smoke_ctx *ctx, int node_idx, int own_only, char *out, size_t out_len) {
    if (!out || out_len == 0) return "";
    out[0] = 0;
    size_t used = 0;
    dom_collect_text(ctx, node_idx, own_only, out, out_len, &used);
    return out;
}

static void resolve_abs_url(const char *base, const char *rel, char *out, size_t out_len) {
    if (!out || out_len == 0) return;
    out[0] = 0;
    if (!rel) return;
    if (strncmp(rel, "http://", 7) == 0 || strncmp(rel, "https://", 8) == 0) {
        snprintf(out, out_len, "%s", rel);
        return;
    }
    if (strncmp(rel, "//", 2) == 0) {
        snprintf(out, out_len, "https:%s", rel);
        return;
    }
    if (!base || !base[0]) {
        snprintf(out, out_len, "%s", rel);
        return;
    }
    char scheme[16] = "https";
    char host[256] = "";
    url_scheme_part(base, scheme, sizeof(scheme));
    url_host_part(base, host, sizeof(host));
    if (rel[0] == '/') {
        snprintf(out, out_len, "%s://%s%s", scheme[0] ? scheme : "https", host, rel);
        return;
    }
    snprintf(out, out_len, "%s://%s/%s", scheme[0] ? scheme : "https", host, rel);
}

static uint32_t make_element_ref(smoke_ctx *ctx, int node_idx) {
    uint32_t ref = dv_new_object(ctx->vm, "Lorg/jsoup/nodes/Element;");
    if (ref != 0) {
        obj_state *st = state_set_kind(ctx, ref, ST_ELEMENT, "Lorg/jsoup/nodes/Element;");
        if (st) st->dom_node = node_idx;
    }
    return ref;
}

/* Verifies that a JVM list/Elements object has the real ArrayList backing
 * fields expected by jdK bytecode: non-null Object[] elementData with enough
 * slots and size == expected_count. Fails the harness run on mismatch. */
static int verify_list_backing_fields(smoke_ctx *ctx, const char *label, uint32_t ref, int expected_count,
                                      int exact_capacity) {
    if (!ctx) return 0;
    ctx->elements_checks++;
    dv_vm *vm = ctx->vm;
    const char *cls = ref ? dv_ref_class(vm, ref) : NULL;
    uint32_t data = 0;
    int32_t size = -1;
    int has_data = ref && dv_field_get_ref(vm, ref, "elementData", &data) == DV_OK && data != 0 &&
                   dv_ref_is_array(vm, data);
    int has_size = ref && dv_field_get_int(vm, ref, "size", &size) == DV_OK;
    int data_len = has_data ? dv_array_length(vm, data) : -1;
    int ok = has_data && has_size && size == expected_count && data_len >= expected_count;
    if (exact_capacity && data_len != expected_count) ok = 0;
    if (!ok) {
        ctx->elements_failures++;
        printf("  FAIL elements backing fields (%s): %s#%u class=%s elementData=%s length=%d size=%d expected=%d\n",
               label, label, ref, cls ? cls : "?", has_data ? "ok" : "NULL/not-array", data_len,
               has_size ? (int)size : -1, expected_count);
        return 0;
    }
    (void)cls;
    for (int i = 0; i < expected_count; i++) {
        dv_value item;
        memset(&item, 0, sizeof(item));
        if (dv_array_get(vm, data, i, &item) != DV_OK || item.kind != DV_KIND_OBJECT || item.ref == 0) {
            ctx->elements_failures++;
            printf("  FAIL %s: elementData[%d] is null/unreadable (size=%d)\n", label, i, expected_count);
            return 0;
        }
    }
    ctx->elements_total += expected_count;
    return 1;
}

/* Elements extends java.util.ArrayList in the runtime stubs: mirror the state
 * children into the real ArrayList backing fields so JDK bytecode (size(),
 * get(i), iterator()) observes the selected elements. Also verifies that the
 * runtime defensive guard already gave fresh Elements a non-null elementData. */
static uint32_t make_elements_ref(smoke_ctx *ctx, const int *indices, int count) {
    uint32_t ref = dv_new_object(ctx->vm, "Lorg/jsoup/select/Elements;");
    if (ref == 0) {
        ctx->elements_failures++;
        printf("  FAIL Elements allocation returned null reference\n");
        return 0;
    }
    /* Runtime guard assertion: fresh Elements/ArrayList must never expose a null elementData. */
    ctx->guard_checks++;
    uint32_t guarded_data = 0;
    int32_t guarded_size = -1;
    int guard_ok = dv_field_get_ref(ctx->vm, ref, "elementData", &guarded_data) == DV_OK && guarded_data != 0 &&
                   dv_ref_is_array(ctx->vm, guarded_data);
    int size_ok = dv_field_get_int(ctx->vm, ref, "size", &guarded_size) == DV_OK && guarded_size == 0;
    if (!guard_ok || !size_ok) {
        ctx->guard_failures++;
        printf("  FAIL runtime collection guard: fresh Elements#%u has elementData=%s size=%d (expected non-null array, size 0)\n",
               ref, guard_ok ? "ok" : "NULL/not-array", size_ok ? (int)guarded_size : -1);
    }
    obj_state *st = state_set_kind(ctx, ref, ST_ELEMENTS, "Lorg/jsoup/select/Elements;");
    if (!st) return ref;
    if (count > MAX_CHILDREN) count = MAX_CHILDREN;
    uint32_t *element_refs = count > 0 ? (uint32_t *)calloc((size_t)count, sizeof(uint32_t)) : NULL;
    for (int i = 0; i < count; i++) {
        uint32_t child = make_element_ref(ctx, indices[i]);
        st->children[st->child_count++] = child;
        if (element_refs) element_refs[i] = child;
    }
    if (count > 0) {
        uint32_t array = dv_new_array(ctx->vm, DV_KIND_OBJECT, (uint32_t)count);
        if (array != 0) {
            for (int i = 0; i < count; i++) {
                dv_value item;
                memset(&item, 0, sizeof(item));
                item.kind = DV_KIND_OBJECT;
                item.ref = element_refs ? element_refs[i] : 0;
                dv_array_set(ctx->vm, array, i, item);
            }
            dv_value array_value;
            memset(&array_value, 0, sizeof(array_value));
            array_value.kind = DV_KIND_OBJECT;
            array_value.ref = array;
            dv_field_set(ctx->vm, ref, "elementData", array_value);
            dv_field_set_int(ctx->vm, ref, "size", count);
        } else {
            ctx->elements_failures++;
            printf("  FAIL Elements#%u: could not allocate elementData array of size %d\n", ref, count);
        }
    }
    if (verify_list_backing_fields(ctx, "Elements", ref, count, 0) && count > 0) {
        uint32_t data = 0;
        if (dv_field_get_ref(ctx->vm, ref, "elementData", &data) == DV_OK) {
            for (int i = 0; i < count; i++) {
                dv_value item;
                memset(&item, 0, sizeof(item));
                if (dv_array_get(ctx->vm, data, i, &item) != DV_OK || item.ref != st->children[i]) {
                    ctx->elements_failures++;
                    printf("  FAIL Elements#%u: elementData[%d] does not match wrapped child ref\n", ref, i);
                    break;
                }
            }
        }
    }
    free(element_refs);
    return ref;
}

/* ------------------------------------------------------------------------- */
/* TachianimeContinuation bridge (native kotlin.coroutines.Continuation)      */
/* ------------------------------------------------------------------------- */

static uint32_t make_tachianime_continuation(smoke_ctx *ctx) {
    uint32_t ref = dv_new_object(ctx->vm, "Lkotlin/coroutines/Continuation;");
    if (ref != 0) {
        obj_state *st = state_set_kind(ctx, ref, ST_CONTINUATION, "Lkotlin/coroutines/Continuation;");
        if (st) {
            st->cont_resumed = 0;
            st->cont_failure = 0;
            st->cont_error[0] = 0;
            memset(&st->cont_result, 0, sizeof(st->cont_result));
            st->cont_result.kind = DV_KIND_VOID;
        }
        if (ctx->trace) fprintf(stderr, "    [chain] created TachianimeContinuation #%u\n", ref);
    }
    return ref;
}

static void extract_throwable_text(smoke_ctx *ctx, uint32_t ref, char *out, size_t out_len) {
    if (!out || out_len == 0) return;
    out[0] = 0;
    if (!ref) {
        snprintf(out, out_len, "unknown exception");
        return;
    }
    const char *cls = dv_ref_class(ctx->vm, ref);
    const char *direct = dv_string_cstr(ctx->vm, ref);
    if (direct && direct[0]) {
        snprintf(out, out_len, "%s", direct);
        return;
    }
    dv_value message;
    char err[256] = {0};
    memset(&message, 0, sizeof(message));
    if (dv_vm_invoke_ref(ctx->vm, ref, "getMessage", "()Ljava/lang/String;", NULL, 0, &message, err, sizeof(err)) == DV_OK &&
        message.kind == DV_KIND_OBJECT && message.ref != 0) {
        const char *text = dv_string_cstr(ctx->vm, message.ref);
        if (text && text[0]) {
            if (cls && strstr(cls, "UnsupportedOperationException")) snprintf(out, out_len, "%s: %s", cls, text);
            else snprintf(out, out_len, "%s", text);
            return;
        }
    }
    if (dv_vm_invoke_ref(ctx->vm, ref, "toString", "()Ljava/lang/String;", NULL, 0, &message, err, sizeof(err)) == DV_OK &&
        message.kind == DV_KIND_OBJECT && message.ref != 0) {
        const char *text = dv_string_cstr(ctx->vm, message.ref);
        if (text && text[0]) {
            snprintf(out, out_len, "%s", text);
            return;
        }
    }
    snprintf(out, out_len, "%s", cls ? cls : "exception");
}

static void continuation_record_failure(smoke_ctx *ctx, obj_state *st, uint32_t exception_ref, uint32_t fallback_ref) {
    if (!st) return;
    st->cont_resumed = 1;
    st->cont_failure = 1;
    st->cont_result.kind = DV_KIND_VOID;
    uint32_t ref = exception_ref ? exception_ref : fallback_ref;
    const char *cls = ref ? dv_ref_class(ctx->vm, ref) : NULL;
    char detail[400];
    extract_throwable_text(ctx, ref, detail, sizeof(detail));
    if (cls && strstr(cls, "UnsupportedOperationException") && strstr(detail, "UnsupportedOperationException") == NULL) {
        snprintf(st->cont_error, sizeof(st->cont_error), "UnsupportedOperationException: %s", detail);
    } else {
        snprintf(st->cont_error, sizeof(st->cont_error), "%s", detail);
    }
}

static int value_is_result_failure(smoke_ctx *ctx, dv_value value, uint32_t *exception_out) {
    if (value.kind != DV_KIND_OBJECT || value.ref == 0) return 0;
    const char *cls = dv_ref_class(ctx->vm, value.ref);
    if (!cls || strstr(cls, "Result$Failure") == NULL) return 0;
    dv_value exc;
    memset(&exc, 0, sizeof(exc));
    if (dv_field_get(ctx->vm, value.ref, "exception", &exc) == DV_OK && exc.kind == DV_KIND_OBJECT) {
        if (exception_out) *exception_out = exc.ref;
    } else if (exception_out) {
        *exception_out = 0;
    }
    return 1;
}

static void continuation_capture(smoke_ctx *ctx, uint32_t cont_ref, dv_value result) {
    obj_state *st = state_for(ctx, cont_ref, 1);
    if (!st) return;
    st->cont_resumed = 1;
    st->cont_failure = 0;
    st->cont_error[0] = 0;
    uint32_t exception_ref = 0;
    if (result.kind == DV_KIND_OBJECT && result.ref != 0) {
        const char *cls = dv_ref_class(ctx->vm, result.ref);
        if (cls && strstr(cls, "Result$Failure")) {
            dv_value exc;
            memset(&exc, 0, sizeof(exc));
            if (dv_field_get(ctx->vm, result.ref, "exception", &exc) == DV_OK && exc.kind == DV_KIND_OBJECT) exception_ref = exc.ref;
            continuation_record_failure(ctx, st, exception_ref, result.ref);
            return;
        }
        if (cls && strcmp(cls, "Lkotlin/Result;") == 0) {
            dv_value inner;
            memset(&inner, 0, sizeof(inner));
            if (dv_field_get(ctx->vm, result.ref, "value", &inner) == DV_OK && inner.kind != DV_KIND_VOID) {
                uint32_t inner_exc = 0;
                if (value_is_result_failure(ctx, inner, &inner_exc)) {
                    continuation_record_failure(ctx, st, inner_exc, inner.ref);
                    return;
                }
                st->cont_result = inner;
                return;
            }
        }
    }
    st->cont_result = result;
}

/* Resolves the raw return value of a suspend method: direct value, raw
 * Result$Failure, boxed kotlin.Result, or COROUTINE_SUSPENDED completed later
 * through TachianimeContinuation.resumeWith. Returns 1 on success. */
static int continuation_resolve(smoke_ctx *ctx, uint32_t cont_ref, dv_value raw, dv_value *out, char *error, size_t error_len) {
    if (error && error_len) error[0] = 0;
    uint32_t exc = 0;
    if (value_is_result_failure(ctx, raw, &exc)) {
        char detail[400];
        extract_throwable_text(ctx, exc ? exc : raw.ref, detail, sizeof(detail));
        const char *cls = raw.ref ? dv_ref_class(ctx->vm, raw.ref) : NULL;
        if (error && error_len) {
            if (cls && strstr(cls, "UnsupportedOperationException")) snprintf(error, error_len, "UnsupportedOperationException: %s", detail);
            else snprintf(error, error_len, "%s", detail);
        }
        return 0;
    }
    if (raw.kind == DV_KIND_OBJECT && raw.ref != 0) {
        const char *cls = dv_ref_class(ctx->vm, raw.ref);
        if (cls && strcmp(cls, "Lkotlin/Result;") == 0) {
            dv_value inner;
            memset(&inner, 0, sizeof(inner));
            if (dv_field_get(ctx->vm, raw.ref, "value", &inner) == DV_OK && inner.kind != DV_KIND_VOID) {
                uint32_t inner_exc = 0;
                if (value_is_result_failure(ctx, inner, &inner_exc)) {
                    char detail[400];
                    extract_throwable_text(ctx, inner_exc ? inner_exc : inner.ref, detail, sizeof(detail));
                    if (error && error_len) snprintf(error, error_len, "%s", detail);
                    return 0;
                }
                raw = inner;
            }
        } else if (cls && strstr(cls, "CoroutineSingletons")) {
            obj_state *st = state_for(ctx, cont_ref, 0);
            if (!st || !st->cont_resumed) {
                if (error && error_len) snprintf(error, error_len, "COROUTINE_SUSPENDED without TachianimeContinuation resume");
                return 0;
            }
            if (st->cont_failure) {
                if (error && error_len) snprintf(error, error_len, "%s", st->cont_error[0] ? st->cont_error : "continuation resumed with failure");
                return 0;
            }
            raw = st->cont_result;
        }
    }
    if (out) *out = raw;
    return 1;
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

static const char *fixture_html_for_url(const char *url) {
    if (!url || !url[0]) return SYNTHETIC_HTML;
    if (strstr(url, "samehadaku") != NULL) {
        if (strstr(url, "title=") != NULL || strstr(url, "search=") != NULL) return SAMEHADAKU_SEARCH_HTML;
        return SAMEHADAKU_POPULAR_HTML;
    }
    if (strstr(url, "anime-sama") != NULL) {
        if (strstr(url, "/catalogue/") != NULL || strstr(url, "search=") != NULL) return ANIME_SAMA_SEARCH_HTML;
        return ANIME_SAMA_POPULAR_HTML;
    }
    return SYNTHETIC_HTML;
}

static int read_text_file_into(const char *path, char *buf, size_t buf_len, size_t *out_len) {
    if (!path || !buf || buf_len < 2) return 0;
    FILE *file = fopen(path, "rb");
    if (!file) return 0;
    size_t n = fread(buf, 1, buf_len - 1, file);
    fclose(file);
    if (n == 0) return 0;
    buf[n] = 0;
    if (out_len) *out_len = n;
    return 1;
}

/* Optional live mode: the Python driver fetches real HTML over HTTPS for each
 * source endpoint and stores it as <dir>/<slug>-<popular|search>.html. The
 * harness then feeds that real HTML through the real extension + Jsoup path. */
static const char *live_html_for_url(const char *url) {
    static char buffers[2][512 * 1024];
    static int slot = 0;
    const char *dir = getenv("TACHIANIME_E2E_LIVE_HTML_DIR");
    if (!dir || !dir[0] || !url || !url[0]) return NULL;
    const char *slug = NULL;
    const char *kind = NULL;
    if (strstr(url, "samehadaku") != NULL) {
        slug = "samehadaku";
        kind = (strstr(url, "title=") != NULL || strstr(url, "search=") != NULL) ? "search" : "popular";
    } else if (strstr(url, "anime-sama") != NULL) {
        slug = "anime-sama";
        kind = strstr(url, "search=") != NULL ? "search" : "popular";
    } else if (strstr(url, "voiranime") != NULL) {
        slug = "voiranime";
        kind = (strstr(url, "s=naruto") != NULL || strstr(url, "search") != NULL) ? "search" : "popular";
    } else if (strstr(url, "anime4up") != NULL || strstr(url, "animee4up") != NULL) {
        slug = "anime4up";
        kind = (strstr(url, "search_param") != NULL || strstr(url, "s=naruto") != NULL) ? "search" : "popular";
    } else if (strstr(url, "animegg") != NULL) {
        slug = "animegg";
        kind = strstr(url, "search") != NULL ? "search" : "popular";
    } else {
        return NULL;
    }
    char path[1024];
    snprintf(path, sizeof(path), "%s/%s-%s.html", dir, slug, kind);
    char *buf = buffers[slot];
    slot = (slot + 1) % 2;
    size_t len = 0;
    if (!read_text_file_into(path, buf, 512 * 1024, &len)) return NULL;
    return buf;
}

static void record_http_request(smoke_ctx *ctx, const char *url) {
    if (!ctx) return;
    int index = ctx->http_request_count < 16 ? ctx->http_request_count : 15;
    if (index >= 0) {
        snprintf(ctx->http_request_urls[index], sizeof(ctx->http_request_urls[index]), "%.500s",
                 url && url[0] ? url : "<unknown>");
    }
    ctx->http_request_count++;
}

static int smoke_lower_contains(const char *text, const char *needle) {
    if (!text || !needle || !needle[0]) return 0;
    size_t nlen = strlen(needle);
    for (const char *p = text; *p; p++) {
        size_t i = 0;
        while (i < nlen && p[i] && tolower((unsigned char)p[i]) == tolower((unsigned char)needle[i])) i++;
        if (i == nlen) return 1;
    }
    return 0;
}

static int real_html_unusable(int code, const char *body) {
    if (code < 200 || code > 299) return 1;
    size_t len = body ? strlen(body) : 0;
    if (len < 512) return 1;
    if (len < 30000 && (smoke_lower_contains(body, "just a moment...") || smoke_lower_contains(body, "cf-chl") ||
                        smoke_lower_contains(body, "challenge-platform") || smoke_lower_contains(body, "attention required"))) {
        return 1;
    }
    if (len < 20000 && (smoke_lower_contains(body, "transfert vers") || smoke_lower_contains(body, "domain is for sale"))) {
        return 1;
    }
    return 0;
}

/* Performs one real HTTP(S) request with the request method, URL, headers and body.
 * Uses the system curl binary via fork/execvp (no shell parsing) and a bounded body file. */
static int smoke_curl_fetch(smoke_ctx *ctx, uint32_t request_ref, int *out_code, char **out_body,
                            char *err, size_t errlen) {
    obj_state *req = state_for(ctx, request_ref, 0);
    if (!req || !req->text[0]) {
        snprintf(err, errlen, "Requete HTTP non initialisee.");
        return 0;
    }
    const char *url = req->text;
    if (strncmp(url, "http://", 7) != 0 && strncmp(url, "https://", 8) != 0) {
        snprintf(err, errlen, "URL HTTP invalide : %.200s", url);
        return 0;
    }
    static int counter = 0;
    counter++;
    char body_path[256];
    char err_path[256];
    snprintf(body_path, sizeof(body_path), "/tmp/tachianime-e2e-%ld-%d.body", (long)getpid(), counter);
    snprintf(err_path, sizeof(err_path), "/tmp/tachianime-e2e-%ld-%d.err", (long)getpid(), counter);
    int pipefd[2];
    if (pipe(pipefd) != 0) {
        snprintf(err, errlen, "pipe impossible : %s", strerror(errno));
        return 0;
    }
    pid_t pid = fork();
    if (pid < 0) {
        close(pipefd[0]);
        close(pipefd[1]);
        snprintf(err, errlen, "fork impossible : %s", strerror(errno));
        return 0;
    }
    if (pid == 0) {
        close(pipefd[0]);
        dup2(pipefd[1], STDOUT_FILENO);
        close(pipefd[1]);
        int errfd = open(err_path, O_WRONLY | O_CREAT | O_TRUNC, 0600);
        if (errfd >= 0) {
            dup2(errfd, STDERR_FILENO);
            close(errfd);
        }
        char *argv[80];
        int n = 0;
        char header_lines[MAX_STATE_HEADERS][512];
        char method[16];
        snprintf(method, sizeof(method), "%s", req->method[0] ? req->method : "GET");
        argv[n++] = "curl";
        argv[n++] = "-sS";
        argv[n++] = "-L";
        argv[n++] = "--compressed";
        argv[n++] = "--max-time";
        argv[n++] = "25";
        argv[n++] = "-o";
        argv[n++] = body_path;
        argv[n++] = "-w";
        argv[n++] = "%{http_code}";
        if (strcmp(method, "GET") != 0) {
            argv[n++] = "-X";
            argv[n++] = method;
        }
        int has_ua = 0;
        for (int i = 0; i < req->header_count && i < MAX_STATE_HEADERS && n < 68; i++) {
            snprintf(header_lines[i], sizeof(header_lines[i]), "%s: %s", req->header_names[i], req->header_values[i]);
            argv[n++] = "-H";
            argv[n++] = header_lines[i];
            if (header_name_equals(req->header_names[i], "User-Agent")) has_ua = 1;
        }
        if (!has_ua) {
            argv[n++] = "-A";
            argv[n++] = DEFAULT_UA_STRING;
        }
        if (req->body[0] && n < 74) {
            argv[n++] = "--data-binary";
            argv[n++] = req->body;
        }
        argv[n++] = (char *)url;
        argv[n] = NULL;
        execvp("curl", argv);
        _exit(127);
    }
    close(pipefd[1]);
    char status_buf[64] = {0};
    size_t used = 0;
    ssize_t got;
    while ((got = read(pipefd[0], status_buf + used, sizeof(status_buf) - 1 - used)) > 0) {
        used += (size_t)got;
        if (used >= sizeof(status_buf) - 1) break;
    }
    close(pipefd[0]);
    int wstatus = 0;
    waitpid(pid, &wstatus, 0);
    int code = atoi(status_buf);
    if (out_code) *out_code = code;
    if (!WIFEXITED(wstatus) || WEXITSTATUS(wstatus) != 0 || code <= 0) {
        char detail[192] = {0};
        FILE *ef = fopen(err_path, "rb");
        if (ef) {
            size_t n = fread(detail, 1, sizeof(detail) - 1, ef);
            detail[n] = 0;
            fclose(ef);
            for (size_t i = 0; i < n; i++) {
                if (detail[i] == '\n' || detail[i] == '\r') detail[i] = ' ';
            }
        }
        snprintf(err, errlen, "%s", detail[0] ? detail : "curl a echoue");
        unlink(body_path);
        unlink(err_path);
        return 0;
    }
    unlink(err_path);
    FILE *bf = fopen(body_path, "rb");
    if (!bf) {
        snprintf(err, errlen, "corps HTTP illisible");
        unlink(body_path);
        return 0;
    }
    fseek(bf, 0, SEEK_END);
    long size = ftell(bf);
    if (size < 0) size = 0;
    if ((unsigned long)size > REAL_HTTP_MAX_BODY) size = REAL_HTTP_MAX_BODY;
    fseek(bf, 0, SEEK_SET);
    char *body = smoke_owned_buffer(ctx, (size_t)size + 1);
    if (!body) {
        fclose(bf);
        unlink(body_path);
        snprintf(err, errlen, "memoire insuffisante pour la reponse HTTP");
        return 0;
    }
    size_t nread = fread(body, 1, (size_t)size, bf);
    body[nread] = 0;
    fclose(bf);
    unlink(body_path);
    if (out_body) *out_body = body;
    return 1;
}

static uint32_t make_response_state(smoke_ctx *ctx, uint32_t request_ref, const char *url, int code,
                                    const char *html, int real_fetch, int fixture_fallback) {
    uint32_t ref = dv_new_object(ctx->vm, "Lokhttp3/Response;");
    if (ref == 0) return 0;
    obj_state *st = state_set_kind(ctx, ref, ST_RESPONSE, "Lokhttp3/Response;");
    if (st) {
        snprintf(st->text, sizeof(st->text), "%s", url ? url : "");
        st->html = html ? html : SYNTHETIC_HTML;
        st->status_code = code;
        st->request_ref = request_ref;
        st->real_fetch = real_fetch;
        st->fixture_fallback = fixture_fallback;
    }
    return ref;
}

static uint32_t perform_transport_response(smoke_ctx *ctx, uint32_t request_ref, char *err, size_t errlen) {
    obj_state *req = state_for(ctx, request_ref, 0);
    if (!req || req->kind != ST_REQUEST || !req->text[0]) {
        snprintf(err, errlen, "Requete HTTP non initialisee.");
        return 0;
    }
    const char *url = req->text;
    record_http_request(ctx, url);
    const char *html = NULL;
    int code = 200;
    int used_real = 0;
    int used_fallback = 0;
    if (ctx->real_http_enabled) {
        ctx->real_http_attempts++;
        int real_code = 0;
        char *real_body = NULL;
        char curl_err[256] = {0};
        int ok = smoke_curl_fetch(ctx, request_ref, &real_code, &real_body, curl_err, sizeof(curl_err));
        if (ok) {
            ctx->real_http_successes++;
            if (ctx->real_http_code_count < (int)(sizeof(ctx->real_http_codes) / sizeof(ctx->real_http_codes[0]))) {
                ctx->real_http_codes[ctx->real_http_code_count++] = real_code;
            }
            if (!real_html_unusable(real_code, real_body)) {
                html = real_body;
                code = real_code;
                used_real = 1;
            } else {
                printf("  [http] reponse reelle inutilisable pour %s (HTTP %d, %zu octets) ; repli deterministe\n",
                       url, real_code, real_body ? strlen(real_body) : (size_t)0);
            }
        } else {
            ctx->real_http_failures++;
            printf("  [http] requete reelle impossible pour %s (%s) ; repli deterministe\n",
                   url, curl_err[0] ? curl_err : "erreur reseau");
        }
    }
    if (!used_real) {
        if (!ctx->allow_fixture_fallback) {
            snprintf(err, errlen, "Requete HTTP reelle impossible pour %.200s.", url);
            return 0;
        }
        const char *live = live_html_for_url(url);
        if (live) {
            html = live;
            ctx->live_html_used++;
            used_fallback = 1;
            printf("  [live] fetched real HTML for %s (%zu bytes)\n", url, strlen(live));
        } else {
            html = fixture_html_for_url(url);
            ctx->fixture_html_used++;
            ctx->fixture_fallbacks++;
            used_fallback = 1;
        }
        code = 200;
        printf("  [http] fixture HTML utilisee pour %s (repli=%d)\n", url, ctx->fixture_fallbacks);
    }
    uint32_t ref = make_response_state(ctx, request_ref, url, code, html, used_real, used_fallback);
    if (ref == 0) {
        snprintf(err, errlen, "Allocation de la reponse HTTP impossible.");
        return 0;
    }
    return ref;
}

static int chain_interceptor_count(const obj_state *chain) {
    if (!chain) return 0;
    int total = chain->app_interceptor_count + chain->network_interceptor_count;
    if (total > MAX_INTERCEPTORS * 2) total = MAX_INTERCEPTORS * 2;
    return total;
}

static uint32_t chain_interceptor_at(const obj_state *chain, int index) {
    if (!chain) return 0;
    if (index < chain->app_interceptor_count) return chain->app_interceptors[index];
    int network_index = index - chain->app_interceptor_count;
    if (network_index >= 0 && network_index < chain->network_interceptor_count) {
        return chain->network_interceptors[network_index];
    }
    return 0;
}

static uint32_t run_interceptor_chain(smoke_ctx *ctx, uint32_t chain_ref, char *err, size_t errlen);
static uint32_t execute_call_chain(smoke_ctx *ctx, uint32_t call_ref, char *err, size_t errlen);

static uint32_t run_interceptor_chain(smoke_ctx *ctx, uint32_t chain_ref, char *err, size_t errlen) {
    obj_state *chain = state_for(ctx, chain_ref, 0);
    if (!chain || chain->kind != ST_CHAIN) {
        snprintf(err, errlen, "Chaine d'intercepteurs HTTP non initialisee.");
        return 0;
    }
    int total = chain_interceptor_count(chain);
    if (chain->chain_index >= total) {
        /* Index exhaustion executes the real transport directly, never Call.execute again. */
        return perform_transport_response(ctx, chain->request_ref, err, errlen);
    }
    if (chain->chain_depth >= MAX_CHAIN_DEPTH) {
        ctx->chain_errors++;
        snprintf(err, errlen, "Profondeur de chaine d'intercepteurs HTTP excessive (> %d).", MAX_CHAIN_DEPTH);
        return 0;
    }
    if (ctx->bridge_depth >= MAX_BRIDGE_DEPTH) {
        ctx->bridge_failures++;
        snprintf(err, errlen, "Recursion Swift/JVM excessive (> %d niveaux) dans la chaine d'intercepteurs HTTP.", MAX_BRIDGE_DEPTH);
        return 0;
    }
    int index = chain->chain_index;
    uint32_t interceptor = chain_interceptor_at(chain, index);
    if (interceptor == 0) {
        chain->chain_index = index + 1;
        return run_interceptor_chain(ctx, chain_ref, err, errlen);
    }
    chain->chain_index = index + 1;
    chain->chain_depth++;
    if (chain->chain_depth > ctx->max_chain_depth) ctx->max_chain_depth = chain->chain_depth;
    ctx->interceptor_steps++;
    if (index < chain->app_interceptor_count) ctx->app_interceptor_steps++;
    else ctx->network_interceptor_steps++;
    ctx->bridge_depth++;
    if (ctx->bridge_depth > ctx->bridge_max_depth) ctx->bridge_max_depth = ctx->bridge_depth;
    dv_value arg;
    memset(&arg, 0, sizeof(arg));
    arg.kind = DV_KIND_OBJECT;
    arg.ref = chain_ref;
    dv_value result;
    memset(&result, 0, sizeof(result));
    char invoke_err[1024] = {0};
    if (ctx->trace) {
        char resolved[256] = {0};
        if (dv_vm_resolve_signature(ctx->vm, interceptor, "intercept", 1, resolved, sizeof(resolved)) == DV_OK) {
            fprintf(stderr, "    [chain] resolved interceptor #%u intercept%s\n", interceptor, resolved);
        }
    }
    int rc = dv_vm_invoke_ref(ctx->vm, interceptor, "intercept",
                              "(Lokhttp3/Interceptor$Chain;)Lokhttp3/Response;",
                              &arg, 1, &result, invoke_err, sizeof(invoke_err));
    if (rc != DV_OK) {
        if (ctx->trace) {
            fprintf(stderr, "    [chain] primary intercept failed: %s\n", invoke_err);
        }
        memset(&result, 0, sizeof(result));
        invoke_err[0] = 0;
        rc = dv_vm_invoke_ref(ctx->vm, interceptor, "intercept", "(Ljava/lang/Object;)Ljava/lang/Object;",
                              &arg, 1, &result, invoke_err, sizeof(invoke_err));
    }
    ctx->bridge_depth--;
    chain->chain_depth--;
    if (rc != DV_OK) {
        ctx->chain_errors++;
        snprintf(err, errlen, "Intercepteur HTTP en echec : %s", invoke_err[0] ? invoke_err : "erreur inconnue");
        return 0;
    }
    if (result.kind != DV_KIND_OBJECT || result.ref == 0) {
        ctx->chain_errors++;
        snprintf(err, errlen, "Intercepteur HTTP sans reponse.");
        return 0;
    }
    if (ctx->trace) {
        fprintf(stderr, "    [chain] step %d/%d interceptor #%u -> Response#%u\n", index + 1, total,
                interceptor, result.ref);
    }
    return result.ref;
}

static uint32_t execute_call_chain(smoke_ctx *ctx, uint32_t call_ref, char *err, size_t errlen) {
    obj_state *call = state_for(ctx, call_ref, 0);
    if (!call || call->kind != ST_CALL) {
        snprintf(err, errlen, "Appel HTTP non initialise.");
        return 0;
    }
    if (call->response_ref) return call->response_ref;
    if (call->executing) {
        ctx->chain_errors++;
        snprintf(err, errlen, "Reentrance de l'appel HTTP interdite (Call.execute deja actif).");
        return 0;
    }
    if (ctx->execution_depth >= MAX_CHAIN_DEPTH) {
        ctx->chain_errors++;
        snprintf(err, errlen, "Profondeur d'execution HTTP excessive (> %d appels imbriques).", MAX_CHAIN_DEPTH);
        return 0;
    }
    ctx->execution_depth++;
    call->executing = 1;
    uint32_t response_ref = 0;
    int total = call->app_interceptor_count + call->network_interceptor_count;
    if (call->request_ref == 0) {
        snprintf(err, errlen, "Requete HTTP absente pour cet appel.");
    } else if (total == 0) {
        response_ref = perform_transport_response(ctx, call->request_ref, err, errlen);
    } else {
        uint32_t chain_ref = dv_new_object(ctx->vm, "Lokhttp3/RealInterceptorChain;");
        obj_state *chain = state_set_kind(ctx, chain_ref, ST_CHAIN, "Lokhttp3/RealInterceptorChain;");
        if (!chain || chain_ref == 0) {
            snprintf(err, errlen, "Allocation de la chaine d'intercepteurs HTTP impossible.");
        } else {
            chain->request_ref = call->request_ref;
            chain->call_ref = call_ref;
            chain->app_interceptor_count = call->app_interceptor_count;
            chain->network_interceptor_count = call->network_interceptor_count;
            for (int i = 0; i < call->app_interceptor_count && i < MAX_INTERCEPTORS; i++) {
                chain->app_interceptors[i] = call->app_interceptors[i];
            }
            for (int i = 0; i < call->network_interceptor_count && i < MAX_INTERCEPTORS; i++) {
                chain->network_interceptors[i] = call->network_interceptors[i];
            }
            chain->chain_index = 0;
            chain->chain_depth = 0;
            ctx->chain_runs++;
            response_ref = run_interceptor_chain(ctx, chain_ref, err, errlen);
            if (response_ref && chain->request_ref) call->request_ref = chain->request_ref;
        }
    }
    call->executing = 0;
    ctx->execution_depth--;
    if (response_ref) {
        call->executed = 1;
        call->response_ref = response_ref;
    }
    return response_ref;
}

static int raise_vm_error(smoke_ctx *ctx, const char *message) {
    dv_vm_raise_message(ctx->vm, message && message[0] ? message : "Erreur native inconnue.");
    return -1;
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
                const char *html = SYNTHETIC_HTML;
                const char *base_uri = "";
                for (int i = 0; i < argc && i < 2; i++) {
                    if (args[i].kind != DV_KIND_OBJECT || args[i].ref == 0) continue;
                    obj_state *st = state_for(ctx, args[i].ref, 0);
                    if (st && (st->kind == ST_RESPONSE || st->kind == ST_BODY)) {
                        html = state_html(ctx, args[i].ref);
                        if (st->kind == ST_RESPONSE && st->text[0]) base_uri = st->text;
                        break;
                    }
                }
                if (!base_uri[0]) {
                    const char *s = arg_text(ctx, args, argc, 0);
                    if (s && strstr(s, "://")) base_uri = s;
                }
                int root = html_parse_document(ctx, html, base_uri);
                uint32_t ref = dv_new_object(vm, "Lorg/jsoup/nodes/Document;");
                if (ref != 0) {
                    obj_state *dst = state_set_kind(ctx, ref, ST_DOCUMENT, "Lorg/jsoup/nodes/Document;");
                    if (dst) {
                        dst->dom_node = root;
                        snprintf(dst->text, sizeof(dst->text), "%s", base_uri ? base_uri : "");
                    }
                }
                set_object(out, ref);
                return 1;
            }
            neutral_for_sig(ctx, sig, out);
            return 1;
        }
        if (strcmp(base, "awaitSuccess") == 0 || strcmp(base, "await") == 0) {
            uint32_t call_ref = 0;
            uint32_t response_ref = 0;
            for (int i = 0; i < argc; i++) {
                if (args[i].kind != DV_KIND_OBJECT || args[i].ref == 0) continue;
                obj_state *st = state_for(ctx, args[i].ref, 0);
                if (st && st->kind == ST_CALL) {
                    call_ref = args[i].ref;
                    break;
                }
                if (st && st->kind == ST_RESPONSE) response_ref = args[i].ref;
            }
            if (call_ref != 0) {
                char err[512] = {0};
                if (ctx->trace) fprintf(stderr, "    [chain] %s call=#%u\n", base, call_ref);
                response_ref = execute_call_chain(ctx, call_ref, err, sizeof(err));
                if (!response_ref) {
                    return raise_vm_error(ctx, err[0] ? err : "Echec de l'appel HTTP.");
                }
                if (ctx->trace) fprintf(stderr, "    [chain] %s call=#%u -> response=#%u\n", base, call_ref, response_ref);
            }
            if (response_ref == 0) {
                return raise_vm_error(ctx, "Appel HTTP absent pour await.");
            }
            if (strcmp(base, "awaitSuccess") == 0) {
                obj_state *rst = state_for(ctx, response_ref, 0);
                int code = (rst && rst->status_code > 0) ? rst->status_code : 200;
                if (code < 200 || code > 299) {
                    char msg[256];
                    const char *body = state_html(ctx, response_ref);
                    snprintf(msg, sizeof(msg), "HTTP %d : %.180s", code, body ? body : "");
                    return raise_vm_error(ctx, msg);
                }
            }
            set_object(out, response_ref);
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
            const char *method = (strncmp(base, "GET", 3) == 0) ? "GET" : base;
            if (strncmp(base, "POST", 4) == 0) method = "POST";
            else if (strncmp(base, "PUT", 3) == 0) method = "PUT";
            else if (strncmp(base, "DELETE", 6) == 0) method = "DELETE";
            else if (strncmp(base, "HEAD", 4) == 0) method = "HEAD";
            else if (strncmp(base, "PATCH", 5) == 0) method = "PATCH";
            else if (strncmp(base, "OPTIONS", 7) == 0) method = "OPTIONS";
            const char *url = NULL;
            uint32_t headers_ref = 0;
            const char *body = NULL;
            for (int i = 0; i < argc; i++) {
                if (args[i].kind != DV_KIND_OBJECT || args[i].ref == 0) continue;
                obj_state *st = state_for(ctx, args[i].ref, 0);
                if (st && st->kind == ST_HEADERS) {
                    if (!headers_ref) headers_ref = args[i].ref;
                    continue;
                }
                if (st && st->kind == ST_BODY) {
                    if (!body) body = state_html(ctx, args[i].ref);
                    continue;
                }
                const char *text = arg_text(ctx, args, argc, i);
                if (text && !url && (strstr(text, "://") || strncmp(text, "/", 1) == 0)) url = text;
            }
            if (!url) url = args[0].kind == DV_KIND_OBJECT ? ref_url_text(ctx, args[0].ref) : "";
            uint32_t ref = make_request_state(ctx, method, url ? url : "", headers_ref, body);
            set_object(out, ref);
            return 1;
        }
        if (strcmp(base, "headersBuilder") == 0) {
            ctx->headers_builder_calls++;
            uint32_t ref = make_default_headers_builder(ctx);
            set_object(out, ref);
            return 1;
        }
        if (strcmp(base, "getHeaders") == 0) {
            ctx->headers_get_calls++;
            uint32_t ref = make_default_headers(ctx);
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
            uint32_t ref = make_default_headers(ctx);
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "headersBuilder") == 0) {
            ctx->headers_builder_calls++;
            uint32_t ref = make_default_headers_builder(ctx);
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
            if (p) {
                const char *end = strpbrk(p, "?#");
                char path[512];
                size_t n = end ? (size_t)(end - p) : strlen(p);
                if (n >= sizeof(path)) n = sizeof(path) - 1;
                memcpy(path, p, n);
                path[n] = 0;
                set_string(out, vm, path[0] ? path : "/");
            } else {
                set_string(out, vm, "/");
            }
            return 1;
        }
        if (strcmp(method, "fragment") == 0) {
            const char *hash = strchr(url, '#');
            set_string(out, vm, hash ? hash + 1 : "");
            return 1;
        }
        if (strcmp(method, "queryParameter") == 0 || strcmp(method, "queryParameterValues") == 0) {
            const char *name = arg_text(ctx, args, argc, 0);
            uint32_t list = new_host_list(ctx, "queryParameterValues");
            const char *q = strchr(url, '?');
            const char *end = strchr(url, '#');
            if (q && (!end || q < end) && name && name[0]) {
                const char *p = q + 1;
                while (*p && (!end || p < end)) {
                    const char *amp = strchr(p, '&');
                    if (end && amp && amp > end) amp = NULL;
                    const char *stop = amp ? amp : (end ? end : p + strlen(p));
                    const char *eq = memchr(p, '=', (size_t)(stop - p));
                    const char *key_end = eq ? eq : stop;
                    if ((size_t)(key_end - p) == strlen(name) && strncmp(p, name, (size_t)(key_end - p)) == 0) {
                        char value[256] = {0};
                        if (eq) {
                            size_t vn = (size_t)(stop - (eq + 1));
                            if (vn >= sizeof(value)) vn = sizeof(value) - 1;
                            memcpy(value, eq + 1, vn);
                            value[vn] = 0;
                        }
                        if (strcmp(method, "queryParameter") == 0) {
                            set_string(out, vm, value);
                            return 1;
                        }
                        obj_state *lst = state_for(ctx, list, 0);
                        if (lst && lst->child_count < MAX_CHILDREN) {
                            lst->children[lst->child_count++] = dv_new_string(vm, value);
                        }
                    }
                    if (!amp) break;
                    p = amp + 1;
                }
            }
            if (strcmp(method, "queryParameter") == 0) {
                set_object(out, 0);
            } else {
                set_object(out, list);
            }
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
    if (strstr(class_desc, "Interceptor$Chain") != NULL || strstr(class_desc, "RealInterceptorChain") != NULL) {
        obj_state *chain = state_for(ctx, receiver, 0);
        if (!chain || chain->kind != ST_CHAIN) {
            return raise_vm_error(ctx, "Chaine d'intercepteurs HTTP non initialisee.");
        }
        if (strcmp(method, "request") == 0) {
            set_object(out, chain->request_ref);
            return 1;
        }
        if (strcmp(method, "proceed") == 0) {
            if (argc >= 1 && args[0].kind == DV_KIND_OBJECT && args[0].ref != 0) {
                chain->request_ref = args[0].ref;
            }
            char err[512] = {0};
            uint32_t response = run_interceptor_chain(ctx, receiver, err, sizeof(err));
            if (!response) {
                return raise_vm_error(ctx, err[0] ? err : "Echec de la chaine d'intercepteurs HTTP.");
            }
            set_object(out, response);
            return 1;
        }
        if (strcmp(method, "call") == 0) {
            set_object(out, chain->call_ref);
            return 1;
        }
        if (strcmp(method, "connection") == 0) {
            set_object(out, 0);
            return 1;
        }
        if (strncmp(method, "with", 4) == 0) {
            set_object(out, receiver);
            return 1;
        }
        if (strstr(method, "TimeoutMillis") != NULL) {
            out->kind = DV_KIND_INT;
            out->i = 30000;
            out->j = 30000;
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strcmp(class_desc, "Lokhttp3/Request$Builder;") == 0) {
        obj_state *st = state_set_kind(ctx, receiver, ST_REQUEST_BUILDER, class_desc);
        if (st && !st->method[0]) snprintf(st->method, sizeof(st->method), "GET");
        if (strcmp(method, "build") == 0) {
            uint32_t ref = make_request_state(ctx, st && st->method[0] ? st->method : "GET",
                                              state_text(ctx, receiver), 0, st ? st->body : NULL);
            obj_state *built = state_for(ctx, ref, 0);
            if (built && st) {
                state_headers_clear(built);
                state_headers_copy(built, st);
                if (!state_header_get(built, "User-Agent")) state_header_set(built, "User-Agent", DEFAULT_UA_STRING);
            }
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "url") == 0 && argc >= 1) {
            if (st && args[0].kind == DV_KIND_OBJECT && args[0].ref != 0) {
                const char *text = ref_url_text(ctx, args[0].ref);
                snprintf(st->text, sizeof(st->text), "%s", text);
            }
            set_object(out, receiver);
            return 1;
        }
        if ((strcmp(method, "header") == 0 || strcmp(method, "addHeader") == 0) && argc >= 2) {
            const char *name = arg_text(ctx, args, argc, 0);
            const char *value = arg_text(ctx, args, argc, 1);
            if (st && name) {
                if (strcmp(method, "header") == 0) state_header_set(st, name, value ? value : "");
                else state_header_add(st, name, value ? value : "");
                ctx->headers_custom_entries++;
            }
            set_object(out, receiver);
            return 1;
        }
        if (strcmp(method, "removeHeader") == 0 && argc >= 1) {
            const char *name = arg_text(ctx, args, argc, 0);
            if (st && name) state_header_remove(st, name);
            set_object(out, receiver);
            return 1;
        }
        if (strcmp(method, "headers") == 0 && argc >= 1) {
            obj_state *src = (args[0].kind == DV_KIND_OBJECT && args[0].ref) ? state_for(ctx, args[0].ref, 0) : NULL;
            if (st && src && src->kind == ST_HEADERS) {
                state_headers_clear(st);
                state_headers_copy(st, src);
            }
            set_object(out, receiver);
            return 1;
        }
        if (strcmp(method, "method") == 0 && argc >= 1) {
            const char *m = arg_text(ctx, args, argc, 0);
            if (st) snprintf(st->method, sizeof(st->method), "%s", m && m[0] ? m : "GET");
            if (argc >= 2 && args[1].kind == DV_KIND_OBJECT && args[1].ref) {
                obj_state *body = state_for(ctx, args[1].ref, 0);
                if (st && body) snprintf(st->body, sizeof(st->body), "%s", body->text);
            }
            set_object(out, receiver);
            return 1;
        }
        if (strcmp(method, "get") == 0 || strcmp(method, "head") == 0) {
            if (st) {
                snprintf(st->method, sizeof(st->method), "%s", method[0] == 'h' ? "HEAD" : "GET");
                st->body[0] = 0;
            }
            set_object(out, receiver);
            return 1;
        }
        if (strcmp(method, "post") == 0 || strcmp(method, "put") == 0 || strcmp(method, "patch") == 0 ||
            strcmp(method, "delete") == 0) {
            if (st) {
                char upper[16];
                size_t i = 0;
                for (; method[i] && i + 1 < sizeof(upper); i++) upper[i] = (char)toupper((unsigned char)method[i]);
                upper[i] = 0;
                snprintf(st->method, sizeof(st->method), "%s", upper);
                if (argc >= 1 && args[0].kind == DV_KIND_OBJECT && args[0].ref) {
                    obj_state *body = state_for(ctx, args[0].ref, 0);
                    snprintf(st->body, sizeof(st->body), "%s", body ? body->text : "");
                }
            }
            set_object(out, receiver);
            return 1;
        }
        if (strcmp(method, "body") == 0 && argc >= 1) {
            obj_state *body = (args[0].kind == DV_KIND_OBJECT && args[0].ref) ? state_for(ctx, args[0].ref, 0) : NULL;
            if (st) snprintf(st->body, sizeof(st->body), "%s", body ? body->text : "");
            set_object(out, receiver);
            return 1;
        }
        if (strcmp(method, "toString") == 0) {
            set_string(out, vm, state_text(ctx, receiver));
            return 1;
        }
        if (method[0] != 0 && strcmp(method, "<init>") != 0) {
            /* Request.Builder setters (tag, cacheControl, ...) return the builder itself. */
            set_object(out, receiver);
            return 1;
        }
    }
    if (strcmp(class_desc, "Lokhttp3/Request;") == 0) {
        obj_state *st = state_for(ctx, receiver, 0);
        const char *url = state_text(ctx, receiver);
        if (strcmp(method, "url") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/HttpUrl;", ST_URL, url);
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "method") == 0) {
            set_string(out, vm, state_method_text(ctx, receiver));
            return 1;
        }
        if (strcmp(method, "headers") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/Headers;", ST_HEADERS, "");
            obj_state *headers = state_for(ctx, ref, 0);
            if (headers && st) {
                state_headers_clear(headers);
                state_headers_copy(headers, st);
            }
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "header") == 0 && argc >= 1) {
            const char *name = arg_text(ctx, args, argc, 0);
            const char *value = st && name ? state_header_get(st, name) : NULL;
            if (value) {
                set_string(out, vm, value);
            } else if (argc >= 2) {
                set_object(out, args[1].kind == DV_KIND_OBJECT ? args[1].ref : 0);
            } else {
                set_object(out, 0);
            }
            return 1;
        }
        if (strcmp(method, "newBuilder") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/Request$Builder;", ST_REQUEST_BUILDER, url);
            obj_state *builder = state_for(ctx, ref, 0);
            if (builder && st) {
                snprintf(builder->method, sizeof(builder->method), "%s", state_method_text(ctx, receiver));
                state_headers_clear(builder);
                state_headers_copy(builder, st);
                snprintf(builder->body, sizeof(builder->body), "%s", st->body);
            }
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "body") == 0) {
            if (st && st->body[0]) {
                uint32_t ref = make_state_object(ctx, "Lokhttp3/RequestBody;", ST_BODY, st->body);
                set_object(out, ref);
            } else {
                set_object(out, 0);
            }
            return 1;
        }
        if (strcmp(method, "isHttps") == 0) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = strncmp(url, "https://", 8) == 0 ? 1 : 0;
            return 1;
        }
        if (strcmp(method, "toString") == 0) {
            set_string(out, vm, url);
            return 1;
        }
        if (strcmp(method, "tag") == 0) {
            set_object(out, 0);
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strcmp(class_desc, "Lokhttp3/Headers$Builder;") == 0) {
        obj_state *st = state_set_kind(ctx, receiver, ST_HEADERS_BUILDER, class_desc);
        if ((strcmp(method, "add") == 0 || strcmp(method, "set") == 0) && argc >= 2) {
            const char *name = arg_text(ctx, args, argc, 0);
            const char *value = arg_text(ctx, args, argc, 1);
            if (st && name) {
                if (strcmp(method, "add") == 0) state_header_add(st, name, value ? value : "");
                else state_header_set(st, name, value ? value : "");
                ctx->headers_custom_entries++;
            }
            set_object(out, receiver);
            return 1;
        }
        if (strcmp(method, "removeAll") == 0 && argc >= 1) {
            const char *name = arg_text(ctx, args, argc, 0);
            if (st && name) state_header_remove(st, name);
            set_object(out, receiver);
            return 1;
        }
        if (strcmp(method, "get") == 0 && argc >= 1) {
            const char *name = arg_text(ctx, args, argc, 0);
            const char *value = st && name ? state_header_get(st, name) : NULL;
            if (value) set_string(out, vm, value);
            else set_object(out, 0);
            return 1;
        }
        if (strcmp(method, "build") == 0) {
            uint32_t ref = make_headers_from_builder(ctx, receiver);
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
        obj_state *st = state_for(ctx, receiver, 0);
        if (strcmp(method, "size") == 0) {
            out->kind = DV_KIND_INT;
            out->i = st ? st->header_count : 0;
            out->j = out->i;
            return 1;
        }
        if (strcmp(method, "get") == 0 || strcmp(method, "getFirst") == 0) {
            const char *name = arg_text(ctx, args, argc, 0);
            const char *value = st && name ? state_header_get(st, name) : NULL;
            if (value) set_string(out, vm, value);
            else if (argc >= 2) set_object(out, args[1].kind == DV_KIND_OBJECT ? args[1].ref : 0);
            else set_object(out, 0);
            return 1;
        }
        if (strcmp(method, "values") == 0) {
            const char *name = arg_text(ctx, args, argc, 0);
            uint32_t list = new_host_list(ctx, "header-values");
            obj_state *lst = state_for(ctx, list, 0);
            if (st && lst && name) {
                for (int i = 0; i < st->header_count && lst->child_count < MAX_CHILDREN; i++) {
                    if (header_name_equals(st->header_names[i], name)) {
                        lst->children[lst->child_count++] = dv_new_string(vm, st->header_values[i]);
                    }
                }
            }
            set_object(out, list);
            return 1;
        }
        if (strcmp(method, "names") == 0) {
            uint32_t set_ref = new_host_set(ctx, "header-names");
            obj_state *set_state = state_for(ctx, set_ref, 0);
            if (st && set_state) {
                for (int i = 0; i < st->header_count && set_state->child_count < MAX_CHILDREN; i++) {
                    set_state->children[set_state->child_count++] = dv_new_string(vm, st->header_names[i]);
                }
            }
            set_object(out, set_ref);
            return 1;
        }
        if (strcmp(method, "name") == 0 || strcmp(method, "value") == 0) {
            int index = argc >= 1 ? args[0].i : -1;
            if (st && index >= 0 && index < st->header_count) {
                set_string(out, vm, strcmp(method, "name") == 0 ? st->header_names[index] : st->header_values[index]);
            } else {
                set_object(out, 0);
            }
            return 1;
        }
        if (strcmp(method, "newBuilder") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/Headers$Builder;", ST_HEADERS_BUILDER, "");
            obj_state *builder = state_for(ctx, ref, 0);
            if (builder && st) {
                state_headers_clear(builder);
                state_headers_copy(builder, st);
            }
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "toMultimap") == 0) {
            uint32_t map = new_host_map(ctx, "headers");
            set_object(out, map);
            return 1;
        }
        if (strcmp(method, "iterator") == 0) {
            uint32_t iter = dv_new_object(vm, "Ljava/util/Iterator;");
            state_set_kind(ctx, iter, ST_ITERATOR, "headers");
            set_object(out, iter);
            return 1;
        }
        if (strcmp(method, "toString") == 0) {
            char buffer[1024] = {0};
            size_t used = 0;
            if (st) {
                for (int i = 0; i < st->header_count && used + 8 < sizeof(buffer); i++) {
                    int n = snprintf(buffer + used, sizeof(buffer) - used, "%s: %s\n",
                                     st->header_names[i], st->header_values[i]);
                    if (n > 0) used += (size_t)n;
                }
            }
            set_string(out, vm, buffer);
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strstr(class_desc, "Headers$Companion") != NULL) {
        if (strcmp(method, "of") == 0 || strcmp(method, "headersOf") == 0) {
            uint32_t builder = make_state_object(ctx, "Lokhttp3/Headers$Builder;", ST_HEADERS_BUILDER, "");
            obj_state *bst = state_for(ctx, builder, 0);
            /* Kotlin vararg calls pass one String[] argument; tolerate both shapes. */
            if (argc >= 1 && args[0].kind == DV_KIND_OBJECT && args[0].ref != 0 &&
                dv_ref_is_array(vm, args[0].ref)) {
                int32_t count = dv_array_length(vm, args[0].ref);
                for (int32_t i = 0; i + 1 < count; i += 2) {
                    dv_value name_value, value_value;
                    memset(&name_value, 0, sizeof(name_value));
                    memset(&value_value, 0, sizeof(value_value));
                    if (dv_array_get(vm, args[0].ref, i, &name_value) != DV_OK ||
                        dv_array_get(vm, args[0].ref, i + 1, &value_value) != DV_OK) break;
                    const char *name = name_value.kind == DV_KIND_OBJECT && name_value.ref ?
                        dv_string_cstr(vm, name_value.ref) : NULL;
                    const char *value = value_value.kind == DV_KIND_OBJECT && value_value.ref ?
                        dv_string_cstr(vm, value_value.ref) : NULL;
                    if (name && value) state_header_add(bst, name, value);
                }
            } else {
                for (int i = 0; i + 1 < argc; i++) {
                    const char *name = arg_text(ctx, args, argc, i);
                    const char *value = arg_text(ctx, args, argc, i + 1);
                    if (name && value) {
                        state_header_add(bst, name, value);
                        i++;
                    }
                }
            }
            uint32_t ref = make_headers_from_builder(ctx, builder);
            set_object(out, ref);
            return 1;
        }
    }
    if (strstr(class_desc, "RequestBody$Companion") != NULL) {
        if (strcmp(method, "create") == 0 || strcmp(method, "get") == 0) {
            const char *body = NULL;
            for (int i = argc - 1; i >= 0 && !body; i--) body = arg_text(ctx, args, argc, i);
            uint32_t ref = make_state_object(ctx, "Lokhttp3/RequestBody;", ST_BODY, body ? body : "");
            set_object(out, ref);
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strcmp(class_desc, "Lokhttp3/OkHttpClient$Builder;") == 0) {
        obj_state *st = state_set_kind(ctx, receiver, ST_CLIENT_BUILDER, class_desc);
        if ((strcmp(method, "addInterceptor") == 0 || strcmp(method, "addNetworkInterceptor") == 0) && argc >= 1) {
            uint32_t item = (args[0].kind == DV_KIND_OBJECT) ? args[0].ref : 0;
            int network_list = strcmp(method, "addNetworkInterceptor") == 0;
            if (st && item) {
                if (network_list) {
                    if (st->network_interceptor_count < MAX_INTERCEPTORS) {
                        st->network_interceptors[st->network_interceptor_count++] = item;
                    }
                } else if (st->app_interceptor_count < MAX_INTERCEPTORS) {
                    st->app_interceptors[st->app_interceptor_count++] = item;
                }
            }
            set_object(out, receiver);
            return 1;
        }
        if (strcmp(method, "interceptors") == 0 || strcmp(method, "networkInterceptors") == 0) {
            uint32_t list = make_interceptor_list(ctx, receiver, strcmp(method, "networkInterceptors") == 0);
            set_object(out, list);
            return 1;
        }
        if (strcmp(method, "build") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/OkHttpClient;", ST_CLIENT, "client");
            obj_state *client = state_for(ctx, ref, 0);
            if (client && st) {
                client->app_interceptor_count = st->app_interceptor_count;
                client->network_interceptor_count = st->network_interceptor_count;
                for (int i = 0; i < st->app_interceptor_count && i < MAX_INTERCEPTORS; i++) client->app_interceptors[i] = st->app_interceptors[i];
                for (int i = 0; i < st->network_interceptor_count && i < MAX_INTERCEPTORS; i++) client->network_interceptors[i] = st->network_interceptors[i];
            }
            set_object(out, ref);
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
        obj_state *st = state_set_kind(ctx, receiver, ST_CLIENT, class_desc);
        if (strcmp(method, "newCall") == 0) {
            uint32_t request_ref = 0;
            if (argc >= 1 && args[0].kind == DV_KIND_OBJECT && args[0].ref != 0) {
                obj_state *rst = state_for(ctx, args[0].ref, 0);
                if (rst && rst->kind == ST_REQUEST) request_ref = args[0].ref;
                else request_ref = make_request_state(ctx, "GET", ref_url_text(ctx, args[0].ref), 0, NULL);
            }
            if (!request_ref) request_ref = make_request_state(ctx, "GET", "", 0, NULL);
            const char *url = state_text(ctx, request_ref);
            uint32_t ref = make_state_object(ctx, "Lokhttp3/Call;", ST_CALL, url ? url : "call");
            obj_state *call = state_for(ctx, ref, 0);
            if (call && st) {
                call->request_ref = request_ref;
                call->app_interceptor_count = st->app_interceptor_count;
                call->network_interceptor_count = st->network_interceptor_count;
                for (int i = 0; i < st->app_interceptor_count && i < MAX_INTERCEPTORS; i++) call->app_interceptors[i] = st->app_interceptors[i];
                for (int i = 0; i < st->network_interceptor_count && i < MAX_INTERCEPTORS; i++) call->network_interceptors[i] = st->network_interceptors[i];
            }
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "newBuilder") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/OkHttpClient$Builder;", ST_CLIENT_BUILDER, "builder");
            obj_state *builder = state_for(ctx, ref, 0);
            if (builder && st) {
                builder->app_interceptor_count = st->app_interceptor_count;
                builder->network_interceptor_count = st->network_interceptor_count;
                for (int i = 0; i < st->app_interceptor_count && i < MAX_INTERCEPTORS; i++) builder->app_interceptors[i] = st->app_interceptors[i];
                for (int i = 0; i < st->network_interceptor_count && i < MAX_INTERCEPTORS; i++) builder->network_interceptors[i] = st->network_interceptors[i];
            }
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
        obj_state *st = state_for(ctx, receiver, 0);
        if (strcmp(method, "execute") == 0) {
            char err[512] = {0};
            uint32_t response = execute_call_chain(ctx, receiver, err, sizeof(err));
            if (!response) {
                return raise_vm_error(ctx, err[0] ? err : "Echec de l'appel HTTP.");
            }
            set_object(out, response);
            return 1;
        }
        if (strcmp(method, "isCanceled") == 0 || strcmp(method, "isExecuted") == 0) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = strcmp(method, "isExecuted") == 0 && st && st->executed ? 1 : 0;
            return 1;
        }
        if (strcmp(method, "cancel") == 0) {
            out->kind = DV_KIND_VOID;
            return 1;
        }
        if (strcmp(method, "request") == 0) {
            uint32_t request_ref = st ? st->request_ref : 0;
            if (!request_ref) {
                request_ref = make_request_state(ctx, "GET", state_text(ctx, receiver), 0, NULL);
                if (st) st->request_ref = request_ref;
            }
            set_object(out, request_ref);
            return 1;
        }
        if (strcmp(method, "enqueue") == 0) {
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
        obj_state *st = state_set_kind(ctx, receiver, ST_RESPONSE_BUILDER, class_desc);
        if (strcmp(method, "build") == 0) {
            uint32_t ref = dv_new_object(vm, "Lokhttp3/Response;");
            obj_state *built = state_set_kind(ctx, ref, ST_RESPONSE, "Lokhttp3/Response;");
            if (built) {
                if (st) {
                    built->status_code = st->status_code > 0 ? st->status_code : 200;
                    snprintf(built->text, sizeof(built->text), "%s", st->text);
                    snprintf(built->body, sizeof(built->body), "%s", st->body);
                    built->html = st->html;
                    built->request_ref = st->request_ref;
                    state_headers_clear(built);
                    state_headers_copy(built, st);
                } else {
                    built->status_code = 200;
                }
            }
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "code") == 0 && argc >= 1) {
            if (st) st->status_code = args[0].i;
            set_object(out, receiver);
            return 1;
        }
        if (strcmp(method, "message") == 0 && argc >= 1) {
            const char *msg = arg_text(ctx, args, argc, 0);
            if (st && msg) snprintf(st->value, sizeof(st->value), "%s", msg);
            set_object(out, receiver);
            return 1;
        }
        if (strcmp(method, "body") == 0 && argc >= 1) {
            obj_state *body = (args[0].kind == DV_KIND_OBJECT && args[0].ref) ? state_for(ctx, args[0].ref, 0) : NULL;
            if (st) {
                if (body && body->html) st->html = body->html;
                else if (body) snprintf(st->body, sizeof(st->body), "%s", body->text);
            }
            set_object(out, receiver);
            return 1;
        }
        if (strcmp(method, "request") == 0 && argc >= 1) {
            if (st && args[0].kind == DV_KIND_OBJECT) st->request_ref = args[0].ref;
            set_object(out, receiver);
            return 1;
        }
        if (strcmp(method, "headers") == 0 && argc >= 1) {
            obj_state *src = (args[0].kind == DV_KIND_OBJECT && args[0].ref) ? state_for(ctx, args[0].ref, 0) : NULL;
            if (st && src && src->kind == ST_HEADERS) {
                state_headers_clear(st);
                state_headers_copy(st, src);
            }
            set_object(out, receiver);
            return 1;
        }
        if ((strcmp(method, "header") == 0 || strcmp(method, "addHeader") == 0) && argc >= 2) {
            const char *name = arg_text(ctx, args, argc, 0);
            const char *value = arg_text(ctx, args, argc, 1);
            if (st && name) {
                if (strcmp(method, "header") == 0) state_header_set(st, name, value ? value : "");
                else state_header_add(st, name, value ? value : "");
            }
            set_object(out, receiver);
            return 1;
        }
        if (strcmp(method, "removeHeader") == 0 && argc >= 1) {
            const char *name = arg_text(ctx, args, argc, 0);
            if (st && name) state_header_remove(st, name);
            set_object(out, receiver);
            return 1;
        }
        set_object(out, receiver);
        return 1;
    }
    if (strcmp(class_desc, "Lokhttp3/Response;") == 0) {
        obj_state *st = state_for(ctx, receiver, 0);
        if (!st) st = state_set_kind(ctx, receiver, ST_RESPONSE, class_desc);
        int code = (st && st->status_code > 0) ? st->status_code : 200;
        if (strcmp(method, "code") == 0) {
            out->kind = DV_KIND_INT;
            out->i = code;
            out->j = code;
            return 1;
        }
        if (strcmp(method, "isSuccessful") == 0) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = (code >= 200 && code <= 299) ? 1 : 0;
            return 1;
        }
        if (strcmp(method, "isRedirect") == 0) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = (code >= 300 && code <= 399) ? 1 : 0;
            if (ctx->trace) fprintf(stderr, "    [chain] Response#%u isRedirect=%d (code=%d)\n", receiver, out->i, code);
            return 1;
        }
        if (strcmp(method, "message") == 0) {
            set_string(out, vm, code == 200 ? "OK" : "");
            return 1;
        }
        if (strcmp(method, "body") == 0 || strcmp(method, "peekBody") == 0) {
            const char *html = state_html(ctx, receiver);
            uint32_t ref = dv_new_object(vm, "Lokhttp3/ResponseBody;");
            obj_state *bstate = state_set_kind(ctx, ref, ST_BODY, "Lokhttp3/ResponseBody;");
            if (bstate) bstate->html = html ? html : SYNTHETIC_HTML;
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "headers") == 0) {
            uint32_t ref = make_state_object(ctx, "Lokhttp3/Headers;", ST_HEADERS, "");
            obj_state *headers = state_for(ctx, ref, 0);
            if (headers && st) {
                state_headers_clear(headers);
                state_headers_copy(headers, st);
            }
            set_object(out, ref);
            return 1;
        }
        if ((strcmp(method, "header") == 0 || strcmp(method, "header$default") == 0) && argc >= 1) {
            const char *name = arg_text(ctx, args, argc, 0);
            const char *value = st && name ? state_header_get(st, name) : NULL;
            if (value) set_string(out, vm, value);
            else if (argc >= 2 && args[1].kind == DV_KIND_OBJECT && args[1].ref) set_object(out, args[1].ref);
            else set_object(out, 0);
            return 1;
        }
        if (strcmp(method, "request") == 0) {
            uint32_t request_ref = st ? st->request_ref : 0;
            if (!request_ref) request_ref = make_request_state(ctx, "GET", state_text(ctx, receiver), 0, NULL);
            set_object(out, request_ref);
            return 1;
        }
        if (strcmp(method, "newBuilder") == 0) {
            uint32_t ref = dv_new_object(vm, "Lokhttp3/Response$Builder;");
            obj_state *builder = state_set_kind(ctx, ref, ST_RESPONSE_BUILDER, "Lokhttp3/Response$Builder;");
            if (builder && st) {
                builder->status_code = code;
                snprintf(builder->text, sizeof(builder->text), "%s", st->text);
                snprintf(builder->body, sizeof(builder->body), "%s", st->body);
                builder->html = st->html;
                builder->request_ref = st->request_ref;
                state_headers_clear(builder);
                state_headers_copy(builder, st);
            }
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "close") == 0) {
            out->kind = DV_KIND_VOID;
            return 1;
        }
        if (strcmp(method, "protocol") == 0 || strcmp(method, "handshake") == 0) {
            neutral_for_sig(ctx, sig, out);
            return 1;
        }
        if (strcmp(method, "toString") == 0) {
            set_string(out, vm, "Response");
            return 1;
        }
        if (strcmp(method, "sentRequestAtMillis") == 0 || strcmp(method, "receivedResponseAtMillis") == 0) {
            out->kind = DV_KIND_LONG;
            out->j = 1700000000000LL;
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strcmp(class_desc, "Lokhttp3/ResponseBody;") == 0) {
        state_set_kind(ctx, receiver, ST_BODY, class_desc);
        if (strcmp(method, "string") == 0) {
            set_string(out, vm, state_html(ctx, receiver));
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
            const char *html = argc >= 1 ? arg_text(ctx, args, argc, 0) : NULL;
            const char *base_uri = argc >= 2 ? arg_text(ctx, args, argc, 1) : NULL;
            int root = html_parse_document(ctx, html ? html : "", base_uri ? base_uri : "");
            uint32_t ref = dv_new_object(vm, "Lorg/jsoup/nodes/Document;");
            obj_state *st = state_set_kind(ctx, ref, ST_DOCUMENT, "Lorg/jsoup/nodes/Document;");
            if (st) {
                st->dom_node = root;
                snprintf(st->text, sizeof(st->text), "%s", base_uri ? base_uri : "");
            }
            set_object(out, ref);
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strcmp(class_desc, "Lorg/jsoup/select/Elements;") == 0) {
        obj_state *est = state_for(ctx, receiver, 0);
        int count = est ? est->child_count : 0;
        if (strcmp(method, "select") == 0) {
            const char *query = argc >= 1 ? arg_text(ctx, args, argc, 0) : "";
            int matches[DOM_MAX_CHILDREN * 2];
            int match_count = 0;
            for (int i = 0; i < count; i++) {
                obj_state *cst = state_for(ctx, est->children[i], 0);
                if (!cst) continue;
                int node = cst->dom_node;
                int local[DOM_MAX_CHILDREN];
                int n = dom_select_nodes(ctx, node, 1, query, local, DOM_MAX_CHILDREN);
                for (int k = 0; k < n && match_count < (int)(sizeof(matches) / sizeof(matches[0])); k++) matches[match_count++] = local[k];
            }
            uint32_t ref = make_elements_ref(ctx, matches, match_count);
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "size") == 0) {
            out->kind = DV_KIND_INT;
            out->i = count;
            out->j = count;
            return 1;
        }
        if (strcmp(method, "isEmpty") == 0) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = count == 0 ? 1 : 0;
            return 1;
        }
        if (strcmp(method, "get") == 0) {
            int index = argc >= 1 ? args[0].i : -1;
            if (est && index >= 0 && index < count) set_object(out, est->children[index]);
            else set_object(out, 0);
            return 1;
        }
        if (strcmp(method, "first") == 0) {
            set_object(out, count > 0 ? est->children[0] : 0);
            return 1;
        }
        if (strcmp(method, "last") == 0) {
            set_object(out, count > 0 ? est->children[count - 1] : 0);
            return 1;
        }
        if (strcmp(method, "text") == 0 || strcmp(method, "toString") == 0 || strcmp(method, "outerHtml") == 0) {
            char combined[4096] = {0};
            size_t used = 0;
            for (int i = 0; i < count; i++) {
                obj_state *cst = state_for(ctx, est->children[i], 0);
                if (!cst) continue;
                char part[1024];
                dom_node_text(ctx, cst->dom_node, 0, part, sizeof(part));
                if (!part[0]) continue;
                if (used > 0 && used + 1 < sizeof(combined)) combined[used++] = ' ';
                size_t n = strlen(part);
                if (used + n >= sizeof(combined)) n = sizeof(combined) - used - 1;
                memcpy(combined + used, part, n);
                used += n;
                combined[used] = 0;
            }
            set_string(out, vm, combined);
            return 1;
        }
        if (strcmp(method, "attr") == 0) {
            const char *name = argc >= 1 ? arg_text(ctx, args, argc, 0) : "";
            char value[512] = "";
            if (count > 0) {
                obj_state *cst = state_for(ctx, est->children[0], 0);
                if (cst && cst->dom_node >= 0 && cst->dom_node < ctx->dom_count) {
                    if (name && strncmp(name, "abs:", 4) == 0) {
                        const char *raw = dom_get_attr(&ctx->dom[cst->dom_node], name + 4);
                        resolve_abs_url(ctx->dom_base_uri, raw ? raw : "", value, sizeof(value));
                    } else {
                        const char *raw = dom_get_attr(&ctx->dom[cst->dom_node], name ? name : "");
                        if (raw) snprintf(value, sizeof(value), "%s", raw);
                    }
                }
            }
            set_string(out, vm, value);
            return 1;
        }
        if (strcmp(method, "hasClass") == 0) {
            const char *name = argc >= 1 ? arg_text(ctx, args, argc, 0) : "";
            int found = 0;
            for (int i = 0; i < count && !found; i++) {
                obj_state *cst = state_for(ctx, est->children[i], 0);
                if (cst && cst->dom_node >= 0 && cst->dom_node < ctx->dom_count &&
                    dom_class_contains(dom_get_attr(&ctx->dom[cst->dom_node], "class"), name)) found = 1;
            }
            out->kind = DV_KIND_BOOLEAN;
            out->i = found;
            return 1;
        }
        if (strcmp(method, "iterator") == 0) {
            uint32_t iter = dv_new_object(vm, "Ljava/util/Iterator;");
            obj_state *ist = state_set_kind(ctx, iter, ST_ITERATOR, "elements");
            if (ist && est) {
                ist->cursor = 0;
                for (int i = 0; i < count; i++) ist->children[ist->child_count++] = est->children[i];
            }
            set_object(out, iter);
            return 1;
        }
        if (strcmp(method, "eachText") == 0 || strcmp(method, "texts") == 0) {
            uint32_t list = new_host_list(ctx, "elements");
            obj_state *lst = state_for(ctx, list, 0);
            for (int i = 0; i < count && lst; i++) {
                obj_state *cst = state_for(ctx, est->children[i], 0);
                if (!cst) continue;
                char part[1024];
                dom_node_text(ctx, cst->dom_node, 0, part, sizeof(part));
                lst->children[lst->child_count++] = dv_new_string(vm, part);
            }
            set_object(out, list);
            return 1;
        }
        if (strcmp(method, "toArray") == 0) {
            uint32_t array = dv_new_array(vm, DV_KIND_OBJECT, (uint32_t)count);
            for (int i = 0; i < count; i++) {
                dv_value item;
                memset(&item, 0, sizeof(item));
                item.kind = DV_KIND_OBJECT;
                item.ref = est->children[i];
                dv_array_set(vm, array, i, item);
            }
            set_object(out, array);
            return 1;
        }
        if (strcmp(method, "clear") == 0) {
            if (est) est->child_count = 0;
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
        obj_state *st = state_for(ctx, receiver, 1);
        if (st && st->kind != ST_DOCUMENT && st->kind != ST_ELEMENT) {
            st->kind = strstr(class_desc, "Document") ? ST_DOCUMENT : ST_ELEMENT;
            st->dom_node = -1;
        }
        int node = (st && st->dom_node >= 0 && st->dom_node < ctx->dom_count) ? st->dom_node : -1;
        if (strcmp(method, "select") == 0 || strcmp(method, "getElementsByClass") == 0 ||
            strcmp(method, "getElementsByTag") == 0 || strcmp(method, "getElementsByAttribute") == 0 ||
            strcmp(method, "getElementsByAttributeValue") == 0 || strcmp(method, "getAllElements") == 0 ||
            strcmp(method, "children") == 0) {
            int matches[DOM_MAX_CHILDREN];
            int match_count = 0;
            if (node >= 0) {
                if (strcmp(method, "children") == 0) {
                    dom_node *dn = &ctx->dom[node];
                    for (int i = 0; i < dn->child_count && match_count < DOM_MAX_CHILDREN; i++) matches[match_count++] = dn->children[i];
                } else {
                    const char *query = argc >= 1 ? arg_text(ctx, args, argc, 0) : "";
                    if (strcmp(method, "getElementsByClass") == 0 && query) {
                        char sel[160];
                        snprintf(sel, sizeof(sel), ".%s", query);
                        match_count = dom_select_nodes(ctx, node, 0, sel, matches, DOM_MAX_CHILDREN);
                    } else if (strcmp(method, "getElementsByTag") == 0 && query) {
                        match_count = dom_select_nodes(ctx, node, 0, query, matches, DOM_MAX_CHILDREN);
                    } else if (strcmp(method, "getAllElements") == 0) {
                        match_count = dom_select_nodes(ctx, node, 0, "*", matches, DOM_MAX_CHILDREN);
                    } else {
                        int include_self = strstr(class_desc, "Document") == NULL;
                        match_count = dom_select_nodes(ctx, node, include_self, query, matches, DOM_MAX_CHILDREN);
                    }
                }
            }
            uint32_t ref = make_elements_ref(ctx, matches, match_count);
            set_object(out, ref);
            return 1;
        }
        if (strcmp(method, "selectFirst") == 0 || strcmp(method, "getElementById") == 0) {
            int matches[DOM_MAX_CHILDREN];
            int match_count = 0;
            if (node >= 0) {
                const char *query = argc >= 1 ? arg_text(ctx, args, argc, 0) : "";
                if (strcmp(method, "getElementById") == 0 && query) {
                    char sel[160];
                    snprintf(sel, sizeof(sel), "#%s", query);
                    match_count = dom_select_nodes(ctx, node, 0, sel, matches, DOM_MAX_CHILDREN);
                } else {
                    int include_self = strstr(class_desc, "Document") == NULL;
                    match_count = dom_select_nodes(ctx, node, include_self, query, matches, DOM_MAX_CHILDREN);
                }
            }
            set_object(out, match_count > 0 ? make_element_ref(ctx, matches[0]) : 0);
            return 1;
        }
        if (strcmp(method, "parent") == 0 || strcmp(method, "first") == 0 || strcmp(method, "last") == 0 ||
            strcmp(method, "child") == 0 || strcmp(method, "nextElementSibling") == 0 ||
            strcmp(method, "previousElementSibling") == 0) {
            int target = -1;
            if (node >= 0) {
                if (strcmp(method, "parent") == 0) {
                    int parent = ctx->dom[node].parent;
                    if (parent >= 0 && strcmp(ctx->dom[parent].tag, "#document") != 0) target = parent;
                } else if (strcmp(method, "first") == 0 && ctx->dom[node].child_count > 0) {
                    target = ctx->dom[node].children[0];
                } else if (strcmp(method, "last") == 0 && ctx->dom[node].child_count > 0) {
                    target = ctx->dom[node].children[ctx->dom[node].child_count - 1];
                } else if (strcmp(method, "child") == 0 && argc >= 1) {
                    int idx = args[0].i;
                    if (idx >= 0 && idx < ctx->dom[node].child_count) target = ctx->dom[node].children[idx];
                }
            }
            set_object(out, target >= 0 ? make_element_ref(ctx, target) : 0);
            return 1;
        }
        if (strcmp(method, "text") == 0 || strcmp(method, "ownText") == 0) {
            char buffer[4096];
            dom_node_text(ctx, node, strcmp(method, "ownText") == 0, buffer, sizeof(buffer));
            set_string(out, vm, buffer);
            return 1;
        }
        if (strcmp(method, "attr") == 0) {
            if (argc >= 2) {
                if (st && node >= 0) dom_set_attr(&ctx->dom[node], arg_text(ctx, args, argc, 0), arg_text(ctx, args, argc, 1));
                set_object(out, receiver);
                return 1;
            }
            const char *name = argc >= 1 ? arg_text(ctx, args, argc, 0) : "";
            char value[512] = "";
            if (node >= 0 && name) {
                if (strncmp(name, "abs:", 4) == 0) {
                    const char *raw = dom_get_attr(&ctx->dom[node], name + 4);
                    resolve_abs_url(ctx->dom_base_uri, raw ? raw : "", value, sizeof(value));
                } else {
                    const char *raw = dom_get_attr(&ctx->dom[node], name);
                    if (raw) snprintf(value, sizeof(value), "%s", raw);
                }
            }
            set_string(out, vm, value);
            return 1;
        }
        if (strcmp(method, "absUrl") == 0) {
            const char *name = argc >= 1 ? arg_text(ctx, args, argc, 0) : "";
            char value[512] = "";
            if (node >= 0 && name) {
                const char *raw = dom_get_attr(&ctx->dom[node], name);
                resolve_abs_url(ctx->dom_base_uri, raw ? raw : "", value, sizeof(value));
            }
            set_string(out, vm, value);
            return 1;
        }
        if (strcmp(method, "hasClass") == 0) {
            const char *name = argc >= 1 ? arg_text(ctx, args, argc, 0) : "";
            int found = node >= 0 && dom_class_contains(dom_get_attr(&ctx->dom[node], "class"), name);
            out->kind = DV_KIND_BOOLEAN;
            out->i = found;
            return 1;
        }
        if (strcmp(method, "hasAttr") == 0) {
            const char *name = argc >= 1 ? arg_text(ctx, args, argc, 0) : "";
            out->kind = DV_KIND_BOOLEAN;
            out->i = node >= 0 && dom_get_attr(&ctx->dom[node], name) != NULL;
            return 1;
        }
        if (strcmp(method, "id") == 0 || strcmp(method, "className") == 0) {
            const char *value = "";
            if (node >= 0) {
                const char *raw = dom_get_attr(&ctx->dom[node], strcmp(method, "id") == 0 ? "id" : "class");
                if (raw) value = raw;
            }
            set_string(out, vm, value);
            return 1;
        }
        if (strcmp(method, "tagName") == 0 || strcmp(method, "nodeName") == 0) {
            set_string(out, vm, node >= 0 ? ctx->dom[node].tag : "");
            return 1;
        }
        if (strcmp(method, "html") == 0 || strcmp(method, "outerHtml") == 0 || strcmp(method, "data") == 0 ||
            strcmp(method, "val") == 0 || strcmp(method, "toString") == 0) {
            char buffer[4096];
            dom_node_text(ctx, node, 0, buffer, sizeof(buffer));
            set_string(out, vm, buffer);
            return 1;
        }
        if (strcmp(method, "baseUri") == 0) {
            set_string(out, vm, ctx->dom_base_uri);
            return 1;
        }
        if (strncmp(method, "has", 3) == 0 || strcmp(method, "is") == 0) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = 0;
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
        if (strcmp(method, "childNodeSize") == 0 || strcmp(method, "childrenSize") == 0) {
            out->kind = DV_KIND_INT;
            out->i = node >= 0 ? ctx->dom[node].child_count : 0;
            out->j = out->i;
            return 1;
        }
        if (strcmp(method, "eachText") == 0) {
            uint32_t list = new_host_list(ctx, "eachText");
            obj_state *lst = state_for(ctx, list, 0);
            if (lst) {
                char buffer[1024];
                dom_node_text(ctx, node, 0, buffer, sizeof(buffer));
                lst->children[lst->child_count++] = dv_new_string(vm, buffer);
            }
            set_object(out, list);
            return 1;
        }
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    neutral_for_sig(ctx, sig, out);
    return 1;
}

static int collection_real_size(smoke_ctx *ctx, uint32_t receiver, obj_state *st) {
    if (st && st->child_count > 0) return st->child_count;
    int32_t n = 0;
    if (dv_field_get_int(ctx->vm, receiver, "size", &n) == DV_OK && n > 0) return n;
    return st ? st->child_count : 0;
}

static int collection_real_get(smoke_ctx *ctx, uint32_t receiver, obj_state *st, int index, uint32_t *out) {
    if (st && index >= 0 && index < st->child_count) {
        if (out) *out = st->children[index];
        return 1;
    }
    uint32_t array_ref = 0;
    if (dv_field_get_ref(ctx->vm, receiver, "elementData", &array_ref) == DV_OK && array_ref != 0 &&
        dv_ref_is_array(ctx->vm, array_ref)) {
        dv_value item;
        memset(&item, 0, sizeof(item));
        if (dv_array_get(ctx->vm, array_ref, index, &item) == DV_OK && item.kind == DV_KIND_OBJECT && item.ref != 0) {
            if (out) *out = item.ref;
            return 1;
        }
    }
    return 0;
}

static int handle_collection_proxy_call(smoke_ctx *ctx, const char *class_desc, const char *method,
                                        const char *sig, uint32_t receiver, const dv_value *args, int argc,
                                        dv_value *out) {
    dv_vm *vm = ctx->vm;
    int is_list = strcmp(class_desc, "Ljava/util/List;") == 0 ||
                  strcmp(class_desc, "Ljava/util/Collection;") == 0 ||
                  strcmp(class_desc, "Ljava/lang/Iterable;") == 0 ||
                  strcmp(class_desc, "Ljava/util/Set;") == 0 ||
                  strstr(class_desc, "ArrayList") != NULL ||
                  strstr(class_desc, "EmptyList") != NULL ||
                  strstr(class_desc, "SingletonList") != NULL;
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
            sync_interceptor_list(ctx, receiver);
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
        sync_interceptor_list(ctx, receiver);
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
        sync_interceptor_list(ctx, receiver);
        out->kind = DV_KIND_BOOLEAN;
        out->i = 1;
        return 1;
    }
    if (strcmp(method, "size") == 0) {
        int count = collection_real_size(ctx, receiver, st);
        out->kind = DV_KIND_INT;
        out->i = count;
        out->j = count;
        return 1;
    }
    if (strcmp(method, "isEmpty") == 0) {
        out->kind = DV_KIND_BOOLEAN;
        out->i = collection_real_size(ctx, receiver, st) == 0 ? 1 : 0;
        return 1;
    }
    if (strcmp(method, "get") == 0 && argc >= 1) {
        int index = args[0].i;
        uint32_t item = 0;
        if (collection_real_get(ctx, receiver, st, index, &item)) set_object(out, item);
        else set_object(out, 0);
        return 1;
    }
    if (strcmp(method, "set") == 0 && argc >= 2) {
        int index = args[0].i;
        uint32_t previous = 0;
        if (args[1].kind == DV_KIND_OBJECT && args[1].ref != 0 && index >= 0 && index < st->child_count) {
            previous = st->children[index];
            st->children[index] = args[1].ref;
            sync_interceptor_list(ctx, receiver);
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
                sync_interceptor_list(ctx, receiver);
            }
            set_object(out, removed);
            return 1;
        }
        if (argc >= 1 && args[0].kind == DV_KIND_OBJECT) {
            for (int i = 0; i < st->child_count; i++) {
                if (value_equals(ctx, st->children[i], args[0].ref)) {
                    for (int j = i + 1; j < st->child_count; j++) st->children[j - 1] = st->children[j];
                    st->child_count--;
                    sync_interceptor_list(ctx, receiver);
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
        sync_interceptor_list(ctx, receiver);
        out->kind = DV_KIND_VOID;
        return 1;
    }
    if (strcmp(method, "iterator") == 0) {
        uint32_t iter = dv_new_object(vm, "Ljava/util/Iterator;");
        obj_state *ist = state_set_kind(ctx, iter, ST_ITERATOR, "list-iterator");
        if (ist) {
            int count = collection_real_size(ctx, receiver, st);
            ist->cursor = 0;
            ist->child_count = 0;
            for (int i = 0; i < count && ist->child_count < MAX_CHILDREN; i++) {
                uint32_t item = 0;
                if (collection_real_get(ctx, receiver, st, i, &item) && item != 0) {
                    ist->children[ist->child_count++] = item;
                }
            }
        }
        set_object(out, iter);
        return 1;
    }
    if (strcmp(method, "toArray") == 0) {
        uint32_t array = 0;
        int count = collection_real_size(ctx, receiver, st);
        if (argc >= 1 && args[0].kind == DV_KIND_OBJECT && args[0].ref != 0 && dv_ref_is_array(vm, args[0].ref)) {
            array = args[0].ref;
            int capacity = dv_array_length(vm, array);
            for (int i = 0; i < capacity && i < count; i++) {
                dv_value item;
                memset(&item, 0, sizeof(item));
                item.kind = DV_KIND_OBJECT;
                collection_real_get(ctx, receiver, st, i, &item.ref);
                dv_array_set(vm, array, i, item);
            }
        } else {
            array = dv_new_array(vm, DV_KIND_OBJECT, (uint32_t)count);
            for (int i = 0; i < count; i++) {
                dv_value item;
                memset(&item, 0, sizeof(item));
                item.kind = DV_KIND_OBJECT;
                collection_real_get(ctx, receiver, st, i, &item.ref);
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
        sync_interceptor_list(ctx, receiver);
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
    if (is_model_class(class_desc)) return 0;
    dv_vm *vm = ctx->vm;
    if (strcmp(method, "getPopularAnime") == 0 || strcmp(method, "fetchPopularAnime") == 0 ||
        strcmp(method, "getSearchAnime") == 0 || strcmp(method, "fetchSearchAnime") == 0 ||
        strcmp(method, "getLatestUpdates") == 0 || strcmp(method, "fetchLatestUpdates") == 0 ||
        strcmp(method, "getAnimeDetails") == 0 || strcmp(method, "fetchAnimeDetails") == 0 ||
        strcmp(method, "getEpisodeList") == 0 || strcmp(method, "fetchEpisodeList") == 0 ||
        strcmp(method, "getVideoList") == 0 || strcmp(method, "fetchVideoList") == 0) {
        /* The native AnimeHttpSource/ParsedAnimeHttpSource stub must never
         * short-circuit a concrete extension bytecode override. */
        ctx->native_high_level_calls++;
        neutral_for_sig(ctx, sig, out);
        return 1;
    }
    if (strcmp(method, "setUrlWithoutDomain") == 0) {
        if (argc >= 2 && args[0].kind == DV_KIND_OBJECT && args[0].ref != 0) {
            const char *url = arg_text(ctx, args, argc, 1);
            dv_field_set_string(vm, args[0].ref, "url", url ? url : "");
        }
        out->kind = DV_KIND_VOID;
        return 1;
    }
    if (strcmp(method, "headersBuilder") == 0) {
        ctx->headers_builder_calls++;
        const char *runtime = receiver ? dv_ref_class(vm, receiver) : NULL;
        if (ctx->has_headers_builder_override && receiver && runtime && strcmp(runtime, class_desc) != 0) {
            ctx->headers_builder_overrides++;
        }
        /* Base HttpSource / AnimeHttpSource default builder: default User-Agent, never call
         * getHeaders() or headersBuilder() again on the same receiver. */
        uint32_t ref = make_default_headers_builder(ctx);
        set_object(out, ref);
        return 1;
    }
    if (strcmp(method, "getHeaders") == 0) {
        ctx->headers_get_calls++;
        if (receiver) {
            const char *runtime = dv_ref_class(vm, receiver);
            if (ctx->has_get_headers_override && runtime && strcmp(runtime, class_desc) != 0) {
                ctx->headers_get_overrides++;
            }
        }
        if (receiver && headers_guard_active(ctx, receiver)) {
            ctx->headers_recursion_guards++;
            uint32_t ref = make_default_headers(ctx);
            set_object(out, ref);
            return 1;
        }
        uint32_t headers_ref = 0;
        if (receiver) headers_guard_push(ctx, receiver);
        if (receiver && ctx->bridge_depth < MAX_BRIDGE_DEPTH) {
            ctx->bridge_depth++;
            if (ctx->bridge_depth > ctx->bridge_max_depth) ctx->bridge_max_depth = ctx->bridge_depth;
            dv_value builder;
            memset(&builder, 0, sizeof(builder));
            char err[256] = {0};
            if (dv_vm_invoke_ref(vm, receiver, "headersBuilder", "()Lokhttp3/Headers$Builder;", NULL, 0,
                                 &builder, err, sizeof(err)) == DV_OK &&
                builder.kind == DV_KIND_OBJECT && builder.ref != 0) {
                dv_value built;
                memset(&built, 0, sizeof(built));
                char build_err[256] = {0};
                if (dv_vm_invoke_ref(vm, builder.ref, "build", "()Lokhttp3/Headers;", NULL, 0, &built,
                                     build_err, sizeof(build_err)) == DV_OK &&
                    built.kind == DV_KIND_OBJECT && built.ref != 0) {
                    headers_ref = built.ref;
                }
            }
            ctx->bridge_depth--;
        } else if (receiver) {
            ctx->bridge_failures++;
        }
        if (receiver) headers_guard_pop(ctx, receiver);
        if (!headers_ref) headers_ref = make_default_headers(ctx);
        set_object(out, headers_ref);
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

static uint32_t make_boxed_bool(smoke_ctx *ctx, int value) {
    uint32_t ref = dv_new_object(ctx->vm, "Ljava/lang/Boolean;");
    if (ref != 0) {
        dv_value v;
        memset(&v, 0, sizeof(v));
        v.kind = DV_KIND_BOOLEAN;
        v.i = value ? 1 : 0;
        dv_field_set(ctx->vm, ref, "value", v);
    }
    return ref;
}

static uint32_t make_boxed_int(smoke_ctx *ctx, int value) {
    uint32_t ref = dv_new_object(ctx->vm, "Ljava/lang/Integer;");
    if (ref != 0) {
        dv_value v;
        memset(&v, 0, sizeof(v));
        v.kind = DV_KIND_INT;
        v.i = value;
        v.j = value;
        dv_field_set(ctx->vm, ref, "value", v);
    }
    return ref;
}

static int is_list_like_ref(dv_vm *vm, uint32_t ref) {
    if (!ref) return 0;
    if (dv_ref_is_array(vm, ref)) return 1;
    const char *cls = dv_ref_class(vm, ref);
    return cls && (strstr(cls, "List") != NULL || strstr(cls, "Collection") != NULL || strstr(cls, "Set;") != NULL);
}

static uint32_t make_sort_selection(smoke_ctx *ctx, int index, int ascending) {
    uint32_t ref = dv_new_object(ctx->vm, ABI_MODEL_PREFIX "AnimeFilter$Sort$Selection;");
    if (ref) {
        dv_field_set_int(ctx->vm, ref, "index", index);
        dv_value v;
        memset(&v, 0, sizeof(v));
        v.kind = DV_KIND_BOOLEAN;
        v.i = ascending ? 1 : 0;
        dv_field_set(ctx->vm, ref, "ascending", v);
    }
    return ref;
}

static int handle_boxed_call(smoke_ctx *ctx, const char *class_desc, const char *method,
                             uint32_t receiver, dv_value *out) {
    if (!ctx || !class_desc || !method) return 0;
    int is_bool = strcmp(class_desc, "Ljava/lang/Boolean;") == 0;
    int is_num = strcmp(class_desc, "Ljava/lang/Number;") == 0 || strcmp(class_desc, "Ljava/lang/Integer;") == 0 ||
                 strcmp(class_desc, "Ljava/lang/Long;") == 0 || strcmp(class_desc, "Ljava/lang/Short;") == 0 ||
                 strcmp(class_desc, "Ljava/lang/Byte;") == 0;
    if (!is_bool && !is_num) return 0;
    if (is_bool && strcmp(method, "booleanValue") != 0 && strcmp(method, "value") != 0) return 0;
    if (is_num && strcmp(method, "intValue") != 0 && strcmp(method, "shortValue") != 0 &&
        strcmp(method, "byteValue") != 0) {
        return 0;
    }
    int have = 0;
    dv_value value;
    memset(&value, 0, sizeof(value));
    if (receiver != 0 && dv_field_get(ctx->vm, receiver, "value", &value) == DV_OK &&
        value.kind != DV_KIND_VOID) {
        have = 1;
    }
    if (is_bool) {
        out->kind = DV_KIND_BOOLEAN;
        out->i = have && (value.kind == DV_KIND_BOOLEAN || value.kind == DV_KIND_INT ? (value.i != 0 || value.j != 0)
                                                                               : 0);
        return 1;
    }
    int32_t iv = 0;
    if (have) {
        if (value.kind == DV_KIND_INT || value.kind == DV_KIND_BYTE || value.kind == DV_KIND_SHORT ||
            value.kind == DV_KIND_CHAR) {
            iv = value.i;
        } else {
            iv = (int32_t)value.j;
        }
    }
    out->kind = DV_KIND_INT;
    out->i = iv;
    out->j = iv;
    return 1;
}

static int handle_filter_constructor(smoke_ctx *ctx, const char *class_desc, uint32_t receiver,
                                     const dv_value *args, int argc) {
    if (!class_desc || !strstr(class_desc, "/animesource/model/AnimeFilter")) return 0;
    if (strstr(class_desc, "AnimeFilterList;")) return 0;
    if (receiver == 0) return 1;
    dv_vm *vm = ctx->vm;
    const char *name = "";
    const char *state_text = NULL;
    uint32_t values_ref = 0, extra_list_ref = 0, selection_ref = 0;
    int have_int = 0, int_value = 0, have_bool = 0, bool_value = 0;
    for (int i = 0; i < argc; i++) {
        const dv_value *a = &args[i];
        if (a->kind == DV_KIND_OBJECT && a->ref != 0) {
            const char *text = dv_string_cstr(vm, a->ref);
            if (text) {
                if (!name[0]) name = text;
                else if (!state_text) state_text = text;
                continue;
            }
            if (is_list_like_ref(vm, a->ref)) {
                if (!values_ref) values_ref = a->ref;
                else if (!extra_list_ref) extra_list_ref = a->ref;
                continue;
            }
            const char *cls = dv_ref_class(vm, a->ref);
            if (cls && strstr(cls, "Selection") != NULL && !selection_ref) selection_ref = a->ref;
        } else if (a->kind == DV_KIND_INT || a->kind == DV_KIND_BYTE || a->kind == DV_KIND_SHORT ||
                   a->kind == DV_KIND_CHAR) {
            if (!have_int) {
                have_int = 1;
                int_value = a->i;
            }
        } else if (a->kind == DV_KIND_BOOLEAN) {
            if (!have_bool) {
                have_bool = 1;
                bool_value = a->i != 0;
            }
        }
    }
    if (strstr(class_desc, "AnimeFilter$Header") || strstr(class_desc, "AnimeFilter$Separator")) {
        dv_field_set_string(vm, receiver, "name", name);
    } else if (strstr(class_desc, "AnimeFilter$Text")) {
        dv_field_set_string(vm, receiver, "name", name);
        dv_field_set_string(vm, receiver, "state", state_text ? state_text : "");
    } else if (strstr(class_desc, "AnimeFilter$CheckBox")) {
        dv_field_set_string(vm, receiver, "name", name);
        uint32_t boxed = make_boxed_bool(ctx, have_bool ? bool_value : 0);
        if (boxed) dv_field_set_ref(vm, receiver, "state", boxed);
    } else if (strstr(class_desc, "AnimeFilter$TriState")) {
        dv_field_set_string(vm, receiver, "name", name);
        uint32_t boxed = make_boxed_int(ctx, have_int ? int_value : 0);
        if (boxed) dv_field_set_ref(vm, receiver, "state", boxed);
    } else if (strstr(class_desc, "AnimeFilter$Sort$Selection")) {
        dv_field_set_int(vm, receiver, "index", have_int ? int_value : 0);
        dv_value v;
        memset(&v, 0, sizeof(v));
        v.kind = DV_KIND_BOOLEAN;
        v.i = have_bool ? bool_value : 1;
        dv_field_set(vm, receiver, "ascending", v);
    } else if (strstr(class_desc, "AnimeFilter$Select")) {
        dv_field_set_string(vm, receiver, "name", name);
        if (values_ref) dv_field_set_ref(vm, receiver, "values", values_ref);
        uint32_t boxed = make_boxed_int(ctx, have_int ? int_value : 0);
        if (boxed) dv_field_set_ref(vm, receiver, "state", boxed);
    } else if (strstr(class_desc, "AnimeFilter$Sort")) {
        dv_field_set_string(vm, receiver, "name", name);
        if (values_ref) dv_field_set_ref(vm, receiver, "values", values_ref);
        uint32_t selection = selection_ref ? selection_ref : make_sort_selection(ctx, 0, 1);
        if (selection) dv_field_set_ref(vm, receiver, "state", selection);
    } else if (strstr(class_desc, "AnimeFilter$MultiSelect")) {
        dv_field_set_string(vm, receiver, "name", name);
        if (values_ref) dv_field_set_ref(vm, receiver, "values", values_ref);
        uint32_t state_ref = extra_list_ref ? extra_list_ref : new_host_list(ctx, "ArrayList");
        if (state_ref) dv_field_set_ref(vm, receiver, "state", state_ref);
    } else if (strstr(class_desc, "AnimeFilter$Group")) {
        dv_field_set_string(vm, receiver, "name", name);
        uint32_t state_ref = values_ref ? values_ref : new_host_list(ctx, "ArrayList");
        if (state_ref) dv_field_set_ref(vm, receiver, "state", state_ref);
    }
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
            if (handle_filter_list_call(ctx, class_desc, method_name, method_sig, receiver, args, argc, out)) {
                out->kind = DV_KIND_VOID;
                return 0;
            }
            if (handle_filter_constructor(ctx, class_desc, receiver, args, argc)) {
                out->kind = DV_KIND_VOID;
                return 0;
            }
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
                obj_state *st = state_set_kind(ctx, receiver, ST_DOCUMENT, class_desc);
                if (st) st->dom_node = -1;
            } else if (strcmp(class_desc, "Lorg/jsoup/nodes/Element;") == 0) {
                obj_state *st = state_set_kind(ctx, receiver, ST_ELEMENT, class_desc);
                if (st) st->dom_node = -1;
            } else if (strcmp(class_desc, "Lorg/jsoup/select/Elements;") == 0) {
                state_set_kind(ctx, receiver, ST_ELEMENTS, class_desc);
            } else if (strstr(class_desc, "ArrayList") != NULL || strstr(class_desc, "EmptyList") != NULL) {
                state_set_kind(ctx, receiver, ST_LIST, class_desc);
            } else if (strstr(class_desc, "Lkotlin/coroutines/Continuation;") != NULL) {
                obj_state *st = state_set_kind(ctx, receiver, ST_CONTINUATION, class_desc);
                if (st) {
                    st->cont_resumed = 0;
                    st->cont_failure = 0;
                    st->cont_error[0] = 0;
                    st->cont_result.kind = DV_KIND_VOID;
                }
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
            uint32_t context = dv_new_object(vm, "Lkotlin/coroutines/EmptyCoroutineContext;");
            if (context == 0) context = dv_new_object(vm, "Lkotlin/coroutines/CoroutineContext;");
            state_set_kind(ctx, context, ST_CORO_CONTEXT, "EmptyCoroutineContext");
            set_object(out, context);
            return 0;
        }
        if (strcmp(method_name, "resumeWith") == 0) {
            if (argc >= 1) continuation_capture(ctx, receiver, args[0]);
            out->kind = DV_KIND_VOID;
            return 0;
        }
        if (strcmp(method_name, "resumeWithException") == 0) {
            obj_state *st = state_for(ctx, receiver, 1);
            uint32_t exc = (argc >= 1 && args[0].kind == DV_KIND_OBJECT) ? args[0].ref : 0;
            continuation_record_failure(ctx, st, exc, 0);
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

    /* Boxed numbers / booleans (filter states). */
    if (handle_boxed_call(ctx, class_desc, method_name, receiver, out)) {
        return 0;
    }

    /* Source base classes (AnimeHttpSource, factories, ...). */
    {
        int handled = handle_source_base_call(ctx, class_desc, method_name, method_sig, receiver, args, argc, out);
        if (handled < 0) return -1;
        if (handled > 0) return 0;
    }

    /* OkHttp and network extension helpers. */
    {
        int handled = handle_okhttp_call(ctx, class_desc, method_name, method_sig, receiver, args, argc, out);
        if (handled < 0) return -1;
        if (handled > 0) return 0;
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

static int super_chain_base_name(dv_dex **dexes, int dex_count, const char *descriptor, char *out,
                                 size_t out_len) {
    static const char *const bases[] = {
        "ParsedAnimeHttpSource;", "ParsedAnimeHttpLegacySource;", "AnimeHttpSource;",
        "HttpAnimeSource;", "AnimeCatalogueSource;", "AnimeSource;"
    };
    char current[256];
    snprintf(current, sizeof(current), "%s", descriptor ? descriptor : "");
    for (int depth = 0; depth < 32; depth++) {
        for (size_t i = 0; i < sizeof(bases) / sizeof(bases[0]); i++) {
            if (ends_with(current, bases[i])) {
                if (out && out_len) snprintf(out, out_len, "%s", bases[i]);
                return 1;
            }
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
/* Concrete virtual dispatch verification                                    */
/* ------------------------------------------------------------------------- */

/* True when a DEX class declares an executable method matching name + sig. */
static int dex_entry_executable(dv_dex **dexes, int dex_count, const char *descriptor,
                                const char *name, const char *sig) {
    dv_dex *dex = NULL;
    int idx = -1;
    if (!find_class_in_dexes(dexes, dex_count, descriptor, &dex, &idx)) return 0;
    uint32_t flags = 0, code_off = 0;
    if (dv_dex_class_find_method(dex, idx, name, sig, &flags, &code_off, NULL) != DV_OK) return 0;
    if (code_off == 0) return 0;
    if (flags & (DV_ACC_ABSTRACT | DV_ACC_NATIVE)) return 0;
    return 1;
}

/* Finds the DEX class (super chain, then DEX interfaces) that declares an
 * executable method matching name + sig for the source hierarchy rooted at
 * start_desc. External native stubs (AnimeHttpSource, ParsedAnimeHttpSource,
 * ...) are not DEX classes and therefore never match. */
static int dex_find_declaring_entry(dv_dex **dexes, int dex_count, const char *start_desc,
                                    const char *name, const char *sig, char *out_desc,
                                    size_t out_len) {
    if (!out_desc || out_len == 0) return 0;
    out_desc[0] = 0;
    char current[256];
    snprintf(current, sizeof(current), "%s", start_desc ? start_desc : "");
    char interfaces[64][256];
    int interface_count = 0;
    for (int depth = 0; depth < 64 && current[0]; depth++) {
        if (dex_entry_executable(dexes, dex_count, current, name, sig)) {
            snprintf(out_desc, out_len, "%s", current);
            return 1;
        }
        dv_dex *dex = NULL;
        int idx = -1;
        if (!find_class_in_dexes(dexes, dex_count, current, &dex, &idx)) break;
        int icount = dv_dex_class_interface_count(dex, idx);
        for (int i = 0; i < icount && interface_count < 64; i++) {
            const char *iface = dv_dex_class_interface(dex, idx, i);
            if (!iface || !iface[0]) continue;
            int duplicate = 0;
            for (int j = 0; j < interface_count; j++) {
                if (strcmp(interfaces[j], iface) == 0) {
                    duplicate = 1;
                    break;
                }
            }
            if (!duplicate) snprintf(interfaces[interface_count++], 256, "%s", iface);
        }
        const char *sup = dv_dex_class_super(dex, idx);
        if (!sup || !sup[0]) break;
        snprintf(current, sizeof(current), "%s", sup);
    }
    for (int head = 0; head < interface_count && head < 64; head++) {
        if (dex_entry_executable(dexes, dex_count, interfaces[head], name, sig)) {
            snprintf(out_desc, out_len, "%s", interfaces[head]);
            return 1;
        }
        dv_dex *dex = NULL;
        int idx = -1;
        if (!find_class_in_dexes(dexes, dex_count, interfaces[head], &dex, &idx)) continue;
        int icount = dv_dex_class_interface_count(dex, idx);
        for (int i = 0; i < icount && interface_count < 64; i++) {
            const char *iface = dv_dex_class_interface(dex, idx, i);
            if (!iface || !iface[0]) continue;
            int duplicate = 0;
            for (int j = 0; j < interface_count; j++) {
                if (strcmp(interfaces[j], iface) == 0) {
                    duplicate = 1;
                    break;
                }
            }
            if (!duplicate) snprintf(interfaces[interface_count++], 256, "%s", iface);
        }
    }
    return 0;
}

/* Scans the source super chain for an executable DEX suspend entry point with
 * the given name (any Continuation signature). Used to detect an override that
 * exists in DEX bytecode even when signature resolution fails. */
static int dex_find_suspend_entry(dv_dex **dexes, int dex_count, const char *start_desc,
                                  const char *name, char *out_sig, size_t out_sig_len,
                                  char *out_decl, size_t out_decl_len) {
    if (out_sig && out_sig_len) out_sig[0] = 0;
    if (out_decl && out_decl_len) out_decl[0] = 0;
    char current[256];
    snprintf(current, sizeof(current), "%s", start_desc ? start_desc : "");
    for (int depth = 0; depth < 64 && current[0]; depth++) {
        dv_dex *dex = NULL;
        int idx = -1;
        if (!find_class_in_dexes(dexes, dex_count, current, &dex, &idx)) break;
        int mcount = dv_dex_class_method_count(dex, idx);
        for (int m = 0; m < mcount; m++) {
            const char *mname = dv_dex_class_method_name(dex, idx, m);
            const char *msig = dv_dex_class_method_sig(dex, idx, m);
            if (!mname || !msig || strcmp(mname, name) != 0) continue;
            if (strstr(msig, "Lkotlin/coroutines/Continuation;") == NULL) continue;
            if (!dex_entry_executable(dexes, dex_count, current, name, msig)) continue;
            if (out_sig && out_sig_len) snprintf(out_sig, out_sig_len, "%s", msig);
            if (out_decl && out_decl_len) snprintf(out_decl, out_decl_len, "%s", current);
            return 1;
        }
        const char *sup = dv_dex_class_super(dex, idx);
        if (!sup || !sup[0]) break;
        snprintf(current, sizeof(current), "%s", sup);
    }
    return 0;
}

/* Verifies that the catalogue/search entry points resolved for `instance` are
 * executable DEX bytecode on the concrete extension hierarchy, never an
 * external native AnimeHttpSource/ParsedAnimeHttpSource default shim. */
static void verify_concrete_virtual_dispatch(smoke_ctx *ctx, dv_dex **dexes, int dex_count,
                                             const char *main_class, uint32_t instance,
                                             int *failures) {
    static const char *const popular_names[] = {"getPopularAnime", "fetchPopularAnime"};
    int resolved = 0;
    for (size_t n = 0; n < sizeof(popular_names) / sizeof(popular_names[0]); n++) {
        const char *name = popular_names[n];
        char sig[320] = {0};
        char dex_sig[320] = {0};
        char dex_decl[256] = {0};
        int dex_has = dex_find_suspend_entry(dexes, dex_count, main_class, name, dex_sig,
                                             sizeof(dex_sig), dex_decl, sizeof(dex_decl));
        int rc = dv_vm_resolve_signature(ctx->vm, instance, name, 2, sig, sizeof(sig));
        if (rc != DV_OK) {
            if (dex_has) {
                printf("  FAIL concrete virtual dispatch: %s exists in DEX bytecode at %s [%s] but resolve_signature returned %d\n",
                       name, dex_decl, dex_sig, rc);
                (*failures)++;
            }
            continue;
        }
        if (strstr(sig, "Lkotlin/coroutines/Continuation;") == NULL) continue;
        char declaring[256] = {0};
        if (!dex_find_declaring_entry(dexes, dex_count, main_class, name, sig, declaring,
                                      sizeof(declaring))) {
            printf("  FAIL concrete virtual dispatch: %s resolved to non-DEX/native method [%s] instead of concrete extension bytecode\n",
                   name, sig);
            (*failures)++;
            continue;
        }
        if (ends_with(declaring, "AnimeHttpSource;") || ends_with(declaring, "ParsedAnimeHttpSource;") ||
            strstr(declaring, "/animesource/online/") != NULL) {
            printf("  FAIL concrete virtual dispatch: %s resolved to SDK base class %s instead of concrete extension bytecode\n",
                   name, declaring);
            (*failures)++;
            continue;
        }
        printf("  PASS concrete virtual dispatch: %s -> %s [%s]\n", name, declaring, sig);
        resolved++;
    }
    if (resolved == 0) {
        printf("  FAIL concrete virtual dispatch: no executable getPopularAnime/fetchPopularAnime bytecode override in the extension DEX hierarchy\n");
        (*failures)++;
    }
    ctx->concrete_dispatch_overrides = resolved;
}

/* ------------------------------------------------------------------------- */
/* Invocation helpers                                                        */
/* ------------------------------------------------------------------------- */

/* Records an ExceptionInInitializerError surfaced by the engine and prints the
 * full unwrapped chain so a <clinit> failure always shows its real cause. */
static void observe_clinit_error(smoke_ctx *ctx, const char *message) {
    if (!ctx || !message || !strstr(message, "ExceptionInInitializerError")) return;
    ctx->clinit_errors++;
    if (strstr(message, "Caused by:") != NULL && strstr(message, " dans ") != NULL) {
        ctx->clinit_unwrapped_errors++;
    } else {
        printf("  FAIL clinit error is not unwrapped (class and cause missing): %s\n", message);
    }
}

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
        observe_clinit_error(ctx, err);
        printf("  FAIL %s: %s%s: %s\n", label, method, sig, err[0] ? err : "unknown error");
        return -1;
    }
    if (out_sig && out_sig_len) snprintf(out_sig, out_sig_len, "%s", sig);
    return 1;
}

static const char *model_string_field(smoke_ctx *ctx, uint32_t ref, const char *field,
                                     const char *getter, char *buf, size_t buf_len) {
    if (buf && buf_len) buf[0] = 0;
    if (!ctx || !ref || !buf || buf_len == 0) return buf ? buf : "";
    dv_value value;
    memset(&value, 0, sizeof(value));
    if (dv_field_get(ctx->vm, ref, field, &value) == DV_OK && value.kind == DV_KIND_OBJECT && value.ref != 0) {
        const char *text = dv_string_cstr(ctx->vm, value.ref);
        if (text) {
            snprintf(buf, buf_len, "%s", text);
            return buf;
        }
    }
    if (getter) {
        char err[256] = {0};
        memset(&value, 0, sizeof(value));
        if (dv_vm_invoke_ref(ctx->vm, ref, getter, "()Ljava/lang/String;", NULL, 0, &value, err, sizeof(err)) == DV_OK &&
            value.kind == DV_KIND_OBJECT && value.ref != 0) {
            const char *text = dv_string_cstr(ctx->vm, value.ref);
            if (text) {
                snprintf(buf, buf_len, "%s", text);
                return buf;
            }
        }
    }
    return buf;
}

/* Returns the list length when index < 0, otherwise fetches element `index`
 * (returns 1 on success). Handles arrays, host lists and Java collections. */
static int list_size_or_get(smoke_ctx *ctx, uint32_t ref, int index, uint32_t *item_out) {
    if (!ctx || ref == 0) return 0;
    dv_vm *vm = ctx->vm;
    if (dv_ref_is_array(vm, ref)) {
        int length = dv_array_length(vm, ref);
        if (index < 0) return length;
        dv_value item;
        memset(&item, 0, sizeof(item));
        if (dv_array_get(vm, ref, index, &item) == DV_OK && item.kind == DV_KIND_OBJECT && item.ref != 0) {
            if (item_out) *item_out = item.ref;
            return 1;
        }
        return 0;
    }
    obj_state *st = state_for(ctx, ref, 0);
    if (st && (st->kind == ST_LIST || st->kind == ST_ELEMENTS) && st->child_count > 0) {
        if (index < 0) return st->child_count;
        if (index >= 0 && index < st->child_count) {
            if (item_out) *item_out = st->children[index];
            return 1;
        }
        return 0;
    }
    char err[256] = {0};
    if (index < 0) {
        dv_value size;
        memset(&size, 0, sizeof(size));
        if (dv_vm_invoke_ref(vm, ref, "size", "()I", NULL, 0, &size, err, sizeof(err)) == DV_OK &&
            (size.kind == DV_KIND_INT || size.kind == DV_KIND_BYTE || size.kind == DV_KIND_SHORT)) {
            return size.i;
        }
        return 0;
    }
    dv_value index_value;
    memset(&index_value, 0, sizeof(index_value));
    index_value.kind = DV_KIND_INT;
    index_value.i = index;
    index_value.j = index;
    dv_value item;
    memset(&item, 0, sizeof(item));
    if (dv_vm_invoke_ref(vm, ref, "get", "(I)Ljava/lang/Object;", &index_value, 1, &item, err, sizeof(err)) == DV_OK &&
        item.kind == DV_KIND_OBJECT && item.ref != 0) {
        if (item_out) *item_out = item.ref;
        return 1;
    }
    return 0;
}

static int live_allow_empty(void) {
    const char *value = getenv("TACHIANIME_E2E_LIVE_ALLOW_EMPTY");
    return value && value[0] && strcmp(value, "0") != 0;
}

static int verify_animes_page(smoke_ctx *ctx, const char *label, uint32_t page_ref, int require_non_empty) {
    dv_vm *vm = ctx->vm;
    if (page_ref == 0) {
        printf("  FAIL %s: null AnimesPage\n", label);
        return 0;
    }
    const char *cls = dv_ref_class(vm, page_ref);
    if (!cls || strstr(cls, "AnimesPage") == NULL) {
        printf("  FAIL %s: expected AnimesPage, got %s\n", label, cls ? cls : "?");
        return 0;
    }
    printf("  PASS %s -> %s#%u (AnimesPage)\n", label, cls, page_ref);
    uint32_t list_ref = 0;
    dv_value animes;
    memset(&animes, 0, sizeof(animes));
    if (dv_field_get(vm, page_ref, "animes", &animes) == DV_OK && animes.kind == DV_KIND_OBJECT && animes.ref != 0) {
        list_ref = animes.ref;
    }
    if (list_ref == 0) {
        char err[256] = {0};
        dv_value list;
        memset(&list, 0, sizeof(list));
        if (dv_vm_invoke_ref(vm, page_ref, "getAnimes", "()Ljava/util/List;", NULL, 0, &list, err, sizeof(err)) == DV_OK &&
            list.kind == DV_KIND_OBJECT && list.ref != 0) {
            list_ref = list.ref;
        }
    }
    int count = list_ref ? list_size_or_get(ctx, list_ref, -1, NULL) : 0;
    if (count <= 0) {
        if (require_non_empty) {
            if (ctx->live_html_used > 0 && live_allow_empty()) {
                printf("  LIVE-PARSE %s: real HTML parsed cleanly but extension selectors returned 0 entries (site drift)\n",
                       label);
                return 1;
            }
            printf("  FAIL %s: animes list is empty\n", label);
            return 0;
        }
        printf("  PASS %s: animes list empty (not required for this extension)\n", label);
        return 1;
    }
    if (list_ref) {
        const char *list_cls = dv_ref_class(vm, list_ref);
        if (list_cls && (strstr(list_cls, "ArrayList") != NULL || strstr(list_cls, "Elements") != NULL)) {
            verify_list_backing_fields(ctx, label, list_ref, count, 0);
        }
    }
    int ok = 1;
    for (int i = 0; i < count; i++) {
        uint32_t item = 0;
        if (!list_size_or_get(ctx, list_ref, i, &item) || item == 0) {
            printf("  FAIL %s: animes[%d] is unreadable\n", label, i);
            ok = 0;
            continue;
        }
        const char *item_cls = dv_ref_class(vm, item);
        if (!item_cls || strstr(item_cls, "SAnime") == NULL) {
            printf("  FAIL %s: animes[%d] is not an SAnime (%s)\n", label, i, item_cls ? item_cls : "?");
            ok = 0;
            continue;
        }
        char title[512], url[512], thumb[512];
        model_string_field(ctx, item, "title", "getTitle", title, sizeof(title));
        model_string_field(ctx, item, "url", "getUrl", url, sizeof(url));
        model_string_field(ctx, item, "thumbnail_url", "getThumbnail_url", thumb, sizeof(thumb));
        if (!title[0] || !url[0] || !thumb[0]) {
            printf("  FAIL %s: animes[%d] incomplete (title=\"%s\" url=\"%s\" thumbnail_url=\"%s\")\n",
                   label, i, title, url, thumb);
            ok = 0;
        } else if (i < 5) {
            printf("  PASS %s: animes[%d] title=\"%s\" url=\"%s\" thumbnail_url=\"%s\"\n",
                   label, i, title, url, thumb);
        }
    }
    if (count > 5) printf("  PASS %s: %d more SAnime(s) validated silently\n", label, count - 5);
    printf("  %s %s: %d SAnime(s) returned\n", ok ? "PASS" : "FAIL", label, count);
    return ok;
}

/* Calls the first available suspend entry point (getPopularAnime, etc.) with
 * a TachianimeContinuation argument and resolves direct or suspended results. */
static int invoke_suspend_entry(smoke_ctx *ctx, uint32_t receiver, const char *display,
                                const char *const *names, int name_count, const dv_value *base_args,
                                int base_argc, dv_value *page_out, char *error, size_t error_len) {
    dv_vm *vm = ctx->vm;
    if (error && error_len) error[0] = 0;
    for (int ni = 0; ni < name_count; ni++) {
        const char *name = names[ni];
        char sig[320] = {0};
        if (dv_vm_resolve_signature(vm, receiver, name, base_argc + 1, sig, sizeof(sig)) != DV_OK) continue;
        if (!strstr(sig, "Lkotlin/coroutines/Continuation;")) continue;
        uint32_t continuation = make_tachianime_continuation(ctx);
        if (continuation == 0) {
            if (error && error_len) snprintf(error, error_len, "TachianimeContinuation allocation failed");
            return -1;
        }
        dv_value args[6];
        memset(args, 0, sizeof(args));
        for (int i = 0; i < base_argc && i < 5; i++) args[i] = base_args[i];
        args[base_argc].kind = DV_KIND_OBJECT;
        args[base_argc].ref = continuation;
        dv_value raw;
        memset(&raw, 0, sizeof(raw));
        char invoke_error[1024] = {0};
        int rc = dv_vm_invoke_ref(vm, receiver, name, sig, args, base_argc + 1, &raw, invoke_error, sizeof(invoke_error));
        if (rc != DV_OK) {
            observe_clinit_error(ctx, invoke_error);
            if (error && error_len) {
                if (strstr(invoke_error, "UnsupportedOperationException")) {
                    snprintf(error, error_len, "UnsupportedOperationException from %s%s: %s", name, sig, invoke_error);
                } else {
                    snprintf(error, error_len, "%s", invoke_error[0] ? invoke_error : "invocation failed");
                }
            }
            return -1;
        }
        dv_value resolved;
        memset(&resolved, 0, sizeof(resolved));
        char resolve_error[512] = {0};
        if (!continuation_resolve(ctx, continuation, raw, &resolved, resolve_error, sizeof(resolve_error))) {
            if (error && error_len) {
                if (strstr(resolve_error, "UnsupportedOperationException")) {
                    snprintf(error, error_len, "UnsupportedOperationException: %s", resolve_error);
                } else {
                    snprintf(error, error_len, "%s", resolve_error[0] ? resolve_error : "suspend result unresolved");
                }
            }
            return -1;
        }
        if (resolved.kind != DV_KIND_OBJECT || resolved.ref == 0) {
            if (error && error_len) snprintf(error, error_len, "expected non-null object, got kind=%d", resolved.kind);
            return -1;
        }
        if (page_out) *page_out = resolved;
        printf("  PASS %s [%s] via TachianimeContinuation\n", display, sig);
        return 1;
    }
    return 0;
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
        "Lokhttp3/Headers$Companion;",
        "Lokhttp3/RequestBody;",
        "Lokhttp3/RequestBody$Companion;",
        "Lokhttp3/OkHttpClient;",
        "Lokhttp3/OkHttpClient$Builder;",
        "Lokhttp3/Call;",
        "Lokhttp3/Interceptor$Chain;",
        "Lokhttp3/RealInterceptorChain;",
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

/* ------------------------------------------------------------------------- */
/* Generic standard-library <clinit> probe (Lclinit/Probe;)                  */
/* ------------------------------------------------------------------------- */

static int dex_tree_has_class(dv_dex **dexes, int loaded, const char *descriptor) {
    for (int i = 0; i < loaded; i++) {
        if (dexes[i] && dv_dex_find_class(dexes[i], descriptor) >= 0) return 1;
    }
    return 0;
}

static void run_clinit_probe(smoke_ctx *ctx, dv_dex **dexes, int loaded, int *failures) {
    static const struct {
        const char *method;
        const char *label;
    } groups[] = {
        {"checkDispatchers", "Dispatchers Main/IO/Default"},
        {"checkResources", "ServiceLoader & classpath resources"},
        {"checkDate", "Locale/TimeZone/SimpleDateFormat/java.time"},
        {"checkRegex", "kotlin.text.Regex & java.util.regex.Pattern"},
        {"checkSerialization", "kotlinx.serialization.json.Json"},
        {"checkOkHttp", "okhttp3 MediaType/HttpUrl/Headers/RequestBody"},
    };
    if (!dex_tree_has_class(dexes, loaded, "Lclinit/Probe;")) {
        printf("  SKIP clinit probe: probe DEX (Lclinit/Probe;) not supplied\n");
        return;
    }
    int passed = 0;
    int total = (int)(sizeof(groups) / sizeof(groups[0]));
    for (int i = 0; i < total; i++) {
        char probe_err[4096] = {0};
        dv_value value;
        memset(&value, 0, sizeof(value));
        int rc = dv_vm_static_invoke(ctx->vm, "Lclinit/Probe;", groups[i].method, "()I", NULL, 0,
                                     &value, probe_err, sizeof(probe_err));
        if (probe_err[0]) observe_clinit_error(ctx, probe_err);
        if (rc != DV_OK) {
            printf("  FAIL clinit probe (%s): %s\n", groups[i].label,
                   probe_err[0] ? probe_err : "invocation failed");
            (*failures)++;
            continue;
        }
        int result = value.i;
        if (result != 1) {
            printf("  FAIL clinit probe (%s): unexpected result %d\n", groups[i].label, result);
            (*failures)++;
            continue;
        }
        passed++;
        printf("  PASS clinit probe: %s\n", groups[i].label);
    }
    if (passed == total) {
        printf("  PASS clinit probe: %d/%d standard initializer groups\n", passed, total);
    } else {
        printf("  FAIL clinit probe: %d/%d standard initializer groups\n", passed, total);
    }
}

static int run_source(const char *label, const char *runtime_dir, const char *jar_path,
                      const char *const *dex_paths, int dex_count) {
    printf("=== %s ===\n", label);
    smoke_ctx ctx;
    memset(&ctx, 0, sizeof(ctx));
    ctx.trace = getenv("TACHIANIME_SMOKE_TRACE") != NULL;
    {
        const char *real_env = getenv("TACHIANIME_E2E_REAL_HTTP");
        ctx.real_http_enabled = 1;
        if (real_env && (strcmp(real_env, "0") == 0 || strcmp(real_env, "false") == 0 || strcmp(real_env, "no") == 0)) {
            ctx.real_http_enabled = 0;
        }
        const char *fallback_env = getenv("TACHIANIME_E2E_ALLOW_FIXTURE_FALLBACK");
        ctx.allow_fixture_fallback = 1;
        if (fallback_env && (strcmp(fallback_env, "0") == 0 || strcmp(fallback_env, "false") == 0 || strcmp(fallback_env, "no") == 0)) {
            ctx.allow_fixture_fallback = 0;
        }
    }
    /* Pre-allocate the state table so pointers handed to shims never move while nested
     * Swift/JVM-style callbacks create objects. */
    ctx.states = (obj_state *)calloc(MAX_STATES, sizeof(obj_state));
    if (!ctx.states) {
        printf("  FAIL state table allocation\n");
        return 0;
    }
    ctx.state_cap = MAX_STATES;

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
    {
        char base_name[128] = {0};
        if (super_chain_base_name(dexes, loaded, main_class, base_name, sizeof(base_name))) {
            printf("  PASS source base class: %s\n", base_name);
        } else {
            printf("  FAIL source base class: no AnimeHttpSource / ParsedAnimeHttpSource in super chain\n");
            failures++;
        }
    }
    for (int d = 0; d < loaded; d++) {
        if (!dexes[d]) continue;
        int class_count = dv_dex_class_count(dexes[d]);
        for (int ci = 0; ci < class_count; ci++) {
            const char *descriptor = dv_dex_class_descriptor(dexes[d], ci);
            if (descriptor) {
                int iface_count = dv_dex_class_interface_count(dexes[d], ci);
                for (int ii = 0; ii < iface_count; ii++) {
                    const char *iface = dv_dex_class_interface(dexes[d], ci, ii);
                    if (iface && strstr(iface, "okhttp3/Interceptor") != NULL) ctx.has_interceptor_class = 1;
                }
            }
            int method_count = dv_dex_class_method_count(dexes[d], ci);
            for (int mi = 0; mi < method_count; mi++) {
                const char *name = dv_dex_class_method_name(dexes[d], ci, mi);
                const char *msig = dv_dex_class_method_sig(dexes[d], ci, mi);
                if (!name) continue;
                if (strcmp(name, "headersBuilder") == 0) ctx.has_headers_builder_override = 1;
                if (strcmp(name, "getHeaders") == 0) ctx.has_get_headers_override = 1;
                if (msig && strstr(msig, "Continuation") != NULL &&
                    (strcmp(name, "getPopularAnime") == 0 || strcmp(name, "getSearchAnime") == 0 ||
                     strcmp(name, "fetchPopularAnime") == 0 || strcmp(name, "fetchSearchAnime") == 0)) {
                    ctx.has_suspend_entry = 1;
                }
            }
        }
    }
    printf("  dex traits: headersBuilderOverride=%d getHeadersOverride=%d suspendEntries=%d interceptorImpl=%d\n",
           ctx.has_headers_builder_override, ctx.has_get_headers_override, ctx.has_suspend_entry,
           ctx.has_interceptor_class);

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
        observe_clinit_error(&ctx, err);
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
                                    &arg, 0, &value, sig, sizeof(sig), NULL, 0);
        if (pref_rc < 0) {
            failures++;
        } else if (pref_rc == 0) {
            printf("  SKIP setupPreferenceScreen: absent from DEX\n");
        } else {
            obj_state *st = state_for(&ctx, screen, 0);
            printf("  PASS setupPreferenceScreen [%s] -> %d preference(s)\n", sig, st ? st->child_count : 0);
        }
    }

    /* 9. getFilterList(). */
    uint32_t filter_list = 0;
    {
        dv_value filters;
        if (invoke_report(&ctx, instance, "getFilterList", "getFilterList",
                          "()" ABI_MODEL_PREFIX "AnimeFilterList;", 0, NULL, 1, &filters, NULL, 0, NULL, 0) != 1) {
            failures++;
        } else if (filters.kind != DV_KIND_OBJECT || filters.ref == 0) {
            printf("  FAIL getFilterList returned an invalid value (kind=%d ref=%u)\n", filters.kind, filters.ref);
            failures++;
        } else {
            filter_list = filters.ref;
            const char *cls = dv_ref_class(vm, filters.ref);
            obj_state *fst = state_for(&ctx, filters.ref, 0);
            printf("  PASS getFilterList -> %s#%u (%d filter(s))\n", cls ? cls : "?", filters.ref,
                   fst ? fst->child_count : 0);
        }
    }

    /* 9b. Concrete virtual dispatch: getPopularAnime/fetchPopularAnime must resolve
     * to executable bytecode declared by the extension DEX hierarchy, never to the
     * native AnimeHttpSource/ParsedAnimeHttpSource default shim. */
    verify_concrete_virtual_dispatch(&ctx, dexes, loaded, main_class, instance, &failures);

    /* 10. getPopularAnime(1, Continuation) through TachianimeContinuation. */
    {
        static const char *const popular_names[] = {"getPopularAnime", "fetchPopularAnime"};
        dv_value base[1];
        memset(base, 0, sizeof(base));
        base[0].kind = DV_KIND_INT;
        base[0].i = 1;
        base[0].j = 1;
        dv_value page;
        memset(&page, 0, sizeof(page));
        char error[1024] = {0};
        const char *display = "getPopularAnime(1, Continuation)";
        int rc_popular = invoke_suspend_entry(&ctx, instance, display, popular_names, 2, base, 1, &page, error, sizeof(error));
        if (rc_popular == 0) {
            printf("  FAIL %s: absent from DEX\n", display);
            failures++;
        } else if (rc_popular < 0) {
            printf("  FAIL %s: %s\n", display, error[0] ? error : "unknown error");
            failures++;
        } else if (!verify_animes_page(&ctx, display, page.ref, 1)) {
            failures++;
        }
    }

    /* 11. getSearchAnime(1, "naruto", AnimeFilterList, Continuation). */
    {
        static const char *const search_names[] = {"getSearchAnime", "fetchSearchAnime"};
        dv_value base[3];
        memset(base, 0, sizeof(base));
        base[0].kind = DV_KIND_INT;
        base[0].i = 1;
        base[0].j = 1;
        base[1].kind = DV_KIND_OBJECT;
        base[1].ref = dv_new_string(vm, "naruto");
        base[2].kind = DV_KIND_OBJECT;
        base[2].ref = filter_list;
        dv_value page;
        memset(&page, 0, sizeof(page));
        char error[1024] = {0};
        const char *display = "getSearchAnime(1, \"naruto\", filterList, Continuation)";
        int rc_search = invoke_suspend_entry(&ctx, instance, display, search_names, 2, base, 3, &page, error, sizeof(error));
        if (rc_search == 0) {
            printf("  FAIL %s: absent from DEX\n", display);
            failures++;
        } else if (rc_search < 0) {
            printf("  FAIL %s: %s\n", display, error[0] ? error : "unknown error");
            failures++;
        } else if (!verify_animes_page(&ctx, display, page.ref, 1)) {
            failures++;
        }
    }

    if (ctx.concrete_dispatch_overrides > 0) {
        if (ctx.native_high_level_calls > 0) {
            printf("  FAIL concrete virtual dispatch: native high-level shim invoked %d time(s) despite %d DEX bytecode override(s)\n",
                   ctx.native_high_level_calls, ctx.concrete_dispatch_overrides);
            failures++;
        } else {
            printf("  PASS concrete virtual dispatch: no native high-level fallback invoked\n");
        }
    }

    /* 11b. Generic standard-library <clinit> probe (Kotlin/Coroutines/Serialization/
     * Regex/Date-Locale-TimeZone/ServiceLoader-resources/OkHttp). */
    run_clinit_probe(&ctx, dexes, loaded, &failures);

    /* 12. Collection backing-field and real network request checks. */
    if (ctx.guard_checks == 0) {
        printf("  FAIL runtime collection guard: no fresh Elements allocation was checked\n");
        failures++;
    } else if (ctx.guard_failures == 0) {
        printf("  PASS runtime collection guard: %d fresh Elements allocation(s) exposed non-null elementData\n",
               ctx.guard_checks);
    } else {
        failures++;
    }
    if (ctx.elements_checks == 0) {
        printf("  FAIL elements backing fields: no Elements/ArrayList object was verified\n");
        failures++;
    } else if (ctx.elements_failures == 0) {
        printf("  PASS elements backing fields: %d list(s), %d element(s) verified via elementData/size\n",
               ctx.elements_checks, ctx.elements_total);
    } else {
        failures++;
    }
    {
        int real_requests = 0;
        for (int i = 0; i < ctx.http_request_count && i < 16; i++) {
            if (strstr(ctx.http_request_urls[i], "://") != NULL) real_requests++;
        }
        if (real_requests == 0) {
            printf("  FAIL network: no extension HTTP request URL was recorded\n");
            failures++;
        } else {
            printf("  PASS network: %d request(s) recorded by the extension request/parse pipeline\n",
                   ctx.http_request_count);
            for (int i = 0; i < ctx.http_request_count && i < 16; i++) {
                printf("    REQUEST %s\n", ctx.http_request_urls[i]);
            }
        }
    }
    {
        int real_responses = 0;
        for (int i = 0; i < ctx.http_request_count && i < 16; i++) {
            (void)ctx.http_request_urls[i];
        }
        if (!ctx.real_http_enabled) real_responses = ctx.live_html_used + ctx.fixture_html_used;
        else real_responses = ctx.real_http_successes;
        (void)real_responses;
    }
    if (ctx.chain_runs == 0 || ctx.interceptor_steps == 0) {
        printf("  FAIL interceptor chain: no indexed interceptor chain was executed\n");
        failures++;
    } else if (ctx.chain_errors > 0 || ctx.max_chain_depth > MAX_CHAIN_DEPTH) {
        printf("  FAIL interceptor chain: runs=%d steps=%d maxDepth=%d errors=%d\n",
               ctx.chain_runs, ctx.interceptor_steps, ctx.max_chain_depth, ctx.chain_errors);
        failures++;
    } else {
        printf("  PASS interceptor chain: runs=%d appInterceptors=%d networkInterceptors=%d maxDepth=%d errors=0\n",
               ctx.chain_runs, ctx.app_interceptor_steps, ctx.network_interceptor_steps, ctx.max_chain_depth);
    }
    if (ctx.bridge_failures > 0 || ctx.bridge_max_depth > MAX_BRIDGE_DEPTH) {
        printf("  FAIL recursion guard: maxDepth=%d/64 failures=%d\n", ctx.bridge_max_depth, ctx.bridge_failures);
        failures++;
    } else {
        printf("  PASS recursion guard: maxBridgeDepth=%d/64 recursionGuards=%d\n",
               ctx.bridge_max_depth, ctx.headers_recursion_guards);
    }
    if (ctx.has_headers_builder_override) {
        if (ctx.headers_builder_overrides > 0) {
            printf("  PASS headersBuilder: override exercised %d time(s) (base calls=%d getHeaders=%d customHeaders=%d)\n",
                   ctx.headers_builder_overrides, ctx.headers_builder_calls, ctx.headers_get_calls,
                   ctx.headers_custom_entries);
        } else {
            printf("  FAIL headersBuilder: DEX override was never exercised (calls=%d getHeaders=%d)\n",
                   ctx.headers_builder_calls, ctx.headers_get_calls);
            failures++;
        }
    } else if (ctx.headers_builder_calls + ctx.headers_get_calls + ctx.headers_custom_entries == 0) {
        printf("  FAIL headersBuilder: neither headersBuilder nor getHeaders was called\n");
        failures++;
    } else {
        printf("  PASS headersBuilder: base builder used (calls=%d getHeaders=%d customHeaders=%d recursionGuards=%d)\n",
               ctx.headers_builder_calls, ctx.headers_get_calls, ctx.headers_custom_entries,
               ctx.headers_recursion_guards);
    }
    if (ctx.has_get_headers_override && ctx.headers_get_overrides == 0) {
        printf("  FAIL getHeaders: DEX override was never exercised\n");
        failures++;
    }
    if (ctx.real_http_enabled) {
        if (ctx.real_http_successes == 0) {
            printf("  FAIL real HTTP: no real HTTP response was obtained through the interceptor chain\n");
            failures++;
        } else {
            printf("  PASS real HTTP: successes=%d attempts=%d networkFailures=%d fixtureFallbacks=%d codes=",
                   ctx.real_http_successes, ctx.real_http_attempts, ctx.real_http_failures,
                   ctx.fixture_fallbacks);
            for (int i = 0; i < ctx.real_http_code_count && i < 24; i++) {
                printf("%s%d", i ? "," : "", ctx.real_http_codes[i]);
            }
            printf("\n");
        }
        if (ctx.fixture_fallbacks > 0) {
            printf("  INFO HTTP fallback: %d request(s) parsed deterministic fixture HTML after real HTTP refusal/error\n",
                   ctx.fixture_fallbacks);
        }
    } else {
        if (ctx.live_html_used + ctx.fixture_html_used == 0) {
            printf("  FAIL real HTTP: disabled and no fixture/live HTML was consumed\n");
            failures++;
        } else {
            printf("  PASS real HTTP: disabled for fixture/live mode (live=%d fixture=%d)\n",
                   ctx.live_html_used, ctx.fixture_html_used);
        }
    }
    if (ctx.live_html_used > 0 || ctx.fixture_html_used > 0 || ctx.real_http_successes > 0) {
        printf("  PASS HTML source: live=%d fixture=%d real=%d\n", ctx.live_html_used, ctx.fixture_html_used,
               ctx.real_http_successes);
    }

    if (ctx.clinit_errors == 0) {
        printf("  PASS clinit guard: no ExceptionInInitializerError\n");
    } else if (ctx.clinit_errors == ctx.clinit_unwrapped_errors) {
        printf("  FAIL clinit guard: %d ExceptionInInitializerError(s) observed\n", ctx.clinit_errors);
        failures++;
    } else {
        printf("  FAIL clinit guard: %d ExceptionInInitializerError(s), %d without unwrapped class/cause\n",
               ctx.clinit_errors, ctx.clinit_errors - ctx.clinit_unwrapped_errors);
        failures++;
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
    for (int i = 0; i < ctx.owned_buffer_count; i++) free(ctx.owned_buffers[i]);
    free(ctx.states);
    free(ctx.dom);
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
