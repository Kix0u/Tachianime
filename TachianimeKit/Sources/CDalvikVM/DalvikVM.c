#include "DexParser.h"

/* ------------------------------------------------------------------------- */
/* Small helpers                                                             */
/* ------------------------------------------------------------------------- */

static char *dv_strdup(const char *text) {
    if (!text) return NULL;
    size_t len = strlen(text) + 1;
    char *copy = (char *)malloc(len);
    if (copy) memcpy(copy, text, len);
    return copy;
}

typedef struct {
    char **items;
    int count;
    int cap;
} str_list;

static int str_list_contains(const str_list *list, const char *value) {
    for (int i = 0; i < list->count; i++) {
        if (strcmp(list->items[i], value) == 0) return 1;
    }
    return 0;
}

static int str_list_add(str_list *list, const char *value) {
    if (!value || str_list_contains(list, value)) return 1;
    if (list->count == list->cap) {
        int cap = list->cap ? list->cap * 2 : 8;
        char **grown = (char **)realloc(list->items, (size_t)cap * sizeof(char *));
        if (!grown) return 0;
        list->items = grown;
        list->cap = cap;
    }
    char *copy = dv_strdup(value);
    if (!copy) return 0;
    list->items[list->count++] = copy;
    return 1;
}

static void str_list_free(str_list *list) {
    for (int i = 0; i < list->count; i++) free(list->items[i]);
    free(list->items);
    list->items = NULL;
    list->count = 0;
    list->cap = 0;
}

static void clear_error_buffer(char *err, size_t err_len) {
    if (err && err_len) err[0] = 0;
}

static void copy_vm_error(dv_vm *vm, char *err, size_t err_len) {
    if (!err || !err_len) return;
    if (vm->exception_message && vm->exception_message[0]) {
        snprintf(err, err_len, "%s", vm->exception_message);
    } else if (vm->exception_ref) {
        const char *cls = dv_ref_class(vm, vm->exception_ref);
        snprintf(err, err_len, "Exception non geree : %s", cls ? cls : "inconnue");
    } else {
        snprintf(err, err_len, "Erreur d'execution Dalvik.");
    }
}

/* ------------------------------------------------------------------------- */
/* Exceptions                                                                */
/* ------------------------------------------------------------------------- */

void vm_clear_exception(dv_vm *vm) {
    if (!vm) return;
    vm->has_exception = 0;
    vm->exception_ref = 0;
    free(vm->exception_message);
    vm->exception_message = NULL;
}

static void vm_set_exception_raw(dv_vm *vm, uint32_t ref, const char *message) {
    vm_clear_exception(vm);
    vm->has_exception = 1;
    vm->exception_ref = ref;
    vm->exception_message = dv_strdup(message && message[0] ? message : "Exception");
}

int vm_raise_message(dv_vm *vm, const char *fmt, ...) {
    if (!vm) return DV_ERR_INVALID_ARGUMENT;
    char stack_buffer[1024];
    va_list args;
    va_start(args, fmt);
    int needed = vsnprintf(stack_buffer, sizeof(stack_buffer), fmt, args);
    va_end(args);
    char *message = stack_buffer;
    if (needed < 0) {
        message = (char *)"Erreur";
    } else if ((size_t)needed >= sizeof(stack_buffer)) {
        char *heap_buffer = (char *)malloc((size_t)needed + 1);
        if (heap_buffer) {
            va_start(args, fmt);
            vsnprintf(heap_buffer, (size_t)needed + 1, fmt, args);
            va_end(args);
            message = heap_buffer;
        }
    }
    vm_clear_exception(vm);
    const char *exception_class = "Ljava/lang/RuntimeException;";
    if (strncmp(message, "ArithmeticException", 19) == 0) exception_class = "Ljava/lang/ArithmeticException;";
    else if (strncmp(message, "NullPointerException", 20) == 0) exception_class = "Ljava/lang/NullPointerException;";
    else if (strncmp(message, "ArrayIndexOutOfBoundsException", 30) == 0) exception_class = "Ljava/lang/ArrayIndexOutOfBoundsException;";
    else if (strncmp(message, "NegativeArraySizeException", 26) == 0) exception_class = "Ljava/lang/NegativeArraySizeException;";
    else if (strncmp(message, "ArrayStoreException", 19) == 0) exception_class = "Ljava/lang/ArrayStoreException;";
    else if (strncmp(message, "ClassCastException", 18) == 0) exception_class = "Ljava/lang/ClassCastException;";
    else if (strncmp(message, "OutOfMemoryError", 16) == 0) exception_class = "Ljava/lang/OutOfMemoryError;";
    else if (strncmp(message, "StackOverflowError", 18) == 0) exception_class = "Ljava/lang/StackOverflowError;";
    else if (strncmp(message, "IOException", 11) == 0 || strncmp(message, "SocketTimeoutException", 22) == 0 || strncmp(message, "UnknownHostException", 20) == 0 || strncmp(message, "ConnectException", 16) == 0) exception_class = "Ljava/io/IOException;";
    else if (strncmp(message, "IllegalStateException", 21) == 0) exception_class = "Ljava/lang/IllegalStateException;";
    else if (strncmp(message, "IllegalArgumentException", 24) == 0) exception_class = "Ljava/lang/IllegalArgumentException;";
    else if (strncmp(message, "UnsupportedOperationException", 29) == 0) exception_class = "Ljava/lang/UnsupportedOperationException;";
    else if (strncmp(message, "NoSuchElementException", 22) == 0) exception_class = "Ljava/util/NoSuchElementException;";
    else if (strncmp(message, "IndexOutOfBoundsException", 25) == 0) exception_class = "Ljava/lang/IndexOutOfBoundsException;";
    else if (strncmp(message, "JSONException", 13) == 0) exception_class = "Lorg/json/JSONException;";
    else if (strncmp(message, "SerializationException", 22) == 0) exception_class = "Lkotlinx/serialization/SerializationException;";
    uint32_t message_ref = vm_new_string_object(vm, message);
    uint32_t exception = dv_new_object(vm, exception_class);
    if (exception && message_ref) {
        dv_field_set_ref(vm, exception, "message", message_ref);
    }
    vm->has_exception = 1;
    vm->exception_ref = exception;
    vm->exception_message = dv_strdup(message);
    if (message != stack_buffer) free(message);
    return DV_ERR_EXCEPTION;
}

int vm_raise_ref(dv_vm *vm, uint32_t ref) {
    if (!vm) return DV_ERR_INVALID_ARGUMENT;
    if (ref == 0 || !dv_ref_is_valid(vm, ref)) {
        return vm_raise_message(vm, "NullPointerException");
    }
    const char *cls = dv_ref_class(vm, ref);
    const char *message = dv_field_get_string(vm, ref, "message");
    if (!message) message = dv_field_get_string(vm, ref, "detailMessage");
    char buffer[512];
    if (message && message[0]) {
        snprintf(buffer, sizeof(buffer), "%s", message);
    } else {
        snprintf(buffer, sizeof(buffer), "%s", cls ? cls : "Exception");
    }
    vm_set_exception_raw(vm, ref, buffer);
    return DV_ERR_EXCEPTION;
}

DV_API void dv_vm_raise_message(dv_vm *vm, const char *message) {
    if (!vm) return;
    vm_raise_message(vm, "%s", message && message[0] ? message : "Erreur native inconnue.");
}

/* ------------------------------------------------------------------------- */
/* Heap                                                                      */
/* ------------------------------------------------------------------------- */

dv_obj *vm_heap_get(dv_vm *vm, uint32_t ref) {
    if (!vm || !vm->heap || ref == 0 || ref > vm->heap_count) return NULL;
    return vm->heap[ref];
}

static uint32_t heap_add(dv_vm *vm, dv_obj *obj) {
    if (!vm || !obj) return 0;
    if (vm->heap_count + 2 > vm->heap_cap) {
        uint32_t cap = vm->heap_cap ? vm->heap_cap * 2 : 64;
        while (cap < vm->heap_count + 2) cap *= 2;
        dv_obj **grown = (dv_obj **)realloc(vm->heap, (size_t)cap * sizeof(dv_obj *));
        if (!grown) return 0;
        memset(grown + vm->heap_cap, 0, (size_t)(cap - vm->heap_cap) * sizeof(dv_obj *));
        vm->heap = grown;
        vm->heap_cap = cap;
    }
    vm->heap[vm->heap_count + 1] = obj;
    vm->heap_count++;
    return vm->heap_count;
}

static dv_obj *alloc_obj(dv_vm *vm, const char *class_desc, int kind) {
    dv_obj *obj = (dv_obj *)calloc(1, sizeof(dv_obj));
    if (!obj) return NULL;
    obj->kind = kind;
    obj->class_desc = dv_strdup(class_desc ? class_desc : "Ljava/lang/Object;");
    if (!obj->class_desc) {
        free(obj);
        return NULL;
    }
    if (heap_add(vm, obj) == 0) {
        free(obj->class_desc);
        free(obj);
        return NULL;
    }
    return obj;
}

uint32_t vm_new_string_object(dv_vm *vm, const char *utf8) {
    if (!vm) return 0;
    dv_obj *obj = alloc_obj(vm, "Ljava/lang/String;", DV_OBJ_STRING);
    if (!obj) return 0;
    obj->string = dv_strdup(utf8 ? utf8 : "");
    if (!obj->string) return 0;
    return vm->heap_count;
}

DV_API uint32_t dv_new_string(dv_vm *vm, const char *utf8) {
    return vm_new_string_object(vm, utf8);
}

DV_API const char *dv_string_cstr(dv_vm *vm, uint32_t ref) {
    dv_obj *obj = vm_heap_get(vm, ref);
    if (!obj || obj->kind != DV_OBJ_STRING) return NULL;
    return obj->string ? obj->string : "";
}

DV_API int dv_ref_is_string(dv_vm *vm, uint32_t ref) {
    dv_obj *obj = vm_heap_get(vm, ref);
    return obj && obj->kind == DV_OBJ_STRING;
}

DV_API int dv_ref_is_array(dv_vm *vm, uint32_t ref) {
    dv_obj *obj = vm_heap_get(vm, ref);
    return obj && obj->kind == DV_OBJ_ARRAY;
}

DV_API int dv_ref_is_valid(dv_vm *vm, uint32_t ref) {
    return ref != 0 && vm_heap_get(vm, ref) != NULL;
}

DV_API const char *dv_ref_class(dv_vm *vm, uint32_t ref) {
    dv_obj *obj = vm_heap_get(vm, ref);
    return obj ? obj->class_desc : NULL;
}

DV_API uint32_t dv_new_object(dv_vm *vm, const char *class_desc) {
    if (!vm || !class_desc) return 0;
    dv_obj *obj = alloc_obj(vm, class_desc, DV_OBJ_INSTANCE);
    return obj ? vm->heap_count : 0;
}

static const char *array_class_for_kind(int32_t kind) {
    switch (kind) {
        case DV_KIND_BYTE: return "[B";
        case DV_KIND_BOOLEAN: return "[Z";
        case DV_KIND_CHAR: return "[C";
        case DV_KIND_SHORT: return "[S";
        case DV_KIND_INT: return "[I";
        case DV_KIND_LONG: return "[J";
        case DV_KIND_FLOAT: return "[F";
        case DV_KIND_DOUBLE: return "[D";
        default: return "[Ljava/lang/Object;";
    }
}

uint32_t vm_alloc_array(dv_vm *vm, const char *class_desc, int32_t kind, uint32_t length) {
    if (!vm) return 0;
    if (length > (uint32_t)(SIZE_MAX / sizeof(dv_value)) - 1) return 0;
    size_t count = length ? (size_t)length : 1;
    dv_value *elements = (dv_value *)calloc(count, sizeof(dv_value));
    if (!elements) return 0;
    uint8_t *bytes = NULL;
    if (kind == DV_KIND_BYTE) {
        bytes = (uint8_t *)calloc(count, 1);
        if (!bytes) {
            free(elements);
            return 0;
        }
    }
    dv_obj *obj = alloc_obj(vm, class_desc ? class_desc : array_class_for_kind(kind), DV_OBJ_ARRAY);
    if (!obj) {
        free(elements);
        free(bytes);
        return 0;
    }
    obj->array_kind = kind;
    obj->array_len = length;
    obj->elements = elements;
    obj->bytes = bytes;
    for (uint32_t i = 0; i < length; i++) {
        obj->elements[i].kind = kind;
    }
    return vm->heap_count;
}

DV_API uint32_t dv_new_array(dv_vm *vm, int32_t element_kind, uint32_t length) {
    return vm_alloc_array(vm, array_class_for_kind(element_kind), element_kind, length);
}

DV_API int32_t dv_array_length(dv_vm *vm, uint32_t ref) {
    dv_obj *obj = vm_heap_get(vm, ref);
    if (!obj || obj->kind != DV_OBJ_ARRAY) return -1;
    return (int32_t)obj->array_len;
}

static int array_element_index(dv_obj *obj, int32_t index) {
    if (!obj || obj->kind != DV_OBJ_ARRAY || index < 0 || (uint32_t)index >= obj->array_len) return 0;
    return 1;
}

DV_API int dv_array_get(dv_vm *vm, uint32_t ref, int32_t index, dv_value *out) {
    if (!out) return DV_ERR_INVALID_ARGUMENT;
    memset(out, 0, sizeof(*out));
    out->kind = DV_KIND_VOID;
    dv_obj *obj = vm_heap_get(vm, ref);
    if (!array_element_index(obj, index)) return DV_ERR_INVALID_ARGUMENT;
    *out = obj->elements[index];
    if (obj->array_kind == DV_KIND_BYTE && obj->bytes) {
        out->kind = DV_KIND_INT;
        out->i = (int8_t)obj->bytes[index];
        out->j = out->i;
    }
    return DV_OK;
}

DV_API int dv_array_set(dv_vm *vm, uint32_t ref, int32_t index, dv_value value) {
    dv_obj *obj = vm_heap_get(vm, ref);
    if (!array_element_index(obj, index)) return DV_ERR_INVALID_ARGUMENT;
    obj->elements[index] = value;
    if (obj->array_kind == DV_KIND_BYTE && obj->bytes) {
        obj->bytes[index] = (uint8_t)(value.i & 0xff);
    }
    return DV_OK;
}

DV_API int dv_array_get_int(dv_vm *vm, uint32_t ref, int32_t index, int32_t *out) {
    if (!out) return DV_ERR_INVALID_ARGUMENT;
    dv_obj *obj = vm_heap_get(vm, ref);
    if (!array_element_index(obj, index)) return DV_ERR_INVALID_ARGUMENT;
    dv_value value = obj->elements[index];
    if (obj->array_kind == DV_KIND_BYTE && obj->bytes) {
        *out = (int8_t)obj->bytes[index];
    } else if (value.kind == DV_KIND_FLOAT) {
        uint32_t bits = 0;
        memcpy(&bits, &value.f, 4);
        *out = (int32_t)bits;
    } else if (value.kind == DV_KIND_OBJECT) {
        *out = (int32_t)value.ref;
    } else if (value.kind == DV_KIND_LONG) {
        *out = (int32_t)value.j;
    } else {
        *out = value.i;
    }
    return DV_OK;
}

DV_API int dv_array_set_int(dv_vm *vm, uint32_t ref, int32_t index, int32_t value) {
    dv_obj *obj = vm_heap_get(vm, ref);
    if (!array_element_index(obj, index)) return DV_ERR_INVALID_ARGUMENT;
    dv_value element;
    memset(&element, 0, sizeof(element));
    element.kind = obj->array_kind == DV_KIND_OBJECT ? DV_KIND_OBJECT : DV_KIND_INT;
    if (obj->array_kind == DV_KIND_OBJECT) {
        element.ref = (uint32_t)value;
    } else {
        element.i = value;
        element.j = value;
    }
    obj->elements[index] = element;
    if (obj->array_kind == DV_KIND_BYTE && obj->bytes) {
        obj->bytes[index] = (uint8_t)(value & 0xff);
    }
    return DV_OK;
}

DV_API const uint8_t *dv_array_byte_data(dv_vm *vm, uint32_t ref, uint32_t *out_len) {
    dv_obj *obj = vm_heap_get(vm, ref);
    if (!obj || obj->kind != DV_OBJ_ARRAY || obj->array_kind != DV_KIND_BYTE || !obj->bytes) {
        if (out_len) *out_len = 0;
        return NULL;
    }
    if (out_len) *out_len = obj->array_len;
    return obj->bytes;
}

DV_API int dv_array_set_byte(dv_vm *vm, uint32_t ref, int32_t index, uint8_t value) {
    dv_obj *obj = vm_heap_get(vm, ref);
    if (!array_element_index(obj, index)) return DV_ERR_INVALID_ARGUMENT;
    if (obj->bytes) obj->bytes[index] = value;
    obj->elements[index].kind = DV_KIND_INT;
    obj->elements[index].i = (int8_t)value;
    obj->elements[index].j = (int8_t)value;
    return DV_OK;
}

/* ------------------------------------------------------------------------- */
/* Dynamic fields                                                            */
/* ------------------------------------------------------------------------- */

int vm_kind_for_type_desc(const char *type_desc) {
    if (!type_desc || !type_desc[0]) return DV_KIND_INT;
    switch (type_desc[0]) {
        case 'L':
        case '[': return DV_KIND_OBJECT;
        case 'Z': return DV_KIND_BOOLEAN;
        case 'B': return DV_KIND_BYTE;
        case 'C': return DV_KIND_CHAR;
        case 'S': return DV_KIND_SHORT;
        case 'I': return DV_KIND_INT;
        case 'J': return DV_KIND_LONG;
        case 'F': return DV_KIND_FLOAT;
        case 'D': return DV_KIND_DOUBLE;
        default: return DV_KIND_INT;
    }
}

int vm_obj_field_get(dv_vm *vm, uint32_t ref, const char *name, dv_value *out) {
    if (!out) return 0;
    memset(out, 0, sizeof(*out));
    out->kind = DV_KIND_VOID;
    dv_obj *obj = vm_heap_get(vm, ref);
    if (!obj || !name) return 0;
    for (dv_field *field = obj->fields; field; field = field->next) {
        if (strcmp(field->name, name) == 0) {
            *out = field->value;
            return 1;
        }
    }
    return 0;
}

int vm_obj_field_set(dv_vm *vm, uint32_t ref, const char *name, dv_value value) {
    dv_obj *obj = vm_heap_get(vm, ref);
    if (!obj || !name) return DV_ERR_INVALID_ARGUMENT;
    for (dv_field *field = obj->fields; field; field = field->next) {
        if (strcmp(field->name, name) == 0) {
            field->value = value;
            return DV_OK;
        }
    }
    dv_field *field = (dv_field *)calloc(1, sizeof(dv_field));
    if (!field) return DV_ERR_OUT_OF_MEMORY;
    field->name = dv_strdup(name);
    if (!field->name) {
        free(field);
        return DV_ERR_OUT_OF_MEMORY;
    }
    field->value = value;
    field->next = obj->fields;
    obj->fields = field;
    return DV_OK;
}

static int dv_value_to_int(dv_value value) {
    switch (value.kind) {
        case DV_KIND_FLOAT: {
            int32_t bits = 0;
            memcpy(&bits, &value.f, 4);
            return bits;
        }
        case DV_KIND_LONG: return (int)value.j;
        case DV_KIND_OBJECT: return (int)value.ref;
        case DV_KIND_BOOLEAN: return value.i != 0 ? 1 : 0;
        default: return value.i;
    }
}

static int64_t dv_value_to_long(dv_value value) {
    switch (value.kind) {
        case DV_KIND_LONG: return value.j;
        case DV_KIND_DOUBLE: {
            int64_t bits = 0;
            memcpy(&bits, &value.d, 8);
            return bits;
        }
        case DV_KIND_OBJECT: return (int64_t)value.ref;
        default: return (int64_t)dv_value_to_int(value);
    }
}

DV_API int dv_field_get(dv_vm *vm, uint32_t ref, const char *field, dv_value *out) {
    if (!out) return DV_ERR_INVALID_ARGUMENT;
    memset(out, 0, sizeof(*out));
    out->kind = DV_KIND_VOID;
    if (!vm_heap_get(vm, ref) || !field) return DV_ERR_INVALID_ARGUMENT;
    vm_obj_field_get(vm, ref, field, out);
    return DV_OK;
}

DV_API int dv_field_set(dv_vm *vm, uint32_t ref, const char *field, dv_value value) {
    if (!vm_heap_get(vm, ref) || !field) return DV_ERR_INVALID_ARGUMENT;
    return vm_obj_field_set(vm, ref, field, value);
}

DV_API const char *dv_field_get_string(dv_vm *vm, uint32_t ref, const char *field) {
    dv_value value;
    if (!field || !vm_obj_field_get(vm, ref, field, &value)) return NULL;
    if (value.kind != DV_KIND_OBJECT || value.ref == 0) return NULL;
    return dv_string_cstr(vm, value.ref);
}

DV_API int dv_field_set_string(dv_vm *vm, uint32_t ref, const char *field, const char *value) {
    if (!vm_heap_get(vm, ref) || !field) return DV_ERR_INVALID_ARGUMENT;
    dv_value result;
    memset(&result, 0, sizeof(result));
    result.kind = DV_KIND_OBJECT;
    if (value) {
        result.ref = vm_new_string_object(vm, value);
        if (result.ref == 0) return DV_ERR_OUT_OF_MEMORY;
    }
    return vm_obj_field_set(vm, ref, field, result);
}

DV_API int dv_field_get_int(dv_vm *vm, uint32_t ref, const char *field, int32_t *out) {
    if (!out) return DV_ERR_INVALID_ARGUMENT;
    *out = 0;
    if (!vm_heap_get(vm, ref) || !field) return DV_ERR_INVALID_ARGUMENT;
    dv_value value;
    if (vm_obj_field_get(vm, ref, field, &value)) *out = dv_value_to_int(value);
    return DV_OK;
}

DV_API int dv_field_set_int(dv_vm *vm, uint32_t ref, const char *field, int32_t value) {
    if (!vm_heap_get(vm, ref) || !field) return DV_ERR_INVALID_ARGUMENT;
    dv_value v;
    memset(&v, 0, sizeof(v));
    v.kind = DV_KIND_INT;
    v.i = value;
    v.j = value;
    return vm_obj_field_set(vm, ref, field, v);
}

DV_API int dv_field_get_long(dv_vm *vm, uint32_t ref, const char *field, int64_t *out) {
    if (!out) return DV_ERR_INVALID_ARGUMENT;
    *out = 0;
    if (!vm_heap_get(vm, ref) || !field) return DV_ERR_INVALID_ARGUMENT;
    dv_value value;
    if (vm_obj_field_get(vm, ref, field, &value)) *out = dv_value_to_long(value);
    return DV_OK;
}

DV_API int dv_field_set_long(dv_vm *vm, uint32_t ref, const char *field, int64_t value) {
    if (!vm_heap_get(vm, ref) || !field) return DV_ERR_INVALID_ARGUMENT;
    dv_value v;
    memset(&v, 0, sizeof(v));
    v.kind = DV_KIND_LONG;
    v.j = value;
    return vm_obj_field_set(vm, ref, field, v);
}

DV_API int dv_field_get_float(dv_vm *vm, uint32_t ref, const char *field, float *out) {
    if (!out) return DV_ERR_INVALID_ARGUMENT;
    *out = 0;
    if (!vm_heap_get(vm, ref) || !field) return DV_ERR_INVALID_ARGUMENT;
    dv_value value;
    if (vm_obj_field_get(vm, ref, field, &value)) {
        if (value.kind == DV_KIND_FLOAT) *out = value.f;
        else if (value.kind == DV_KIND_DOUBLE) *out = (float)value.d;
        else {
            int32_t bits = dv_value_to_int(value);
            memcpy(out, &bits, 4);
        }
    }
    return DV_OK;
}

DV_API int dv_field_set_float(dv_vm *vm, uint32_t ref, const char *field, float value) {
    if (!vm_heap_get(vm, ref) || !field) return DV_ERR_INVALID_ARGUMENT;
    dv_value v;
    memset(&v, 0, sizeof(v));
    v.kind = DV_KIND_FLOAT;
    v.f = value;
    return vm_obj_field_set(vm, ref, field, v);
}

DV_API int dv_field_get_double(dv_vm *vm, uint32_t ref, const char *field, double *out) {
    if (!out) return DV_ERR_INVALID_ARGUMENT;
    *out = 0;
    if (!vm_heap_get(vm, ref) || !field) return DV_ERR_INVALID_ARGUMENT;
    dv_value value;
    if (vm_obj_field_get(vm, ref, field, &value)) {
        if (value.kind == DV_KIND_DOUBLE) *out = value.d;
        else if (value.kind == DV_KIND_FLOAT) *out = (double)value.f;
        else {
            int64_t bits = dv_value_to_long(value);
            memcpy(out, &bits, 8);
        }
    }
    return DV_OK;
}

DV_API int dv_field_set_double(dv_vm *vm, uint32_t ref, const char *field, double value) {
    if (!vm_heap_get(vm, ref) || !field) return DV_ERR_INVALID_ARGUMENT;
    dv_value v;
    memset(&v, 0, sizeof(v));
    v.kind = DV_KIND_DOUBLE;
    v.d = value;
    return vm_obj_field_set(vm, ref, field, v);
}

DV_API int dv_field_get_ref(dv_vm *vm, uint32_t ref, const char *field, uint32_t *out) {
    if (!out) return DV_ERR_INVALID_ARGUMENT;
    *out = 0;
    if (!vm_heap_get(vm, ref) || !field) return DV_ERR_INVALID_ARGUMENT;
    dv_value value;
    if (vm_obj_field_get(vm, ref, field, &value)) {
        *out = value.kind == DV_KIND_OBJECT ? value.ref : 0;
    }
    return DV_OK;
}

DV_API int dv_field_set_ref(dv_vm *vm, uint32_t ref, const char *field, uint32_t value) {
    if (!vm_heap_get(vm, ref) || !field) return DV_ERR_INVALID_ARGUMENT;
    dv_value v;
    memset(&v, 0, sizeof(v));
    v.kind = DV_KIND_OBJECT;
    v.ref = value;
    return vm_obj_field_set(vm, ref, field, v);
}

/* ------------------------------------------------------------------------- */
/* Static fields                                                             */
/* ------------------------------------------------------------------------- */

static char *static_key(const char *class_desc, const char *name) {
    size_t len = strlen(class_desc) + strlen(name) + 3;
    char *key = (char *)malloc(len);
    if (key) snprintf(key, len, "%s::%s", class_desc, name);
    return key;
}

static dv_static_field *static_find(dv_vm *vm, const char *key, int create) {
    for (dv_static_field *field = vm->statics; field; field = field->next) {
        if (strcmp(field->key, key) == 0) return field;
    }
    if (!create) return NULL;
    dv_static_field *field = (dv_static_field *)calloc(1, sizeof(dv_static_field));
    if (!field) return NULL;
    field->key = dv_strdup(key);
    if (!field->key) {
        free(field);
        return NULL;
    }
    memset(&field->value, 0, sizeof(field->value));
    field->value.kind = DV_KIND_VOID;
    field->next = vm->statics;
    vm->statics = field;
    return field;
}

static int class_exists_in_vm(dv_vm *vm, const char *desc) {
    dv_dex *dex = NULL;
    int idx = -1;
    return vm_find_class_desc(vm, desc, &dex, &idx) != NULL;
}

static int vm_native_static_try(dv_vm *vm, const char *class_desc, const char *name,
                                const char *type_desc, int is_get, const dv_value *value,
                                dv_value *out) {
    dv_native_handler handler = NULL;
    void *ctx = NULL;
    if (!vm_find_native(vm, class_desc, &handler, &ctx)) {
        handler = vm->default_handler;
        ctx = vm->default_ctx;
    }
    if (!handler) return 0;
    char sig[512];
    snprintf(sig, sizeof(sig), "%s:%s", name, type_desc ? type_desc : "I");

    int saved_has = vm->has_exception;
    uint32_t saved_ref = vm->exception_ref;
    char *saved_message = vm->exception_message;
    vm->has_exception = 0;
    vm->exception_ref = 0;
    vm->exception_message = NULL;

    dv_value arg;
    memset(&arg, 0, sizeof(arg));
    if (value) arg = *value;
    dv_value local;
    memset(&local, 0, sizeof(local));
    local.kind = DV_KIND_VOID;
    int rc = handler(ctx, vm, class_desc, is_get ? "<sget>" : "<sput>", sig, 0,
                     is_get ? NULL : &arg, is_get ? 0 : 1, &local);
    int ok = (rc == 0 && !vm->has_exception);
    if (!ok) {
        free(vm->exception_message);
        vm->exception_message = NULL;
        vm->exception_ref = 0;
        vm->has_exception = 0;
    }
    vm->has_exception = saved_has;
    vm->exception_ref = saved_ref;
    vm->exception_message = saved_message;
    if (ok && is_get && out) *out = local;
    return ok;
}

int vm_static_get(dv_vm *vm, const char *class_desc, const char *name,
                  const char *type_desc, dv_value *out) {
    if (!out) return DV_ERR_INVALID_ARGUMENT;
    memset(out, 0, sizeof(*out));
    out->kind = DV_KIND_VOID;
    if (!vm || !class_desc || !name) return DV_ERR_INVALID_ARGUMENT;
    if (!class_exists_in_vm(vm, class_desc)) {
        dv_value value;
        if (vm_native_static_try(vm, class_desc, name, type_desc, 1, NULL, &value) &&
            value.kind != DV_KIND_VOID) {
            *out = value;
        }
        return DV_OK;
    }
    int rc = vm_ensure_class_init(vm, class_desc);
    if (rc != DV_OK) return rc;
    char *key = static_key(class_desc, name);
    if (!key) return DV_ERR_OUT_OF_MEMORY;
    dv_static_field *field = static_find(vm, key, 0);
    free(key);
    if (field) *out = field->value;
    return DV_OK;
}

int vm_static_set(dv_vm *vm, const char *class_desc, const char *name,
                  const char *type_desc, dv_value value) {
    if (!vm || !class_desc || !name) return DV_ERR_INVALID_ARGUMENT;
    if (!class_exists_in_vm(vm, class_desc)) {
        vm_native_static_try(vm, class_desc, name, type_desc, 0, &value, NULL);
        return DV_OK;
    }
    int rc = vm_ensure_class_init(vm, class_desc);
    if (rc != DV_OK) return rc;
    char *key = static_key(class_desc, name);
    if (!key) return DV_ERR_OUT_OF_MEMORY;
    dv_static_field *field = static_find(vm, key, 1);
    free(key);
    if (!field) return DV_ERR_OUT_OF_MEMORY;
    field->value = value;
    return DV_OK;
}

/* ------------------------------------------------------------------------- */
/* Native registry                                                           */
/* ------------------------------------------------------------------------- */

int vm_find_native(dv_vm *vm, const char *desc, dv_native_handler *handler, void **ctx) {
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

DV_API int dv_vm_register_native_class(dv_vm *vm, const char *class_desc,
                                       dv_native_handler handler, void *ctx) {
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
        dv_native_class *grown = (dv_native_class *)realloc(vm->natives, (size_t)cap * sizeof(dv_native_class));
        if (!grown) return DV_ERR_OUT_OF_MEMORY;
        vm->natives = grown;
        vm->native_cap = cap;
    }
    char *desc = dv_strdup(class_desc);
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

int vm_native_dispatch(dv_vm *vm, const char *class_desc, const char *name,
                       const char *sig, uint32_t receiver, const dv_value *args,
                       int argc, dv_value *out) {
    dv_native_handler handler = NULL;
    void *ctx = NULL;
    if (!vm_find_native(vm, class_desc, &handler, &ctx)) {
        handler = vm->default_handler;
        ctx = vm->default_ctx;
    }
    if (!handler) {
        return vm_raise_message(vm, "Methode native non prise en charge : %s->%s%s",
                                class_desc ? class_desc : "?", name ? name : "?", sig ? sig : "");
    }
    dv_value local;
    memset(&local, 0, sizeof(local));
    local.kind = DV_KIND_VOID;
    int rc = handler(ctx, vm, class_desc, name, sig, receiver, args, argc, &local);
    if (rc != 0) {
        if (!vm->has_exception) {
            vm_raise_message(vm, "Echec de l'appel natif : %s->%s%s",
                             class_desc ? class_desc : "?", name ? name : "?", sig ? sig : "");
        }
        return DV_ERR_EXCEPTION;
    }
    if (out) *out = local;
    return DV_OK;
}

/* ------------------------------------------------------------------------- */
/* Class lookup and assignability                                            */
/* ------------------------------------------------------------------------- */

const char *vm_find_class_desc(dv_vm *vm, const char *desc, dv_dex **out_dex, int *out_index) {
    if (!vm || !desc || !desc[0]) return NULL;
    for (int i = 0; i < vm->dex_count; i++) {
        int idx = dex_find_class_index(vm->dexes[i], desc);
        if (idx >= 0) {
            if (out_dex) *out_dex = vm->dexes[i];
            if (out_index) *out_index = idx;
            return dex_class_descriptor_at(vm->dexes[i], idx);
        }
    }
    return NULL;
}

static int exception_like(const char *desc) {
    if (!desc) return 0;
    if (strstr(desc, "Exception;") || strstr(desc, "Error;")) return 1;
    return strcmp(desc, "Ljava/lang/Throwable;") == 0;
}

/* Native (non-DEX) types have no class_def in the loaded images, so their
 * hierarchy is described here. Without it, a check-cast on a native object
 * (for example an HTTP response cast to Closeable) fails even though the real
 * Android class implements the target interface. */
static int dv_name_in(const char *name, const char *const *names) {
    for (int i = 0; names[i]; i++) {
        if (strcmp(name, names[i]) == 0) return 1;
    }
    return 0;
}

static int dv_native_assignable(const char *source, const char *target) {
    static const char *const closeables[] = {
        "Ljava/io/Closeable;", "Ljava/io/InputStream;", "Ljava/io/OutputStream;",
        "Ljava/io/Reader;", "Ljava/io/Writer;", "Ljava/io/ByteArrayInputStream;",
        "Ljava/io/ByteArrayOutputStream;", "Ljava/io/BufferedInputStream;",
        "Ljava/io/BufferedOutputStream;", "Ljava/io/BufferedReader;",
        "Ljava/io/BufferedWriter;", "Ljava/io/StringReader;", "Ljava/io/StringWriter;",
        "Ljava/io/PrintWriter;", "Ljava/io/PrintStream;", "Ljava/util/zip/ZipFile;",
        "Ljava/util/zip/GZIPOutputStream;", "Ljava/util/zip/GZIPInputStream;",
        "Lokhttp3/Response;", "Lokhttp3/ResponseBody;", "Lokhttp3/Call;",
        "Lokhttp3/WebSocket;", "Lokhttp3/Cache;", "Lokio/Source;", "Lokio/Sink;",
        "Lokio/BufferedSource;", "Lokio/BufferedSink;", "Lokio/Buffer;",
        "Lokio/RealBufferedSource;", "Lokio/RealBufferedSink;",
        "Lfi/iki/elonen/NanoHTTPD;", NULL
    };
    static const char *const collections[] = {
        "Ljava/util/Collection;", "Ljava/util/List;", "Ljava/util/Set;",
        "Ljava/util/Queue;", "Ljava/util/Deque;", "Ljava/util/ArrayList;",
        "Ljava/util/LinkedList;", "Ljava/util/HashSet;", "Ljava/util/LinkedHashSet;",
        "Ljava/util/TreeSet;", "Ljava/util/Vector;", "Ljava/util/Stack;",
        "Ljava/util/ArrayDeque;", "Ljava/util/Arrays$ArrayList;",
        "Lkotlin/collections/ArrayDeque;", "Lkotlin/collections/AbstractMutableList;",
        "Lorg/jsoup/select/Elements;", NULL
    };
    static const char *const lists[] = {
        "Ljava/util/List;", "Ljava/util/ArrayList;", "Ljava/util/LinkedList;",
        "Ljava/util/Vector;", "Ljava/util/Stack;", "Ljava/util/ArrayDeque;",
        "Ljava/util/Arrays$ArrayList;", "Lkotlin/collections/ArrayDeque;",
        "Lkotlin/collections/AbstractMutableList;", "Lorg/jsoup/select/Elements;", NULL
    };
    static const char *const sets[] = {
        "Ljava/util/Set;", "Ljava/util/HashSet;", "Ljava/util/LinkedHashSet;",
        "Ljava/util/TreeSet;", "Ljava/util/EnumSet;", "Ljava/util/CopyOnWriteArraySet;", NULL
    };
    static const char *const maps[] = {
        "Ljava/util/Map;", "Ljava/util/HashMap;", "Ljava/util/LinkedHashMap;",
        "Ljava/util/TreeMap;", "Ljava/util/ConcurrentHashMap;", "Ljava/util/Hashtable;",
        "Ljava/util/WeakHashMap;", "Ljava/util/IdentityHashMap;", "Ljava/util/EnumMap;", NULL
    };
    static const char *const iterables[] = {
        "Ljava/lang/Iterable;", "Ljava/util/Collection;", "Ljava/util/List;",
        "Ljava/util/Set;", "Ljava/util/ArrayList;", "Ljava/util/LinkedList;",
        "Ljava/util/HashSet;", "Ljava/util/LinkedHashSet;", "Ljava/util/TreeSet;",
        "Ljava/util/ArrayDeque;", "Ljava/util/Vector;", "Ljava/util/Stack;",
        "Ljava/util/Arrays$ArrayList;", "Lkotlin/collections/ArrayDeque;",
        "Lorg/jsoup/select/Elements;", "Lokhttp3/Headers;", "Lokhttp3/Headers$Builder;",
        "Lokhttp3/FormBody;", "Lokhttp3/MultipartBody;", "Lkotlin/ranges/IntRange;",
        "Lkotlin/ranges/IntProgression;", "Lkotlin/ranges/LongRange;",
        "Lkotlin/ranges/CharRange;", "Ljava/nio/file/Path;", NULL
    };
    static const char *const numbers[] = {
        "Ljava/lang/Number;", "Ljava/lang/Integer;", "Ljava/lang/Long;",
        "Ljava/lang/Double;", "Ljava/lang/Float;", "Ljava/lang/Short;",
        "Ljava/lang/Byte;", "Ljava/math/BigInteger;", "Ljava/math/BigDecimal;",
        "Ljava/util/concurrent/atomic/AtomicInteger;",
        "Ljava/util/concurrent/atomic/AtomicLong;", NULL
    };
    static const char *const comparable[] = {
        "Ljava/lang/Comparable;", "Ljava/lang/String;", "Ljava/lang/Integer;",
        "Ljava/lang/Long;", "Ljava/lang/Double;", "Ljava/lang/Float;",
        "Ljava/lang/Short;", "Ljava/lang/Byte;", "Ljava/lang/Character;",
        "Ljava/lang/Boolean;", "Ljava/lang/Enum;", "Ljava/util/Date;",
        "Ljava/util/UUID;", "Ljava/io/File;", "Ljava/net/URI;", "Ljava/nio/ByteBuffer;",
        "Ljava/nio/charset/Charset;", "Ljava/util/regex/Pattern;",
        "Lokio/ByteString;", "Lkotlin/text/Regex;", NULL
    };
    static const char *const serializables[] = {
        "Ljava/io/Serializable;", "Ljava/lang/String;", "Ljava/lang/StringBuilder;",
        "Ljava/lang/StringBuffer;", "Ljava/lang/Integer;", "Ljava/lang/Long;",
        "Ljava/lang/Double;", "Ljava/lang/Float;", "Ljava/lang/Short;",
        "Ljava/lang/Byte;", "Ljava/lang/Character;", "Ljava/lang/Boolean;",
        "Ljava/lang/Enum;", "Ljava/lang/Throwable;", "Ljava/util/Date;",
        "Ljava/util/UUID;", "Ljava/io/File;", "Ljava/util/ArrayList;",
        "Ljava/util/LinkedList;", "Ljava/util/HashMap;", "Ljava/util/LinkedHashMap;",
        "Ljava/util/HashSet;", "Ljava/util/LinkedHashSet;", "Lokio/ByteString;",
        "Lkotlin/Pair;", "Lkotlin/Triple;", "Lkotlin/Unit;", "Lkotlin/text/Regex;",
        "Lokhttp3/Headers;", "Lokhttp3/HttpUrl;", "Ljava/util/Locale;",
        "Ljava/util/TimeZone;", NULL
    };
    static const char *const preferences[] = {
        "Landroidx/preference/Preference;", "Landroidx/preference/PreferenceGroup;",
        "Landroidx/preference/PreferenceScreen;", "Landroidx/preference/PreferenceCategory;",
        "Landroidx/preference/EditTextPreference;", "Landroidx/preference/ListPreference;",
        "Landroidx/preference/CheckBoxPreference;", "Landroidx/preference/SwitchPreference;",
        "Landroidx/preference/SwitchPreferenceCompat;", NULL
    };
    static const char *const contexts[] = {
        "Landroid/content/Context;", "Landroid/content/ContextWrapper;",
        "Landroid/app/Application;", "Landroid/app/Activity;",
        "Landroid/app/Service;", "Landroidx/preference/PreferenceScreen;", NULL
    };
    static const char *const json_elements[] = {
        "Lkotlinx/serialization/json/JsonElement;",
        "Lkotlinx/serialization/json/JsonObject;",
        "Lkotlinx/serialization/json/JsonArray;",
        "Lkotlinx/serialization/json/JsonPrimitive;",
        "Lkotlinx/serialization/json/JsonNull;", NULL
    };

    if (strcmp(target, "Ljava/io/Closeable;") == 0 || strcmp(target, "Ljava/lang/AutoCloseable;") == 0) {
        if (dv_name_in(source, closeables)) return 1;
        if (strncmp(source, "Ljava/io/", 9) == 0 &&
            (strstr(source, "Stream;") || strstr(source, "Reader;") || strstr(source, "Writer;"))) return 1;
        if (strncmp(source, "Ljava/util/zip/", 15) == 0) return 1;
        return 0;
    }
    if (strcmp(target, "Ljava/lang/Iterable;") == 0) {
        if (strcmp(source, "Lkotlin/collections/ArrayDeque;") == 0) return 1;
        if (dv_name_in(source, iterables)) return 1;
        if (strstr(source, "kotlin/sequences/") != NULL) return 1;
        return 0;
    }
    if (strcmp(target, "Ljava/util/Collection;") == 0) {
        return dv_name_in(source, collections) || dv_name_in(source, sets) || dv_name_in(source, lists);
    }
    if (strcmp(target, "Ljava/util/List;") == 0) {
        return dv_name_in(source, lists) || strcmp(source, "Lkotlin/collections/ArrayDeque;") == 0;
    }
    if (strcmp(target, "Ljava/util/Set;") == 0) return dv_name_in(source, sets);
    if (strcmp(target, "Ljava/util/Map;") == 0) return dv_name_in(source, maps);
    if (strcmp(target, "Ljava/util/Map$Entry;") == 0) {
        return strcmp(source, "Ljava/util/HashMap$Node;") == 0 ||
               strcmp(source, "Ljava/util/LinkedHashMap$Entry;") == 0 ||
               strcmp(source, "Ljava/util/AbstractMap$SimpleEntry;") == 0;
    }
    if (strcmp(target, "Ljava/lang/Number;") == 0) return dv_name_in(source, numbers);
    if (strcmp(target, "Ljava/lang/Comparable;") == 0) return dv_name_in(source, comparable);
    if (strcmp(target, "Ljava/io/Serializable;") == 0) {
        if (dv_name_in(source, serializables)) return 1;
        if (exception_like(source)) return 1;
        return 0;
    }
    if (strcmp(target, "Ljava/lang/CharSequence;") == 0) {
        return strcmp(source, "Ljava/lang/String;") == 0 ||
               strcmp(source, "Ljava/lang/StringBuilder;") == 0 ||
               strcmp(source, "Ljava/lang/StringBuffer;") == 0;
    }
    if (strcmp(target, "Ljava/lang/Appendable;") == 0) {
        return strcmp(source, "Ljava/lang/StringBuilder;") == 0 ||
               strcmp(source, "Ljava/lang/StringBuffer;") == 0 ||
               strcmp(source, "Ljava/io/Writer;") == 0 ||
               strcmp(source, "Ljava/io/PrintWriter;") == 0 ||
               strcmp(source, "Ljava/io/StringWriter;") == 0;
    }
    if (strcmp(target, "Landroidx/preference/Preference;") == 0) return dv_name_in(source, preferences);
    if (strcmp(target, "Landroidx/preference/PreferenceGroup;") == 0) {
        return strcmp(source, "Landroidx/preference/PreferenceScreen;") == 0 ||
               strcmp(source, "Landroidx/preference/PreferenceCategory;") == 0;
    }
    if (strcmp(target, "Landroid/content/Context;") == 0) return dv_name_in(source, contexts);
    if (strcmp(target, "Landroid/view/View;") == 0) {
        return strcmp(source, "Landroid/widget/TextView;") == 0 ||
               strcmp(source, "Landroid/widget/Button;") == 0 ||
               strcmp(source, "Landroid/widget/LinearLayout;") == 0 ||
               strcmp(source, "Landroid/widget/FrameLayout;") == 0 ||
               strcmp(source, "Landroid/view/ViewGroup;") == 0;
    }
    if (strcmp(target, "Lorg/jsoup/nodes/Node;") == 0) {
        return strcmp(source, "Lorg/jsoup/nodes/Element;") == 0 ||
               strcmp(source, "Lorg/jsoup/nodes/Document;") == 0 ||
               strcmp(source, "Lorg/jsoup/nodes/TextNode;") == 0;
    }
    if (strcmp(target, "Lorg/jsoup/nodes/Element;") == 0) {
        return strcmp(source, "Lorg/jsoup/nodes/Document;") == 0;
    }
    if (strcmp(target, "Lokhttp3/RequestBody;") == 0) {
        return strcmp(source, "Lokhttp3/FormBody;") == 0 ||
               strcmp(source, "Lokhttp3/MultipartBody;") == 0;
    }
    if (strcmp(target, "Lokio/Source;") == 0) {
        return strcmp(source, "Lokio/BufferedSource;") == 0 ||
               strcmp(source, "Lokio/RealBufferedSource;") == 0 ||
               strcmp(source, "Lokio/Buffer;") == 0;
    }
    if (strcmp(target, "Lokio/Sink;") == 0) {
        return strcmp(source, "Lokio/BufferedSink;") == 0 ||
               strcmp(source, "Lokio/RealBufferedSink;") == 0 ||
               strcmp(source, "Lokio/Buffer;") == 0;
    }
    if (strcmp(target, "Lokio/BufferedSource;") == 0) {
        return strcmp(source, "Lokio/RealBufferedSource;") == 0 || strcmp(source, "Lokio/Buffer;") == 0;
    }
    if (strcmp(target, "Lokio/BufferedSink;") == 0) {
        return strcmp(source, "Lokio/RealBufferedSink;") == 0 || strcmp(source, "Lokio/Buffer;") == 0;
    }
    if (strcmp(target, "Lkotlinx/serialization/StringFormat;") == 0 ||
        strcmp(target, "Lkotlinx/serialization/SerialFormat;") == 0) {
        return strcmp(source, "Lkotlinx/serialization/json/Json;") == 0;
    }
    if (strcmp(target, "Lkotlinx/serialization/json/JsonElement;") == 0) {
        return dv_name_in(source, json_elements);
    }
    if (strcmp(target, "Lkotlinx/serialization/descriptors/SerialDescriptor;") == 0) {
        return strcmp(source, "Lkotlinx/serialization/internal/PluginGeneratedSerialDescriptor;") == 0;
    }
    if (strcmp(target, "Lkotlinx/serialization/KSerializer;") == 0) {
        return strstr(source, "kotlinx/serialization/internal/") != NULL &&
               strstr(source, "Serializer;") != NULL;
    }
    return 0;
}

int vm_is_assignable(dv_vm *vm, const char *source, const char *target) {
    if (!source || !target) return 0;
    if (strcmp(source, target) == 0) return 1;
    if (strcmp(target, "Ljava/lang/Object;") == 0) return 1;
    if (source[0] == '[') {
        if (target[0] == '[') {
            if (strcmp(source, target) == 0) return 1;
            if (strcmp(target, "[Ljava/lang/Object;") == 0 && source[1] == 'L') return 1;
            return 0;
        }
        return strcmp(target, "Ljava/lang/Cloneable;") == 0 ||
               strcmp(target, "Ljava/io/Serializable;") == 0;
    }
    if (target[0] == '[') return 0;
    if (strcmp(source, "Ljava/lang/String;") == 0) {
        if (strcmp(target, "Ljava/lang/CharSequence;") == 0 ||
            strcmp(target, "Ljava/lang/Comparable;") == 0 ||
            strcmp(target, "Ljava/io/Serializable;") == 0) {
            return 1;
        }
    }
    if (exception_like(source) &&
        (strcmp(target, "Ljava/lang/Throwable;") == 0 ||
         strcmp(target, "Ljava/lang/Exception;") == 0 ||
         strcmp(target, "Ljava/lang/RuntimeException;") == 0 ||
         strcmp(target, "Ljava/lang/Error;") == 0)) {
        return 1;
    }
    str_list queue = {0};
    str_list seen = {0};
    str_list_add(&queue, source);
    int found = 0;
    for (int head = 0; head < queue.count && !found; head++) {
        const char *current = queue.items[head];
        if (str_list_contains(&seen, current)) continue;
        str_list_add(&seen, current);
        if (strcmp(current, target) == 0) {
            found = 1;
            break;
        }
        dv_dex *dex = NULL;
        int cidx = -1;
        if (!vm_find_class_desc(vm, current, &dex, &cidx)) continue;
        const char *sup = dex_class_super_desc(dex, cidx);
        if (sup) str_list_add(&queue, sup);
        int icount = dex_class_interface_count(dex, cidx);
        for (int i = 0; i < icount; i++) {
            const char *iface = dex_class_interface_desc(dex, cidx, i);
            if (iface) str_list_add(&queue, iface);
        }
    }
    str_list_free(&queue);
    str_list_free(&seen);
    if (found) return 1;
    return dv_native_assignable(source, target);
}

/* ------------------------------------------------------------------------- */
/* Class initialization                                                      */
/* ------------------------------------------------------------------------- */

static dv_clinit_state *clinit_state_get(dv_vm *vm, const char *desc, int create) {
    for (dv_clinit_state *state = vm->clinits; state; state = state->next) {
        if (strcmp(state->desc, desc) == 0) return state;
    }
    if (!create) return NULL;
    dv_clinit_state *state = (dv_clinit_state *)calloc(1, sizeof(dv_clinit_state));
    if (!state) return NULL;
    state->desc = dv_strdup(desc);
    if (!state->desc) {
        free(state);
        return NULL;
    }
    state->state = 0;
    state->next = vm->clinits;
    vm->clinits = state;
    return state;
}

int vm_ensure_class_init(dv_vm *vm, const char *class_desc) {
    dv_dex *dex = NULL;
    int cidx = -1;
    const char *found = vm_find_class_desc(vm, class_desc, &dex, &cidx);
    if (!found) return DV_OK;
    dv_clinit_state *state = clinit_state_get(vm, found, 1);
    if (!state) return DV_ERR_OUT_OF_MEMORY;
    if (state->state != 0) return DV_OK;
    state->state = 1;
    uint32_t flags = 0, code = 0, midx = 0;
    if (dex_class_find_declared_method(dex, cidx, "<clinit>", "()V", &flags, &code, &midx) &&
        code != 0) {
        dv_value out;
        memset(&out, 0, sizeof(out));
        out.kind = DV_KIND_VOID;
        int rc = vm_execute_method(vm, dex, found, midx, flags, code, 0, NULL, 0, &out);
        if (rc != DV_OK) {
            state->state = 0;
            return rc;
        }
    }
    state->state = 2;
    return DV_OK;
}

/* ------------------------------------------------------------------------- */
/* Method resolution and dispatch                                            */
/* ------------------------------------------------------------------------- */

typedef struct {
    dv_dex *dex;
    const char *declaring_class;
    uint32_t method_idx;
    uint32_t flags;
    uint32_t code_off;
} resolved_method;

/* Compares the parameter lists of two method signatures, ignoring return types. */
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

/* Counts the explicit parameters of a method descriptor, -1 when malformed. */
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

/* Prefers object/array returns, then other non-void returns, then void. */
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

/* Looks up `name` in one DEX class.
 * Returns 1 and fills `out` when an executable method is found: the exact signature first,
 * then a bridge/covariant candidate with the same parameter list and another return type.
 * `*out_declared_non_executable` is set when the exact signature exists without a body. */
static int dex_lookup_in_class(dv_dex *dex, int cidx, const char *declaring_class,
                               const char *name, const char *sig, resolved_method *out,
                               int *out_declared_non_executable) {
    if (out_declared_non_executable) *out_declared_non_executable = 0;
    uint32_t flags = 0, code = 0, midx = 0;
    if (dex_class_find_declared_method(dex, cidx, name, sig, &flags, &code, &midx)) {
        if (method_is_executable(flags, code)) {
            out->dex = dex;
            out->declaring_class = declaring_class;
            out->method_idx = midx;
            out->flags = flags;
            out->code_off = code;
            return 1;
        }
        if (out_declared_non_executable) *out_declared_non_executable = 1;
    }
    dv_class_data *cd = dex_get_class_data(dex, cidx);
    if (!cd) return 0;
    for (int list = 0; list < 2; list++) {
        dv_encoded_method *methods = list == 0 ? cd->direct : cd->virtual_methods;
        uint32_t count = list == 0 ? cd->direct_count : cd->virtual_count;
        for (uint32_t i = 0; i < count; i++) {
            uint32_t candidate_idx = methods[i].method_idx;
            const char *mname = dex_method_name(dex, candidate_idx);
            if (!mname || strcmp(mname, name) != 0) continue;
            const char *msig = dex_method_signature(dex, candidate_idx);
            if (!msig || strcmp(msig, sig) == 0) continue;
            if (!sig_same_params(msig, sig)) continue;
            if (!method_is_executable(methods[i].access_flags, methods[i].code_off)) continue;
            out->dex = dex;
            out->declaring_class = declaring_class;
            out->method_idx = candidate_idx;
            out->flags = methods[i].access_flags;
            out->code_off = methods[i].code_off;
            return 1;
        }
    }
    return 0;
}

/* Resolution order:
 *  (a) runtime class and DEX superclass chain (exact signature);
 *  (b) bridge/covariant method in the same DEX classes;
 *  (c) implemented interfaces, transitively: DEX default methods first, then native
 *      interface handlers;
 *  (d) native handler registered for the nearest native superclass (java.lang.Object,
 *      library base classes such as the HTTP source base);
 *  (e) default handler with the most specific unregistered owner (an interface is
 *      preferred over java.lang.Object).
 * The superclass walk never stops on a native class before interfaces were inspected. */
static int resolve_method(dv_vm *vm, const char *start_class, const char *name,
                          const char *sig, resolved_method *out, char **out_native) {
    *out_native = NULL;
    if (!vm || !start_class || !name || !sig) return 0;
    str_list interfaces = {0};
    str_list seen = {0};
    str_list iface_seen = {0};
    char *current = dv_strdup(start_class);
    char *native_super = NULL;
    char *native_iface = NULL;
    char *dex_decl = NULL;
    char *unregistered_super = NULL;
    char *unregistered_iface = NULL;
    int result = 0;

    /* (a)/(b): runtime class and its DEX superclass chain. */
    for (int depth = 0; depth < 128 && current; depth++) {
        if (str_list_contains(&seen, current)) break;
        str_list_add(&seen, current);
        dv_dex *dex = NULL;
        int cidx = -1;
        const char *found = vm_find_class_desc(vm, current, &dex, &cidx);
        if (found) {
            int declared_only = 0;
            if (dex_lookup_in_class(dex, cidx, found, name, sig, out, &declared_only)) {
                result = 1;
                goto done;
            }
            if (declared_only && !dex_decl) dex_decl = dv_strdup(found);
            int icount = dex_class_interface_count(dex, cidx);
            for (int i = 0; i < icount; i++) {
                const char *iface = dex_class_interface_desc(dex, cidx, i);
                if (iface) str_list_add(&interfaces, iface);
            }
            const char *sup = dex_class_super_desc(dex, cidx);
            free(current);
            current = sup ? dv_strdup(sup) : NULL;
            continue;
        }
        dv_native_handler handler = NULL;
        void *ctx = NULL;
        if (vm_find_native(vm, current, &handler, &ctx)) {
            if (!native_super) native_super = dv_strdup(current);
        } else if (!unregistered_super) {
            unregistered_super = dv_strdup(current);
        }
        free(current);
        current = NULL;
        break;
    }

    /* (c): implemented interfaces, transitively. */
    for (int head = 0; head < interfaces.count && result == 0; head++) {
        const char *iface = interfaces.items[head];
        if (!iface || str_list_contains(&iface_seen, iface)) continue;
        str_list_add(&iface_seen, iface);
        dv_dex *idex = NULL;
        int icidx = -1;
        const char *ifound = vm_find_class_desc(vm, iface, &idex, &icidx);
        if (ifound) {
            int declared_only = 0;
            if (dex_lookup_in_class(idex, icidx, ifound, name, sig, out, &declared_only)) {
                result = 1;
                break;
            }
            if (declared_only && !dex_decl) dex_decl = dv_strdup(ifound);
            int supers = dex_class_interface_count(idex, icidx);
            for (int j = 0; j < supers; j++) {
                const char *super_iface = dex_class_interface_desc(idex, icidx, j);
                if (super_iface) str_list_add(&interfaces, super_iface);
            }
            continue;
        }
        dv_native_handler handler = NULL;
        void *ctx = NULL;
        if (vm_find_native(vm, iface, &handler, &ctx)) {
            if (!native_iface) native_iface = dv_strdup(iface);
        } else if (!unregistered_iface) {
            unregistered_iface = dv_strdup(iface);
        }
    }

    if (result == 0) {
        const char *chosen = NULL;
        if (native_iface) chosen = native_iface;                  /* (c) native interface handler */
        else if (native_super) chosen = native_super;             /* (d) native superclass handler */
        else if (dex_decl) chosen = dex_decl;                     /* declaration without body */
        else if (unregistered_iface) chosen = unregistered_iface; /* (e) most specific owner */
        else if (unregistered_super) chosen = unregistered_super;
        else chosen = start_class;
        if (native_iface || native_super || dex_decl || vm->default_handler) {
            *out_native = dv_strdup(chosen);
            result = 2;
        }
    }

done:
    free(current);
    free(native_super);
    free(native_iface);
    free(dex_decl);
    free(unregistered_super);
    free(unregistered_iface);
    str_list_free(&interfaces);
    str_list_free(&seen);
    str_list_free(&iface_seen);
    return result;
}

int vm_invoke_dispatch(dv_vm *vm, const char *start_class, const char *name,
                       const char *sig, uint32_t receiver, const dv_value *args,
                       int argc, dv_value *out) {
    if (!vm || !start_class || !name || !sig) return DV_ERR_INVALID_ARGUMENT;
    resolved_method method;
    memset(&method, 0, sizeof(method));
    char *native_desc = NULL;
    int kind = resolve_method(vm, start_class, name, sig, &method, &native_desc);
    int rc = DV_OK;
    if (kind == 1) {
        if (method.flags & DV_ACC_STATIC) {
            rc = vm_ensure_class_init(vm, method.declaring_class);
            if (rc != DV_OK) {
                free(native_desc);
                return rc;
            }
        }
        rc = vm_execute_method(vm, method.dex, method.declaring_class, method.method_idx,
                               method.flags, method.code_off, receiver, args, argc, out);
    } else if (kind == 2 && native_desc) {
        rc = vm_native_dispatch(vm, native_desc, name, sig, receiver, args, argc, out);
    } else {
        rc = vm_raise_message(vm, "Methode introuvable : %s->%s%s", start_class, name, sig);
    }
    free(native_desc);
    return rc;
}

/* ------------------------------------------------------------------------- */
/* VM lifecycle                                                              */
/* ------------------------------------------------------------------------- */

DV_API int dv_vm_create(const dv_vm_config *config, dv_vm **out_vm, char *err, size_t err_len) {
    clear_error_buffer(err, err_len);
    if (out_vm) *out_vm = NULL;
    if (!out_vm) return DV_ERR_INVALID_ARGUMENT;
    dv_vm *vm = (dv_vm *)calloc(1, sizeof(dv_vm));
    if (!vm) return DV_ERR_OUT_OF_MEMORY;
    vm->heap_cap = 64;
    vm->heap = (dv_obj **)calloc(vm->heap_cap, sizeof(dv_obj *));
    if (!vm->heap) {
        free(vm);
        return DV_ERR_OUT_OF_MEMORY;
    }
    if (config) {
        vm->default_handler = config->handler;
        vm->default_ctx = config->ctx;
    }
    *out_vm = vm;
    return DV_OK;
}

DV_API void dv_vm_destroy(dv_vm *vm) {
    if (!vm) return;
    if (vm->heap) {
        for (uint32_t i = 1; i <= vm->heap_count; i++) {
            dv_obj *obj = vm->heap[i];
            if (!obj) continue;
            dv_field *field = obj->fields;
            while (field) {
                dv_field *next = field->next;
                free(field->name);
                free(field);
                field = next;
            }
            free(obj->string);
            free(obj->elements);
            free(obj->bytes);
            free(obj->class_desc);
            free(obj);
        }
        free(vm->heap);
    }
    dv_static_field *sf = vm->statics;
    while (sf) {
        dv_static_field *next = sf->next;
        free(sf->key);
        free(sf);
        sf = next;
    }
    dv_clinit_state *cs = vm->clinits;
    while (cs) {
        dv_clinit_state *next = cs->next;
        free(cs->desc);
        free(cs);
        cs = next;
    }
    for (int i = 0; i < vm->native_count; i++) {
        free(vm->natives[i].desc);
    }
    free(vm->natives);
    free(vm->dexes);
    free(vm->exception_message);
    free(vm);
}

DV_API int dv_vm_add_dex(dv_vm *vm, const dv_dex *dex, char *err, size_t err_len) {
    clear_error_buffer(err, err_len);
    if (!vm || !dex) return DV_ERR_INVALID_ARGUMENT;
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

/* ------------------------------------------------------------------------- */
/* Public invocation and construction                                        */
/* ------------------------------------------------------------------------- */

static int public_invoke(dv_vm *vm, const char *start_class, const char *name,
                         const char *sig, uint32_t receiver, const dv_value *args,
                         int argc, dv_value *out, char *err, size_t err_len) {
    clear_error_buffer(err, err_len);
    if (!vm || !start_class || !name || !sig || argc < 0) return DV_ERR_INVALID_ARGUMENT;
    if (argc > 0 && !args) return DV_ERR_INVALID_ARGUMENT;
    if (receiver != 0 && !vm_heap_get(vm, receiver)) return DV_ERR_INVALID_ARGUMENT;
    dv_value local;
    memset(&local, 0, sizeof(local));
    local.kind = DV_KIND_VOID;
    dv_value *target = out ? out : &local;
    memset(target, 0, sizeof(*target));
    target->kind = DV_KIND_VOID;
    /* A top-level invocation always starts and ends with a clean exception state so a
     * failed call (missing shim, unresolved method) never poisons the following ones. */
    vm_clear_exception(vm);
    int rc = vm_invoke_dispatch(vm, start_class, name, sig, receiver, args, argc, target);
    if (rc != DV_OK) {
        copy_vm_error(vm, err, err_len);
        vm_clear_exception(vm);
        return rc == DV_ERR_OUT_OF_MEMORY ? rc : DV_ERR_EXCEPTION;
    }
    if (vm->has_exception) vm_clear_exception(vm);
    return DV_OK;
}

DV_API int dv_vm_invoke_ref(dv_vm *vm, uint32_t receiver, const char *method_name,
                            const char *method_sig, const dv_value *args, int argc,
                            dv_value *out, char *err, size_t err_len) {
    clear_error_buffer(err, err_len);
    if (!vm || !method_name || !method_sig) return DV_ERR_INVALID_ARGUMENT;
    if (receiver == 0 || !vm_heap_get(vm, receiver)) {
        if (err && err_len) snprintf(err, err_len, "Reference d'objet invalide.");
        return DV_ERR_INVALID_ARGUMENT;
    }
    const char *start = dv_ref_class(vm, receiver);
    if (!start) return DV_ERR_INVALID_ARGUMENT;
    return public_invoke(vm, start, method_name, method_sig, receiver, args, argc, out, err, err_len);
}

DV_API int dv_vm_invoke(dv_vm *vm, const char *class_desc, const char *method_name,
                        const char *method_sig, uint32_t receiver, const dv_value *args,
                        int argc, dv_value *out, char *err, size_t err_len) {
    clear_error_buffer(err, err_len);
    if (!vm || !method_name || !method_sig) return DV_ERR_INVALID_ARGUMENT;
    if (receiver != 0) {
        if (!vm_heap_get(vm, receiver)) return DV_ERR_INVALID_ARGUMENT;
        const char *start = dv_ref_class(vm, receiver);
        if (!start) return DV_ERR_INVALID_ARGUMENT;
        return public_invoke(vm, start, method_name, method_sig, receiver, args, argc, out, err, err_len);
    }
    if (!class_desc) return DV_ERR_INVALID_ARGUMENT;
    return public_invoke(vm, class_desc, method_name, method_sig, 0, args, argc, out, err, err_len);
}

DV_API int dv_vm_static_invoke(dv_vm *vm, const char *class_desc, const char *method_name,
                               const char *method_sig, const dv_value *args, int argc,
                               dv_value *out, char *err, size_t err_len) {
    clear_error_buffer(err, err_len);
    if (!vm || !class_desc) return DV_ERR_INVALID_ARGUMENT;
    return public_invoke(vm, class_desc, method_name, method_sig, 0, args, argc, out, err, err_len);
}

/* Copies the best executable signature of `name` with `argc` parameters declared by one
 * DEX class. Returns 1 when written, 0 when absent, -1 when `out_sig` is too small. */
static int dex_copy_arity_signature(dv_dex *dex, int cidx, const char *name, int argc,
                                    char *out_sig, size_t out_len) {
    dv_class_data *cd = dex_get_class_data(dex, cidx);
    if (!cd) return 0;
    const char *best = NULL;
    int best_score = -1;
    for (int list = 0; list < 2; list++) {
        dv_encoded_method *methods = list == 0 ? cd->direct : cd->virtual_methods;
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

DV_API int dv_vm_resolve_signature(dv_vm *vm, uint32_t receiver, const char *method_name,
                                   int argc, char *out_sig, size_t out_len) {
    if (!vm || !method_name || argc < 0 || !out_sig || out_len == 0) return DV_ERR_INVALID_ARGUMENT;
    out_sig[0] = 0;
    dv_obj *obj = vm_heap_get(vm, receiver);
    if (!obj || !obj->class_desc) return DV_ERR_INVALID_ARGUMENT;
    str_list interfaces = {0};
    str_list seen = {0};
    str_list iface_seen = {0};
    char *current = dv_strdup(obj->class_desc);
    int rc = DV_ERR_NOT_FOUND;

    /* Runtime class, then DEX superclasses. */
    for (int depth = 0; depth < 128 && current; depth++) {
        if (str_list_contains(&seen, current)) break;
        str_list_add(&seen, current);
        dv_dex *dex = NULL;
        int cidx = -1;
        const char *desc = vm_find_class_desc(vm, current, &dex, &cidx);
        if (!desc) break;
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
            if (iface) str_list_add(&interfaces, iface);
        }
        const char *sup = dex_class_super_desc(dex, cidx);
        free(current);
        current = sup ? dv_strdup(sup) : NULL;
    }

    /* Implemented interfaces, transitively. */
    for (int head = 0; head < interfaces.count; head++) {
        const char *iface = interfaces.items[head];
        if (!iface || str_list_contains(&iface_seen, iface)) continue;
        str_list_add(&iface_seen, iface);
        dv_dex *idex = NULL;
        int icidx = -1;
        const char *idesc = vm_find_class_desc(vm, iface, &idex, &icidx);
        if (!idesc) continue;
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
            if (super_iface) str_list_add(&interfaces, super_iface);
        }
    }

finish:
    free(current);
    str_list_free(&interfaces);
    str_list_free(&seen);
    str_list_free(&iface_seen);
    return rc;
}

DV_API int dv_vm_new_instance(dv_vm *vm, const char *class_desc, uint32_t *out_ref,
                              char *err, size_t err_len) {
    clear_error_buffer(err, err_len);
    if (out_ref) *out_ref = 0;
    if (!vm || !class_desc || !out_ref) return DV_ERR_INVALID_ARGUMENT;
    uint32_t ref = dv_new_object(vm, class_desc);
    if (ref == 0) {
        if (err && err_len) snprintf(err, err_len, "Memoire insuffisante.");
        return DV_ERR_OUT_OF_MEMORY;
    }
    dv_dex *dex = NULL;
    int cidx = -1;
    const char *found = vm_find_class_desc(vm, class_desc, &dex, &cidx);
    if (found) {
        int rc = vm_ensure_class_init(vm, found);
        if (rc != DV_OK) {
            copy_vm_error(vm, err, err_len);
            vm_clear_exception(vm);
            return rc == DV_ERR_OUT_OF_MEMORY ? rc : DV_ERR_EXCEPTION;
        }
        dv_value out;
        memset(&out, 0, sizeof(out));
        out.kind = DV_KIND_VOID;
        rc = vm_invoke_dispatch(vm, found, "<init>", "()V", ref, NULL, 0, &out);
        if (rc != DV_OK) {
            copy_vm_error(vm, err, err_len);
            vm_clear_exception(vm);
            return rc == DV_ERR_OUT_OF_MEMORY ? rc : DV_ERR_EXCEPTION;
        }
    } else {
        dv_native_handler handler = NULL;
        void *ctx = NULL;
        if (vm_find_native(vm, class_desc, &handler, &ctx)) {
            dv_value out;
            memset(&out, 0, sizeof(out));
            out.kind = DV_KIND_VOID;
            int rc = vm_native_dispatch(vm, class_desc, "<init>", "()V", ref, NULL, 0, &out);
            if (rc != DV_OK) {
                copy_vm_error(vm, err, err_len);
                vm_clear_exception(vm);
                return DV_ERR_EXCEPTION;
            }
        }
    }
    *out_ref = ref;
    return DV_OK;
}
