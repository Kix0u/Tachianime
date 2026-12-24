/*
 * CDalvikVM — Embedded DEX parser and Dalvik bytecode interpreter.
 *
 * The library is written in portable C11 and exposes a small C API that the
 * Swift package imports through its module map. Native Android / JVM calls
 * are forwarded to a handler supplied by the host (Swift shims).
 */
#ifndef CDALVIKVM_H
#define CDALVIKVM_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#ifdef __GNUC__
#define DV_API __attribute__((visibility("default")))
#else
#define DV_API
#endif

typedef struct dv_dex dv_dex;
typedef struct dv_vm dv_vm;

/* Value kinds. A dv_value is a plain, union-free struct so Swift can import it directly. */
enum {
    DV_KIND_VOID = 0,
    DV_KIND_INT = 1,
    DV_KIND_LONG = 2,
    DV_KIND_FLOAT = 3,
    DV_KIND_DOUBLE = 4,
    DV_KIND_OBJECT = 5,
    DV_KIND_BOOLEAN = 6,
    DV_KIND_BYTE = 7,
    DV_KIND_CHAR = 8,
    DV_KIND_SHORT = 9
};

/* Status codes returned by API functions. */
enum {
    DV_OK = 0,
    DV_ERR_INVALID_ARGUMENT = 1,
    DV_ERR_OUT_OF_MEMORY = 2,
    DV_ERR_EXCEPTION = 3,
    DV_ERR_NOT_FOUND = 4,
    DV_ERR_UNSUPPORTED = 5
};

/* Access flags (DEX / JVM subset). */
enum {
    DV_ACC_PUBLIC = 0x0001,
    DV_ACC_PRIVATE = 0x0002,
    DV_ACC_PROTECTED = 0x0004,
    DV_ACC_STATIC = 0x0008,
    DV_ACC_FINAL = 0x0010,
    DV_ACC_SYNCHRONIZED = 0x0020,
    DV_ACC_BRIDGE = 0x0040,
    DV_ACC_VARARGS = 0x0080,
    DV_ACC_NATIVE = 0x0100,
    DV_ACC_INTERFACE = 0x0200,
    DV_ACC_ABSTRACT = 0x0400,
    DV_ACC_SYNTHETIC = 0x1000,
    DV_ACC_CONSTRUCTOR = 0x10000
};

typedef struct dv_value {
    int32_t kind;
    int32_t i;
    int64_t j;
    float f;
    double d;
    uint32_t ref;
} dv_value;

/*
 * Native call handler.
 *
 * `class_desc` is the descriptor of the class or interface that declares the
 * method (for example "Lokhttp3/OkHttpClient;"). `receiver` is 0 for static
 * calls. `args` contains the declared arguments without the receiver.
 * Return 0 on success and write the result to `*out` (a void method writes
 * DV_KIND_VOID). On failure call dv_vm_raise_message() and return -1.
 */
typedef int (*dv_native_handler)(void *ctx, dv_vm *vm, const char *class_desc,
                                 const char *method_name, const char *method_sig,
                                 uint32_t receiver, const dv_value *args, int argc,
                                 dv_value *out);

typedef struct dv_vm_config {
    void *ctx;
    dv_native_handler handler; /* fallback handler, may be NULL */
} dv_vm_config;

/* ------------------------------------------------------------------------- */
/* DEX loading and inspection                                                */
/* ------------------------------------------------------------------------- */

/* Parses a DEX image. The returned dv_dex must be freed with dv_dex_free(). */
DV_API int dv_dex_load(const uint8_t *data, size_t size, dv_dex **out_dex,
                       char *err, size_t err_len);
DV_API void dv_dex_free(dv_dex *dex);

DV_API int dv_dex_class_count(const dv_dex *dex);
DV_API const char *dv_dex_class_descriptor(const dv_dex *dex, int class_index);
DV_API const char *dv_dex_class_super(const dv_dex *dex, int class_index);
DV_API int dv_dex_class_flags(const dv_dex *dex, int class_index);
DV_API int dv_dex_class_interface_count(const dv_dex *dex, int class_index);
DV_API const char *dv_dex_class_interface(const dv_dex *dex, int class_index,
                                          int iface_index);
DV_API int dv_dex_class_method_count(const dv_dex *dex, int class_index);
DV_API const char *dv_dex_class_method_name(const dv_dex *dex, int class_index,
                                            int method_index);
DV_API const char *dv_dex_class_method_sig(const dv_dex *dex, int class_index,
                                           int method_index);
DV_API int dv_dex_class_method_flags(const dv_dex *dex, int class_index,
                                     int method_index);
/* Returns the class_def index for `descriptor`, or -1 when absent. */
DV_API int dv_dex_find_class(const dv_dex *dex, const char *descriptor);

/* Finds a method declared by the class at `class_index` (name + descriptor signature).
 * Returns DV_OK when found, DV_ERR_NOT_FOUND otherwise. Any output pointer may be NULL. */
DV_API int dv_dex_class_find_method(const dv_dex *dex, int class_index, const char *name,
                                    const char *signature, uint32_t *out_flags,
                                    uint32_t *out_code_off, uint32_t *out_method_idx);

/* Parsed code_item view. Pointers reference the DEX image and stay valid while it lives. */
typedef struct dv_code_item {
    uint16_t registers_size;
    uint16_t ins_size;
    uint16_t outs_size;
    uint16_t tries_size;
    uint32_t debug_info_off;
    uint32_t insns_size;
    const uint8_t *insns;    /* insns_size 16-bit code units (little-endian) */
    const uint8_t *tries;    /* tries_size try_items (8 bytes each), NULL when tries_size == 0 */
    const uint8_t *handlers; /* encoded_catch_handler_list, NULL when tries_size == 0 */
    size_t handlers_size;    /* valid bytes available from handlers */
} dv_code_item;

/* Parses and validates the code_item stored at `code_off`. */
DV_API int dv_dex_get_code_item(const dv_dex *dex, uint32_t code_off, dv_code_item *out);

/* encoded_value type tags (low 5 bits of the value header byte). */
enum {
    DV_VALUE_BYTE = 0x00,
    DV_VALUE_SHORT = 0x02,
    DV_VALUE_CHAR = 0x03,
    DV_VALUE_INT = 0x04,
    DV_VALUE_LONG = 0x06,
    DV_VALUE_FLOAT = 0x10,
    DV_VALUE_DOUBLE = 0x11,
    DV_VALUE_METHOD_TYPE = 0x15,
    DV_VALUE_METHOD_HANDLE = 0x16,
    DV_VALUE_STRING = 0x17,
    DV_VALUE_TYPE = 0x18,
    DV_VALUE_FIELD = 0x19,
    DV_VALUE_METHOD = 0x1a,
    DV_VALUE_ENUM = 0x1b,
    DV_VALUE_ARRAY = 0x1c,
    DV_VALUE_ANNOTATION = 0x1d,
    DV_VALUE_NULL = 0x1e,
    DV_VALUE_BOOLEAN = 0x1f
};

typedef struct dv_encoded_value {
    uint8_t value_type;
    uint8_t arg;
    int32_t i;      /* byte / short / char / int / boolean (0 or 1) */
    int64_t j;      /* long value, or raw bits of a double */
    float f;        /* decoded float value */
    double d;       /* decoded double value */
    uint32_t ref;   /* index for string / type / field / method / proto and nested containers */
    uint32_t count; /* element count for arrays and annotations */
} dv_encoded_value;

/*
 * Visitor called for each decoded value (pre-order, nested values included).
 * `depth` is 0 for top-level values and increases inside arrays/annotations.
 * Return 0 to continue, any other value aborts the parse.
 */
typedef int (*dv_encoded_value_visitor)(void *ctx, const dv_encoded_value *value, int depth);

/* Decodes and validates the encoded_array_item stored at `offset`. */
DV_API int dv_dex_read_encoded_array(const dv_dex *dex, uint32_t offset,
                                     dv_encoded_value_visitor visitor, void *ctx,
                                     uint32_t *out_count);

/* Decodes a single encoded_value stored at `offset`. */
DV_API int dv_dex_read_encoded_array_value(const dv_dex *dex, uint32_t offset,
                                           dv_encoded_value *out);

/* Returns the static_values_off (encoded_array_item offset, 0 when absent) of a class. */
DV_API int dv_dex_class_static_values_off(const dv_dex *dex, int class_index,
                                          uint32_t *out_offset);

/* ------------------------------------------------------------------------- */
/* Virtual machine                                                           */
/* ------------------------------------------------------------------------- */

DV_API int dv_vm_create(const dv_vm_config *config, dv_vm **out_vm,
                        char *err, size_t err_len);
DV_API void dv_vm_destroy(dv_vm *vm);

/*
 * Registers a parsed DEX image with the VM. The VM does not take ownership:
 * the dv_dex must stay alive until dv_vm_destroy() and can be freed afterwards.
 */
DV_API int dv_vm_add_dex(dv_vm *vm, const dv_dex *dex, char *err, size_t err_len);

/* Registers a class descriptor as implemented natively by `handler`/`ctx`. */
DV_API int dv_vm_register_native_class(dv_vm *vm, const char *class_desc,
                                       dv_native_handler handler, void *ctx);
DV_API void dv_vm_set_default_handler(dv_vm *vm, dv_native_handler handler, void *ctx);

/* Embedded JVM runtime directory (jdk23.jar and Kotlin runtime JARs). */
DV_API int dv_vm_set_runtime_dir(dv_vm *vm, const char *directory);

/* Per-extension JAR produced once at installation by the DEX translator. */
DV_API void dv_vm_set_cached_jar(dv_vm *vm, const char *jar_path);
DV_API int dv_dex_to_jar_cache(const uint8_t *const *dex_images, const size_t *dex_sizes,
                               size_t dex_count, const char *jar_path, char *err,
                               size_t err_len);

/* Allocates an instance without running its constructor and reports the real error. */
DV_API int dv_vm_new_object_checked(dv_vm *vm, const char *class_desc, uint32_t *out_ref,
                                    char *err, size_t err_len);

/* Instantiates a class and runs its no-argument constructor when one exists. */
DV_API int dv_vm_new_instance(dv_vm *vm, const char *class_desc, uint32_t *out_ref,
                              char *err, size_t err_len);

/* Invokes a static method, or a virtual method when `receiver` is non-zero. */
DV_API int dv_vm_invoke(dv_vm *vm, const char *class_desc, const char *method_name,
                        const char *method_sig, uint32_t receiver,
                        const dv_value *args, int argc, dv_value *out,
                        char *err, size_t err_len);

/* Invokes a method on an object reference using virtual dispatch. */
DV_API int dv_vm_invoke_ref(dv_vm *vm, uint32_t receiver, const char *method_name,
                            const char *method_sig, const dv_value *args, int argc,
                            dv_value *out, char *err, size_t err_len);

/* Invokes a static method declared by `class_desc`. */
DV_API int dv_vm_static_invoke(dv_vm *vm, const char *class_desc, const char *method_name,
                               const char *method_sig, const dv_value *args, int argc,
                               dv_value *out, char *err, size_t err_len);

/*
 * Finds an executable method named `method_name` with `argc` parameters (receiver excluded)
 * on the runtime class of `receiver`: the class itself first, then its superclasses and
 * implemented interfaces. Writes the full descriptor "(params)return" into `out_sig`
 * (null-terminated) and returns DV_OK, or DV_ERR_NOT_FOUND when no such method exists.
 * Does not raise an exception and leaves the pending exception state untouched.
 */
DV_API int dv_vm_resolve_signature(dv_vm *vm, uint32_t receiver, const char *method_name,
                                   int argc, char *out_sig, size_t out_len);

/* Sets the pending exception message used when a native handler fails. */
DV_API void dv_vm_raise_message(dv_vm *vm, const char *message);

/* ------------------------------------------------------------------------- */
/* Heap and object helpers (used by native shims)                            */
/* ------------------------------------------------------------------------- */

DV_API uint32_t dv_new_string(dv_vm *vm, const char *utf8);
DV_API const char *dv_string_cstr(dv_vm *vm, uint32_t ref);
DV_API int dv_ref_is_string(dv_vm *vm, uint32_t ref);
DV_API int dv_ref_is_array(dv_vm *vm, uint32_t ref);
DV_API int dv_ref_is_valid(dv_vm *vm, uint32_t ref);
DV_API const char *dv_ref_class(dv_vm *vm, uint32_t ref);

DV_API uint32_t dv_new_object(dv_vm *vm, const char *class_desc);
DV_API uint32_t dv_new_array(dv_vm *vm, int32_t element_kind, uint32_t length);
DV_API int32_t dv_array_length(dv_vm *vm, uint32_t ref);
DV_API int dv_array_get(dv_vm *vm, uint32_t ref, int32_t index, dv_value *out);
DV_API int dv_array_set(dv_vm *vm, uint32_t ref, int32_t index, dv_value value);
DV_API int dv_array_get_int(dv_vm *vm, uint32_t ref, int32_t index, int32_t *out);
DV_API int dv_array_set_int(dv_vm *vm, uint32_t ref, int32_t index, int32_t value);
DV_API const uint8_t *dv_array_byte_data(dv_vm *vm, uint32_t ref, uint32_t *out_len);
DV_API int dv_array_set_byte(dv_vm *vm, uint32_t ref, int32_t index, uint8_t value);

/* Dynamic instance fields, addressed by field name. */
DV_API int dv_field_get(dv_vm *vm, uint32_t ref, const char *field, dv_value *out);
DV_API int dv_field_set(dv_vm *vm, uint32_t ref, const char *field, dv_value value);
DV_API const char *dv_field_get_string(dv_vm *vm, uint32_t ref, const char *field);
DV_API int dv_field_set_string(dv_vm *vm, uint32_t ref, const char *field,
                               const char *value);
DV_API int dv_field_get_int(dv_vm *vm, uint32_t ref, const char *field, int32_t *out);
DV_API int dv_field_set_int(dv_vm *vm, uint32_t ref, const char *field, int32_t value);
DV_API int dv_field_get_long(dv_vm *vm, uint32_t ref, const char *field, int64_t *out);
DV_API int dv_field_set_long(dv_vm *vm, uint32_t ref, const char *field, int64_t value);
DV_API int dv_field_get_float(dv_vm *vm, uint32_t ref, const char *field, float *out);
DV_API int dv_field_set_float(dv_vm *vm, uint32_t ref, const char *field, float value);
DV_API int dv_field_get_double(dv_vm *vm, uint32_t ref, const char *field, double *out);
DV_API int dv_field_set_double(dv_vm *vm, uint32_t ref, const char *field, double value);
DV_API int dv_field_get_ref(dv_vm *vm, uint32_t ref, const char *field, uint32_t *out);
DV_API int dv_field_set_ref(dv_vm *vm, uint32_t ref, const char *field, uint32_t value);

#ifdef __cplusplus
}
#endif

#endif /* CDALVIKVM_H */
