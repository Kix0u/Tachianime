#include "DexParser.h"

/* ------------------------------------------------------------------------- */
/* Bit helpers                                                               */
/* ------------------------------------------------------------------------- */

static uint16_t ir_u2(const uint8_t *p) {
    return (uint16_t)((uint16_t)p[0] | ((uint16_t)p[1] << 8));
}

static uint32_t ir_u4(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) |
           ((uint32_t)p[3] << 24);
}

static int32_t sext4(uint32_t v) { v &= 0xf; return (v & 8) ? (int32_t)(v | 0xfffffff0u) : (int32_t)v; }
static int32_t sext8(uint32_t v) { v &= 0xff; return (v & 0x80) ? (int32_t)(v | 0xffffff00u) : (int32_t)v; }
static int32_t sext16(uint32_t v) { v &= 0xffff; return (v & 0x8000) ? (int32_t)(v | 0xffff0000u) : (int32_t)v; }

static float bits_float(uint32_t b) { float v; memcpy(&v, &b, 4); return v; }
static uint32_t float_bits(float v) { uint32_t b; memcpy(&b, &v, 4); return b; }
static double bits_double(uint64_t b) { double v; memcpy(&v, &b, 8); return v; }
static uint64_t double_bits(double v) { uint64_t b; memcpy(&b, &v, 8); return b; }

static uint32_t value_bits32(const dv_value *v) {
    switch (v->kind) {
        case DV_KIND_FLOAT: return float_bits(v->f);
        case DV_KIND_OBJECT: return v->ref;
        case DV_KIND_LONG: return (uint32_t)(uint64_t)v->j;
        case DV_KIND_DOUBLE: return (uint32_t)double_bits(v->d);
        default: return (uint32_t)v->i;
    }
}

static void value_bits64(const dv_value *v, uint32_t *lo, uint32_t *hi) {
    uint64_t bits = 0;
    if (v->kind == DV_KIND_LONG) {
        bits = (uint64_t)v->j;
    } else if (v->kind == DV_KIND_DOUBLE) {
        bits = double_bits(v->d);
    } else {
        bits = (uint64_t)value_bits32(v);
    }
    *lo = (uint32_t)bits;
    *hi = (uint32_t)(bits >> 32);
}

static int32_t shr_int(int32_t a, uint32_t shift) {
    uint32_t s = shift & 31;
    if (s == 0) return a;
    uint32_t ua = (uint32_t)a;
    uint32_t result = (a < 0) ? ~(~ua >> s) : (ua >> s);
    return (int32_t)result;
}

static int64_t shr_long(int64_t a, uint32_t shift) {
    uint32_t s = shift & 63;
    if (s == 0) return a;
    uint64_t ua = (uint64_t)a;
    uint64_t result = (a < 0) ? ~(~ua >> s) : (ua >> s);
    return (int64_t)result;
}

static int32_t java_f2i(float f) {
    if (isnan(f)) return 0;
    if (f >= 2147483647.0f) return INT32_MAX;
    if (f <= -2147483648.0f) return INT32_MIN;
    return (int32_t)f;
}

static int64_t java_f2l(float f) {
    if (isnan(f)) return 0;
    if (f >= 9223372036854775808.0f) return INT64_MAX;
    if (f <= -9223372036854775808.0f) return INT64_MIN;
    return (int64_t)f;
}

static int32_t java_d2i(double d) {
    if (isnan(d)) return 0;
    if (d >= 2147483647.0) return INT32_MAX;
    if (d <= -2147483648.0) return INT32_MIN;
    return (int32_t)d;
}

static int64_t java_d2l(double d) {
    if (isnan(d)) return 0;
    if (d >= 9223372036854775808.0) return INT64_MAX;
    if (d <= -9223372036854775808.0) return INT64_MIN;
    return (int64_t)d;
}

/* ------------------------------------------------------------------------- */
/* Frame                                                                     */
/* ------------------------------------------------------------------------- */

typedef struct {
    dv_vm *vm;
    dv_dex *dex;
    const char *declaring_class;
    uint32_t method_idx;
    uint32_t method_flags;
    uint32_t *regs;
    uint16_t registers_size;
    uint16_t ins_size;
    const uint8_t *insns;
    uint32_t insns_size;
    const uint8_t *tries;
    uint32_t tries_size;
    const uint8_t *handlers_base;
    const uint8_t *data_end;
    uint32_t pc;
    uint32_t result_lo;
    uint32_t result_hi;
    int result_present;
    int result_wide;
    uint32_t caught_ref;
} iframe;

static uint16_t insn_at(const iframe *f, uint32_t pc) {
    if (pc >= f->insns_size) return 0;
    return ir_u2(f->insns + (size_t)pc * 2);
}

static uint32_t reg_get(const iframe *f, uint32_t index) {
    if (index >= f->registers_size || !f->regs) return 0;
    return f->regs[index];
}

static void reg_set(iframe *f, uint32_t index, uint32_t value) {
    if (index < f->registers_size && f->regs) f->regs[index] = value;
}

static uint64_t reg_get_wide(const iframe *f, uint32_t index) {
    uint64_t low = reg_get(f, index);
    uint64_t high = reg_get(f, index + 1);
    return (high << 32) | low;
}

static void reg_set_wide(iframe *f, uint32_t index, uint64_t value) {
    reg_set(f, index, (uint32_t)value);
    reg_set(f, index + 1, (uint32_t)(value >> 32));
}

static float reg_get_float(const iframe *f, uint32_t index) {
    return bits_float(reg_get(f, index));
}

static void reg_set_float(iframe *f, uint32_t index, float value) {
    reg_set(f, index, float_bits(value));
}

static double reg_get_double(const iframe *f, uint32_t index) {
    return bits_double(reg_get_wide(f, index));
}

static void reg_set_double(iframe *f, uint32_t index, double value) {
    reg_set_wide(f, index, double_bits(value));
}

static void set_result_value(iframe *f, const dv_value *v) {
    if (!v || v->kind == DV_KIND_VOID) {
        f->result_present = 0;
        f->result_wide = 0;
        f->result_lo = 0;
        f->result_hi = 0;
        return;
    }
    f->result_present = 1;
    if (v->kind == DV_KIND_LONG || v->kind == DV_KIND_DOUBLE) {
        f->result_wide = 1;
        value_bits64(v, &f->result_lo, &f->result_hi);
    } else {
        f->result_wide = 0;
        f->result_lo = value_bits32(v);
        f->result_hi = 0;
    }
}

/* ------------------------------------------------------------------------- */
/* Exception handling                                                        */
/* ------------------------------------------------------------------------- */

typedef struct {
    const uint8_t *data;
    size_t size;
    size_t pos;
} interp_cursor;

static int ic_uleb(interp_cursor *c, uint32_t *out) {
    uint32_t result = 0;
    int shift = 0;
    for (int i = 0; i < 5; i++) {
        if (c->pos >= c->size) return 0;
        uint8_t b = c->data[c->pos++];
        if (i == 4 && (b & 0xF0) != 0) return 0;
        result |= (uint32_t)(b & 0x7f) << shift;
        if ((b & 0x80) == 0) {
            *out = result;
            return 1;
        }
        shift += 7;
    }
    return 0;
}

static int ic_sleb(interp_cursor *c, int32_t *out) {
    uint32_t result = 0;
    int shift = 0;
    uint8_t b = 0;
    for (int i = 0; i < 5; i++) {
        if (c->pos >= c->size) return 0;
        b = c->data[c->pos++];
        if (i == 4) {
            if ((b & 0x80) != 0) return 0;
            uint8_t upper = (uint8_t)(b & 0x70);
            int negative = (b & 0x08) != 0;
            if ((negative && upper != 0x70) || (!negative && upper != 0)) return 0;
        }
        result |= (uint32_t)(b & 0x7f) << shift;
        shift += 7;
        if ((b & 0x80) == 0) {
            if (shift < 32 && (b & 0x40)) result |= (~0u) << shift;
            *out = (int32_t)result;
            return 1;
        }
    }
    return 0;
}

/* Looks for a try/catch handler covering the current pc. On success the frame pc
 * is updated to the handler and the pending exception becomes the caught ref. */
static int frame_handle_exception(iframe *f) {
    dv_vm *vm = f->vm;
    if (!vm->has_exception) return 0;
    if (!f->tries || f->tries_size == 0 || !f->handlers_base) return 0;
    const char *thrown = dv_ref_class(vm, vm->exception_ref);
    if (!thrown) thrown = "Ljava/lang/RuntimeException;";

    for (uint32_t i = 0; i < f->tries_size; i++) {
        const uint8_t *try_item = f->tries + (size_t)i * 8;
        if (try_item + 8 > f->data_end) break;
        uint32_t start = ir_u4(try_item);
        uint16_t count = ir_u2(try_item + 4);
        uint16_t handler_off = ir_u2(try_item + 6);
        if ((uint64_t)f->pc < (uint64_t)start ||
            (uint64_t)f->pc >= (uint64_t)start + (uint64_t)count) continue;
        size_t available = (size_t)(f->data_end - f->handlers_base);
        if ((size_t)handler_off >= available) continue;
        const uint8_t *handler_ptr = f->handlers_base + handler_off;
        interp_cursor cursor;
        cursor.data = handler_ptr;
        cursor.size = (size_t)(f->data_end - handler_ptr);
        cursor.pos = 0;
        int32_t size = 0;
        if (!ic_sleb(&cursor, &size)) continue;
        int64_t signed_size = (int64_t)size;
        uint32_t typed = (uint32_t)(signed_size < 0 ? -signed_size : signed_size);
        if (typed > 4096) continue;

        int matched = 0;
        uint32_t matched_addr = 0;
        for (uint32_t j = 0; j < typed; j++) {
            uint32_t type_idx = 0, addr = 0;
            if (!ic_uleb(&cursor, &type_idx) || !ic_uleb(&cursor, &addr)) break;
            if (matched) continue;
            if (type_idx == 0) {
                matched = 1;
                matched_addr = addr;
                continue;
            }
            const char *catch_desc = dex_type_desc(f->dex, type_idx);
            if (!catch_desc || vm_is_assignable(vm, thrown, catch_desc)) {
                matched = 1;
                matched_addr = addr;
            }
        }
        if (!matched && size <= 0) {
            uint32_t addr = 0;
            if (ic_uleb(&cursor, &addr)) {
                matched = 1;
                matched_addr = addr;
            }
        }
        if (matched) {
            f->caught_ref = vm->exception_ref;
            vm_clear_exception(vm);
            f->pc = matched_addr;
            return 1;
        }
    }
    return 0;
}

/* ------------------------------------------------------------------------- */
/* Arithmetic helpers                                                        */
/* ------------------------------------------------------------------------- */

static int exec_binary(iframe *f, int idx, uint32_t dst, uint32_t s1, uint32_t s2) {
    if (idx <= 10) {
        int32_t a = (int32_t)reg_get(f, s1);
        int32_t b = (int32_t)reg_get(f, s2);
        int32_t r = 0;
        switch (idx) {
            case 0: r = (int32_t)((uint32_t)a + (uint32_t)b); break;
            case 1: r = (int32_t)((uint32_t)a - (uint32_t)b); break;
            case 2: r = (int32_t)((uint32_t)a * (uint32_t)b); break;
            case 3:
                if (b == 0) {
                    vm_raise_message(f->vm, "ArithmeticException: division par zero");
                    return -1;
                }
                r = (a == INT32_MIN && b == -1) ? INT32_MIN : (a / b);
                break;
            case 4:
                if (b == 0) {
                    vm_raise_message(f->vm, "ArithmeticException: division par zero");
                    return -1;
                }
                r = (a == INT32_MIN && b == -1) ? 0 : (a % b);
                break;
            case 5: r = a & b; break;
            case 6: r = a | b; break;
            case 7: r = a ^ b; break;
            case 8: r = (int32_t)((uint32_t)a << ((uint32_t)b & 31)); break;
            case 9: r = shr_int(a, (uint32_t)b); break;
            case 10: r = (int32_t)((uint32_t)a >> ((uint32_t)b & 31)); break;
            default: break;
        }
        reg_set(f, dst, (uint32_t)r);
        return 0;
    }
    if (idx <= 21) {
        int k = idx - 11;
        int64_t a = (int64_t)reg_get_wide(f, s1);
        int64_t r = 0;
        if (k >= 8) {
            uint32_t shift = (uint32_t)reg_get(f, s2);
            uint32_t s = shift & 63;
            if (k == 8) r = (int64_t)((uint64_t)a << s);
            else if (k == 9) r = shr_long(a, s);
            else r = (int64_t)((uint64_t)a >> s);
        } else {
            int64_t b = (int64_t)reg_get_wide(f, s2);
            switch (k) {
                case 0: r = (int64_t)((uint64_t)a + (uint64_t)b); break;
                case 1: r = (int64_t)((uint64_t)a - (uint64_t)b); break;
                case 2: r = (int64_t)((uint64_t)a * (uint64_t)b); break;
                case 3:
                    if (b == 0) {
                        vm_raise_message(f->vm, "ArithmeticException: division par zero");
                        return -1;
                    }
                    r = (a == INT64_MIN && b == -1) ? INT64_MIN : (a / b);
                    break;
                case 4:
                    if (b == 0) {
                        vm_raise_message(f->vm, "ArithmeticException: division par zero");
                        return -1;
                    }
                    r = (a == INT64_MIN && b == -1) ? 0 : (a % b);
                    break;
                case 5: r = a & b; break;
                case 6: r = a | b; break;
                case 7: r = a ^ b; break;
                default: break;
            }
        }
        reg_set_wide(f, dst, (uint64_t)r);
        return 0;
    }
    if (idx <= 26) {
        float a = reg_get_float(f, s1);
        float b = reg_get_float(f, s2);
        float r = 0;
        switch (idx - 22) {
            case 0: r = a + b; break;
            case 1: r = a - b; break;
            case 2: r = a * b; break;
            case 3: r = a / b; break;
            case 4: r = fmodf(a, b); break;
            default: break;
        }
        reg_set_float(f, dst, r);
        return 0;
    }
    double a = reg_get_double(f, s1);
    double b = reg_get_double(f, s2);
    double r = 0;
    switch (idx - 27) {
        case 0: r = a + b; break;
        case 1: r = a - b; break;
        case 2: r = a * b; break;
        case 3: r = a / b; break;
        case 4: r = fmod(a, b); break;
        default: break;
    }
    reg_set_double(f, dst, r);
    return 0;
}

static int exec_lit(iframe *f, int op, uint32_t dst, uint32_t src, int32_t lit) {
    int32_t a = (int32_t)reg_get(f, src);
    int32_t r = 0;
    int base = op <= 7 ? op : op - 8; /* 0..7 common, 8..10 shifts for lit8 */
    if (op >= 8) {
        uint32_t s = (uint32_t)lit & 31;
        if (op == 8) r = (int32_t)((uint32_t)a << s);
        else if (op == 9) r = shr_int(a, s);
        else r = (int32_t)((uint32_t)a >> s);
        reg_set(f, dst, (uint32_t)r);
        return 0;
    }
    switch (base) {
        case 0: r = (int32_t)((uint32_t)a + (uint32_t)lit); break;
        case 1: r = (int32_t)((uint32_t)lit - (uint32_t)a); break;
        case 2: r = (int32_t)((uint32_t)a * (uint32_t)lit); break;
        case 3:
            if (lit == 0) {
                vm_raise_message(f->vm, "ArithmeticException: division par zero");
                return -1;
            }
            r = (a == INT32_MIN && lit == -1) ? INT32_MIN : (a / lit);
            break;
        case 4:
            if (lit == 0) {
                vm_raise_message(f->vm, "ArithmeticException: division par zero");
                return -1;
            }
            r = (a == INT32_MIN && lit == -1) ? 0 : (a % lit);
            break;
        case 5: r = a & lit; break;
        case 6: r = a | lit; break;
        case 7: r = a ^ lit; break;
        default: break;
    }
    reg_set(f, dst, (uint32_t)r);
    return 0;
}

static void exec_unary(iframe *f, uint8_t op, uint32_t dst, uint32_t src) {
    switch (op) {
        case 0x7b: reg_set(f, dst, (uint32_t)0 - reg_get(f, src)); break;
        case 0x7c: reg_set(f, dst, ~reg_get(f, src)); break;
        case 0x7d: reg_set_wide(f, dst, (uint64_t)0 - reg_get_wide(f, src)); break;
        case 0x7e: reg_set_wide(f, dst, ~reg_get_wide(f, src)); break;
        case 0x7f: reg_set_float(f, dst, -reg_get_float(f, src)); break;
        case 0x80: reg_set_double(f, dst, -reg_get_double(f, src)); break;
        case 0x81: reg_set_wide(f, dst, (uint64_t)(int64_t)(int32_t)reg_get(f, src)); break;
        case 0x82: reg_set_float(f, dst, (float)(int32_t)reg_get(f, src)); break;
        case 0x83: reg_set_double(f, dst, (double)(int32_t)reg_get(f, src)); break;
        case 0x84: reg_set(f, dst, (uint32_t)(int32_t)reg_get_wide(f, src)); break;
        case 0x85: reg_set_float(f, dst, (float)(int64_t)reg_get_wide(f, src)); break;
        case 0x86: reg_set_double(f, dst, (double)(int64_t)reg_get_wide(f, src)); break;
        case 0x87: reg_set(f, dst, (uint32_t)java_f2i(reg_get_float(f, src))); break;
        case 0x88: reg_set_wide(f, dst, (uint64_t)java_f2l(reg_get_float(f, src))); break;
        case 0x89: reg_set_double(f, dst, (double)reg_get_float(f, src)); break;
        case 0x8a: reg_set(f, dst, (uint32_t)java_d2i(reg_get_double(f, src))); break;
        case 0x8b: reg_set_wide(f, dst, (uint64_t)java_d2l(reg_get_double(f, src))); break;
        case 0x8c: reg_set_float(f, dst, (float)reg_get_double(f, src)); break;
        case 0x8d: reg_set(f, dst, (uint32_t)(int32_t)(int8_t)(reg_get(f, src) & 0xff)); break;
        case 0x8e: reg_set(f, dst, reg_get(f, src) & 0xffff); break;
        case 0x8f: reg_set(f, dst, (uint32_t)(int32_t)(int16_t)(reg_get(f, src) & 0xffff)); break;
        default: break;
    }
}

/* ------------------------------------------------------------------------- */
/* Method execution                                                          */
/* ------------------------------------------------------------------------- */

static int decode_call_args(iframe *f, uint32_t proto_idx, const uint32_t *slots,
                            int slot_count, int skip_receiver, dv_value *args,
                            int *out_argc) {
    int pcount = dex_proto_param_count(f->dex, proto_idx);
    int slot = skip_receiver ? 1 : 0;
    int argc = 0;
    for (int i = 0; i < pcount; i++) {
        const char *desc = dex_proto_param_desc(f->dex, proto_idx, i);
        if (!desc) {
            vm_raise_message(f->vm, "Prototype Dalvik invalide.");
            return -1;
        }
        char t = desc[0];
        dv_value v;
        memset(&v, 0, sizeof(v));
        if (t == 'J' || t == 'D') {
            if (slot + 1 >= slot_count) {
                vm_raise_message(f->vm, "Arguments Dalvik insuffisants.");
                return -1;
            }
            uint64_t bits = ((uint64_t)reg_get(f, slots[slot + 1]) << 32) |
                            (uint64_t)reg_get(f, slots[slot]);
            slot += 2;
            if (t == 'D') {
                v.kind = DV_KIND_DOUBLE;
                v.d = bits_double(bits);
            } else {
                v.kind = DV_KIND_LONG;
                v.j = (int64_t)bits;
            }
        } else {
            if (slot >= slot_count) {
                vm_raise_message(f->vm, "Arguments Dalvik insuffisants.");
                return -1;
            }
            uint32_t raw = reg_get(f, slots[slot]);
            slot++;
            switch (t) {
                case 'F': v.kind = DV_KIND_FLOAT; v.f = bits_float(raw); break;
                case 'Z':
                    v.kind = DV_KIND_BOOLEAN;
                    v.i = raw != 0 ? 1 : 0;
                    v.j = v.i;
                    break;
                case 'B':
                    v.kind = DV_KIND_BYTE;
                    v.i = (int8_t)(raw & 0xff);
                    v.j = v.i;
                    break;
                case 'C':
                    v.kind = DV_KIND_CHAR;
                    v.i = (int32_t)(raw & 0xffff);
                    v.j = v.i;
                    break;
                case 'S':
                    v.kind = DV_KIND_SHORT;
                    v.i = (int16_t)(raw & 0xffff);
                    v.j = v.i;
                    break;
                case 'L':
                case '[':
                    v.kind = DV_KIND_OBJECT;
                    v.ref = raw;
                    break;
                default:
                    v.kind = DV_KIND_INT;
                    v.i = (int32_t)raw;
                    v.j = (int32_t)raw;
                    break;
            }
        }
        args[argc++] = v;
    }
    *out_argc = argc;
    return 0;
}

static int init_frame_registers(iframe *f, uint32_t proto_idx, int is_static,
                                uint32_t receiver, const dv_value *args, int argc) {
    if (f->registers_size == 0) return 0;
    uint32_t slot = (uint32_t)f->registers_size - f->ins_size;
    if (is_static == 0) {
        if (slot >= f->registers_size) return 0;
        reg_set(f, slot, receiver);
        slot++;
    }
    int pcount = dex_proto_param_count(f->dex, proto_idx);
    int argi = 0;
    for (int i = 0; i < pcount; i++) {
        const char *desc = dex_proto_param_desc(f->dex, proto_idx, i);
        if (!desc) return 0;
        char t = desc[0];
        dv_value v;
        memset(&v, 0, sizeof(v));
        if (argi < argc && args) v = args[argi];
        argi++;
        if (t == 'J' || t == 'D') {
            if (slot + 1 >= f->registers_size) return 0;
            uint64_t bits = 0;
            if (v.kind == DV_KIND_LONG) bits = (uint64_t)v.j;
            else if (v.kind == DV_KIND_DOUBLE) bits = double_bits(v.d);
            else bits = (uint64_t)value_bits32(&v);
            reg_set(f, slot, (uint32_t)bits);
            reg_set(f, slot + 1, (uint32_t)(bits >> 32));
            slot += 2;
        } else {
            if (slot >= f->registers_size) return 0;
            reg_set(f, slot, value_bits32(&v));
            slot++;
        }
    }
    return 1;
}

int vm_execute_method(dv_vm *vm, dv_dex *dex, const char *declaring_class,
                      uint32_t method_idx, uint32_t access_flags, uint32_t code_off,
                      uint32_t receiver, const dv_value *args, int argc, dv_value *out) {
    if (!vm || !dex || !out || code_off == 0) {
        return vm_raise_message(vm ? vm : NULL, "Methode Dalvik sans bytecode.");
    }
    memset(out, 0, sizeof(*out));
    out->kind = DV_KIND_VOID;
    if (vm->call_depth > 128) {
        return vm_raise_message(vm, "StackOverflowError");
    }
    if (!declaring_class || code_off > dex->size || dex->size - code_off < 16) {
        return vm_raise_message(vm, "Code Dalvik hors limites.");
    }
    const uint8_t *code = dex->data + code_off;
    uint16_t registers_size = ir_u2(code);
    uint16_t ins_size = ir_u2(code + 2);
    uint16_t outs_size = ir_u2(code + 4);
    uint16_t tries_size = ir_u2(code + 6);
    uint32_t insns_size = ir_u4(code + 12);
    (void)outs_size;
    if ((uint64_t)insns_size * 2 > (uint64_t)(dex->size - code_off - 16)) {
        return vm_raise_message(vm, "Instructions Dalvik hors limites.");
    }
    if (ins_size > registers_size) {
        return vm_raise_message(vm, "Taille de cadre Dalvik invalide.");
    }
    const uint8_t *insns = code + 16;
    uint64_t cursor_off = (uint64_t)code_off + 16 + (uint64_t)insns_size * 2;
    if (tries_size > 0 && (insns_size & 1)) {
        cursor_off += 2;
    }
    const uint8_t *tries = NULL;
    if (tries_size > 0) {
        if (cursor_off > (uint64_t)dex->size ||
            (uint64_t)tries_size * 8 > (uint64_t)dex->size - cursor_off) {
            return vm_raise_message(vm, "Table de gestion d'exceptions invalide.");
        }
        tries = dex->data + (size_t)cursor_off;
        cursor_off += (uint64_t)tries_size * 8;
    }
    const uint8_t *handlers_base = dex->data + (size_t)cursor_off;
    const uint8_t *data_end = dex->data + dex->size;

    uint32_t *regs = (uint32_t *)calloc(registers_size ? registers_size : 1, sizeof(uint32_t));
    if (!regs) return DV_ERR_OUT_OF_MEMORY;

    iframe f;
    memset(&f, 0, sizeof(f));
    f.vm = vm;
    f.dex = dex;
    f.declaring_class = declaring_class;
    f.method_idx = method_idx;
    f.method_flags = access_flags;
    f.regs = regs;
    f.registers_size = registers_size;
    f.ins_size = ins_size;
    f.insns = insns;
    f.insns_size = insns_size;
    f.tries = tries;
    f.tries_size = tries_size;
    f.handlers_base = handlers_base;
    f.data_end = data_end;

    int is_static = (access_flags & DV_ACC_STATIC) ? 1 : 0;
    if (!is_static && receiver == 0) {
        free(regs);
        return vm_raise_message(vm, "NullPointerException");
    }
    uint32_t proto_idx = dex_method_proto_idx(dex, method_idx);
    if (!init_frame_registers(&f, proto_idx, is_static, receiver, args, argc)) {
        free(regs);
        return vm_raise_message(vm, "Parametres Dalvik invalides.");
    }

    vm->call_depth++;
    uint32_t pc = 0;

#define RAISE_AND_MAYBE_CATCH(...)                                                       \
    do {                                                                                 \
        vm_raise_message(f.vm, __VA_ARGS__);                                             \
        if (frame_handle_exception(&f)) {                                                \
            pc = f.pc;                                                                   \
            goto loop_continue;                                                          \
        }                                                                                \
        vm->call_depth--;                                                                \
        free(regs);                                                                      \
        return DV_ERR_EXCEPTION;                                                         \
    } while (0)

#define PROPAGATE_EXCEPTION()                                                            \
    do {                                                                                 \
        if (frame_handle_exception(&f)) {                                                \
            pc = f.pc;                                                                   \
            goto loop_continue;                                                          \
        }                                                                                \
        vm->call_depth--;                                                                \
        free(regs);                                                                      \
        return DV_ERR_EXCEPTION;                                                         \
    } while (0)

    while (1) {
        if (pc >= insns_size) {
            vm_raise_message(vm, "Fin de code Dalvik inattendue.");
            vm->call_depth--;
            free(regs);
            return DV_ERR_EXCEPTION;
        }
        f.pc = pc;
        uint32_t cur = pc;
        uint16_t unit = insn_at(&f, cur);
        uint8_t op = (uint8_t)(unit & 0xff);
        uint32_t next = cur + 1;

        switch (op) {
            case 0x00: {
                /* nop, or a data payload pseudo-instruction (0x0100, 0x0200, 0x0300).
                 * Payloads are normally skipped by branches; if execution falls through
                 * into one, jump over the whole table instead of decoding data as code. */
                uint8_t payload = (uint8_t)(unit >> 8);
                if (payload == 1) {
                    uint32_t size = insn_at(&f, cur + 1);
                    uint64_t jump = 4 + (uint64_t)size * 2;
                    next = (uint32_t)((uint64_t)cur + jump);
                } else if (payload == 2) {
                    uint32_t size = insn_at(&f, cur + 1);
                    uint64_t jump = 2 + (uint64_t)size * 4;
                    next = (uint32_t)((uint64_t)cur + jump);
                } else if (payload == 3) {
                    uint32_t width = insn_at(&f, cur + 1);
                    uint32_t size = (uint32_t)insn_at(&f, cur + 2) |
                                    ((uint32_t)insn_at(&f, cur + 3) << 16);
                    uint64_t jump = 4 + ((uint64_t)size * width + 1) / 2;
                    next = (uint32_t)((uint64_t)cur + jump);
                } else {
                    next = cur + 1;
                }
                break;
            }
            case 0x01: { /* move 12x */
                uint32_t a = (unit >> 8) & 0xf, b = (unit >> 12) & 0xf;
                reg_set(&f, a, reg_get(&f, b));
                break;
            }
            case 0x02: { /* move/from16 22x */
                uint32_t a = unit >> 8, b = insn_at(&f, cur + 1);
                reg_set(&f, a, reg_get(&f, b));
                next = cur + 2;
                break;
            }
            case 0x03: { /* move/16 32x */
                uint32_t a = insn_at(&f, cur + 1), b = insn_at(&f, cur + 2);
                reg_set(&f, a, reg_get(&f, b));
                next = cur + 3;
                break;
            }
            case 0x04: { /* move-wide 12x */
                uint32_t a = (unit >> 8) & 0xf, b = (unit >> 12) & 0xf;
                uint64_t v = reg_get_wide(&f, b);
                reg_set_wide(&f, a, v);
                break;
            }
            case 0x05: { /* move-wide/from16 22x */
                uint32_t a = unit >> 8, b = insn_at(&f, cur + 1);
                uint64_t v = reg_get_wide(&f, b);
                reg_set_wide(&f, a, v);
                next = cur + 2;
                break;
            }
            case 0x06: { /* move-wide/16 32x */
                uint32_t a = insn_at(&f, cur + 1), b = insn_at(&f, cur + 2);
                uint64_t v = reg_get_wide(&f, b);
                reg_set_wide(&f, a, v);
                next = cur + 3;
                break;
            }
            case 0x07: { /* move-object 12x */
                uint32_t a = (unit >> 8) & 0xf, b = (unit >> 12) & 0xf;
                reg_set(&f, a, reg_get(&f, b));
                break;
            }
            case 0x08: { /* move-object/from16 22x */
                uint32_t a = unit >> 8, b = insn_at(&f, cur + 1);
                reg_set(&f, a, reg_get(&f, b));
                next = cur + 2;
                break;
            }
            case 0x09: { /* move-object/16 32x */
                uint32_t a = insn_at(&f, cur + 1), b = insn_at(&f, cur + 2);
                reg_set(&f, a, reg_get(&f, b));
                next = cur + 3;
                break;
            }
            case 0x0a: { /* move-result 11x */
                uint32_t a = unit >> 8;
                reg_set(&f, a, f.result_lo);
                f.result_present = 0;
                break;
            }
            case 0x0b: { /* move-result-wide 11x */
                uint32_t a = unit >> 8;
                reg_set(&f, a, f.result_lo);
                reg_set(&f, a + 1, f.result_hi);
                f.result_present = 0;
                break;
            }
            case 0x0c: { /* move-result-object 11x */
                uint32_t a = unit >> 8;
                reg_set(&f, a, f.result_lo);
                f.result_present = 0;
                break;
            }
            case 0x0d: { /* move-exception 11x */
                uint32_t a = unit >> 8;
                reg_set(&f, a, f.caught_ref);
                f.caught_ref = 0;
                break;
            }
            case 0x0e: { /* return-void */
                out->kind = DV_KIND_VOID;
                vm->call_depth--;
                free(regs);
                return DV_OK;
            }
            case 0x0f: { /* return 11x */
                uint32_t a = unit >> 8;
                int32_t value = (int32_t)reg_get(&f, a);
                out->kind = DV_KIND_INT;
                out->i = value;
                out->j = value;
                vm->call_depth--;
                free(regs);
                return DV_OK;
            }
            case 0x10: { /* return-wide 11x */
                uint32_t a = unit >> 8;
                uint64_t bits = reg_get_wide(&f, a);
                const char *ret = dex_method_return_desc(f.dex, f.method_idx);
                if (ret && ret[0] == 'D') {
                    out->kind = DV_KIND_DOUBLE;
                    out->d = bits_double(bits);
                } else {
                    out->kind = DV_KIND_LONG;
                    out->j = (int64_t)bits;
                }
                vm->call_depth--;
                free(regs);
                return DV_OK;
            }
            case 0x11: { /* return-object 11x */
                uint32_t a = unit >> 8;
                out->kind = DV_KIND_OBJECT;
                out->ref = reg_get(&f, a);
                vm->call_depth--;
                free(regs);
                return DV_OK;
            }
            case 0x12: { /* const/4 11n */
                uint32_t a = (unit >> 8) & 0xf;
                int32_t v = sext4(unit >> 12);
                reg_set(&f, a, (uint32_t)v);
                break;
            }
            case 0x13: { /* const/16 21s */
                uint32_t a = unit >> 8;
                int32_t v = sext16(insn_at(&f, cur + 1));
                reg_set(&f, a, (uint32_t)v);
                next = cur + 2;
                break;
            }
            case 0x14: { /* const 31i */
                uint32_t a = unit >> 8;
                uint32_t lo = insn_at(&f, cur + 1);
                uint32_t hi = insn_at(&f, cur + 2);
                reg_set(&f, a, lo | (hi << 16));
                next = cur + 3;
                break;
            }
            case 0x15: { /* const/high16 21h */
                uint32_t a = unit >> 8;
                uint32_t v = (uint32_t)insn_at(&f, cur + 1) << 16;
                reg_set(&f, a, v);
                next = cur + 2;
                break;
            }
            case 0x16: { /* const-wide/16 21s */
                uint32_t a = unit >> 8;
                int64_t v = (int64_t)sext16(insn_at(&f, cur + 1));
                reg_set_wide(&f, a, (uint64_t)v);
                next = cur + 2;
                break;
            }
            case 0x17: { /* const-wide/32 31i */
                uint32_t a = unit >> 8;
                uint32_t lo = insn_at(&f, cur + 1);
                uint32_t hi = insn_at(&f, cur + 2);
                int32_t v = (int32_t)(lo | (hi << 16));
                reg_set_wide(&f, a, (uint64_t)(int64_t)v);
                next = cur + 3;
                break;
            }
            case 0x18: { /* const-wide 51l */
                uint32_t a = unit >> 8;
                uint64_t v = (uint64_t)insn_at(&f, cur + 1);
                v |= (uint64_t)insn_at(&f, cur + 2) << 16;
                v |= (uint64_t)insn_at(&f, cur + 3) << 32;
                v |= (uint64_t)insn_at(&f, cur + 4) << 48;
                reg_set_wide(&f, a, v);
                next = cur + 5;
                break;
            }
            case 0x19: { /* const-wide/high16 21h */
                uint32_t a = unit >> 8;
                uint64_t v = (uint64_t)insn_at(&f, cur + 1) << 48;
                reg_set_wide(&f, a, v);
                next = cur + 2;
                break;
            }
            case 0x1a: { /* const-string 21c */
                uint32_t a = unit >> 8;
                uint32_t idx = insn_at(&f, cur + 1);
                const char *text = dex_string(f.dex, idx);
                if (!text) RAISE_AND_MAYBE_CATCH("Chaine Dalvik introuvable.");
                uint32_t ref = vm_new_string_object(vm, text);
                reg_set(&f, a, ref);
                next = cur + 2;
                break;
            }
            case 0x1b: { /* const-string/jumbo 31c */
                uint32_t a = unit >> 8;
                uint32_t idx = (uint32_t)insn_at(&f, cur + 1) |
                               ((uint32_t)insn_at(&f, cur + 2) << 16);
                const char *text = dex_string(f.dex, idx);
                if (!text) RAISE_AND_MAYBE_CATCH("Chaine Dalvik introuvable.");
                uint32_t ref = vm_new_string_object(vm, text);
                reg_set(&f, a, ref);
                next = cur + 3;
                break;
            }
            case 0x1c: { /* const-class 21c */
                uint32_t a = unit >> 8;
                uint32_t type_idx = insn_at(&f, cur + 1);
                const char *desc = dex_type_desc(f.dex, type_idx);
                if (!desc) RAISE_AND_MAYBE_CATCH("Type Dalvik introuvable.");
                uint32_t ref = dv_new_object(vm, "Ljava/lang/Class;");
                if (ref) dv_field_set_string(vm, ref, "name", desc);
                reg_set(&f, a, ref);
                next = cur + 2;
                break;
            }
            case 0x1d: /* monitor-enter */
            case 0x1e: { /* monitor-exit */
                uint32_t a = unit >> 8;
                uint32_t ref = reg_get(&f, a);
                if (ref == 0) RAISE_AND_MAYBE_CATCH("NullPointerException");
                break;
            }
            case 0x1f: { /* check-cast 21c */
                uint32_t a = unit >> 8;
                uint32_t type_idx = insn_at(&f, cur + 1);
                const char *target = dex_type_desc(f.dex, type_idx);
                if (!target) RAISE_AND_MAYBE_CATCH("Type Dalvik introuvable.");
                uint32_t ref = reg_get(&f, a);
                if (ref != 0) {
                    const char *obj_class = dv_ref_class(vm, ref);
                    if (!obj_class || !vm_is_assignable(vm, obj_class, target)) {
                        RAISE_AND_MAYBE_CATCH("ClassCastException: %s vers %s",
                                              obj_class ? obj_class : "?", target);
                    }
                }
                next = cur + 2;
                break;
            }
            case 0x20: { /* instance-of 22c */
                uint32_t a = (unit >> 8) & 0xf, b = (unit >> 12) & 0xf;
                uint32_t type_idx = insn_at(&f, cur + 1);
                uint32_t ref = reg_get(&f, b);
                int result = 0;
                if (ref != 0) {
                    const char *obj_class = dv_ref_class(vm, ref);
                    const char *target = dex_type_desc(f.dex, type_idx);
                    if (obj_class && target) result = vm_is_assignable(vm, obj_class, target);
                }
                reg_set(&f, a, result ? 1 : 0);
                next = cur + 2;
                break;
            }
            case 0x21: { /* array-length 12x */
                uint32_t a = (unit >> 8) & 0xf, b = (unit >> 12) & 0xf;
                uint32_t ref = reg_get(&f, b);
                if (ref == 0) RAISE_AND_MAYBE_CATCH("NullPointerException");
                int32_t len = dv_array_length(vm, ref);
                if (len < 0) RAISE_AND_MAYBE_CATCH("ArrayStoreException: objet non tableau");
                reg_set(&f, a, (uint32_t)len);
                break;
            }
            case 0x22: { /* new-instance 21c */
                uint32_t a = unit >> 8;
                uint32_t type_idx = insn_at(&f, cur + 1);
                const char *desc = dex_type_desc(f.dex, type_idx);
                if (!desc) RAISE_AND_MAYBE_CATCH("Type Dalvik introuvable.");
                dv_dex *td = NULL;
                int ti = -1;
                if (vm_find_class_desc(vm, desc, &td, &ti)) {
                    int rc = vm_ensure_class_init(vm, desc);
                    if (rc != DV_OK) PROPAGATE_EXCEPTION();
                }
                uint32_t ref = dv_new_object(vm, desc);
                if (ref == 0) RAISE_AND_MAYBE_CATCH("OutOfMemoryError");
                reg_set(&f, a, ref);
                next = cur + 2;
                break;
            }
            case 0x23: { /* new-array 22c */
                uint32_t a = (unit >> 8) & 0xf, b = (unit >> 12) & 0xf;
                uint32_t type_idx = insn_at(&f, cur + 1);
                const char *desc = dex_type_desc(f.dex, type_idx);
                int32_t len = (int32_t)reg_get(&f, b);
                if (len < 0) RAISE_AND_MAYBE_CATCH("NegativeArraySizeException");
                int kind = DV_KIND_OBJECT;
                if (desc && desc[0] == '[') {
                    switch (desc[1]) {
                        case 'Z': kind = DV_KIND_BOOLEAN; break;
                        case 'B': kind = DV_KIND_BYTE; break;
                        case 'C': kind = DV_KIND_CHAR; break;
                        case 'S': kind = DV_KIND_SHORT; break;
                        case 'I': kind = DV_KIND_INT; break;
                        case 'J': kind = DV_KIND_LONG; break;
                        case 'F': kind = DV_KIND_FLOAT; break;
                        case 'D': kind = DV_KIND_DOUBLE; break;
                        default: kind = DV_KIND_OBJECT; break;
                    }
                }
                uint32_t ref = vm_alloc_array(vm, desc, kind, (uint32_t)len);
                if (ref == 0) RAISE_AND_MAYBE_CATCH("OutOfMemoryError");
                reg_set(&f, a, ref);
                next = cur + 2;
                break;
            }
            case 0x24: /* filled-new-array 35c */
            case 0x25: { /* filled-new-array/range 3rc */
                uint32_t count = 0, type_idx = 0, first = 0;
                uint32_t slots[256];
                if (op == 0x24) {
                    count = (unit >> 12) & 0xf;
                    type_idx = insn_at(&f, cur + 1);
                    uint16_t regs_unit = insn_at(&f, cur + 2);
                    slots[0] = regs_unit & 0xf;
                    slots[1] = (regs_unit >> 4) & 0xf;
                    slots[2] = (regs_unit >> 8) & 0xf;
                    slots[3] = (regs_unit >> 12) & 0xf;
                    slots[4] = (unit >> 8) & 0xf;
                } else {
                    count = unit >> 8;
                    type_idx = insn_at(&f, cur + 1);
                    first = insn_at(&f, cur + 2);
                    for (uint32_t i = 0; i < count && i < 256; i++) slots[i] = first + i;
                }
                if (count > 255) count = 255;
                const char *desc = dex_type_desc(f.dex, type_idx);
                if (!desc || desc[0] != '[') RAISE_AND_MAYBE_CATCH("Type de tableau invalide.");
                int kind = DV_KIND_OBJECT;
                switch (desc[1]) {
                    case 'Z': kind = DV_KIND_BOOLEAN; break;
                    case 'B': kind = DV_KIND_BYTE; break;
                    case 'C': kind = DV_KIND_CHAR; break;
                    case 'S': kind = DV_KIND_SHORT; break;
                    case 'I': kind = DV_KIND_INT; break;
                    default: kind = DV_KIND_OBJECT; break;
                }
                uint32_t ref = vm_alloc_array(vm, desc, kind, count);
                if (ref == 0) RAISE_AND_MAYBE_CATCH("OutOfMemoryError");
                dv_obj *arr = vm_heap_get(vm, ref);
                for (uint32_t i = 0; i < count && arr; i++) {
                    uint32_t raw = reg_get(&f, slots[i]);
                    arr->elements[i].kind = kind;
                    if (kind == DV_KIND_OBJECT) arr->elements[i].ref = raw;
                    else {
                        arr->elements[i].i = (int32_t)raw;
                        arr->elements[i].j = (int32_t)raw;
                    }
                    if (kind == DV_KIND_BYTE && arr->bytes) arr->bytes[i] = (uint8_t)(raw & 0xff);
                }
                f.result_present = 1;
                f.result_wide = 0;
                f.result_lo = ref;
                f.result_hi = 0;
                next = cur + 3;
                break;
            }
            case 0x26: { /* fill-array-data 31t */
                uint32_t a = unit >> 8;
                uint32_t ref = reg_get(&f, a);
                int32_t offset = (int32_t)((uint32_t)insn_at(&f, cur + 1) |
                                           ((uint32_t)insn_at(&f, cur + 2) << 16));
                dv_obj *arr = vm_heap_get(vm, ref);
                if (!arr || arr->kind != DV_OBJ_ARRAY) RAISE_AND_MAYBE_CATCH("NullPointerException");
                int64_t target = (int64_t)cur + offset;
                if (target < 0 || (uint64_t)target + 4 > insns_size) RAISE_AND_MAYBE_CATCH("Tableau de donnees invalide.");
                uint32_t t = (uint32_t)target;
                if (insn_at(&f, t) != 0x0300) RAISE_AND_MAYBE_CATCH("Pseudo-instruction fill-array-data invalide.");
                uint32_t width = insn_at(&f, t + 1);
                uint32_t size = (uint32_t)insn_at(&f, t + 2) | ((uint32_t)insn_at(&f, t + 3) << 16);
                if (width != 1 && width != 2 && width != 4 && width != 8) RAISE_AND_MAYBE_CATCH("Largeur de donnees invalide.");
                if ((uint64_t)t + 4 + ((uint64_t)size * width + 1) / 2 > insns_size) RAISE_AND_MAYBE_CATCH("Tableau de donnees hors limites.");
                const uint8_t *payload = insns + ((size_t)t + 4) * 2;
                uint32_t limit = size < arr->array_len ? size : arr->array_len;
                for (uint32_t i = 0; i < limit; i++) {
                    const uint8_t *src = payload + (size_t)i * width;
                    uint64_t v = 0;
                    for (uint32_t k = 0; k < width; k++) v |= (uint64_t)src[k] << (8 * k);
                    dv_value *el = &arr->elements[i];
                    el->kind = (width == 8) ? DV_KIND_LONG : DV_KIND_INT;
                    el->i = (int32_t)v;
                    el->j = (int64_t)v;
                    if (arr->array_kind == DV_KIND_BYTE && arr->bytes) arr->bytes[i] = (uint8_t)v;
                }
                next = cur + 3;
                break;
            }
            case 0x27: { /* throw 11x */
                uint32_t a = unit >> 8;
                uint32_t ref = reg_get(&f, a);
                if (ref == 0) RAISE_AND_MAYBE_CATCH("NullPointerException");
                vm_raise_ref(vm, ref);
                if (frame_handle_exception(&f)) {
                    pc = f.pc;
                    goto loop_continue;
                }
                vm->call_depth--;
                free(regs);
                return DV_ERR_EXCEPTION;
            }
            case 0x28: { /* goto 10t */
                int32_t offset = sext8(unit >> 8);
                next = (uint32_t)((int64_t)cur + offset);
                break;
            }
            case 0x29: { /* goto/16 20t */
                int32_t offset = sext16(insn_at(&f, cur + 1));
                next = (uint32_t)((int64_t)cur + offset);
                break;
            }
            case 0x2a: { /* goto/32 30t */
                int32_t offset = (int32_t)((uint32_t)insn_at(&f, cur + 1) |
                                           ((uint32_t)insn_at(&f, cur + 2) << 16));
                next = (uint32_t)((int64_t)cur + offset);
                break;
            }
            case 0x2b: { /* packed-switch 31t */
                uint32_t a = unit >> 8;
                int32_t offset = (int32_t)((uint32_t)insn_at(&f, cur + 1) |
                                           ((uint32_t)insn_at(&f, cur + 2) << 16));
                int64_t tgt = (int64_t)cur + offset;
                int32_t key = (int32_t)reg_get(&f, a);
                if (tgt < 0 || (uint64_t)tgt + 4 > insns_size) RAISE_AND_MAYBE_CATCH("Table de commutation invalide.");
                uint32_t t = (uint32_t)tgt;
                if (insn_at(&f, t) != 0x0100) RAISE_AND_MAYBE_CATCH("Table packed-switch invalide.");
                uint32_t size = insn_at(&f, t + 1);
                int32_t first_key = (int32_t)((uint32_t)insn_at(&f, t + 2) |
                                              ((uint32_t)insn_at(&f, t + 3) << 16));
                int64_t idx = (int64_t)key - (int64_t)first_key;
                if (idx >= 0 && idx < (int64_t)size) {
                    uint32_t entry = t + 4 + (uint32_t)idx * 2;
                    if (entry + 1 >= insns_size) RAISE_AND_MAYBE_CATCH("Table packed-switch tronquee.");
                    int32_t rel = (int32_t)((uint32_t)insn_at(&f, entry) |
                                            ((uint32_t)insn_at(&f, entry + 1) << 16));
                    next = (uint32_t)((int64_t)cur + rel);
                } else {
                    next = cur + 3;
                }
                break;
            }
            case 0x2c: { /* sparse-switch 31t */
                uint32_t a = unit >> 8;
                int32_t offset = (int32_t)((uint32_t)insn_at(&f, cur + 1) |
                                           ((uint32_t)insn_at(&f, cur + 2) << 16));
                int64_t tgt = (int64_t)cur + offset;
                int32_t key = (int32_t)reg_get(&f, a);
                if (tgt < 0 || (uint64_t)tgt + 2 > insns_size) RAISE_AND_MAYBE_CATCH("Table de commutation invalide.");
                uint32_t t = (uint32_t)tgt;
                if (insn_at(&f, t) != 0x0200) RAISE_AND_MAYBE_CATCH("Table sparse-switch invalide.");
                uint32_t size = insn_at(&f, t + 1);
                if ((uint64_t)t + 2 + (uint64_t)size * 4 > insns_size) RAISE_AND_MAYBE_CATCH("Table sparse-switch tronquee.");
                int found = 0;
                for (uint32_t i = 0; i < size; i++) {
                    uint32_t kpos = t + 2 + i * 2;
                    int32_t k = (int32_t)((uint32_t)insn_at(&f, kpos) |
                                          ((uint32_t)insn_at(&f, kpos + 1) << 16));
                    if (k == key) {
                        uint32_t vpos = t + 2 + size * 2 + i * 2;
                        int32_t rel = (int32_t)((uint32_t)insn_at(&f, vpos) |
                                                ((uint32_t)insn_at(&f, vpos + 1) << 16));
                        next = (uint32_t)((int64_t)cur + rel);
                        found = 1;
                        break;
                    }
                }
                if (!found) next = cur + 3;
                break;
            }
            case 0x2d: /* cmpl-float */
            case 0x2e: { /* cmpg-float */
                uint32_t a = unit >> 8, b = insn_at(&f, cur + 1) & 0xff,
                         c = insn_at(&f, cur + 1) >> 8;
                float x = reg_get_float(&f, b), y = reg_get_float(&f, c);
                int32_t r;
                if (op == 0x2d) {
                    if (x > y) r = 1; else if (x < y) r = -1; else if (x == y) r = 0; else r = -1;
                } else {
                    if (x > y) r = 1; else if (x < y) r = -1; else if (x == y) r = 0; else r = 1;
                }
                reg_set(&f, a, (uint32_t)r);
                next = cur + 2;
                break;
            }
            case 0x2f: /* cmpl-double */
            case 0x30: { /* cmpg-double */
                uint32_t a = unit >> 8, b = insn_at(&f, cur + 1) & 0xff,
                         c = insn_at(&f, cur + 1) >> 8;
                double x = reg_get_double(&f, b), y = reg_get_double(&f, c);
                int32_t r;
                if (op == 0x2f) {
                    if (x > y) r = 1; else if (x < y) r = -1; else if (x == y) r = 0; else r = -1;
                } else {
                    if (x > y) r = 1; else if (x < y) r = -1; else if (x == y) r = 0; else r = 1;
                }
                reg_set(&f, a, (uint32_t)r);
                next = cur + 2;
                break;
            }
            case 0x31: { /* cmp-long */
                uint32_t a = unit >> 8, b = insn_at(&f, cur + 1) & 0xff,
                         c = insn_at(&f, cur + 1) >> 8;
                int64_t x = (int64_t)reg_get_wide(&f, b), y = (int64_t)reg_get_wide(&f, c);
                int32_t r = (x > y) ? 1 : ((x < y) ? -1 : 0);
                reg_set(&f, a, (uint32_t)r);
                next = cur + 2;
                break;
            }
            case 0x32: case 0x33: case 0x34: case 0x35: case 0x36: case 0x37: {
                uint32_t a = (unit >> 8) & 0xf, b = (unit >> 12) & 0xf;
                int32_t offset = sext16(insn_at(&f, cur + 1));
                int32_t x = (int32_t)reg_get(&f, a), y = (int32_t)reg_get(&f, b);
                int take = 0;
                switch (op) {
                    case 0x32: take = x == y; break;
                    case 0x33: take = x != y; break;
                    case 0x34: take = x < y; break;
                    case 0x35: take = x >= y; break;
                    case 0x36: take = x > y; break;
                    case 0x37: take = x <= y; break;
                }
                next = take ? (uint32_t)((int64_t)cur + offset) : cur + 2;
                break;
            }
            case 0x38: case 0x39: case 0x3a: case 0x3b: case 0x3c: case 0x3d: {
                uint32_t a = unit >> 8;
                int32_t offset = sext16(insn_at(&f, cur + 1));
                int32_t x = (int32_t)reg_get(&f, a);
                int take = 0;
                switch (op) {
                    case 0x38: take = x == 0; break;
                    case 0x39: take = x != 0; break;
                    case 0x3a: take = x < 0; break;
                    case 0x3b: take = x >= 0; break;
                    case 0x3c: take = x > 0; break;
                    case 0x3d: take = x <= 0; break;
                }
                next = take ? (uint32_t)((int64_t)cur + offset) : cur + 2;
                break;
            }
            case 0x44: case 0x45: case 0x46: case 0x47: case 0x48: case 0x49: case 0x4a: {
                /* aget* 23x */
                uint32_t a = unit >> 8, b = insn_at(&f, cur + 1) & 0xff,
                         c = insn_at(&f, cur + 1) >> 8;
                uint32_t ref = reg_get(&f, b);
                int32_t idx = (int32_t)reg_get(&f, c);
                dv_obj *arr = vm_heap_get(vm, ref);
                if (!arr) RAISE_AND_MAYBE_CATCH("NullPointerException");
                if (arr->kind != DV_OBJ_ARRAY) RAISE_AND_MAYBE_CATCH("ArrayStoreException");
                if (idx < 0 || (uint32_t)idx >= arr->array_len) RAISE_AND_MAYBE_CATCH("ArrayIndexOutOfBoundsException: %d", idx);
                dv_value el = arr->elements[idx];
                uint32_t raw = value_bits32(&el);
                switch (op) {
                    case 0x44: reg_set(&f, a, raw); break;
                    case 0x45: {
                        uint32_t lo = 0, hi = 0;
                        value_bits64(&el, &lo, &hi);
                        reg_set(&f, a, lo);
                        reg_set(&f, a + 1, hi);
                        break;
                    }
                    case 0x46: reg_set(&f, a, raw); break;
                    case 0x47: reg_set(&f, a, raw != 0 ? 1 : 0); break;
                    case 0x48: reg_set(&f, a, (uint32_t)(int32_t)(int8_t)(raw & 0xff)); break;
                    case 0x49: reg_set(&f, a, raw & 0xffff); break;
                    case 0x4a: reg_set(&f, a, (uint32_t)(int32_t)(int16_t)(raw & 0xffff)); break;
                    default: break;
                }
                next = cur + 2;
                break;
            }
            case 0x4b: case 0x4c: case 0x4d: case 0x4e: case 0x4f: case 0x50: case 0x51: {
                /* aput* 23x */
                uint32_t a = unit >> 8, b = insn_at(&f, cur + 1) & 0xff,
                         c = insn_at(&f, cur + 1) >> 8;
                uint32_t ref = reg_get(&f, b);
                int32_t idx = (int32_t)reg_get(&f, c);
                dv_obj *arr = vm_heap_get(vm, ref);
                if (!arr) RAISE_AND_MAYBE_CATCH("NullPointerException");
                if (arr->kind != DV_OBJ_ARRAY) RAISE_AND_MAYBE_CATCH("ArrayStoreException");
                if (idx < 0 || (uint32_t)idx >= arr->array_len) RAISE_AND_MAYBE_CATCH("ArrayIndexOutOfBoundsException: %d", idx);
                uint32_t raw = reg_get(&f, a);
                dv_value *el = &arr->elements[idx];
                switch (op) {
                    case 0x4b: el->kind = DV_KIND_INT; el->i = (int32_t)raw; el->j = (int32_t)raw; break;
                    case 0x4c: {
                        uint64_t bits = reg_get_wide(&f, a);
                        el->kind = DV_KIND_LONG;
                        el->j = (int64_t)bits;
                        break;
                    }
                    case 0x4d: el->kind = DV_KIND_OBJECT; el->ref = raw; break;
                    case 0x4e: el->kind = DV_KIND_INT; el->i = raw != 0 ? 1 : 0; el->j = el->i; break;
                    case 0x4f: el->kind = DV_KIND_INT; el->i = (int32_t)(int8_t)(raw & 0xff); el->j = el->i; if (arr->bytes) arr->bytes[idx] = (uint8_t)(raw & 0xff); break;
                    case 0x50: el->kind = DV_KIND_INT; el->i = (int32_t)(raw & 0xffff); el->j = el->i; break;
                    case 0x51: el->kind = DV_KIND_INT; el->i = (int32_t)(int16_t)(raw & 0xffff); el->j = el->i; break;
                    default: break;
                }
                if (op == 0x4b && arr->array_kind == DV_KIND_BYTE && arr->bytes) {
                    arr->bytes[idx] = (uint8_t)(raw & 0xff);
                }
                next = cur + 2;
                break;
            }
            case 0x52: case 0x53: case 0x54: case 0x55: case 0x56: case 0x57: case 0x58: {
                /* iget* 22c */
                uint32_t a = (unit >> 8) & 0xf, b = (unit >> 12) & 0xf;
                uint32_t fidx = insn_at(&f, cur + 1);
                const char *fname = dex_field_name(f.dex, fidx);
                uint32_t obj_ref = reg_get(&f, b);
                if (obj_ref == 0 || !vm_heap_get(vm, obj_ref)) RAISE_AND_MAYBE_CATCH("NullPointerException");
                dv_value value;
                if (!fname || !vm_obj_field_get(vm, obj_ref, fname, &value)) {
                    memset(&value, 0, sizeof(value));
                    value.kind = DV_KIND_VOID;
                }
                uint32_t raw = value.kind == DV_KIND_VOID ? 0 : value_bits32(&value);
                switch (op) {
                    case 0x52: reg_set(&f, a, raw); break;
                    case 0x53: {
                        uint32_t lo = 0, hi = 0;
                        if (value.kind != DV_KIND_VOID) value_bits64(&value, &lo, &hi);
                        reg_set(&f, a, lo);
                        reg_set(&f, a + 1, hi);
                        break;
                    }
                    case 0x54: reg_set(&f, a, value.kind == DV_KIND_OBJECT ? value.ref : 0); break;
                    case 0x55: reg_set(&f, a, raw != 0 ? 1 : 0); break;
                    case 0x56: reg_set(&f, a, (uint32_t)(int32_t)(int8_t)(raw & 0xff)); break;
                    case 0x57: reg_set(&f, a, raw & 0xffff); break;
                    case 0x58: reg_set(&f, a, (uint32_t)(int32_t)(int16_t)(raw & 0xffff)); break;
                    default: break;
                }
                next = cur + 2;
                break;
            }
            case 0x59: case 0x5a: case 0x5b: case 0x5c: case 0x5d: case 0x5e: case 0x5f: {
                /* iput* 22c */
                uint32_t a = (unit >> 8) & 0xf, b = (unit >> 12) & 0xf;
                uint32_t fidx = insn_at(&f, cur + 1);
                const char *fname = dex_field_name(f.dex, fidx);
                const char *ftype = dex_field_type_desc(f.dex, fidx);
                uint32_t obj_ref = reg_get(&f, b);
                if (obj_ref == 0 || !vm_heap_get(vm, obj_ref)) RAISE_AND_MAYBE_CATCH("NullPointerException");
                if (!fname) RAISE_AND_MAYBE_CATCH("Champ Dalvik introuvable.");
                dv_value val;
                memset(&val, 0, sizeof(val));
                uint32_t raw = reg_get(&f, a);
                switch (op) {
                    case 0x59: {
                        char t = ftype ? ftype[0] : 'I';
                        switch (t) {
                            case 'F': val.kind = DV_KIND_FLOAT; val.f = bits_float(raw); break;
                            case 'Z': val.kind = DV_KIND_BOOLEAN; val.i = raw != 0 ? 1 : 0; val.j = val.i; break;
                            case 'B': val.kind = DV_KIND_BYTE; val.i = (int8_t)(raw & 0xff); val.j = val.i; break;
                            case 'C': val.kind = DV_KIND_CHAR; val.i = (int32_t)(raw & 0xffff); val.j = val.i; break;
                            case 'S': val.kind = DV_KIND_SHORT; val.i = (int16_t)(raw & 0xffff); val.j = val.i; break;
                            default: val.kind = DV_KIND_INT; val.i = (int32_t)raw; val.j = (int32_t)raw; break;
                        }
                        break;
                    }
                    case 0x5a: {
                        uint64_t bits = reg_get_wide(&f, a);
                        if (ftype && ftype[0] == 'D') { val.kind = DV_KIND_DOUBLE; val.d = bits_double(bits); }
                        else { val.kind = DV_KIND_LONG; val.j = (int64_t)bits; }
                        break;
                    }
                    case 0x5b: val.kind = DV_KIND_OBJECT; val.ref = raw; break;
                    case 0x5c: val.kind = DV_KIND_BOOLEAN; val.i = raw != 0 ? 1 : 0; val.j = val.i; break;
                    case 0x5d: val.kind = DV_KIND_BYTE; val.i = (int8_t)(raw & 0xff); val.j = val.i; break;
                    case 0x5e: val.kind = DV_KIND_CHAR; val.i = (int32_t)(raw & 0xffff); val.j = val.i; break;
                    case 0x5f: val.kind = DV_KIND_SHORT; val.i = (int16_t)(raw & 0xffff); val.j = val.i; break;
                    default: break;
                }
                vm_obj_field_set(vm, obj_ref, fname, val);
                next = cur + 2;
                break;
            }
            case 0x60: case 0x61: case 0x62: case 0x63: case 0x64: case 0x65: case 0x66: {
                /* sget* 21c */
                uint32_t a = unit >> 8;
                uint32_t fidx = insn_at(&f, cur + 1);
                const char *fclass = dex_field_class_desc(f.dex, fidx);
                const char *fname = dex_field_name(f.dex, fidx);
                const char *ftype = dex_field_type_desc(f.dex, fidx);
                if (!fclass || !fname) RAISE_AND_MAYBE_CATCH("Champ statique Dalvik introuvable.");
                dv_value value;
                int rc = vm_static_get(vm, fclass, fname, ftype, &value);
                if (rc != DV_OK) PROPAGATE_EXCEPTION();
                uint32_t raw = value.kind == DV_KIND_VOID ? 0 : value_bits32(&value);
                switch (op) {
                    case 0x60: reg_set(&f, a, raw); break;
                    case 0x61: {
                        uint32_t lo = 0, hi = 0;
                        if (value.kind != DV_KIND_VOID) value_bits64(&value, &lo, &hi);
                        reg_set(&f, a, lo);
                        reg_set(&f, a + 1, hi);
                        break;
                    }
                    case 0x62: reg_set(&f, a, value.kind == DV_KIND_OBJECT ? value.ref : 0); break;
                    case 0x63: reg_set(&f, a, raw != 0 ? 1 : 0); break;
                    case 0x64: reg_set(&f, a, (uint32_t)(int32_t)(int8_t)(raw & 0xff)); break;
                    case 0x65: reg_set(&f, a, raw & 0xffff); break;
                    case 0x66: reg_set(&f, a, (uint32_t)(int32_t)(int16_t)(raw & 0xffff)); break;
                    default: break;
                }
                next = cur + 2;
                break;
            }
            case 0x67: case 0x68: case 0x69: case 0x6a: case 0x6b: case 0x6c: case 0x6d: {
                /* sput* 21c */
                uint32_t a = unit >> 8;
                uint32_t fidx = insn_at(&f, cur + 1);
                const char *fclass = dex_field_class_desc(f.dex, fidx);
                const char *fname = dex_field_name(f.dex, fidx);
                const char *ftype = dex_field_type_desc(f.dex, fidx);
                if (!fclass || !fname) RAISE_AND_MAYBE_CATCH("Champ statique Dalvik introuvable.");
                dv_value val;
                memset(&val, 0, sizeof(val));
                uint32_t raw = reg_get(&f, a);
                switch (op) {
                    case 0x67: {
                        char t = ftype ? ftype[0] : 'I';
                        switch (t) {
                            case 'F': val.kind = DV_KIND_FLOAT; val.f = bits_float(raw); break;
                            case 'Z': val.kind = DV_KIND_BOOLEAN; val.i = raw != 0 ? 1 : 0; val.j = val.i; break;
                            case 'B': val.kind = DV_KIND_BYTE; val.i = (int8_t)(raw & 0xff); val.j = val.i; break;
                            case 'C': val.kind = DV_KIND_CHAR; val.i = (int32_t)(raw & 0xffff); val.j = val.i; break;
                            case 'S': val.kind = DV_KIND_SHORT; val.i = (int16_t)(raw & 0xffff); val.j = val.i; break;
                            default: val.kind = DV_KIND_INT; val.i = (int32_t)raw; val.j = (int32_t)raw; break;
                        }
                        break;
                    }
                    case 0x68: {
                        uint64_t bits = reg_get_wide(&f, a);
                        if (ftype && ftype[0] == 'D') { val.kind = DV_KIND_DOUBLE; val.d = bits_double(bits); }
                        else { val.kind = DV_KIND_LONG; val.j = (int64_t)bits; }
                        break;
                    }
                    case 0x69: val.kind = DV_KIND_OBJECT; val.ref = raw; break;
                    case 0x6a: val.kind = DV_KIND_BOOLEAN; val.i = raw != 0 ? 1 : 0; val.j = val.i; break;
                    case 0x6b: val.kind = DV_KIND_BYTE; val.i = (int8_t)(raw & 0xff); val.j = val.i; break;
                    case 0x6c: val.kind = DV_KIND_CHAR; val.i = (int32_t)(raw & 0xffff); val.j = val.i; break;
                    case 0x6d: val.kind = DV_KIND_SHORT; val.i = (int16_t)(raw & 0xffff); val.j = val.i; break;
                    default: break;
                }
                int rc = vm_static_set(vm, fclass, fname, ftype, val);
                if (rc != DV_OK) PROPAGATE_EXCEPTION();
                next = cur + 2;
                break;
            }
            case 0x6e: case 0x6f: case 0x70: case 0x71: case 0x72:
            case 0x74: case 0x75: case 0x76: case 0x77: case 0x78: {
                /* invoke-* */
                int range = (op >= 0x74);
                int kind_code = range ? (int)(op - 0x74) : (int)(op - 0x6e);
                /* 0 virtual, 1 super, 2 direct, 3 static, 4 interface */
                uint32_t invoke_method_idx = insn_at(&f, cur + 1);
                uint32_t slots[256];
                uint32_t count = 0;
                if (range) {
                    count = unit >> 8;
                    uint32_t first = insn_at(&f, cur + 2);
                    if (count > 255) count = 255;
                    for (uint32_t i = 0; i < count; i++) slots[i] = first + i;
                } else {
                    count = (unit >> 12) & 0xf;
                    uint16_t regs_unit = insn_at(&f, cur + 2);
                    slots[0] = regs_unit & 0xf;
                    slots[1] = (regs_unit >> 4) & 0xf;
                    slots[2] = (regs_unit >> 8) & 0xf;
                    slots[3] = (regs_unit >> 12) & 0xf;
                    slots[4] = (unit >> 8) & 0xf;
                }
                next = cur + 3;
                const char *mclass = dex_method_class_desc(f.dex, invoke_method_idx);
                const char *mname = dex_method_name(f.dex, invoke_method_idx);
                const char *msig = dex_method_signature(f.dex, invoke_method_idx);
                uint32_t mproto = dex_method_proto_idx(f.dex, invoke_method_idx);
                if (!mclass || !mname || !msig) RAISE_AND_MAYBE_CATCH("Methode Dalvik introuvable.");
                int invoke_is_static = (kind_code == 3);
                if (!invoke_is_static && count == 0) RAISE_AND_MAYBE_CATCH("Appel Dalvik sans recepteur.");
                int pcount = dex_proto_param_count(f.dex, mproto);
                dv_value *call_args = NULL;
                int call_argc = 0;
                if (pcount > 0) {
                    call_args = (dv_value *)calloc((size_t)pcount, sizeof(dv_value));
                    if (!call_args) RAISE_AND_MAYBE_CATCH("OutOfMemoryError");
                    if (decode_call_args(&f, mproto, slots, (int)count, invoke_is_static ? 0 : 1,
                                         call_args, &call_argc) != 0) {
                        free(call_args);
                        PROPAGATE_EXCEPTION();
                    }
                }
                uint32_t recv = invoke_is_static ? 0 : reg_get(&f, slots[0]);
                if (!invoke_is_static && recv == 0) {
                    free(call_args);
                    RAISE_AND_MAYBE_CATCH("NullPointerException");
                }
                const char *start_class = NULL;
                if (kind_code == 3 || kind_code == 2) {
                    start_class = mclass;
                } else if (kind_code == 1) {
                    /* invoke-super: when the referenced method belongs to an interface (default
                     * method), resolve inside that interface; otherwise start at the superclass
                     * of the class that declares the currently executing method. */
                    const char *sup = NULL;
                    dv_dex *cdex = NULL;
                    dv_dex *mdex = NULL;
                    int cidx = -1;
                    int mcidx = -1;
                    int target_is_interface =
                        vm_find_class_desc(vm, mclass, &mdex, &mcidx) &&
                        (dex_class_flags(mdex, mcidx) & DV_ACC_INTERFACE);
                    if (target_is_interface) {
                        start_class = mclass;
                    } else if (vm_find_class_desc(vm, f.declaring_class, &cdex, &cidx)) {
                        sup = dex_class_super_desc(cdex, cidx);
                        if (dex_class_flags(cdex, cidx) & DV_ACC_INTERFACE) {
                            start_class = mclass;
                        } else {
                            start_class = sup ? sup : mclass;
                        }
                    } else {
                        start_class = mclass;
                    }
                } else {
                    start_class = dv_ref_class(vm, recv);
                }
                if (!start_class) {
                    free(call_args);
                    RAISE_AND_MAYBE_CATCH("Methode Dalvik introuvable.");
                }
                dv_value call_out;
                memset(&call_out, 0, sizeof(call_out));
                call_out.kind = DV_KIND_VOID;
                int rc = vm_invoke_dispatch(vm, start_class, mname, msig, recv, call_args,
                                            call_argc, &call_out);
                free(call_args);
                if (rc != DV_OK) {
                    PROPAGATE_EXCEPTION();
                }
                set_result_value(&f, &call_out);
                break;
            }
            case 0x7b: case 0x7c: case 0x7d: case 0x7e: case 0x7f: case 0x80:
            case 0x81: case 0x82: case 0x83: case 0x84: case 0x85: case 0x86:
            case 0x87: case 0x88: case 0x89: case 0x8a: case 0x8b: case 0x8c:
            case 0x8d: case 0x8e: case 0x8f: {
                uint32_t a = (unit >> 8) & 0xf, b = (unit >> 12) & 0xf;
                exec_unary(&f, op, a, b);
                break;
            }
            case 0x90: case 0x91: case 0x92: case 0x93: case 0x94: case 0x95:
            case 0x96: case 0x97: case 0x98: case 0x99: case 0x9a: case 0x9b:
            case 0x9c: case 0x9d: case 0x9e: case 0x9f: case 0xa0: case 0xa1:
            case 0xa2: case 0xa3: case 0xa4: case 0xa5: case 0xa6: case 0xa7:
            case 0xa8: case 0xa9: case 0xaa: case 0xab: case 0xac: case 0xad:
            case 0xae: case 0xaf: {
                uint32_t a = unit >> 8, b = insn_at(&f, cur + 1) & 0xff,
                         c = insn_at(&f, cur + 1) >> 8;
                int rc = exec_binary(&f, (int)(op - 0x90), a, b, c);
                if (rc != 0) PROPAGATE_EXCEPTION();
                next = cur + 2;
                break;
            }
            case 0xb0: case 0xb1: case 0xb2: case 0xb3: case 0xb4: case 0xb5:
            case 0xb6: case 0xb7: case 0xb8: case 0xb9: case 0xba: case 0xbb:
            case 0xbc: case 0xbd: case 0xbe: case 0xbf: case 0xc0: case 0xc1:
            case 0xc2: case 0xc3: case 0xc4: case 0xc5: case 0xc6: case 0xc7:
            case 0xc8: case 0xc9: case 0xca: case 0xcb: case 0xcc: case 0xcd:
            case 0xce: case 0xcf: {
                uint32_t a = (unit >> 8) & 0xf, b = (unit >> 12) & 0xf;
                int rc = exec_binary(&f, (int)(op - 0xb0), a, a, b);
                if (rc != 0) PROPAGATE_EXCEPTION();
                break;
            }
            case 0xd0: case 0xd1: case 0xd2: case 0xd3: case 0xd4: case 0xd5:
            case 0xd6: case 0xd7: {
                uint32_t a = (unit >> 8) & 0xf, b = (unit >> 12) & 0xf;
                int32_t lit = sext16(insn_at(&f, cur + 1));
                if (exec_lit(&f, (int)(op - 0xd0), a, b, lit) != 0) PROPAGATE_EXCEPTION();
                next = cur + 2;
                break;
            }
            case 0xd8: case 0xd9: case 0xda: case 0xdb: case 0xdc: case 0xdd:
            case 0xde: case 0xdf: case 0xe0: case 0xe1: case 0xe2: {
                uint32_t a = unit >> 8;
                uint16_t second = insn_at(&f, cur + 1);
                uint32_t b = second & 0xff;
                int32_t lit = sext8(second >> 8);
                if (exec_lit(&f, (int)(op - 0xd8), a, b, lit) != 0) PROPAGATE_EXCEPTION();
                next = cur + 2;
                break;
            }
            default:
                RAISE_AND_MAYBE_CATCH("Opcode Dalvik non pris en charge : 0x%02x", op);
        }

        pc = next;
    loop_continue:
        ;
    }

#undef RAISE_AND_MAYBE_CATCH
#undef PROPAGATE_EXCEPTION
}
