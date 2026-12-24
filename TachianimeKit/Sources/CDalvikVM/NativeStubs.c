#include "NativeStubs.h"

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* ------------------------------------------------------------------------- */
/* Small helpers                                                             */
/* ------------------------------------------------------------------------- */

static char *stub_strdup(const char *s) {
    if (!s) return NULL;
    size_t n = strlen(s) + 1;
    char *out = (char *)malloc(n);
    if (out) memcpy(out, s, n);
    return out;
}

static void stub_err(char *err, size_t err_len, const char *fmt, ...) {
    if (!err || err_len == 0) return;
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(err, err_len, fmt, ap);
    va_end(ap);
}

static uint16_t rd16(const uint8_t *p) { return (uint16_t)(p[0] | ((uint16_t)p[1] << 8)); }
static uint32_t rd32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

/* Growable byte buffer with big-endian writers. */
typedef struct {
    uint8_t *data;
    size_t len, cap;
    int oom;
} CBuf;

static void cb_free(CBuf *b) {
    free(b->data);
    memset(b, 0, sizeof(*b));
}

static int cb_put(CBuf *b, const void *data, size_t len) {
    if (!len) return 1;
    if (b->len + len > b->cap) {
        size_t cap = b->cap ? b->cap : 128;
        while (cap < b->len + len) cap *= 2;
        uint8_t *grown = (uint8_t *)realloc(b->data, cap);
        if (!grown) {
            b->oom = 1;
            return 0;
        }
        b->data = grown;
        b->cap = cap;
    }
    memcpy(b->data + b->len, data, len);
    b->len += len;
    return 1;
}

static int cb_u1(CBuf *b, uint32_t v) {
    uint8_t x = (uint8_t)(v & 0xFF);
    return cb_put(b, &x, 1);
}
static int cb_u2(CBuf *b, uint32_t v) {
    uint8_t x[2] = {(uint8_t)((v >> 8) & 0xFF), (uint8_t)(v & 0xFF)};
    return cb_put(b, x, 2);
}
static int cb_u4(CBuf *b, uint32_t v) {
    uint8_t x[4] = {(uint8_t)((v >> 24) & 0xFF), (uint8_t)((v >> 16) & 0xFF),
                    (uint8_t)((v >> 8) & 0xFF), (uint8_t)(v & 0xFF)};
    return cb_put(b, x, 4);
}

/* String set (used for declared classes, interface markers and references). */
typedef struct {
    char **items;
    size_t count, cap;
} StrSet;

static int strset_contains(const StrSet *set, const char *s) {
    for (size_t i = 0; i < set->count; i++) {
        if (strcmp(set->items[i], s) == 0) return 1;
    }
    return 0;
}

static int strset_add(StrSet *set, const char *s) {
    if (strset_contains(set, s)) return 1;
    if (set->count == set->cap) {
        size_t cap = set->cap ? set->cap * 2 : 16;
        char **grown = (char **)realloc(set->items, cap * sizeof(char *));
        if (!grown) return 0;
        set->items = grown;
        set->cap = cap;
    }
    char *copy = stub_strdup(s);
    if (!copy) return 0;
    set->items[set->count++] = copy;
    return 1;
}

static void strset_free(StrSet *set) {
    for (size_t i = 0; i < set->count; i++) free(set->items[i]);
    free(set->items);
    memset(set, 0, sizeof(*set));
}

static char *internal_from_descriptor(const char *desc) {
    size_t len = strlen(desc);
    if (len < 3 || desc[0] != 'L' || desc[len - 1] != ';') return NULL;
    size_t n = len - 2;
    char *out = (char *)malloc(n + 1);
    if (!out) return NULL;
    memcpy(out, desc + 1, n);
    out[n] = 0;
    return out;
}

/* ------------------------------------------------------------------------- */
/* Dalvik instruction lengths (for scanning field/invoke opcodes)            */
/* ------------------------------------------------------------------------- */

static uint32_t stub_opcode_units(uint8_t op) {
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
    case 0x18:
        return 5;
    default:
        return 0;
    }
}

typedef struct {
    uint8_t *field_static;
    uint8_t *field_instance;
    uint8_t *method_interface;
    uint8_t *method_static;
} DexScan;

static void scan_dex_code(dv_dex *dex, DexScan *scan) {
    uint32_t fsize = dex->field_ids_size;
    uint32_t msize = dex->method_ids_size;
    if (fsize) {
        scan->field_static = (uint8_t *)calloc(fsize, 1);
        scan->field_instance = (uint8_t *)calloc(fsize, 1);
    }
    if (msize) {
        scan->method_interface = (uint8_t *)calloc(msize, 1);
        scan->method_static = (uint8_t *)calloc(msize, 1);
    }
    if ((fsize && (!scan->field_static || !scan->field_instance)) ||
        (msize && (!scan->method_interface || !scan->method_static))) {
        return;
    }
    for (uint32_t c = 0; c < dex->class_defs_size; c++) {
        dv_class_data *cd = dex_get_class_data(dex, (int)c);
        if (!cd) continue;
        for (int list = 0; list < 2; list++) {
            dv_encoded_method *methods = list == 0 ? cd->direct_methods : cd->virtual_methods;
            uint32_t count = list == 0 ? cd->direct_count : cd->virtual_count;
            for (uint32_t i = 0; i < count; i++) {
                uint32_t code_off = methods[i].code_off;
                if (!code_off) continue;
                dv_code_item item;
                if (dex_read_code_item(dex, code_off, &item) != DV_OK || !item.insns) continue;
                uint32_t pc = 0;
                uint32_t size = item.insns_size;
                const uint8_t *insns = item.insns;
                while (pc < size) {
                    uint16_t u0 = rd16(insns + (size_t)pc * 2);
                    uint8_t op = (uint8_t)(u0 & 0xFF);
                    uint32_t len = 0;
                    if (op == 0x00) {
                        if (u0 == 0x0100u && pc + 1 < size) {
                            len = 4u + 2u * rd16(insns + (size_t)(pc + 1) * 2);
                        } else if (u0 == 0x0200u && pc + 1 < size) {
                            len = 2u + 4u * rd16(insns + (size_t)(pc + 1) * 2);
                        } else if (u0 == 0x0300u && pc + 3 < size) {
                            uint32_t width = rd16(insns + (size_t)(pc + 1) * 2);
                            uint32_t count = rd32(insns + (size_t)(pc + 2) * 2);
                            len = 4u + (uint32_t)(((uint64_t)width * count + 1) / 2);
                            if (width == 0 || count > size * 2u) len = 0;
                        } else {
                            len = 1;
                        }
                    } else {
                        len = stub_opcode_units(op);
                    }
                    if (len == 0 || pc + len > size) break;
                    if (op >= 0x60 && op <= 0x6d && pc + 1 < size && scan->field_static) {
                        uint32_t fidx = rd16(insns + (size_t)(pc + 1) * 2);
                        if (fidx < fsize) scan->field_static[fidx] = 1;
                    } else if (op >= 0x52 && op <= 0x5f && pc + 1 < size && scan->field_instance) {
                        uint32_t fidx = rd16(insns + (size_t)(pc + 1) * 2);
                        if (fidx < fsize) scan->field_instance[fidx] = 1;
                    } else if ((op == 0x72 || op == 0x78) && pc + 1 < size && scan->method_interface) {
                        uint32_t midx = rd16(insns + (size_t)(pc + 1) * 2);
                        if (midx < msize) scan->method_interface[midx] = 1;
                    } else if ((op == 0x71 || op == 0x77) && pc + 1 < size && scan->method_static) {
                        uint32_t midx = rd16(insns + (size_t)(pc + 1) * 2);
                        if (midx < msize) scan->method_static[midx] = 1;
                    }
                    pc += len;
                }
            }
        }
    }
}

/* ------------------------------------------------------------------------- */
/* Class file builder                                                        */
/* ------------------------------------------------------------------------- */

typedef struct {
    uint8_t tag;
    uint16_t a, b;
    uint32_t u32;
    char *str;
    uint32_t len;
} CpEntry;

typedef struct {
    CpEntry *entries;
    uint32_t count, cap;
    int oom;
} StubCp;

static void cp_init(StubCp *cp) { memset(cp, 0, sizeof(*cp)); }

static void cp_free(StubCp *cp) {
    for (uint32_t i = 0; i < cp->count; i++) free(cp->entries[i].str);
    free(cp->entries);
    memset(cp, 0, sizeof(*cp));
}

static uint16_t cp_push(StubCp *cp, const CpEntry *e) {
    if (cp->count + 1 > 65534u) {
        cp->oom = 1;
        return 0;
    }
    if (cp->count == cp->cap) {
        uint32_t cap = cp->cap ? cp->cap * 2 : 64;
        CpEntry *grown = (CpEntry *)realloc(cp->entries, (size_t)cap * sizeof(CpEntry));
        if (!grown) {
            cp->oom = 1;
            return 0;
        }
        cp->entries = grown;
        cp->cap = cap;
    }
    cp->entries[cp->count] = *e;
    cp->count++;
    return (uint16_t)cp->count; /* 1-based */
}

static uint16_t cp_utf8(StubCp *cp, const char *s) {
    size_t len = strlen(s);
    if (len > 65535u) {
        cp->oom = 1;
        return 0;
    }
    CpEntry e;
    memset(&e, 0, sizeof(e));
    e.tag = 1;
    e.str = stub_strdup(s);
    e.len = (uint32_t)len;
    if (!e.str) {
        cp->oom = 1;
        return 0;
    }
    return cp_push(cp, &e);
}

static uint16_t cp_class(StubCp *cp, const char *internal) {
    uint16_t name = cp_utf8(cp, internal);
    CpEntry e;
    memset(&e, 0, sizeof(e));
    e.tag = 7;
    e.a = name;
    return name ? cp_push(cp, &e) : 0;
}

static uint16_t cp_name_type(StubCp *cp, const char *name, const char *desc) {
    uint16_t n = cp_utf8(cp, name);
    uint16_t d = cp_utf8(cp, desc);
    CpEntry e;
    memset(&e, 0, sizeof(e));
    e.tag = 12;
    e.a = n;
    e.b = d;
    return (n && d) ? cp_push(cp, &e) : 0;
}

static uint16_t cp_member_ref(StubCp *cp, uint8_t tag, const char *owner_internal, const char *name,
                              const char *desc) {
    uint16_t owner = cp_class(cp, owner_internal);
    uint16_t nt = cp_name_type(cp, name, desc);
    CpEntry e;
    memset(&e, 0, sizeof(e));
    e.tag = tag;
    e.a = owner;
    e.b = nt;
    return (owner && nt) ? cp_push(cp, &e) : 0;
}

static int cp_write(const StubCp *cp, CBuf *out) {
    if (!cb_u2(out, cp->count + 1)) return 0;
    for (uint32_t i = 0; i < cp->count; i++) {
        const CpEntry *e = &cp->entries[i];
        if (!cb_u1(out, e->tag)) return 0;
        switch (e->tag) {
        case 1:
            if (!cb_u2(out, e->len) || !cb_put(out, e->str, e->len)) return 0;
            break;
        case 7:
            if (!cb_u2(out, e->a)) return 0;
            break;
        case 9:
        case 10:
        case 12:
            if (!cb_u2(out, e->a) || !cb_u2(out, e->b)) return 0;
            break;
        default:
            return 0;
        }
    }
    return 1;
}

typedef struct {
    char *name;
    char *sig;
    int is_static;
} MemberMethod;

typedef struct {
    char *name;
    char *type;
    int is_static;
} MemberField;

typedef struct {
    char *descriptor;
    char *internal;
    char *super_internal;
    char **interfaces;
    size_t interface_count, interface_cap;
    int is_interface;
    int freeze_methods;
    MemberMethod *methods;
    size_t method_count, method_cap;
    MemberField *fields;
    size_t field_count, field_cap;
} ClassBuild;

static void class_build_free(ClassBuild *cb) {
    free(cb->descriptor);
    free(cb->internal);
    free(cb->super_internal);
    for (size_t i = 0; i < cb->interface_count; i++) free(cb->interfaces[i]);
    free(cb->interfaces);
    for (size_t i = 0; i < cb->method_count; i++) {
        free(cb->methods[i].name);
        free(cb->methods[i].sig);
    }
    free(cb->methods);
    for (size_t i = 0; i < cb->field_count; i++) {
        free(cb->fields[i].name);
        free(cb->fields[i].type);
    }
    free(cb->fields);
    memset(cb, 0, sizeof(*cb));
}

static int class_build_add_interface(ClassBuild *cb, const char *internal_name) {
    for (size_t i = 0; i < cb->interface_count; i++) {
        if (strcmp(cb->interfaces[i], internal_name) == 0) return 1;
    }
    if (cb->interface_count == cb->interface_cap) {
        size_t cap = cb->interface_cap ? cb->interface_cap * 2 : 2;
        char **grown = (char **)realloc(cb->interfaces, cap * sizeof(char *));
        if (!grown) return 0;
        cb->interfaces = grown;
        cb->interface_cap = cap;
    }
    char *copy = stub_strdup(internal_name);
    if (!copy) return 0;
    cb->interfaces[cb->interface_count++] = copy;
    return 1;
}

static int class_build_add_method(ClassBuild *cb, const char *name, const char *sig, int is_static) {
    for (size_t i = 0; i < cb->method_count; i++) {
        if (strcmp(cb->methods[i].name, name) == 0 && strcmp(cb->methods[i].sig, sig) == 0) {
            if (is_static) cb->methods[i].is_static = 1;
            return 1;
        }
    }
    if (cb->method_count == cb->method_cap) {
        size_t cap = cb->method_cap ? cb->method_cap * 2 : 8;
        MemberMethod *grown = (MemberMethod *)realloc(cb->methods, cap * sizeof(MemberMethod));
        if (!grown) return 0;
        cb->methods = grown;
        cb->method_cap = cap;
    }
    char *n = stub_strdup(name);
    char *s = stub_strdup(sig);
    if (!n || !s) {
        free(n);
        free(s);
        return 0;
    }
    cb->methods[cb->method_count].name = n;
    cb->methods[cb->method_count].sig = s;
    cb->methods[cb->method_count].is_static = is_static ? 1 : 0;
    cb->method_count++;
    return 1;
}

static int class_build_add_field(ClassBuild *cb, const char *name, const char *type, int is_static) {
    for (size_t i = 0; i < cb->field_count; i++) {
        if (strcmp(cb->fields[i].name, name) == 0 && strcmp(cb->fields[i].type, type) == 0) {
            if (is_static) cb->fields[i].is_static = 1;
            return 1;
        }
    }
    if (cb->field_count == cb->field_cap) {
        size_t cap = cb->field_cap ? cb->field_cap * 2 : 4;
        MemberField *grown = (MemberField *)realloc(cb->fields, cap * sizeof(MemberField));
        if (!grown) return 0;
        cb->fields = grown;
        cb->field_cap = cap;
    }
    char *n = stub_strdup(name);
    char *t = stub_strdup(type);
    if (!n || !t) {
        free(n);
        free(t);
        return 0;
    }
    cb->fields[cb->field_count].name = n;
    cb->fields[cb->field_count].type = t;
    cb->fields[cb->field_count].is_static = is_static;
    cb->field_count++;
    return 1;
}

static int suffix_is_void_constructor(const char *name, const char *sig) {
    if (strcmp(name, "<init>") != 0 || !sig || sig[0] != '(') return 0;
    const char *close = strchr(sig, ')');
    return close && close[1] == 'V' && close[2] == 0;
}

/* Descriptor of a load instruction local slot kind: 0=int,1=long,2=float,3=double,4=ref */
static int local_kind(char c) {
    switch (c) {
    case 'J': return 1;
    case 'F': return 2;
    case 'D': return 3;
    case 'L':
    case '[': return 4;
    default: return 0;
    }
}

static uint8_t load_opcode(int kind) {
    switch (kind) {
    case 1: return 0x16; /* lload */
    case 2: return 0x17; /* fload */
    case 3: return 0x18; /* dload */
    case 4: return 0x19; /* aload */
    default: return 0x15; /* iload */
    }
}

typedef struct {
    CBuf code;
    uint16_t max_stack;
    uint16_t max_locals;
} CodeBlob;

/* Writes a Code attribute (including the attribute name index, added to cp). */
static int write_code_attr(StubCp *cp, CBuf *body, const CodeBlob *blob) {
    uint16_t name = cp_utf8(cp, "Code");
    uint64_t attr_len = 12u + blob->code.len;
    if (!name || cp->oom || attr_len > 0xFFFFFFFFu) return 0;
    return cb_u2(body, name) && cb_u4(body, (uint32_t)attr_len) && cb_u2(body, blob->max_stack) &&
           cb_u2(body, blob->max_locals) && cb_u4(body, (uint32_t)blob->code.len) &&
           cb_put(body, blob->code.data, blob->code.len) && cb_u2(body, 0) && cb_u2(body, 0);
}

static void add_native_record(stub_plan *plan, const char *class_internal, const char *method_name,
                              const char *descriptor, const char *shim_name, const char *shim_sig,
                              int kind) {
    stub_native *node = (stub_native *)calloc(1, sizeof(stub_native));
    if (!node) return;
    node->class_internal = stub_strdup(class_internal);
    node->method_name = stub_strdup(method_name);
    node->descriptor = stub_strdup(descriptor);
    node->shim_name = stub_strdup(shim_name);
    node->shim_sig = stub_strdup(shim_sig);
    node->kind = kind;
    if (!node->class_internal || !node->method_name || !node->descriptor || !node->shim_name ||
        !node->shim_sig) {
        free(node->class_internal);
        free(node->method_name);
        free(node->descriptor);
        free(node->shim_name);
        free(node->shim_sig);
        free(node);
        return;
    }
    node->next = plan->natives;
    plan->natives = node;
}

static int build_class_bytes(ClassBuild *build, stub_plan *plan, uint8_t **out, size_t *out_size,
                             char *err, size_t err_len) {
    StubCp cp;
    cp_init(&cp);
    CBuf body = {0};
    int ok = 0;

    uint16_t this_idx = cp_class(&cp, build->internal);
    uint16_t super_idx = cp_class(&cp, build->super_internal ? build->super_internal : "java/lang/Object");
    if (!this_idx || !super_idx) {
        stub_err(err, err_len, "constant pool overflow");
        goto done;
    }
    if (build->interface_count > 65535u) {
        stub_err(err, err_len, "trop d'interfaces pour %s", build->internal);
        goto done;
    }
    uint16_t iface_indices[16];
    uint16_t *iface_alloc = NULL;
    uint16_t *iface_write = iface_indices;
    if (build->interface_count > sizeof(iface_indices) / sizeof(iface_indices[0])) {
        iface_alloc = (uint16_t *)calloc(build->interface_count, sizeof(uint16_t));
        if (!iface_alloc) goto done;
        iface_write = iface_alloc;
    }
    for (size_t i = 0; i < build->interface_count; i++) {
        iface_write[i] = cp_class(&cp, build->interfaces[i]);
        if (!iface_write[i]) {
            free(iface_alloc);
            goto done;
        }
    }

    /* Class header: access flags, this class, superclass, interfaces. */
    uint16_t class_flags = build->is_interface ? 0x0601 : 0x0021;
    int header_ok = cb_u2(&body, class_flags) && cb_u2(&body, this_idx) && cb_u2(&body, super_idx) &&
                    cb_u2(&body, (uint32_t)build->interface_count);
    for (size_t i = 0; header_ok && i < build->interface_count; i++) {
        header_ok = cb_u2(&body, iface_write[i]);
    }
    free(iface_alloc);
    if (!header_ok) goto done;

    /* Fields */
    if (build->is_interface) {
        if (!cb_u2(&body, 0)) goto done;
    } else {
        if (build->field_count > 65535u || !cb_u2(&body, (uint32_t)build->field_count)) goto done;
        for (size_t i = 0; i < build->field_count; i++) {
            MemberField *f = &build->fields[i];
            uint16_t name_i = cp_utf8(&cp, f->name);
            uint16_t desc_i = cp_utf8(&cp, f->type);
            uint16_t flags = (uint16_t)(0x0001 | (f->is_static ? 0x0008 : 0));
            if (!name_i || !desc_i || !cb_u2(&body, flags) || !cb_u2(&body, name_i) ||
                !cb_u2(&body, desc_i) || !cb_u2(&body, 0)) {
                goto done;
            }
        }
    }

    /* Count generated methods first for the methods_count field. */
    size_t ctor_count = 0, static_field_count = 0;
    for (size_t i = 0; i < build->method_count; i++) {
        if (suffix_is_void_constructor(build->methods[i].name, build->methods[i].sig)) ctor_count++;
    }
    if (!build->is_interface) {
        for (size_t i = 0; i < build->field_count; i++) {
            if (build->fields[i].is_static) static_field_count++;
        }
    }
    uint32_t total_methods = (uint32_t)build->method_count;
    if (!build->is_interface) {
        total_methods += (uint32_t)ctor_count; /* synthetic static native ctor bridges */
        total_methods += (uint32_t)static_field_count; /* synthetic static native sget bridges */
        if (static_field_count) total_methods++; /* <clinit> */
    }
    if (total_methods > 65535u || !cb_u2(&body, total_methods)) goto done;

    uint16_t object_init_ref = cp_member_ref(&cp, 10, "java/lang/Object", "<init>", "()V");

    /* Regular methods */
    for (size_t i = 0; i < build->method_count; i++) {
        MemberMethod *m = &build->methods[i];
        if (suffix_is_void_constructor(m->name, m->sig)) continue;
        uint16_t name_i = cp_utf8(&cp, m->name);
        uint16_t desc_i = cp_utf8(&cp, m->sig);
        uint16_t flags = build->is_interface ? 0x0401
            : (uint16_t)(0x0101 | (m->is_static ? 0x0008 : 0) |
                         ((build->freeze_methods && !m->is_static) ? 0x0010 : 0));
        if (!name_i || !desc_i || !cb_u2(&body, flags) || !cb_u2(&body, name_i) || !cb_u2(&body, desc_i) ||
            !cb_u2(&body, 0)) {
            goto done;
        }
        if (!build->is_interface) {
            add_native_record(plan, build->internal, m->name, m->sig, m->name, m->sig, STUB_NATIVE_NORMAL);
        }
    }

    /* Constructors */
    size_t ctor_index = 0;
    for (size_t i = 0; i < build->method_count; i++) {
        MemberMethod *m = &build->methods[i];
        if (!suffix_is_void_constructor(m->name, m->sig) || build->is_interface) continue;
        const char *params_start = strchr(m->sig, '(');
        const char *close = strchr(m->sig, ')');
        if (!params_start || !close) continue;
        params_start++;
        char synth_name[64];
        snprintf(synth_name, sizeof(synth_name), "$tj$init$%zu", ctor_index);
        size_t bridge_len = strlen(m->sig) + strlen(build->descriptor) + 8;
        char *bridge_desc = (char *)malloc(bridge_len);
        if (!bridge_desc) goto done;
        snprintf(bridge_desc, bridge_len, "(L%s;%.*s)V", build->internal,
                 (int)(close - params_start), params_start);
        uint16_t bridge_ref = cp_member_ref(&cp, 10, build->internal, synth_name, bridge_desc);
        if (!bridge_ref || !object_init_ref) {
            free(bridge_desc);
            goto done;
        }
        CodeBlob blob;
        memset(&blob, 0, sizeof(blob));
        int emit_ok = cb_u1(&blob.code, 0x2a) && cb_u1(&blob.code, 0xb7) && cb_u2(&blob.code, object_init_ref) &&
                      cb_u1(&blob.code, 0x2a);
        int local = 1;
        const char *p = params_start;
        while (p < close && emit_ok) {
            const char *start = p;
            while (*p == '[') p++;
            if (*p == 'L') {
                while (p < close && *p != ';') p++;
                if (p < close) p++;
            } else if (p < close) {
                p++;
            }
            int kind = local_kind(*start);
            emit_ok = cb_u1(&blob.code, load_opcode(kind)) && cb_u1(&blob.code, (uint32_t)local);
            local += (kind == 1 || kind == 3) ? 2 : 1;
        }
        emit_ok = emit_ok && cb_u1(&blob.code, 0xb8) && cb_u2(&blob.code, bridge_ref) &&
                  cb_u1(&blob.code, 0xb1);
        if (emit_ok) {
            blob.max_stack = (uint16_t)(1 + (local - 1));
            blob.max_locals = (uint16_t)local;
            uint16_t name_i = cp_utf8(&cp, "<init>");
            uint16_t desc_i = cp_utf8(&cp, m->sig);
            emit_ok = name_i && desc_i && cb_u2(&body, 0x0001) && cb_u2(&body, name_i) &&
                      cb_u2(&body, desc_i) && cb_u2(&body, 1) && write_code_attr(&cp, &body, &blob);
        }
        cb_free(&blob.code);
        if (emit_ok) {
            add_native_record(plan, build->internal, synth_name, bridge_desc, "<init>", m->sig,
                              STUB_NATIVE_CTOR);
            /* Emit the synthetic static native bridge method. */
            uint16_t sname_i = cp_utf8(&cp, synth_name);
            uint16_t sdesc_i = cp_utf8(&cp, bridge_desc);
            emit_ok = sname_i && sdesc_i && cb_u2(&body, 0x0109) && cb_u2(&body, sname_i) &&
                      cb_u2(&body, sdesc_i) && cb_u2(&body, 0);
        }
        free(bridge_desc);
        if (!emit_ok) goto done;
        ctor_index++;
    }

    /* Static field getter bridges and <clinit>. */
    if (!build->is_interface && static_field_count) {
        size_t field_index = 0;
        size_t *static_indices = (size_t *)calloc(build->field_count, sizeof(size_t));
        uint16_t *sget_refs = (uint16_t *)calloc(build->field_count, sizeof(uint16_t));
        if (!static_indices || !sget_refs) {
            free(static_indices);
            free(sget_refs);
            goto done;
        }
        for (size_t i = 0; i < build->field_count; i++) {
            MemberField *f = &build->fields[i];
            if (!f->is_static) continue;
            char synth_name[64];
            snprintf(synth_name, sizeof(synth_name), "$tj$sget$%zu", field_index);
            size_t rlen = strlen(f->type) + 3;
            char *ret_desc = (char *)malloc(rlen);
            if (!ret_desc) {
                free(static_indices);
                free(sget_refs);
                goto done;
            }
            snprintf(ret_desc, rlen, "()%s", f->type);
            uint16_t ref = cp_member_ref(&cp, 10, build->internal, synth_name, ret_desc);
            uint16_t sname_i = cp_utf8(&cp, synth_name);
            uint16_t sdesc_i = cp_utf8(&cp, ret_desc);
            int emit_ok = ref && sname_i && sdesc_i && cb_u2(&body, 0x0109) && cb_u2(&body, sname_i) &&
                          cb_u2(&body, sdesc_i) && cb_u2(&body, 0);
            if (emit_ok) {
                char shim_sig[512];
                snprintf(shim_sig, sizeof(shim_sig), "%s:%s", f->name, f->type);
                add_native_record(plan, build->internal, synth_name, ret_desc, "<sget>", shim_sig,
                                  STUB_NATIVE_SGET);
                static_indices[field_index] = i;
                sget_refs[field_index] = ref;
            }
            free(ret_desc);
            if (!emit_ok) {
                free(static_indices);
                free(sget_refs);
                goto done;
            }
            field_index++;
        }
        CodeBlob blob;
        memset(&blob, 0, sizeof(blob));
        int emit_ok = 1;
        for (size_t k = 0; k < static_field_count && emit_ok; k++) {
            MemberField *f = &build->fields[static_indices[k]];
            uint16_t fref = cp_member_ref(&cp, 9, build->internal, f->name, f->type);
            emit_ok = fref && cb_u1(&blob.code, 0xb8) && cb_u2(&blob.code, sget_refs[k]) &&
                      cb_u1(&blob.code, 0xb3) && cb_u2(&blob.code, fref);
        }
        emit_ok = emit_ok && cb_u1(&blob.code, 0xb1);
        if (emit_ok) {
            blob.max_stack = 2;
            blob.max_locals = 0;
            uint16_t name_i = cp_utf8(&cp, "<clinit>");
            uint16_t desc_i = cp_utf8(&cp, "()V");
            emit_ok = name_i && desc_i && cb_u2(&body, 0x0008) && cb_u2(&body, name_i) &&
                      cb_u2(&body, desc_i) && cb_u2(&body, 1) && write_code_attr(&cp, &body, &blob);
        }
        cb_free(&blob.code);
        free(static_indices);
        free(sget_refs);
        if (!emit_ok) goto done;
    }

    if (!cb_u2(&body, 0)) goto done; /* class attributes */

    if (cp.oom || body.oom) {
        stub_err(err, err_len, "mémoire insuffisante pour la classe stub %s", build->internal);
        goto done;
    }

    CBuf cp_bytes = {0};
    CBuf cls = {0};
    if (!cp_write(&cp, &cp_bytes)) {
        cb_free(&cp_bytes);
        stub_err(err, err_len, "pool de constantes invalide pour %s", build->internal);
        goto done;
    }
    if (!cb_u4(&cls, 0xCAFEBABEu) || !cb_u2(&cls, 0) || !cb_u2(&cls, 49u) || !cb_put(&cls, cp_bytes.data, cp_bytes.len) ||
        !cb_put(&cls, body.data, body.len) || cls.oom) {
        cb_free(&cp_bytes);
        cb_free(&cls);
        stub_err(err, err_len, "mémoire insuffisante");
        goto done;
    }
    cb_free(&cp_bytes);
    *out = cls.data;
    *out_size = cls.len;
    ok = 1;

done:
    cp_free(&cp);
    cb_free(&body);
    return ok;
}

/* ------------------------------------------------------------------------- */
/* Plan construction                                                         */
/* ------------------------------------------------------------------------- */

static ClassBuild *find_build(ClassBuild *builds, size_t count, const char *descriptor) {
    for (size_t i = 0; i < count; i++) {
        if (strcmp(builds[i].descriptor, descriptor) == 0) return &builds[i];
    }
    return NULL;
}

/* Platform model types that need a real superclass for array stores and
 * checkcasts inside the JVM (the host originally provided this hierarchy). */
static const char *host_superclass_internal(const char *desc) {
#define HOST_MODEL_NS "eu/kanade/tachi" "yomi/animesource/model/"
    static const char *const filter_supers[] = {
        HOST_MODEL_NS "AnimeFilter$Header",
        HOST_MODEL_NS "AnimeFilter$Separator",
        HOST_MODEL_NS "AnimeFilter$Select",
        HOST_MODEL_NS "AnimeFilter$Text",
        HOST_MODEL_NS "AnimeFilter$CheckBox",
        HOST_MODEL_NS "AnimeFilter$Group",
        HOST_MODEL_NS "AnimeFilter$Sort",
    };
    if (!desc) return NULL;
    if (strcmp(desc, "Lorg/jsoup/select/Elements;") == 0) return "java/util/ArrayList";
    /* Real Android AnimeFilterList extends ArrayList<AnimeFilter>; keep the same
     * host ABI so inherited java.util.ArrayList methods see elementData/size. */
    if (strcmp(desc, "Leu/kanade/tachi" "yomi/animesource/model/AnimeFilterList;") == 0)
        return "java/util/ArrayList";
    for (size_t i = 0; i < sizeof(filter_supers) / sizeof(filter_supers[0]); i++) {
        char buf[256];
        snprintf(buf, sizeof(buf), "L%s;", filter_supers[i]);
        if (strcmp(desc, buf) == 0) return HOST_MODEL_NS "AnimeFilter";
    }
    return NULL;
#undef HOST_MODEL_NS
}

static int host_apply_interfaces(ClassBuild *b) {
    if (!b || !b->descriptor) return 1;
    const char *desc = b->descriptor;
    if (strcmp(desc, "Lokhttp3/Response;") == 0 || strcmp(desc, "Lokhttp3/ResponseBody;") == 0) {
        if (!class_build_add_interface(b, "java/io/Closeable")) return 0;
        if (!class_build_add_method(b, "close", "()V", 0)) return 0;
    }
    /* AnimeFilterList behaves as a Kotlin list (extends ArrayList on the host ABI):
     * extensions iterate it through java.lang.Iterable.iterator(). */
    if (strcmp(desc, "Leu/kanade/tachi" "yomi/animesource/model/AnimeFilterList;") == 0) {
        if (!class_build_add_interface(b, "java/lang/Iterable")) return 0;
        if (!class_build_add_method(b, "iterator", "()Ljava/util/Iterator;", 0)) return 0;
    }
    return 1;
}

int native_stubs_build(dv_dex **dexes, int dex_count,
                       int (*class_exists)(void *ctx, const char *internal_name), void *ctx,
                       stub_plan **out, char *err, size_t err_len) {
    if (!out) return DV_ERR_INVALID_ARGUMENT;
    *out = NULL;
    if (err && err_len) err[0] = 0;
    stub_plan *plan = (stub_plan *)calloc(1, sizeof(stub_plan));
    if (!plan) return DV_ERR_OUT_OF_MEMORY;

    StrSet declared = {0};
    StrSet interface_descs = {0};
    StrSet dex_impl_interfaces = {0};
    StrSet dex_superclasses = {0};
    StrSet type_refs = {0};
    ClassBuild *builds = NULL;
    size_t build_count = 0, build_cap = 0;
    DexScan *scans = (DexScan *)calloc((size_t)(dex_count > 0 ? dex_count : 1), sizeof(DexScan));
    int status = DV_OK;
    if (!scans) {
        stub_err(err, err_len, "mémoire insuffisante");
        status = DV_ERR_OUT_OF_MEMORY;
        goto done;
    }

    /* Declared classes and interface markers. */
    for (int d = 0; d < dex_count; d++) {
        dv_dex *dex = dexes[d];
        if (!dex) continue;
        for (uint32_t c = 0; c < dex->class_defs_size; c++) {
            const char *desc = dex_class_descriptor_at(dex, (int)c);
            if (!desc) continue;
            if (!strset_add(&declared, desc)) {
                status = DV_ERR_OUT_OF_MEMORY;
                goto done;
            }
            int icount = dex_class_interface_count(dex, (int)c);
            for (int i = 0; i < icount; i++) {
                const char *iface = dex_class_interface_desc(dex, (int)c, i);
                if (iface && (!strset_add(&interface_descs, iface) ||
                              !strset_add(&dex_impl_interfaces, iface))) {
                    status = DV_ERR_OUT_OF_MEMORY;
                    goto done;
                }
            }
        }
    }
    /* External superclasses of DEX classes keep normal virtual dispatch so
     * overrides in translated subclasses keep working. */
    for (int d = 0; d < dex_count; d++) {
        dv_dex *dex = dexes[d];
        if (!dex) continue;
        for (uint32_t c = 0; c < dex->class_defs_size; c++) {
            const char *sup = dex_class_super_desc(dex, (int)c);
            if (sup && sup[0] && !strset_contains(&declared, sup) &&
                !strset_add(&dex_superclasses, sup)) {
                status = DV_ERR_OUT_OF_MEMORY;
                goto done;
            }
        }
    }
    plan->defined_count = declared.count;
    if (declared.count) {
        plan->defined_descriptors = (char **)calloc(declared.count, sizeof(char *));
        if (!plan->defined_descriptors) {
            status = DV_ERR_OUT_OF_MEMORY;
            goto done;
        }
        for (size_t i = 0; i < declared.count; i++) {
            plan->defined_descriptors[i] = stub_strdup(declared.items[i]);
            if (!plan->defined_descriptors[i]) {
                status = DV_ERR_OUT_OF_MEMORY;
                goto done;
            }
        }
    }

    /* Scan bytecode for static/instance fields and invoke-interface targets. */
    for (int d = 0; d < dex_count; d++) {
        if (dexes[d]) scan_dex_code(dexes[d], &scans[d]);
    }

    /* Collect every class type referenced by the DEX images. */
    for (int d = 0; d < dex_count; d++) {
        dv_dex *dex = dexes[d];
        if (!dex) continue;
        for (uint32_t i = 0; i < dex->type_ids_size; i++) {
            const char *desc = dex_type_desc(dex, i);
            if (!desc) continue;
            while (desc[0] == '[') desc++;
            if (desc[0] == 'L' && !strset_add(&type_refs, desc)) {
                status = DV_ERR_OUT_OF_MEMORY;
                goto done;
            }
        }
    }

    /* Invoke-interface targets are interfaces even when no DEX class implements them. */
    for (int d = 0; d < dex_count; d++) {
        dv_dex *dex = dexes[d];
        if (!dex || !scans[d].method_interface) continue;
        for (uint32_t m = 0; m < dex->method_ids_size; m++) {
            if (!scans[d].method_interface[m]) continue;
            const char *cdesc = dex_method_class_desc(dex, m);
            if (cdesc && !strset_add(&interface_descs, cdesc)) {
                status = DV_ERR_OUT_OF_MEMORY;
                goto done;
            }
        }
    }

    /* Create stub builds for external classes not supplied by the runtime. */
    for (size_t t = 0; t < type_refs.count; t++) {
        const char *desc = type_refs.items[t];
        if (strset_contains(&declared, desc)) continue;
        char *internal = internal_from_descriptor(desc);
        if (!internal) continue;
        int exists = class_exists ? class_exists(ctx, internal) : 0;
        free(internal);
        if (exists) continue;
        if (find_build(builds, build_count, desc)) continue;
        if (build_count == build_cap) {
            size_t cap = build_cap ? build_cap * 2 : 16;
            ClassBuild *grown = (ClassBuild *)realloc(builds, cap * sizeof(ClassBuild));
            if (!grown) {
                status = DV_ERR_OUT_OF_MEMORY;
                goto done;
            }
            memset(grown + build_cap, 0, (cap - build_cap) * sizeof(ClassBuild));
            builds = grown;
            build_cap = cap;
        }
        ClassBuild *b = &builds[build_count];
        memset(b, 0, sizeof(*b));
        b->descriptor = stub_strdup(desc);
        b->internal = internal_from_descriptor(desc);
        /* Interfaces actually implemented by DEX classes must stay JVM
         * interfaces for their itables. Platform interfaces only reached on
         * shim objects are emitted as concrete native classes so bjvm's
         * invokeinterface fallback can dispatch them through the host. */
        b->is_interface = (strset_contains(&interface_descs, desc) &&
                           strset_contains(&dex_impl_interfaces, desc)) ? 1 : 0;
        /* Methods of standalone host stubs are final: bjvm can invoke them
         * directly without relying on a vtable layout shared with unrelated
         * host classes (e.g. Application methods called through Context). */
        b->freeze_methods = (!b->is_interface && !strset_contains(&dex_superclasses, desc)) ? 1 : 0;
        const char *host_super = host_superclass_internal(desc);
        if (host_super) b->super_internal = stub_strdup(host_super);
        if (!b->descriptor || !b->internal || (host_super && !b->super_internal)) {
            status = DV_ERR_OUT_OF_MEMORY;
            goto done;
        }
        build_count++;
    }

    /* Members referenced by method_ids. */
    for (int d = 0; d < dex_count; d++) {
        dv_dex *dex = dexes[d];
        if (!dex) continue;
        for (uint32_t m = 0; m < dex->method_ids_size; m++) {
            const char *cdesc = dex_method_class_desc(dex, m);
            const char *name = dex_method_name(dex, m);
            const char *sig = dex_method_signature(dex, m);
            if (!cdesc || !name || !sig) continue;
            ClassBuild *b = find_build(builds, build_count, cdesc);
            if (!b) continue;
            int is_static = 0;
            for (int sd = 0; sd < dex_count; sd++) {
                if (dexes[sd] && scans[sd].method_static && m < dexes[sd]->method_ids_size &&
                    scans[sd].method_static[m]) {
                    is_static = 1;
                    break;
                }
            }
            if (!class_build_add_method(b, name, sig, is_static)) {
                status = DV_ERR_OUT_OF_MEMORY;
                goto done;
            }
        }
    }

    /* Members referenced by field_ids. */
    for (int d = 0; d < dex_count; d++) {
        dv_dex *dex = dexes[d];
        if (!dex) continue;
        for (uint32_t f = 0; f < dex->field_ids_size; f++) {
            const char *cdesc = dex_field_class_desc(dex, f);
            const char *name = dex_field_name(dex, f);
            const char *type = dex_field_type_desc(dex, f);
            if (!cdesc || !name || !type) continue;
            ClassBuild *b = find_build(builds, build_count, cdesc);
            if (!b || b->is_interface) continue;
            int is_static = 0;
            if (scans[d].field_static && scans[d].field_static[f]) is_static = 1;
            else if (!(scans[d].field_instance && scans[d].field_instance[f])) is_static = 0;
            if (!class_build_add_field(b, name, type, is_static)) {
                status = DV_ERR_OUT_OF_MEMORY;
                goto done;
            }
        }
    }

    for (size_t i = 0; i < build_count; i++) {
        if (!host_apply_interfaces(&builds[i])) {
            status = DV_ERR_OUT_OF_MEMORY;
            goto done;
        }
    }

    /* Native methods declared by DEX classes need host handlers registered before
     * the translated class is loaded. */
    for (int d = 0; d < dex_count; d++) {
        dv_dex *dex = dexes[d];
        if (!dex) continue;
        for (uint32_t c = 0; c < dex->class_defs_size; c++) {
            const char *cdesc = dex_class_descriptor_at(dex, (int)c);
            if (!cdesc) continue;
            char *internal = internal_from_descriptor(cdesc);
            dv_class_data *cd = dex_get_class_data(dex, (int)c);
            if (!internal || !cd) {
                free(internal);
                continue;
            }
            for (int list = 0; list < 2; list++) {
                dv_encoded_method *methods = list == 0 ? cd->direct_methods : cd->virtual_methods;
                uint32_t count = list == 0 ? cd->direct_count : cd->virtual_count;
                for (uint32_t i = 0; i < count; i++) {
                    if (!(methods[i].access_flags & DV_ACC_NATIVE)) continue;
                    const char *name = dex_method_name(dex, methods[i].method_idx);
                    const char *sig = dex_method_signature(dex, methods[i].method_idx);
                    if (!name || !sig) continue;
                    add_native_record(plan, internal, name, sig, name, sig, STUB_NATIVE_NORMAL);
                }
            }
            free(internal);
        }
    }

    /* Generate class bytes. */
    if (build_count) {
        plan->classes = (stub_class *)calloc(build_count, sizeof(stub_class));
        if (!plan->classes) {
            status = DV_ERR_OUT_OF_MEMORY;
            goto done;
        }
    }
    for (size_t i = 0; i < build_count; i++) {
        ClassBuild *b = &builds[i];
        uint8_t *bytes = NULL;
        size_t size = 0;
        if (!build_class_bytes(b, plan, &bytes, &size, err, err_len)) {
            status = DV_ERR_OUT_OF_MEMORY;
            goto done;
        }
        plan->classes[plan->class_count].descriptor = b->descriptor;
        b->descriptor = NULL;
        plan->classes[plan->class_count].internal_name = b->internal;
        b->internal = NULL;
        plan->classes[plan->class_count].is_interface = b->is_interface;
        plan->classes[plan->class_count].bytes = bytes;
        plan->classes[plan->class_count].size = size;
        plan->class_count++;
    }

    /* Define superclasses before subclasses (host model hierarchy). */
    for (size_t i = 1; i < plan->class_count; i++) {
        stub_class cur = plan->classes[i];
        size_t j = i;
        while (j > 0) {
            size_t prev_len = strlen(plan->classes[j - 1].descriptor);
            size_t cur_len = strlen(cur.descriptor);
            int prev_nested = strchr(plan->classes[j - 1].descriptor, '$') ? 1 : 0;
            int cur_nested = strchr(cur.descriptor, '$') ? 1 : 0;
            if (prev_nested < cur_nested || (prev_nested == cur_nested && prev_len <= cur_len)) break;
            plan->classes[j] = plan->classes[j - 1];
            j--;
        }
        plan->classes[j] = cur;
    }

    *out = plan;
    plan = NULL;
    status = DV_OK;

done:
    if (plan) stub_plan_free(plan);
    for (size_t i = 0; i < build_count; i++) class_build_free(&builds[i]);
    free(builds);
    for (int d = 0; d < dex_count; d++) {
        free(scans[d].field_static);
        free(scans[d].field_instance);
        free(scans[d].method_interface);
        free(scans[d].method_static);
    }
    free(scans);
    strset_free(&declared);
    strset_free(&interface_descs);
    strset_free(&dex_impl_interfaces);
    strset_free(&dex_superclasses);
    strset_free(&type_refs);
    return status;
}

void stub_plan_free(stub_plan *plan) {
    if (!plan) return;
    for (size_t i = 0; i < plan->class_count; i++) {
        free(plan->classes[i].descriptor);
        free(plan->classes[i].internal_name);
        free(plan->classes[i].bytes);
    }
    free(plan->classes);
    stub_native *n = plan->natives;
    while (n) {
        stub_native *next = n->next;
        free(n->class_internal);
        free(n->method_name);
        free(n->descriptor);
        free(n->shim_name);
        free(n->shim_sig);
        free(n);
        n = next;
    }
    for (size_t i = 0; i < plan->defined_count; i++) free(plan->defined_descriptors[i]);
    free(plan->defined_descriptors);
    free(plan);
}

int native_stub_make_host_proxy(const char *descriptor, const char *interface_desc,
                                const char *const *method_names, const char *const *method_sigs,
                                size_t method_count, uint8_t **out_bytes, size_t *out_size,
                                stub_native **out_natives) {
    if (!descriptor || !interface_desc || !out_bytes || !out_size || !out_natives) return DV_ERR_INVALID_ARGUMENT;
    *out_bytes = NULL;
    *out_size = 0;
    *out_natives = NULL;
    char *internal = internal_from_descriptor(descriptor);
    char *iface_internal = internal_from_descriptor(interface_desc);
    if (!internal || !iface_internal) {
        free(internal);
        free(iface_internal);
        return DV_ERR_INVALID_ARGUMENT;
    }
    ClassBuild build;
    memset(&build, 0, sizeof(build));
    build.descriptor = stub_strdup(descriptor);
    build.internal = internal;
    int ok = build.descriptor && class_build_add_interface(&build, iface_internal);
    free(iface_internal);
    if (!ok) {
        class_build_free(&build);
        return DV_ERR_OUT_OF_MEMORY;
    }
    for (size_t i = 0; i < method_count && ok; i++) {
        if (!method_names[i] || !method_sigs[i] ||
            !class_build_add_method(&build, method_names[i], method_sigs[i], 0)) {
            ok = 0;
        }
    }
    stub_plan scratch;
    memset(&scratch, 0, sizeof(scratch));
    char err[256] = {0};
    int rc = DV_ERR_OUT_OF_MEMORY;
    if (ok && build_class_bytes(&build, &scratch, out_bytes, out_size, err, sizeof(err))) {
        *out_natives = scratch.natives;
        scratch.natives = NULL;
        rc = DV_OK;
    }
    stub_native *n = scratch.natives;
    while (n) {
        stub_native *next = n->next;
        free(n->class_internal);
        free(n->method_name);
        free(n->descriptor);
        free(n->shim_name);
        free(n->shim_sig);
        free(n);
        n = next;
    }
    class_build_free(&build);
    return rc;
}

int native_stub_make_empty(const char *descriptor, uint8_t **out_bytes, size_t *out_size) {
    if (!descriptor || !out_bytes || !out_size) return DV_ERR_INVALID_ARGUMENT;
    *out_bytes = NULL;
    *out_size = 0;
    char *internal = internal_from_descriptor(descriptor);
    if (!internal) return DV_ERR_INVALID_ARGUMENT;
    ClassBuild build;
    memset(&build, 0, sizeof(build));
    build.descriptor = stub_strdup(descriptor);
    build.internal = internal;
    build.is_interface = 0;
    stub_plan scratch;
    memset(&scratch, 0, sizeof(scratch));
    char err[256] = {0};
    int rc = DV_ERR_OUT_OF_MEMORY;
    if (build.descriptor && build_class_bytes(&build, &scratch, out_bytes, out_size, err, sizeof(err))) {
        rc = DV_OK;
    }
    /* Empty stubs never register handlers. */
    stub_native *n = scratch.natives;
    while (n) {
        stub_native *next = n->next;
        free(n->class_internal);
        free(n->method_name);
        free(n->descriptor);
        free(n->shim_name);
        free(n->shim_sig);
        free(n);
        n = next;
    }
    class_build_free(&build);
    return rc;
}
