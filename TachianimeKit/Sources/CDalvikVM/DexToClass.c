/*
 * DexToClass — DEX to standard JVM class-file translator (C11, no dependencies).
 *
 * Pipeline:
 *   1. Parse and strictly validate the DEX structure.
 *   2. Translate each class_def into a JVMS class file (constant pool, fields,
 *      methods, Code attributes, exception tables, synthetic <clinit> for
 *      encoded static values).
 *   3. Optionally package the produced class files into a stored-ZIP JAR.
 */
#include "DexToClass.h"

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* ------------------------------------------------------------------------- */
/* Small helpers                                                             */
/* ------------------------------------------------------------------------- */

#define DEX_NO_INDEX 0xFFFFFFFFu
#define CLASSFILE_MAJOR 49u /* Java 5: no StackMapTable required by the verifier */

typedef struct {
    char msg[512];
    int set;
    int has_opcode;   /* 1 when failure is tied to a concrete DEX opcode */
    uint8_t bad_opcode;
    uint32_t bad_pc;
} Error;

static void err_set(Error *e, const char *fmt, ...) {
    if (!e || e->set) return;
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(e->msg, sizeof(e->msg), fmt, ap);
    va_end(ap);
    e->set = 1;
}

typedef struct {
    uint8_t *data;
    size_t len;
    size_t cap;
    int oom;
} Buf;

static int buf_reserve(Buf *b, size_t extra) {
    if (b->oom) return 0;
    if (extra > SIZE_MAX - b->len) {
        b->oom = 1;
        return 0;
    }
    size_t need = b->len + extra;
    if (need <= b->cap) return 1;
    size_t cap = b->cap ? b->cap : 64;
    while (cap < need) {
        if (cap > SIZE_MAX / 2) {
            cap = need;
            break;
        }
        cap *= 2;
    }
    uint8_t *grown = (uint8_t *)realloc(b->data, cap);
    if (!grown) {
        b->oom = 1;
        return 0;
    }
    b->data = grown;
    b->cap = cap;
    return 1;
}

static int buf_put(Buf *b, const void *data, size_t len) {
    if (!len) return 1;
    if (!buf_reserve(b, len)) return 0;
    memcpy(b->data + b->len, data, len);
    b->len += len;
    return 1;
}

static int buf_u1(Buf *b, uint32_t v) {
    uint8_t byte = (uint8_t)(v & 0xFF);
    return buf_put(b, &byte, 1);
}

static int buf_u2(Buf *b, uint32_t v) {
    uint8_t bytes[2] = {(uint8_t)(v & 0xFF), (uint8_t)((v >> 8) & 0xFF)};
    return buf_put(b, bytes, 2);
}

static int buf_u4(Buf *b, uint32_t v) {
    uint8_t bytes[4] = {(uint8_t)(v & 0xFF), (uint8_t)((v >> 8) & 0xFF),
                        (uint8_t)((v >> 16) & 0xFF), (uint8_t)((v >> 24) & 0xFF)};
    return buf_put(b, bytes, 4);
}

static __attribute__((unused)) int buf_u8(Buf *b, uint64_t v) {
    return buf_u4(b, (uint32_t)(v & 0xFFFFFFFFu)) && buf_u4(b, (uint32_t)(v >> 32));
}

/* Big-endian writers for JVM class files (ZIP entries stay little-endian). */
static int be_u2(Buf *b, uint32_t v) {
    uint8_t bytes[2] = {(uint8_t)((v >> 8) & 0xFF), (uint8_t)(v & 0xFF)};
    return buf_put(b, bytes, 2);
}

static int be_u4(Buf *b, uint32_t v) {
    uint8_t bytes[4] = {(uint8_t)((v >> 24) & 0xFF), (uint8_t)((v >> 16) & 0xFF),
                        (uint8_t)((v >> 8) & 0xFF), (uint8_t)(v & 0xFF)};
    return buf_put(b, bytes, 4);
}

static int buf_str(Buf *b, const char *s) {
    return buf_put(b, s, strlen(s));
}

static void buf_free(Buf *b) {
    free(b->data);
    b->data = NULL;
    b->len = 0;
    b->cap = 0;
}

static char *dup_str(const char *s) {
    if (!s) return NULL;
    size_t n = strlen(s) + 1;
    char *copy = (char *)malloc(n);
    if (copy) memcpy(copy, s, n);
    return copy;
}

static int range_ok(const uint8_t *data, size_t size, uint64_t off, uint64_t len) {
    (void)data;
    return off <= (uint64_t)size && len <= (uint64_t)size - off;
}

static uint16_t rd_u2(const uint8_t *p) {
    return (uint16_t)((uint16_t)p[0] | ((uint16_t)p[1] << 8));
}

static uint32_t rd_u4(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint64_t rd_u8(const uint8_t *p) {
    return (uint64_t)rd_u4(p) | ((uint64_t)rd_u4(p + 4) << 32);
}

static int16_t rd_s2(const uint8_t *p) {
    return (int16_t)rd_u2(p);
}

static __attribute__((unused)) int32_t rd_s4(const uint8_t *p) {
    return (int32_t)rd_u4(p);
}

/* ------------------------------------------------------------------------- */
/* LEB128                                                                    */
/* ------------------------------------------------------------------------- */

typedef struct {
    const uint8_t *data;
    size_t size;
    size_t pos;
} Cur;

static int cur_u1(Cur *c, uint8_t *out) {
    if (c->pos >= c->size) return 0;
    *out = c->data[c->pos++];
    return 1;
}

static int cur_uleb(Cur *c, uint32_t *out) {
    uint32_t result = 0;
    for (int i = 0; i < 5; i++) {
        uint8_t b;
        if (!cur_u1(c, &b)) return 0;
        if (i == 4 && (b & 0xF0) != 0) return 0;
        result |= (uint32_t)(b & 0x7F) << (7 * i);
        if ((b & 0x80) == 0) {
            *out = result;
            return 1;
        }
    }
    return 0;
}

static int cur_sleb(Cur *c, int32_t *out) {
    uint32_t result = 0;
    int shift = 0;
    for (int i = 0; i < 5; i++) {
        uint8_t b;
        if (!cur_u1(c, &b)) return 0;
        if (i == 4) {
            if ((b & 0x80) != 0) return 0;
            uint8_t upper = (uint8_t)(b & 0x70);
            int negative = (b & 0x08) != 0;
            if ((negative && upper != 0x70) || (!negative && upper != 0)) return 0;
        }
        result |= (uint32_t)(b & 0x7F) << shift;
        shift += 7;
        if ((b & 0x80) == 0) {
            if (shift < 32 && (b & 0x40)) result |= (~(uint32_t)0) << shift;
            *out = (int32_t)result;
            return 1;
        }
    }
    return 0;
}

/* ------------------------------------------------------------------------- */
/* MUTF-8 decode (DEX strings) / encode (class file CONSTANT_Utf8)           */
/* ------------------------------------------------------------------------- */

static char *mutf8_decode(const uint8_t *p, size_t avail, size_t *consumed) {
    size_t cap = 64;
    size_t count = 0;
    uint16_t *units = (uint16_t *)malloc(cap * sizeof(uint16_t));
    if (!units) return NULL;
    size_t pos = 0;
    int terminated = 0;
    while (pos < avail) {
        uint8_t b = p[pos++];
        if (b == 0) {
            terminated = 1;
            break;
        }
        uint32_t unit;
        if ((b & 0x80) == 0) {
            unit = b;
        } else if ((b & 0xE0) == 0xC0) {
            if (pos >= avail) goto fail;
            uint8_t b2 = p[pos++];
            if ((b2 & 0xC0) != 0x80) goto fail;
            unit = ((uint32_t)(b & 0x1F) << 6) | (uint32_t)(b2 & 0x3F);
        } else if ((b & 0xF0) == 0xE0) {
            if (pos + 1 >= avail) goto fail;
            uint8_t b2 = p[pos++];
            uint8_t b3 = p[pos++];
            if ((b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80) goto fail;
            unit = ((uint32_t)(b & 0x0F) << 12) | ((uint32_t)(b2 & 0x3F) << 6) | (uint32_t)(b3 & 0x3F);
        } else if ((b & 0xF8) == 0xF0) {
            /* Tolerate standard 4-byte UTF-8 sequences found in the wild. */
            if (pos + 2 >= avail) goto fail;
            uint8_t b2 = p[pos++];
            uint8_t b3 = p[pos++];
            uint8_t b4 = p[pos++];
            if ((b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80 || (b4 & 0xC0) != 0x80) goto fail;
            uint32_t cp = ((uint32_t)(b & 0x07) << 18) | ((uint32_t)(b2 & 0x3F) << 12) |
                          ((uint32_t)(b3 & 0x3F) << 6) | (uint32_t)(b4 & 0x3F);
            if (cp > 0x10FFFF) goto fail;
            if (count + 2 > cap) {
                cap *= 2;
                uint16_t *grown = (uint16_t *)realloc(units, cap * sizeof(uint16_t));
                if (!grown) goto fail;
                units = grown;
            }
            if (cp >= 0x10000) {
                cp -= 0x10000;
                units[count++] = (uint16_t)(0xD800 + (cp >> 10));
                units[count++] = (uint16_t)(0xDC00 + (cp & 0x3FF));
            } else {
                units[count++] = (uint16_t)cp;
            }
            continue;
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

    char *out = (char *)malloc(count * 4 + 1);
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

/* Encodes standard UTF-8 to JVM modified UTF-8. Appends NUL characters as C0 80. */
static int utf8_to_mutf8(const uint8_t *s, size_t len, Buf *out) {
    size_t i = 0;
    while (i < len) {
        uint8_t b = s[i];
        if (b == 0) {
            if (!buf_u1(out, 0xC0) || !buf_u1(out, 0x80)) return 0;
            i++;
            continue;
        }
        if (b < 0x80) {
            if (!buf_u1(out, b)) return 0;
            i++;
            continue;
        }
        uint32_t cp;
        size_t extra;
        if ((b & 0xE0) == 0xC0) {
            if (i + 1 >= len) goto invalid;
            cp = ((uint32_t)(b & 0x1F) << 6) | (uint32_t)(s[i + 1] & 0x3F);
            extra = 1;
        } else if ((b & 0xF0) == 0xE0) {
            if (i + 2 >= len) goto invalid;
            cp = ((uint32_t)(b & 0x0F) << 12) | ((uint32_t)(s[i + 1] & 0x3F) << 6) |
                 (uint32_t)(s[i + 2] & 0x3F);
            extra = 2;
        } else if ((b & 0xF8) == 0xF0) {
            if (i + 3 >= len) goto invalid;
            cp = ((uint32_t)(b & 0x07) << 18) | ((uint32_t)(s[i + 1] & 0x3F) << 12) |
                 ((uint32_t)(s[i + 2] & 0x3F) << 6) | (uint32_t)(s[i + 3] & 0x3F);
            extra = 3;
        } else {
            goto invalid;
        }
        if (cp >= 0x10000) {
            uint32_t v = cp - 0x10000;
            uint32_t hi = 0xD800 + (v >> 10);
            uint32_t lo = 0xDC00 + (v & 0x3FF);
            if (!buf_u1(out, 0xE0 | (hi >> 12)) || !buf_u1(out, 0x80 | ((hi >> 6) & 0x3F)) ||
                !buf_u1(out, 0x80 | (hi & 0x3F)) || !buf_u1(out, 0xE0 | (lo >> 12)) ||
                !buf_u1(out, 0x80 | ((lo >> 6) & 0x3F)) || !buf_u1(out, 0x80 | (lo & 0x3F)))
                return 0;
        } else if (cp < 0x800) {
            if (!buf_u1(out, 0xC0 | (cp >> 6)) || !buf_u1(out, 0x80 | (cp & 0x3F))) return 0;
        } else {
            if (!buf_u1(out, 0xE0 | (cp >> 12)) || !buf_u1(out, 0x80 | ((cp >> 6) & 0x3F)) ||
                !buf_u1(out, 0x80 | (cp & 0x3F)))
                return 0;
        }
        i += extra + 1;
        continue;
    invalid:
        /* Invalid byte: encode U+FFFD to stay well-formed. */
        if (!buf_u1(out, 0xEF) || !buf_u1(out, 0xBF) || !buf_u1(out, 0xBD)) return 0;
        i++;
    }
    return 1;
}

/* ------------------------------------------------------------------------- */
/* DEX model                                                                 */
/* ------------------------------------------------------------------------- */

typedef struct {
    const uint8_t *data;
    size_t size;
    uint32_t string_ids_size, string_ids_off;
    uint32_t type_ids_size, type_ids_off;
    uint32_t proto_ids_size, proto_ids_off;
    uint32_t field_ids_size, field_ids_off;
    uint32_t method_ids_size, method_ids_off;
    uint32_t class_defs_size, class_defs_off;
    uint32_t map_off;
    uint32_t method_handles_size, method_handles_off;
    uint32_t call_site_ids_size, call_site_ids_off;
    char **strings;
} Dex;

static int dex_range(const Dex *d, uint64_t off, uint64_t len) {
    return range_ok(d->data, d->size, off, len);
}

static int dex_init(Dex *d, const uint8_t *data, size_t size, Error *err) {
    memset(d, 0, sizeof(*d));
    d->data = data;
    if (!data || size < 0x70) {
        err_set(err, "DEX header is too small");
        return 0;
    }
    if (memcmp(data, "dex\n", 4) != 0 || data[7] != 0 || data[4] < '0' || data[5] < '0' || data[6] < '0' ||
        data[4] > '9' || data[5] > '9' || data[6] > '9') {
        err_set(err, "invalid DEX magic");
        return 0;
    }
    int version = (data[4] - '0') * 100 + (data[5] - '0') * 10 + (data[6] - '0');
    if (version < 35 || version > 41) {
        err_set(err, "unsupported DEX version %d", version);
        return 0;
    }
    uint32_t file_size = rd_u4(data + 32);
    uint32_t header_size = rd_u4(data + 36);
    uint32_t endian = rd_u4(data + 40);
    if (endian != 0x12345678u) {
        err_set(err, "unsupported DEX endianness");
        return 0;
    }
    if (header_size < 0x70 || file_size < header_size || file_size > size) {
        err_set(err, "invalid DEX file size");
        return 0;
    }
    d->size = file_size;
    d->string_ids_size = rd_u4(data + 56);
    d->string_ids_off = rd_u4(data + 60);
    d->type_ids_size = rd_u4(data + 64);
    d->type_ids_off = rd_u4(data + 68);
    d->proto_ids_size = rd_u4(data + 72);
    d->proto_ids_off = rd_u4(data + 76);
    d->field_ids_size = rd_u4(data + 80);
    d->field_ids_off = rd_u4(data + 84);
    d->method_ids_size = rd_u4(data + 88);
    d->method_ids_off = rd_u4(data + 92);
    d->class_defs_size = rd_u4(data + 96);
    d->class_defs_off = rd_u4(data + 100);
    d->map_off = rd_u4(data + 52);

    if ((d->string_ids_size && !dex_range(d, d->string_ids_off, (uint64_t)d->string_ids_size * 4)) ||
        (d->type_ids_size && !dex_range(d, d->type_ids_off, (uint64_t)d->type_ids_size * 4)) ||
        (d->proto_ids_size && !dex_range(d, d->proto_ids_off, (uint64_t)d->proto_ids_size * 12)) ||
        (d->field_ids_size && !dex_range(d, d->field_ids_off, (uint64_t)d->field_ids_size * 8)) ||
        (d->method_ids_size && !dex_range(d, d->method_ids_off, (uint64_t)d->method_ids_size * 8)) ||
        (d->class_defs_size && !dex_range(d, d->class_defs_off, (uint64_t)d->class_defs_size * 32))) {
        err_set(err, "DEX tables are out of bounds");
        return 0;
    }
    /* DEX 038+ stores call_site_ids and method_handles in the map_list only
     * (there are no fixed header fields for them). Parse the map to locate
     * both tables so const-method-handle / invoke-polymorphic / invoke-custom
     * operands can be validated and translated. */
    if (d->map_off) {
        if (!dex_range(d, d->map_off, 4)) {
            err_set(err, "DEX map_list out of bounds");
            return 0;
        }
        uint32_t map_size = rd_u4(data + d->map_off);
        if (map_size > 1024u || (map_size && !dex_range(d, (uint64_t)d->map_off + 4, (uint64_t)map_size * 12))) {
            err_set(err, "DEX map_list is truncated");
            return 0;
        }
        for (uint32_t i = 0; i < map_size; i++) {
            const uint8_t *item = data + d->map_off + 4 + (size_t)i * 12;
            uint32_t type = rd_u2(item);
            uint32_t size = rd_u4(item + 4);
            uint32_t off = rd_u4(item + 8);
            if (type == 0x0007u) { /* TYPE_CALL_SITE_ID_ITEM */
                d->call_site_ids_size = size;
                d->call_site_ids_off = off;
            } else if (type == 0x0008u) { /* TYPE_METHOD_HANDLE_ITEM */
                d->method_handles_size = size;
                d->method_handles_off = off;
            }
        }
        if ((d->call_site_ids_size &&
             !dex_range(d, d->call_site_ids_off, (uint64_t)d->call_site_ids_size * 4)) ||
            (d->method_handles_size &&
             !dex_range(d, d->method_handles_off, (uint64_t)d->method_handles_size * 8))) {
            err_set(err, "DEX call_site/method_handle tables are out of bounds");
            return 0;
        }
    }
    uint32_t count = d->string_ids_size ? d->string_ids_size : 1;
    d->strings = (char **)calloc(count, sizeof(char *));
    if (!d->strings) {
        err_set(err, "out of memory");
        return 0;
    }
    return 1;
}

static void dex_free(Dex *d) {
    if (d->strings) {
        for (uint32_t i = 0; i < d->string_ids_size; i++) free(d->strings[i]);
        free(d->strings);
    }
    memset(d, 0, sizeof(*d));
}

static const char *dex_string(Dex *d, uint32_t idx) {
    if (idx >= d->string_ids_size) return NULL;
    if (d->strings[idx]) return d->strings[idx];
    uint32_t off = rd_u4(d->data + d->string_ids_off + (size_t)idx * 4);
    if (!dex_range(d, off, 2)) return NULL;
    Cur c = {d->data + off, d->size - off, 0};
    uint32_t utf16_len = 0;
    if (!cur_uleb(&c, &utf16_len)) return NULL;
    (void)utf16_len;
    if (c.pos >= c.size) return NULL;
    char *decoded = mutf8_decode(c.data + c.pos, c.size - c.pos, NULL);
    if (!decoded) return NULL;
    d->strings[idx] = decoded;
    return decoded;
}

static const char *dex_type(Dex *d, uint32_t idx) {
    if (idx >= d->type_ids_size) return NULL;
    uint32_t str_idx = rd_u4(d->data + d->type_ids_off + (size_t)idx * 4);
    return dex_string(d, str_idx);
}

static __attribute__((unused)) int dex_type_valid(const Dex *d, uint32_t idx) {
    return idx < d->type_ids_size;
}

/* Builds the method descriptor "(params)return" from proto_idx. */
static int dex_proto_signature(Dex *d, uint32_t proto_idx, Buf *out, Error *err) {
    if (proto_idx >= d->proto_ids_size) {
        err_set(err, "invalid proto index");
        return 0;
    }
    const uint8_t *proto = d->data + d->proto_ids_off + (size_t)proto_idx * 12;
    uint32_t ret_idx = rd_u4(proto + 4);
    uint32_t params_off = rd_u4(proto + 8);
    const char *ret = dex_type(d, ret_idx);
    if (!ret) {
        err_set(err, "invalid proto return type");
        return 0;
    }
    if (!buf_u1(out, '(')) return 0;
    if (params_off) {
        if (!dex_range(d, params_off, 4)) {
            err_set(err, "proto parameters out of bounds");
            return 0;
        }
        uint32_t count = rd_u4(d->data + params_off);
        if (!dex_range(d, (uint64_t)params_off + 4, (uint64_t)count * 2)) {
            err_set(err, "proto parameters out of bounds");
            return 0;
        }
        for (uint32_t i = 0; i < count; i++) {
            uint32_t tidx = rd_u2(d->data + params_off + 4 + (size_t)i * 2);
            const char *pdesc = dex_type(d, tidx);
            if (!pdesc) {
                err_set(err, "invalid proto parameter type");
                return 0;
            }
            if (!buf_str(out, pdesc)) return 0;
        }
    }
    if (!buf_u1(out, ')') || !buf_str(out, ret) || !buf_u1(out, 0)) return 0;
    return 1;
}

static int dex_method_ref(Dex *d, uint32_t method_idx, const char **cls, const char **name,
                          Buf *sig, Error *err) {
    if (method_idx >= d->method_ids_size) {
        err_set(err, "invalid method index");
        return 0;
    }
    const uint8_t *m = d->data + d->method_ids_off + (size_t)method_idx * 8;
    uint32_t class_idx = rd_u2(m);
    uint32_t proto_idx = rd_u2(m + 2);
    uint32_t name_idx = rd_u4(m + 4);
    *cls = dex_type(d, class_idx);
    *name = dex_string(d, name_idx);
    if (!*cls || !*name) {
        err_set(err, "invalid method reference");
        return 0;
    }
    sig->len = 0;
    if (!dex_proto_signature(d, proto_idx, sig, err)) return 0;
    return 1;
}

static int dex_field_ref(Dex *d, uint32_t field_idx, const char **cls, const char **name,
                         const char **type, Error *err) {
    if (field_idx >= d->field_ids_size) {
        err_set(err, "invalid field index");
        return 0;
    }
    const uint8_t *f = d->data + d->field_ids_off + (size_t)field_idx * 8;
    uint32_t class_idx = rd_u2(f);
    uint32_t type_idx = rd_u2(f + 2);
    uint32_t name_idx = rd_u4(f + 4);
    *cls = dex_type(d, class_idx);
    *type = dex_type(d, type_idx);
    *name = dex_string(d, name_idx);
    if (!*cls || !*type || !*name) {
        err_set(err, "invalid field reference");
        return 0;
    }
    return 1;
}

typedef struct {
    uint16_t handle_type;
    uint16_t member_idx;
} DexMethodHandle;

/* Reads a method_handle_item (8 bytes: handle_type, unused, member_idx, unused)
 * from the DEX 038+ method_handles table located through the map_list. */
static int dex_method_handle_ref(const Dex *d, uint32_t idx, DexMethodHandle *out, Error *err) {
    if (idx >= d->method_handles_size) {
        err_set(err, "invalid method_handle index %u", idx);
        return 0;
    }
    const uint8_t *item = d->data + d->method_handles_off + (size_t)idx * 8;
    out->handle_type = rd_u2(item);
    out->member_idx = rd_u2(item + 4);
    if (out->handle_type > 8u) {
        err_set(err, "invalid method_handle type 0x%x", out->handle_type);
        return 0;
    }
    return 1;
}

typedef struct {
    uint32_t class_idx, access_flags, superclass_idx, interfaces_off;
    uint32_t source_file_idx, annotations_off, class_data_off, static_values_off;
} ClassDef;

static int dex_class_def(const Dex *d, uint32_t index, ClassDef *out) {
    if (index >= d->class_defs_size) return 0;
    const uint8_t *p = d->data + d->class_defs_off + (size_t)index * 32;
    out->class_idx = rd_u4(p);
    out->access_flags = rd_u4(p + 4);
    out->superclass_idx = rd_u4(p + 8);
    out->interfaces_off = rd_u4(p + 12);
    out->source_file_idx = rd_u4(p + 16);
    out->annotations_off = rd_u4(p + 20);
    out->class_data_off = rd_u4(p + 24);
    out->static_values_off = rd_u4(p + 28);
    return 1;
}

typedef struct {
    uint32_t idx;
    uint32_t flags;
    uint32_t code_off;
} EncMethod;

typedef struct {
    uint32_t idx;
    uint32_t flags;
} EncField;

typedef struct {
    EncField *static_fields;
    uint32_t static_count;
    EncField *instance_fields;
    uint32_t instance_count;
    EncMethod *direct_methods;
    uint32_t direct_count;
    EncMethod *virtual_methods;
    uint32_t virtual_count;
} ClassData;

static __attribute__((unused)) void class_data_free(ClassData *cd) {
    free(cd->static_fields);
    free(cd->instance_fields);
    free(cd->direct_methods);
    free(cd->virtual_methods);
    memset(cd, 0, sizeof(*cd));
}

static int class_data_parse(const Dex *d, uint32_t off, ClassData *out, Error *err) {
    memset(out, 0, sizeof(*out));
    if (off == 0) return 1;
    if (!dex_range(d, off, 4)) {
        err_set(err, "class_data out of bounds");
        return 0;
    }
    Cur c = {d->data + off, d->size - off, 0};
    uint32_t sf = 0, inf = 0, dm = 0, vm = 0;
    if (!cur_uleb(&c, &sf) || !cur_uleb(&c, &inf) || !cur_uleb(&c, &dm) || !cur_uleb(&c, &vm)) {
        err_set(err, "malformed class_data header");
        return 0;
    }
    if ((uint64_t)sf + (uint64_t)inf > 0xFFFFFu || (uint64_t)dm + (uint64_t)vm > 0xFFFFFu) {
        err_set(err, "class_data member count too large");
        return 0;
    }
    if ((uint64_t)sf + (uint64_t)inf > (uint64_t)(c.size - c.pos) / 2 ||
        (uint64_t)dm + (uint64_t)vm > (uint64_t)(c.size - c.pos) / 3) {
        err_set(err, "class_data truncated");
        return 0;
    }
    uint64_t field_total = (uint64_t)sf + (uint64_t)inf;
    EncField *fields = field_total ? (EncField *)calloc((size_t)field_total, sizeof(EncField)) : NULL;
    if (field_total && !fields) {
        err_set(err, "out of memory");
        return 0;
    }
    uint32_t prev = 0;
    for (uint64_t i = 0; i < field_total; i++) {
        if (i == sf) prev = 0; /* static and instance field lists are delta-encoded separately */
        uint32_t diff = 0, flags = 0;
        if (!cur_uleb(&c, &diff) || !cur_uleb(&c, &flags)) {
            free(fields);
            err_set(err, "malformed encoded_field");
            return 0;
        }
        if (d->field_ids_size == 0 || diff >= d->field_ids_size || prev > (d->field_ids_size - 1) - diff) {
            free(fields);
            err_set(err, "encoded_field index out of range");
            return 0;
        }
        prev += diff;
        fields[i].idx = prev;
        fields[i].flags = flags;
    }
    uint32_t prev_m = 0;
    EncMethod *methods = (dm + vm) ? (EncMethod *)calloc((size_t)dm + vm, sizeof(EncMethod)) : NULL;
    if ((dm + vm) && !methods) {
        free(fields);
        err_set(err, "out of memory");
        return 0;
    }
    for (uint32_t i = 0; i < dm + vm; i++) {
        if (i == dm) prev_m = 0; /* direct and virtual method lists are delta-encoded separately */
        uint32_t diff = 0, flags = 0, code_off = 0;
        if (!cur_uleb(&c, &diff) || !cur_uleb(&c, &flags) || !cur_uleb(&c, &code_off)) {
            free(fields);
            free(methods);
            err_set(err, "malformed encoded_method");
            return 0;
        }
        if (d->method_ids_size == 0 || diff >= d->method_ids_size || prev_m > (d->method_ids_size - 1) - diff) {
            free(fields);
            free(methods);
            err_set(err, "encoded_method index out of range");
            return 0;
        }
        prev_m += diff;
        methods[i].idx = prev_m;
        methods[i].flags = flags;
        methods[i].code_off = code_off;
    }
    if (sf) out->static_fields = fields;
    if (inf) out->instance_fields = fields + sf;
    out->static_count = sf;
    out->instance_count = inf;
    if (dm) out->direct_methods = methods;
    if (vm) out->virtual_methods = methods + dm;
    out->direct_count = dm;
    out->virtual_count = vm;
    /* When sf == 0 but inf > 0, fields pointer is still needed for instance_fields. */
    if (sf == 0 && inf > 0) {
        /* instance_fields already points at fields; ownership is held through instance_fields. */
    }
    if (sf == 0 && inf == 0 && fields) free(fields);
    return 1;
}

/* Free helper that also frees the combined field allocation when static_count == 0. */
static void class_data_dispose(ClassData *cd) {
    /* fields allocation is contiguous: static_fields first, then instance_fields. */
    if (cd->static_count) {
        free(cd->static_fields);
    } else if (cd->instance_count) {
        free(cd->instance_fields);
    }
    free(cd->direct_methods); /* contiguous direct + virtual, direct first */
    memset(cd, 0, sizeof(*cd));
}

/* ------------------------------------------------------------------------- */
/* Encoded values (static_values)                                            */
/* ------------------------------------------------------------------------- */

enum {
    EV_BYTE = 0x00,
    EV_SHORT = 0x02,
    EV_CHAR = 0x03,
    EV_INT = 0x04,
    EV_LONG = 0x06,
    EV_FLOAT = 0x10,
    EV_DOUBLE = 0x11,
    EV_METHOD_TYPE = 0x15,
    EV_METHOD_HANDLE = 0x16,
    EV_STRING = 0x17,
    EV_TYPE = 0x18,
    EV_FIELD = 0x19,
    EV_METHOD = 0x1A,
    EV_ENUM = 0x1B,
    EV_ARRAY = 0x1C,
    EV_ANNOTATION = 0x1D,
    EV_NULL = 0x1E,
    EV_BOOLEAN = 0x1F
};

typedef struct {
    uint8_t type;
    uint8_t arg;
    int32_t i;
    int64_t j;
    uint32_t ref;
    uint32_t count;
} EncVal;

static int enc_read_le(Cur *c, int nbytes, uint64_t *out) {
    if (nbytes < 1 || nbytes > 8 || (size_t)nbytes > c->size - c->pos) return 0;
    uint64_t v = 0;
    for (int i = 0; i < nbytes; i++) v |= (uint64_t)c->data[c->pos + (size_t)i] << (8 * i);
    c->pos += (size_t)nbytes;
    *out = v;
    return 1;
}

static int64_t sign_extend(uint64_t v, int nbytes) {
    int bits = nbytes * 8;
    if (bits >= 64) return (int64_t)v;
    uint64_t sign = (uint64_t)1 << (bits - 1);
    if (v & sign) v |= ~(uint64_t)0 << bits;
    return (int64_t)v;
}

static int enc_read_value(Cur *c, const Dex *d, EncVal *out, int depth) {
    memset(out, 0, sizeof(*out));
    if (depth > 32 || c->pos >= c->size) return 0;
    uint8_t header = c->data[c->pos++];
    uint32_t arg = (header >> 5) & 0x07u;
    uint32_t type = header & 0x1Fu;
    out->type = (uint8_t)type;
    out->arg = (uint8_t)arg;
    uint64_t raw = 0;
    int nbytes = (int)arg + 1;
    switch (type) {
    case EV_BYTE:
        if (arg != 0 || !enc_read_le(c, 1, &raw)) return 0;
        out->i = (int32_t)sign_extend(raw, 1);
        break;
    case EV_SHORT:
        if (arg > 1 || !enc_read_le(c, nbytes, &raw)) return 0;
        out->i = (int32_t)sign_extend(raw, nbytes);
        break;
    case EV_CHAR:
        if (arg > 1 || !enc_read_le(c, nbytes, &raw)) return 0;
        out->i = (int32_t)(raw & 0xFFFFu);
        break;
    case EV_INT:
        if (arg > 3 || !enc_read_le(c, nbytes, &raw)) return 0;
        out->i = (int32_t)sign_extend(raw, nbytes);
        break;
    case EV_LONG:
        if (arg > 7 || !enc_read_le(c, nbytes, &raw)) return 0;
        out->j = sign_extend(raw, nbytes);
        break;
    case EV_FLOAT: {
        if (arg > 3 || !enc_read_le(c, nbytes, &raw)) return 0;
        uint32_t bits = (uint32_t)(raw << ((4 - nbytes) * 8));
        out->i = (int32_t)bits;
        break;
    }
    case EV_DOUBLE: {
        if (arg > 7 || !enc_read_le(c, nbytes, &raw)) return 0;
        uint64_t bits = raw << ((8 - nbytes) * 8);
        out->j = (int64_t)bits;
        break;
    }
    case EV_METHOD_TYPE:
    case EV_METHOD_HANDLE:
    case EV_STRING:
    case EV_TYPE:
    case EV_FIELD:
    case EV_METHOD:
    case EV_ENUM:
        if (arg > 3 || !enc_read_le(c, nbytes, &raw)) return 0;
        out->ref = (uint32_t)raw;
        if (type == EV_STRING && out->ref >= d->string_ids_size) return 0;
        if (type == EV_TYPE && out->ref >= d->type_ids_size) return 0;
        if ((type == EV_FIELD || type == EV_ENUM) && out->ref >= d->field_ids_size) return 0;
        if (type == EV_METHOD && out->ref >= d->method_ids_size) return 0;
        if (type == EV_METHOD_TYPE && out->ref >= d->proto_ids_size) return 0;
        break;
    case EV_ARRAY: {
        if (arg != 0 || !cur_uleb(c, &out->count) || out->count > 65536u) return 0;
        for (uint32_t i = 0; i < out->count; i++) {
            EncVal skip;
            if (!enc_read_value(c, d, &skip, depth + 1)) return 0;
        }
        break;
    }
    case EV_ANNOTATION: {
        if (arg != 0) return 0;
        uint32_t type_idx = 0, size = 0;
        if (!cur_uleb(c, &type_idx) || type_idx >= d->type_ids_size) return 0;
        if (!cur_uleb(c, &size) || size > 65536u) return 0;
        out->ref = type_idx;
        out->count = size;
        for (uint32_t i = 0; i < size; i++) {
            uint32_t name_idx = 0;
            EncVal skip;
            if (!cur_uleb(c, &name_idx) || name_idx >= d->string_ids_size) return 0;
            if (!enc_read_value(c, d, &skip, depth + 1)) return 0;
        }
        break;
    }
    case EV_NULL:
        if (arg != 0) return 0;
        break;
    case EV_BOOLEAN:
        if (arg > 1) return 0;
        out->i = (int32_t)arg;
        break;
    default:
        return 0;
    }
    return 1;
}

static int parse_static_values(Dex *d, uint32_t off, EncVal **out, uint32_t *out_count, Error *err) {
    *out = NULL;
    *out_count = 0;
    if (off == 0) return 1;
    if (!dex_range(d, off, 1)) {
        err_set(err, "static_values out of bounds");
        return 0;
    }
    Cur c = {d->data + off, d->size - off, 0};
    uint32_t count = 0;
    if (!cur_uleb(&c, &count) || count > 65536u) {
        err_set(err, "invalid static_values array");
        return 0;
    }
    if (count == 0) return 1;
    EncVal *vals = (EncVal *)calloc(count, sizeof(EncVal));
    if (!vals) {
        err_set(err, "out of memory");
        return 0;
    }
    for (uint32_t i = 0; i < count; i++) {
        if (!enc_read_value(&c, d, &vals[i], 0)) {
            free(vals);
            err_set(err, "malformed static_values entry");
            return 0;
        }
    }
    *out = vals;
    *out_count = count;
    return 1;
}

/* ------------------------------------------------------------------------- */
/* ZIP writer (stored entries, CRC32, no zlib)                               */
/* ------------------------------------------------------------------------- */

static void crc32_table(uint32_t table[256]) {
    for (uint32_t i = 0; i < 256; i++) {
        uint32_t c = i;
        for (int k = 0; k < 8; k++) c = (c & 1) ? (0xEDB88320u ^ (c >> 1)) : (c >> 1);
        table[i] = c;
    }
}

static uint32_t crc32_update(uint32_t crc, const uint8_t *data, size_t len, const uint32_t table[256]) {
    for (size_t i = 0; i < len; i++) crc = table[(crc ^ data[i]) & 0xFF] ^ (crc >> 8);
    return crc;
}

typedef struct {
    const char *name;
    const uint8_t *data;
    size_t size;
} ZipEntry;

static int zip_write(const char *path, const ZipEntry *entries, size_t count, Error *err) {
    if (!path || !entries || count == 0 || count > 65535) {
        err_set(err, "invalid ZIP arguments");
        return 0;
    }
    uint32_t table[256];
    crc32_table(table);
    Buf out = {0};
    uint32_t *offsets = (uint32_t *)calloc(count, sizeof(uint32_t));
    uint32_t *crcs = (uint32_t *)calloc(count, sizeof(uint32_t));
    if (!offsets || !crcs) {
        free(offsets);
        free(crcs);
        err_set(err, "out of memory");
        return 0;
    }
    int ok = 1;
    for (size_t i = 0; i < count && ok; i++) {
        const ZipEntry *e = &entries[i];
        size_t name_len = strlen(e->name);
        if (e->size > 0xFFFFFFFFu || name_len > 0xFFFF || out.len > 0xFFFFFFFFu) {
            err_set(err, "ZIP entry too large");
            ok = 0;
            break;
        }
        if (e->size > 0xFFFFFFFFu) {
            err_set(err, "ZIP entry too large");
            ok = 0;
            break;
        }
        offsets[i] = (uint32_t)out.len;
        crcs[i] = crc32_update(0xFFFFFFFFu, e->data, e->size, table) ^ 0xFFFFFFFFu;
        ok = buf_u4(&out, 0x04034b50u) && buf_u2(&out, 20) && buf_u2(&out, 0x0800) &&
             buf_u2(&out, 0) && buf_u2(&out, 0) && buf_u2(&out, 0x0021) &&
             buf_u4(&out, crcs[i]) && buf_u4(&out, (uint32_t)e->size) &&
             buf_u4(&out, (uint32_t)e->size) && buf_u2(&out, (uint32_t)name_len) &&
             buf_u2(&out, 0) && buf_put(&out, e->name, name_len) &&
             buf_put(&out, e->data, e->size);
    }
    uint32_t cd_offset = (uint32_t)out.len;
    uint32_t cd_size = 0;
    for (size_t i = 0; i < count && ok; i++) {
        const ZipEntry *e = &entries[i];
        size_t name_len = strlen(e->name);
        cd_size += (uint32_t)(46 + name_len);
        ok = buf_u4(&out, 0x02014b50u) && buf_u2(&out, 20) && buf_u2(&out, 20) &&
             buf_u2(&out, 0x0800) && buf_u2(&out, 0) && buf_u2(&out, 0) &&
             buf_u2(&out, 0x0021) && buf_u4(&out, crcs[i]) &&
             buf_u4(&out, (uint32_t)e->size) && buf_u4(&out, (uint32_t)e->size) &&
             buf_u2(&out, (uint32_t)name_len) && buf_u2(&out, 0) && buf_u2(&out, 0) &&
             buf_u2(&out, 0) && buf_u2(&out, 0) && buf_u4(&out, 0) &&
             buf_u4(&out, offsets[i]) && buf_put(&out, e->name, name_len);
    }
    ok = ok && buf_u4(&out, 0x06054b50u) && buf_u2(&out, 0) && buf_u2(&out, 0) &&
         buf_u2(&out, (uint32_t)count) && buf_u2(&out, (uint32_t)count) &&
         buf_u4(&out, cd_size) && buf_u4(&out, cd_offset) && buf_u2(&out, 0);
    free(offsets);
    free(crcs);
    if (!ok) {
        buf_free(&out);
        err_set(err, "out of memory while writing JAR");
        return 0;
    }
    FILE *f = fopen(path, "wb");
    if (!f) {
        buf_free(&out);
        err_set(err, "cannot open %s for writing", path);
        return 0;
    }
    size_t total_len = out.len;
    size_t written = fwrite(out.data, 1, total_len, f);
    int close_ok = fclose(f) == 0;
    buf_free(&out);
    if (written == total_len && close_ok) return 1;
    err_set(err, "write error on %s", path);
    return 0;
}

/* ------------------------------------------------------------------------- */
/* Constant pool builder                                                     */
/* ------------------------------------------------------------------------- */

typedef struct {
    uint8_t tag;
    uint16_t x;
    uint16_t y;
    uint32_t u32;
    uint64_t u64;
    uint8_t *utf8;
    uint32_t utf8_len;
} CpEntry;

typedef struct {
    CpEntry *entries; /* index i is constant-pool index i+1; placeholders have tag 0 */
    uint32_t count;   /* slots used (long/double count twice) */
    uint32_t cap;
    uint16_t *slots;  /* open-addressing table -> 1-based CP index, 0 = empty */
    uint32_t slot_cap;
    int oom;
} Cp;

static void cp_free(Cp *cp) {
    if (cp->entries) {
        for (uint32_t i = 0; i < cp->count; i++) free(cp->entries[i].utf8);
        free(cp->entries);
    }
    free(cp->slots);
    memset(cp, 0, sizeof(*cp));
}

static uint32_t cp_hash_entry(const CpEntry *e) {
    uint32_t h = 2166136261u;
    h ^= e->tag;
    h *= 16777619u;
    h ^= e->x;
    h *= 16777619u;
    h ^= e->y;
    h *= 16777619u;
    h ^= e->u32;
    h *= 16777619u;
    h ^= (uint32_t)(e->u64 & 0xFFFFFFFFu);
    h *= 16777619u;
    h ^= (uint32_t)(e->u64 >> 32);
    h *= 16777619u;
    for (uint32_t i = 0; i < e->utf8_len; i++) {
        h ^= e->utf8[i];
        h *= 16777619u;
    }
    return h;
}

static int cp_entry_equal(const CpEntry *a, const CpEntry *b) {
    if (a->tag != b->tag || a->x != b->x || a->y != b->y || a->u32 != b->u32 || a->u64 != b->u64) return 0;
    if (a->tag == 1) {
        return a->utf8_len == b->utf8_len &&
               (a->utf8_len == 0 || memcmp(a->utf8, b->utf8, a->utf8_len) == 0);
    }
    return 1;
}

static int cp_rehash(Cp *cp, uint32_t new_cap) {
    uint16_t *slots = (uint16_t *)calloc(new_cap, sizeof(uint16_t));
    if (!slots) return 0;
    free(cp->slots);
    cp->slots = slots;
    cp->slot_cap = new_cap;
    for (uint32_t i = 0; i < cp->count; i++) {
        CpEntry *e = &cp->entries[i];
        if (e->tag == 0) continue;
        uint32_t mask = new_cap - 1;
        uint32_t pos = cp_hash_entry(e) & mask;
        while (slots[pos] != 0) pos = (pos + 1) & mask;
        slots[pos] = (uint16_t)(i + 1);
    }
    return 1;
}

static int cp_grow_entries(Cp *cp, uint32_t extra) {
    if (cp->count + extra > 65534u) {
        cp->oom = 1;
        return 0;
    }
    if (cp->count + extra <= cp->cap) return 1;
    uint32_t cap = cp->cap ? cp->cap : 64;
    while (cap < cp->count + extra) cap *= 2;
    CpEntry *grown = (CpEntry *)realloc(cp->entries, (size_t)cap * sizeof(CpEntry));
    if (!grown) {
        cp->oom = 1;
        return 0;
    }
    memset(grown + cp->cap, 0, (size_t)(cap - cp->cap) * sizeof(CpEntry));
    cp->entries = grown;
    cp->cap = cap;
    return 1;
}

/* Adds (or reuses) a constant-pool entry. Returns the 1-based index, 0 on failure. */
static uint16_t cp_add(Cp *cp, const CpEntry *src) {
    if (cp->oom) return 0;
    if (src->tag == 0) return 0;
    if (!cp->slots || (cp->count + 2) * 2 > cp->slot_cap) {
        if (!cp_rehash(cp, cp->slot_cap ? cp->slot_cap * 2 : 128)) {
            cp->oom = 1;
            return 0;
        }
    }
    uint32_t extra = (src->tag == 5 || src->tag == 6) ? 2u : 1u;
    if (cp->count + extra > 65534u) {
        cp->oom = 1;
        return 0;
    }
    uint32_t mask = cp->slot_cap - 1;
    uint32_t pos = cp_hash_entry(src) & mask;
    while (cp->slots[pos] != 0) {
        uint16_t idx = cp->slots[pos];
        CpEntry *existing = &cp->entries[idx - 1];
        if (cp_entry_equal(existing, src)) return idx;
        pos = (pos + 1) & mask;
    }
    if (!cp_grow_entries(cp, extra)) return 0;
    uint32_t index = cp->count + 1;
    CpEntry copy = *src;
    cp->entries[cp->count++] = copy;
    if (extra == 2) {
        CpEntry placeholder;
        memset(&placeholder, 0, sizeof(placeholder));
        cp->entries[cp->count++] = placeholder;
    }
    cp->slots[pos] = (uint16_t)index;
    return (uint16_t)index;
}

static uint16_t cp_utf8(Cp *cp, const char *s) {
    Buf enc = {0};
    if (!utf8_to_mutf8((const uint8_t *)s, strlen(s), &enc) || enc.len > 65535) {
        buf_free(&enc);
        cp->oom = 1;
        return 0;
    }
    CpEntry e;
    memset(&e, 0, sizeof(e));
    e.tag = 1;
    e.utf8 = enc.data ? enc.data : (uint8_t *)calloc(1, 1);
    e.utf8_len = (uint32_t)enc.len;
    if (!e.utf8) {
        cp->oom = 1;
        return 0;
    }
    uint16_t idx = cp_add(cp, &e);
    if (!idx) free(e.utf8);
    return idx;
}

static uint16_t cp_class_internal(Cp *cp, const char *internal_name) {
    uint16_t name_idx = cp_utf8(cp, internal_name);
    if (!name_idx) return 0;
    CpEntry e;
    memset(&e, 0, sizeof(e));
    e.tag = 7;
    e.x = name_idx;
    return cp_add(cp, &e);
}

static uint16_t cp_class_desc(Cp *cp, const char *desc) {
    if (!desc) return 0;
    if (desc[0] == '[') return cp_class_internal(cp, desc);
    if (desc[0] == 'L') {
        size_t len = strlen(desc);
        char *inner = (char *)malloc(len + 1);
        if (!inner) {
            cp->oom = 1;
            return 0;
        }
        size_t out = 0;
        for (size_t i = 1; i < len; i++) {
            if (desc[i] == ';' && i + 1 == len) break;
            inner[out++] = desc[i];
        }
        inner[out] = 0;
        uint16_t idx = cp_class_internal(cp, inner);
        free(inner);
        return idx;
    }
    return cp_class_internal(cp, desc);
}

static uint16_t cp_string(Cp *cp, const char *utf8) {
    uint16_t u = cp_utf8(cp, utf8 ? utf8 : "");
    if (!u) return 0;
    CpEntry e;
    memset(&e, 0, sizeof(e));
    e.tag = 8;
    e.x = u;
    return cp_add(cp, &e);
}

static uint16_t cp_int(Cp *cp, int32_t value) {
    CpEntry e;
    memset(&e, 0, sizeof(e));
    e.tag = 3;
    e.u32 = (uint32_t)value;
    return cp_add(cp, &e);
}

static uint16_t cp_float_bits(Cp *cp, uint32_t bits) {
    CpEntry e;
    memset(&e, 0, sizeof(e));
    e.tag = 4;
    e.u32 = bits;
    return cp_add(cp, &e);
}

static uint16_t cp_long(Cp *cp, int64_t value) {
    CpEntry e;
    memset(&e, 0, sizeof(e));
    e.tag = 5;
    e.u64 = (uint64_t)value;
    return cp_add(cp, &e);
}

static uint16_t cp_double_bits(Cp *cp, uint64_t bits) {
    CpEntry e;
    memset(&e, 0, sizeof(e));
    e.tag = 6;
    e.u64 = bits;
    return cp_add(cp, &e);
}

static uint16_t cp_name_type(Cp *cp, const char *name, const char *desc) {
    uint16_t n = cp_utf8(cp, name);
    uint16_t d = cp_utf8(cp, desc);
    if (!n || !d) return 0;
    CpEntry e;
    memset(&e, 0, sizeof(e));
    e.tag = 12;
    e.x = n;
    e.y = d;
    return cp_add(cp, &e);
}

static uint16_t cp_member(Cp *cp, uint8_t tag, const char *class_desc, const char *name, const char *desc) {
    uint16_t c = cp_class_desc(cp, class_desc);
    uint16_t nt = cp_name_type(cp, name, desc);
    if (!c || !nt) return 0;
    CpEntry e;
    memset(&e, 0, sizeof(e));
    e.tag = tag;
    e.x = c;
    e.y = nt;
    return cp_add(cp, &e);
}

static int cp_write(const Cp *cp, Buf *out) {
    if (cp->count + 1 > 65535u) return 0;
    if (!be_u2(out, cp->count + 1)) return 0;
    for (uint32_t i = 0; i < cp->count; i++) {
        const CpEntry *e = &cp->entries[i];
        if (e->tag == 0) continue;
        if (!buf_u1(out, e->tag)) return 0;
        switch (e->tag) {
        case 1:
            if (e->utf8_len > 65535u || !be_u2(out, e->utf8_len) || !buf_put(out, e->utf8, e->utf8_len)) return 0;
            break;
        case 3:
        case 4:
            if (!be_u4(out, e->u32)) return 0;
            break;
        case 5:
        case 6:
            if (!be_u4(out, (uint32_t)(e->u64 >> 32)) || !be_u4(out, (uint32_t)(e->u64 & 0xFFFFFFFFu))) return 0;
            break;
        case 7:
        case 8:
            if (!be_u2(out, e->x)) return 0;
            break;
        case 9:
        case 10:
        case 11:
        case 12:
            if (!be_u2(out, e->x) || !be_u2(out, e->y)) return 0;
            break;
        default:
            return 0;
        }
    }
    return 1;
}

/* ------------------------------------------------------------------------- */
/* Descriptor and opcode helpers                                             */
/* ------------------------------------------------------------------------- */

enum { DK_INT = 1, DK_FLOAT = 2, DK_LONG = 3, DK_DOUBLE = 4, DK_REF = 5 };

static int desc_kind(const char *d) {
    if (!d || !*d) return DK_INT;
    switch (d[0]) {
    case 'J': return DK_LONG;
    case 'D': return DK_DOUBLE;
    case 'F': return DK_FLOAT;
    case 'L':
    case '[': return DK_REF;
    default: return DK_INT;
    }
}

static int kind_slots(int kind) { return (kind == DK_LONG || kind == DK_DOUBLE) ? 2 : 1; }

static __attribute__((unused)) int desc_slots(const char *d) { return kind_slots(desc_kind(d)); }

static char desc_return_char(const char *sig) {
    if (!sig) return 'V';
    const char *close = strchr(sig, ')');
    if (!close || !close[1]) return 'V';
    return close[1];
}

enum { AE_NONE = 0, AE_INT = 1, AE_FLOAT = 2, AE_LONG = 3, AE_DOUBLE = 4, AE_REF = 5, AE_BOOL = 6, AE_BYTE = 7, AE_CHAR = 8, AE_SHORT = 9 };

static int array_elem_from_desc(const char *desc) {
    if (!desc || desc[0] != '[' || !desc[1]) return AE_NONE;
    switch (desc[1]) {
    case 'I': return AE_INT;
    case 'F': return AE_FLOAT;
    case 'J': return AE_LONG;
    case 'D': return AE_DOUBLE;
    case 'Z': return AE_BOOL;
    case 'B': return AE_BYTE;
    case 'C': return AE_CHAR;
    case 'S': return AE_SHORT;
    case 'L':
    case '[': return AE_REF;
    default: return AE_NONE;
    }
}

static int elem_kind(int elem) {
    switch (elem) {
    case AE_FLOAT: return DK_FLOAT;
    case AE_LONG: return DK_LONG;
    case AE_DOUBLE: return DK_DOUBLE;
    case AE_REF: return DK_REF;
    default: return DK_INT;
    }
}

static int newarray_atype(int elem) {
    switch (elem) {
    case AE_BOOL: return 4;
    case AE_CHAR: return 5;
    case AE_FLOAT: return 6;
    case AE_DOUBLE: return 7;
    case AE_BYTE: return 8;
    case AE_SHORT: return 9;
    case AE_INT: return 10;
    case AE_LONG: return 11;
    default: return 10;
    }
}

static uint8_t jvm_array_load(int elem) {
    switch (elem) {
    case AE_FLOAT: return 0x30; /* faload */
    case AE_LONG: return 0x2f;  /* laload */
    case AE_DOUBLE: return 0x31;/* daload */
    case AE_REF: return 0x32;   /* aaload */
    case AE_BOOL:
    case AE_BYTE: return 0x33;  /* baload */
    case AE_CHAR: return 0x34;  /* caload */
    case AE_SHORT: return 0x35; /* saload */
    default: return 0x2e;       /* iaload */
    }
}

static uint8_t jvm_array_store(int elem) {
    switch (elem) {
    case AE_FLOAT: return 0x51; /* fastore */
    case AE_LONG: return 0x50;  /* lastore */
    case AE_DOUBLE: return 0x52;/* dastore */
    case AE_REF: return 0x53;   /* aastore */
    case AE_BOOL:
    case AE_BYTE: return 0x54;  /* bastore */
    case AE_CHAR: return 0x55;  /* castore */
    case AE_SHORT: return 0x56; /* sastore */
    default: return 0x4f;       /* iastore */
    }
}

static int dex_opcode_length(uint8_t op) {
    switch (op) {
    case 0x00: case 0x01: case 0x04: case 0x07: case 0x0a: case 0x0b: case 0x0c: case 0x0d:
    case 0x0e: case 0x0f: case 0x10: case 0x11: case 0x12: case 0x1d: case 0x1e: case 0x21:
    case 0x27: case 0x28:
    case 0x7b: case 0x7c: case 0x7d: case 0x7e: case 0x7f: case 0x80: case 0x81: case 0x82:
    case 0x83: case 0x84: case 0x85: case 0x86: case 0x87: case 0x88: case 0x89: case 0x8a:
    case 0x8b: case 0x8c: case 0x8d: case 0x8e: case 0x8f:
    case 0xb0: case 0xb1: case 0xb2: case 0xb3: case 0xb4: case 0xb5: case 0xb6: case 0xb7:
    case 0xb8: case 0xb9: case 0xba: case 0xbb: case 0xbc: case 0xbd: case 0xbe: case 0xbf:
    case 0xc0: case 0xc1: case 0xc2: case 0xc3: case 0xc4: case 0xc5: case 0xc6: case 0xc7:
    case 0xc8: case 0xc9: case 0xca: case 0xcb: case 0xcc: case 0xcd: case 0xce: case 0xcf:
        return 1;
    case 0x02: case 0x05: case 0x08: case 0x13: case 0x15: case 0x16: case 0x19:
    case 0x1a: case 0x1c: case 0x1f: case 0x20: case 0x22: case 0x23: case 0x29:
    case 0x2d: case 0x2e: case 0x2f: case 0x30: case 0x31:
    case 0x32: case 0x33: case 0x34: case 0x35: case 0x36: case 0x37:
    case 0x38: case 0x39: case 0x3a: case 0x3b: case 0x3c: case 0x3d:
    case 0x44: case 0x45: case 0x46: case 0x47: case 0x48: case 0x49: case 0x4a:
    case 0x4b: case 0x4c: case 0x4d: case 0x4e: case 0x4f: case 0x50: case 0x51:
    case 0x52: case 0x53: case 0x54: case 0x55: case 0x56: case 0x57: case 0x58:
    case 0x59: case 0x5a: case 0x5b: case 0x5c: case 0x5d: case 0x5e: case 0x5f:
    case 0x60: case 0x61: case 0x62: case 0x63: case 0x64: case 0x65: case 0x66:
    case 0x67: case 0x68: case 0x69: case 0x6a: case 0x6b: case 0x6c: case 0x6d:
    case 0x90: case 0x91: case 0x92: case 0x93: case 0x94: case 0x95: case 0x96: case 0x97:
    case 0x98: case 0x99: case 0x9a: case 0x9b: case 0x9c: case 0x9d: case 0x9e: case 0x9f:
    case 0xa0: case 0xa1: case 0xa2: case 0xa3: case 0xa4: case 0xa5: case 0xa6: case 0xa7:
    case 0xa8: case 0xa9: case 0xaa: case 0xab: case 0xac: case 0xad: case 0xae: case 0xaf:
    case 0xd0: case 0xd1: case 0xd2: case 0xd3: case 0xd4: case 0xd5: case 0xd6: case 0xd7:
    case 0xd8: case 0xd9: case 0xda: case 0xdb: case 0xdc: case 0xdd: case 0xde: case 0xdf:
    case 0xe0: case 0xe1: case 0xe2: case 0xfe: case 0xff:
        return 2;
    case 0x03: case 0x06: case 0x09: case 0x14: case 0x17: case 0x1b:
    case 0x24: case 0x25: case 0x26: case 0x2a: case 0x2b: case 0x2c:
    case 0x6e: case 0x6f: case 0x70: case 0x71: case 0x72:
    case 0x74: case 0x75: case 0x76: case 0x77: case 0x78:
    case 0xfc: case 0xfd:
        return 3;
    case 0xfa: case 0xfb:
        return 4;
    case 0x18:
        return 5;
    default:
        return 0; /* unused / invalid opcode */
    }
}

static uint16_t u2_at(const uint8_t *insns, uint32_t index) {
    return rd_u2(insns + (size_t)index * 2);
}

/* Length in 16-bit code units of the instruction or payload at `pc`. */
static uint32_t dex_insn_length(const uint8_t *insns, uint32_t insns_size, uint32_t pc) {
    if (pc >= insns_size) return 0;
    uint16_t u0 = rd_u2(insns + (size_t)pc * 2);
    uint8_t op = (uint8_t)(u0 & 0xFF);
    if (op == 0x00) {
        if (u0 == 0x0100u) {
            if ((uint64_t)pc + 2 > insns_size) return 0;
            uint32_t size = rd_u2(insns + (size_t)(pc + 1) * 2);
            return 4u + 2u * size;
        }
        if (u0 == 0x0200u) {
            if ((uint64_t)pc + 2 > insns_size) return 0;
            uint32_t size = rd_u2(insns + (size_t)(pc + 1) * 2);
            return 2u + 4u * size;
        }
        if (u0 == 0x0300u) {
            if ((uint64_t)pc + 4 > insns_size) return 0;
            uint32_t width = rd_u2(insns + (size_t)(pc + 1) * 2);
            uint32_t size = rd_u4(insns + (size_t)(pc + 2) * 2);
            if (width == 0 || size > insns_size * 2u) return 0;
            return 4u + (((uint64_t)width * size) + 1) / 2;
        }
    }
    return (uint32_t)dex_opcode_length(op);
}

static int32_t u4_at(const uint8_t *insns, uint32_t index, uint32_t insns_size);

static int32_t s4_units(const uint8_t *insns, uint32_t index, uint32_t insns_size) {
    if (index + 2 > insns_size) return 0;
    uint32_t lo = u2_at(insns, index);
    uint32_t hi = u2_at(insns, index + 1);
    uint32_t v = lo | (hi << 16);
    return (int32_t)v;
}

static __attribute__((unused)) int32_t u4_at(const uint8_t *insns, uint32_t index, uint32_t insns_size) {
    return s4_units(insns, index, insns_size);
}

static __attribute__((unused)) int32_t s16_units(const uint8_t *insns, uint32_t index, uint32_t insns_size) {
    if (index >= insns_size) return 0;
    int16_t v = (int16_t)u2_at(insns, index);
    return v;
}

static __attribute__((unused)) int8_t s8_units(const uint8_t *insns, uint32_t index, uint32_t insns_size) {
    if (index >= insns_size) return 0;
    return (int8_t)((u2_at(insns, index) >> 8) & 0xFF);
}

static uint16_t u16_units_at(const uint8_t *insns, uint32_t index, uint32_t insns_size) {
    if (index >= insns_size) return 0;
    return u2_at(insns, index);
}

/* ------------------------------------------------------------------------- */
/* Bytecode emitter helpers                                                  */
/* ------------------------------------------------------------------------- */

static int emit_u1(Buf *b, uint32_t v) { return buf_u1(b, v); }
static int emit_u2(Buf *b, uint32_t v) { return be_u2(b, v); }
static int emit_u4(Buf *b, uint32_t v) { return be_u4(b, v); }

static int emit_ldc_index(Buf *b, uint16_t index) {
    if (!index) return 0;
    if (index <= 255) return emit_u1(b, 0x12) && emit_u1(b, index);
    return emit_u1(b, 0x13) && emit_u2(b, index);
}

static int emit_push_int(Buf *b, Cp *cp, int32_t v) {
    if (v >= -1 && v <= 5) return emit_u1(b, (uint32_t)(0x03 + v));
    if (v >= -128 && v <= 127) return emit_u1(b, 0x10) && emit_u1(b, (uint32_t)(v & 0xFF));
    if (v >= -32768 && v <= 32767) return emit_u1(b, 0x11) && emit_u2(b, (uint32_t)(v & 0xFFFF));
    uint16_t idx = cp_int(cp, v);
    return idx && emit_ldc_index(b, idx);
}

static int emit_push_float_bits(Buf *b, Cp *cp, uint32_t bits) {
    if (bits == 0) return emit_u1(b, 0x0b);
    if (bits == 0x3F800000u) return emit_u1(b, 0x0c);
    if (bits == 0x40000000u) return emit_u1(b, 0x0d);
    uint16_t idx = cp_float_bits(cp, bits);
    return idx && emit_ldc_index(b, idx);
}

static int emit_push_long(Buf *b, Cp *cp, int64_t v) {
    if (v == 0) return emit_u1(b, 0x09);
    if (v == 1) return emit_u1(b, 0x0a);
    uint16_t idx = cp_long(cp, v);
    return idx && emit_u1(b, 0x14) && emit_u2(b, idx);
}

static int emit_push_double_bits(Buf *b, Cp *cp, uint64_t bits) {
    if (bits == 0) return emit_u1(b, 0x0e);
    if (bits == 0x3FF0000000000000ull) return emit_u1(b, 0x0f);
    uint16_t idx = cp_double_bits(cp, bits);
    return idx && emit_u1(b, 0x14) && emit_u2(b, idx);
}

static int emit_load(Buf *b, uint32_t local, int kind) {
    uint8_t op;
    switch (kind) {
    case DK_LONG: op = 0x16; break;
    case DK_FLOAT: op = 0x17; break;
    case DK_DOUBLE: op = 0x18; break;
    case DK_REF: op = 0x19; break;
    default: op = 0x15; break;
    }
    if (local <= 255) return emit_u1(b, op) && emit_u1(b, local);
    return emit_u1(b, 0xc4) && emit_u1(b, op) && emit_u2(b, local);
}

static int emit_store(Buf *b, uint32_t local, int kind) {
    uint8_t op;
    switch (kind) {
    case DK_LONG: op = 0x37; break;
    case DK_FLOAT: op = 0x38; break;
    case DK_DOUBLE: op = 0x39; break;
    case DK_REF: op = 0x3a; break;
    default: op = 0x36; break;
    }
    if (local <= 255) return emit_u1(b, op) && emit_u1(b, local);
    return emit_u1(b, 0xc4) && emit_u1(b, op) && emit_u2(b, local);
}

/* ------------------------------------------------------------------------- */
/* Method translator state                                                   */
/* ------------------------------------------------------------------------- */

typedef struct {
    uint32_t pos;       /* position of the offset field inside the code buffer */
    uint32_t base;      /* jvm pc the relative offset is computed from */
    uint32_t target_pc; /* target DEX code-unit address */
    uint8_t rel16;      /* 1 = 2-byte signed offset, 0 = 4-byte signed offset */
} BranchPatch;

typedef struct {
    uint32_t start_pc;  /* DEX code units, inclusive */
    uint32_t end_pc;    /* DEX code units, exclusive */
    uint32_t handler_pc;
    int32_t catch_type_idx; /* DEX type index, or -1 for catch-all */
} TryEntry;

typedef struct {
    uint32_t start;
    uint32_t end;
} PayloadSpan;

typedef struct {
    const Dex *dex;
    const ClassDef *def;
    Cp *cp;
    const char *class_desc;
    const char *super_desc;
    const char *method_name;
    const char *method_sig;
    uint32_t method_flags;
    const uint8_t *insns;
    uint32_t insns_size;
    uint16_t registers_size;
    uint16_t ins_size;
    uint32_t local_base;
    uint32_t *pc_map;
    int *pc_emitted;
    BranchPatch *patches;
    size_t patch_count, patch_cap;
    TryEntry *tries;
    size_t try_count, try_cap;
    PayloadSpan *spans;
    size_t span_count, span_cap;
    uint32_t *handler_pcs;
    size_t handler_count, handler_cap;
    Buf code;
    int max_stack_est;
    int pending;
    int pending_kind;
    int pending_elem;
    uint8_t *reg_hint;
    uint8_t *reg_elem;
    int return_kind;
    Error *err;
    int failed;
    int cur_opcode_valid;
    uint8_t cur_opcode;
    uint32_t cur_pc;
} Mex;

static int mex_fail(Mex *m, const char *fmt, ...) {
    if (!m->failed) {
        va_list ap;
        va_start(ap, fmt);
        vsnprintf(m->err->msg, sizeof(m->err->msg), fmt, ap);
        va_end(ap);
        if (m->cur_opcode_valid && !m->err->has_opcode) {
            m->err->has_opcode = 1;
            m->err->bad_opcode = m->cur_opcode;
            m->err->bad_pc = m->cur_pc;
        }
        m->err->set = 1;
        m->failed = 1;
    }
    return 0;
}

static int mex_reg_ok(Mex *m, uint32_t reg) {
    if (reg >= m->registers_size) {
        mex_fail(m, "%s.%s: register v%u out of range (registers=%u)", m->method_name, m->method_sig, reg,
                 m->registers_size);
        return 0;
    }
    return 1;
}

/* Each DEX register owns one JVM local slot per JVM kind. Dalvik registers are
 * untyped and real applications reuse a register for an int on one branch and
 * an object on another; the JVM verifier requires every local slot to keep a
 * single kind along all control-flow paths. Stride layout (7 slots):
 *   +0 int, +1..+2 long, +3 float, +4..+5 double, +6 reference. */
enum { REG_LOCAL_STRIDE = 7 };

static uint32_t reg_local_offset(int kind) {
    switch (kind) {
    case DK_LONG: return 1;
    case DK_FLOAT: return 3;
    case DK_DOUBLE: return 4;
    case DK_REF: return 6;
    default: return 0;
    }
}

static uint32_t mex_reg_local(const Mex *m, uint32_t reg, int kind) {
    return m->local_base + reg * (uint32_t)REG_LOCAL_STRIDE + reg_local_offset(kind);
}

static int mex_load_reg(Mex *m, uint32_t reg, int kind) {
    if (!mex_reg_ok(m, reg)) return 0;
    return emit_load(&m->code, mex_reg_local(m, reg, kind), kind);
}

static int mex_store_reg(Mex *m, uint32_t reg, int kind) {
    if (!mex_reg_ok(m, reg)) return 0;
    m->reg_hint[reg] = (uint8_t)kind;
    return emit_store(&m->code, mex_reg_local(m, reg, kind), kind);
}

static int mex_add_patch(Mex *m, uint32_t pos, uint32_t base, uint32_t target_pc, int rel16) {
    if (m->patch_count == m->patch_cap) {
        size_t cap = m->patch_cap ? m->patch_cap * 2 : 32;
        BranchPatch *grown = (BranchPatch *)realloc(m->patches, cap * sizeof(BranchPatch));
        if (!grown) return mex_fail(m, "%s.%s: out of memory", m->method_name, m->method_sig);
        m->patches = grown;
        m->patch_cap = cap;
    }
    m->patches[m->patch_count].pos = pos;
    m->patches[m->patch_count].base = base;
    m->patches[m->patch_count].target_pc = target_pc;
    m->patches[m->patch_count].rel16 = (uint8_t)(rel16 ? 1 : 0);
    m->patch_count++;
    return 1;
}

static int mex_add_span(Mex *m, uint32_t start, uint32_t end) {
    if (start >= end || end > m->insns_size) return mex_fail(m, "%s.%s: invalid payload span", m->method_name, m->method_sig);
    if (m->span_count == m->span_cap) {
        size_t cap = m->span_cap ? m->span_cap * 2 : 8;
        PayloadSpan *grown = (PayloadSpan *)realloc(m->spans, cap * sizeof(PayloadSpan));
        if (!grown) return mex_fail(m, "%s.%s: out of memory", m->method_name, m->method_sig);
        m->spans = grown;
        m->span_cap = cap;
    }
    m->spans[m->span_count].start = start;
    m->spans[m->span_count].end = end;
    m->span_count++;
    return 1;
}

static uint32_t mex_payload_end_at(Mex *m, uint32_t pc) {
    for (size_t i = 0; i < m->span_count; i++) {
        if (pc >= m->spans[i].start && pc < m->spans[i].end) return m->spans[i].end;
    }
    return 0;
}

static int mex_add_handler_pc(Mex *m, uint32_t pc) {
    for (size_t i = 0; i < m->handler_count; i++) {
        if (m->handler_pcs[i] == pc) return 1;
    }
    if (m->handler_count == m->handler_cap) {
        size_t cap = m->handler_cap ? m->handler_cap * 2 : 8;
        uint32_t *grown = (uint32_t *)realloc(m->handler_pcs, cap * sizeof(uint32_t));
        if (!grown) return mex_fail(m, "%s.%s: out of memory", m->method_name, m->method_sig);
        m->handler_pcs = grown;
        m->handler_cap = cap;
    }
    m->handler_pcs[m->handler_count++] = pc;
    return 1;
}

static int mex_is_handler_pc(const Mex *m, uint32_t pc) {
    for (size_t i = 0; i < m->handler_count; i++) {
        if (m->handler_pcs[i] == pc) return 1;
    }
    return 0;
}

static int mex_add_try(Mex *m, uint32_t start, uint32_t end, uint32_t handler, int32_t catch_type) {
    if (m->try_count == m->try_cap) {
        size_t cap = m->try_cap ? m->try_cap * 2 : 8;
        TryEntry *grown = (TryEntry *)realloc(m->tries, cap * sizeof(TryEntry));
        if (!grown) return mex_fail(m, "%s.%s: out of memory", m->method_name, m->method_sig);
        m->tries = grown;
        m->try_cap = cap;
    }
    m->tries[m->try_count].start_pc = start;
    m->tries[m->try_count].end_pc = end;
    m->tries[m->try_count].handler_pc = handler;
    m->tries[m->try_count].catch_type_idx = catch_type;
    m->try_count++;
    return 1;
}

static uint32_t mex_map_pc(const Mex *m, uint32_t pc) {
    if (pc >= m->insns_size) return (uint32_t)m->code.len;
    for (uint32_t i = pc; i < m->insns_size; i++) {
        if (m->pc_map[i] != UINT32_MAX) return m->pc_map[i];
    }
    return (uint32_t)m->code.len;
}

/* ------------------------------------------------------------------------- */
/* DEX operand decoding helpers                                              */
/* ------------------------------------------------------------------------- */

static void decode_move_regs(const uint8_t *insns, uint32_t insns_size, uint32_t pc, uint8_t op, uint32_t *a,
                             uint32_t *b) {
    uint16_t u0 = u2_at(insns, pc);
    if (op == 0x01 || op == 0x04 || op == 0x07) {
        *a = (u0 >> 8) & 0xF;
        *b = (u0 >> 12) & 0xF;
    } else if (op == 0x02 || op == 0x05 || op == 0x08) {
        *a = u0 >> 8;
        *b = u16_units_at(insns, pc + 1, insns_size);
    } else {
        *a = u16_units_at(insns, pc + 1, insns_size);
        *b = u16_units_at(insns, pc + 2, insns_size);
    }
}

/* Advances one field descriptor. Returns 0 on malformed input. */
static int desc_step(const char **p, int *kind) {
    const char *s = *p;
    if (!s || !*s) return 0;
    int dims = 0;
    while (*s == '[') {
        dims++;
        s++;
        if (dims > 255) return 0;
    }
    int k;
    switch (*s) {
    case 'B': case 'C': case 'I': case 'S': case 'Z': k = DK_INT; s++; break;
    case 'F': k = DK_FLOAT; s++; break;
    case 'J': k = DK_LONG; s++; break;
    case 'D': k = DK_DOUBLE; s++; break;
    case 'L': {
        const char *semi = strchr(s, ';');
        if (!semi) return 0;
        s = semi + 1;
        k = DK_REF;
        break;
    }
    default: return 0;
    }
    if (dims > 0) k = DK_REF;
    *p = s;
    if (kind) *kind = k;
    return 1;
}

static int decode_invoke_args(Mex *m, uint32_t pc, uint8_t op, uint32_t *method_idx, uint32_t *regs, int *argc) {
    uint16_t u0 = u2_at(m->insns, pc);
    uint16_t u1 = u16_units_at(m->insns, pc + 1, m->insns_size);
    int is_range = (op == 0x25) || (op >= 0x74 && op <= 0x78) || op == 0xfb || op == 0xfd;
    *method_idx = u1;
    if (!is_range) {
        int count = (u0 >> 12) & 0xF;
        if (count > 5) return mex_fail(m, "%s.%s: invalid invoke argument count %d", m->method_name, m->method_sig, count);
        uint16_t u2 = u16_units_at(m->insns, pc + 2, m->insns_size);
        uint32_t r[5];
        r[0] = u2 & 0xF;
        r[1] = (u2 >> 4) & 0xF;
        r[2] = (u2 >> 8) & 0xF;
        r[3] = (u2 >> 12) & 0xF;
        r[4] = (u0 >> 8) & 0xF;
        for (int i = 0; i < count; i++) {
            if (r[i] >= m->registers_size) return mex_fail(m, "%s.%s: invoke register out of range", m->method_name, m->method_sig);
            regs[i] = r[i];
        }
        *argc = count;
    } else {
        int count = (u0 >> 8) & 0xFF;
        uint32_t first = u16_units_at(m->insns, pc + 2, m->insns_size);
        if ((uint64_t)first + (uint64_t)count > m->registers_size)
            return mex_fail(m, "%s.%s: invoke/range registers out of range", m->method_name, m->method_sig);
        for (int i = 0; i < count; i++) regs[i] = first + (uint32_t)i;
        *argc = count;
    }
    return 1;
}

/* Returns 1 and sets *out_kind when the invoke reads `tracked` in a typed position. */
static int invoke_reads_reg(Mex *m, uint32_t method_idx, uint32_t *regs, int argc, int is_static, uint32_t tracked,
                            int *out_kind) {
    int idx = 0;
    if (!is_static) {
        if (idx >= argc) return 0;
        if (regs[idx] == tracked) {
            *out_kind = DK_REF;
            return 1;
        }
        idx++;
    }
    Buf sig = {0};
    const char *cls = NULL, *name = NULL;
    Error local = {0};
    if (!dex_method_ref((Dex *)m->dex, method_idx, &cls, &name, &sig, &local)) {
        buf_free(&sig);
        return 0;
    }
    const char *p = strchr((const char *)sig.data, '(');
    if (p) p++;
    while (p && *p && *p != ')') {
        int kind = DK_INT;
        const char *before = p;
        if (!desc_step(&p, &kind)) break;
        if (idx >= argc) break;
        if (regs[idx] == tracked) {
            buf_free(&sig);
            *out_kind = kind;
            return 1;
        }
        idx += kind_slots(kind);
        if (p == before) break;
    }
    buf_free(&sig);
    return 0;
}

/* ------------------------------------------------------------------------- */
/* Constant / generic-move kind inference (forward scan from the use site)   */
/* ------------------------------------------------------------------------- */

static int infer_kind(Mex *m, uint32_t pc, uint32_t reg, int wide) {
    uint32_t len0 = dex_insn_length(m->insns, m->insns_size, pc);
    if (!len0) return wide ? DK_LONG : DK_INT;
    uint32_t cur = pc + len0;
    uint32_t alt_pc[64], alt_reg[64];
    int alt_sp = 0;
    uint32_t seen_pc[512], seen_reg[512];
    int seen_n = 0;
    for (int steps = 0; steps < 4096; steps++) {
        if (cur >= m->insns_size || mex_payload_end_at(m, cur)) {
            if (alt_sp > 0) {
                alt_sp--;
                cur = alt_pc[alt_sp];
                reg = alt_reg[alt_sp];
                continue;
            }
            break;
        }
        int dup = 0;
        for (int si = 0; si < seen_n; si++) {
            if (seen_pc[si] == cur && seen_reg[si] == reg) {
                dup = 1;
                break;
            }
        }
        if (dup) {
            if (alt_sp > 0) {
                alt_sp--;
                cur = alt_pc[alt_sp];
                reg = alt_reg[alt_sp];
                continue;
            }
            break;
        }
        if (seen_n < 512) {
            seen_pc[seen_n] = cur;
            seen_reg[seen_n] = reg;
            seen_n++;
        }
        uint32_t len = dex_insn_length(m->insns, m->insns_size, cur);
        if (!len || cur + len > m->insns_size) {
            if (alt_sp > 0) {
                alt_sp--;
                cur = alt_pc[alt_sp];
                reg = alt_reg[alt_sp];
                continue;
            }
            break;
        }
        uint16_t u0 = u2_at(m->insns, cur);
        uint16_t u1 = (cur + 1 < m->insns_size) ? u2_at(m->insns, cur + 1) : 0;
        uint8_t op = (uint8_t)(u0 & 0xFF);
        uint32_t a = 0, b = 0, c = 0;
        int kind = DK_INT;
        int stop = 0;
        switch (op) {
        case 0x01: case 0x02: case 0x03: {
            decode_move_regs(m->insns, m->insns_size, cur, op, &a, &b);
            if (b == reg && a != reg) {
                reg = a;
                cur += len;
                continue;
            }
            if (a == reg) stop = 1;
            break;
        }
        case 0x04: case 0x05: case 0x06: {
            decode_move_regs(m->insns, m->insns_size, cur, op, &a, &b);
            if (b == reg && a != reg) {
                reg = a;
                cur += len;
                continue;
            }
            if (a == reg) stop = 1;
            break;
        }
        case 0x07: case 0x08: case 0x09: {
            decode_move_regs(m->insns, m->insns_size, cur, op, &a, &b);
            if (b == reg) {
                if (a == reg) {
                    cur += len;
                    continue;
                }
                return DK_REF;
            }
            if (a == reg) stop = 1;
            break;
        }
        case 0x0a: case 0x0b: case 0x0c: case 0x0d:
            if ((u0 >> 8) == reg) stop = 1;
            break;
        case 0x0e:
            stop = 1;
            break;
        case 0x0f: {
            a = u0 >> 8;
            if (a == reg) return (m->method_sig && desc_return_char(m->method_sig) == 'F') ? DK_FLOAT : m->return_kind;
            stop = 1;
            break;
        }
        case 0x10: {
            a = u0 >> 8;
            if (a == reg) return m->return_kind;
            stop = 1;
            break;
        }
        case 0x11: {
            a = u0 >> 8;
            if (a == reg) return DK_REF;
            stop = 1;
            break;
        }
        case 0x12: case 0x13: case 0x14: case 0x15: case 0x1a: case 0x1b: case 0x1c: case 0x22:
            a = u0 >> 8;
            if (op == 0x12) a = (u0 >> 8) & 0xF;
            if (a == reg) stop = 1;
            break;
        case 0x16: case 0x17: case 0x18: case 0x19:
            a = u0 >> 8;
            if (a == reg) stop = 1;
            break;
        case 0x23:
            a = (u0 >> 8) & 0xF;
            if (a == reg) stop = 1;
            break;
        case 0x1d: case 0x1e: case 0x27: {
            a = u0 >> 8;
            if (a == reg) return DK_REF;
            break;
        }
        case 0x1f: {
            a = u0 >> 8;
            if (a == reg) return DK_REF;
            break;
        }
        case 0x20: {
            a = (u0 >> 8) & 0xF;
            b = (u0 >> 12) & 0xF;
            if (b == reg) return DK_REF;
            if (a == reg) stop = 1;
            break;
        }
        case 0x21: {
            b = (u0 >> 12) & 0xF;
            a = (u0 >> 8) & 0xF;
            if (b == reg) return DK_REF;
            if (a == reg) stop = 1;
            break;
        }
        case 0x24: case 0x25: {
            uint32_t midx = 0;
            uint32_t regs[256];
            int argc = 0;
            if (decode_invoke_args(m, cur, op, &midx, regs, &argc)) {
                const char *t = dex_type((Dex *)m->dex, u1);
                int elem = t ? array_elem_from_desc(t) : AE_INT;
                if (elem == AE_NONE) elem = AE_INT;
                for (int i = 0; i < argc; i++) {
                    if (regs[i] == reg) return elem_kind(elem);
                }
            }
            break;
        }
        case 0x26: {
            a = u0 >> 8;
            if (a == reg) return DK_REF;
            break;
        }
        case 0x28: case 0x29: case 0x2a: {
            int64_t target;
            if (op == 0x28) target = (int64_t)cur + (int8_t)(u0 >> 8);
            else if (op == 0x29) target = (int64_t)cur + (int16_t)u1;
            else target = (int64_t)cur + (int64_t)s4_units(m->insns, cur + 1, m->insns_size);
            if (target >= 0 && target < (int64_t)m->insns_size && target != (int64_t)cur) {
                cur = (uint32_t)target;
                continue;
            }
            stop = 1;
            break;
        }
        case 0x2b: case 0x2c: {
            a = u0 >> 8;
            if (a == reg) return DK_INT;
            stop = 1;
            break;
        }
        case 0x2d: case 0x2e: {
            a = u0 >> 8;
            b = u1 & 0xFF;
            c = u1 >> 8;
            if (b == reg || c == reg) return DK_FLOAT;
            if (a == reg) stop = 1;
            break;
        }
        case 0x2f: case 0x30: {
            a = u0 >> 8;
            b = u1 & 0xFF;
            c = u1 >> 8;
            if (b == reg || c == reg) return DK_DOUBLE;
            if (a == reg) stop = 1;
            break;
        }
        case 0x31: {
            a = u0 >> 8;
            b = u1 & 0xFF;
            c = u1 >> 8;
            if (b == reg || c == reg) return DK_LONG;
            if (a == reg) stop = 1;
            break;
        }
        case 0x32: case 0x33: case 0x34: case 0x35: case 0x36: case 0x37: {
            a = (u0 >> 8) & 0xF;
            b = (u0 >> 12) & 0xF;
            if (a == reg || b == reg) return DK_INT;
            int64_t target = (int64_t)cur + (int16_t)u1;
            if (alt_sp < 64 && target >= 0 && target < (int64_t)m->insns_size) {
                alt_pc[alt_sp] = (uint32_t)target;
                alt_reg[alt_sp] = reg;
                alt_sp++;
            }
            break;
        }
        case 0x38: case 0x39: case 0x3a: case 0x3b: case 0x3c: case 0x3d: {
            a = u0 >> 8;
            if (a == reg) return DK_INT;
            int64_t target = (int64_t)cur + (int16_t)u1;
            if (alt_sp < 64 && target >= 0 && target < (int64_t)m->insns_size) {
                alt_pc[alt_sp] = (uint32_t)target;
                alt_reg[alt_sp] = reg;
                alt_sp++;
            }
            break;
        }
        case 0x44: case 0x45: case 0x46: case 0x47: case 0x48: case 0x49: case 0x4a: {
            a = u0 >> 8;
            b = u1 & 0xFF;
            c = u1 >> 8;
            if (b == reg) return DK_REF;
            if (c == reg) return DK_INT;
            if (a == reg) stop = 1;
            break;
        }
        case 0x4b: case 0x4c: case 0x4d: case 0x4e: case 0x4f: case 0x50: case 0x51: {
            a = u0 >> 8;
            b = u1 & 0xFF;
            c = u1 >> 8;
            if (b == reg) return DK_REF;
            if (c == reg) return DK_INT;
            if (a == reg) {
                if (op == 0x4d) return DK_REF;
                if (op == 0x4c) return (b < m->registers_size && m->reg_elem[b] == AE_DOUBLE) ? DK_DOUBLE : DK_LONG;
                if (op == 0x4b && b < m->registers_size && m->reg_elem[b] == AE_FLOAT) return DK_FLOAT;
                return DK_INT;
            }
            break;
        }
        case 0x52: case 0x53: case 0x54: case 0x55: case 0x56: case 0x57: case 0x58: {
            a = (u0 >> 8) & 0xF;
            b = (u0 >> 12) & 0xF;
            if (b == reg) return DK_REF;
            if (a == reg) stop = 1;
            break;
        }
        case 0x59: case 0x5a: case 0x5b: case 0x5c: case 0x5d: case 0x5e: case 0x5f: {
            a = (u0 >> 8) & 0xF;
            b = (u0 >> 12) & 0xF;
            if (b == reg) return DK_REF;
            if (a == reg) {
                const char *cls = NULL, *name = NULL, *type = NULL;
                Error le = {0};
                if (dex_field_ref((Dex *)m->dex, u1, &cls, &name, &type, &le)) return desc_kind(type);
                return DK_INT;
            }
            break;
        }
        case 0x60: case 0x61: case 0x62: case 0x63: case 0x64: case 0x65: case 0x66:
            a = u0 >> 8;
            if (a == reg) stop = 1;
            break;
        case 0x67: case 0x68: case 0x69: case 0x6a: case 0x6b: case 0x6c: case 0x6d: {
            a = u0 >> 8;
            if (a == reg) {
                const char *cls = NULL, *name = NULL, *type = NULL;
                Error le = {0};
                if (dex_field_ref((Dex *)m->dex, u1, &cls, &name, &type, &le)) return desc_kind(type);
                return DK_INT;
            }
            break;
        }
        case 0x6e: case 0x6f: case 0x70: case 0x71: case 0x72:
        case 0x74: case 0x75: case 0x76: case 0x77: case 0x78: {
            uint32_t midx = 0;
            uint32_t regs[256];
            int argc = 0;
            int is_static = (op == 0x71 || op == 0x77);
            if (decode_invoke_args(m, cur, op, &midx, regs, &argc)) {
                if (invoke_reads_reg(m, midx, regs, argc, is_static, reg, &kind)) return kind;
            }
            break;
        }
        case 0xfa: case 0xfb: {
            /* invoke-polymorphic: argument kinds come from the call-site proto@HHHH. */
            uint32_t midx = 0;
            uint32_t regs[256];
            int argc = 0;
            if (decode_invoke_args(m, cur, op, &midx, regs, &argc)) {
                uint32_t proto_idx = u16_units_at(m->insns, cur + 3, m->insns_size);
                Buf csig = {0};
                Error pe = {0};
                if (dex_proto_signature((Dex *)m->dex, proto_idx, &csig, &pe)) {
                    if (argc >= 1 && regs[0] == reg) {
                        buf_free(&csig);
                        return DK_REF;
                    }
                    const char *p = strchr((const char *)csig.data, '(');
                    if (p) p++;
                    int idx = 1;
                    while (p && *p && *p != ')') {
                        int k = DK_INT;
                        if (!desc_step(&p, &k) || idx >= argc) break;
                        if (regs[idx] == reg) {
                            buf_free(&csig);
                            return k;
                        }
                        idx += kind_slots(k);
                    }
                }
                buf_free(&csig);
            }
            break;
        }
        case 0xfe: case 0xff: {
            a = u0 >> 8;
            if (a == reg) stop = 1;
            break;
        }
        case 0x7b: case 0x7c: case 0x7f: {
            a = (u0 >> 8) & 0xF;
            b = (u0 >> 12) & 0xF;
            if (b == reg) return DK_INT;
            if (a == reg) stop = 1;
            break;
        }
        case 0x7d: case 0x7e: {
            a = (u0 >> 8) & 0xF;
            b = (u0 >> 12) & 0xF;
            if (b == reg) return DK_LONG;
            if (a == reg) stop = 1;
            break;
        }
        case 0x80: {
            a = (u0 >> 8) & 0xF;
            b = (u0 >> 12) & 0xF;
            if (b == reg) return DK_DOUBLE;
            if (a == reg) stop = 1;
            break;
        }
        case 0x81: case 0x82: case 0x83: case 0x8d: case 0x8e: case 0x8f: {
            a = (u0 >> 8) & 0xF;
            b = (u0 >> 12) & 0xF;
            if (b == reg) return DK_INT;
            if (a == reg) stop = 1;
            break;
        }
        case 0x84: case 0x85: case 0x86: {
            a = (u0 >> 8) & 0xF;
            b = (u0 >> 12) & 0xF;
            if (b == reg) return DK_LONG;
            if (a == reg) stop = 1;
            break;
        }
        case 0x87: case 0x88: case 0x89: {
            a = (u0 >> 8) & 0xF;
            b = (u0 >> 12) & 0xF;
            if (b == reg) return DK_FLOAT;
            if (a == reg) stop = 1;
            break;
        }
        case 0x8a: case 0x8b: case 0x8c: {
            a = (u0 >> 8) & 0xF;
            b = (u0 >> 12) & 0xF;
            if (b == reg) return DK_DOUBLE;
            if (a == reg) stop = 1;
            break;
        }
        default:
            if (op >= 0x90 && op <= 0xaf) { /* 23x binary */
                a = u0 >> 8;
                b = u1 & 0xFF;
                c = u1 >> 8;
                int k = op <= 0x9a ? DK_INT : (op <= 0xa5 ? DK_LONG : (op <= 0xaa ? DK_FLOAT : DK_DOUBLE));
                if (op >= 0xa3 && op <= 0xa5) {
                    if (b == reg) return DK_LONG;
                    if (c == reg) return DK_INT;
                } else if (b == reg || c == reg) {
                    return k;
                }
                if (a == reg) stop = 1;
            } else if (op >= 0xb0 && op <= 0xcf) { /* 12x two-address */
                a = (u0 >> 8) & 0xF;
                b = (u0 >> 12) & 0xF;
                int k = op <= 0xba ? DK_INT : (op <= 0xc5 ? DK_LONG : (op <= 0xca ? DK_FLOAT : DK_DOUBLE));
                if (op >= 0xc3 && op <= 0xc5) {
                    if (a == reg) return DK_LONG;
                    if (b == reg) return DK_INT;
                } else if (a == reg || b == reg) {
                    return k;
                }
                if (a == reg) stop = 1;
            } else if (op >= 0xd0 && op <= 0xd7) { /* 22s lit16 */
                a = (u0 >> 8) & 0xF;
                b = (u0 >> 12) & 0xF;
                if (b == reg) return DK_INT;
                if (a == reg) stop = 1;
            } else if (op >= 0xd8 && op <= 0xe2) { /* 22b lit8 */
                a = u0 >> 8;
                b = u1 & 0xFF;
                if (b == reg) return DK_INT;
                if (a == reg) stop = 1;
            } else {
                stop = 1;
            }
            break;
        }
        if (stop) {
            if (alt_sp > 0) {
                alt_sp--;
                cur = alt_pc[alt_sp];
                reg = alt_reg[alt_sp];
                continue;
            }
            break;
        }
        cur += len;
    }
    return wide ? DK_LONG : DK_INT;
}

static int dex_class_is_interface(const Dex *d, const char *desc) {
    if (!desc) return 0;
    for (uint32_t i = 0; i < d->class_defs_size; i++) {
        ClassDef def;
        if (!dex_class_def(d, i, &def)) continue;
        const char *ddesc = dex_type((Dex *)d, def.class_idx);
        if (ddesc && strcmp(ddesc, desc) == 0) return (def.access_flags & 0x0200u) != 0;
    }
    return 0;
}

static int validate_target(Mex *m, int64_t target, uint32_t origin_pc) {
    if (target < 0 || target >= (int64_t)m->insns_size) {
        return mex_fail(m, "%s.%s: branch target %lld out of range at pc %u", m->method_name, m->method_sig,
                        (long long)target, origin_pc);
    }
    return 1;
}

static int collect_payloads(Mex *m) {
    uint32_t pc = 0;
    while (pc < m->insns_size) {
        uint32_t pend = mex_payload_end_at(m, pc);
        if (pend) {
            pc = pend;
            continue;
        }
        uint16_t u0 = u2_at(m->insns, pc);
        uint8_t op = (uint8_t)(u0 & 0xFF);
        m->cur_opcode = op;
        m->cur_pc = pc;
        m->cur_opcode_valid = 1;
        uint32_t len = dex_insn_length(m->insns, m->insns_size, pc);
        if (!len || (uint64_t)pc + len > m->insns_size)
            return mex_fail(m, "%s.%s: invalid or unimplemented DEX opcode 0x%02x at pc %u", m->method_name,
                            m->method_sig, op, pc);
        if (op == 0x26 || op == 0x2b || op == 0x2c) {
            int32_t rel = s4_units(m->insns, pc + 1, m->insns_size);
            int64_t pstart64 = (int64_t)pc + (int64_t)rel;
            if (pstart64 < 0 || pstart64 >= (int64_t)m->insns_size)
                return mex_fail(m, "%s.%s: payload address out of range at pc %u", m->method_name, m->method_sig, pc);
            uint32_t ps = (uint32_t)pstart64;
            uint16_t ident = u2_at(m->insns, ps);
            uint64_t end = 0;
            if (op == 0x26) {
                if (ident != 0x0300u || (uint64_t)ps + 4 > m->insns_size)
                    return mex_fail(m, "%s.%s: invalid fill-array-data payload at pc %u", m->method_name, m->method_sig, pc);
                uint32_t width = u2_at(m->insns, ps + 1);
                uint32_t size = (uint32_t)u2_at(m->insns, ps + 2) | ((uint32_t)u2_at(m->insns, ps + 3) << 16);
                if (width != 1 && width != 2 && width != 4 && width != 8)
                    return mex_fail(m, "%s.%s: invalid fill-array-data element width %u", m->method_name, m->method_sig, width);
                if ((uint64_t)size > m->insns_size * 2u)
                    return mex_fail(m, "%s.%s: fill-array-data payload too large", m->method_name, m->method_sig);
                end = (uint64_t)ps + 4 + (((uint64_t)width * size) + 1) / 2;
            } else if (op == 0x2b) {
                if (ident != 0x0100u || (uint64_t)ps + 2 > m->insns_size)
                    return mex_fail(m, "%s.%s: invalid packed-switch payload at pc %u", m->method_name, m->method_sig, pc);
                uint32_t size = u2_at(m->insns, ps + 1);
                end = (uint64_t)ps + 4 + (uint64_t)size * 2;
            } else {
                if (ident != 0x0200u || (uint64_t)ps + 2 > m->insns_size)
                    return mex_fail(m, "%s.%s: invalid sparse-switch payload at pc %u", m->method_name, m->method_sig, pc);
                uint32_t size = u2_at(m->insns, ps + 1);
                end = (uint64_t)ps + 2 + (uint64_t)size * 4;
            }
            if (end > m->insns_size)
                return mex_fail(m, "%s.%s: payload truncated at pc %u", m->method_name, m->method_sig, pc);
            if (!mex_add_span(m, ps, (uint32_t)end)) return 0;
        }
        pc += len;
    }
    m->cur_opcode_valid = 0;
    return 1;
}

static int parse_tries(Mex *m, uint32_t code_off, uint32_t tries_size) {
    if (!tries_size) return 1;
    uint64_t tries_off = (uint64_t)code_off + 16 + (uint64_t)m->insns_size * 2;
    if (m->insns_size & 1u) tries_off += 2;
    uint64_t handlers_off = tries_off + (uint64_t)tries_size * 8;
    if (handlers_off > m->dex->size || tries_off > m->dex->size ||
        !dex_range(m->dex, tries_off, (uint64_t)tries_size * 8 + 1)) {
        return mex_fail(m, "%s.%s: tries/handlers out of bounds", m->method_name, m->method_sig);
    }
    Cur hcur = {m->dex->data + handlers_off, m->dex->size - (size_t)handlers_off, 0};
    uint32_t list_size = 0;
    if (!cur_uleb(&hcur, &list_size) || list_size == 0)
        return mex_fail(m, "%s.%s: malformed encoded_catch_handler_list", m->method_name, m->method_sig);
    for (uint32_t t = 0; t < tries_size; t++) {
        const uint8_t *item = m->dex->data + tries_off + (size_t)t * 8;
        uint32_t start = rd_u4(item);
        uint16_t count = rd_u2(item + 4);
        uint16_t handler_off = rd_u2(item + 6);
        if (count == 0 || start >= m->insns_size || (uint64_t)start + count > m->insns_size)
            return mex_fail(m, "%s.%s: invalid try_item", m->method_name, m->method_sig);
        if ((uint64_t)handler_off >= hcur.size)
            return mex_fail(m, "%s.%s: handler offset out of bounds", m->method_name, m->method_sig);
        Cur hc = {hcur.data, hcur.size, handler_off};
        int32_t handler_size = 0;
        if (!cur_sleb(&hc, &handler_size) || handler_size == INT32_MIN)
            return mex_fail(m, "%s.%s: malformed catch handler", m->method_name, m->method_sig);
        int64_t pairs = handler_size < 0 ? -(int64_t)handler_size : (int64_t)handler_size;
        if (pairs > 65535) return mex_fail(m, "%s.%s: too many catch handlers", m->method_name, m->method_sig);
        for (int64_t i = 0; i < pairs; i++) {
            uint32_t type_idx = 0, addr = 0;
            if (!cur_uleb(&hc, &type_idx) || !cur_uleb(&hc, &addr) || type_idx >= m->dex->type_ids_size ||
                addr >= m->insns_size)
                return mex_fail(m, "%s.%s: malformed typed catch handler", m->method_name, m->method_sig);
            if (!mex_add_try(m, start, start + count, addr, (int32_t)type_idx)) return 0;
            if (!mex_add_handler_pc(m, addr)) return 0;
        }
        if (handler_size <= 0) {
            uint32_t addr = 0;
            if (!cur_uleb(&hc, &addr) || addr >= m->insns_size)
                return mex_fail(m, "%s.%s: malformed catch-all handler", m->method_name, m->method_sig);
            if (!mex_add_try(m, start, start + count, addr, -1)) return 0;
            if (!mex_add_handler_pc(m, addr)) return 0;
        }
    }
    return 1;
}

static int emit_cond_goto(Mex *m, uint8_t inverted_op, int64_t target, uint32_t origin_pc) {
    if (!validate_target(m, target, origin_pc)) return 0;
    uint32_t p = (uint32_t)m->code.len;
    if (!emit_u1(&m->code, inverted_op) || !emit_u2(&m->code, 8)) return 0;
    if (!emit_u1(&m->code, 0xc8)) return 0;
    uint32_t pos = (uint32_t)m->code.len;
    if (!emit_u4(&m->code, 0)) return 0;
    return mex_add_patch(m, pos, p + 3, (uint32_t)target, 0);
}

static int emit_goto_w(Mex *m, int64_t target, uint32_t origin_pc) {
    if (!validate_target(m, target, origin_pc)) return 0;
    uint32_t p = (uint32_t)m->code.len;
    if (!emit_u1(&m->code, 0xc8)) return 0;
    uint32_t pos = (uint32_t)m->code.len;
    if (!emit_u4(&m->code, 0)) return 0;
    return mex_add_patch(m, pos, p, (uint32_t)target, 0);
}

static int emit_invoke_instruction(Mex *m, uint32_t pc, uint8_t op) {
    uint32_t method_idx = 0;
    uint32_t regs[256];
    int argc = 0;
    if (!decode_invoke_args(m, pc, op, &method_idx, regs, &argc)) return 0;
    const char *cls = NULL, *name = NULL;
    Buf sig = {0};
    Error local = {0};
    if (!dex_method_ref((Dex *)m->dex, method_idx, &cls, &name, &sig, &local)) {
        buf_free(&sig);
        return mex_fail(m, "%s.%s: invalid method reference #%u", m->method_name, m->method_sig, method_idx);
    }
    int is_static = (op == 0x71 || op == 0x77);
    int is_interface = (op == 0x72 || op == 0x78);
    int is_super = (op == 0x6f || op == 0x75);
    uint8_t tag = 10;
    if (is_interface || (is_super && dex_class_is_interface(m->dex, cls))) tag = 11;
    uint16_t midx = cp_member(m->cp, tag, cls, name, (const char *)sig.data);
    if (!midx) {
        buf_free(&sig);
        return mex_fail(m, "%s.%s: constant pool overflow", m->method_name, m->method_sig);
    }
    int argi = 0;
    int words = 0;
    if (!is_static) {
        if (argi >= argc) {
            buf_free(&sig);
            return mex_fail(m, "%s.%s: missing receiver register", m->method_name, m->method_sig);
        }
        if (!mex_load_reg(m, regs[argi], DK_REF)) {
            buf_free(&sig);
            return 0;
        }
        argi++;
        words = 1;
    }
    const char *p = strchr((const char *)sig.data, '(');
    if (p) p++;
    while (p && *p && *p != ')') {
        int k = DK_INT;
        if (!desc_step(&p, &k)) {
            buf_free(&sig);
            return mex_fail(m, "%s.%s: malformed method descriptor", m->method_name, m->method_sig);
        }
        if (argi >= argc) {
            buf_free(&sig);
            return mex_fail(m, "%s.%s: not enough argument registers for invoke", m->method_name, m->method_sig);
        }
        if (!mex_load_reg(m, regs[argi], k)) {
            buf_free(&sig);
            return 0;
        }
        argi += kind_slots(k);
        words += kind_slots(k);
    }
    if (words + 4 > m->max_stack_est) m->max_stack_est = words + 4;
    int ok = 1;
    switch (op) {
    case 0x6e: case 0x74: ok = emit_u1(&m->code, 0xb6) && emit_u2(&m->code, midx); break;
    case 0x6f: case 0x75: ok = emit_u1(&m->code, 0xb7) && emit_u2(&m->code, midx); break;
    case 0x70: case 0x76: ok = emit_u1(&m->code, 0xb7) && emit_u2(&m->code, midx); break;
    case 0x71: case 0x77: ok = emit_u1(&m->code, 0xb8) && emit_u2(&m->code, midx); break;
    case 0x72: case 0x78:
        if (words > 255) ok = 0;
        else ok = emit_u1(&m->code, 0xb9) && emit_u2(&m->code, midx) && emit_u1(&m->code, words) && emit_u1(&m->code, 0);
        break;
    default: ok = 0; break;
    }
    if (!ok) {
        buf_free(&sig);
        return mex_fail(m, "%s.%s: failed to emit invoke", m->method_name, m->method_sig);
    }
    const char *close = strchr((const char *)sig.data, ')');
    const char *ret = (close && close[1]) ? close + 1 : "V";
    if (ret[0] == 'V') {
        m->pending = 0;
        m->pending_kind = 0;
        m->pending_elem = AE_NONE;
    } else {
        m->pending = 1;
        m->pending_kind = desc_kind(ret);
        m->pending_elem = (ret[0] == '[') ? array_elem_from_desc(ret) : AE_NONE;
    }
    buf_free(&sig);
    return 1;
}

static int emit_filled_new_array(Mex *m, uint32_t pc, uint8_t op) {
    uint32_t type_idx = 0;
    uint32_t regs[256];
    int argc = 0;
    if (!decode_invoke_args(m, pc, op, &type_idx, regs, &argc)) return 0;
    if (type_idx >= m->dex->type_ids_size)
        return mex_fail(m, "%s.%s: invalid filled-new-array type", m->method_name, m->method_sig);
    const char *desc = dex_type((Dex *)m->dex, type_idx);
    if (!desc || desc[0] != '[')
        return mex_fail(m, "%s.%s: filled-new-array type is not an array", m->method_name, m->method_sig);
    const char *component = desc + 1;
    int elem = array_elem_from_desc(desc);
    if (elem == AE_NONE) {
        if (component[0] == 'L' || component[0] == '[') elem = AE_REF;
        else if (component[0] == 'J') elem = AE_LONG;
        else if (component[0] == 'D') elem = AE_DOUBLE;
        else if (component[0] == 'F') elem = AE_FLOAT;
        else elem = AE_INT;
    }
    int elem_k = elem_kind(elem);
    int elem_slots = kind_slots(elem_k);
    if (elem_slots > 1 && (argc % elem_slots) != 0)
        return mex_fail(m, "%s.%s: filled-new-array word count %d is not a multiple of %d", m->method_name,
                        m->method_sig, argc, elem_slots);
    int elem_count = argc / elem_slots;
    if (!emit_push_int(&m->code, m->cp, elem_count)) return mex_fail(m, "%s.%s: emit failure", m->method_name, m->method_sig);
    if (component[0] == 'L' || component[0] == '[') {
        uint16_t cidx = cp_class_desc(m->cp, component);
        if (!cidx || !emit_u1(&m->code, 0xbd) || !emit_u2(&m->code, cidx))
            return mex_fail(m, "%s.%s: failed to emit anewarray", m->method_name, m->method_sig);
    } else {
        if (!emit_u1(&m->code, 0xbc) || !emit_u1(&m->code, (uint32_t)newarray_atype(elem)))
            return mex_fail(m, "%s.%s: failed to emit newarray", m->method_name, m->method_sig);
    }
    for (int i = 0; i < elem_count; i++) {
        int reg = regs[i * elem_slots];
        if (!emit_u1(&m->code, 0x59)) return 0; /* dup */
        if (!emit_push_int(&m->code, m->cp, i)) return 0;
        if (!mex_load_reg(m, (uint32_t)reg, elem_k)) return 0;
        if (!emit_u1(&m->code, jvm_array_store(elem))) return 0;
    }
    if (argc + 6 > m->max_stack_est) m->max_stack_est = argc + 6;
    m->pending = 1;
    m->pending_kind = DK_REF;
    m->pending_elem = elem;
    return 1;
}

static int emit_switch(Mex *m, uint32_t pc, uint8_t op) {
    uint16_t u0 = u2_at(m->insns, pc);
    uint32_t reg = u0 >> 8;
    int32_t rel = s4_units(m->insns, pc + 1, m->insns_size);
    int64_t ps64 = (int64_t)pc + rel;
    if (ps64 < 0 || ps64 + 4 > (int64_t)m->insns_size)
        return mex_fail(m, "%s.%s: switch payload out of range", m->method_name, m->method_sig);
    uint32_t ps = (uint32_t)ps64;
    if (!mex_load_reg(m, reg, DK_INT)) return 0;
    uint32_t op_pos = (uint32_t)m->code.len;
    if (!emit_u1(&m->code, op == 0x2b ? 0xaa : 0xab)) return 0;
    while (m->code.len & 3u) {
        if (!emit_u1(&m->code, 0)) return 0;
    }
    if (op == 0x2b) {
        uint32_t size = u2_at(m->insns, ps + 1);
        if ((uint64_t)ps + 4 + (uint64_t)size * 2 > m->insns_size)
            return mex_fail(m, "%s.%s: packed-switch payload truncated", m->method_name, m->method_sig);
        int32_t first_key = s4_units(m->insns, ps + 2, m->insns_size);
        uint32_t def_pos = (uint32_t)m->code.len;
        if (!emit_u4(&m->code, 0)) return 0;
        int64_t def_target = (int64_t)pc + 3;
        if (!mex_add_patch(m, def_pos, op_pos, (uint32_t)def_target, 0)) return 0;
        if (!emit_u4(&m->code, (uint32_t)first_key) || !emit_u4(&m->code, (uint32_t)(first_key + (int32_t)size - 1)))
            return 0;
        for (uint32_t i = 0; i < size; i++) {
            int32_t trel = s4_units(m->insns, ps + 4 + i * 2, m->insns_size);
            int64_t target = (int64_t)pc + trel;
            if (!validate_target(m, target, pc)) return 0;
            uint32_t pos = (uint32_t)m->code.len;
            if (!emit_u4(&m->code, 0)) return 0;
            if (!mex_add_patch(m, pos, op_pos, (uint32_t)target, 0)) return 0;
        }
    } else {
        uint32_t size = u2_at(m->insns, ps + 1);
        if ((uint64_t)ps + 2 + (uint64_t)size * 4 > m->insns_size)
            return mex_fail(m, "%s.%s: sparse-switch payload truncated", m->method_name, m->method_sig);
        uint32_t def_pos = (uint32_t)m->code.len;
        if (!emit_u4(&m->code, 0)) return 0;
        int64_t def_target = (int64_t)pc + 3;
        if (!validate_target(m, def_target, pc)) return 0;
        if (!mex_add_patch(m, def_pos, op_pos, (uint32_t)def_target, 0)) return 0;
        if (!emit_u4(&m->code, size)) return 0;
        for (uint32_t i = 0; i < size; i++) {
            int32_t key = s4_units(m->insns, ps + 2 + i * 2, m->insns_size);
            int32_t trel = s4_units(m->insns, ps + 2 + size * 2 + i * 2, m->insns_size);
            int64_t target = (int64_t)pc + trel;
            if (!validate_target(m, target, pc)) return 0;
            if (!emit_u4(&m->code, (uint32_t)key)) return 0;
            uint32_t pos = (uint32_t)m->code.len;
            if (!emit_u4(&m->code, 0)) return 0;
            if (!mex_add_patch(m, pos, op_pos, (uint32_t)target, 0)) return 0;
        }
    }
    return 1;
}

static int emit_fill_array_data(Mex *m, uint32_t pc) {
    uint16_t u0 = u2_at(m->insns, pc);
    uint32_t reg = u0 >> 8;
    int32_t rel = s4_units(m->insns, pc + 1, m->insns_size);
    int64_t ps64 = (int64_t)pc + rel;
    if (ps64 < 0 || ps64 + 4 > (int64_t)m->insns_size)
        return mex_fail(m, "%s.%s: fill-array-data payload out of range", m->method_name, m->method_sig);
    uint32_t ps = (uint32_t)ps64;
    uint32_t width = u2_at(m->insns, ps + 1);
    uint32_t size = (uint32_t)u2_at(m->insns, ps + 2) | ((uint32_t)u2_at(m->insns, ps + 3) << 16);
    if ((width != 1 && width != 2 && width != 4 && width != 8) || size > 65535u)
        return mex_fail(m, "%s.%s: unsupported fill-array-data payload", m->method_name, m->method_sig);
    uint64_t data_units = ((uint64_t)width * size + 1) / 2;
    if ((uint64_t)ps + 4 + data_units > m->insns_size)
        return mex_fail(m, "%s.%s: truncated fill-array-data payload", m->method_name, m->method_sig);
    const uint8_t *data = m->insns + (size_t)(ps + 4) * 2;
    int elem = reg < m->registers_size ? m->reg_elem[reg] : AE_NONE;
    if (elem == AE_NONE) {
        if (width == 1) elem = AE_BYTE;
        else if (width == 2) elem = AE_SHORT;
        else if (width == 4) elem = AE_INT;
        else elem = AE_LONG;
    }
    int value_kind = elem_kind(elem);
    for (uint32_t i = 0; i < size; i++) {
        if (!mex_load_reg(m, reg, DK_REF)) return 0;
        if (!emit_push_int(&m->code, m->cp, (int32_t)i)) return 0;
        const uint8_t *elem_data = data + (size_t)i * width;
        if (width == 1) {
            if (!emit_push_int(&m->code, m->cp, elem_data[0])) return 0;
        } else if (width == 2) {
            int32_t v = (elem == AE_CHAR || elem == AE_SHORT) ? (int32_t)rd_u2(elem_data) : (int32_t)rd_s2(elem_data);
            if (!emit_push_int(&m->code, m->cp, v)) return 0;
        } else if (width == 4) {
            uint32_t bits = rd_u4(elem_data);
            if (elem == AE_FLOAT) {
                if (!emit_push_float_bits(&m->code, m->cp, bits)) return 0;
            } else if (!emit_push_int(&m->code, m->cp, (int32_t)bits)) {
                return 0;
            }
        } else {
            uint64_t bits = rd_u8(elem_data);
            if (elem == AE_DOUBLE) {
                if (!emit_push_double_bits(&m->code, m->cp, bits)) return 0;
            } else if (!emit_push_long(&m->code, m->cp, (int64_t)bits)) {
                return 0;
            }
        }
        if (!emit_u1(&m->code, jvm_array_store(elem))) return 0;
        if (value_kind == DK_LONG || value_kind == DK_DOUBLE || value_kind == DK_FLOAT) {
            /* stack depth handled by conservative max_stack */
        }
    }
    if (size + 6 > (uint32_t)m->max_stack_est) m->max_stack_est = (int)(size + 6);
    return 1;
}

static int binary_table_op(uint8_t op, uint8_t *jop, int *kind, int *rhs_kind) {
    static const uint8_t int_ops[11] = {0x60, 0x64, 0x68, 0x6c, 0x70, 0x7e, 0x80, 0x82, 0x78, 0x7a, 0x7c};
    static const uint8_t long_ops[11] = {0x61, 0x65, 0x69, 0x6d, 0x71, 0x7f, 0x81, 0x83, 0x79, 0x7b, 0x7d};
    static const uint8_t float_ops[5] = {0x62, 0x66, 0x6a, 0x6e, 0x72};
    static const uint8_t double_ops[5] = {0x63, 0x67, 0x6b, 0x6f, 0x73};
    if (op <= 0xaf) {
        uint8_t idx = (uint8_t)(op - 0x90);
        if (idx < 11) {
            *kind = DK_INT;
            *rhs_kind = DK_INT;
            *jop = int_ops[idx];
            return 1;
        }
        if (idx < 22) {
            uint8_t i = (uint8_t)(idx - 11);
            *kind = DK_LONG;
            *rhs_kind = i >= 8 ? DK_INT : DK_LONG;
            *jop = long_ops[i];
            return 1;
        }
        if (idx < 27) {
            *kind = DK_FLOAT;
            *rhs_kind = DK_FLOAT;
            *jop = float_ops[idx - 22];
            return 1;
        }
        if (idx < 32) {
            *kind = DK_DOUBLE;
            *rhs_kind = DK_DOUBLE;
            *jop = double_ops[idx - 27];
            return 1;
        }
        return 0;
    }
    if (op <= 0xcf) {
        uint8_t idx = (uint8_t)(op - 0xb0);
        if (idx < 11) {
            *kind = DK_INT;
            *rhs_kind = DK_INT;
            *jop = int_ops[idx];
            return 1;
        }
        if (idx < 22) {
            uint8_t i = (uint8_t)(idx - 11);
            *kind = DK_LONG;
            *rhs_kind = i >= 8 ? DK_INT : DK_LONG;
            *jop = long_ops[i];
            return 1;
        }
        if (idx < 27) {
            *kind = DK_FLOAT;
            *rhs_kind = DK_FLOAT;
            *jop = float_ops[idx - 22];
            return 1;
        }
        if (idx < 32) {
            *kind = DK_DOUBLE;
            *rhs_kind = DK_DOUBLE;
            *jop = double_ops[idx - 27];
            return 1;
        }
    }
    return 0;
}

static void mex_cleanup(Mex *m) {
    buf_free(&m->code);
    free(m->patches);
    free(m->tries);
    free(m->spans);
    free(m->handler_pcs);
    free(m->pc_map);
    free(m->reg_hint);
    free(m->reg_elem);
}

/* Dalvik zero constants are untyped: the same register may be read as an int,
 * a float, null or (for wide) a long/double. Seed every kind slot so each use
 * finds a correctly typed value and the JVM verifier accepts every path. */
static int emit_seed_all_reg_slots(Mex *m) {
    for (uint32_t r = 0; r < m->registers_size; r++) {
        if (!emit_u1(&m->code, 0x03) || !emit_store(&m->code, mex_reg_local(m, r, DK_INT), DK_INT) ||
            !emit_u1(&m->code, 0x0b) || !emit_store(&m->code, mex_reg_local(m, r, DK_FLOAT), DK_FLOAT) ||
            !emit_u1(&m->code, 0x01) || !emit_store(&m->code, mex_reg_local(m, r, DK_REF), DK_REF) ||
            !emit_u1(&m->code, 0x09) || !emit_store(&m->code, mex_reg_local(m, r, DK_LONG), DK_LONG) ||
            !emit_u1(&m->code, 0x0e) || !emit_store(&m->code, mex_reg_local(m, r, DK_DOUBLE), DK_DOUBLE)) {
            return 0;
        }
    }
    return 1;
}

static int emit_const_zero_seed(Mex *m, uint32_t reg, int wide) {
    int ok;
    if (wide) {
        ok = emit_u1(&m->code, 0x09) && mex_store_reg(m, reg, DK_LONG) &&
             emit_u1(&m->code, 0x0e) && mex_store_reg(m, reg, DK_DOUBLE);
    } else {
        ok = emit_u1(&m->code, 0x03) && mex_store_reg(m, reg, DK_INT) &&
             emit_u1(&m->code, 0x0b) && mex_store_reg(m, reg, DK_FLOAT) &&
             emit_u1(&m->code, 0x01) && mex_store_reg(m, reg, DK_REF);
    }
    /* Zero is valid as every kind, but keep a reference hint so a following
     * if-eqz/if-nez tests with ifnull/ifnonnull (aload) instead of iload. */
    if (ok && m->reg_hint[reg] != DK_REF) m->reg_hint[reg] = 0;
    return ok;
}

/* ------------------------------------------------------------------------- */
/* DEX 038/039 dynamic invocation opcodes (0xfa..0xff)                       */
/* ------------------------------------------------------------------------- */

static uint16_t cp_lookup_find(Mex *m, const char *name, const char *desc) {
    return cp_member(m->cp, 10, "Ljava/lang/invoke/MethodHandles$Lookup;", name, desc);
}

static int emit_methodhandles_lookup(Mex *m) {
    uint16_t lookup = cp_member(m->cp, 10, "Ljava/lang/invoke/MethodHandles;", "lookup",
                                 "()Ljava/lang/invoke/MethodHandles$Lookup;");
    if (!lookup) return mex_fail(m, "%s.%s: constant pool overflow", m->method_name, m->method_sig);
    if (!emit_u1(&m->code, 0xb8) || !emit_u2(&m->code, lookup))
        return mex_fail(m, "%s.%s: emit failure", m->method_name, m->method_sig);
    return 1;
}

static int emit_lookup_class_arg(Mex *m, const char *desc) {
    uint16_t cidx = cp_class_desc(m->cp, desc);
    if (!cidx) return mex_fail(m, "%s.%s: constant pool overflow", m->method_name, m->method_sig);
    if (!emit_ldc_index(&m->code, cidx))
        return mex_fail(m, "%s.%s: emit failure", m->method_name, m->method_sig);
    return 1;
}

static int emit_lookup_name_arg(Mex *m, const char *name) {
    uint16_t sidx = cp_string(m->cp, name);
    if (!sidx) return mex_fail(m, "%s.%s: constant pool overflow", m->method_name, m->method_sig);
    if (!emit_ldc_index(&m->code, sidx))
        return mex_fail(m, "%s.%s: emit failure", m->method_name, m->method_sig);
    return 1;
}

/* Pushes a java.lang.invoke.MethodType for `sig` through the public JDK helper
 * MethodType.fromMethodDescriptorString(String, ClassLoader) using the loader
 * of the class being translated. The class file stays at version 49 (no
 * CONSTANT_MethodType entry is required). */
static int emit_method_type_expr(Mex *m, const char *sig) {
    if (!m->class_desc)
        return mex_fail(m, "%s.%s: missing class context for method type", m->method_name, m->method_sig);
    uint16_t str_idx = cp_string(m->cp, sig);
    uint16_t self_cls = cp_class_desc(m->cp, m->class_desc);
    uint16_t get_loader = cp_member(m->cp, 10, "Ljava/lang/Class;", "getClassLoader", "()Ljava/lang/ClassLoader;");
    uint16_t from_desc = cp_member(m->cp, 10, "Ljava/lang/invoke/MethodType;", "fromMethodDescriptorString",
                                   "(Ljava/lang/String;Ljava/lang/ClassLoader;)Ljava/lang/invoke/MethodType;");
    if (!str_idx || !self_cls || !get_loader || !from_desc)
        return mex_fail(m, "%s.%s: constant pool overflow", m->method_name, m->method_sig);
    if (!emit_ldc_index(&m->code, str_idx) || !emit_ldc_index(&m->code, self_cls) ||
        !emit_u1(&m->code, 0xb6) || !emit_u2(&m->code, get_loader) ||
        !emit_u1(&m->code, 0xb8) || !emit_u2(&m->code, from_desc))
        return mex_fail(m, "%s.%s: emit failure", m->method_name, m->method_sig);
    return 1;
}

/* Lowers const-method-handle (0xfe) to MethodHandles.lookup().find*.
 * Returns with a java.lang.invoke.MethodHandle on the operand stack. */
static int emit_method_handle_expr(Mex *m, uint32_t handle_idx) {
    DexMethodHandle mh;
    Error he = {0};
    if (!dex_method_handle_ref(m->dex, handle_idx, &mh, &he))
        return mex_fail(m, "%s.%s: %s (method_handle #%u)", m->method_name, m->method_sig,
                        he.msg[0] ? he.msg : "invalid method handle", handle_idx);
    const char *cls = NULL, *name = NULL, *type_desc = NULL;
    Buf sig = {0};
    Error me = {0};
    int ok = 0;
    if (mh.handle_type <= 3) {
        if (!dex_field_ref((Dex *)m->dex, mh.member_idx, &cls, &name, &type_desc, &me)) {
            mex_fail(m, "%s.%s: %s (method_handle #%u)", m->method_name, m->method_sig,
                     me.msg[0] ? me.msg : "invalid field reference", handle_idx);
            goto done;
        }
    } else {
        if (!dex_method_ref((Dex *)m->dex, mh.member_idx, &cls, &name, &sig, &me)) {
            mex_fail(m, "%s.%s: %s (method_handle #%u)", m->method_name, m->method_sig,
                     me.msg[0] ? me.msg : "invalid method reference", handle_idx);
            goto done;
        }
        type_desc = (const char *)sig.data;
    }
    if (!emit_methodhandles_lookup(m)) goto done;
    if (!emit_lookup_class_arg(m, cls)) goto done;
    if (mh.handle_type <= 3) {
        const char *find_name = mh.handle_type == 0 ? "findStaticSetter" :
                                mh.handle_type == 1 ? "findStaticGetter" :
                                mh.handle_type == 2 ? "findSetter" : "findGetter";
        uint16_t midx = cp_lookup_find(m, find_name,
                                       "(Ljava/lang/Class;Ljava/lang/String;Ljava/lang/Class;)Ljava/lang/invoke/MethodHandle;");
        if (!midx) goto cp_overflow;
        if (!emit_lookup_name_arg(m, name)) goto done;
        if (!emit_lookup_class_arg(m, type_desc)) goto done;
        if (!emit_u1(&m->code, 0xb6) || !emit_u2(&m->code, midx)) goto emit_fail;
    } else if (mh.handle_type == 6) { /* invoke-constructor */
        uint16_t midx = cp_lookup_find(m, "findConstructor",
                                       "(Ljava/lang/Class;Ljava/lang/invoke/MethodType;)Ljava/lang/invoke/MethodHandle;");
        if (!midx) goto cp_overflow;
        if (!emit_method_type_expr(m, type_desc)) goto done;
        if (!emit_u1(&m->code, 0xb6) || !emit_u2(&m->code, midx)) goto emit_fail;
    } else if (mh.handle_type == 7) { /* invoke-direct */
        uint16_t midx = cp_lookup_find(m, "findSpecial",
                                       "(Ljava/lang/Class;Ljava/lang/String;Ljava/lang/invoke/MethodType;Ljava/lang/Class;)Ljava/lang/invoke/MethodHandle;");
        if (!midx) goto cp_overflow;
        if (!emit_lookup_name_arg(m, name)) goto done;
        if (!emit_method_type_expr(m, type_desc)) goto done;
        if (!emit_lookup_class_arg(m, m->class_desc)) goto done;
        if (!emit_u1(&m->code, 0xb6) || !emit_u2(&m->code, midx)) goto emit_fail;
    } else { /* 4 invoke-static, 5 invoke-instance, 8 invoke-interface */
        const char *find_name = mh.handle_type == 4 ? "findStatic" : "findVirtual";
        uint16_t midx = cp_lookup_find(m, find_name,
                                       "(Ljava/lang/Class;Ljava/lang/String;Ljava/lang/invoke/MethodType;)Ljava/lang/invoke/MethodHandle;");
        if (!midx) goto cp_overflow;
        if (!emit_lookup_name_arg(m, name)) goto done;
        if (!emit_method_type_expr(m, type_desc)) goto done;
        if (!emit_u1(&m->code, 0xb6) || !emit_u2(&m->code, midx)) goto emit_fail;
    }
    ok = 1;
    goto done;
cp_overflow:
    mex_fail(m, "%s.%s: constant pool overflow", m->method_name, m->method_sig);
    goto done;
emit_fail:
    mex_fail(m, "%s.%s: emit failure", m->method_name, m->method_sig);
done:
    if (ok && 10 > m->max_stack_est) m->max_stack_est = 10;
    buf_free(&sig);
    return ok;
}

/* Lowers invoke-polymorphic (0xfa 45cc / 0xfb 4rcc) to the JVM
 * signature-polymorphic invokevirtual on MethodHandle/VarHandle, using the
 * call-site prototype proto@HHHH as the JVM method descriptor. */
static int emit_invoke_polymorphic(Mex *m, uint32_t pc, uint8_t op) {
    uint32_t method_idx = 0;
    uint32_t regs[256];
    int argc = 0;
    const char *cls = NULL, *name = NULL;
    Buf msig = {0};
    Buf csig = {0};
    Error le = {0};
    Error pe = {0};
    int ok = 0;
    if (!decode_invoke_args(m, pc, op, &method_idx, regs, &argc)) return 0;
    uint32_t proto_idx = u16_units_at(m->insns, pc + 3, m->insns_size);
    if (!dex_method_ref((Dex *)m->dex, method_idx, &cls, &name, &msig, &le)) {
        mex_fail(m, "%s.%s: invalid method reference #%u for invoke-polymorphic", m->method_name,
                 m->method_sig, method_idx);
        goto done;
    }
    int is_mh = cls && strcmp(cls, "Ljava/lang/invoke/MethodHandle;") == 0;
    int is_vh = cls && strcmp(cls, "Ljava/lang/invoke/VarHandle;") == 0;
    if (!is_mh && !is_vh) {
        mex_fail(m, "%s.%s: invoke-polymorphic target %s.%s is not a signature-polymorphic class",
                 m->method_name, m->method_sig, cls ? cls : "?", name ? name : "?");
        goto done;
    }
    if (is_mh && strcmp(name, "invoke") != 0 && strcmp(name, "invokeExact") != 0) {
        mex_fail(m, "%s.%s: invoke-polymorphic on MethodHandle requires invoke or invokeExact, got %s",
                 m->method_name, m->method_sig, name ? name : "?");
        goto done;
    }
    if (argc < 1) {
        mex_fail(m, "%s.%s: invoke-polymorphic missing receiver register", m->method_name, m->method_sig);
        goto done;
    }
    if (!dex_proto_signature((Dex *)m->dex, proto_idx, &csig, &pe)) {
        mex_fail(m, "%s.%s: invalid call-site proto #%u for invoke-polymorphic", m->method_name,
                 m->method_sig, proto_idx);
        goto done;
    }
    uint16_t midx = cp_member(m->cp, 10, cls, name, (const char *)csig.data);
    if (!midx) {
        mex_fail(m, "%s.%s: constant pool overflow", m->method_name, m->method_sig);
        goto done;
    }
    if (!mex_load_reg(m, regs[0], DK_REF)) goto done;
    const char *p = strchr((const char *)csig.data, '(');
    if (p) p++;
    int argi = 1;
    int words = 1;
    int bad = 0;
    while (p && *p && *p != ')') {
        int k = DK_INT;
        if (!desc_step(&p, &k)) {
            mex_fail(m, "%s.%s: malformed call-site proto for invoke-polymorphic", m->method_name, m->method_sig);
            bad = 1;
            break;
        }
        if (argi >= argc) {
            mex_fail(m, "%s.%s: not enough argument registers for invoke-polymorphic", m->method_name,
                     m->method_sig);
            bad = 1;
            break;
        }
        if (!mex_load_reg(m, regs[argi], k)) {
            bad = 1;
            break;
        }
        argi += kind_slots(k);
        words += kind_slots(k);
    }
    if (bad) goto done;
    if (argi != argc) {
        mex_fail(m, "%s.%s: invoke-polymorphic argument word count mismatch (proto uses %d, instruction has %d)",
                 m->method_name, m->method_sig, argi, argc);
        goto done;
    }
    if (words + 4 > m->max_stack_est) m->max_stack_est = words + 4;
    if (!emit_u1(&m->code, 0xb6) || !emit_u2(&m->code, midx)) {
        mex_fail(m, "%s.%s: emit failure", m->method_name, m->method_sig);
        goto done;
    }
    const char *close = strchr((const char *)csig.data, ')');
    const char *ret = (close && close[1]) ? close + 1 : "V";
    if (ret[0] == 'V') {
        m->pending = 0;
        m->pending_kind = 0;
        m->pending_elem = AE_NONE;
    } else {
        m->pending = 1;
        m->pending_kind = desc_kind(ret);
        m->pending_elem = (ret[0] == '[') ? array_elem_from_desc(ret) : AE_NONE;
    }
    ok = 1;
done:
    buf_free(&msig);
    buf_free(&csig);
    return ok;
}

static int translate_method_code(const Dex *dex, Cp *cp, const char *class_desc, const char *method_name,
                                 const char *method_sig, uint32_t method_flags, uint32_t code_off, Buf *out_code,
                                 Buf *out_exceptions, uint16_t *out_max_stack, uint16_t *out_max_locals, Error *err) {
    if (!dex_range(dex, code_off, 16)) {
        err_set(err, "%s.%s: code_item out of bounds", method_name, method_sig);
        return 0;
    }
    const uint8_t *code = dex->data + code_off;
    uint16_t registers_size = rd_u2(code);
    uint16_t ins_size = rd_u2(code + 2);
    uint16_t tries_size = rd_u2(code + 6);
    uint32_t insns_size = rd_u4(code + 12);
    if (ins_size > registers_size) {
        err_set(err, "%s.%s: ins_size > registers_size", method_name, method_sig);
        return 0;
    }
    if (insns_size == 0 || (uint64_t)insns_size * 2 > dex->size ||
        !dex_range(dex, (uint64_t)code_off + 16, (uint64_t)insns_size * 2)) {
        err_set(err, "%s.%s: invalid insns_size %u", method_name, method_sig, insns_size);
        return 0;
    }
    Mex m;
    memset(&m, 0, sizeof(m));
    m.dex = dex;
    m.cp = cp;
    m.class_desc = class_desc;
    m.method_name = method_name;
    m.method_sig = method_sig;
    m.method_flags = method_flags;
    m.insns = code + 16;
    m.insns_size = insns_size;
    m.registers_size = registers_size;
    m.ins_size = ins_size;
    m.err = err;
    m.max_stack_est = 512;
    m.return_kind = DK_INT;
    const char *close = strchr(method_sig, ')');
    if (!close || !close[1]) {
        err_set(err, "%s.%s: invalid descriptor", method_name, method_sig);
        return 0;
    }
    if (close[1] != 'V') m.return_kind = desc_kind(close + 1);

    m.pc_map = (uint32_t *)malloc(((size_t)insns_size + 1) * sizeof(uint32_t));
    size_t reg_alloc = registers_size ? registers_size : 1;
    m.reg_hint = (uint8_t *)calloc(reg_alloc, 1);
    m.reg_elem = (uint8_t *)calloc(reg_alloc, 1);
    if (!m.pc_map || !m.reg_hint || !m.reg_elem) {
        err_set(err, "%s.%s: out of memory", method_name, method_sig);
        mex_cleanup(&m);
        return 0;
    }
    for (uint32_t i = 0; i <= insns_size; i++) m.pc_map[i] = UINT32_MAX;

    /* Prologue: copy JVM incoming arguments into DEX register locals. */
    const char *p = strchr(method_sig, '(');
    int is_static = (method_flags & 0x0008u) != 0;
    uint32_t incoming = 0;
    if (!is_static) incoming++;
    if (p) {
        p++;
        const char *scan = p;
        while (*scan && *scan != ')') {
            int k = DK_INT;
            if (!desc_step(&scan, &k)) {
                err_set(err, "%s.%s: malformed descriptor", method_name, method_sig);
                mex_cleanup(&m);
                return 0;
            }
            incoming += (uint32_t)kind_slots(k);
        }
    }
    m.local_base = incoming;
    uint64_t total_locals = (uint64_t)incoming + (uint64_t)registers_size * (uint64_t)REG_LOCAL_STRIDE;
    if (total_locals > 65535u || m.local_base > 65535u) {
        err_set(err, "%s.%s: too many locals", method_name, method_sig);
        mex_cleanup(&m);
        return 0;
    }
    uint32_t max_locals = (uint32_t)total_locals;
    /* Prologue: give every register slot a typed initial value so exception
     * handler merges and partially initialized paths stay verifier-safe. */
    if (!emit_seed_all_reg_slots(&m)) {
        err_set(err, "%s.%s: emit failure", method_name, method_sig);
        mex_cleanup(&m);
        return 0;
    }
    uint32_t dst_reg = (uint32_t)registers_size - (uint32_t)ins_size;
    uint32_t src_local = 0;
    if (!is_static) {
        if (dst_reg >= registers_size) {
            err_set(err, "%s.%s: invalid ins_size for instance method", method_name, method_sig);
            mex_cleanup(&m);
            return 0;
        }
        if (!emit_u1(&m.code, 0x2a) || !emit_store(&m.code, mex_reg_local(&m, dst_reg, DK_REF), DK_REF)) {
            err_set(err, "%s.%s: emit failure", method_name, method_sig);
            mex_cleanup(&m);
            return 0;
        }
        m.reg_hint[dst_reg] = DK_REF;
        dst_reg++;
        src_local = 1;
    }
    if (p) {
        /* `p` already points just past '(' after the incoming-slot scan. */
        while (*p && *p != ')') {
            const char *dstart = p;
            int k = DK_INT;
            if (!desc_step(&p, &k)) break;
            if (dst_reg > registers_size) {
                err_set(err, "%s.%s: parameter registers exceed registers_size", method_name, method_sig);
                mex_cleanup(&m);
                return 0;
            }
            if (dst_reg == registers_size) {
                err_set(err, "%s.%s: parameter registers overflow", method_name, method_sig);
                mex_cleanup(&m);
                return 0;
            }
            if (!emit_load(&m.code, src_local, k) ||
                !emit_store(&m.code, mex_reg_local(&m, dst_reg, k), k)) {
                err_set(err, "%s.%s: emit failure", method_name, method_sig);
                mex_cleanup(&m);
                return 0;
            }
            m.reg_hint[dst_reg] = (uint8_t)k;
            if (k == DK_REF && *dstart == '[') m.reg_elem[dst_reg] = (uint8_t)array_elem_from_desc(dstart);
            dst_reg += (uint32_t)kind_slots(k);
            src_local += (uint32_t)kind_slots(k);
        }
    }

    if (!collect_payloads(&m) || !parse_tries(&m, code_off, tries_size)) {
        mex_cleanup(&m);
        return 0;
    }

    uint32_t pc = 0;
    while (pc < insns_size) {
        uint32_t pend = mex_payload_end_at(&m, pc);
        if (pend) {
            for (uint32_t k = pc; k < pend && k < insns_size; k++) m.pc_map[k] = (uint32_t)m.code.len;
            pc = pend;
            continue;
        }
        uint32_t len = dex_insn_length(m.insns, insns_size, pc);
        uint16_t u0 = u2_at(m.insns, pc);
        uint8_t op = (uint8_t)(u0 & 0xFF);
        m.cur_opcode = op;
        m.cur_pc = pc;
        m.cur_opcode_valid = 1;
        if (!len || (uint64_t)pc + len > insns_size) {
            mex_fail(&m, "%s.%s: invalid or unimplemented DEX opcode 0x%02x at pc %u", method_name, method_sig,
                     op, pc);
            mex_cleanup(&m);
            return 0;
        }
        uint16_t u1 = (pc + 1 < insns_size) ? u2_at(m.insns, pc + 1) : 0;
        uint16_t u2 = (pc + 2 < insns_size) ? u2_at(m.insns, pc + 2) : 0;
        int handler_entry = mex_is_handler_pc(&m, pc);
        if (m.pending && !(op >= 0x0a && op <= 0x0c)) {
            if (!handler_entry) {
                int wide_res = (m.pending_kind == DK_LONG || m.pending_kind == DK_DOUBLE);
                if (!emit_u1(&m.code, wide_res ? 0x58 : 0x57)) {
                    mex_fail(&m, "%s.%s: emit failure", method_name, method_sig);
                    mex_cleanup(&m);
                    return 0;
                }
            }
            m.pending = 0;
            m.pending_kind = 0;
            m.pending_elem = AE_NONE;
        }
        m.pc_map[pc] = (uint32_t)m.code.len;

        uint32_t a = 0, b = 0, c = 0;
        int ok = 1;
        switch (op) {
        case 0x00:
            break;
        /* ---- moves ---- */
        case 0x01: case 0x02: case 0x03: {
            decode_move_regs(m.insns, insns_size, pc, op, &a, &b);
            /* The destination carries the copy to its uses, so prefer its
             * inferred kind; fall back to the source when the copy is dead. */
            int kind = infer_kind(&m, pc, a, 0);
            if (kind != DK_FLOAT && kind != DK_REF) {
                int src_kind = infer_kind(&m, pc, b, 0);
                kind = (src_kind == DK_FLOAT || src_kind == DK_REF) ? src_kind : DK_INT;
            }
            ok = mex_load_reg(&m, b, kind) && mex_store_reg(&m, a, kind);
            if (ok) m.reg_elem[a] = (kind == DK_REF) ? m.reg_elem[b] : AE_NONE;
            break;
        }
        case 0x04: case 0x05: case 0x06: {
            decode_move_regs(m.insns, insns_size, pc, op, &a, &b);
            int kind = infer_kind(&m, pc, a, 1);
            if (kind != DK_DOUBLE) {
                int hint = (b < registers_size) ? m.reg_hint[b] : 0;
                if (hint == DK_DOUBLE) {
                    kind = DK_DOUBLE;
                } else {
                    int src_kind = infer_kind(&m, pc, b, 1);
                    kind = (src_kind == DK_DOUBLE) ? DK_DOUBLE : DK_LONG;
                }
            }
            ok = mex_load_reg(&m, b, kind) && mex_store_reg(&m, a, kind);
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        case 0x07: case 0x08: case 0x09: {
            decode_move_regs(m.insns, insns_size, pc, op, &a, &b);
            ok = mex_load_reg(&m, b, DK_REF) && mex_store_reg(&m, a, DK_REF);
            if (ok) m.reg_elem[a] = m.reg_elem[b];
            break;
        }
        case 0x0a: case 0x0b: case 0x0c: {
            a = u0 >> 8;
            int kind;
            if (m.pending) {
                kind = m.pending_kind;
            } else {
                kind = op == 0x0c ? DK_REF : (op == 0x0b ? DK_LONG : DK_INT);
            }
            if (op == 0x0c) kind = DK_REF;
            if (kind == 0) kind = DK_INT;
            int pe = m.pending_elem;
            ok = mex_store_reg(&m, a, kind);
            if (ok) m.reg_elem[a] = (op == 0x0c) ? (uint8_t)pe : AE_NONE;
            m.pending = 0;
            m.pending_kind = 0;
            m.pending_elem = AE_NONE;
            break;
        }
        case 0x0d: {
            a = u0 >> 8;
            ok = mex_store_reg(&m, a, DK_REF);
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        /* ---- returns ---- */
        case 0x0e:
            ok = emit_u1(&m.code, 0xb1);
            break;
        case 0x0f: {
            a = u0 >> 8;
            int kind = m.return_kind;
            uint8_t rop = 0xac;
            if (kind == DK_FLOAT) rop = 0xae;
            else if (kind == DK_LONG) rop = 0xad;
            else if (kind == DK_DOUBLE) rop = 0xaf;
            else if (kind == DK_REF) rop = 0xb0;
            else kind = DK_INT;
            ok = mex_load_reg(&m, a, kind) && emit_u1(&m.code, rop);
            break;
        }
        case 0x10: {
            a = u0 >> 8;
            int kind = (m.return_kind == DK_DOUBLE) ? DK_DOUBLE : DK_LONG;
            ok = mex_load_reg(&m, a, kind) && emit_u1(&m.code, kind == DK_DOUBLE ? 0xaf : 0xad);
            break;
        }
        case 0x11: {
            a = u0 >> 8;
            ok = mex_load_reg(&m, a, DK_REF) && emit_u1(&m.code, 0xb0);
            break;
        }
        /* ---- constants ---- */
        case 0x12: {
            a = (u0 >> 8) & 0xF;
            int32_t lit4 = (int32_t)((u0 >> 12) & 0xF);
            if (lit4 >= 8) lit4 -= 16;
            int kind = infer_kind(&m, pc, a, 0);
            if (lit4 == 0) {
                ok = emit_const_zero_seed(&m, a, 0);
            } else if (kind == DK_FLOAT) {
                ok = emit_push_float_bits(&m.code, m.cp, (uint32_t)lit4) && mex_store_reg(&m, a, DK_FLOAT);
            } else if (kind == DK_REF) {
                ok = emit_u1(&m.code, 0x01) && mex_store_reg(&m, a, DK_REF);
            } else {
                ok = emit_push_int(&m.code, m.cp, lit4) && mex_store_reg(&m, a, DK_INT);
            }
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        case 0x13: {
            a = u0 >> 8;
            int32_t lit = (int16_t)u1;
            int kind = infer_kind(&m, pc, a, 0);
            if (lit == 0) {
                ok = emit_const_zero_seed(&m, a, 0);
            } else if (kind == DK_FLOAT) {
                ok = emit_push_float_bits(&m.code, m.cp, (uint32_t)lit) && mex_store_reg(&m, a, DK_FLOAT);
            } else if (kind == DK_REF) {
                ok = emit_u1(&m.code, 0x01) && mex_store_reg(&m, a, DK_REF);
            } else {
                ok = emit_push_int(&m.code, m.cp, lit) && mex_store_reg(&m, a, DK_INT);
            }
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        case 0x14: {
            a = u0 >> 8;
            int32_t lit = s4_units(m.insns, pc + 1, insns_size);
            int kind = infer_kind(&m, pc, a, 0);
            if (lit == 0) {
                ok = emit_const_zero_seed(&m, a, 0);
            } else if (kind == DK_FLOAT) {
                ok = emit_push_float_bits(&m.code, m.cp, (uint32_t)lit) && mex_store_reg(&m, a, DK_FLOAT);
            } else if (kind == DK_REF) {
                ok = emit_u1(&m.code, 0x01) && mex_store_reg(&m, a, DK_REF);
            } else {
                ok = emit_push_int(&m.code, m.cp, lit) && mex_store_reg(&m, a, DK_INT);
            }
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        case 0x15: {
            a = u0 >> 8;
            uint32_t bits = (uint32_t)u1 << 16;
            int kind = infer_kind(&m, pc, a, 0);
            if (bits == 0) {
                ok = emit_const_zero_seed(&m, a, 0);
            } else if (kind == DK_FLOAT) {
                ok = emit_push_float_bits(&m.code, m.cp, bits) && mex_store_reg(&m, a, DK_FLOAT);
            } else if (kind == DK_REF) {
                ok = emit_u1(&m.code, 0x01) && mex_store_reg(&m, a, DK_REF);
            } else {
                ok = emit_push_int(&m.code, m.cp, (int32_t)bits) && mex_store_reg(&m, a, DK_INT);
            }
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        case 0x16: case 0x17: {
            a = u0 >> 8;
            int64_t val = (op == 0x16) ? (int64_t)(int16_t)u1 : (int64_t)s4_units(m.insns, pc + 1, insns_size);
            int kind = infer_kind(&m, pc, a, 1);
            if (val == 0) {
                ok = emit_const_zero_seed(&m, a, 1);
            } else if (kind == DK_DOUBLE) {
                ok = emit_push_double_bits(&m.code, m.cp, (uint64_t)val) && mex_store_reg(&m, a, DK_DOUBLE);
            } else {
                ok = emit_push_long(&m.code, m.cp, val) && mex_store_reg(&m, a, DK_LONG);
            }
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        case 0x18: {
            a = u0 >> 8;
            uint64_t bits = (uint64_t)u2_at(m.insns, pc + 1) | ((uint64_t)u2_at(m.insns, pc + 2) << 16) |
                            ((uint64_t)u2_at(m.insns, pc + 3) << 32) | ((uint64_t)u2_at(m.insns, pc + 4) << 48);
            int kind = infer_kind(&m, pc, a, 1);
            if (bits == 0) {
                ok = emit_const_zero_seed(&m, a, 1);
            } else if (kind == DK_DOUBLE) {
                ok = emit_push_double_bits(&m.code, m.cp, bits) && mex_store_reg(&m, a, DK_DOUBLE);
            } else {
                ok = emit_push_long(&m.code, m.cp, (int64_t)bits) && mex_store_reg(&m, a, DK_LONG);
            }
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        case 0x19: {
            a = u0 >> 8;
            uint64_t bits = (uint64_t)u1 << 48;
            int kind = infer_kind(&m, pc, a, 1);
            if (bits == 0) {
                ok = emit_const_zero_seed(&m, a, 1);
            } else if (kind == DK_DOUBLE) {
                ok = emit_push_double_bits(&m.code, m.cp, bits) && mex_store_reg(&m, a, DK_DOUBLE);
            } else {
                ok = emit_push_long(&m.code, m.cp, (int64_t)bits) && mex_store_reg(&m, a, DK_LONG);
            }
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        case 0x1a: case 0x1b: {
            a = u0 >> 8;
            uint32_t str_idx = (op == 0x1a) ? u1 : ((uint32_t)u1 | ((uint32_t)u2 << 16));
            const char *s = dex_string((Dex *)m.dex, str_idx);
            if (!s) {
                ok = mex_fail(&m, "%s.%s: invalid string index %u", method_name, method_sig, str_idx);
                break;
            }
            uint16_t cidx = cp_string(m.cp, s);
            ok = cidx && emit_ldc_index(&m.code, cidx) && mex_store_reg(&m, a, DK_REF);
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        case 0x1c: {
            a = u0 >> 8;
            const char *desc = dex_type((Dex *)m.dex, u1);
            if (!desc) {
                ok = mex_fail(&m, "%s.%s: invalid type index %u", method_name, method_sig, u1);
                break;
            }
            uint16_t cidx = cp_class_desc(m.cp, desc);
            ok = cidx && emit_ldc_index(&m.code, cidx) && mex_store_reg(&m, a, DK_REF);
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        case 0x1d: case 0x1e: {
            a = u0 >> 8;
            ok = mex_load_reg(&m, a, DK_REF) && emit_u1(&m.code, op == 0x1d ? 0xc2 : 0xc3);
            break;
        }
        case 0x1f: {
            a = u0 >> 8;
            const char *desc = dex_type((Dex *)m.dex, u1);
            if (!desc) {
                ok = mex_fail(&m, "%s.%s: invalid cast type", method_name, method_sig);
                break;
            }
            uint16_t cidx = cp_class_desc(m.cp, desc);
            ok = cidx && mex_load_reg(&m, a, DK_REF) && emit_u1(&m.code, 0xc0) && emit_u2(&m.code, cidx) &&
                 mex_store_reg(&m, a, DK_REF);
            break;
        }
        case 0x20: {
            a = (u0 >> 8) & 0xF;
            b = (u0 >> 12) & 0xF;
            const char *desc = dex_type((Dex *)m.dex, u1);
            if (!desc) {
                ok = mex_fail(&m, "%s.%s: invalid instanceof type", method_name, method_sig);
                break;
            }
            uint16_t cidx = cp_class_desc(m.cp, desc);
            ok = cidx && mex_load_reg(&m, b, DK_REF) && emit_u1(&m.code, 0xc1) && emit_u2(&m.code, cidx) &&
                 mex_store_reg(&m, a, DK_INT);
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        case 0x21: {
            a = (u0 >> 8) & 0xF;
            b = (u0 >> 12) & 0xF;
            ok = mex_load_reg(&m, b, DK_REF) && emit_u1(&m.code, 0xbe) && mex_store_reg(&m, a, DK_INT);
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        case 0x22: {
            a = u0 >> 8;
            const char *desc = dex_type((Dex *)m.dex, u1);
            if (!desc) {
                ok = mex_fail(&m, "%s.%s: invalid new-instance type", method_name, method_sig);
                break;
            }
            uint16_t cidx = cp_class_desc(m.cp, desc);
            ok = cidx && emit_u1(&m.code, 0xbb) && emit_u2(&m.code, cidx) && mex_store_reg(&m, a, DK_REF);
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        case 0x23: {
            a = (u0 >> 8) & 0xF;
            b = (u0 >> 12) & 0xF;
            const char *desc = dex_type((Dex *)m.dex, u1);
            if (!desc || desc[0] != '[') {
                ok = mex_fail(&m, "%s.%s: new-array type is not an array", method_name, method_sig);
                break;
            }
            const char *component = desc + 1;
            int elem = array_elem_from_desc(desc);
            if (elem == AE_NONE) {
                if (component[0] == 'L' || component[0] == '[') elem = AE_REF;
                else if (component[0] == 'J') elem = AE_LONG;
                else if (component[0] == 'D') elem = AE_DOUBLE;
                else if (component[0] == 'F') elem = AE_FLOAT;
                else elem = AE_INT;
            }
            ok = mex_load_reg(&m, b, DK_INT);
            if (ok) {
                if (component[0] == 'L' || component[0] == '[') {
                    uint16_t cidx = cp_class_desc(m.cp, component);
                    ok = cidx && emit_u1(&m.code, 0xbd) && emit_u2(&m.code, cidx);
                } else {
                    ok = emit_u1(&m.code, 0xbc) && emit_u1(&m.code, (uint32_t)newarray_atype(elem));
                }
            }
            if (ok) {
                ok = mex_store_reg(&m, a, DK_REF);
                if (ok) m.reg_elem[a] = (uint8_t)elem;
            }
            break;
        }
        case 0x24: case 0x25:
            ok = emit_filled_new_array(&m, pc, op);
            break;
        case 0x26:
            ok = emit_fill_array_data(&m, pc);
            break;
        case 0x27: {
            a = u0 >> 8;
            ok = mex_load_reg(&m, a, DK_REF) && emit_u1(&m.code, 0xbf);
            break;
        }
        /* ---- branches / switches ---- */
        case 0x28: {
            int32_t off = (int8_t)((u0 >> 8) & 0xFF);
            ok = emit_goto_w(&m, (int64_t)pc + off, pc);
            break;
        }
        case 0x29: {
            int32_t off = (int16_t)u1;
            ok = emit_goto_w(&m, (int64_t)pc + off, pc);
            break;
        }
        case 0x2a: {
            int32_t off = s4_units(m.insns, pc + 1, insns_size);
            ok = emit_goto_w(&m, (int64_t)pc + off, pc);
            break;
        }
        case 0x2b: case 0x2c:
            ok = emit_switch(&m, pc, op);
            break;
        /* ---- comparisons ---- */
        case 0x2d: case 0x2e: {
            a = u0 >> 8;
            b = u1 & 0xFF;
            c = u1 >> 8;
            ok = mex_load_reg(&m, b, DK_FLOAT) && mex_load_reg(&m, c, DK_FLOAT) &&
                 emit_u1(&m.code, op == 0x2d ? 0x95 : 0x96) && mex_store_reg(&m, a, DK_INT);
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        case 0x2f: case 0x30: {
            a = u0 >> 8;
            b = u1 & 0xFF;
            c = u1 >> 8;
            ok = mex_load_reg(&m, b, DK_DOUBLE) && mex_load_reg(&m, c, DK_DOUBLE) &&
                 emit_u1(&m.code, op == 0x2f ? 0x97 : 0x98) && mex_store_reg(&m, a, DK_INT);
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        case 0x31: {
            a = u0 >> 8;
            b = u1 & 0xFF;
            c = u1 >> 8;
            ok = mex_load_reg(&m, b, DK_LONG) && mex_load_reg(&m, c, DK_LONG) && emit_u1(&m.code, 0x94) &&
                 mex_store_reg(&m, a, DK_INT);
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        case 0x32: case 0x33: case 0x34: case 0x35: case 0x36: case 0x37: {
            a = (u0 >> 8) & 0xF;
            b = (u0 >> 12) & 0xF;
            int32_t off = (int16_t)u1;
            int use_ref = (op == 0x32 || op == 0x33) &&
                          (m.reg_hint[a] == DK_REF || m.reg_hint[b] == DK_REF ||
                           (a < registers_size && m.reg_elem[a] == AE_REF) || (b < registers_size && m.reg_elem[b] == AE_REF));
            uint8_t inv;
            if (op == 0x32) inv = use_ref ? 0xa6 : 0xa0;
            else if (op == 0x33) inv = use_ref ? 0xa5 : 0x9f;
            else if (op == 0x34) inv = 0xa2;
            else if (op == 0x35) inv = 0xa1;
            else if (op == 0x36) inv = 0xa4;
            else inv = 0xa3;
            ok = mex_load_reg(&m, a, use_ref ? DK_REF : DK_INT) && mex_load_reg(&m, b, use_ref ? DK_REF : DK_INT) &&
                 emit_cond_goto(&m, inv, (int64_t)pc + off, pc);
            break;
        }
        case 0x38: case 0x39: case 0x3a: case 0x3b: case 0x3c: case 0x3d: {
            a = u0 >> 8;
            int32_t off = (int16_t)u1;
            uint8_t inv;
            int use_ref = 0;
            if (op == 0x38 || op == 0x39) {
                /* if-eqz / if-nez compare either an int or a reference (null). */
                use_ref = (a < registers_size && m.reg_hint[a] == DK_REF);
                /* emit_cond_goto takes the inverse condition: skip the goto
                 * when the DEX branch is not taken. */
                if (op == 0x39) inv = use_ref ? 0xc6 : 0x99; /* ifnull / ifeq */
                else inv = use_ref ? 0xc7 : 0x9a;           /* ifnonnull / ifne */
            } else {
                switch (op) {
                case 0x3a: inv = 0x9c; break;
                case 0x3b: inv = 0x9b; break;
                case 0x3c: inv = 0x9e; break;
                default: inv = 0x9d; break;
                }
            }
            ok = mex_load_reg(&m, a, use_ref ? DK_REF : DK_INT) && emit_cond_goto(&m, inv, (int64_t)pc + off, pc);
            break;
        }
        /* ---- array access ---- */
        case 0x44: case 0x45: case 0x46: case 0x47: case 0x48: case 0x49: case 0x4a: {
            a = u0 >> 8;
            b = u1 & 0xFF;
            c = u1 >> 8;
            int elem;
            if (op == 0x45) {
                elem = (b < registers_size && m.reg_elem[b] == AE_DOUBLE) ? AE_DOUBLE :
                       (infer_kind(&m, pc, a, 1) == DK_DOUBLE ? AE_DOUBLE : AE_LONG);
            } else if (op == 0x46) elem = AE_REF;
            else if (op == 0x47) elem = AE_BOOL;
            else if (op == 0x48) elem = AE_BYTE;
            else if (op == 0x49) elem = AE_CHAR;
            else if (op == 0x4a) elem = AE_SHORT;
            else elem = (b < registers_size && m.reg_elem[b] == AE_FLOAT) ? AE_FLOAT : AE_INT;
            int kind = elem_kind(elem);
            ok = mex_load_reg(&m, b, DK_REF) && mex_load_reg(&m, c, DK_INT) && emit_u1(&m.code, jvm_array_load(elem)) &&
                 mex_store_reg(&m, a, kind);
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        case 0x4b: case 0x4c: case 0x4d: case 0x4e: case 0x4f: case 0x50: case 0x51: {
            a = u0 >> 8;
            b = u1 & 0xFF;
            c = u1 >> 8;
            int elem;
            if (op == 0x4c) {
                elem = (b < registers_size && m.reg_elem[b] == AE_DOUBLE) ? AE_DOUBLE : AE_LONG;
                if (elem == AE_LONG && infer_kind(&m, pc, a, 1) == DK_DOUBLE) elem = AE_DOUBLE;
            } else if (op == 0x4d) elem = AE_REF;
            else if (op == 0x4e) elem = AE_BOOL;
            else if (op == 0x4f) elem = AE_BYTE;
            else if (op == 0x50) elem = AE_CHAR;
            else if (op == 0x51) elem = AE_SHORT;
            else elem = (b < registers_size && m.reg_elem[b] == AE_FLOAT) ? AE_FLOAT : AE_INT;
            int kind = elem_kind(elem);
            ok = mex_load_reg(&m, b, DK_REF) && mex_load_reg(&m, c, DK_INT) && mex_load_reg(&m, a, kind) &&
                 emit_u1(&m.code, jvm_array_store(elem));
            break;
        }
        /* ---- instance fields ---- */
        case 0x52: case 0x53: case 0x54: case 0x55: case 0x56: case 0x57: case 0x58: {
            a = (u0 >> 8) & 0xF;
            b = (u0 >> 12) & 0xF;
            const char *cls = NULL, *name = NULL, *type = NULL;
            Error fe = {0};
            if (!dex_field_ref((Dex *)m.dex, u1, &cls, &name, &type, &fe)) {
                ok = mex_fail(&m, "%s.%s: invalid field reference #%u", method_name, method_sig, u1);
                break;
            }
            uint16_t fidx = cp_member(m.cp, 9, cls, name, type);
            int kind = desc_kind(type);
            ok = fidx && mex_load_reg(&m, b, DK_REF) && emit_u1(&m.code, 0xb4) && emit_u2(&m.code, fidx) &&
                 mex_store_reg(&m, a, kind);
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        case 0x59: case 0x5a: case 0x5b: case 0x5c: case 0x5d: case 0x5e: case 0x5f: {
            a = (u0 >> 8) & 0xF;
            b = (u0 >> 12) & 0xF;
            const char *cls = NULL, *name = NULL, *type = NULL;
            Error fe = {0};
            if (!dex_field_ref((Dex *)m.dex, u1, &cls, &name, &type, &fe)) {
                ok = mex_fail(&m, "%s.%s: invalid field reference #%u", method_name, method_sig, u1);
                break;
            }
            uint16_t fidx = cp_member(m.cp, 9, cls, name, type);
            int kind = desc_kind(type);
            ok = fidx && mex_load_reg(&m, b, DK_REF) && mex_load_reg(&m, a, kind) && emit_u1(&m.code, 0xb5) &&
                 emit_u2(&m.code, fidx);
            break;
        }
        /* ---- static fields ---- */
        case 0x60: case 0x61: case 0x62: case 0x63: case 0x64: case 0x65: case 0x66: {
            a = u0 >> 8;
            const char *cls = NULL, *name = NULL, *type = NULL;
            Error fe = {0};
            if (!dex_field_ref((Dex *)m.dex, u1, &cls, &name, &type, &fe)) {
                ok = mex_fail(&m, "%s.%s: invalid field reference #%u", method_name, method_sig, u1);
                break;
            }
            uint16_t fidx = cp_member(m.cp, 9, cls, name, type);
            int kind = desc_kind(type);
            ok = fidx && emit_u1(&m.code, 0xb2) && emit_u2(&m.code, fidx) && mex_store_reg(&m, a, kind);
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        case 0x67: case 0x68: case 0x69: case 0x6a: case 0x6b: case 0x6c: case 0x6d: {
            a = u0 >> 8;
            const char *cls = NULL, *name = NULL, *type = NULL;
            Error fe = {0};
            if (!dex_field_ref((Dex *)m.dex, u1, &cls, &name, &type, &fe)) {
                ok = mex_fail(&m, "%s.%s: invalid field reference #%u", method_name, method_sig, u1);
                break;
            }
            uint16_t fidx = cp_member(m.cp, 9, cls, name, type);
            int kind = desc_kind(type);
            ok = fidx && mex_load_reg(&m, a, kind) && emit_u1(&m.code, 0xb3) && emit_u2(&m.code, fidx);
            break;
        }
        /* ---- invokes ---- */
        case 0x6e: case 0x6f: case 0x70: case 0x71: case 0x72:
        case 0x74: case 0x75: case 0x76: case 0x77: case 0x78:
            ok = emit_invoke_instruction(&m, pc, op);
            break;
        /* ---- DEX 038/039 dynamic invocation (0xfa..0xff) ---- */
        case 0xfa: case 0xfb:
            ok = emit_invoke_polymorphic(&m, pc, op);
            break;
        case 0xfc: case 0xfd:
            /* invoke-custom needs CONSTANT_InvokeDynamic + BootstrapMethods and
             * a class file version >= 51; emit an explicit diagnostic instead of
             * silently producing a bodyless method. */
            ok = mex_fail(&m, "%s.%s: invoke-custom (call_site #%u) requires invokedynamic support, which is not implemented",
                          method_name, method_sig, u1);
            break;
        case 0xfe: {
            a = u0 >> 8;
            ok = emit_method_handle_expr(&m, u1) && mex_store_reg(&m, a, DK_REF);
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        case 0xff: {
            a = u0 >> 8;
            Buf psig = {0};
            Error pe = {0};
            if (!dex_proto_signature((Dex *)m.dex, u1, &psig, &pe)) {
                buf_free(&psig);
                ok = mex_fail(&m, "%s.%s: invalid proto #%u for const-method-type", method_name, method_sig, u1);
                break;
            }
            ok = emit_method_type_expr(&m, (const char *)psig.data) && mex_store_reg(&m, a, DK_REF);
            buf_free(&psig);
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        /* ---- unary / conversion (12x) ---- */
        case 0x7b: case 0x7c: case 0x7d: case 0x7e: case 0x7f: case 0x80:
        case 0x81: case 0x82: case 0x83: case 0x84: case 0x85: case 0x86: case 0x87: case 0x88:
        case 0x89: case 0x8a: case 0x8b: case 0x8c: case 0x8d: case 0x8e: case 0x8f: {
            a = (u0 >> 8) & 0xF;
            b = (u0 >> 12) & 0xF;
            int src_kind = DK_INT, dst_kind = DK_INT;
            uint8_t jop = 0;
            switch (op) {
            case 0x7b: src_kind = DK_INT; jop = 0x74; dst_kind = DK_INT; break;   /* ineg */
            case 0x7c: src_kind = DK_INT; jop = 0; dst_kind = DK_INT; break;      /* not-int */
            case 0x7d: src_kind = DK_LONG; jop = 0x75; dst_kind = DK_LONG; break; /* lneg */
            case 0x7e: src_kind = DK_LONG; jop = 0; dst_kind = DK_LONG; break;    /* not-long */
            case 0x7f: src_kind = DK_FLOAT; jop = 0x76; dst_kind = DK_FLOAT; break; /* fneg */
            case 0x80: src_kind = DK_DOUBLE; jop = 0x77; dst_kind = DK_DOUBLE; break; /* dneg */
            case 0x81: src_kind = DK_INT; jop = 0x85; dst_kind = DK_LONG; break;  /* i2l */
            case 0x82: src_kind = DK_INT; jop = 0x86; dst_kind = DK_FLOAT; break; /* i2f */
            case 0x83: src_kind = DK_INT; jop = 0x87; dst_kind = DK_DOUBLE; break; /* i2d */
            case 0x84: src_kind = DK_LONG; jop = 0x88; dst_kind = DK_INT; break;  /* l2i */
            case 0x85: src_kind = DK_LONG; jop = 0x89; dst_kind = DK_FLOAT; break; /* l2f */
            case 0x86: src_kind = DK_LONG; jop = 0x8a; dst_kind = DK_DOUBLE; break; /* l2d */
            case 0x87: src_kind = DK_FLOAT; jop = 0x8b; dst_kind = DK_INT; break; /* f2i */
            case 0x88: src_kind = DK_FLOAT; jop = 0x8c; dst_kind = DK_LONG; break; /* f2l */
            case 0x89: src_kind = DK_FLOAT; jop = 0x8d; dst_kind = DK_DOUBLE; break; /* f2d */
            case 0x8a: src_kind = DK_DOUBLE; jop = 0x8e; dst_kind = DK_INT; break; /* d2i */
            case 0x8b: src_kind = DK_DOUBLE; jop = 0x8f; dst_kind = DK_LONG; break; /* d2l */
            case 0x8c: src_kind = DK_DOUBLE; jop = 0x90; dst_kind = DK_FLOAT; break; /* d2f */
            case 0x8d: src_kind = DK_INT; jop = 0x91; dst_kind = DK_INT; break;  /* i2b */
            case 0x8e: src_kind = DK_INT; jop = 0x92; dst_kind = DK_INT; break;  /* i2c */
            case 0x8f: src_kind = DK_INT; jop = 0x93; dst_kind = DK_INT; break;  /* i2s */
            }
            if (op == 0x7c) {
                ok = mex_load_reg(&m, b, DK_INT) && emit_u1(&m.code, 0x02) && emit_u1(&m.code, 0x82) &&
                     mex_store_reg(&m, a, DK_INT);
            } else if (op == 0x7e) {
                ok = mex_load_reg(&m, b, DK_LONG) && emit_push_long(&m.code, m.cp, -1) && emit_u1(&m.code, 0x83) &&
                     mex_store_reg(&m, a, DK_LONG);
            } else {
                ok = mex_load_reg(&m, b, src_kind) && emit_u1(&m.code, jop) && mex_store_reg(&m, a, dst_kind);
            }
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        /* ---- binary ops (23x) ---- */
        case 0x90: case 0x91: case 0x92: case 0x93: case 0x94: case 0x95: case 0x96: case 0x97:
        case 0x98: case 0x99: case 0x9a: case 0x9b: case 0x9c: case 0x9d: case 0x9e: case 0x9f:
        case 0xa0: case 0xa1: case 0xa2: case 0xa3: case 0xa4: case 0xa5: case 0xa6: case 0xa7:
        case 0xa8: case 0xa9: case 0xaa: case 0xab: case 0xac: case 0xad: case 0xae: case 0xaf: {
            a = u0 >> 8;
            b = u1 & 0xFF;
            c = u1 >> 8;
            uint8_t jop = 0;
            int kind = DK_INT, rhs_kind = DK_INT;
            if (!binary_table_op(op, &jop, &kind, &rhs_kind)) {
                ok = mex_fail(&m, "%s.%s: unsupported binary opcode 0x%02x", method_name, method_sig, op);
                break;
            }
            ok = mex_load_reg(&m, b, kind) && mex_load_reg(&m, c, rhs_kind) && emit_u1(&m.code, jop) &&
                 mex_store_reg(&m, a, kind);
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        /* ---- binary ops (12x two-address) ---- */
        case 0xb0: case 0xb1: case 0xb2: case 0xb3: case 0xb4: case 0xb5: case 0xb6: case 0xb7:
        case 0xb8: case 0xb9: case 0xba: case 0xbb: case 0xbc: case 0xbd: case 0xbe: case 0xbf:
        case 0xc0: case 0xc1: case 0xc2: case 0xc3: case 0xc4: case 0xc5: case 0xc6: case 0xc7:
        case 0xc8: case 0xc9: case 0xca: case 0xcb: case 0xcc: case 0xcd: case 0xce: case 0xcf: {
            a = (u0 >> 8) & 0xF;
            b = (u0 >> 12) & 0xF;
            uint8_t jop = 0;
            int kind = DK_INT, rhs_kind = DK_INT;
            if (!binary_table_op(op, &jop, &kind, &rhs_kind)) {
                ok = mex_fail(&m, "%s.%s: unsupported binary opcode 0x%02x", method_name, method_sig, op);
                break;
            }
            ok = mex_load_reg(&m, a, kind) && mex_load_reg(&m, b, rhs_kind) && emit_u1(&m.code, jop) &&
                 mex_store_reg(&m, a, kind);
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        /* ---- binary literal ops (22s lit16 / 22b lit8) ---- */
        case 0xd0: case 0xd1: case 0xd2: case 0xd3: case 0xd4: case 0xd5: case 0xd6: case 0xd7:
        case 0xd8: case 0xd9: case 0xda: case 0xdb: case 0xdc: case 0xdd: case 0xde: case 0xdf:
        case 0xe0: case 0xe1: case 0xe2: {
            int32_t lit;
            uint8_t base;
            if (op <= 0xd7) {
                a = (u0 >> 8) & 0xF;
                b = (u0 >> 12) & 0xF;
                lit = (int16_t)u1;
                base = (uint8_t)(op - 0xd0); /* 0 add,1 rsub,2 mul,3 div,4 rem,5 and,6 or,7 xor */
            } else {
                a = u0 >> 8;
                b = u1 & 0xFF;
                lit = (int8_t)((u1 >> 8) & 0xFF);
                base = (uint8_t)(op - 0xd8); /* 0 add,1 rsub,2 mul,3 div,4 rem,5 and,6 or,7 xor,8 shl,9 shr,10 ushr */
            }
            static const uint8_t jops[11] = {0x60, 0x64, 0x68, 0x6c, 0x70, 0x7e, 0x80, 0x82, 0x78, 0x7a, 0x7c};
            if (base == 1) { /* rsub: lit - src */
                ok = emit_push_int(&m.code, m.cp, lit) && mex_load_reg(&m, b, DK_INT) && emit_u1(&m.code, 0x64) &&
                     mex_store_reg(&m, a, DK_INT);
            } else {
                ok = mex_load_reg(&m, b, DK_INT) && emit_push_int(&m.code, m.cp, lit) && emit_u1(&m.code, jops[base]) &&
                     mex_store_reg(&m, a, DK_INT);
            }
            if (ok) m.reg_elem[a] = AE_NONE;
            break;
        }
        default:
            ok = mex_fail(&m, "%s.%s: unimplemented DEX opcode 0x%02x at pc %u", method_name, method_sig, op, pc);
            break;
        }
        if (!ok || m.failed) {
            if (!m.failed) mex_fail(&m, "%s.%s: translation failure at pc %u (opcode 0x%02x)", method_name, method_sig, pc, op);
            mex_cleanup(&m);
            return 0;
        }
        for (uint32_t k = pc + 1; k < pc + len && k < insns_size; k++) {
            /* trailing code units of the instruction are not valid branch targets */
            if (m.pc_map[k] == UINT32_MAX) m.pc_map[k] = UINT32_MAX;
        }
        pc += len;
    }
    m.cur_opcode_valid = 0;
    m.pc_map[insns_size] = (uint32_t)m.code.len;

    /* Patch branch offsets. */
    for (size_t i = 0; i < m.patch_count; i++) {
        BranchPatch *bp = &m.patches[i];
        uint32_t target = mex_map_pc(&m, bp->target_pc);
        int64_t diff = (int64_t)target - (int64_t)bp->base;
        if (bp->pos + (bp->rel16 ? 2u : 4u) > m.code.len) {
            mex_fail(&m, "%s.%s: internal patch error", method_name, method_sig);
            mex_cleanup(&m);
            return 0;
        }
        if (bp->rel16) {
            if (diff < -32768 || diff > 32767) {
                mex_fail(&m, "%s.%s: branch offset overflow", method_name, method_sig);
                mex_cleanup(&m);
                return 0;
            }
            uint16_t v = (uint16_t)(int16_t)diff;
            m.code.data[bp->pos] = (uint8_t)((v >> 8) & 0xFF);
            m.code.data[bp->pos + 1] = (uint8_t)(v & 0xFF);
        } else {
            if (diff < INT32_MIN || diff > INT32_MAX) {
                mex_fail(&m, "%s.%s: branch offset overflow", method_name, method_sig);
                mex_cleanup(&m);
                return 0;
            }
            uint32_t v = (uint32_t)(int32_t)diff;
            m.code.data[bp->pos] = (uint8_t)((v >> 24) & 0xFF);
            m.code.data[bp->pos + 1] = (uint8_t)((v >> 16) & 0xFF);
            m.code.data[bp->pos + 2] = (uint8_t)((v >> 8) & 0xFF);
            m.code.data[bp->pos + 3] = (uint8_t)(v & 0xFF);
        }
    }

    /* Emit the JVM exception table. */
    for (size_t i = 0; i < m.try_count; i++) {
        TryEntry *te = &m.tries[i];
        uint32_t start = mex_map_pc(&m, te->start_pc);
        uint32_t end = mex_map_pc(&m, te->end_pc);
        uint32_t handler = mex_map_pc(&m, te->handler_pc);
        uint32_t catch_type = 0;
        if (te->catch_type_idx >= 0) {
            const char *desc = dex_type((Dex *)dex, (uint32_t)te->catch_type_idx);
            uint16_t cidx = desc ? cp_class_desc(cp, desc) : 0;
            if (!cidx) {
                mex_fail(&m, "%s.%s: invalid catch type", method_name, method_sig);
                mex_cleanup(&m);
                return 0;
            }
            catch_type = cidx;
        }
        if (start > 65535u || end > 65535u || handler > 65535u) {
            mex_fail(&m, "%s.%s: method code too large", method_name, method_sig);
            mex_cleanup(&m);
            return 0;
        }
        if (!be_u2(out_exceptions, start) || !be_u2(out_exceptions, end) ||
            !be_u2(out_exceptions, handler) || !be_u2(out_exceptions, catch_type)) {
            mex_fail(&m, "%s.%s: out of memory", method_name, method_sig);
            mex_cleanup(&m);
            return 0;
        }
    }
    if (m.code.len > 65535u) {
        mex_fail(&m, "%s.%s: method code too large", method_name, method_sig);
        mex_cleanup(&m);
        return 0;
    }
    if (m.max_stack_est < 4) m.max_stack_est = 4;
    if (m.max_stack_est > 65535) m.max_stack_est = 65535;
    *out_max_stack = (uint16_t)m.max_stack_est;
    *out_max_locals = (uint16_t)max_locals;
    *out_code = m.code;
    m.code.data = NULL;
    m.code.len = 0;
    m.code.cap = 0;
    mex_cleanup(&m);
    return 1;
}

/* ------------------------------------------------------------------------- */
/* Class file writer                                                         */
/* ------------------------------------------------------------------------- */

static uint16_t map_access_flags(uint32_t dex_flags) {
    /* ACC_CONSTRUCTOR (0x10000) and ACC_DECLARED_SYNCHRONIZED (0x20000) are
     * DEX-only; all other low bits map to JVM access flags. */
    return (uint16_t)(dex_flags & 0x1FFFu);
}

/* Validates an internal JVM class name used as a JAR entry path
 * (`pkg/Name.class`). Rejects empty/malformed names, empty/"."/".." path
 * segments, backslashes and control characters so a crafted DEX cannot
 * produce an unsafe or non-canonical ZIP entry. */
static int internal_name_valid(const char *name) {
    if (!name || !name[0]) return 0;
    size_t len = strlen(name);
    if (len > 65535u || name[0] == '/' || name[len - 1] == '/') return 0;
    const char *seg = name;
    for (const char *p = name;; p++) {
        unsigned char c = (unsigned char)*p;
        if (c == '/' || c == 0) {
            size_t seg_len = (size_t)(p - seg);
            if (seg_len == 0) return 0;
            if (seg_len == 1 && seg[0] == '.') return 0;
            if (seg_len == 2 && seg[0] == '.' && seg[1] == '.') return 0;
            if (c == 0) break;
            seg = p + 1;
        } else if (c == '\\' || c == ';' || c == '[' || c < 0x20 || c == 0x7F) {
            return 0;
        }
    }
    return 1;
}

/* DEX type descriptor `Lpkg/Name;` -> JVM internal binary name `pkg/Name`
 * (no leading L, no trailing semicolon). Returns NULL for malformed names. */
static char *descriptor_to_internal(const char *desc) {
    if (!desc || desc[0] != 'L') return NULL;
    size_t len = strlen(desc);
    if (len < 3 || len > 65537u || desc[len - 1] != ';') return NULL;
    size_t n = len - 2;
    char *out = (char *)malloc(n + 1);
    if (!out) return NULL;
    memcpy(out, desc + 1, n);
    out[n] = 0;
    if (!internal_name_valid(out)) {
        free(out);
        return NULL;
    }
    return out;
}

static __attribute__((unused)) int write_attribute(Buf *body, uint16_t name_idx, const uint8_t *data, size_t len) {
    if (len > 0xFFFFFFFFu) return 0;
    return be_u2(body, name_idx) && be_u4(body, (uint32_t)len) && buf_put(body, data, len);
}

static int class_constant_value_index(Cp *cp, Dex *dex, const EncVal *sv, const char *ftype, Error *err) {
    if (sv->type == EV_NULL) return 0;
    switch (ftype[0]) {
    case 'Z': case 'B': case 'C': case 'S': case 'I':
        return cp_int(cp, sv->i);
    case 'J':
        return cp_long(cp, sv->j);
    case 'F':
        return cp_float_bits(cp, (uint32_t)sv->i);
    case 'D':
        return cp_double_bits(cp, (uint64_t)sv->j);
    case 'L':
        if (strcmp(ftype, "Ljava/lang/String;") == 0) {
            if (sv->type != EV_STRING) {
                err_set(err, "unsupported static String initializer");
                return 0;
            }
            const char *s = dex_string(dex, sv->ref);
            if (!s) {
                err_set(err, "invalid static String index");
                return 0;
            }
            return cp_string(cp, s);
        }
        err_set(err, "unsupported static object initializer of type %s", ftype);
        return 0;
    default:
        err_set(err, "unsupported static value for descriptor %s", ftype);
        return 0;
    }
}

/* Number of JVM local slots occupied by incoming arguments (this + params). */
static uint32_t method_argument_slots(uint32_t method_flags, const char *sig) {
    uint32_t slots = (method_flags & 0x0008u) ? 0u : 1u; /* ACC_STATIC */
    const char *p = sig ? strchr(sig, '(') : NULL;
    if (!p) return slots;
    p++;
    while (*p && *p != ')') {
        int k = DK_INT;
        if (!desc_step(&p, &k)) break;
        slots += (uint32_t)kind_slots(k);
    }
    return slots;
}

/* Emits a verifier-safe method body that throws UnsupportedOperationException
 * with the translation failure reason:
 *   new java/lang/UnsupportedOperationException
 *   dup
 *   ldc "<reason>"
 *   invokespecial UnsupportedOperationException.<init>(Ljava/lang/String;)V
 *   athrow
 * Used when a DEX method contains an untranslated opcode or malformed code so
 * the rest of the class and DEX image still convert to valid bytecode. */
static int emit_unsupported_stub(Cp *cp, const char *message, uint32_t method_flags, const char *sig,
                                 Buf *out_code, Buf *out_exceptions, uint16_t *out_max_stack,
                                 uint16_t *out_max_locals) {
    uint16_t ex_class = cp_class_internal(cp, "java/lang/UnsupportedOperationException");
    uint16_t ex_string = cp_string(cp, message && message[0] ? message : "DEX method not supported");
    uint16_t ex_init = cp_member(cp, 10, "Ljava/lang/UnsupportedOperationException;", "<init>",
                                 "(Ljava/lang/String;)V");
    if (!ex_class || !ex_string || !ex_init || cp->oom) return 0;
    Buf code = {0};
    int ok = emit_u1(&code, 0xbb) && emit_u2(&code, ex_class) && /* new */
             emit_u1(&code, 0x59) && /* dup */
             emit_ldc_index(&code, ex_string) && /* ldc message */
             emit_u1(&code, 0xb7) && emit_u2(&code, ex_init) && /* invokespecial <init>(String) */
             emit_u1(&code, 0xbf); /* athrow */
    if (!ok || code.oom) {
        buf_free(&code);
        return 0;
    }
    uint32_t locals = method_argument_slots(method_flags, sig);
    *out_code = code;
    *out_exceptions = (Buf){0};
    *out_max_stack = 3;
    *out_max_locals = (uint16_t)(locals > 65535u ? 65535u : locals);
    return 1;
}

static int emit_method_info(Dex *dex, Cp *cp, const char *class_desc, const char *class_name, const ClassData *data,
                            Buf *body, Error *err) {
    uint32_t total = data->direct_count + data->virtual_count;
    if (total > 65535u) {
        err_set(err, "%s: too many methods (%u)", class_name ? class_name : "?", total);
        return 0;
    }
    if (!be_u2(body, total)) {
        err_set(err, "out of memory");
        return 0;
    }
    for (uint32_t i = 0; i < total; i++) {
        const EncMethod *em = i < data->direct_count ? &data->direct_methods[i]
                                                      : &data->virtual_methods[i - data->direct_count];
        const char *mcls = NULL, *mname = NULL;
        Buf sig = {0};
        Error local = {0};
        if (!dex_method_ref(dex, em->idx, &mcls, &mname, &sig, &local)) {
            err_set(err, "%s", local.msg[0] ? local.msg : "invalid method reference");
            buf_free(&sig);
            return 0;
        }
        const char *msig = (const char *)sig.data;
        uint16_t mflags = map_access_flags(em->flags);
        uint16_t name_idx = cp_utf8(cp, mname);
        uint16_t desc_idx = cp_utf8(cp, msig);
        if (!name_idx || !desc_idx) {
            err_set(err, "%s.%s: constant pool overflow", mname, msig);
            buf_free(&sig);
            return 0;
        }
        int has_code = em->code_off != 0 && !(mflags & (0x0100u | 0x0400u));
        Buf code = {0}, exceptions = {0};
        uint16_t max_stack = 0, max_locals = 0;
        if (has_code) {
            /* Per-method isolation: a bad method must not drop the whole class
             * (or the whole DEX image). Translate into a private Error so the
             * class-level error state stays clean, then fall back to a valid
             * UnsupportedOperationException stub and log the exact reason. */
            Error merr = {0};
            if (!translate_method_code(dex, cp, class_desc, mname, msig, em->flags, em->code_off, &code, &exceptions,
                                       &max_stack, &max_locals, &merr)) {
                const char *reason = merr.msg[0] ? merr.msg : "method code translation failed";
                char message[256];
                if (merr.has_opcode) {
                    snprintf(message, sizeof(message),
                             "Unimplemented DEX opcode 0x%02X in %s.%s%s at pc %u: %.90s", merr.bad_opcode,
                             class_name ? class_name : "?", mname, msig, merr.bad_pc, reason);
                } else {
                    snprintf(message, sizeof(message), "DexToClass: unimplemented method %s.%s%s: %.150s",
                             class_name ? class_name : "?", mname, msig, reason);
                }
                fprintf(stderr,
                        "[DexToClass] %s.%s%s: %s -> emitting UnsupportedOperationException stub (%s)\n",
                        class_name ? class_name : "?", mname, msig, reason, message);
                buf_free(&code);
                buf_free(&exceptions);
                code = (Buf){0};
                exceptions = (Buf){0};
                if (!emit_unsupported_stub(cp, message, em->flags, msig, &code, &exceptions, &max_stack,
                                           &max_locals) ||
                    cp->oom) {
                    err_set(err, "%s.%s%s: %s (stub emission failed)", class_name ? class_name : "?", mname,
                            msig, reason);
                    buf_free(&code);
                    buf_free(&exceptions);
                    buf_free(&sig);
                    return 0;
                }
            }
        } else if (em->code_off == 0 && !(mflags & (0x0100u | 0x0400u))) {
            /* Abstract methods must carry ACC_ABSTRACT; otherwise flag it. */
            mflags = (uint16_t)(mflags | 0x0400u);
        }
        uint16_t attr_count = has_code ? 1 : 0;
        int ok = be_u2(body, mflags) && be_u2(body, name_idx) && be_u2(body, desc_idx) &&
                 be_u2(body, attr_count);
        if (ok && has_code) {
            uint16_t code_name = cp_utf8(cp, "Code");
            size_t exc_count = exceptions.len / 8;
            uint64_t attr_len = 2 + 2 + 4 + code.len + 2 + exceptions.len + 2;
            if (!code_name || attr_len > 0xFFFFFFFFu || !be_u2(body, code_name) ||
                !be_u4(body, (uint32_t)attr_len) || !be_u2(body, max_stack) || !be_u2(body, max_locals) ||
                !be_u4(body, (uint32_t)code.len) || !buf_put(body, code.data, code.len) ||
                !be_u2(body, (uint32_t)exc_count) || !buf_put(body, exceptions.data, exceptions.len) ||
                !be_u2(body, 0)) {
                ok = 0;
            }
        }
        if (!ok || cp->oom) {
            err_set(err, "%s.%s: failed to emit method", mname, msig);
            buf_free(&code);
            buf_free(&exceptions);
            buf_free(&sig);
            return 0;
        }
        buf_free(&code);
        buf_free(&exceptions);
        buf_free(&sig);
    }
    return 1;
}

static int translate_class(Dex *dex, uint32_t class_index, dex_class_output **out, Error *err) {
    *out = NULL;
    ClassDef def;
    if (!dex_class_def(dex, class_index, &def)) {
        err_set(err, "invalid class_def index %u", class_index);
        return 0;
    }
    const char *class_desc = dex_type(dex, def.class_idx);
    if (!class_desc || class_desc[0] != 'L') {
        err_set(err, "class_def %u has an invalid descriptor", class_index);
        return 0;
    }
    char *class_name = descriptor_to_internal(class_desc);
    if (!class_name) {
        err_set(err, "invalid class descriptor %s", class_desc);
        return 0;
    }
    const char *super_desc = def.superclass_idx == DEX_NO_INDEX ? NULL : dex_type(dex, def.superclass_idx);
    if (def.superclass_idx != DEX_NO_INDEX && !super_desc) {
        err_set(err, "%s: invalid superclass index", class_name);
        free(class_name);
        return 0;
    }

    Cp cp;
    memset(&cp, 0, sizeof(cp));
    ClassData data;
    memset(&data, 0, sizeof(data));
    EncVal *svals = NULL;
    uint32_t svals_count = 0;
    Buf body = {0};
    int ok = 0;

    uint16_t this_idx = cp_class_desc(&cp, class_desc);
    uint16_t super_idx = super_desc ? cp_class_desc(&cp, super_desc) : 0;
    if (!this_idx || (super_desc && !super_idx)) {
        err_set(err, "%s: constant pool overflow", class_name);
        goto done;
    }

    uint32_t iface_count = 0;
    if (def.interfaces_off) {
        if (!dex_range(dex, def.interfaces_off, 4)) {
            err_set(err, "%s: interfaces list out of bounds", class_name);
            goto done;
        }
        iface_count = rd_u4(dex->data + def.interfaces_off);
        if (iface_count > 65535u ||
            !dex_range(dex, (uint64_t)def.interfaces_off + 4, (uint64_t)iface_count * 2)) {
            err_set(err, "%s: invalid interface list", class_name);
            goto done;
        }
    }
    if (!class_data_parse(dex, def.class_data_off, &data, err)) goto done;
    if (!parse_static_values(dex, def.static_values_off, &svals, &svals_count, err)) goto done;
    if (svals_count > data.static_count) {
        fprintf(stderr,
                "[DexToClass] %s: static_values count %u exceeds %u static fields; ignoring extra values\n",
                class_name, svals_count, data.static_count);
        svals_count = data.static_count;
    }

    uint16_t cflags = map_access_flags(def.access_flags);
    if (!(cflags & 0x0200u)) cflags = (uint16_t)(cflags | 0x0020u); /* ACC_SUPER */
    if (!be_u2(&body, cflags) || !be_u2(&body, this_idx) || !be_u2(&body, super_idx) ||
        !be_u2(&body, iface_count)) {
        err_set(err, "%s: out of memory", class_name);
        goto done;
    }
    for (uint32_t i = 0; i < iface_count; i++) {
        uint32_t tidx = rd_u2(dex->data + def.interfaces_off + 4 + (size_t)i * 2);
        const char *idesc = dex_type(dex, tidx);
        uint16_t cidx = idesc ? cp_class_desc(&cp, idesc) : 0;
        if (!cidx) {
            err_set(err, "%s: invalid interface", class_name);
            goto done;
        }
        if (!be_u2(&body, cidx)) {
            err_set(err, "%s: out of memory", class_name);
            goto done;
        }
    }

    /* Fields */
    uint32_t field_count = data.static_count + data.instance_count;
    if (field_count > 65535u) {
        err_set(err, "%s: too many fields (%u)", class_name, field_count);
        goto done;
    }
    if (!be_u2(&body, field_count)) {
        err_set(err, "%s: out of memory", class_name);
        goto done;
    }
    for (uint32_t i = 0; i < field_count; i++) {
        int is_static = i < data.static_count;
        const EncField *ef = is_static ? &data.static_fields[i] : &data.instance_fields[i - data.static_count];
        const char *fcls = NULL, *fname = NULL, *ftype = NULL;
        Error local = {0};
        if (!dex_field_ref(dex, ef->idx, &fcls, &fname, &ftype, &local)) {
            err_set(err, "%s: %s", class_name, local.msg[0] ? local.msg : "invalid field reference");
            goto done;
        }
        uint16_t fflags = map_access_flags(ef->flags);
        uint16_t fname_idx = cp_utf8(&cp, fname);
        uint16_t fdesc_idx = cp_utf8(&cp, ftype);
        if (!fname_idx || !fdesc_idx) {
            err_set(err, "%s.%s: constant pool overflow", class_name, fname);
            goto done;
        }
        uint16_t cv_idx = 0;
        if (is_static && i < svals_count && svals[i].type != EV_NULL) {
            Error cverr = {0};
            cv_idx = class_constant_value_index(&cp, dex, &svals[i], ftype, &cverr);
            if (cp.oom) {
                err_set(err, "%s.%s: constant pool overflow", class_name, fname);
                goto done;
            }
            if (!cv_idx) {
                /* Non-fatal: omit the ConstantValue attribute and keep the class. */
                fprintf(stderr, "[DexToClass] %s.%s: %s -> omitting ConstantValue attribute\n", class_name,
                        fname, cverr.msg[0] ? cverr.msg : "unsupported static value");
            }
        }
        if (!be_u2(&body, fflags) || !be_u2(&body, fname_idx) || !be_u2(&body, fdesc_idx)) {
            err_set(err, "%s.%s: out of memory", class_name, fname);
            goto done;
        }
        if (cv_idx) {
            uint16_t attr_name = cp_utf8(&cp, "ConstantValue");
            if (!attr_name || !be_u2(&body, 1) || !be_u2(&body, attr_name) || !be_u4(&body, 2) ||
                !be_u2(&body, cv_idx)) {
                err_set(err, "%s.%s: out of memory", class_name, fname);
                goto done;
            }
        } else if (!be_u2(&body, 0)) {
            err_set(err, "%s.%s: out of memory", class_name, fname);
            goto done;
        }
    }

    /* Methods */
    if (!emit_method_info(dex, &cp, class_desc, class_name, &data, &body, err)) {
        if (!err->set || !err->msg[0]) err_set(err, "%s: method translation failed", class_name);
        goto done;
    }

    /* Class attributes: SourceFile */
    uint16_t class_attr_count = 0;
    uint16_t source_idx = 0;
    if (def.source_file_idx != DEX_NO_INDEX) {
        const char *source = dex_string(dex, def.source_file_idx);
        if (source && *source) {
            source_idx = cp_utf8(&cp, source);
            if (!source_idx) {
                err_set(err, "%s: constant pool overflow", class_name);
                goto done;
            }
            class_attr_count = 1;
        }
    }
    if (!be_u2(&body, class_attr_count)) {
        err_set(err, "%s: out of memory", class_name);
        goto done;
    }
    if (class_attr_count) {
        uint16_t attr_name = cp_utf8(&cp, "SourceFile");
        if (!attr_name || !be_u2(&body, attr_name) || !be_u4(&body, 2) || !be_u2(&body, source_idx)) {
            err_set(err, "%s: out of memory", class_name);
            goto done;
        }
    }
    if (cp.oom || body.oom) {
        err_set(err, "%s: constant pool or class body overflow", class_name);
        goto done;
    }

    Buf cp_bytes = {0};
    Buf cls = {0};
    if (!cp_write(&cp, &cp_bytes)) {
        err_set(err, "%s: failed to write constant pool", class_name);
        buf_free(&cp_bytes);
        goto done;
    }
    if (!be_u4(&cls, 0xCAFEBABEu) || !be_u2(&cls, 0) || !be_u2(&cls, CLASSFILE_MAJOR) ||
        !buf_put(&cls, cp_bytes.data, cp_bytes.len) || !buf_put(&cls, body.data, body.len) || cls.oom) {
        err_set(err, "%s: out of memory", class_name);
        buf_free(&cp_bytes);
        buf_free(&cls);
        goto done;
    }
    buf_free(&cp_bytes);

    dex_class_output *result = (dex_class_output *)calloc(1, sizeof(dex_class_output));
    if (!result) {
        err_set(err, "out of memory");
        buf_free(&cls);
        goto done;
    }
    result->descriptor = dup_str(class_desc);
    result->class_name = class_name;
    class_name = NULL;
    result->bytes = cls.data;
    result->size = cls.len;
    cls.data = NULL;
    buf_free(&cls);
    if (!result->descriptor) {
        free(result->class_name);
        free(result->bytes);
        free(result);
        err_set(err, "out of memory");
        goto done;
    }
    *out = result;
    ok = 1;

done:
    if (!ok && err && err->msg[0] && class_name && strstr(err->msg, class_name) == NULL) {
        char composed[1024];
        int n = snprintf(composed, sizeof(composed), "%.200s: %.500s", class_name, err->msg);
        if (n > 0) {
            size_t copy = (size_t)n < sizeof(err->msg) - 1 ? (size_t)n : sizeof(err->msg) - 1;
            memcpy(err->msg, composed, copy);
            err->msg[copy] = 0;
        }
    }
    free(class_name);
    free(svals);
    class_data_dispose(&data);
    cp_free(&cp);
    buf_free(&body);
    return ok;
}

/* ------------------------------------------------------------------------- */
/* Public API                                                                */
/* ------------------------------------------------------------------------- */

int dex_to_class_convert(const uint8_t *dex, size_t size, dex_conversion **out) {
    if (!out) return 1;
    *out = NULL;
    dex_conversion *conv = (dex_conversion *)calloc(1, sizeof(dex_conversion));
    if (!conv) return 1;
    Error err = {0};
    Dex parsed;
    memset(&parsed, 0, sizeof(parsed));
    if (!dex_init(&parsed, dex, size, &err)) {
        snprintf(conv->error, sizeof(conv->error), "%s", err.msg[0] ? err.msg : "invalid DEX image");
        *out = conv;
        return 1;
    }
    uint32_t count = parsed.class_defs_size;
    if (count > 65535u) {
        snprintf(conv->error, sizeof(conv->error), "too many classes in DEX image (%u)", count);
        dex_free(&parsed);
        *out = conv;
        return 1;
    }
    if (count) {
        conv->classes = (dex_class_output *)calloc(count, sizeof(dex_class_output));
        if (!conv->classes) {
            snprintf(conv->error, sizeof(conv->error), "out of memory");
            dex_free(&parsed);
            *out = conv;
            return 1;
        }
    }
    for (uint32_t i = 0; i < count; i++) {
        Error cerr = {0};
        dex_class_output *co = NULL;
        if (!translate_class(&parsed, i, &co, &cerr)) {
            snprintf(conv->error, sizeof(conv->error), "%s", cerr.msg[0] ? cerr.msg : "class translation failed");
            conv->count = i;
            *out = conv;
            dex_free(&parsed);
            return 1;
        }
        conv->classes[i] = *co;
        free(co);
        conv->count = i + 1;
    }
    dex_free(&parsed);
    *out = conv;
    return 0;
}

void dex_conversion_free(dex_conversion *conv) {
    if (!conv) return;
    if (conv->classes) {
        for (size_t i = 0; i < conv->count; i++) {
            free(conv->classes[i].descriptor);
            free(conv->classes[i].class_name);
            free(conv->classes[i].bytes);
        }
        free(conv->classes);
    }
    free(conv);
}

int dex_to_jar_convert_multi(const uint8_t *const *dex_images, const size_t *dex_sizes, size_t dex_count,
                             const char *jar_path, char *err, size_t err_len) {
    if (!dex_images || !dex_sizes || dex_count == 0 || !jar_path) {
        if (err && err_len) snprintf(err, err_len, "invalid JAR conversion arguments");
        return 1;
    }
    if (dex_count > 65535u) {
        if (err && err_len) snprintf(err, err_len, "too many DEX images");
        return 1;
    }
    static const char manifest[] = "Manifest-Version: 1.0\r\nCreated-By: Tachianime DexToClass\r\n\r\n";
    dex_conversion **convs = (dex_conversion **)calloc(dex_count, sizeof(dex_conversion *));
    if (!convs) {
        if (err && err_len) snprintf(err, err_len, "out of memory");
        return 1;
    }
    ZipEntry *entries = NULL;
    char **names = NULL;
    size_t class_count = 0;
    size_t count = 0;
    int status = 1;

    size_t capacity = 1;
    for (size_t d = 0; d < dex_count; d++) {
        if (!dex_images[d]) {
            if (err && err_len) snprintf(err, err_len, "DEX #%zu : image manquante", d + 1);
            goto cleanup;
        }
        if (dex_sizes[d] == 0) {
            if (err && err_len) snprintf(err, err_len, "DEX #%zu : image vide", d + 1);
            goto cleanup;
        }
        if (dex_to_class_convert(dex_images[d], dex_sizes[d], &convs[d]) != 0) {
            if (err && err_len) {
                snprintf(err, err_len, "DEX #%zu : %s", d + 1,
                         convs[d] && convs[d]->error[0] ? convs[d]->error : "DEX conversion failed");
            }
            goto cleanup;
        }
        if (!convs[d]) {
            if (err && err_len) snprintf(err, err_len, "DEX #%zu : conversion vide", d + 1);
            goto cleanup;
        }
        if (convs[d]->count > 65535u || capacity + convs[d]->count > 65535u) {
            if (err && err_len) snprintf(err, err_len, "DEX #%zu : trop de classes pour un JAR", d + 1);
            goto cleanup;
        }
        capacity += convs[d]->count;
    }

    entries = (ZipEntry *)calloc(capacity, sizeof(ZipEntry));
    names = (char **)calloc(capacity, sizeof(char *));
    if (!entries || !names) {
        if (err && err_len) snprintf(err, err_len, "out of memory");
        goto cleanup;
    }
    entries[count].name = "META-INF/MANIFEST.MF";
    entries[count].data = (const uint8_t *)manifest;
    entries[count].size = sizeof(manifest) - 1;
    count++;

    for (size_t d = 0; d < dex_count; d++) {
        dex_conversion *conv = convs[d];
        for (size_t i = 0; i < conv->count; i++) {
            dex_class_output *co = &conv->classes[i];
            if (!co->class_name || !internal_name_valid(co->class_name) || !co->bytes || co->size == 0) {
                if (err && err_len) {
                    snprintf(err, err_len, "DEX #%zu : nom de classe interne invalide pour l'entree JAR : %s", d + 1,
                             co->descriptor && co->descriptor[0] ? co->descriptor : "?");
                }
                goto cleanup;
            }
            int duplicate = 0;
            for (size_t j = 0; j < class_count; j++) {
                if (strcmp(names[j], co->class_name) == 0) {
                    duplicate = 1;
                    break;
                }
            }
            if (duplicate) continue;
            size_t name_len = strlen(co->class_name) + 7; /* ".class" + NUL */
            char *name = (char *)malloc(name_len);
            char *key = dup_str(co->class_name);
            if (!name || !key) {
                free(name);
                free(key);
                if (err && err_len) snprintf(err, err_len, "out of memory");
                goto cleanup;
            }
            snprintf(name, name_len, "%s.class", co->class_name);
            names[class_count++] = key;
            entries[count].name = name;
            entries[count].data = co->bytes;
            entries[count].size = co->size;
            count++;
        }
    }

    Error zerr = {0};
    if (!zip_write(jar_path, entries, count, &zerr)) {
        if (err && err_len) snprintf(err, err_len, "%s", zerr.msg[0] ? zerr.msg : "failed to write JAR");
        goto cleanup;
    }
    status = 0;

cleanup:
    if (names) {
        for (size_t i = 0; i < class_count; i++) free(names[i]);
        free(names);
    }
    if (entries) {
        for (size_t i = 1; i < count; i++) free((void *)entries[i].name);
        free(entries);
    }
    if (convs) {
        for (size_t d = 0; d < dex_count; d++) dex_conversion_free(convs[d]);
        free(convs);
    }
    return status;
}

int dex_to_jar_convert(const uint8_t *dex, size_t size, const char *jar_path, char *err, size_t err_len) {
    const uint8_t *images[1] = {dex};
    size_t sizes[1] = {size};
    return dex_to_jar_convert_multi(images, sizes, 1, jar_path, err, err_len);
}
