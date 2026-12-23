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
