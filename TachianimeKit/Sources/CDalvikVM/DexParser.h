/* Internal declarations shared by the DEX parser (DexParser.c) and the Dalvik VM. */
#ifndef DALVIK_INTERNAL_H
#define DALVIK_INTERNAL_H

#include "CDalvikVM.h"

#include <math.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct dv_encoded_method {
    uint32_t method_idx;
    uint32_t access_flags;
    uint32_t code_off;
} dv_encoded_method;

typedef struct dv_class_data {
    uint32_t direct_count;
    dv_encoded_method *direct;
    uint32_t virtual_count;
    dv_encoded_method *virtual_methods;
} dv_class_data;

struct dv_dex {
    const uint8_t *data;
    size_t size;
    uint32_t string_ids_size;
    const uint8_t *string_ids;
    uint32_t type_ids_size;
    const uint8_t *type_ids;
    uint32_t proto_ids_size;
    const uint8_t *proto_ids;
    uint32_t field_ids_size;
    const uint8_t *field_ids;
    uint32_t method_ids_size;
    const uint8_t *method_ids;
    uint32_t class_defs_size;
    const uint8_t *class_defs;
    char **strings;
    char **method_sigs;
    dv_class_data *class_data;
    uint8_t *class_data_ready;
};

/* ---------------- Heap objects ---------------- */

enum {
    DV_OBJ_STRING = 1,
    DV_OBJ_ARRAY = 2,
    DV_OBJ_INSTANCE = 3
};

typedef struct dv_field {
    char *name;
    dv_value value;
    struct dv_field *next;
} dv_field;

typedef struct dv_obj {
    int kind;
    char *class_desc;
    char *string;
    int32_t array_kind;
    uint32_t array_len;
    dv_value *elements;
    uint8_t *bytes;
    dv_field *fields;
} dv_obj;

typedef struct dv_native_class {
    char *desc;
    dv_native_handler handler;
    void *ctx;
} dv_native_class;

typedef struct dv_static_field {
    char *key;
    dv_value value;
    struct dv_static_field *next;
} dv_static_field;

typedef struct dv_clinit_state {
    char *desc;
    int state; /* 0 pending, 1 running, 2 done */
    struct dv_clinit_state *next;
} dv_clinit_state;

struct dv_vm {
    dv_native_handler default_handler;
    void *default_ctx;
    dv_native_class *natives;
    int native_count;
    int native_cap;
    dv_dex **dexes;
    int dex_count;
    int dex_cap;
    dv_obj **heap;
    uint32_t heap_count;
    uint32_t heap_cap;
    int has_exception;
    uint32_t exception_ref;
    char *exception_message;
    dv_static_field *statics;
    dv_clinit_state *clinits;
    int call_depth;
};

/* ---------------- DEX helpers (DexParser.c) ---------------- */

const char *dex_string(const dv_dex *dex, uint32_t idx);
const char *dex_type_desc(const dv_dex *dex, uint32_t type_idx);
int dex_find_class_index(const dv_dex *dex, const char *desc);
const char *dex_class_descriptor_at(const dv_dex *dex, int class_index);
const char *dex_class_super_desc(const dv_dex *dex, int class_index);
int dex_class_flags(const dv_dex *dex, int class_index);
int dex_class_interface_count(const dv_dex *dex, int class_index);
const char *dex_class_interface_desc(const dv_dex *dex, int class_index, int iface_index);
const char *dex_class_source_file(const dv_dex *dex, int class_index);
const char *dex_method_class_desc(const dv_dex *dex, uint32_t method_idx);
const char *dex_method_name(const dv_dex *dex, uint32_t method_idx);
uint32_t dex_method_proto_idx(const dv_dex *dex, uint32_t method_idx);
const char *dex_method_signature(const dv_dex *dex, uint32_t method_idx);
const char *dex_field_class_desc(const dv_dex *dex, uint32_t field_idx);
const char *dex_field_name(const dv_dex *dex, uint32_t field_idx);
const char *dex_field_type_desc(const dv_dex *dex, uint32_t field_idx);
dv_class_data *dex_get_class_data(dv_dex *dex, int class_index);
int dex_class_find_declared_method(dv_dex *dex, int class_index, const char *name,
                                   const char *sig, uint32_t *out_flags,
                                   uint32_t *out_code_off, uint32_t *out_method_idx);
int dex_proto_param_count(const dv_dex *dex, uint32_t proto_idx);
const char *dex_proto_param_desc(const dv_dex *dex, uint32_t proto_idx, int index);
const char *dex_proto_return_desc(const dv_dex *dex, uint32_t proto_idx);
const char *dex_method_return_desc(const dv_dex *dex, uint32_t method_idx);

/* LEB128 readers bounded by `size`. Return 1 on success, 0 on malformed input. */
int dex_read_uleb128(const uint8_t *data, size_t size, size_t *pos, uint32_t *out);
int dex_read_uleb128p1(const uint8_t *data, size_t size, size_t *pos, int32_t *out);
int dex_read_sleb128(const uint8_t *data, size_t size, size_t *pos, int32_t *out);

/* code_item and encoded_array_item helpers (pure parser side). */
int dex_read_code_item(const dv_dex *dex, uint32_t code_off, dv_code_item *out);
int dex_parse_encoded_array(const dv_dex *dex, uint32_t offset,
                            dv_encoded_value_visitor visitor, void *ctx,
                            uint32_t *out_count);
int dex_parse_encoded_value(const dv_dex *dex, uint32_t offset, dv_encoded_value *out);
uint32_t dex_class_static_values_off(const dv_dex *dex, int class_index);

/* ---------------- VM helpers (DalvikVM.c) ---------------- */

dv_obj *vm_heap_get(dv_vm *vm, uint32_t ref);
int vm_raise_message(dv_vm *vm, const char *fmt, ...);
int vm_raise_ref(dv_vm *vm, uint32_t ref);
void vm_clear_exception(dv_vm *vm);
int vm_find_native(dv_vm *vm, const char *desc, dv_native_handler *handler, void **ctx);
int vm_native_dispatch(dv_vm *vm, const char *class_desc, const char *name,
                       const char *sig, uint32_t receiver, const dv_value *args,
                       int argc, dv_value *out);
int vm_invoke_dispatch(dv_vm *vm, const char *start_class, const char *name,
                       const char *sig, uint32_t receiver, const dv_value *args,
                       int argc, dv_value *out);
int vm_ensure_class_init(dv_vm *vm, const char *class_desc);
uint32_t vm_alloc_array(dv_vm *vm, const char *class_desc, int32_t kind, uint32_t length);
const char *vm_find_class_desc(dv_vm *vm, const char *desc, dv_dex **out_dex, int *out_index);
int vm_is_assignable(dv_vm *vm, const char *source, const char *target);
int vm_static_get(dv_vm *vm, const char *class_desc, const char *name,
                  const char *type_desc, dv_value *out);
int vm_static_set(dv_vm *vm, const char *class_desc, const char *name,
                  const char *type_desc, dv_value value);
int vm_execute_method(dv_vm *vm, dv_dex *dex, const char *declaring_class,
                      uint32_t method_idx, uint32_t access_flags, uint32_t code_off,
                      uint32_t receiver, const dv_value *args, int argc, dv_value *out);
uint32_t vm_new_string_object(dv_vm *vm, const char *utf8);
int vm_obj_field_get(dv_vm *vm, uint32_t ref, const char *name, dv_value *out);
int vm_obj_field_set(dv_vm *vm, uint32_t ref, const char *name, dv_value value);
int vm_kind_for_type_desc(const char *type_desc);

#endif /* DALVIK_INTERNAL_H */
