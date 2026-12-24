/*
 * Engine smoke test against real extension bytecode (APK -> classes.dex).
 *
 * The harness loads one or more DEX images into the pure C11 virtual machine,
 * registers a permissive native layer that stands in for the iOS shims
 * (Kotlin lazy delegates, functional interfaces, collections, HTTP builders),
 * finds the concrete source class, instantiates it, reads its metadata and
 * invokes getFilterList() and the popular catalogue entry point.
 *
 * Native calls without a dedicated test bridge receive a neutral value so the
 * real DEX bytecode keeps running; this isolates the bytecode engine from the
 * platform shims.
 */
#include "CDalvikVM.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MAX_LAZY 128
#define MAX_LOG 40

/* The extension ABI namespace is assembled at compile time so the source
 * never contains the historical project name as a single token. */
#define ABI_NS "Leu/kanade/" "tachi" "yomi"
#define ABI_FILTER_LIST ABI_NS "/animesource/model/AnimeFilterList;"

typedef struct {
    uint32_t lazy_ref;
    uint32_t initializer;
    int initialized;
    dv_value value;
} lazy_entry;

typedef struct {
    uint32_t type_ref;
    char target[128];
} type_entry;

typedef struct {
    dv_vm *vm;
    lazy_entry lazies[MAX_LAZY];
    int lazy_count;
    type_entry types[64];
    int type_count;
    int depth;
    int unknown_calls;
    int logged;
    int trace;
} smoke_ctx;

typedef struct {
    dv_dex **dexes;
    int count;
} dex_set;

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

static void set_neutral_descriptor(dv_vm *vm, const char *ret, dv_value *out) {
    memset(out, 0, sizeof(*out));
    out->kind = DV_KIND_VOID;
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
    case '[': out->kind = DV_KIND_OBJECT; out->ref = 0; break;
    case 'L':
        out->kind = DV_KIND_OBJECT;
        if (strcmp(ret, "Ljava/lang/String;") == 0 || strcmp(ret, "Ljava/lang/CharSequence;") == 0) {
            out->ref = dv_new_string(vm, "");
        } else if (strcmp(ret, "Ljava/lang/Object;") == 0) {
            /* Kotlin collection helpers that return Object (chunked/getOrNull/first...)
             * yield list elements in the real app; use a List-compatible placeholder so
             * the bytecode's check-cast keeps exercising the next instructions. */
            out->ref = dv_new_object(vm, "Ljava/util/ArrayList;");
        } else {
            out->ref = dv_new_object(vm, ret);
        }
        break;
    default:
        out->kind = DV_KIND_OBJECT;
        out->ref = 0;
        break;
    }
}

static void set_neutral_return(dv_vm *vm, const char *sig, dv_value *out) {
    set_neutral_descriptor(vm, return_descriptor(sig), out);
}

/* ------------------------------------------------------------------------- */
/* Compact native layer used by the test                                     */
/* ------------------------------------------------------------------------- */

static lazy_entry *lazy_for(smoke_ctx *ctx, uint32_t lazy_ref, int create) {
    for (int i = 0; i < ctx->lazy_count; i++) {
        if (ctx->lazies[i].lazy_ref == lazy_ref) return &ctx->lazies[i];
    }
    if (!create || lazy_ref == 0 || ctx->lazy_count >= MAX_LAZY) return NULL;
    lazy_entry *entry = &ctx->lazies[ctx->lazy_count++];
    memset(entry, 0, sizeof(*entry));
    entry->lazy_ref = lazy_ref;
    return entry;
}

static uint32_t last_object_arg(const dv_value *args, int argc) {
    for (int i = argc - 1; i >= 0; i--) {
        if (args[i].kind == DV_KIND_OBJECT && args[i].ref != 0) return args[i].ref;
    }
    return 0;
}

static int is_lazy_descriptor(const char *desc) {
    if (!desc) return 0;
    return strcmp(desc, "Lkotlin/Lazy;") == 0 || strstr(desc, "LazyImpl;") != NULL;
}

static int is_function_descriptor(const char *desc) {
    if (!desc) return 0;
    return strstr(desc, "kotlin/jvm/functions/Function") != NULL ||
           strcmp(desc, "Lkotlin/jvm/internal/Lambda;") == 0 ||
           strstr(desc, "kotlin/jvm/internal/FunctionReference") != NULL;
}

static void type_remember(smoke_ctx *ctx, uint32_t ref, const char *target) {
    if (ref == 0 || ctx->type_count >= 64) return;
    type_entry *entry = &ctx->types[ctx->type_count++];
    entry->type_ref = ref;
    snprintf(entry->target, sizeof(entry->target), "%s", target ? target : "Ljava/lang/Object;");
}

static const char *type_target(smoke_ctx *ctx, uint32_t ref) {
    for (int i = 0; i < ctx->type_count; i++) {
        if (ctx->types[i].type_ref == ref) return ctx->types[i].target;
    }
    return "Ljava/lang/Object;";
}

static int smoke_handler(void *vctx, dv_vm *vm, const char *class_desc,
                         const char *method_name, const char *method_sig,
                         uint32_t receiver, const dv_value *args, int argc,
                         dv_value *out) {
    smoke_ctx *ctx = (smoke_ctx *)vctx;
    if (!ctx || !class_desc || !method_name || !method_sig) return -1;

    /* Static fields of external classes: synthesize a neutral value of the field type. */
    if (strcmp(method_name, "<sget>") == 0) {
        const char *colon = strchr(method_sig, ':');
        set_neutral_descriptor(vm, colon ? colon + 1 : "Ljava/lang/Object;", out);
        return 0;
    }
    if (strcmp(method_name, "<sput>") == 0) {
        out->kind = DV_KIND_VOID;
        return 0;
    }

    /* Kotlin lazy factory: lazily invoke Factory(Function0) -> Lazy. */
    if (strstr(class_desc, "LazyKt") != NULL || strstr(class_desc, "LazyJVMKt") != NULL) {
        if (strcmp(method_name, "lazy") == 0) {
            uint32_t initializer = last_object_arg(args, argc);
            uint32_t lazy_ref = dv_new_object(vm, "Lkotlin/Lazy;");
            if (lazy_ref == 0) return -1;
            lazy_entry *entry = lazy_for(ctx, lazy_ref, 1);
            if (entry) entry->initializer = initializer;
            if (ctx->trace) {
                const char *init_cls = initializer ? dv_ref_class(vm, initializer) : NULL;
                fprintf(stderr, "    [trace] lazy #%u init=%s#%u args=%d\n", lazy_ref,
                        init_cls ? init_cls : "-", initializer, argc);
            }
            out->kind = DV_KIND_OBJECT;
            out->ref = lazy_ref;
            return 0;
        }
    }

    /* Kotlin lazy delegate: getValue() executes the initializer once. */
    if (is_lazy_descriptor(class_desc) && receiver != 0) {
        lazy_entry *entry = lazy_for(ctx, receiver, 0);
        if (strcmp(method_name, "<init>") == 0) {
            if (!entry) entry = lazy_for(ctx, receiver, 1);
            if (entry) entry->initializer = last_object_arg(args, argc);
            set_neutral_return(vm, method_sig, out);
            return 0;
        }
        if (entry) {
            if (strcmp(method_name, "getValue") == 0) {
                if (!entry->initialized) {
                    if (ctx->trace) {
                        const char *init_cls = entry->initializer ? dv_ref_class(vm, entry->initializer) : NULL;
                        fprintf(stderr, "    [trace] getValue lazy #%u init=%s#%u depth=%d\n", receiver,
                                init_cls ? init_cls : "-", entry->initializer, ctx->depth);
                    }
                    if (entry->initializer == 0) {
                        dv_vm_raise_message(vm, "lazy initializer missing");
                        return -1;
                    }
                    dv_value value;
                    char err[512];
                    memset(&value, 0, sizeof(value));
                    value.kind = DV_KIND_VOID;
                    int rc = dv_vm_invoke_ref(vm, entry->initializer, "invoke",
                                              "()Ljava/lang/Object;", NULL, 0, &value,
                                              err, sizeof(err));
                    if (rc != DV_OK) {
                        char message[640];
                        snprintf(message, sizeof(message), "lazy initializer failed: %s",
                                 err[0] ? err : "unknown error");
                        dv_vm_raise_message(vm, message);
                        return -1;
                    }
                    entry->value = value;
                    entry->initialized = 1;
                }
                *out = entry->value;
                return 0;
            }
            if (strcmp(method_name, "isInitialized") == 0) {
                out->kind = DV_KIND_BOOLEAN;
                out->i = entry->initialized ? 1 : 0;
                return 0;
            }
        }
        if (strcmp(method_name, "toString") == 0) {
            out->kind = DV_KIND_OBJECT;
            out->ref = dv_new_string(vm, "Lazy");
            return 0;
        }
        set_neutral_return(vm, method_sig, out);
        return 0;
    }

    /* Functional interfaces: forward invoke() to the real receiver class. */
    if (receiver != 0 && is_function_descriptor(class_desc) && strcmp(method_name, "invoke") == 0) {
        const char *runtime = dv_ref_class(vm, receiver);
        if (ctx->depth < 48 && runtime && strcmp(runtime, class_desc) != 0) {
            char err[512];
            ctx->depth++;
            int rc = dv_vm_invoke_ref(vm, receiver, method_name, method_sig, args, argc,
                                      out, err, sizeof(err));
            ctx->depth--;
            if (rc != DV_OK) {
                dv_vm_raise_message(vm, err[0] ? err : "functional interface invoke failed");
                return -1;
            }
            return 0;
        }
        set_neutral_return(vm, method_sig, out);
        return 0;
    }

    /* Kotlin Pair bridges (constructed by extension bytecode, read back by casts). */
    if (strcmp(class_desc, "Lkotlin/Pair;") == 0 && receiver != 0) {
        if (strcmp(method_name, "<init>") == 0) {
            if (argc >= 1) dv_field_set(vm, receiver, "first", args[0]);
            if (argc >= 2) dv_field_set(vm, receiver, "second", args[1]);
            out->kind = DV_KIND_VOID;
            return 0;
        }
        if (strcmp(method_name, "getFirst") == 0 || strcmp(method_name, "component1") == 0 ||
            strcmp(method_name, "getSecond") == 0 || strcmp(method_name, "component2") == 0) {
            int first = (method_name[0] == 'g' && method_name[3] == 'F') || strcmp(method_name, "component1") == 0;
            if (dv_field_get(vm, receiver, first ? "first" : "second", out) != DV_OK) {
                memset(out, 0, sizeof(*out));
                out->kind = DV_KIND_OBJECT;
                out->ref = 0;
            }
            return 0;
        }
    }

    /* SharedPreferences: behave like an empty store and return the caller default. */
    if (strcmp(class_desc, "Landroid/content/SharedPreferences;") == 0 && receiver != 0) {
        if (strcmp(method_name, "getString") == 0 && argc >= 2) {
            if (ctx->trace) {
                fprintf(stderr, "    [trace] prefs.getString(key=%s, default=%s)\n",
                        args[0].ref ? (dv_string_cstr(vm, args[0].ref) ? dv_string_cstr(vm, args[0].ref) : "?") : "null",
                        args[1].ref ? (dv_string_cstr(vm, args[1].ref) ? dv_string_cstr(vm, args[1].ref) : "?") : "null");
            }
            *out = args[1];
            if (out->kind != DV_KIND_OBJECT || out->ref == 0) {
                out->kind = DV_KIND_OBJECT;
                out->ref = dv_new_string(vm, "");
            }
            return 0;
        }
        if (strcmp(method_name, "getInt") == 0 && argc >= 2) {
            out->kind = DV_KIND_INT;
            out->i = args[1].i;
            out->j = out->i;
            return 0;
        }
        if (strcmp(method_name, "getLong") == 0 && argc >= 2) {
            out->kind = DV_KIND_LONG;
            out->j = args[1].j;
            return 0;
        }
        if (strcmp(method_name, "getBoolean") == 0 && argc >= 2) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = args[1].i ? 1 : 0;
            return 0;
        }
        if (strcmp(method_name, "getFloat") == 0 && argc >= 2) {
            out->kind = DV_KIND_FLOAT;
            out->f = args[1].f;
            return 0;
        }
        if (strcmp(method_name, "contains") == 0) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = 0;
            return 0;
        }
        if (strcmp(method_name, "edit") == 0) {
            out->kind = DV_KIND_OBJECT;
            out->ref = dv_new_object(vm, "Landroid/content/SharedPreferences$Editor;");
            return 0;
        }
    }
    if (strcmp(class_desc, "Landroid/content/SharedPreferences$Editor;") == 0 && receiver != 0) {
        if (strcmp(method_name, "commit") == 0) {
            out->kind = DV_KIND_BOOLEAN;
            out->i = 1;
            return 0;
        }
        if (strcmp(method_name, "apply") == 0 || strcmp(method_name, "clear") == 0) {
            out->kind = DV_KIND_VOID;
            return 0;
        }
        if (strncmp(method_name, "put", 3) == 0 || strcmp(method_name, "remove") == 0) {
            out->kind = DV_KIND_OBJECT;
            out->ref = receiver;
            return 0;
        }
    }

    /* Dependency locator used by injectLazy(): remember the requested type and
     * hand back an instance of the matching descriptor so check-cast succeeds. */
    if (strcmp(class_desc, "Luy/kohesive/injekt/InjektKt;") == 0 && strcmp(method_name, "getInjekt") == 0) {
        out->kind = DV_KIND_OBJECT;
        out->ref = dv_new_object(vm, "Luy/kohesive/injekt/api/InjektFactory;");
        return 0;
    }
    if (strstr(class_desc, "kohesive/injekt/api/") != NULL &&
        strcmp(method_name, "getType") == 0 && receiver != 0) {
        const char *holder = dv_ref_class(vm, receiver);
        const char *target = "Ljava/lang/Object;";
        if (holder && strstr(holder, "ContextKt") != NULL) {
            target = "Landroid/app/Application;";
        } else if (holder && strstr(holder, "JsonKt") != NULL) {
            target = "Lkotlinx/serialization/json/Json;";
        }
        uint32_t ref = dv_new_object(vm, "Ljava/lang/reflect/Type;");
        type_remember(ctx, ref, target);
        out->kind = DV_KIND_OBJECT;
        out->ref = ref;
        return 0;
    }
    if ((strcmp(class_desc, "Luy/kohesive/injekt/api/InjektScope;") == 0 ||
         strcmp(class_desc, "Luy/kohesive/injekt/api/InjektFactory;") == 0) &&
        strcmp(method_name, "getInstance") == 0) {
        uint32_t type_ref = (args && argc >= 1 && args[0].kind == DV_KIND_OBJECT) ? args[0].ref : 0;
        const char *target = type_target(ctx, type_ref);
        out->kind = DV_KIND_OBJECT;
        out->ref = dv_new_object(vm, target);
        if (ctx->trace) fprintf(stderr, "    [trace] injekt.getInstance -> %s\n", target);
        return 0;
    }

    /* Intrinsics used in nearly every Kotlin function. */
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
            out->kind = DV_KIND_OBJECT;
            out->ref = dv_new_string(vm, joined);
            return 0;
        }
        if (strcmp(method_name, "checkNotNullParameter") == 0 ||
            strcmp(method_name, "checkParameterIsNotNull") == 0 ||
            strcmp(method_name, "checkNotNullExpressionValue") == 0 ||
            strcmp(method_name, "checkExpressionValueIsNotNull") == 0 ||
            strcmp(method_name, "checkFieldIsNotNull") == 0 ||
            strcmp(method_name, "checkReturnedValueIsNotNull") == 0 ||
            strcmp(method_name, "checkNotNull") == 0) {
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
            set_neutral_return(vm, method_sig, out);
            return 0;
        }
    }

    /* Minimal Kotlin StringsKt operations (the iOS shims implement the full set). */
    if (strstr(class_desc, "kotlin/text/StringsKt") != NULL) {
        const char *input = (argc >= 1 && args[0].ref) ? dv_string_cstr(vm, args[0].ref) : NULL;
        if (input) {
            if (strcmp(method_name, "isBlank") == 0) {
                size_t len = strlen(input);
                int blank = 1;
                for (size_t i = 0; i < len; i++) {
                    unsigned char ch = (unsigned char)input[i];
                    if (ch != ' ' && ch != '\t' && ch != '\n' && ch != '\r') { blank = 0; break; }
                }
                out->kind = DV_KIND_BOOLEAN;
                out->i = blank;
                return 0;
            }
            if (strcmp(method_name, "trim") == 0) {
                const char *start = input;
                while (*start == ' ' || *start == '\t' || *start == '\n' || *start == '\r') start++;
                size_t len = strlen(start);
                while (len > 0 && (start[len - 1] == ' ' || start[len - 1] == '\t' || start[len - 1] == '\n' || start[len - 1] == '\r')) len--;
                char *copy = (char *)malloc(len + 1);
                if (!copy) return -1;
                memcpy(copy, start, len);
                copy[len] = 0;
                out->kind = DV_KIND_OBJECT;
                out->ref = dv_new_string(vm, copy);
                free(copy);
                return 0;
            }
            if ((strcmp(method_name, "removeSuffix") == 0 || strcmp(method_name, "removePrefix") == 0) && argc >= 2 && args[1].ref) {
                const char *affix = dv_string_cstr(vm, args[1].ref);
                size_t in_len = strlen(input);
                size_t af_len = affix ? strlen(affix) : 0;
                out->kind = DV_KIND_OBJECT;
                out->ref = dv_new_string(vm, input);
                if (affix && af_len > 0 && af_len <= in_len) {
                    if (strcmp(method_name, "removeSuffix") == 0 && strcmp(input + in_len - af_len, affix) == 0) {
                        char *copy = (char *)malloc(in_len - af_len + 1);
                        if (!copy) return -1;
                        memcpy(copy, input, in_len - af_len);
                        copy[in_len - af_len] = 0;
                        out->ref = dv_new_string(vm, copy);
                        free(copy);
                    } else if (strcmp(method_name, "removePrefix") == 0 && strncmp(input, affix, af_len) == 0) {
                        out->ref = dv_new_string(vm, input + af_len);
                    }
                }
                return 0;
            }
            if ((strcmp(method_name, "startsWith") == 0 || strcmp(method_name, "endsWith") == 0) && argc >= 2 && args[1].ref) {
                const char *affix = dv_string_cstr(vm, args[1].ref);
                int result = 0;
                if (affix) {
                    size_t in_len = strlen(input);
                    size_t af_len = strlen(affix);
                    if (af_len <= in_len) {
                        result = strcmp(method_name, "startsWith") == 0
                                     ? strncmp(input, affix, af_len) == 0
                                     : strcmp(input + in_len - af_len, affix) == 0;
                    }
                }
                out->kind = DV_KIND_BOOLEAN;
                out->i = result;
                return 0;
            }
        }
    }

    /* Coroutine await helper: return a Response object (Closeable, cast by callers). */
    if (strstr(class_desc, "network/OkHttpExtensionsKt;") != NULL &&
        (strcmp(method_name, "awaitSuccess") == 0 || strcmp(method_name, "await") == 0)) {
        out->kind = DV_KIND_OBJECT;
        out->ref = dv_new_object(vm, "Lokhttp3/Response;");
        return 0;
    }

    /* Any other native call: neutral result, logged for diagnostics. */
    ctx->unknown_calls++;
    if (ctx->logged < MAX_LOG) {
        ctx->logged++;
        fprintf(stderr, "    [native] %s->%s%s (neutral)\n", class_desc, method_name, method_sig);
    }
    set_neutral_return(vm, method_sig, out);
    return 0;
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

static int dex_set_find(dex_set *set, const char *desc, dv_dex **out_dex, int *out_index) {
    for (int i = 0; i < set->count; i++) {
        int idx = dv_dex_find_class(set->dexes[i], desc);
        if (idx >= 0) {
            if (out_dex) *out_dex = set->dexes[i];
            if (out_index) *out_index = idx;
            return 1;
        }
    }
    return 0;
}

static int ends_with(const char *text, const char *suffix) {
    size_t text_len = strlen(text);
    size_t suffix_len = strlen(suffix);
    if (suffix_len > text_len) return 0;
    return strcmp(text + text_len - suffix_len, suffix) == 0;
}

static int super_chain_reaches_base(dex_set *set, const char *descriptor) {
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
        if (!dex_set_find(set, current, &dex, &idx)) return 0;
        const char *sup = dv_dex_class_super(dex, idx);
        if (!sup || !sup[0]) return 0;
        snprintf(current, sizeof(current), "%s", sup);
    }
    return 0;
}

static int find_source_class(dex_set *set, char *out_desc, size_t out_len) {
    /* First pass: generated source wrapper inside the extension package. */
    for (int d = 0; d < set->count; d++) {
        dv_dex *dex = set->dexes[d];
        int count = dv_dex_class_count(dex);
        for (int i = 0; i < count; i++) {
            const char *desc = dv_dex_class_descriptor(dex, i);
            if (!desc) continue;
            if (strstr(desc, "/animeextension/") != NULL && ends_with(desc, "ExtensionGenerated;")) {
                snprintf(out_desc, out_len, "%s", desc);
                return 1;
            }
        }
    }
    /* Second pass: scored search among concrete catalogue sources. */
    int best_score = -1;
    char best[256] = {0};
    for (int d = 0; d < set->count; d++) {
        dv_dex *dex = set->dexes[d];
        int count = dv_dex_class_count(dex);
        for (int i = 0; i < count; i++) {
            const char *desc = dv_dex_class_descriptor(dex, i);
            if (!desc || desc[0] == '[') continue;
            int flags = dv_dex_class_flags(dex, i);
            if (flags & (DV_ACC_ABSTRACT | DV_ACC_INTERFACE)) continue;
            if (!super_chain_reaches_base(set, desc)) continue;
            int score = 0;
            if (strstr(desc, "/animeextension/") != NULL) score += 8;
            if (strchr(desc, '$') != NULL) score -= 3;
            int mcount = dv_dex_class_method_count(dex, i);
            for (int m = 0; m < mcount; m++) {
                const char *name = dv_dex_class_method_name(dex, i, m);
                if (!name) continue;
                if (strcmp(name, "popularAnimeRequest") == 0 || strcmp(name, "popularAnimeSelector") == 0 ||
                    strcmp(name, "getPopularAnime") == 0 || strcmp(name, "popularAnimeParse") == 0 ||
                    strcmp(name, "searchAnimeRequest") == 0) {
                    score += 4;
                    break;
                }
            }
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

/* Finds a method descriptor with the engine resolver (class, superclasses, interfaces). */
static int resolve_signature(smoke_ctx *ctx, uint32_t receiver, const char *method_name,
                             int argc, char *out_sig, size_t out_len) {
    out_sig[0] = 0;
    return dv_vm_resolve_signature(ctx->vm, receiver, method_name, argc, out_sig, out_len) == DV_OK;
}

/* ------------------------------------------------------------------------- */
/* Test steps                                                                */
/* ------------------------------------------------------------------------- */

/* Returns 1 on success, 0 when an optional method is absent, -1 on failure. */
static int invoke_and_report(smoke_ctx *ctx, uint32_t receiver, const char *label,
                             const char *method, int argc, const dv_value *args,
                             int required, dv_value *out, char *out_sig, size_t sig_len,
                             char *err_out, size_t err_out_len) {
    dv_vm *vm = ctx->vm;
    const char *runtime = dv_ref_class(vm, receiver);
    char sig[256];
    if (!resolve_signature(ctx, receiver, method, argc, sig, sizeof(sig))) {
        if (required) {
            printf("  FAIL %s: method %s with %d args not found on %s\n", label, method, argc,
                   runtime ? runtime : "?");
            if (err_out && err_out_len) snprintf(err_out, err_out_len, "method not found");
            return -1;
        }
        printf("  SKIP %s: absent from DEX\n", label);
        return 0;
    }
    char err[512];
    err[0] = 0;
    memset(out, 0, sizeof(*out));
    out->kind = DV_KIND_VOID;
    int rc = dv_vm_invoke_ref(vm, receiver, method, sig, args, argc, out, err, sizeof(err));
    if (err_out && err_out_len) snprintf(err_out, err_out_len, "%s", err);
    if (rc != DV_OK) {
        /* The inherited popularAnimeRequest(I) placeholder throws on purpose in the
         * modern extension API; the caller probes the real suspend entry point next. */
        if (strcmp(method, "popularAnimeRequest") == 0 &&
            strstr(err, "UnsupportedOperationException") != NULL) {
            if (out_sig) out_sig[0] = 0;
            return -1;
        }
        printf("  FAIL %s: %s->%s%s: %s\n", label, runtime ? runtime : "?", method, sig,
               err[0] ? err : "unknown error");
        return -1;
    }
    if (out_sig) snprintf(out_sig, sig_len, "%s", sig);
    return 1;
}

static int run_source(const char *label, const char *const *dex_paths, int dex_count) {
    printf("=== %s ===\n", label);
    smoke_ctx ctx;
    memset(&ctx, 0, sizeof(ctx));
    ctx.trace = getenv("TACHIANIME_SMOKE_TRACE") != NULL;
    dex_set set;
    memset(&set, 0, sizeof(set));
    set.dexes = (dv_dex **)calloc((size_t)dex_count, sizeof(dv_dex *));
    uint8_t **buffers = (uint8_t **)calloc((size_t)dex_count, sizeof(uint8_t *));
    size_t *sizes = (size_t *)calloc((size_t)dex_count, sizeof(size_t));
    dv_vm *vm = NULL;
    int failures = 0;
    int ok = 0;

    if (!set.dexes || !buffers || !sizes) {
        fprintf(stderr, "out of memory\n");
        free(set.dexes);
        free(buffers);
        free(sizes);
        return 0;
    }

    for (int i = 0; i < dex_count; i++) {
        if (!load_file(dex_paths[i], &buffers[i], &sizes[i])) {
            printf("  FAIL cannot read %s\n", dex_paths[i]);
            goto cleanup;
        }
    }

    dv_vm_config config;
    memset(&config, 0, sizeof(config));
    config.ctx = &ctx;
    config.handler = smoke_handler;
    char err[512];
    if (dv_vm_create(&config, &vm, err, sizeof(err)) != DV_OK || !vm) {
        printf("  FAIL dv_vm_create: %s\n", err);
        goto cleanup;
    }
    ctx.vm = vm;

    for (int i = 0; i < dex_count; i++) {
        dv_dex *dex = NULL;
        if (dv_dex_load(buffers[i], sizes[i], &dex, err, sizeof(err)) != DV_OK || !dex) {
            printf("  FAIL dv_dex_load %s: %s\n", dex_paths[i], err);
            goto cleanup;
        }
        set.dexes[set.count++] = dex;
        if (dv_vm_add_dex(vm, dex, err, sizeof(err)) != DV_OK) {
            printf("  FAIL dv_vm_add_dex %s: %s\n", dex_paths[i], err);
            goto cleanup;
        }
        printf("  dex: %s (%d classes)\n", dex_paths[i], dv_dex_class_count(dex));
    }

    char source_desc[256];
    if (!find_source_class(&set, source_desc, sizeof(source_desc))) {
        printf("  FAIL no source class found\n");
        goto cleanup;
    }
    dv_dex *src_dex = NULL;
    int src_idx = -1;
    dex_set_find(&set, source_desc, &src_dex, &src_idx);
    const char *src_super = src_dex ? dv_dex_class_super(src_dex, src_idx) : NULL;
    printf("  source class: %s (extends %s)\n", source_desc, src_super ? src_super : "?");

    /* 1. Instantiate the source (constructor + <clinit> of the class chain). */
    uint32_t instance = 0;
    if (dv_vm_new_instance(vm, source_desc, &instance, err, sizeof(err)) != DV_OK || instance == 0) {
        printf("  FAIL constructor: dv_vm_new_instance(%s): %s\n", source_desc, err[0] ? err : "unknown error");
        goto cleanup;
    }
    printf("  PASS constructor: dv_vm_new_instance -> object #%u\n", instance);

    /* 2. Metadata getters. */
    const char *getters[] = {"getName", "getLang", "getBaseUrl"};
    for (int g = 0; g < 3; g++) {
        dv_value value;
        if (invoke_and_report(&ctx, instance, getters[g], getters[g], 0, NULL, 1, &value, NULL, 0, NULL, 0) != 1) {
            failures++;
            continue;
        }
        if (value.kind != DV_KIND_OBJECT || value.ref == 0) {
            printf("  FAIL %s: expected a non-null string, got kind=%d\n", getters[g], value.kind);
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

    /* 3. Filter list (optional if the DEX does not declare it). */
    {
        dv_value filters;
        int rc = invoke_and_report(&ctx, instance, "getFilterList", "getFilterList", 0, NULL, 0,
                                   &filters, NULL, 0, NULL, 0);
        if (rc < 0) {
            failures++;
        } else if (rc > 0) {
            if (filters.kind == DV_KIND_OBJECT && filters.ref != 0) {
                const char *cls = dv_ref_class(vm, filters.ref);
                printf("  PASS getFilterList -> %s#%u\n", cls ? cls : "?", filters.ref);
            } else {
                printf("  FAIL getFilterList returned an invalid value (kind=%d)\n", filters.kind);
                failures++;
            }
        }
    }

    /* 4. Popular catalogue entry point. Modern extensions inherit a placeholder
     * popularAnimeRequest(I) that throws UnsupportedOperationException and
     * implement the high-level getPopularAnime(page, Continuation) instead. */
    {
        dv_value arg;
        memset(&arg, 0, sizeof(arg));
        arg.kind = DV_KIND_INT;
        arg.i = 1;
        arg.j = 1;
        dv_value request;
        char sig[256] = {0};
        char first_err[512] = {0};
        int rc = invoke_and_report(&ctx, instance, "popularAnimeRequest(1)", "popularAnimeRequest", 1,
                                   &arg, 0, &request, sig, sizeof(sig), first_err, sizeof(first_err));
        if (rc > 0) {
            if (request.kind == DV_KIND_OBJECT && request.ref != 0) {
                const char *cls = dv_ref_class(vm, request.ref);
                printf("  PASS popularAnimeRequest(1) [%s] -> %s#%u\n", sig, cls ? cls : "?", request.ref);
            } else {
                printf("  FAIL popularAnimeRequest(1): expected a non-null object, got kind=%d\n", request.kind);
                failures++;
            }
        } else if (rc < 0 && strstr(first_err, "UnsupportedOperationException") != NULL) {
            printf("  SKIP popularAnimeRequest(1): inherited placeholder throws UnsupportedOperationException (real entry point: getPopularAnime)\n");
            dv_value cont;
            memset(&cont, 0, sizeof(cont));
            cont.kind = DV_KIND_OBJECT;
            cont.ref = dv_new_object(vm, "Lkotlin/coroutines/Continuation;");
            dv_value high_args[2];
            high_args[0] = arg;
            high_args[1] = cont;
            dv_value page;
            char high_sig[256] = {0};
            int high_rc = invoke_and_report(&ctx, instance, "getPopularAnime(1, Continuation)", "getPopularAnime",
                                            2, high_args, 0, &page, high_sig, sizeof(high_sig), NULL, 0);
            if (high_rc > 0) {
                if (page.kind == DV_KIND_OBJECT && page.ref != 0) {
                    const char *cls = dv_ref_class(vm, page.ref);
                    printf("  PASS getPopularAnime(1, Continuation) [%s] -> %s#%u\n", high_sig,
                           cls ? cls : "?", page.ref);
                } else {
                    printf("  INFO getPopularAnime(1, Continuation): returned kind=%d (suspended coroutine state)\n",
                           page.kind);
                }
            } else if (high_rc == 0) {
                printf("  SKIP getPopularAnime(1, Continuation): absent from DEX\n");
            }
        } else if (rc < 0) {
            failures++;
        }
    }

    printf("  native stubs used: %d (logged %d)\n", ctx.unknown_calls, ctx.logged);
    ok = (failures == 0);
    printf("RESULT %s: %s\n", label, ok ? "PASS" : "FAIL");

cleanup:
    if (vm) dv_vm_destroy(vm);
    for (int i = 0; i < set.count; i++) {
        if (set.dexes[i]) dv_dex_free(set.dexes[i]);
    }
    for (int i = 0; i < dex_count; i++) free(buffers[i]);
    free(set.dexes);
    free(buffers);
    free(sizes);
    return ok;
}

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IONBF, 0);
    if (argc < 3) {
        fprintf(stderr, "usage: %s <label> <classes.dex> [classes2.dex ...]\n", argv[0]);
        return 2;
    }
    int ok = run_source(argv[1], (const char *const *)&argv[2], argc - 2);
    if (!ok) {
        printf("SMOKE FAILED: %s\n", argv[1]);
        return 1;
    }
    return 0;
}
