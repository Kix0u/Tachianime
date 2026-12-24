/*
 * NativeStubs — builds JVM stub classes for external (host-provided) classes
 * referenced by DEX extension bytecode.
 *
 * Extension DEX files call into Android, OkHttp, Jsoup, Kotlin helper and other
 * host classes that do not exist in the embedded JVM runtime. The plan scans
 * every loaded DEX image and generates a small class file for each referenced
 * class that the runtime cannot load itself:
 *   - ordinary classes get `native` methods routed to the host shims, plus
 *     concrete constructors that forward to a synthetic static native bridge;
 *   - interfaces get abstract methods so translated DEX classes can implement
 *     them;
 *   - referenced fields are declared so translated bytecode verifies, and
 *     static fields are populated from host `<sget>` handlers at class init.
 *
 * Registration records are returned so the VM backend can call
 * tjvm_register_native() before the stub class is defined.
 */
#ifndef TACHIANIME_NATIVE_STUBS_H
#define TACHIANIME_NATIVE_STUBS_H

#include "CDalvikVM.h"
#include "DexParser.h"

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    STUB_NATIVE_NORMAL = 0, /* native method declared by a DEX class or stub method */
    STUB_NATIVE_CTOR = 1,   /* synthetic static bridge for a stub constructor */
    STUB_NATIVE_SGET = 2    /* synthetic static getter for a stub static field */
};

typedef struct stub_native {
    char *class_internal; /* JVM internal class name used for tjvm_register_native */
    char *method_name;    /* method name inside the class file */
    char *descriptor;     /* method descriptor inside the class file */
    char *shim_name;      /* method name passed to the dv_native_handler */
    char *shim_sig;       /* signature passed to the dv_native_handler */
    int kind;
    struct stub_native *next;
} stub_native;

typedef struct stub_class {
    char *descriptor;    /* "Lokhttp3/Request;" */
    char *internal_name; /* "okhttp3/Request" */
    int is_interface;
    uint8_t *bytes;
    size_t size;
} stub_class;

typedef struct stub_plan {
    stub_class *classes;
    size_t class_count;
    stub_native *natives;
    char **defined_descriptors; /* descriptors declared by the DEX images */
    size_t defined_count;
} stub_plan;

/*
 * `class_exists` must return 1 when the runtime class path already provides the
 * class with this internal name ("java/lang/String"), 0 otherwise.
 */
int native_stubs_build(dv_dex **dexes, int dex_count,
                       int (*class_exists)(void *ctx, const char *internal_name), void *ctx,
                       stub_plan **out, char *err, size_t err_len);

void stub_plan_free(stub_plan *plan);

/* Builds an empty public class stub (used for on-demand native objects). */
int native_stub_make_empty(const char *descriptor, uint8_t **out_bytes, size_t *out_size);

/* Builds a concrete host proxy class implementing `interface_desc` with the
 * given native methods; returned `out_natives` must be registered and freed by
 * the caller (it is a linked list using the same nodes as stub_native). */
int native_stub_make_host_proxy(const char *descriptor, const char *interface_desc,
                                const char *const *method_names, const char *const *method_sigs,
                                size_t method_count, uint8_t **out_bytes, size_t *out_size,
                                stub_native **out_natives);

#ifdef __cplusplus
}
#endif

#endif /* TACHIANIME_NATIVE_STUBS_H */
