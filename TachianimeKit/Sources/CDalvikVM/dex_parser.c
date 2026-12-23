#include "dalvik_internal.h"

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

static int cur_uleb(dex_cursor *c, uint32_t *out) {
    uint32_t result = 0;
    int shift = 0;
    for (int i = 0; i < 5; i++) {
        if (c->pos >= c->size) return 0;
        uint8_t b = c->data[c->pos++];
        result |= (uint32_t)(b & 0x7f) << shift;
        if ((b & 0x80) == 0) {
            *out = result;
            return 1;
        }
        shift += 7;
    }
    return 0;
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
            free(dex->class_data[i].direct);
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

int dex_class_interface_count(const dv_dex *dex, int class_index) {
    uint32_t off = class_interfaces_off(dex, class_index);
    if (!off || !range_ok(dex, off, 4)) return 0;
    uint32_t count = rd_u4(dex->data + off);
    if (!range_ok(dex, (uint64_t)off + 4, (uint64_t)count * 2)) return 0;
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

dv_class_data *dex_get_class_data(dv_dex *dex, int class_index) {
    if (!dex || class_index < 0 || (uint32_t)class_index >= dex->class_defs_size) return NULL;
    if (dex->class_data_ready[class_index]) return &dex->class_data[class_index];
    dex->class_data_ready[class_index] = 1;
    dv_class_data *cd = &dex->class_data[class_index];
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
    if (sf > c.size || inf > c.size || dm > c.size || vm > c.size) return cd;

    for (uint32_t i = 0; i < sf + inf; i++) {
        uint32_t diff = 0, flags = 0;
        if (!cur_uleb(&c, &diff) || !cur_uleb(&c, &flags)) return cd;
    }

    if (dm > 0) {
        cd->direct = (dv_encoded_method *)calloc(dm, sizeof(dv_encoded_method));
        if (!cd->direct) return cd;
    }
    uint32_t prev = 0;
    for (uint32_t i = 0; i < dm; i++) {
        uint32_t diff = 0, flags = 0, code = 0;
        if (!cur_uleb(&c, &diff) || !cur_uleb(&c, &flags) || !cur_uleb(&c, &code)) return cd;
        prev += diff;
        cd->direct[i].method_idx = prev;
        cd->direct[i].access_flags = flags;
        cd->direct[i].code_off = code;
    }
    cd->direct_count = dm;

    if (vm > 0) {
        cd->virtual_methods = (dv_encoded_method *)calloc(vm, sizeof(dv_encoded_method));
        if (!cd->virtual_methods) return cd;
    }
    prev = 0;
    for (uint32_t i = 0; i < vm; i++) {
        uint32_t diff = 0, flags = 0, code = 0;
        if (!cur_uleb(&c, &diff) || !cur_uleb(&c, &flags) || !cur_uleb(&c, &code)) return cd;
        prev += diff;
        cd->virtual_methods[i].method_idx = prev;
        cd->virtual_methods[i].access_flags = flags;
        cd->virtual_methods[i].code_off = code;
    }
    cd->virtual_count = vm;
    return cd;
}

int dex_class_find_declared_method(dv_dex *dex, int class_index, const char *name,
                                   const char *sig, uint32_t *out_flags,
                                   uint32_t *out_code_off, uint32_t *out_method_idx) {
    dv_class_data *cd = dex_get_class_data(dex, class_index);
    if (!cd || !name || !sig) return 0;
    for (int list = 0; list < 2; list++) {
        dv_encoded_method *methods = list == 0 ? cd->direct : cd->virtual_methods;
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
    if ((uint32_t)method_index < cd->direct_count) return &cd->direct[method_index];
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
