/*
 * JvmBackend — implementation of the CDalvikVM.h runtime API on top of the
 * vendored bjvm JVM interpreter (Vendor/bjvm, exposed through tjvm_bridge.h).
 *
 * DEX classes are translated at install time by DexToClass and loaded from the
 * cached extension JAR (or from a temporary JAR when no cache path is given).
 * Host classes referenced by the DEX images (Android, OkHttp, Jsoup, ...) get
 * generated stub classes whose native methods route back to the Swift shims
 * through the historical dv_native_handler callback.
 */
#include "CDalvikVM.h"

#include "DexParser.h"
#include "DexToClass.h"
#include "JvmBackend.h"
#include "NativeStubs.h"
#include "tjvm_bridge.h"

#include <dirent.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* ------------------------------------------------------------------------- */
/* Small utilities                                                           */
/* ------------------------------------------------------------------------- */

static void set_err(char *err, size_t err_len, const char *fmt, ...) {
    if (!err || err_len == 0) return;
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(err, err_len, fmt, ap);
    va_end(ap);
}

static char *dup_cstr(const char *s) {
    if (!s) return NULL;
    size_t n = strlen(s) + 1;
    char *out = (char *)malloc(n);
    if (out) memcpy(out, s, n);
    return out;
}

static const char *internal_of_desc(const char *desc, char *buf, size_t buf_len) {
    if (!desc || desc[0] != 'L') {
        snprintf(buf, buf_len, "%s", desc ? desc : "");
        return buf;
    }
    size_t len = strlen(desc);
    if (len >= 2 && desc[len - 1] == ';') len -= 2;
    else len -= 1;
    if (len >= buf_len) len = buf_len - 1;
    if (len > 0) memcpy(buf, desc + 1, len);
    buf[len] = 0;
    return buf;
}

/* ------------------------------------------------------------------------- */
/* VM state                                                                  */
/* ------------------------------------------------------------------------- */

typedef struct dyn_field {
    char *name;
    dv_value value;
    struct dyn_field *next;
} dyn_field;

typedef struct jvm_ref {
    void *identity;
    tjvm_object *obj;
    char *descriptor;
    char *cached_utf8;
    int is_string;
    int is_array;
    int is_native;
    uint8_t *byte_cache;
    dyn_field *dyn_fields;
} jvm_ref;

typedef struct native_class_entry {
    char *desc;
    dv_native_handler handler;
    void *ctx;
} native_class_entry;

typedef struct synth_native {
    char *class_internal;
    char *method_name;
    char *descriptor;
    char *shim_name;
    char *shim_sig;
    int kind;
    struct synth_native *next;
} synth_native;

typedef struct desc_set {
    char **items;
    size_t count, cap;
} desc_set;

struct dv_vm {
    dv_native_handler default_handler;
    void *default_ctx;
    native_class_entry *natives;
    int native_count, native_cap;
    dv_dex **dexes;
    int dex_count, dex_cap;

    char *runtime_dir;
    char *cached_jar;
    char *temp_jar;
    tjvm_vm *jvm;
    int prepared;
    int preparing;

    synth_native *synth;
    desc_set known_classes;

    jvm_ref *refs; /* 1-based */
    uint32_t ref_count, ref_cap;

    int has_exception;
    char *exception_message;
};

static int ds_contains(const desc_set *set, const char *s) {
    for (size_t i = 0; i < set->count; i++) {
        if (strcmp(set->items[i], s) == 0) return 1;
    }
    return 0;
}

static int ds_add(desc_set *set, const char *s) {
    if (ds_contains(set, s)) return 1;
    if (set->count == set->cap) {
        size_t cap = set->cap ? set->cap * 2 : 16;
        char **grown = (char **)realloc(set->items, cap * sizeof(char *));
        if (!grown) return 0;
        set->items = grown;
        set->cap = cap;
    }
    char *copy = dup_cstr(s);
    if (!copy) return 0;
    set->items[set->count++] = copy;
    return 1;
}

static void ds_free(desc_set *set) {
    for (size_t i = 0; i < set->count; i++) free(set->items[i]);
    free(set->items);
    memset(set, 0, sizeof(*set));
}

/* ------------------------------------------------------------------------- */
/* Native class registry                                                     */
/* ------------------------------------------------------------------------- */

static int find_native_entry(dv_vm *vm, const char *desc, dv_native_handler *handler, void **ctx) {
    if (!vm || !desc) return 0;
    for (int i = 0; i < vm->native_count; i++) {
        if (strcmp(vm->natives[i].desc, desc) == 0) {
            if (handler) *handler = vm->natives[i].handler;
            if (ctx) *ctx = vm->natives[i].ctx;
            return 1;
        }
    }
    return 0;
}

static void clear_exception_state(dv_vm *vm) {
    vm->has_exception = 0;
    free(vm->exception_message);
    vm->exception_message = NULL;
}

/* ------------------------------------------------------------------------- */
/* Reference table                                                           */
/* ------------------------------------------------------------------------- */

static jvm_ref *ref_lookup(dv_vm *vm, uint32_t ref) {
    if (!vm || ref == 0 || ref > vm->ref_count) return NULL;
    jvm_ref *entry = &vm->refs[ref];
    return entry->obj ? entry : NULL;
}

static tjvm_object *ref_object(dv_vm *vm, uint32_t ref) {
    jvm_ref *entry = ref_lookup(vm, ref);
    return entry ? entry->obj : NULL;
}

static const char *object_descriptor(tjvm_object *obj, char *buf, size_t buf_len) {
    char name[512];
    name[0] = 0;
    if (tjvm_object_class_name(obj, name, sizeof(name)) != TJVM_OK || !name[0]) return NULL;
    if (name[0] == '[') {
        snprintf(buf, buf_len, "%s", name);
    } else {
        snprintf(buf, buf_len, "L%s;", name);
    }
    return buf;
}

static uint32_t ref_intern(dv_vm *vm, tjvm_object *obj, const char *descriptor_hint, int retain) {
    if (!obj || !vm->jvm) return 0;
    void *identity = tjvm_object_identity(obj);
    if (identity) {
        for (uint32_t i = 1; i <= vm->ref_count; i++) {
            if (vm->refs[i].obj && vm->refs[i].identity == identity) return i;
        }
    }
    tjvm_object *stored = obj;
    if (retain) {
        tjvm_object *persistent = tjvm_object_retain(vm->jvm, obj);
        if (persistent) stored = persistent;
    }
    if (vm->ref_count + 2 >= vm->ref_cap) {
        uint32_t cap = vm->ref_cap ? vm->ref_cap * 2 : 64;
        jvm_ref *grown = (jvm_ref *)realloc(vm->refs, (size_t)cap * sizeof(jvm_ref));
        if (!grown) return 0;
        memset(grown + vm->ref_cap, 0, (size_t)(cap - vm->ref_cap) * sizeof(jvm_ref));
        vm->refs = grown;
        vm->ref_cap = cap;
    }
    char desc_buf[600];
    const char *desc = descriptor_hint;
    if (!desc || !desc[0]) {
        desc = object_descriptor(stored, desc_buf, sizeof(desc_buf));
    }
    if (!desc) return 0;
    uint32_t ref = ++vm->ref_count;
    jvm_ref *entry = &vm->refs[ref];
    memset(entry, 0, sizeof(*entry));
    entry->identity = identity;
    entry->obj = stored;
    entry->descriptor = dup_cstr(desc);
    entry->is_string = tjvm_object_is_string(stored);
    entry->is_array = tjvm_object_is_array(stored);
    if (!entry->descriptor) {
        vm->ref_count--;
        return 0;
    }
    return ref;
}

/* ------------------------------------------------------------------------- */
/* Kind conversions                                                          */
/* ------------------------------------------------------------------------- */

static void tjvm_value_to_dv(dv_vm *vm, const tjvm_value *tv, dv_value *dv, int from_callback) {
    memset(dv, 0, sizeof(*dv));
    if (!tv) {
        dv->kind = DV_KIND_VOID;
        return;
    }
    switch (tv->kind) {
    case TJVM_KIND_LONG:
        dv->kind = DV_KIND_LONG;
        dv->j = tv->j;
        break;
    case TJVM_KIND_FLOAT:
        dv->kind = DV_KIND_FLOAT;
        dv->f = tv->f;
        break;
    case TJVM_KIND_DOUBLE:
        dv->kind = DV_KIND_DOUBLE;
        dv->d = tv->d;
        break;
    case TJVM_KIND_OBJECT:
        dv->kind = DV_KIND_OBJECT;
        dv->ref = tv->obj ? ref_intern(vm, tv->obj, NULL, from_callback) : 0;
        break;
    case TJVM_KIND_VOID:
        dv->kind = DV_KIND_VOID;
        break;
    default:
        dv->kind = tv->kind; /* enum values match DV_KIND_INT..SHORT */
        dv->i = tv->i;
        dv->j = tv->i;
        break;
    }
}

static void dv_value_to_tjvm(dv_vm *vm, const dv_value *dv, tjvm_value *tv) {
    memset(tv, 0, sizeof(*tv));
    if (!dv) {
        tv->kind = TJVM_KIND_VOID;
        return;
    }
    switch (dv->kind) {
    case DV_KIND_LONG:
        tv->kind = TJVM_KIND_LONG;
        tv->j = dv->j;
        break;
    case DV_KIND_FLOAT:
        tv->kind = TJVM_KIND_FLOAT;
        tv->f = dv->f;
        break;
    case DV_KIND_DOUBLE:
        tv->kind = TJVM_KIND_DOUBLE;
        tv->d = dv->d;
        break;
    case DV_KIND_OBJECT:
        tv->kind = TJVM_KIND_OBJECT;
        tv->obj = dv->ref ? ref_object(vm, dv->ref) : NULL;
        break;
    case DV_KIND_INT:
    case DV_KIND_BOOLEAN:
    case DV_KIND_BYTE:
    case DV_KIND_CHAR:
    case DV_KIND_SHORT:
        tv->kind = dv->kind;
        tv->i = dv->i;
        break;
    default:
        tv->kind = TJVM_KIND_VOID;
        break;
    }
}

static int desc_return_kind(const char *sig) {
    const char *close = sig ? strchr(sig, ')') : NULL;
    if (!close || !close[1]) return DV_KIND_VOID;
    switch (close[1]) {
    case 'V': return DV_KIND_VOID;
    case 'J': return DV_KIND_LONG;
    case 'F': return DV_KIND_FLOAT;
    case 'D': return DV_KIND_DOUBLE;
    case 'L':
    case '[': return DV_KIND_OBJECT;
    case 'Z': return DV_KIND_BOOLEAN;
    case 'B': return DV_KIND_BYTE;
    case 'C': return DV_KIND_CHAR;
    case 'S': return DV_KIND_SHORT;
    default: return DV_KIND_INT;
    }
}

/* ------------------------------------------------------------------------- */
/* Runtime directory and JVM creation                                        */
/* ------------------------------------------------------------------------- */

static int file_exists(const char *path) {
    if (!path || !path[0]) return 0;
    FILE *f = fopen(path, "rb");
    if (!f) return 0;
    fclose(f);
    return 1;
}

static char *join_path(const char *dir, const char *name) {
    size_t len = strlen(dir) + strlen(name) + 2;
    char *out = (char *)malloc(len);
    if (!out) return NULL;
    snprintf(out, len, "%s/%s", dir, name);
    return out;
}

static char *resolve_runtime_dir(dv_vm *vm) {
    const char *candidates[6];
    int count = 0;
    if (vm->runtime_dir && vm->runtime_dir[0]) candidates[count++] = vm->runtime_dir;
    const char *env = getenv("TACHIANIME_JVM_RUNTIME_DIR");
    if (env && env[0]) candidates[count++] = env;
    env = getenv("TJVM_RUNTIME_DIR");
    if (env && env[0]) candidates[count++] = env;
    candidates[count++] = "Resources/JvmRuntime";
    candidates[count++] = "./JvmRuntime";
    for (int i = 0; i < count; i++) {
        char *jdk = join_path(candidates[i], "jdk23.jar");
        if (jdk && file_exists(jdk)) return join_path(candidates[i], "");
        free(jdk);
    }
    return NULL;
}

static int cmp_cstr(const void *a, const void *b) {
    return strcmp(*(const char *const *)a, *(const char *const *)b);
}

static char *build_runtime_classpath(dv_vm *vm, const char *runtime_dir, const char *extra_jar) {
    (void)vm;
    DIR *dir = opendir(runtime_dir);
    if (!dir) return NULL;
    size_t cap = 16, count = 0;
    char **jars = (char **)calloc(cap, sizeof(char *));
    if (!jars) {
        closedir(dir);
        return NULL;
    }
    struct dirent *entry;
    while ((entry = readdir(dir)) != NULL) {
        const char *name = entry->d_name;
        size_t len = strlen(name);
        if (len <= 4 || strcmp(name + len - 4, ".jar") != 0) continue;
        if (strcmp(name, "jdk23.jar") == 0) continue;
        if (count == cap) {
            cap *= 2;
            char **grown = (char **)realloc(jars, cap * sizeof(char *));
            if (!grown) break;
            jars = grown;
        }
        jars[count++] = join_path(runtime_dir, name);
        if (!jars[count - 1]) break;
    }
    closedir(dir);
    if (count > 1) qsort(jars, count, sizeof(char *), cmp_cstr);
    size_t total = 1;
    for (size_t i = 0; i < count; i++) total += strlen(jars[i]) + 1;
    if (extra_jar && extra_jar[0]) total += strlen(extra_jar) + 1;
    char *out = (char *)malloc(total + 64);
    if (!out) {
        for (size_t i = 0; i < count; i++) free(jars[i]);
        free(jars);
        return NULL;
    }
    out[0] = 0;
    /* The translated extension JAR goes first so extension classes win over
     * any same-named class in the runtime JARs and cannot be dropped by a
     * truncated classpath. */
    if (extra_jar && extra_jar[0]) {
        strcat(out, extra_jar);
    }
    for (size_t i = 0; i < count; i++) {
        if (out[0]) strcat(out, ":");
        strcat(out, jars[i]);
    }
    for (size_t i = 0; i < count; i++) free(jars[i]);
    free(jars);
    return out;
}

/* ------------------------------------------------------------------------- */
/* Native method trampoline (bjvm -> host shims)                             */
/* ------------------------------------------------------------------------- */

static synth_native *find_synth(dv_vm *vm, const char *class_internal, const char *method_name,
                                const char *descriptor) {
    for (synth_native *s = vm->synth; s; s = s->next) {
        if (strcmp(s->class_internal, class_internal) == 0 && strcmp(s->method_name, method_name) == 0 &&
            strcmp(s->descriptor, descriptor) == 0) {
            return s;
        }
    }
    return NULL;
}

static int call_host_handler(dv_vm *vm, const char *class_desc, const char *method_name,
                             const char *signature, uint32_t receiver, const dv_value *args, int argc,
                             dv_value *out, char *err, size_t err_len) {
    dv_native_handler handler = NULL;
    void *ctx = NULL;
    if (!find_native_entry(vm, class_desc, &handler, &ctx)) {
        handler = vm->default_handler;
        ctx = vm->default_ctx;
    }
    if (!handler) {
        set_err(err, err_len, "Methode native non prise en charge : %s->%s%s", class_desc, method_name,
                signature);
        return DV_ERR_EXCEPTION;
    }
    dv_value local;
    memset(&local, 0, sizeof(local));
    local.kind = DV_KIND_VOID;
    clear_exception_state(vm);
    int rc = handler(ctx, vm, class_desc, method_name, signature, receiver, args, argc, &local);
    if (rc != 0) {
        const char *msg = vm->exception_message && vm->exception_message[0]
                              ? vm->exception_message
                              : "Echec de l'appel natif.";
        set_err(err, err_len, "%s", msg);
        clear_exception_state(vm);
        return DV_ERR_EXCEPTION;
    }
    if (out) *out = local;
    return DV_OK;
}

typedef struct {
    const char *iface_desc;
    const char *proxy_internal;
    const char *const *names;
    const char *const *sigs;
    size_t count;
} HostProxyDef;

static const char *const hp_cont_names[] = {"getContext", "resumeWith"};
static const char *const hp_cont_sigs[] = {"()Lkotlin/coroutines/CoroutineContext;", "(Ljava/lang/Object;)V"};
static const char *const hp_list_names[] = {"add", "add", "addAll", "clear", "contains", "get", "isEmpty", "iterator", "listIterator", "remove", "size"};
static const char *const hp_list_sigs[] = {"(ILjava/lang/Object;)V", "(Ljava/lang/Object;)Z", "(Ljava/util/Collection;)Z", "()V", "(Ljava/lang/Object;)Z", "(I)Ljava/lang/Object;", "()Z", "()Ljava/util/Iterator;", "(I)Ljava/util/ListIterator;", "(Ljava/lang/Object;)Z", "()I"};
static const char *const hp_coll_names[] = {"add", "isEmpty", "size", "toArray"};
static const char *const hp_coll_sigs[] = {"(Ljava/lang/Object;)Z", "()Z", "()I", "([Ljava/lang/Object;)[Ljava/lang/Object;"};
static const char *const hp_set_names[] = {"contains", "iterator"};
static const char *const hp_set_sigs[] = {"(Ljava/lang/Object;)Z", "()Ljava/util/Iterator;"};
static const char *const hp_map_names[] = {"clear", "entrySet", "get", "isEmpty", "keySet", "put", "size", "values"};
static const char *const hp_map_sigs[] = {"()V", "()Ljava/util/Set;", "(Ljava/lang/Object;)Ljava/lang/Object;", "()Z", "()Ljava/util/Set;", "(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;", "()I", "()Ljava/util/Collection;"};
static const char *const hp_entry_names[] = {"getKey", "getValue"};
static const char *const hp_entry_sigs[] = {"()Ljava/lang/Object;", "()Ljava/lang/Object;"};
static const char *const hp_iter_names[] = {"hasNext", "next"};
static const char *const hp_iter_sigs[] = {"()Z", "()Ljava/lang/Object;"};
static const char *const hp_listiter_names[] = {"add", "hasNext", "hasPrevious", "next", "nextIndex", "previous", "previousIndex", "remove", "set"};
static const char *const hp_listiter_sigs[] = {"(Ljava/lang/Object;)V", "()Z", "()Z", "()Ljava/lang/Object;", "()I", "()Ljava/lang/Object;", "()I", "()V", "(Ljava/lang/Object;)V"};
static const char *const hp_iterable_names[] = {"iterator"};
static const char *const hp_iterable_sigs[] = {"()Ljava/util/Iterator;"};

static const HostProxyDef host_proxies[] = {
    {"Lkotlin/coroutines/Continuation;", "tjvm/HostProxy/Continuation", hp_cont_names, hp_cont_sigs, 2},
    {"Ljava/util/List;", "tjvm/HostProxy/List", hp_list_names, hp_list_sigs, 11},
    {"Ljava/util/Collection;", "tjvm/HostProxy/Collection", hp_coll_names, hp_coll_sigs, 4},
    {"Ljava/util/Set;", "tjvm/HostProxy/Set", hp_set_names, hp_set_sigs, 2},
    {"Ljava/util/Map;", "tjvm/HostProxy/Map", hp_map_names, hp_map_sigs, 8},
    {"Ljava/util/Map$Entry;", "tjvm/HostProxy/MapEntry", hp_entry_names, hp_entry_sigs, 2},
    {"Ljava/util/Iterator;", "tjvm/HostProxy/Iterator", hp_iter_names, hp_iter_sigs, 2},
    {"Ljava/util/ListIterator;", "tjvm/HostProxy/ListIterator", hp_listiter_names, hp_listiter_sigs, 9},
    {"Ljava/lang/Iterable;", "tjvm/HostProxy/Iterable", hp_iterable_names, hp_iterable_sigs, 1},
};

static const char *host_proxy_internal_for_desc(const char *desc) {
    if (!desc) return NULL;
    for (size_t i = 0; i < sizeof(host_proxies) / sizeof(host_proxies[0]); i++) {
        if (strcmp(host_proxies[i].iface_desc, desc) == 0) return host_proxies[i].proxy_internal;
    }
    return NULL;
}

static const char *host_proxy_desc_for_internal(const char *internal) {
    if (!internal) return NULL;
    for (size_t i = 0; i < sizeof(host_proxies) / sizeof(host_proxies[0]); i++) {
        if (strcmp(host_proxies[i].proxy_internal, internal) == 0) return host_proxies[i].iface_desc;
    }
    return NULL;
}

static int jvm_native_callback(void *ctx, tjvm_vm *jvm, const char *class_name, const char *method_name,
                               const char *descriptor, tjvm_object *receiver, const tjvm_value *args,
                               int argc, tjvm_value *out, char *err, size_t err_len) {
    (void)jvm;
    dv_vm *vm = (dv_vm *)ctx;
    memset(out, 0, sizeof(*out));
    synth_native *synth = find_synth(vm, class_name, method_name, descriptor);
    const char *shim_name = synth ? synth->shim_name : method_name;
    const char *shim_sig = synth ? synth->shim_sig : descriptor;
    int kind = synth ? synth->kind : STUB_NATIVE_NORMAL;

    char class_desc[512];
    const char *proxy_desc = host_proxy_desc_for_internal(class_name);
    if (proxy_desc) {
        snprintf(class_desc, sizeof(class_desc), "%s", proxy_desc);
    } else {
        snprintf(class_desc, sizeof(class_desc), "L%s;", class_name);
    }

    dv_value dargs[64];
    dv_value *heap_args = NULL;
    int dargc = argc;
    const tjvm_value *src = args;
    if (kind == STUB_NATIVE_CTOR) {
        if (argc > 0 && args[0].obj) receiver = args[0].obj;
        src = args + 1;
        dargc = argc - 1;
    } else if (kind == STUB_NATIVE_SGET) {
        receiver = NULL;
        src = args;
        dargc = 0;
    }
    if (dargc < 0) dargc = 0;
    dv_value *dptr = dargs;
    if (dargc > 64) {
        heap_args = (dv_value *)calloc((size_t)dargc, sizeof(dv_value));
        if (!heap_args) {
            set_err(err, err_len, "Memoire insuffisante.");
            return TJVM_ERR_OUT_OF_MEMORY;
        }
        dptr = heap_args;
    }
    for (int i = 0; i < dargc; i++) tjvm_value_to_dv(vm, &src[i], &dptr[i], 1);
    uint32_t receiver_ref = receiver ? ref_intern(vm, receiver, NULL, 1) : 0;

    dv_value result;
    memset(&result, 0, sizeof(result));
    result.kind = DV_KIND_VOID;

    if (kind == STUB_NATIVE_SGET) {
        /* Static fields on host classes: a missing handler yields a zero value. */
        int rc = call_host_handler(vm, class_desc, shim_name, shim_sig, 0, NULL, 0, &result, err, err_len);
        if (rc != DV_OK) {
            /* Swallow and return the zero value of the field type. */
            memset(&result, 0, sizeof(result));
            result.kind = desc_return_kind(shim_sig);
        }
        tjvm_value tv;
        dv_value_to_tjvm(vm, &result, &tv);
        if (tv.kind == TJVM_KIND_VOID) {
            tv.kind = TJVM_KIND_INT;
            tv.i = 0;
        }
        *out = tv;
        free(heap_args);
        return TJVM_OK;
    }

    int rc = call_host_handler(vm, class_desc, shim_name, shim_sig, receiver_ref, dptr, dargc, &result,
                               err, err_len);
    free(heap_args);
    if (rc != DV_OK) return TJVM_ERR_EXCEPTION;
    int want = desc_return_kind(descriptor);
    if (want == DV_KIND_VOID) {
        out->kind = TJVM_KIND_VOID;
        return TJVM_OK;
    }
    tjvm_value tv;
    dv_value_to_tjvm(vm, &result, &tv);
    if (result.kind == DV_KIND_VOID && want != DV_KIND_VOID) {
        memset(&tv, 0, sizeof(tv));
        tv.kind = (want == DV_KIND_OBJECT) ? TJVM_KIND_OBJECT : TJVM_KIND_INT;
    }
    *out = tv;
    return TJVM_OK;
}

/* ------------------------------------------------------------------------- */
/* Preparation (JVM creation, stubs, class sources)                          */
/* ------------------------------------------------------------------------- */

static int class_exists_cb(void *ctx, const char *internal_name) {
    dv_vm *vm = (dv_vm *)ctx;
    return tjvm_class_exists_quiet(vm->jvm, internal_name);
}

static void free_synth_list(synth_native *s) {
    while (s) {
        synth_native *next = s->next;
        free(s->class_internal);
        free(s->method_name);
        free(s->descriptor);
        free(s->shim_name);
        free(s->shim_sig);
        free(s);
        s = next;
    }
}

static void drop_prepared_state(dv_vm *vm) {
    if (vm->jvm) {
        tjvm_vm_destroy(vm->jvm);
        vm->jvm = NULL;
    }
    free_synth_list(vm->synth);
    vm->synth = NULL;
    if (vm->temp_jar) {
        unlink(vm->temp_jar);
        free(vm->temp_jar);
        vm->temp_jar = NULL;
    }
    vm->prepared = 0;
    vm->preparing = 0;
}

static tjvm_vm *create_jvm(dv_vm *vm, const char *runtime_dir, const char *extra_jar, char *err,
                           size_t err_len) {
    char *classpath = build_runtime_classpath(vm, runtime_dir, extra_jar);
    if (!classpath) {
        set_err(err, err_len, "Repertoire JVM introuvable : %s", runtime_dir);
        return NULL;
    }
    char *jdk = join_path(runtime_dir, "jdk23.jar");
    if (!jdk) {
        free(classpath);
        set_err(err, err_len, "Memoire insuffisante.");
        return NULL;
    }
    char jerr[4096];
    jerr[0] = 0;
    tjvm_vm *jvm = tjvm_vm_create(classpath, jdk, (size_t)64 << 20, jerr, sizeof(jerr));
    if (!jvm) {
        /* bjvm's module bootstrap probes "./jdk23.jar" from the runtime directory. */
        char cwd[1024];
        if (getcwd(cwd, sizeof(cwd))) {
            if (chdir(runtime_dir) == 0) {
                char *rel = join_path(".", "jdk23.jar");
                if (rel) {
                    jvm = tjvm_vm_create(classpath, rel, (size_t)64 << 20, jerr, sizeof(jerr));
                    free(rel);
                }
                if (chdir(cwd) != 0) {
                    /* ignore restore failure */
                }
            }
        }
    }
    free(jdk);
    free(classpath);
    if (!jvm) {
        set_err(err, err_len, "%s", jerr[0] ? jerr : "Creation de la JVM impossible.");
        return NULL;
    }
    return jvm;
}

static int ensure_prepared(dv_vm *vm, char *err, size_t err_len) {
    if (vm->prepared) return DV_OK;
    if (vm->preparing) {
        set_err(err, err_len, "Initialisation JVM reentrante.");
        return DV_ERR_INVALID_ARGUMENT;
    }
    vm->preparing = 1;
    char *runtime_dir = resolve_runtime_dir(vm);
    if (!runtime_dir) {
        set_err(err, err_len,
                "Runtime JVM introuvable (jdk23.jar absent). Utilisez dv_vm_set_runtime_dir().");
        vm->preparing = 0;
        return DV_ERR_INVALID_ARGUMENT;
    }

    /* Choose the class source for translated DEX classes. */
    const char *extra_jar = NULL;
    char *temp_jar = NULL;
    if (vm->cached_jar && file_exists(vm->cached_jar)) {
        extra_jar = vm->cached_jar;
    } else if (vm->dex_count > 0) {
        const char *tmp = getenv("TMPDIR");
        if (!tmp || !tmp[0]) tmp = "/tmp";
        char path[1024];
        static unsigned counter = 0;
        snprintf(path, sizeof(path), "%s/tachianime-jvm-%ld-%u.jar", tmp, (long)getpid(), ++counter);
        const uint8_t **images = (const uint8_t **)calloc((size_t)vm->dex_count, sizeof(uint8_t *));
        size_t *sizes = (size_t *)calloc((size_t)vm->dex_count, sizeof(size_t));
        if (!images || !sizes) {
            free(images);
            free(sizes);
            free(runtime_dir);
            set_err(err, err_len, "Memoire insuffisante.");
            vm->preparing = 0;
            return DV_ERR_OUT_OF_MEMORY;
        }
        for (int i = 0; i < vm->dex_count; i++) {
            images[i] = vm->dexes[i]->data;
            sizes[i] = vm->dexes[i]->size;
        }
        char jar_err[512] = {0};
        int rc = dex_to_jar_convert_multi(images, sizes, (size_t)vm->dex_count, path, jar_err,
                                          sizeof(jar_err));
        free(images);
        free(sizes);
        if (rc != 0) {
            free(runtime_dir);
            set_err(err, err_len, "Conversion DEX -> JAR impossible : %s",
                    jar_err[0] ? jar_err : "erreur inconnue");
            vm->preparing = 0;
            return DV_ERR_EXCEPTION;
        }
        temp_jar = dup_cstr(path);
        if (!temp_jar) {
            unlink(path);
            free(runtime_dir);
            set_err(err, err_len, "Memoire insuffisante.");
            vm->preparing = 0;
            return DV_ERR_OUT_OF_MEMORY;
        }
        extra_jar = temp_jar;
    }

    tjvm_vm *jvm = create_jvm(vm, runtime_dir, extra_jar, err, err_len);
    free(runtime_dir);
    if (!jvm) {
        if (temp_jar) {
            unlink(temp_jar);
            free(temp_jar);
        }
        vm->preparing = 0;
        return DV_ERR_EXCEPTION;
    }
    vm->jvm = jvm;
    vm->temp_jar = temp_jar;

    /* Kotlin extensions need the bundled standard library on the classpath. Fail
     * with an actionable message instead of a later opaque allocation error. */
    if (vm->dex_count > 0 && !tjvm_class_exists_quiet(vm->jvm, "kotlin/jvm/internal/Intrinsics")) {
        set_err(err, err_len,
                "Runtime Kotlin introuvable : kotlin-stdlib manquant dans JvmRuntime (Bundle.main/JvmRuntime).");
        drop_prepared_state(vm);
        return DV_ERR_EXCEPTION;
    }

    stub_plan *plan = NULL;
    char stub_err[512] = {0};
    int plan_rc = native_stubs_build(vm->dexes, vm->dex_count, class_exists_cb, vm, &plan, stub_err,
                                     sizeof(stub_err));
    if (plan_rc != DV_OK || !plan) {
        set_err(err, err_len, "%s", stub_err[0] ? stub_err : "Construction des stubs natifs impossible.");
        drop_prepared_state(vm);
        return DV_ERR_OUT_OF_MEMORY;
    }

    for (size_t i = 0; i < plan->defined_count; i++) ds_add(&vm->known_classes, plan->defined_descriptors[i]);

    /* Register native handlers before any class is defined or loaded. */
    for (stub_native *n = plan->natives; n; n = n->next) {
        if (find_synth(vm, n->class_internal, n->method_name, n->descriptor)) continue;
        char reg_err[512] = {0};
        int rc = tjvm_register_native(vm->jvm, n->class_internal, n->method_name, n->descriptor,
                                      jvm_native_callback, vm, reg_err, sizeof(reg_err));
        if (rc != TJVM_OK) {
            set_err(err, err_len, "Enregistrement natif impossible (%s.%s%s) : %s", n->class_internal,
                    n->method_name, n->descriptor, reg_err[0] ? reg_err : "erreur");
            stub_plan_free(plan);
            drop_prepared_state(vm);
            return DV_ERR_EXCEPTION;
        }
        synth_native *node = (synth_native *)calloc(1, sizeof(synth_native));
        if (!node) {
            stub_plan_free(plan);
            drop_prepared_state(vm);
            set_err(err, err_len, "Memoire insuffisante.");
            return DV_ERR_OUT_OF_MEMORY;
        }
        node->class_internal = dup_cstr(n->class_internal);
        node->method_name = dup_cstr(n->method_name);
        node->descriptor = dup_cstr(n->descriptor);
        node->shim_name = dup_cstr(n->shim_name);
        node->shim_sig = dup_cstr(n->shim_sig);
        node->kind = n->kind;
        if (!node->class_internal || !node->method_name || !node->descriptor || !node->shim_name ||
            !node->shim_sig) {
            free_synth_list(node);
            stub_plan_free(plan);
            drop_prepared_state(vm);
            set_err(err, err_len, "Memoire insuffisante.");
            return DV_ERR_OUT_OF_MEMORY;
        }
        node->next = vm->synth;
        vm->synth = node;
    }

    /* Define stub classes. */
    for (size_t i = 0; i < plan->class_count; i++) {
        stub_class *sc = &plan->classes[i];
        char def_err[512] = {0};
        int rc = tjvm_define_class(vm->jvm, sc->internal_name, sc->bytes, sc->size, def_err,
                                   sizeof(def_err));
        if (rc != TJVM_OK) {
            set_err(err, err_len, "Definition de la classe stub %s impossible : %s", sc->internal_name,
                    def_err[0] ? def_err : "erreur");
            stub_plan_free(plan);
            drop_prepared_state(vm);
            return DV_ERR_EXCEPTION;
        }
        ds_add(&vm->known_classes, sc->descriptor);
    }
    stub_plan_free(plan);

    /* Concrete host proxies for runtime interfaces that Swift/C shims expose
     * as host objects (Continuation, collections, iterators...). */
    for (size_t pi = 0; pi < sizeof(host_proxies) / sizeof(host_proxies[0]); pi++) {
        const HostProxyDef *def = &host_proxies[pi];
        char proxy_desc[512];
        snprintf(proxy_desc, sizeof(proxy_desc), "L%s;", def->proxy_internal);
        uint8_t *proxy_bytes = NULL;
        size_t proxy_size = 0;
        stub_native *proxy_natives = NULL;
        int prc = native_stub_make_host_proxy(proxy_desc, def->iface_desc, def->names, def->sigs, def->count,
                                              &proxy_bytes, &proxy_size, &proxy_natives);
        if (prc != DV_OK) {
            set_err(err, err_len, "Construction du proxy %s impossible.", def->iface_desc);
            drop_prepared_state(vm);
            return DV_ERR_OUT_OF_MEMORY;
        }
        int proxy_ok = 1;
        for (stub_native *n = proxy_natives; n && proxy_ok; n = n->next) {
            char reg_err[512] = {0};
            if (tjvm_register_native(vm->jvm, n->class_internal, n->method_name, n->descriptor,
                                     jvm_native_callback, vm, reg_err, sizeof(reg_err)) != TJVM_OK) {
                set_err(err, err_len, "Enregistrement natif proxy impossible : %s", reg_err);
                proxy_ok = 0;
            }
        }
        char def_err[512] = {0};
        if (proxy_ok && tjvm_define_class(vm->jvm, def->proxy_internal, proxy_bytes, proxy_size, def_err,
                                          sizeof(def_err)) != TJVM_OK) {
            set_err(err, err_len, "Definition du proxy %s impossible : %s", def->iface_desc, def_err);
            proxy_ok = 0;
        }
        if (proxy_ok) ds_add(&vm->known_classes, proxy_desc);
        stub_native *n = proxy_natives;
        while (n) {
            stub_native *next = n->next;
            free(n->class_internal);
            free(n->method_name);
            free(n->descriptor);
            free(n->shim_name);
            free(n->shim_sig);
            free(n);
            n = next;
        }
        free(proxy_bytes);
        if (!proxy_ok) {
            drop_prepared_state(vm);
            return DV_ERR_EXCEPTION;
        }
    }

    vm->preparing = 0;
    vm->prepared = 1;
    return DV_OK;
}

/* ------------------------------------------------------------------------- */
/* Method resolution over DEX metadata                                       */
/* ------------------------------------------------------------------------- */

static int sig_same_params(const char *a, const char *b) {
    if (!a || !b) return 0;
    const char *pa = strchr(a, '(');
    const char *pb = strchr(b, '(');
    const char *ra = pa ? strchr(pa, ')') : NULL;
    const char *rb = pb ? strchr(pb, ')') : NULL;
    if (!pa || !pb || !ra || !rb) return 0;
    size_t len = (size_t)(ra - pa + 1);
    return len == (size_t)(rb - pb + 1) && memcmp(pa, pb, len) == 0;
}

static int sig_arity(const char *sig) {
    if (!sig || sig[0] != '(') return -1;
    const char *p = sig + 1;
    int count = 0;
    while (*p && *p != ')') {
        while (*p == '[') p++;
        if (*p == 'L') {
            while (*p && *p != ';') p++;
            if (*p != ';') return -1;
            p++;
        } else if (*p) {
            p++;
        } else {
            return -1;
        }
        count++;
    }
    return *p == ')' ? count : -1;
}

static int signature_return_score(const char *sig) {
    const char *paren = sig ? strchr(sig, ')') : NULL;
    if (!paren || !paren[1]) return -1;
    if (paren[1] == 'V') return 1;
    if (paren[1] == 'L' || paren[1] == '[') return 3;
    return 2;
}

static int method_is_executable(uint32_t flags, uint32_t code_off) {
    return code_off != 0 && !(flags & DV_ACC_NATIVE) && !(flags & DV_ACC_ABSTRACT);
}

static dv_dex *find_dex_class(dv_vm *vm, const char *desc, int *out_index) {
    for (int i = 0; i < vm->dex_count; i++) {
        int idx = dex_find_class_index(vm->dexes[i], desc);
        if (idx >= 0) {
            if (out_index) *out_index = idx;
            return vm->dexes[i];
        }
    }
    return NULL;
}

typedef struct {
    int found;      /* 1 = DEX executable method, 2 = native handler */
    dv_dex *dex;
    char declaring[512];
    char actual_sig[512];
    char native_desc[512];
    uint32_t method_idx;
    uint32_t flags;
    uint32_t code_off;
} ResolvedMethod;

static int dex_lookup_executable(dv_dex *dex, int cidx, const char *name, const char *sig,
                                 char *out_sig, size_t out_sig_len, int *declared_only) {
    uint32_t flags = 0, code = 0, midx = 0;
    if (dex_class_find_declared_method(dex, cidx, name, sig, &flags, &code, &midx)) {
        if (method_is_executable(flags, code)) {
            snprintf(out_sig, out_sig_len, "%s", sig);
            return 1;
        }
        if (declared_only) *declared_only = 1;
    }
    dv_class_data *cd = dex_get_class_data(dex, cidx);
    if (!cd) return 0;
    for (int list = 0; list < 2; list++) {
        dv_encoded_method *methods = list == 0 ? cd->direct_methods : cd->virtual_methods;
        uint32_t count = list == 0 ? cd->direct_count : cd->virtual_count;
        for (uint32_t i = 0; i < count; i++) {
            uint32_t cand_idx = methods[i].method_idx;
            const char *mname = dex_method_name(dex, cand_idx);
            if (!mname || strcmp(mname, name) != 0) continue;
            const char *msig = dex_method_signature(dex, cand_idx);
            if (!msig || strcmp(msig, sig) == 0) continue;
            if (!sig_same_params(msig, sig)) continue;
            if (!method_is_executable(methods[i].access_flags, methods[i].code_off)) continue;
            snprintf(out_sig, out_sig_len, "%s", msig);
            return 1;
        }
    }
    return 0;
}

/* Returns the concrete runtime class descriptor of a receiver object.
 *
 * `entry->descriptor` can be a hint recorded at intern time (for example a
 * base class or interface passed to dv_new_object, or the host proxy
 * interface for native objects). Virtual dispatch must instead start from the
 * most-derived concrete class of the instance, so the actual JVM class name of
 * the object is preferred whenever it is available. */
static const char *runtime_class_desc(dv_vm *vm, jvm_ref *entry, char *buf, size_t buf_len) {
    (void)vm;
    if (!buf || buf_len == 0) return entry ? entry->descriptor : NULL;
    buf[0] = 0;
    if (!entry) return NULL;
    if (entry->obj && !entry->is_array) {
        char internal[512];
        internal[0] = 0;
        if (tjvm_object_class_name(entry->obj, internal, sizeof(internal)) == TJVM_OK && internal[0]) {
            const char *proxy = host_proxy_desc_for_internal(internal);
            if (proxy) {
                snprintf(buf, buf_len, "%s", proxy);
                return buf;
            }
            if (internal[0] == '[') {
                snprintf(buf, buf_len, "%s", internal);
            } else {
                snprintf(buf, buf_len, "L%s;", internal);
            }
            return buf;
        }
    }
    if (entry->descriptor && entry->descriptor[0]) {
        snprintf(buf, buf_len, "%s", entry->descriptor);
        return buf;
    }
    return NULL;
}

static int resolve_method(dv_vm *vm, const char *start_class, const char *name, const char *sig,
                          int dex_only, ResolvedMethod *out) {
    memset(out, 0, sizeof(*out));
    if (!vm || !start_class || !name || !sig) return 0;

    desc_set interfaces = {0}, seen = {0}, iface_seen = {0};
    char native_super[512] = {0}, native_iface[512] = {0};
    char dex_decl[512] = {0}, unreg_super[512] = {0}, unreg_iface[512] = {0};
    char *current = dup_cstr(start_class);
    int result = 0;

    for (int depth = 0; depth < 128 && current; depth++) {
        if (ds_contains(&seen, current)) break;
        ds_add(&seen, current);
        int cidx = -1;
        dv_dex *dex = find_dex_class(vm, current, &cidx);
        if (dex) {
            char actual[512] = {0};
            int declared_only = 0;
            if (dex_lookup_executable(dex, cidx, name, sig, actual, sizeof(actual), &declared_only)) {
                out->found = 1;
                out->dex = dex;
                snprintf(out->declaring, sizeof(out->declaring), "%s", current);
                snprintf(out->actual_sig, sizeof(out->actual_sig), "%s", actual);
                snprintf(out->native_desc, sizeof(out->native_desc), "%s", current);
                result = 1;
                goto done;
            }
            if (declared_only && !dex_decl[0]) snprintf(dex_decl, sizeof(dex_decl), "%s", current);
            int icount = dex_class_interface_count(dex, cidx);
            for (int i = 0; i < icount; i++) {
                const char *iface = dex_class_interface_desc(dex, cidx, i);
                if (iface) ds_add(&interfaces, iface);
            }
            const char *sup = dex_class_super_desc(dex, cidx);
            free(current);
            current = sup ? dup_cstr(sup) : NULL;
            continue;
        }
        if (find_native_entry(vm, current, NULL, NULL)) {
            if (!native_super[0]) snprintf(native_super, sizeof(native_super), "%s", current);
        } else if (!unreg_super[0]) {
            snprintf(unreg_super, sizeof(unreg_super), "%s", current);
        }
        free(current);
        current = NULL;
        break;
    }

    for (size_t head = 0; head < interfaces.count; head++) {
        const char *iface = interfaces.items[head];
        if (!iface || ds_contains(&iface_seen, iface)) continue;
        ds_add(&iface_seen, iface);
        int icidx = -1;
        dv_dex *idex = find_dex_class(vm, iface, &icidx);
        if (idex) {
            char actual[512] = {0};
            int declared_only = 0;
            if (dex_lookup_executable(idex, icidx, name, sig, actual, sizeof(actual), &declared_only)) {
                out->found = 1;
                out->dex = idex;
                snprintf(out->declaring, sizeof(out->declaring), "%s", iface);
                snprintf(out->actual_sig, sizeof(out->actual_sig), "%s", actual);
                snprintf(out->native_desc, sizeof(out->native_desc), "%s", iface);
                result = 1;
                goto done;
            }
            if (declared_only && !dex_decl[0]) snprintf(dex_decl, sizeof(dex_decl), "%s", iface);
            int supers = dex_class_interface_count(idex, icidx);
            for (int j = 0; j < supers; j++) {
                const char *super_iface = dex_class_interface_desc(idex, icidx, j);
                if (super_iface) ds_add(&interfaces, super_iface);
            }
            continue;
        }
        if (find_native_entry(vm, iface, NULL, NULL)) {
            if (!native_iface[0]) snprintf(native_iface, sizeof(native_iface), "%s", iface);
        } else if (!unreg_iface[0]) {
            snprintf(unreg_iface, sizeof(unreg_iface), "%s", iface);
        }
    }

    if (!dex_only) {
        const char *chosen = NULL;
        if (native_iface[0]) chosen = native_iface;
        else if (native_super[0]) chosen = native_super;
        else if (dex_decl[0]) chosen = dex_decl;
        else if (unreg_iface[0]) chosen = unreg_iface;
        else if (unreg_super[0]) chosen = unreg_super;
        if (chosen && (native_iface[0] || native_super[0] || dex_decl[0] || vm->default_handler)) {
            out->found = 2;
            snprintf(out->native_desc, sizeof(out->native_desc), "%s", chosen);
            snprintf(out->declaring, sizeof(out->declaring), "%s", chosen);
            snprintf(out->actual_sig, sizeof(out->actual_sig), "%s", sig);
            result = 2;
        }
    }

done:
    free(current);
    ds_free(&interfaces);
    ds_free(&seen);
    ds_free(&iface_seen);
    return result;
}

static int dispatch_resolved(dv_vm *vm, ResolvedMethod *rm, const char *name, const char *sig,
                             uint32_t receiver, const dv_value *args, int argc, dv_value *out,
                             char *err, size_t err_len) {
    dv_value local;
    memset(&local, 0, sizeof(local));
    local.kind = DV_KIND_VOID;
    dv_value *target = out ? out : &local;
    memset(target, 0, sizeof(*target));
    target->kind = DV_KIND_VOID;

    if (rm->found == 1) {
        char class_internal[512];
        internal_of_desc(rm->declaring, class_internal, sizeof(class_internal));
        tjvm_value *targs = NULL;
        if (argc > 0) {
            targs = (tjvm_value *)calloc((size_t)argc, sizeof(tjvm_value));
            if (!targs) {
                set_err(err, err_len, "Memoire insuffisante.");
                return DV_ERR_OUT_OF_MEMORY;
            }
            for (int i = 0; i < argc; i++) dv_value_to_tjvm(vm, &args[i], &targs[i]);
        }
        tjvm_object *recv = receiver ? ref_object(vm, receiver) : NULL;
        if (receiver && !recv) {
            free(targs);
            set_err(err, err_len, "Reference d'objet invalide.");
            return DV_ERR_INVALID_ARGUMENT;
        }
        tjvm_value result;
        memset(&result, 0, sizeof(result));
        char jerr[4096] = {0};
        int rc = tjvm_invoke(vm->jvm, class_internal, name, rm->actual_sig, recv, targs, argc, &result,
                             jerr, sizeof(jerr));
        free(targs);
        if (rc != TJVM_OK) {
            set_err(err, err_len, "%s", jerr[0] ? jerr : "Echec de l'invocation JVM.");
            return DV_ERR_EXCEPTION;
        }
        tjvm_value_to_dv(vm, &result, target, 0);
        return DV_OK;
    }
    if (rm->found == 2) {
        return call_host_handler(vm, rm->native_desc, name, sig, receiver, args, argc, target, err,
                                 err_len);
    }
    set_err(err, err_len, "Methode introuvable : %s->%s%s", rm->declaring[0] ? rm->declaring : "?",
            name ? name : "?", sig ? sig : "");
    return DV_ERR_EXCEPTION;
}

static int public_invoke(dv_vm *vm, const char *start_class, const char *name, const char *sig,
                         uint32_t receiver, const dv_value *args, int argc, dv_value *out, char *err,
                         size_t err_len) {
    if (err && err_len) err[0] = 0;
    if (!vm || !start_class || !name || !sig || argc < 0) return DV_ERR_INVALID_ARGUMENT;
    if (argc > 0 && !args) return DV_ERR_INVALID_ARGUMENT;
    if (receiver != 0 && !ref_lookup(vm, receiver)) {
        set_err(err, err_len, "Reference d'objet invalide.");
        return DV_ERR_INVALID_ARGUMENT;
    }
    int rc = ensure_prepared(vm, err, err_len);
    if (rc != DV_OK) return rc;
    clear_exception_state(vm);

    /* Resolve from the most-derived concrete runtime class of the instance, not
     * from a descriptor hint that may name a base class or interface. */
    char runtime_buf[512];
    const char *effective_start = start_class;
    if (receiver != 0) {
        jvm_ref *recv_entry = ref_lookup(vm, receiver);
        const char *rt = runtime_class_desc(vm, recv_entry, runtime_buf, sizeof(runtime_buf));
        if (rt && rt[0]) effective_start = rt;
    }
    ResolvedMethod rm;
    resolve_method(vm, effective_start, name, sig, 0, &rm);

    /* Bytecode priority: an executable DEX/JAR method on the receiver's
     * concrete class or its DEX superclasses/interfaces always wins over a
     * native default handler registered for the base source class. */
    if (rm.found != 1 && receiver != 0) {
        ResolvedMethod dex_rm;
        resolve_method(vm, effective_start, name, sig, 1, &dex_rm);
        if (dex_rm.found == 1) rm = dex_rm;
    }

    rc = dispatch_resolved(vm, &rm, name, sig, receiver, args, argc, out, err, err_len);
    if (rc != DV_OK) clear_exception_state(vm);
    return rc;
}

/* ------------------------------------------------------------------------- */
/* Public VM API                                                             */
/* ------------------------------------------------------------------------- */

DV_API int dv_vm_create(const dv_vm_config *config, dv_vm **out_vm, char *err, size_t err_len) {
    if (err && err_len) err[0] = 0;
    if (out_vm) *out_vm = NULL;
    if (!out_vm) return DV_ERR_INVALID_ARGUMENT;
    dv_vm *vm = (dv_vm *)calloc(1, sizeof(dv_vm));
    if (!vm) return DV_ERR_OUT_OF_MEMORY;
    if (config) {
        vm->default_handler = config->handler;
        vm->default_ctx = config->ctx;
    }
    *out_vm = vm;
    return DV_OK;
}

DV_API void dv_vm_destroy(dv_vm *vm) {
    if (!vm) return;
    if (vm->jvm) tjvm_vm_destroy(vm->jvm);
    free_synth_list(vm->synth);
    for (uint32_t i = 1; i <= vm->ref_count; i++) {
        jvm_ref *entry = &vm->refs[i];
        free(entry->descriptor);
        free(entry->cached_utf8);
        free(entry->byte_cache);
        dyn_field *f = entry->dyn_fields;
        while (f) {
            dyn_field *next = f->next;
            free(f->name);
            free(f);
            f = next;
        }
    }
    free(vm->refs);
    for (int i = 0; i < vm->native_count; i++) free(vm->natives[i].desc);
    free(vm->natives);
    free(vm->dexes);
    free(vm->runtime_dir);
    free(vm->cached_jar);
    if (vm->temp_jar) {
        unlink(vm->temp_jar);
        free(vm->temp_jar);
    }
    ds_free(&vm->known_classes);
    clear_exception_state(vm);
    free(vm);
}

DV_API int dv_vm_add_dex(dv_vm *vm, const dv_dex *dex, char *err, size_t err_len) {
    if (err && err_len) err[0] = 0;
    if (!vm || !dex) return DV_ERR_INVALID_ARGUMENT;
    if (vm->jvm) {
        set_err(err, err_len, "Ajout de DEX impossible apres le demarrage de la JVM.");
        return DV_ERR_INVALID_ARGUMENT;
    }
    if (vm->dex_count == vm->dex_cap) {
        int cap = vm->dex_cap ? vm->dex_cap * 2 : 4;
        dv_dex **grown = (dv_dex **)realloc(vm->dexes, (size_t)cap * sizeof(dv_dex *));
        if (!grown) return DV_ERR_OUT_OF_MEMORY;
        vm->dexes = grown;
        vm->dex_cap = cap;
    }
    vm->dexes[vm->dex_count++] = (dv_dex *)dex;
    return DV_OK;
}

DV_API int dv_vm_register_native_class(dv_vm *vm, const char *class_desc, dv_native_handler handler,
                                       void *ctx) {
    if (!vm || !class_desc || !handler) return DV_ERR_INVALID_ARGUMENT;
    for (int i = 0; i < vm->native_count; i++) {
        if (strcmp(vm->natives[i].desc, class_desc) == 0) {
            vm->natives[i].handler = handler;
            vm->natives[i].ctx = ctx;
            return DV_OK;
        }
    }
    if (vm->native_count == vm->native_cap) {
        int cap = vm->native_cap ? vm->native_cap * 2 : 16;
        native_class_entry *grown =
            (native_class_entry *)realloc(vm->natives, (size_t)cap * sizeof(native_class_entry));
        if (!grown) return DV_ERR_OUT_OF_MEMORY;
        vm->natives = grown;
        vm->native_cap = cap;
    }
    char *desc = dup_cstr(class_desc);
    if (!desc) return DV_ERR_OUT_OF_MEMORY;
    vm->natives[vm->native_count].desc = desc;
    vm->natives[vm->native_count].handler = handler;
    vm->natives[vm->native_count].ctx = ctx;
    vm->native_count++;
    return DV_OK;
}

DV_API void dv_vm_set_default_handler(dv_vm *vm, dv_native_handler handler, void *ctx) {
    if (!vm) return;
    vm->default_handler = handler;
    vm->default_ctx = ctx;
}

DV_API int dv_vm_set_runtime_dir(dv_vm *vm, const char *directory) {
    if (!vm || !directory) return DV_ERR_INVALID_ARGUMENT;
    if (vm->jvm) return DV_ERR_INVALID_ARGUMENT;
    char *copy = dup_cstr(directory);
    if (!copy) return DV_ERR_OUT_OF_MEMORY;
    free(vm->runtime_dir);
    vm->runtime_dir = copy;
    return DV_OK;
}

DV_API void dv_vm_set_cached_jar(dv_vm *vm, const char *jar_path) {
    if (!vm || vm->jvm) return;
    char *copy = jar_path ? dup_cstr(jar_path) : NULL;
    if (jar_path && !copy) return;
    free(vm->cached_jar);
    vm->cached_jar = copy;
}

DV_API int dv_dex_to_jar_cache(const uint8_t *const *dex_images, const size_t *dex_sizes,
                               size_t dex_count, const char *jar_path, char *err, size_t err_len) {
    if (err && err_len) err[0] = 0;
    return dex_to_jar_convert_multi(dex_images, dex_sizes, dex_count, jar_path, err, err_len);
}

DV_API int dv_vm_invoke_ref(dv_vm *vm, uint32_t receiver, const char *method_name, const char *method_sig,
                            const dv_value *args, int argc, dv_value *out, char *err, size_t err_len) {
    if (err && err_len) err[0] = 0;
    if (!vm || !method_name || !method_sig) return DV_ERR_INVALID_ARGUMENT;
    jvm_ref *entry = ref_lookup(vm, receiver);
    if (!entry) {
        set_err(err, err_len, "Reference d'objet invalide.");
        return DV_ERR_INVALID_ARGUMENT;
    }
    char runtime_buf[512];
    const char *start = runtime_class_desc(vm, entry, runtime_buf, sizeof(runtime_buf));
    if (!start || !start[0]) start = entry->descriptor;
    return public_invoke(vm, start, method_name, method_sig, receiver, args, argc, out, err, err_len);
}

DV_API int dv_vm_invoke(dv_vm *vm, const char *class_desc, const char *method_name, const char *method_sig,
                        uint32_t receiver, const dv_value *args, int argc, dv_value *out, char *err,
                        size_t err_len) {
    if (err && err_len) err[0] = 0;
    if (!vm || !method_name || !method_sig) return DV_ERR_INVALID_ARGUMENT;
    if (receiver != 0) {
        jvm_ref *entry = ref_lookup(vm, receiver);
        if (!entry) {
            set_err(err, err_len, "Reference d'objet invalide.");
            return DV_ERR_INVALID_ARGUMENT;
        }
        char runtime_buf[512];
        const char *start = runtime_class_desc(vm, entry, runtime_buf, sizeof(runtime_buf));
        if (!start || !start[0]) start = entry->descriptor;
        return public_invoke(vm, start, method_name, method_sig, receiver, args, argc, out, err, err_len);
    }
    if (!class_desc) return DV_ERR_INVALID_ARGUMENT;
    return public_invoke(vm, class_desc, method_name, method_sig, 0, args, argc, out, err, err_len);
}

DV_API int dv_vm_static_invoke(dv_vm *vm, const char *class_desc, const char *method_name,
                               const char *method_sig, const dv_value *args, int argc, dv_value *out,
                               char *err, size_t err_len) {
    if (err && err_len) err[0] = 0;
    if (!vm || !class_desc) return DV_ERR_INVALID_ARGUMENT;
    return public_invoke(vm, class_desc, method_name, method_sig, 0, args, argc, out, err, err_len);
}

static int dex_copy_arity_signature(dv_dex *dex, int cidx, const char *name, int argc, char *out_sig,
                                    size_t out_len) {
    dv_class_data *cd = dex_get_class_data(dex, cidx);
    if (!cd) return 0;
    const char *best = NULL;
    int best_score = -1;
    for (int list = 0; list < 2; list++) {
        dv_encoded_method *methods = list == 0 ? cd->direct_methods : cd->virtual_methods;
        uint32_t count = list == 0 ? cd->direct_count : cd->virtual_count;
        for (uint32_t i = 0; i < count; i++) {
            uint32_t midx = methods[i].method_idx;
            const char *mname = dex_method_name(dex, midx);
            if (!mname || strcmp(mname, name) != 0) continue;
            if (methods[i].access_flags & DV_ACC_STATIC) continue;
            if (!method_is_executable(methods[i].access_flags, methods[i].code_off)) continue;
            const char *msig = dex_method_signature(dex, midx);
            if (!msig || sig_arity(msig) != argc) continue;
            int score = signature_return_score(msig);
            if (score > best_score) {
                best = msig;
                best_score = score;
            }
        }
    }
    if (!best) return 0;
    size_t len = strlen(best);
    if (len + 1 > out_len) return -1;
    memcpy(out_sig, best, len + 1);
    return 1;
}

DV_API int dv_vm_resolve_signature(dv_vm *vm, uint32_t receiver, const char *method_name, int argc,
                                   char *out_sig, size_t out_len) {
    if (!vm || !method_name || argc < 0 || !out_sig || out_len == 0) return DV_ERR_INVALID_ARGUMENT;
    out_sig[0] = 0;
    jvm_ref *entry = ref_lookup(vm, receiver);
    if (!entry) return DV_ERR_INVALID_ARGUMENT;
    char runtime_buf[512];
    const char *start = runtime_class_desc(vm, entry, runtime_buf, sizeof(runtime_buf));
    if (!start || !start[0]) start = entry->descriptor;
    if (!start || !start[0]) return DV_ERR_INVALID_ARGUMENT;
    desc_set interfaces = {0}, seen = {0}, iface_seen = {0};
    char *current = dup_cstr(start);
    int rc = DV_ERR_NOT_FOUND;

    for (int depth = 0; depth < 128 && current; depth++) {
        if (ds_contains(&seen, current)) break;
        ds_add(&seen, current);
        int cidx = -1;
        dv_dex *dex = find_dex_class(vm, current, &cidx);
        if (!dex) break;
        int copied = dex_copy_arity_signature(dex, cidx, method_name, argc, out_sig, out_len);
        if (copied < 0) {
            rc = DV_ERR_INVALID_ARGUMENT;
            goto finish;
        }
        if (copied > 0) {
            rc = DV_OK;
            goto finish;
        }
        int icount = dex_class_interface_count(dex, cidx);
        for (int i = 0; i < icount; i++) {
            const char *iface = dex_class_interface_desc(dex, cidx, i);
            if (iface) ds_add(&interfaces, iface);
        }
        const char *sup = dex_class_super_desc(dex, cidx);
        free(current);
        current = sup ? dup_cstr(sup) : NULL;
    }

    for (size_t head = 0; head < interfaces.count; head++) {
        const char *iface = interfaces.items[head];
        if (!iface || ds_contains(&iface_seen, iface)) continue;
        ds_add(&iface_seen, iface);
        int icidx = -1;
        dv_dex *idex = find_dex_class(vm, iface, &icidx);
        if (!idex) continue;
        int copied = dex_copy_arity_signature(idex, icidx, method_name, argc, out_sig, out_len);
        if (copied < 0) {
            rc = DV_ERR_INVALID_ARGUMENT;
            goto finish;
        }
        if (copied > 0) {
            rc = DV_OK;
            goto finish;
        }
        int supers = dex_class_interface_count(idex, icidx);
        for (int j = 0; j < supers; j++) {
            const char *super_iface = dex_class_interface_desc(idex, icidx, j);
            if (super_iface) ds_add(&interfaces, super_iface);
        }
    }

finish:
    free(current);
    ds_free(&interfaces);
    ds_free(&seen);
    ds_free(&iface_seen);
    return rc;
}

DV_API void dv_vm_raise_message(dv_vm *vm, const char *message) {
    if (!vm) return;
    free(vm->exception_message);
    vm->exception_message = dup_cstr(message ? message : "Erreur native inconnue.");
    vm->has_exception = 1;
}

DV_API int dv_vm_new_instance(dv_vm *vm, const char *class_desc, uint32_t *out_ref, char *err,
                              size_t err_len) {
    if (err && err_len) err[0] = 0;
    if (out_ref) *out_ref = 0;
    if (!vm || !class_desc || !out_ref) return DV_ERR_INVALID_ARGUMENT;
    uint32_t ref = 0;
    int alloc_rc = dv_vm_new_object_checked(vm, class_desc, &ref, err, err_len);
    if (alloc_rc != DV_OK || ref == 0) {
        if (!err || !err[0]) set_err(err, err_len, "Allocation impossible : %s", class_desc);
        return DV_ERR_EXCEPTION;
    }
    int cidx = -1;
    dv_dex *dex = find_dex_class(vm, class_desc, &cidx);
    if (dex) {
        uint32_t flags = 0, code = 0, midx = 0;
        if (dex_class_find_declared_method(dex, cidx, "<init>", "()V", &flags, &code, &midx)) {
            dv_value out;
            int rc = public_invoke(vm, class_desc, "<init>", "()V", ref, NULL, 0, &out, err, err_len);
            if (rc != DV_OK) return rc;
        }
    } else if (find_native_entry(vm, class_desc, NULL, NULL)) {
        dv_value out;
        int rc = public_invoke(vm, class_desc, "<init>", "()V", ref, NULL, 0, &out, err, err_len);
        if (rc != DV_OK) return rc;
    }
    *out_ref = ref;
    return DV_OK;
}

/* ------------------------------------------------------------------------- */
/* Heap helpers                                                              */
/* ------------------------------------------------------------------------- */

DV_API uint32_t dv_new_string(dv_vm *vm, const char *utf8) {
    if (!vm || !utf8) return 0;
    char err[256];
    if (ensure_prepared(vm, err, sizeof(err)) != DV_OK) return 0;
    tjvm_object *obj = tjvm_new_string(vm->jvm, utf8);
    if (!obj) return 0;
    uint32_t ref = ref_intern(vm, obj, "Ljava/lang/String;", 0);
    if (ref) vm->refs[ref].is_string = 1;
    return ref;
}

DV_API const char *dv_string_cstr(dv_vm *vm, uint32_t ref) {
    jvm_ref *entry = ref_lookup(vm, ref);
    if (!entry || !entry->is_string || !vm->jvm) return NULL;
    if (entry->cached_utf8) return entry->cached_utf8;
    size_t out_len = 0;
    if (tjvm_string_utf8(vm->jvm, entry->obj, NULL, 0, &out_len) != TJVM_OK) return NULL;
    char *buf = (char *)calloc(out_len + 1, 1);
    if (!buf) return NULL;
    if (tjvm_string_utf8(vm->jvm, entry->obj, buf, out_len + 1, &out_len) != TJVM_OK) {
        free(buf);
        return NULL;
    }
    entry->cached_utf8 = buf;
    return buf;
}

DV_API int dv_ref_is_string(dv_vm *vm, uint32_t ref) {
    jvm_ref *entry = ref_lookup(vm, ref);
    return entry && entry->is_string;
}

DV_API int dv_ref_is_array(dv_vm *vm, uint32_t ref) {
    jvm_ref *entry = ref_lookup(vm, ref);
    return entry && entry->is_array;
}

DV_API int dv_ref_is_valid(dv_vm *vm, uint32_t ref) { return ref_lookup(vm, ref) != NULL; }

DV_API const char *dv_ref_class(dv_vm *vm, uint32_t ref) {
    jvm_ref *entry = ref_lookup(vm, ref);
    return entry ? entry->descriptor : NULL;
}

/* Allocates an instance and reports the real cause of a failure (missing runtime,
 * DEX class absent from the translated JAR, Java exception during <clinit>, ...). */
static uint32_t dv_new_object_ex(dv_vm *vm, const char *class_desc, char *err, size_t err_len) {
    if (err && err_len) err[0] = 0;
    if (!vm || !class_desc) {
        set_err(err, err_len, "Classe invalide.");
        return 0;
    }
    if (ensure_prepared(vm, err, err_len) != DV_OK) {
        if (!err || !err[0]) set_err(err, err_len, "Initialisation du moteur JVM impossible.");
        return 0;
    }
    char internal[512];
    const char *host_proxy = host_proxy_internal_for_desc(class_desc);
    if (host_proxy) snprintf(internal, sizeof(internal), "%s", host_proxy);
    else internal_of_desc(class_desc, internal, sizeof(internal));
    if (!tjvm_class_exists_quiet(vm->jvm, internal)) {
        if (ds_contains(&vm->known_classes, class_desc)) {
            set_err(err, err_len,
                    "Classe declaree dans le DEX mais absente du JAR traduit : %s (multi-DEX incomplet ou JAR corrompu).",
                    class_desc);
            return 0;
        }
        uint8_t *bytes = NULL;
        size_t size = 0;
        if (native_stub_make_empty(class_desc, &bytes, &size) != DV_OK) {
            set_err(err, err_len, "Generation de la classe hote impossible : %s", class_desc);
            return 0;
        }
        char derr[512] = {0};
        int rc = tjvm_define_class(vm->jvm, internal, bytes, size, derr, sizeof(derr));
        free(bytes);
        if (rc != TJVM_OK) {
            set_err(err, err_len, "Definition de la classe hote impossible (%s) : %s", class_desc,
                    derr[0] ? derr : "erreur");
            return 0;
        }
        ds_add(&vm->known_classes, class_desc);
    }
    char jerr[4096] = {0};
    tjvm_object *obj = tjvm_new_object(vm->jvm, internal, jerr, sizeof(jerr));
    if (!obj) {
        if (jerr[0]) {
            set_err(err, err_len, "Instanciation de %s impossible : %s", class_desc, jerr);
        } else {
            set_err(err, err_len,
                    "Instanciation de %s impossible : allocation ou initialisation refusee par bjvm.",
                    class_desc);
        }
        return 0;
    }
    uint32_t ref = ref_intern(vm, obj, class_desc, 0);
    if (!ref) {
        set_err(err, err_len, "Reference JVM introuvable pour %s.", class_desc);
        return 0;
    }
    vm->refs[ref].is_native = 1;
    return ref;
}

DV_API int dv_vm_new_object_checked(dv_vm *vm, const char *class_desc, uint32_t *out_ref, char *err,
                                    size_t err_len) {
    if (err && err_len) err[0] = 0;
    if (out_ref) *out_ref = 0;
    if (!vm || !class_desc || !out_ref) return DV_ERR_INVALID_ARGUMENT;
    uint32_t ref = dv_new_object_ex(vm, class_desc, err, err_len);
    if (ref == 0) {
        if (!err || !err[0]) set_err(err, err_len, "Allocation impossible : %s", class_desc);
        return DV_ERR_EXCEPTION;
    }
    *out_ref = ref;
    return DV_OK;
}

DV_API uint32_t dv_new_object(dv_vm *vm, const char *class_desc) {
    return dv_new_object_ex(vm, class_desc, NULL, 0);
}

static char array_element_letter(int32_t kind) {
    switch (kind) {
    case DV_KIND_INT: return 'I';
    case DV_KIND_LONG: return 'J';
    case DV_KIND_FLOAT: return 'F';
    case DV_KIND_DOUBLE: return 'D';
    case DV_KIND_BOOLEAN: return 'Z';
    case DV_KIND_BYTE: return 'B';
    case DV_KIND_CHAR: return 'C';
    case DV_KIND_SHORT: return 'S';
    default: return 0;
    }
}

DV_API uint32_t dv_new_array(dv_vm *vm, int32_t element_kind, uint32_t length) {
    if (!vm) return 0;
    char err[512];
    if (ensure_prepared(vm, err, sizeof(err)) != DV_OK) return 0;
    if (length > 0x7FFFFFFFu) return 0;
    char element_class[64];
    const char *element_class_ptr = NULL;
    if (element_kind == DV_KIND_OBJECT) {
        element_class_ptr = NULL; /* java/lang/Object[] */
    }
    char derr[512] = {0};
    tjvm_object *array = tjvm_new_array(vm->jvm, element_kind, element_class_ptr, (int32_t)length, derr,
                                        sizeof(derr));
    if (!array) return 0;
    char desc[64];
    char letter = array_element_letter(element_kind);
    if (letter) snprintf(desc, sizeof(desc), "[%c", letter);
    else snprintf(desc, sizeof(desc), "[Ljava/lang/Object;");
    (void)element_class;
    uint32_t ref = ref_intern(vm, array, desc, 0);
    if (ref) vm->refs[ref].is_array = 1;
    return ref;
}

DV_API int32_t dv_array_length(dv_vm *vm, uint32_t ref) {
    jvm_ref *entry = ref_lookup(vm, ref);
    if (!entry || !entry->is_array) return 0;
    return tjvm_array_length(entry->obj);
}

DV_API int dv_array_get(dv_vm *vm, uint32_t ref, int32_t index, dv_value *out) {
    if (!out) return DV_ERR_INVALID_ARGUMENT;
    memset(out, 0, sizeof(*out));
    out->kind = DV_KIND_VOID;
    jvm_ref *entry = ref_lookup(vm, ref);
    if (!entry || !entry->is_array || index < 0) return DV_ERR_INVALID_ARGUMENT;
    tjvm_value tv;
    memset(&tv, 0, sizeof(tv));
    if (tjvm_array_get(vm->jvm, entry->obj, index, &tv) != TJVM_OK) return DV_ERR_INVALID_ARGUMENT;
    tjvm_value_to_dv(vm, &tv, out, 0);
    return DV_OK;
}

DV_API int dv_array_set(dv_vm *vm, uint32_t ref, int32_t index, dv_value value) {
    jvm_ref *entry = ref_lookup(vm, ref);
    if (!entry || !entry->is_array || index < 0) return DV_ERR_INVALID_ARGUMENT;
    tjvm_value tv;
    dv_value_to_tjvm(vm, &value, &tv);
    return tjvm_array_set(vm->jvm, entry->obj, index, tv) == TJVM_OK ? DV_OK : DV_ERR_INVALID_ARGUMENT;
}

DV_API int dv_array_get_int(dv_vm *vm, uint32_t ref, int32_t index, int32_t *out) {
    if (!out) return DV_ERR_INVALID_ARGUMENT;
    dv_value value;
    if (dv_array_get(vm, ref, index, &value) != DV_OK) return DV_ERR_INVALID_ARGUMENT;
    switch (value.kind) {
    case DV_KIND_FLOAT: {
        int32_t bits = 0;
        memcpy(&bits, &value.f, 4);
        *out = bits;
        break;
    }
    case DV_KIND_LONG:
        *out = (int32_t)value.j;
        break;
    case DV_KIND_OBJECT:
        *out = (int32_t)value.ref;
        break;
    case DV_KIND_BOOLEAN:
        *out = value.i != 0 ? 1 : 0;
        break;
    default:
        *out = value.i;
        break;
    }
    return DV_OK;
}

DV_API int dv_array_set_int(dv_vm *vm, uint32_t ref, int32_t index, int32_t value) {
    dv_value v;
    memset(&v, 0, sizeof(v));
    v.kind = DV_KIND_INT;
    v.i = value;
    v.j = value;
    return dv_array_set(vm, ref, index, v);
}

DV_API const uint8_t *dv_array_byte_data(dv_vm *vm, uint32_t ref, uint32_t *out_len) {
    jvm_ref *entry = ref_lookup(vm, ref);
    if (!entry || !entry->is_array) return NULL;
    int32_t len = tjvm_array_length(entry->obj);
    if (len < 0) return NULL;
    if (out_len) *out_len = (uint32_t)len;
    if (!entry->byte_cache) {
        entry->byte_cache = (uint8_t *)calloc((size_t)(len > 0 ? len : 1), 1);
        if (!entry->byte_cache) return NULL;
        for (int32_t i = 0; i < len; i++) {
            tjvm_value tv;
            memset(&tv, 0, sizeof(tv));
            if (tjvm_array_get(vm->jvm, entry->obj, i, &tv) == TJVM_OK) {
                entry->byte_cache[i] = (uint8_t)(tv.kind == TJVM_KIND_LONG ? (uint8_t)tv.j : (uint8_t)tv.i);
            }
        }
    }
    return entry->byte_cache;
}

DV_API int dv_array_set_byte(dv_vm *vm, uint32_t ref, int32_t index, uint8_t value) {
    dv_value v;
    memset(&v, 0, sizeof(v));
    v.kind = DV_KIND_BYTE;
    v.i = (int8_t)value;
    v.j = v.i;
    int rc = dv_array_set(vm, ref, index, v);
    if (rc == DV_OK) {
        jvm_ref *entry = ref_lookup(vm, ref);
        if (entry && entry->byte_cache && index >= 0) entry->byte_cache[index] = value;
    }
    return rc;
}

/* ------------------------------------------------------------------------- */
/* Dynamic fields                                                            */
/* ------------------------------------------------------------------------- */

static int dyn_field_get(jvm_ref *entry, const char *name, dv_value *out) {
    for (dyn_field *f = entry->dyn_fields; f; f = f->next) {
        if (strcmp(f->name, name) == 0) {
            if (out) *out = f->value;
            return 1;
        }
    }
    return 0;
}

static int dyn_field_set(jvm_ref *entry, const char *name, dv_value value) {
    for (dyn_field *f = entry->dyn_fields; f; f = f->next) {
        if (strcmp(f->name, name) == 0) {
            f->value = value;
            return DV_OK;
        }
    }
    dyn_field *f = (dyn_field *)calloc(1, sizeof(dyn_field));
    if (!f) return DV_ERR_OUT_OF_MEMORY;
    f->name = dup_cstr(name);
    if (!f->name) {
        free(f);
        return DV_ERR_OUT_OF_MEMORY;
    }
    f->value = value;
    f->next = entry->dyn_fields;
    entry->dyn_fields = f;
    return DV_OK;
}

DV_API int dv_field_get(dv_vm *vm, uint32_t ref, const char *field, dv_value *out) {
    if (!out) return DV_ERR_INVALID_ARGUMENT;
    memset(out, 0, sizeof(*out));
    out->kind = DV_KIND_VOID;
    jvm_ref *entry = ref_lookup(vm, ref);
    if (!entry || !field || !vm->jvm) return DV_ERR_INVALID_ARGUMENT;
    tjvm_value tv;
    memset(&tv, 0, sizeof(tv));
    if (tjvm_field_get_by_name(vm->jvm, entry->obj, field, &tv) == TJVM_OK) {
        tjvm_value_to_dv(vm, &tv, out, 0);
        return DV_OK;
    }
    if (dyn_field_get(entry, field, out)) return DV_OK;
    out->kind = DV_KIND_VOID;
    return DV_OK;
}

DV_API int dv_field_set(dv_vm *vm, uint32_t ref, const char *field, dv_value value) {
    jvm_ref *entry = ref_lookup(vm, ref);
    if (!entry || !field || !vm->jvm) return DV_ERR_INVALID_ARGUMENT;
    tjvm_value tv;
    dv_value_to_tjvm(vm, &value, &tv);
    if (tjvm_field_set_by_name(vm->jvm, entry->obj, field, tv) == TJVM_OK) return DV_OK;
    return dyn_field_set(entry, field, value);
}

static int32_t dv_to_int_value(dv_value value) {
    switch (value.kind) {
    case DV_KIND_FLOAT: {
        int32_t bits = 0;
        memcpy(&bits, &value.f, 4);
        return bits;
    }
    case DV_KIND_LONG:
        return (int32_t)value.j;
    case DV_KIND_OBJECT:
        return (int32_t)value.ref;
    case DV_KIND_BOOLEAN:
        return value.i != 0 ? 1 : 0;
    default:
        return value.i;
    }
}

static int64_t dv_to_long_value(dv_value value) {
    switch (value.kind) {
    case DV_KIND_LONG:
        return value.j;
    case DV_KIND_DOUBLE: {
        int64_t bits = 0;
        memcpy(&bits, &value.d, 8);
        return bits;
    }
    case DV_KIND_OBJECT:
        return (int64_t)value.ref;
    default:
        return (int64_t)dv_to_int_value(value);
    }
}

DV_API const char *dv_field_get_string(dv_vm *vm, uint32_t ref, const char *field) {
    dv_value value;
    if (!field || dv_field_get(vm, ref, field, &value) != DV_OK) return NULL;
    if (value.kind != DV_KIND_OBJECT || value.ref == 0) return NULL;
    return dv_string_cstr(vm, value.ref);
}

DV_API int dv_field_set_string(dv_vm *vm, uint32_t ref, const char *field, const char *value) {
    if (!vm || !ref_lookup(vm, ref) || !field) return DV_ERR_INVALID_ARGUMENT;
    dv_value v;
    memset(&v, 0, sizeof(v));
    v.kind = DV_KIND_OBJECT;
    if (value) {
        v.ref = dv_new_string(vm, value);
        if (v.ref == 0) return DV_ERR_OUT_OF_MEMORY;
    }
    return dv_field_set(vm, ref, field, v);
}

DV_API int dv_field_get_int(dv_vm *vm, uint32_t ref, const char *field, int32_t *out) {
    if (!out) return DV_ERR_INVALID_ARGUMENT;
    dv_value value;
    if (dv_field_get(vm, ref, field, &value) != DV_OK) return DV_ERR_INVALID_ARGUMENT;
    *out = dv_to_int_value(value);
    return DV_OK;
}

DV_API int dv_field_set_int(dv_vm *vm, uint32_t ref, const char *field, int32_t value) {
    dv_value v;
    memset(&v, 0, sizeof(v));
    v.kind = DV_KIND_INT;
    v.i = value;
    v.j = value;
    return dv_field_set(vm, ref, field, v);
}

DV_API int dv_field_get_long(dv_vm *vm, uint32_t ref, const char *field, int64_t *out) {
    if (!out) return DV_ERR_INVALID_ARGUMENT;
    dv_value value;
    if (dv_field_get(vm, ref, field, &value) != DV_OK) return DV_ERR_INVALID_ARGUMENT;
    *out = dv_to_long_value(value);
    return DV_OK;
}

DV_API int dv_field_set_long(dv_vm *vm, uint32_t ref, const char *field, int64_t value) {
    dv_value v;
    memset(&v, 0, sizeof(v));
    v.kind = DV_KIND_LONG;
    v.j = value;
    return dv_field_set(vm, ref, field, v);
}

DV_API int dv_field_get_float(dv_vm *vm, uint32_t ref, const char *field, float *out) {
    if (!out) return DV_ERR_INVALID_ARGUMENT;
    dv_value value;
    if (dv_field_get(vm, ref, field, &value) != DV_OK) return DV_ERR_INVALID_ARGUMENT;
    if (value.kind == DV_KIND_FLOAT) *out = value.f;
    else {
        uint32_t bits = (uint32_t)dv_to_int_value(value);
        memcpy(out, &bits, 4);
    }
    return DV_OK;
}

DV_API int dv_field_set_float(dv_vm *vm, uint32_t ref, const char *field, float value) {
    dv_value v;
    memset(&v, 0, sizeof(v));
    v.kind = DV_KIND_FLOAT;
    v.f = value;
    return dv_field_set(vm, ref, field, v);
}

DV_API int dv_field_get_double(dv_vm *vm, uint32_t ref, const char *field, double *out) {
    if (!out) return DV_ERR_INVALID_ARGUMENT;
    dv_value value;
    if (dv_field_get(vm, ref, field, &value) != DV_OK) return DV_ERR_INVALID_ARGUMENT;
    if (value.kind == DV_KIND_DOUBLE) *out = value.d;
    else {
        int64_t bits = dv_to_long_value(value);
        memcpy(out, &bits, 8);
    }
    return DV_OK;
}

DV_API int dv_field_set_double(dv_vm *vm, uint32_t ref, const char *field, double value) {
    dv_value v;
    memset(&v, 0, sizeof(v));
    v.kind = DV_KIND_DOUBLE;
    v.d = value;
    return dv_field_set(vm, ref, field, v);
}

DV_API int dv_field_get_ref(dv_vm *vm, uint32_t ref, const char *field, uint32_t *out) {
    if (!out) return DV_ERR_INVALID_ARGUMENT;
    dv_value value;
    if (dv_field_get(vm, ref, field, &value) != DV_OK) return DV_ERR_INVALID_ARGUMENT;
    *out = value.kind == DV_KIND_OBJECT ? value.ref : 0;
    return DV_OK;
}

DV_API int dv_field_set_ref(dv_vm *vm, uint32_t ref, const char *field, uint32_t value) {
    dv_value v;
    memset(&v, 0, sizeof(v));
    v.kind = DV_KIND_OBJECT;
    v.ref = value;
    return dv_field_set(vm, ref, field, v);
}
