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
    dv_encoded_method *direct_methods;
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

#endif /* DALVIK_INTERNAL_H */
