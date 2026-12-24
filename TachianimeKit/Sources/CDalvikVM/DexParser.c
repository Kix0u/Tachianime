#include "DexParser.h"

/* ------------------------------------------------------------------------- */
/* Binary helpers                                                            */
/* ------------------------------------------------------------------------- */

static uint16_t rd_u2(const uint8_t *p) {
    return (uint16_t)((uint16_t)p[0] | ((uint16_t)p[1] << 8));
}

static uint32_t rd_u4(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static int range_ok(const dv_dex *dex, uint64_t off, uint64_t len) {
    return off <= dex->size && len <= (uint64_t)dex->size - off;
}

static void set_error(char *err, size_t err_len, const char *message) {
    if (err && err_len) {
        snprintf(err, err_len, "%s", message);
    }
}

typedef struct {
    const uint8_t *data;
    size_t size;
    size_t pos;
} dex_cursor;

static int validate_dex_payload(dv_dex *dex, char *err, size_t err_len);
static int check_type_list(const dv_dex *dex, uint32_t off, uint32_t *out_count);

/* Unsigned LEB128 with strict 32-bit bounds (5th byte carries 4 usable bits). */
static int cur_uleb(dex_cursor *c, uint32_t *out) {
    uint32_t result = 0;
    for (int i = 0; i < 5; i++) {
        if (c->pos >= c->size) return 0;
        uint8_t b = c->data[c->pos++];
        if (i == 4 && (b & 0xF0) != 0) return 0;
        result |= (uint32_t)(b & 0x7f) << (7 * i);
        if ((b & 0x80) == 0) {
            *out = result;
            return 1;
        }
    }
    return 0;
}

/* Signed LEB128 encoded on at most 5 bytes (32-bit signed result). */
static int cur_sleb(dex_cursor *c, int32_t *out) {
    uint32_t result = 0;
    int shift = 0;
    for (int i = 0; i < 5; i++) {
        if (c->pos >= c->size) return 0;
        uint8_t b = c->data[c->pos++];
        if (i == 4) {
            if ((b & 0x80) != 0) return 0;
            uint8_t upper = (uint8_t)(b & 0x70);
            int negative = (b & 0x08) != 0;
            if ((negative && upper != 0x70) || (!negative && upper != 0)) return 0;
        }
        result |= (uint32_t)(b & 0x7f) << shift;
        shift += 7;
        if ((b & 0x80) == 0) {
            if (shift < 32 && (b & 0x40)) {
                result |= (~(uint32_t)0) << shift;
            }
            int32_t signed_result = 0;
            memcpy(&signed_result, &result, sizeof(signed_result));
            *out = signed_result;
            return 1;
        }
    }
    return 0;
}

int dex_read_uleb128(const uint8_t *data, size_t size, size_t *pos, uint32_t *out) {
    if (!data || !pos || !out || *pos > size) return 0;
    dex_cursor c;
    c.data = data;
    c.size = size;
    c.pos = *pos;
    uint32_t value = 0;
    if (!cur_uleb(&c, &value)) return 0;
    *pos = c.pos;
    *out = value;
    return 1;
}

int dex_read_uleb128p1(const uint8_t *data, size_t size, size_t *pos, int32_t *out) {
    uint32_t raw = 0;
    if (!out) return 0;
    if (!dex_read_uleb128(data, size, pos, &raw)) return 0;
    if (raw > 0x80000000u) return 0;
    *out = (int32_t)((int64_t)raw - 1);
    return 1;
}

int dex_read_sleb128(const uint8_t *data, size_t size, size_t *pos, int32_t *out) {
    if (!data || !pos || !out || *pos > size) return 0;
    dex_cursor c;
    c.data = data;
    c.size = size;
    c.pos = *pos;
    int32_t value = 0;
    if (!cur_sleb(&c, &value)) return 0;
    *pos = c.pos;
    *out = value;
    return 1;
}

/* ------------------------------------------------------------------------- */
/* MUTF-8 decoding                                                           */
/* ------------------------------------------------------------------------- */

static char *decode_mutf8(const uint8_t *p, size_t max, size_t *consumed) {
    size_t cap = 64;
    size_t count = 0;
    uint16_t *units = (uint16_t *)malloc(cap * sizeof(uint16_t));
    if (!units) return NULL;
    size_t pos = 0;
    int terminated = 0;
    while (pos < max) {
        uint8_t b = p[pos++];
        if (b == 0) {
            terminated = 1;
            break;
        }
        uint32_t unit;
        if ((b & 0x80) == 0) {
            unit = b;
        } else if ((b & 0xE0) == 0xC0) {
            if (pos >= max) goto fail;
            uint8_t b2 = p[pos++];
            if ((b2 & 0xC0) != 0x80) goto fail;
            unit = ((uint32_t)(b & 0x1F) << 6) | (uint32_t)(b2 & 0x3F);
        } else if ((b & 0xF0) == 0xE0) {
            if (pos + 1 >= max) goto fail;
            uint8_t b2 = p[pos++];
            uint8_t b3 = p[pos++];
            if ((b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80) goto fail;
            unit = ((uint32_t)(b & 0x0F) << 12) | ((uint32_t)(b2 & 0x3F) << 6) |
                   (uint32_t)(b3 & 0x3F);
        } else {
            goto fail;
        }
        if (count == cap) {
            cap *= 2;
            uint16_t *grown = (uint16_t *)realloc(units, cap * sizeof(uint16_t));
            if (!grown) goto fail;
            units = grown;
        }
        units[count++] = (uint16_t)unit;
    }
    if (!terminated) goto fail;

    char *out = (char *)malloc(count * 3 + 1);
    if (!out) goto fail;
    size_t o = 0;
    for (size_t i = 0; i < count; i++) {
        uint32_t cp = units[i];
        if (cp >= 0xD800 && cp <= 0xDBFF && i + 1 < count) {
            uint32_t lo = units[i + 1];
            if (lo >= 0xDC00 && lo <= 0xDFFF) {
                cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                i++;
            } else {
                cp = 0xFFFD;
            }
        } else if (cp >= 0xD800 && cp <= 0xDFFF) {
            cp = 0xFFFD;
        }
        if (cp < 0x80) {
            out[o++] = (char)cp;
        } else if (cp < 0x800) {
            out[o++] = (char)(0xC0 | (cp >> 6));
            out[o++] = (char)(0x80 | (cp & 0x3F));
        } else if (cp < 0x10000) {
            out[o++] = (char)(0xE0 | (cp >> 12));
            out[o++] = (char)(0x80 | ((cp >> 6) & 0x3F));
            out[o++] = (char)(0x80 | (cp & 0x3F));
        } else {
            out[o++] = (char)(0xF0 | (cp >> 18));
            out[o++] = (char)(0x80 | ((cp >> 12) & 0x3F));
            out[o++] = (char)(0x80 | ((cp >> 6) & 0x3F));
            out[o++] = (char)(0x80 | (cp & 0x3F));
        }
    }
    out[o] = 0;
    free(units);
    if (consumed) *consumed = pos;
    return out;

fail:
    free(units);
    return NULL;
}

/* ------------------------------------------------------------------------- */
/* DEX loading / freeing                                                     */
/* ------------------------------------------------------------------------- */

DV_API void dv_dex_free(dv_dex *dex) {
    if (!dex) return;
    if (dex->strings) {
        for (uint32_t i = 0; i < dex->string_ids_size; i++) {
            free(dex->strings[i]);
        }
        free(dex->strings);
    }
    if (dex->method_sigs) {
        for (uint32_t i = 0; i < dex->method_ids_size; i++) {
            free(dex->method_sigs[i]);
        }
        free(dex->method_sigs);
    }
    if (dex->class_data) {
        for (uint32_t i = 0; i < dex->class_defs_size; i++) {
            free(dex->class_data[i].direct_methods);
            free(dex->class_data[i].virtual_methods);
        }
        free(dex->class_data);
    }
    free(dex->class_data_ready);
    free(dex);
}

DV_API int dv_dex_load(const uint8_t *data, size_t size, dv_dex **out_dex, char *err,
                       size_t err_len) {
    if (err && err_len) err[0] = 0;
    if (out_dex) *out_dex = NULL;
    if (!data || !out_dex) return DV_ERR_INVALID_ARGUMENT;
    if (size < 0x70) {
        set_error(err, err_len, "En-tete DEX incomplet.");
        return DV_ERR_INVALID_ARGUMENT;
    }
    if (memcmp(data, "dex\n", 4) != 0 || data[7] != 0 || data[4] < '0' || data[4] > '9' ||
        data[5] < '0' || data[5] > '9' || data[6] < '0' || data[6] > '9') {
        set_error(err, err_len, "Signature DEX invalide.");
        return DV_ERR_INVALID_ARGUMENT;
    }
    {
        int version = (data[4] - '0') * 100 + (data[5] - '0') * 10 + (data[6] - '0');
        if (version < 35 || version > 39) {
            set_error(err, err_len, "Version DEX non prise en charge.");
            return DV_ERR_INVALID_ARGUMENT;
        }
    }
    if (rd_u4(data + 40) != 0x12345678u) {
        set_error(err, err_len, "Endianness DEX non prise en charge.");
        return DV_ERR_INVALID_ARGUMENT;
    }
    uint32_t header_size = rd_u4(data + 36);
    uint32_t file_size = rd_u4(data + 32);
    if (header_size < 0x70 || file_size < header_size || file_size > size) {
        set_error(err, err_len, "Taille DEX invalide.");
        return DV_ERR_INVALID_ARGUMENT;
    }

    dv_dex *dex = (dv_dex *)calloc(1, sizeof(dv_dex));
    if (!dex) return DV_ERR_OUT_OF_MEMORY;
    dex->data = data;
    dex->size = file_size;

    dex->string_ids_size = rd_u4(data + 56);
    uint32_t string_ids_off = rd_u4(data + 60);
    dex->type_ids_size = rd_u4(data + 64);
    uint32_t type_ids_off = rd_u4(data + 68);
    dex->proto_ids_size = rd_u4(data + 72);
    uint32_t proto_ids_off = rd_u4(data + 76);
    dex->field_ids_size = rd_u4(data + 80);
    uint32_t field_ids_off = rd_u4(data + 84);
    dex->method_ids_size = rd_u4(data + 88);
    uint32_t method_ids_off = rd_u4(data + 92);
    dex->class_defs_size = rd_u4(data + 96);
    uint32_t class_defs_off = rd_u4(data + 100);

    if ((dex->string_ids_size && (string_ids_off == 0 ||
                                  !range_ok(dex, string_ids_off, (uint64_t)dex->string_ids_size * 4))) ||
        (dex->type_ids_size && (type_ids_off == 0 ||
                                !range_ok(dex, type_ids_off, (uint64_t)dex->type_ids_size * 4))) ||
        (dex->proto_ids_size && (proto_ids_off == 0 ||
                                 !range_ok(dex, proto_ids_off, (uint64_t)dex->proto_ids_size * 12))) ||
        (dex->field_ids_size && (field_ids_off == 0 ||
                                 !range_ok(dex, field_ids_off, (uint64_t)dex->field_ids_size * 8))) ||
        (dex->method_ids_size && (method_ids_off == 0 ||
                                  !range_ok(dex, method_ids_off, (uint64_t)dex->method_ids_size * 8))) ||
        (dex->class_defs_size && (class_defs_off == 0 ||
                                  !range_ok(dex, class_defs_off, (uint64_t)dex->class_defs_size * 32)))) {
        set_error(err, err_len, "Tables DEX hors limites.");
        dv_dex_free(dex);
        return DV_ERR_INVALID_ARGUMENT;
    }

    dex->string_ids = string_ids_off ? data + string_ids_off : NULL;
    dex->type_ids = type_ids_off ? data + type_ids_off : NULL;
    dex->proto_ids = proto_ids_off ? data + proto_ids_off : NULL;
    dex->field_ids = field_ids_off ? data + field_ids_off : NULL;
    dex->method_ids = method_ids_off ? data + method_ids_off : NULL;
    dex->class_defs = class_defs_off ? data + class_defs_off : NULL;

    uint32_t strings_alloc = dex->string_ids_size ? dex->string_ids_size : 1;
    dex->strings = (char **)calloc(strings_alloc, sizeof(char *));
    dex->class_data = (dv_class_data *)calloc(dex->class_defs_size ? dex->class_defs_size : 1,
                                               sizeof(dv_class_data));
    dex->class_data_ready = (uint8_t *)calloc(dex->class_defs_size ? dex->class_defs_size : 1, 1);
    if (!dex->strings || !dex->class_data || !dex->class_data_ready) {
        dv_dex_free(dex);
        return DV_ERR_OUT_OF_MEMORY;
    }

    for (uint32_t i = 0; i < dex->string_ids_size; i++) {
        uint32_t off = rd_u4(dex->string_ids + (size_t)i * 4);
        if (!range_ok(dex, off, 1)) {
            set_error(err, err_len, "Chaine DEX hors limites.");
            dv_dex_free(dex);
            return DV_ERR_INVALID_ARGUMENT;
        }
        dex_cursor c;
        c.data = data + off;
        c.size = dex->size - off;
        c.pos = 0;
        uint32_t utf16_len = 0;
        if (!cur_uleb(&c, &utf16_len) || c.pos >= c.size) {
            set_error(err, err_len, "Longueur de chaine DEX invalide.");
            dv_dex_free(dex);
            return DV_ERR_INVALID_ARGUMENT;
        }
        char *decoded = decode_mutf8(c.data + c.pos, c.size - c.pos, NULL);
        if (!decoded) {
            set_error(err, err_len, "Chaine MUTF-8 invalide.");
            dv_dex_free(dex);
            return DV_ERR_INVALID_ARGUMENT;
        }
        dex->strings[i] = decoded;
    }

    if (!validate_dex_payload(dex, err, err_len)) {
        if (err && err_len && err[0] == 0) {
            set_error(err, err_len, "Structure DEX invalide.");
        }
        dv_dex_free(dex);
        return DV_ERR_INVALID_ARGUMENT;
    }

    *out_dex = dex;
    return DV_OK;
}

/* ------------------------------------------------------------------------- */
/* Inspection helpers                                                        */
/* ------------------------------------------------------------------------- */

const char *dex_string(const dv_dex *dex, uint32_t idx) {
    if (!dex || !dex->strings || idx >= dex->string_ids_size) return NULL;
    return dex->strings[idx];
}

const char *dex_type_desc(const dv_dex *dex, uint32_t type_idx) {
    if (!dex || !dex->type_ids || type_idx >= dex->type_ids_size) return NULL;
    uint32_t str_idx = rd_u4(dex->type_ids + (size_t)type_idx * 4);
    return dex_string(dex, str_idx);
}

int dex_find_class_index(const dv_dex *dex, const char *desc) {
    if (!dex || !desc) return -1;
    for (uint32_t i = 0; i < dex->class_defs_size; i++) {
        const char *item = dex_class_descriptor_at(dex, (int)i);
        if (item && strcmp(item, desc) == 0) return (int)i;
    }
    return -1;
}

const char *dex_class_descriptor_at(const dv_dex *dex, int class_index) {
    if (!dex || class_index < 0 || (uint32_t)class_index >= dex->class_defs_size) return NULL;
    uint32_t class_idx = rd_u4(dex->class_defs + (size_t)class_index * 32);
    return dex_type_desc(dex, class_idx);
}

const char *dex_class_super_desc(const dv_dex *dex, int class_index) {
    if (!dex || class_index < 0 || (uint32_t)class_index >= dex->class_defs_size) return NULL;
    uint32_t super_idx = rd_u4(dex->class_defs + (size_t)class_index * 32 + 8);
    if (super_idx == 0xFFFFFFFFu) return NULL;
    return dex_type_desc(dex, super_idx);
}

int dex_class_flags(const dv_dex *dex, int class_index) {
    if (!dex || class_index < 0 || (uint32_t)class_index >= dex->class_defs_size) return 0;
    return (int)rd_u4(dex->class_defs + (size_t)class_index * 32 + 4);
}

const char *dex_class_source_file(const dv_dex *dex, int class_index) {
    if (!dex || class_index < 0 || (uint32_t)class_index >= dex->class_defs_size) return NULL;
    uint32_t idx = rd_u4(dex->class_defs + (size_t)class_index * 32 + 16);
    if (idx == 0xFFFFFFFFu) return NULL;
    return dex_string(dex, idx);
}

static uint32_t class_interfaces_off(const dv_dex *dex, int class_index) {
    if (!dex || class_index < 0 || (uint32_t)class_index >= dex->class_defs_size) return 0;
    return rd_u4(dex->class_defs + (size_t)class_index * 32 + 12);
}

static int check_type_list(const dv_dex *dex, uint32_t off, uint32_t *out_count) {
    if (out_count) *out_count = 0;
    if (!dex) return 0;
    if (off == 0) return 1;
    if (!range_ok(dex, off, 4)) return 0;
    uint32_t count = rd_u4(dex->data + off);
    if (count > 65535u || !range_ok(dex, (uint64_t)off + 4, (uint64_t)count * 2)) return 0;
    for (uint32_t i = 0; i < count; i++) {
        uint32_t type_idx = rd_u2(dex->data + off + 4 + (size_t)i * 2);
        if (type_idx >= dex->type_ids_size) return 0;
    }
    if (out_count) *out_count = count;
    return 1;
}

int dex_class_interface_count(const dv_dex *dex, int class_index) {
    uint32_t off = class_interfaces_off(dex, class_index);
    uint32_t count = 0;
    if (!off) return 0;
    if (!check_type_list(dex, off, &count)) return 0;
    return (int)count;
}

const char *dex_class_interface_desc(const dv_dex *dex, int class_index, int iface_index) {
    int count = dex_class_interface_count(dex, class_index);
    if (iface_index < 0 || iface_index >= count) return NULL;
    uint32_t off = class_interfaces_off(dex, class_index);
    uint32_t type_idx = rd_u2(dex->data + off + 4 + (size_t)iface_index * 2);
    return dex_type_desc(dex, type_idx);
}

const char *dex_method_class_desc(const dv_dex *dex, uint32_t method_idx) {
    if (!dex || !dex->method_ids || method_idx >= dex->method_ids_size) return NULL;
    uint32_t class_idx = rd_u2(dex->method_ids + (size_t)method_idx * 8);
    return dex_type_desc(dex, class_idx);
}

const char *dex_method_name(const dv_dex *dex, uint32_t method_idx) {
    if (!dex || !dex->method_ids || method_idx >= dex->method_ids_size) return NULL;
    uint32_t name_idx = rd_u4(dex->method_ids + (size_t)method_idx * 8 + 4);
    return dex_string(dex, name_idx);
}

uint32_t dex_method_proto_idx(const dv_dex *dex, uint32_t method_idx) {
    if (!dex || !dex->method_ids || method_idx >= dex->method_ids_size) return 0;
    return rd_u2(dex->method_ids + (size_t)method_idx * 8 + 2);
}

static uint32_t proto_params_off(const dv_dex *dex, uint32_t proto_idx) {
    if (!dex || !dex->proto_ids || proto_idx >= dex->proto_ids_size) return 0;
    return rd_u4(dex->proto_ids + (size_t)proto_idx * 12 + 8);
}

const char *dex_proto_return_desc(const dv_dex *dex, uint32_t proto_idx) {
    if (!dex || !dex->proto_ids || proto_idx >= dex->proto_ids_size) return NULL;
    uint32_t ret_idx = rd_u4(dex->proto_ids + (size_t)proto_idx * 12 + 4);
    return dex_type_desc(dex, ret_idx);
}

int dex_proto_param_count(const dv_dex *dex, uint32_t proto_idx) {
    uint32_t off = proto_params_off(dex, proto_idx);
    if (!off || !range_ok(dex, off, 4)) return 0;
    uint32_t count = rd_u4(dex->data + off);
    if (!range_ok(dex, (uint64_t)off + 4, (uint64_t)count * 2)) return 0;
    return (int)count;
}

const char *dex_proto_param_desc(const dv_dex *dex, uint32_t proto_idx, int index) {
    int count = dex_proto_param_count(dex, proto_idx);
    if (index < 0 || index >= count) return NULL;
    uint32_t off = proto_params_off(dex, proto_idx);
    uint32_t type_idx = rd_u2(dex->data + off + 4 + (size_t)index * 2);
    return dex_type_desc(dex, type_idx);
}

const char *dex_method_return_desc(const dv_dex *dex, uint32_t method_idx) {
    return dex_proto_return_desc(dex, dex_method_proto_idx(dex, method_idx));
}

typedef struct {
    char *data;
    size_t len;
    size_t cap;
} sig_buf;

static int sig_append(sig_buf *b, const char *text) {
    size_t add = strlen(text);
    if (b->len + add + 1 > b->cap) {
        size_t cap = b->cap ? b->cap * 2 : 64;
        while (cap < b->len + add + 1) cap *= 2;
        char *grown = (char *)realloc(b->data, cap);
        if (!grown) return 0;
        b->data = grown;
        b->cap = cap;
    }
    memcpy(b->data + b->len, text, add);
    b->len += add;
    b->data[b->len] = 0;
    return 1;
}

static char *build_proto_signature(const dv_dex *dex, uint32_t proto_idx) {
    if (!dex || !dex->proto_ids || proto_idx >= dex->proto_ids_size) return NULL;
    const char *ret = dex_proto_return_desc(dex, proto_idx);
    if (!ret) return NULL;
    sig_buf b = {0};
    if (!sig_append(&b, "(")) return NULL;
    int count = dex_proto_param_count(dex, proto_idx);
    for (int i = 0; i < count; i++) {
        const char *param = dex_proto_param_desc(dex, proto_idx, i);
        if (!param || !sig_append(&b, param)) {
            free(b.data);
            return NULL;
        }
    }
    if (!sig_append(&b, ")") || !sig_append(&b, ret)) {
        free(b.data);
        return NULL;
    }
    return b.data;
}

const char *dex_method_signature(const dv_dex *dex, uint32_t method_idx) {
    if (!dex || !dex->method_ids || method_idx >= dex->method_ids_size) return NULL;
    dv_dex *mutable_dex = (dv_dex *)dex;
    if (!mutable_dex->method_sigs) {
        uint32_t count = dex->method_ids_size ? dex->method_ids_size : 1;
        mutable_dex->method_sigs = (char **)calloc(count, sizeof(char *));
        if (!mutable_dex->method_sigs) return NULL;
    }
    if (!mutable_dex->method_sigs[method_idx]) {
        uint32_t proto_idx = dex_method_proto_idx(dex, method_idx);
        mutable_dex->method_sigs[method_idx] = build_proto_signature(dex, proto_idx);
    }
    return mutable_dex->method_sigs[method_idx];
}

const char *dex_field_class_desc(const dv_dex *dex, uint32_t field_idx) {
    if (!dex || !dex->field_ids || field_idx >= dex->field_ids_size) return NULL;
    uint32_t class_idx = rd_u2(dex->field_ids + (size_t)field_idx * 8);
    return dex_type_desc(dex, class_idx);
}

const char *dex_field_type_desc(const dv_dex *dex, uint32_t field_idx) {
    if (!dex || !dex->field_ids || field_idx >= dex->field_ids_size) return NULL;
    uint32_t type_idx = rd_u2(dex->field_ids + (size_t)field_idx * 8 + 2);
    return dex_type_desc(dex, type_idx);
}

const char *dex_field_name(const dv_dex *dex, uint32_t field_idx) {
    if (!dex || !dex->field_ids || field_idx >= dex->field_ids_size) return NULL;
    uint32_t name_idx = rd_u4(dex->field_ids + (size_t)field_idx * 8 + 4);
    return dex_string(dex, name_idx);
}

/* ------------------------------------------------------------------------- */
/* Lazy class_data parsing                                                   */
/* ------------------------------------------------------------------------- */

static int read_encoded_methods(const dv_dex *dex, dex_cursor *c, uint32_t count,
                                uint32_t method_ids_size, dv_encoded_method **out_methods,
                                uint32_t *out_count) {
    *out_methods = NULL;
    *out_count = 0;
    if (count == 0) return 1;
    if ((uint64_t)count * 3 > (uint64_t)(c->size - c->pos)) return 0;
    dv_encoded_method *methods = (dv_encoded_method *)calloc(count, sizeof(dv_encoded_method));
    if (!methods) return 0;
    uint32_t prev = 0;
    for (uint32_t i = 0; i < count; i++) {
        uint32_t diff = 0, flags = 0, code = 0;
        if (!cur_uleb(c, &diff) || !cur_uleb(c, &flags) || !cur_uleb(c, &code)) {
            free(methods);
            return 0;
        }
        if (method_ids_size == 0 || diff >= method_ids_size ||
            prev > (method_ids_size - 1) - diff) {
            free(methods);
            return 0;
        }
        prev += diff;
        if (code != 0 && !range_ok(dex, code, 16)) {
            free(methods);
            return 0;
        }
        methods[i].method_idx = prev;
        methods[i].access_flags = flags;
        methods[i].code_off = code;
    }
    *out_methods = methods;
    *out_count = count;
    return 1;
}

dv_class_data *dex_get_class_data(dv_dex *dex, int class_index) {
    if (!dex || class_index < 0 || (uint32_t)class_index >= dex->class_defs_size) return NULL;
    dv_class_data *cd = &dex->class_data[class_index];
    if (dex->class_data_ready[class_index]) return cd;
    dex->class_data_ready[class_index] = 1;
    uint32_t off = rd_u4(dex->class_defs + (size_t)class_index * 32 + 24);
    if (off == 0 || !range_ok(dex, off, 1)) return cd;

    dex_cursor c;
    c.data = dex->data + off;
    c.size = dex->size - off;
    c.pos = 0;
    uint32_t sf = 0, inf = 0, dm = 0, vm = 0;
    if (!cur_uleb(&c, &sf) || !cur_uleb(&c, &inf) || !cur_uleb(&c, &dm) || !cur_uleb(&c, &vm)) {
        return cd;
    }
    uint64_t field_total = (uint64_t)sf + (uint64_t)inf;
    if (field_total > (uint64_t)(c.size - c.pos) / 2) return cd;
    for (uint64_t i = 0; i < field_total; i++) {
        uint32_t diff = 0, flags = 0;
        if (!cur_uleb(&c, &diff) || !cur_uleb(&c, &flags)) return cd;
    }
    if (!read_encoded_methods(dex, &c, dm, dex->method_ids_size, &cd->direct_methods, &cd->direct_count)) {
        return cd;
    }
    if (!read_encoded_methods(dex, &c, vm, dex->method_ids_size, &cd->virtual_methods, &cd->virtual_count)) {
        return cd;
    }
    return cd;
}

int dex_class_find_declared_method(dv_dex *dex, int class_index, const char *name,
                                   const char *sig, uint32_t *out_flags,
                                   uint32_t *out_code_off, uint32_t *out_method_idx) {
    dv_class_data *cd = dex_get_class_data(dex, class_index);
    if (!cd || !name || !sig) return 0;
    for (int list = 0; list < 2; list++) {
        dv_encoded_method *methods = list == 0 ? cd->direct_methods : cd->virtual_methods;
        uint32_t count = list == 0 ? cd->direct_count : cd->virtual_count;
        for (uint32_t i = 0; i < count; i++) {
            uint32_t midx = methods[i].method_idx;
            const char *mname = dex_method_name(dex, midx);
            if (!mname || strcmp(mname, name) != 0) continue;
            const char *msig = dex_method_signature(dex, midx);
            if (!msig || strcmp(msig, sig) != 0) continue;
            if (out_flags) *out_flags = methods[i].access_flags;
            if (out_code_off) *out_code_off = methods[i].code_off;
            if (out_method_idx) *out_method_idx = midx;
            return 1;
        }
    }
    return 0;
}

/* ------------------------------------------------------------------------- */
/* Public inspection API                                                     */
/* ------------------------------------------------------------------------- */

DV_API int dv_dex_class_count(const dv_dex *dex) {
    return dex ? (int)dex->class_defs_size : 0;
}

DV_API const char *dv_dex_class_descriptor(const dv_dex *dex, int class_index) {
    return dex_class_descriptor_at(dex, class_index);
}

DV_API const char *dv_dex_class_super(const dv_dex *dex, int class_index) {
    return dex_class_super_desc(dex, class_index);
}

DV_API int dv_dex_class_flags(const dv_dex *dex, int class_index) {
    return dex_class_flags(dex, class_index);
}

DV_API int dv_dex_class_interface_count(const dv_dex *dex, int class_index) {
    return dex_class_interface_count(dex, class_index);
}

DV_API const char *dv_dex_class_interface(const dv_dex *dex, int class_index,
                                          int iface_index) {
    return dex_class_interface_desc(dex, class_index, iface_index);
}

DV_API int dv_dex_class_method_count(const dv_dex *dex, int class_index) {
    dv_class_data *cd = dex_get_class_data((dv_dex *)dex, class_index);
    if (!cd) return 0;
    return (int)(cd->direct_count + cd->virtual_count);
}

static dv_encoded_method *class_method_at(dv_dex *dex, int class_index, int method_index) {
    dv_class_data *cd = dex_get_class_data(dex, class_index);
    if (!cd || method_index < 0) return NULL;
    if ((uint32_t)method_index < cd->direct_count) return &cd->direct_methods[method_index];
    uint32_t v = (uint32_t)method_index - cd->direct_count;
    if (v < cd->virtual_count) return &cd->virtual_methods[v];
    return NULL;
}

DV_API const char *dv_dex_class_method_name(const dv_dex *dex, int class_index,
                                            int method_index) {
    dv_encoded_method *m = class_method_at((dv_dex *)dex, class_index, method_index);
    return m ? dex_method_name(dex, m->method_idx) : NULL;
}

DV_API const char *dv_dex_class_method_sig(const dv_dex *dex, int class_index,
                                           int method_index) {
    dv_encoded_method *m = class_method_at((dv_dex *)dex, class_index, method_index);
    return m ? dex_method_signature(dex, m->method_idx) : NULL;
}

DV_API int dv_dex_class_method_flags(const dv_dex *dex, int class_index,
                                     int method_index) {
    dv_encoded_method *m = class_method_at((dv_dex *)dex, class_index, method_index);
    return m ? (int)m->access_flags : 0;
}

DV_API int dv_dex_find_class(const dv_dex *dex, const char *descriptor) {
    return dex_find_class_index(dex, descriptor);
}

DV_API int dv_dex_class_find_method(const dv_dex *dex, int class_index, const char *name,
                                    const char *signature, uint32_t *out_flags,
                                    uint32_t *out_code_off, uint32_t *out_method_idx) {
    if (!dex || class_index < 0 || (uint32_t)class_index >= dex->class_defs_size) {
        return DV_ERR_INVALID_ARGUMENT;
    }
    dv_dex *mutable_dex = (dv_dex *)dex;
    if (dex_class_find_declared_method(mutable_dex, class_index, name, signature, out_flags,
                                       out_code_off, out_method_idx)) {
        return DV_OK;
    }
    return DV_ERR_NOT_FOUND;
}

/* ------------------------------------------------------------------------- */
/* code_item parsing                                                         */
/* ------------------------------------------------------------------------- */

typedef struct {
    uint32_t *items;
    uint32_t count;
    uint32_t cap;
} handler_offset_set;

static int handler_offset_push(handler_offset_set *set, uint32_t value) {
    if (set->count == set->cap) {
        uint32_t cap = set->cap ? set->cap * 2 : 16;
        uint32_t *grown = (uint32_t *)realloc(set->items, (size_t)cap * sizeof(uint32_t));
        if (!grown) return 0;
        set->items = grown;
        set->cap = cap;
    }
    set->items[set->count++] = value;
    return 1;
}

static int handler_offset_contains(const handler_offset_set *set, uint32_t value) {
    for (uint32_t i = 0; i < set->count; i++) {
        if (set->items[i] == value) return 1;
    }
    return 0;
}

static int handler_offset_valid(const handler_offset_set *set, uint32_t value) {
    if (handler_offset_contains(set, value)) return 1;
    /* Some hand-written or legacy encoders point at the start of the handler list (offset 0).
     * The list structure itself has already been validated above, so accepting that alias is safe. */
    return value == 0 && set->count > 0;
}

static int validate_handler_list(const dv_dex *dex, const uint8_t *base, size_t size,
                                 handler_offset_set *out_offsets) {
    dex_cursor c;
    c.data = base;
    c.size = size;
    c.pos = 0;
    uint32_t count = 0;
    if (!cur_uleb(&c, &count) || count == 0 || count > 65535u) return 0;
    for (uint32_t i = 0; i < count; i++) {
        if (c.pos > UINT32_MAX) return 0;
        if (out_offsets && !handler_offset_push(out_offsets, (uint32_t)c.pos)) return 0;
        int32_t handler_size = 0;
        if (!cur_sleb(&c, &handler_size)) return 0;
        int64_t pairs = handler_size < 0 ? -(int64_t)handler_size : (int64_t)handler_size;
        if (pairs > 65535) return 0;
        for (int64_t p = 0; p < pairs; p++) {
            uint32_t type_idx = 0, addr = 0;
            if (!cur_uleb(&c, &type_idx) || !cur_uleb(&c, &addr)) return 0;
            if (type_idx >= dex->type_ids_size) return 0;
        }
        if (handler_size <= 0) {
            uint32_t catch_all = 0;
            if (!cur_uleb(&c, &catch_all)) return 0;
        }
    }
    return 1;
}

int dex_read_code_item(const dv_dex *dex, uint32_t code_off, dv_code_item *out) {
    if (!dex || !out) return DV_ERR_INVALID_ARGUMENT;
    memset(out, 0, sizeof(*out));
    if (code_off == 0 || !range_ok(dex, code_off, 16)) return DV_ERR_INVALID_ARGUMENT;
    const uint8_t *code = dex->data + code_off;
    uint16_t registers_size = rd_u2(code);
    uint16_t ins_size = rd_u2(code + 2);
    uint16_t outs_size = rd_u2(code + 4);
    uint16_t tries_size = rd_u2(code + 6);
    uint32_t debug_info_off = rd_u4(code + 8);
    uint32_t insns_size = rd_u4(code + 12);
    if (ins_size > registers_size) return DV_ERR_INVALID_ARGUMENT;
    uint64_t remaining = (uint64_t)dex->size - code_off - 16;
    if ((uint64_t)insns_size * 2 > remaining) return DV_ERR_INVALID_ARGUMENT;
    uint64_t used = 16 + (uint64_t)insns_size * 2;
    if (tries_size > 0 && (insns_size & 1u)) used += 2;
    if (used > (uint64_t)dex->size - code_off) return DV_ERR_INVALID_ARGUMENT;

    const uint8_t *tries = NULL;
    const uint8_t *handlers = NULL;
    size_t handlers_size = 0;
    if (tries_size > 0) {
        if ((uint64_t)tries_size * 8 > (uint64_t)dex->size - code_off - used) {
            return DV_ERR_INVALID_ARGUMENT;
        }
        tries = dex->data + code_off + used;
        used += (uint64_t)tries_size * 8;
        handlers = dex->data + code_off + used;
        handlers_size = dex->size - (code_off + (size_t)used);
        if (handlers_size == 0) return DV_ERR_INVALID_ARGUMENT;
        handler_offset_set offsets;
        memset(&offsets, 0, sizeof(offsets));
        if (!validate_handler_list(dex, handlers, handlers_size, &offsets)) {
            free(offsets.items);
            return DV_ERR_INVALID_ARGUMENT;
        }
        for (uint32_t i = 0; i < tries_size; i++) {
            const uint8_t *item = tries + (size_t)i * 8;
            uint32_t start_addr = rd_u4(item);
            uint16_t insn_count = rd_u2(item + 4);
            uint16_t handler_off = rd_u2(item + 6);
            if (insn_count == 0 || start_addr >= insns_size ||
                (uint64_t)start_addr + (uint64_t)insn_count > insns_size ||
                !handler_offset_valid(&offsets, handler_off)) {
                free(offsets.items);
                return DV_ERR_INVALID_ARGUMENT;
            }
        }
        free(offsets.items);
    }

    out->registers_size = registers_size;
    out->ins_size = ins_size;
    out->outs_size = outs_size;
    out->tries_size = tries_size;
    out->debug_info_off = debug_info_off;
    out->insns_size = insns_size;
    out->insns = code + 16;
    out->tries = tries;
    out->handlers = handlers;
    out->handlers_size = handlers_size;
    return DV_OK;
}

DV_API int dv_dex_get_code_item(const dv_dex *dex, uint32_t code_off, dv_code_item *out) {
    return dex_read_code_item(dex, code_off, out);
}

uint32_t dex_class_static_values_off(const dv_dex *dex, int class_index) {
    if (!dex || class_index < 0 || (uint32_t)class_index >= dex->class_defs_size) return 0;
    return rd_u4(dex->class_defs + (size_t)class_index * 32 + 28);
}

DV_API int dv_dex_class_static_values_off(const dv_dex *dex, int class_index, uint32_t *out_offset) {
    if (out_offset) *out_offset = 0;
    if (!dex || class_index < 0 || (uint32_t)class_index >= dex->class_defs_size) {
        return DV_ERR_INVALID_ARGUMENT;
    }
    if (out_offset) *out_offset = dex_class_static_values_off(dex, class_index);
    return DV_OK;
}

/* ------------------------------------------------------------------------- */
/* encoded_value / encoded_array_item parsing                                */
/* ------------------------------------------------------------------------- */

typedef struct {
    const uint8_t *data;
    size_t size;
    size_t pos;
    uint32_t budget;
} enc_cursor;

static int enc_uleb(enc_cursor *c, uint32_t *out) {
    uint32_t result = 0;
    for (int i = 0; i < 5; i++) {
        if (c->pos >= c->size) return 0;
        uint8_t b = c->data[c->pos++];
        if (i == 4 && (b & 0xF0) != 0) return 0;
        result |= (uint32_t)(b & 0x7f) << (7 * i);
        if ((b & 0x80) == 0) {
            *out = result;
            return 1;
        }
    }
    return 0;
}

static int enc_read_le(enc_cursor *c, int nbytes, uint64_t *out) {
    if (nbytes < 1 || nbytes > 8 || c->pos > c->size) return 0;
    if ((size_t)nbytes > c->size - c->pos) return 0;
    uint64_t value = 0;
    for (int i = 0; i < nbytes; i++) {
        value |= (uint64_t)c->data[c->pos + (size_t)i] << (8 * i);
    }
    c->pos += (size_t)nbytes;
    *out = value;
    return 1;
}

static int64_t enc_sign_extend(uint64_t value, int nbytes) {
    int bits = nbytes * 8;
    if (bits >= 64) return (int64_t)value;
    uint64_t sign_bit = (uint64_t)1 << (bits - 1);
    if (value & sign_bit) {
        value |= ~(uint64_t)0 << bits;
    }
    return (int64_t)value;
}

static int enc_emit(dv_encoded_value_visitor visitor, void *ctx, const dv_encoded_value *value,
                    int depth) {
    if (!visitor) return 1;
    return visitor(ctx, value, depth) == 0;
}

static int enc_parse_value(const dv_dex *dex, enc_cursor *c, dv_encoded_value_visitor visitor,
                           void *ctx, int depth, dv_encoded_value *out) {
    if (depth > 32 || c->pos >= c->size || c->budget == 0) return 0;
    c->budget -= 1;
    uint8_t header = c->data[c->pos++];
    uint32_t arg = (header >> 5) & 0x07u;
    uint32_t type = header & 0x1fu;
    dv_encoded_value v;
    memset(&v, 0, sizeof(v));
    v.value_type = (uint8_t)type;
    v.arg = (uint8_t)arg;
    uint64_t raw = 0;

    switch (type) {
    case DV_VALUE_BYTE:
        if (arg != 0 || !enc_read_le(c, 1, &raw)) return 0;
        v.i = (int32_t)enc_sign_extend(raw, 1);
        break;
    case DV_VALUE_SHORT:
        if (arg > 1 || !enc_read_le(c, (int)arg + 1, &raw)) return 0;
        v.i = (int32_t)enc_sign_extend(raw, (int)arg + 1);
        break;
    case DV_VALUE_CHAR:
        if (arg > 1 || !enc_read_le(c, (int)arg + 1, &raw)) return 0;
        v.i = (int32_t)(raw & 0xffffu);
        break;
    case DV_VALUE_INT:
        if (arg > 3 || !enc_read_le(c, (int)arg + 1, &raw)) return 0;
        v.i = (int32_t)enc_sign_extend(raw, (int)arg + 1);
        break;
    case DV_VALUE_LONG:
        if (arg > 7 || !enc_read_le(c, (int)arg + 1, &raw)) return 0;
        v.j = enc_sign_extend(raw, (int)arg + 1);
        break;
    case DV_VALUE_FLOAT: {
        if (arg > 3 || !enc_read_le(c, (int)arg + 1, &raw)) return 0;
        uint32_t bits = (uint32_t)(raw << ((3u - arg) * 8u));
        int32_t bits_signed = 0;
        memcpy(&bits_signed, &bits, sizeof(bits_signed));
        memcpy(&v.f, &bits, sizeof(v.f));
        v.i = bits_signed;
        break;
    }
    case DV_VALUE_DOUBLE: {
        if (arg > 7 || !enc_read_le(c, (int)arg + 1, &raw)) return 0;
        uint64_t bits = raw << ((7u - arg) * 8u);
        memcpy(&v.d, &bits, sizeof(v.d));
        memcpy(&v.j, &bits, sizeof(v.j));
        break;
    }
    case DV_VALUE_METHOD_TYPE:
        if (arg > 3 || !enc_read_le(c, (int)arg + 1, &raw)) return 0;
        v.ref = (uint32_t)raw;
        if (v.ref >= dex->proto_ids_size) return 0;
        break;
    case DV_VALUE_METHOD_HANDLE:
        if (arg > 3 || !enc_read_le(c, (int)arg + 1, &raw)) return 0;
        v.ref = (uint32_t)raw;
        break;
    case DV_VALUE_STRING:
        if (arg > 3 || !enc_read_le(c, (int)arg + 1, &raw)) return 0;
        v.ref = (uint32_t)raw;
        if (v.ref >= dex->string_ids_size) return 0;
        break;
    case DV_VALUE_TYPE:
        if (arg > 3 || !enc_read_le(c, (int)arg + 1, &raw)) return 0;
        v.ref = (uint32_t)raw;
        if (v.ref >= dex->type_ids_size) return 0;
        break;
    case DV_VALUE_FIELD:
    case DV_VALUE_ENUM:
        if (arg > 3 || !enc_read_le(c, (int)arg + 1, &raw)) return 0;
        v.ref = (uint32_t)raw;
        if (v.ref >= dex->field_ids_size) return 0;
        break;
    case DV_VALUE_METHOD:
        if (arg > 3 || !enc_read_le(c, (int)arg + 1, &raw)) return 0;
        v.ref = (uint32_t)raw;
        if (v.ref >= dex->method_ids_size) return 0;
        break;
    case DV_VALUE_ARRAY: {
        if (arg != 0) return 0;
        uint32_t count = 0;
        if (!enc_uleb(c, &count) || count > 65536u) return 0;
        v.count = count;
        if (out) *out = v;
        if (!enc_emit(visitor, ctx, &v, depth)) return 0;
        for (uint32_t i = 0; i < count; i++) {
            if (!enc_parse_value(dex, c, visitor, ctx, depth + 1, NULL)) return 0;
        }
        return 1;
    }
    case DV_VALUE_ANNOTATION: {
        if (arg != 0) return 0;
        uint32_t type_idx = 0, size = 0;
        if (!enc_uleb(c, &type_idx) || type_idx >= dex->type_ids_size) return 0;
        if (!enc_uleb(c, &size) || size > 65536u) return 0;
        v.ref = type_idx;
        v.count = size;
        if (out) *out = v;
        if (!enc_emit(visitor, ctx, &v, depth)) return 0;
        for (uint32_t i = 0; i < size; i++) {
            uint32_t name_idx = 0;
            if (!enc_uleb(c, &name_idx) || name_idx >= dex->string_ids_size) return 0;
            if (!enc_parse_value(dex, c, visitor, ctx, depth + 1, NULL)) return 0;
        }
        return 1;
    }
    case DV_VALUE_NULL:
        if (arg != 0) return 0;
        break;
    case DV_VALUE_BOOLEAN:
        if (arg > 1) return 0;
        v.i = (int32_t)arg;
        break;
    default:
        return 0;
    }

    if (out) *out = v;
    if (!enc_emit(visitor, ctx, &v, depth)) return 0;
    return 1;
}

int dex_parse_encoded_array(const dv_dex *dex, uint32_t offset, dv_encoded_value_visitor visitor,
                            void *ctx, uint32_t *out_count) {
    if (out_count) *out_count = 0;
    if (!dex || offset == 0 || !range_ok(dex, offset, 1)) return 0;
    enc_cursor c;
    c.data = dex->data + offset;
    c.size = dex->size - offset;
    c.pos = 0;
    c.budget = 1000000u;
    uint32_t count = 0;
    if (!enc_uleb(&c, &count) || count > 65536u) return 0;
    if ((uint64_t)count > (uint64_t)(c.size - c.pos)) return 0;
    for (uint32_t i = 0; i < count; i++) {
        if (!enc_parse_value(dex, &c, visitor, ctx, 0, NULL)) return 0;
    }
    if (out_count) *out_count = count;
    return 1;
}

int dex_parse_encoded_value(const dv_dex *dex, uint32_t offset, dv_encoded_value *out) {
    if (out) memset(out, 0, sizeof(*out));
    if (!dex || offset == 0 || !range_ok(dex, offset, 1)) return 0;
    enc_cursor c;
    c.data = dex->data + offset;
    c.size = dex->size - offset;
    c.pos = 0;
    c.budget = 1000000u;
    return enc_parse_value(dex, &c, NULL, NULL, 0, out);
}

DV_API int dv_dex_read_encoded_array(const dv_dex *dex, uint32_t offset,
                                     dv_encoded_value_visitor visitor, void *ctx,
                                     uint32_t *out_count) {
    return dex_parse_encoded_array(dex, offset, visitor, ctx, out_count) ? DV_OK
                                                                          : DV_ERR_INVALID_ARGUMENT;
}

DV_API int dv_dex_read_encoded_array_value(const dv_dex *dex, uint32_t offset,
                                           dv_encoded_value *out) {
    return dex_parse_encoded_value(dex, offset, out) ? DV_OK : DV_ERR_INVALID_ARGUMENT;
}

/* ------------------------------------------------------------------------- */
/* Whole-file structural validation                                          */
/* ------------------------------------------------------------------------- */

static int validate_class_data(const dv_dex *dex, uint32_t off) {
    if (off == 0) return 1;
    if (!range_ok(dex, off, 1)) return 0;
    dex_cursor c;
    c.data = dex->data + off;
    c.size = dex->size - off;
    c.pos = 0;
    uint32_t sf = 0, inf = 0, dm = 0, vm = 0;
    if (!cur_uleb(&c, &sf) || !cur_uleb(&c, &inf) || !cur_uleb(&c, &dm) || !cur_uleb(&c, &vm)) {
        return 0;
    }
    uint64_t field_total = (uint64_t)sf + (uint64_t)inf;
    if (field_total > (uint64_t)(c.size - c.pos) / 2) return 0;
    for (uint64_t i = 0; i < field_total; i++) {
        uint32_t diff = 0, flags = 0;
        if (!cur_uleb(&c, &diff) || !cur_uleb(&c, &flags)) return 0;
    }
    uint64_t method_total = (uint64_t)dm + (uint64_t)vm;
    if (method_total > (uint64_t)(c.size - c.pos) / 3) return 0;
    for (int list = 0; list < 2; list++) {
        uint32_t count = list == 0 ? dm : vm;
        uint32_t prev = 0;
        for (uint32_t i = 0; i < count; i++) {
            uint32_t diff = 0, flags = 0, code_off = 0;
            if (!cur_uleb(&c, &diff) || !cur_uleb(&c, &flags) || !cur_uleb(&c, &code_off)) return 0;
            if (dex->method_ids_size == 0 || diff >= dex->method_ids_size ||
                prev > (dex->method_ids_size - 1) - diff) {
                return 0;
            }
            prev += diff;
            if (code_off != 0) {
                dv_code_item item;
                if (dex_read_code_item(dex, code_off, &item) != DV_OK) return 0;
            }
        }
    }
    return 1;
}

static int validate_dex_payload(dv_dex *dex, char *err, size_t err_len) {
    uint32_t data_size = rd_u4(dex->data + 104);
    uint32_t data_off = rd_u4(dex->data + 108);
    if (data_size > 0 && (data_off == 0 || !range_ok(dex, data_off, data_size) ||
                          (uint64_t)data_off + (uint64_t)data_size > (uint64_t)dex->size)) {
        set_error(err, err_len, "Section data DEX hors limites.");
        return 0;
    }
    uint32_t map_off = rd_u4(dex->data + 52);
    if (map_off != 0 && !range_ok(dex, map_off, 4)) {
        set_error(err, err_len, "Carte DEX hors limites.");
        return 0;
    }

    for (uint32_t i = 0; i < dex->type_ids_size; i++) {
        uint32_t string_idx = rd_u4(dex->type_ids + (size_t)i * 4);
        if (string_idx >= dex->string_ids_size) {
            set_error(err, err_len, "Table type_ids invalide.");
            return 0;
        }
    }
    for (uint32_t i = 0; i < dex->proto_ids_size; i++) {
        const uint8_t *proto = dex->proto_ids + (size_t)i * 12;
        uint32_t shorty_idx = rd_u4(proto);
        uint32_t return_idx = rd_u4(proto + 4);
        uint32_t params_off = rd_u4(proto + 8);
        if (shorty_idx >= dex->string_ids_size || return_idx >= dex->type_ids_size) {
            set_error(err, err_len, "Table proto_ids invalide.");
            return 0;
        }
        if (params_off != 0 && !check_type_list(dex, params_off, NULL)) {
            set_error(err, err_len, "Parametres de prototype invalides.");
            return 0;
        }
    }
    for (uint32_t i = 0; i < dex->field_ids_size; i++) {
        const uint8_t *field = dex->field_ids + (size_t)i * 8;
        uint32_t class_idx = rd_u2(field);
        uint32_t type_idx = rd_u2(field + 2);
        uint32_t name_idx = rd_u4(field + 4);
        if (class_idx >= dex->type_ids_size || type_idx >= dex->type_ids_size ||
            name_idx >= dex->string_ids_size) {
            set_error(err, err_len, "Table field_ids invalide.");
            return 0;
        }
    }
    for (uint32_t i = 0; i < dex->method_ids_size; i++) {
        const uint8_t *method = dex->method_ids + (size_t)i * 8;
        uint32_t class_idx = rd_u2(method);
        uint32_t proto_idx = rd_u2(method + 2);
        uint32_t name_idx = rd_u4(method + 4);
        if (class_idx >= dex->type_ids_size || proto_idx >= dex->proto_ids_size ||
            name_idx >= dex->string_ids_size) {
            set_error(err, err_len, "Table method_ids invalide.");
            return 0;
        }
    }
    for (uint32_t i = 0; i < dex->class_defs_size; i++) {
        const uint8_t *def = dex->class_defs + (size_t)i * 32;
        uint32_t class_idx = rd_u4(def);
        uint32_t super_idx = rd_u4(def + 8);
        uint32_t interfaces_off = rd_u4(def + 12);
        uint32_t source_idx = rd_u4(def + 16);
        uint32_t annotations_off = rd_u4(def + 20);
        uint32_t class_data_off = rd_u4(def + 24);
        uint32_t static_values_off = rd_u4(def + 28);
        if (class_idx >= dex->type_ids_size) {
            set_error(err, err_len, "Class_def sans type valide.");
            return 0;
        }
        if (super_idx != 0xFFFFFFFFu && super_idx >= dex->type_ids_size) {
            set_error(err, err_len, "Superclasse DEX invalide.");
            return 0;
        }
        if (interfaces_off != 0 && !check_type_list(dex, interfaces_off, NULL)) {
            set_error(err, err_len, "Interfaces DEX invalides.");
            return 0;
        }
        if (source_idx != 0xFFFFFFFFu && source_idx >= dex->string_ids_size) {
            set_error(err, err_len, "Fichier source DEX invalide.");
            return 0;
        }
        if (annotations_off != 0 && !range_ok(dex, annotations_off, 16)) {
            set_error(err, err_len, "Annotations DEX hors limites.");
            return 0;
        }
        if (!validate_class_data(dex, class_data_off)) {
            set_error(err, err_len, "Class_data DEX invalide.");
            return 0;
        }
        if (static_values_off != 0 &&
            !dex_parse_encoded_array(dex, static_values_off, NULL, NULL, NULL)) {
            set_error(err, err_len, "Valeurs statiques DEX invalides.");
            return 0;
        }
    }
    return 1;
}
