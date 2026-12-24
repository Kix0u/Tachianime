/*
 * Tachianime bjvm bridge.
 *
 * Small, stable C API over the vendored bjvm interpreter. This header is plain
 * C11 and does not include any bjvm header, so it can be imported by Swift,
 * Objective-C and the app C backend without leaking bjvm internals.
 *
 * Object handles (`tjvm_object *`) are persistent for the lifetime of the VM
 * (the VM is created with a large handle table). Native handlers receive
 * handles that are valid only for the duration of the callback; call
 * tjvm_object_retain() to keep one after returning.
 */
#ifndef TJVM_BRIDGE_H
#define TJVM_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(__GNUC__) || defined(__clang__)
#define TJVM_API __attribute__((visibility("default")))
#else
#define TJVM_API
#endif

typedef struct tjvm_vm tjvm_vm;
typedef struct tjvm_object tjvm_object;

enum {
    TJVM_OK = 0,
    TJVM_ERR_INVALID = 1,
    TJVM_ERR_NOT_FOUND = 2,
    TJVM_ERR_EXCEPTION = 3,
    TJVM_ERR_UNSUPPORTED = 4,
    TJVM_ERR_OUT_OF_MEMORY = 5
};

enum {
    TJVM_KIND_VOID = 0,
    TJVM_KIND_INT = 1,
    TJVM_KIND_LONG = 2,
    TJVM_KIND_FLOAT = 3,
    TJVM_KIND_DOUBLE = 4,
    TJVM_KIND_OBJECT = 5,
    TJVM_KIND_BOOLEAN = 6,
    TJVM_KIND_BYTE = 7,
    TJVM_KIND_CHAR = 8,
    TJVM_KIND_SHORT = 9
};

typedef struct tjvm_value {
    int32_t kind;
    int32_t i;
    int64_t j;
    float f;
    double d;
    tjvm_object *obj;
} tjvm_value;

/*
 * Native method handler. `class_name` uses slashes ("okhttp3/OkHttpClient"),
 * `descriptor` is a standard JVM method descriptor ("(I)Ljava/lang/String;").
 * `receiver` is NULL for static methods. `args` contains declared parameters
 * without the receiver. Return TJVM_OK and fill `out`; on failure write a
 * message to `err` (optional) and return a non-zero error code.
 */
typedef int (*tjvm_native_handler)(void *ctx, tjvm_vm *vm,
                                   const char *class_name, const char *method_name,
                                   const char *descriptor, tjvm_object *receiver,
                                   const tjvm_value *args, int argc,
                                   tjvm_value *out, char *err, size_t err_len);

/* VM lifecycle. classpath/runtime_classpath are colon-separated lists of .jar
 * files or class directories. heap_size is the bjvm heap in bytes (0 = 64 MiB). */
TJVM_API tjvm_vm *tjvm_vm_create(const char *classpath, const char *runtime_classpath,
                                 size_t heap_size, char *err, size_t err_len);
TJVM_API void tjvm_vm_destroy(tjvm_vm *vm);

/* Native method registration. Must happen before the declaring class is loaded. */
TJVM_API int tjvm_register_native(tjvm_vm *vm, const char *class_name, const char *method_name,
                                  const char *descriptor, tjvm_native_handler handler, void *ctx,
                                  char *err, size_t err_len);

/* Define a translated class from raw .class bytes (from DEX conversion). */
TJVM_API int tjvm_define_class(tjvm_vm *vm, const char *class_name, const uint8_t *bytes, size_t len,
                               char *err, size_t err_len);

TJVM_API int tjvm_class_exists(tjvm_vm *vm, const char *class_name, int *out_exists);
TJVM_API int tjvm_ensure_class_initialized(tjvm_vm *vm, const char *class_name, char *err, size_t err_len);

/* Allocate an instance without running a constructor. */
TJVM_API tjvm_object *tjvm_new_object(tjvm_vm *vm, const char *class_name, char *err, size_t err_len);

/* Invoke a static (receiver == NULL) or instance method. */
TJVM_API int tjvm_invoke(tjvm_vm *vm, const char *class_name, const char *method_name,
                         const char *descriptor, tjvm_object *receiver,
                         const tjvm_value *args, int argc, tjvm_value *out,
                         char *err, size_t err_len);

/* Strings. */
TJVM_API tjvm_object *tjvm_new_string(tjvm_vm *vm, const char *utf8);
TJVM_API int tjvm_string_utf8(tjvm_vm *vm, tjvm_object *obj, char *buf, size_t buf_len, size_t *out_len);

/* Instance and static fields. `descriptor` is a field descriptor ("I", "Ljava/lang/String;", "[B"). */
TJVM_API int tjvm_field_get(tjvm_vm *vm, tjvm_object *obj, const char *name, const char *descriptor,
                            tjvm_value *out);
TJVM_API int tjvm_field_set(tjvm_vm *vm, tjvm_object *obj, const char *name, const char *descriptor,
                            tjvm_value value);
/* Field lookup by name only (walks interfaces and superclasses). */
TJVM_API int tjvm_field_get_by_name(tjvm_vm *vm, tjvm_object *obj, const char *name, tjvm_value *out);
TJVM_API int tjvm_field_set_by_name(tjvm_vm *vm, tjvm_object *obj, const char *name, tjvm_value value);
/* Like tjvm_class_exists but clears any pending exception raised by a failed lookup. */
TJVM_API int tjvm_class_exists_quiet(tjvm_vm *vm, const char *class_name);
TJVM_API int tjvm_static_field_get(tjvm_vm *vm, const char *class_name, const char *name,
                                   const char *descriptor, tjvm_value *out);
TJVM_API int tjvm_static_field_set(tjvm_vm *vm, const char *class_name, const char *name,
                                   const char *descriptor, tjvm_value value);

/* Arrays. For OBJECT arrays `element_class` is a slash class name ("java/lang/String")
 * or NULL for java/lang/Object. element_kind uses the kind enum above. */
TJVM_API tjvm_object *tjvm_new_array(tjvm_vm *vm, int32_t element_kind, const char *element_class,
                                     int32_t length, char *err, size_t err_len);
TJVM_API tjvm_object *tjvm_new_object_array(tjvm_vm *vm, const char *element_class, int32_t length);
TJVM_API int32_t tjvm_array_length(tjvm_object *obj);
TJVM_API int tjvm_array_get(tjvm_vm *vm, tjvm_object *obj, int32_t index, tjvm_value *out);
TJVM_API int tjvm_array_set(tjvm_vm *vm, tjvm_object *obj, int32_t index, tjvm_value value);

/* Object inspection. Names use slashes. tjvm_object_class_name copies the
 * binary name (NUL-terminated) into buf and returns 0 on success. */
TJVM_API int tjvm_object_class_name(tjvm_object *obj, char *buf, size_t buf_len);
TJVM_API int tjvm_object_is_instance_of(tjvm_vm *vm, tjvm_object *obj, const char *class_name);
TJVM_API int tjvm_object_is_array(tjvm_object *obj);
TJVM_API int tjvm_object_is_string(tjvm_object *obj);

/* Raises java/lang/RuntimeException with `message` on the VM thread. Intended to
 * be called from a native handler before returning an error. */
TJVM_API void tjvm_raise_runtime(tjvm_vm *vm, const char *message);

/* Creates a persistent handle for `obj` (safe to keep after a native callback). */
TJVM_API tjvm_object *tjvm_object_retain(tjvm_vm *vm, tjvm_object *obj);
/* Stable identity of the referenced heap object (same value for different handles). */
TJVM_API void *tjvm_object_identity(tjvm_object *obj);

#ifdef __cplusplus
}
#endif

#endif /* TJVM_BRIDGE_H */
