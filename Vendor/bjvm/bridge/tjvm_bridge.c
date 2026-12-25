/*
 * Tachianime bjvm bridge implementation.
 *
 * Compiled together with the vendored bjvm sources (see UPSTREAM.md). The
 * bridge intentionally exposes a tiny API surface built on the public bjvm
 * headers: VM lifecycle, class definition, method invocation, strings,
 * fields, arrays and native method registration.
 */
#include "tjvm_bridge.h"

#include <bjvm.h>
#include <arrays.h>
#include <cached_classdescs.h>
#include <classfile.h>
#include <exceptions.h>
#include <objects.h>
#include <roundrobin_scheduler.h>
#include <util.h>

#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef struct tjvm_native_record {
    char *class_name;
    char *method_name;
    char *descriptor;
    tjvm_native_handler handler;
    void *ctx;
    struct tjvm_native_record *next;
} tjvm_native_record;

struct tjvm_vm {
    vm *jvm;
    vm_thread *thread;
    rr_scheduler *scheduler;
    pthread_mutex_t lock;
    tjvm_native_record *natives;
    struct tjvm_vm *next;
};

static pthread_mutex_t tjvm_registry_lock = PTHREAD_MUTEX_INITIALIZER;
static tjvm_vm *tjvm_registry_head = NULL;

/* ------------------------------------------------------------------------- */
/* Small helpers                                                             */
/* ------------------------------------------------------------------------- */

static void tjvm_set_err(char *err, size_t err_len, const char *fmt, ...) {
    if (!err || err_len == 0)
        return;
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(err, err_len, fmt, ap);
    va_end(ap);
}

static slice tjvm_slice(const char *text) {
    slice s;
    s.chars = (char *)text;
    s.len = text ? (u32)strlen(text) : 0;
    return s;
}

static char *tjvm_slice_dup(slice s) {
    char *out = (char *)malloc((size_t)s.len + 1);
    if (!out)
        return NULL;
    if (s.len > 0)
        memcpy(out, s.chars, s.len);
    out[s.len] = '\0';
    return out;
}

static int tjvm_slice_equals_cstr(slice s, const char *cstr) {
    size_t len = strlen(cstr);
    return (size_t)s.len == len && memcmp(s.chars, cstr, len) == 0;
}

static handle *tjvm_handle_of(tjvm_object *obj) { return (handle *)(void *)obj; }

static obj_header *tjvm_obj_header(tjvm_object *obj) {
    if (!obj)
        return NULL;
    return tjvm_handle_of(obj)->obj;
}

static tjvm_object *tjvm_wrap_object(vm_thread *thread, obj_header *obj) {
    if (!obj)
        return NULL;
    handle *h = make_handle(thread, obj);
    if (!h || !h->obj)
        return NULL;
    return (tjvm_object *)(void *)h;
}

static tjvm_vm *tjvm_find_by_jvm(vm *jvm) {
    pthread_mutex_lock(&tjvm_registry_lock);
    tjvm_vm *found = NULL;
    for (tjvm_vm *it = tjvm_registry_head; it; it = it->next) {
        if (it->jvm == jvm) {
            found = it;
            break;
        }
    }
    pthread_mutex_unlock(&tjvm_registry_lock);
    return found;
}

static void tjvm_registry_add(tjvm_vm *bvm) {
    pthread_mutex_lock(&tjvm_registry_lock);
    bvm->next = tjvm_registry_head;
    tjvm_registry_head = bvm;
    pthread_mutex_unlock(&tjvm_registry_lock);
}

static void tjvm_registry_remove(tjvm_vm *bvm) {
    pthread_mutex_lock(&tjvm_registry_lock);
    tjvm_vm **cursor = &tjvm_registry_head;
    while (*cursor) {
        if (*cursor == bvm) {
            *cursor = bvm->next;
            break;
        }
        cursor = &(*cursor)->next;
    }
    pthread_mutex_unlock(&tjvm_registry_lock);
}

/* ------------------------------------------------------------------------- */
/* Exceptions                                                                */
/* ------------------------------------------------------------------------- */

/* Implemented in Vendor/bjvm/vm/bjvm.c: returns the internal name of the class
 * whose <clinit> failed for a recorded throwable. */
int bjvm_clinit_failure_class_name(obj_header *exception, char *out, size_t out_len);

#define TJVM_MAX_EXCEPTION_CHAIN 16

typedef struct tjvm_err_writer {
    char *buf;
    size_t len;
    size_t cap;
} tjvm_err_writer;

static void tjvm_w_append(tjvm_err_writer *w, const char *text, size_t text_len) {
    if (!w || !w->buf || w->cap == 0 || !text || text_len == 0)
        return;
    if (w->len >= w->cap - 1)
        return;
    size_t room = w->cap - 1 - w->len;
    size_t copy = text_len < room ? text_len : room;
    memcpy(w->buf + w->len, text, copy);
    w->len += copy;
    w->buf[w->len] = '\0';
}

static void tjvm_w_append_cstr(tjvm_err_writer *w, const char *text) {
    if (text)
        tjvm_w_append(w, text, strlen(text));
}

static void tjvm_w_appendf(tjvm_err_writer *w, const char *fmt, ...) {
    if (!w || !w->buf || w->cap == 0 || w->len >= w->cap - 1)
        return;
    va_list ap;
    va_start(ap, fmt);
    int written = vsnprintf(w->buf + w->len, w->cap - w->len, fmt, ap);
    va_end(ap);
    if (written < 0)
        return;
    if ((size_t)written >= w->cap - w->len)
        w->len = w->cap - 1;
    else
        w->len += (size_t)written;
}

static void tjvm_dotted_slice(slice name, char *out, size_t out_len) {
    if (!out || out_len == 0)
        return;
    size_t j = 0;
    for (size_t i = 0; i < name.len && j + 1 < out_len; i++) {
        char c = name.chars[i];
        out[j++] = c == '/' ? '.' : c;
    }
    out[j] = '\0';
}

static void tjvm_dotted_cstr(const char *src, char *out, size_t out_len) {
    if (!out || out_len == 0)
        return;
    size_t j = 0;
    if (src) {
        for (size_t i = 0; src[i] && j + 1 < out_len; i++)
            out[j++] = src[i] == '/' ? '.' : src[i];
    }
    out[j] = '\0';
}

static int tjvm_java_string_copy(vm_thread *thr, obj_header *obj, char *out, size_t out_len) {
    if (!out || out_len == 0)
        return 0;
    out[0] = '\0';
    if (!obj || !obj->descriptor)
        return 0;
    if (!utf8_equals_utf8(obj->descriptor->name, STR("java/lang/String")))
        return 0;
    heap_string text = {0};
    if (read_string_to_utf8(thr, &text, obj) != 0) {
        if (thr->current_exception)
            thr->current_exception = NULL;
        return 0;
    }
    size_t copy = text.len < out_len - 1 ? text.len : out_len - 1;
    if (copy > 0)
        memcpy(out, text.chars, copy);
    out[copy] = '\0';
    free_heap_str(text);
    return 1;
}

/* Calls a zero-argument method on `receiver` through the interpreter. Any
 * exception raised by the probe itself is swallowed (and cleared) so error
 * reporting can never fail because of a broken toString/getCause override. */
static int tjvm_invoke_noarg(vm_thread *thr, obj_header *receiver, const char *name, const char *descriptor,
                             stack_value *out) {
    if (out)
        memset(out, 0, sizeof(*out));
    if (!thr || !receiver || !receiver->descriptor)
        return 0;
    if (receiver->descriptor->kind != CD_KIND_ORDINARY)
        return 0;
    if (receiver->descriptor->state < CD_STATE_LINKED)
        return 0;
    if (thr->current_exception)
        thr->current_exception = NULL;
    cp_method *method = method_lookup(receiver->descriptor, tjvm_slice(name), tjvm_slice(descriptor), true, true);
    if (!method || !method->descriptor || method->descriptor->args_count != 0)
        return 0;
    if (!method->my_class || method->my_class->state != CD_STATE_INITIALIZED)
        return 0;
    stack_value args[1];
    stack_value *arg_ptr = NULL;
    if (!(method->access_flags & ACCESS_STATIC)) {
        args[0].obj = receiver;
        arg_ptr = args;
    }
    stack_value result = call_interpreter_synchronous(thr, method, arg_ptr);
    if (thr->current_exception) {
        thr->current_exception = NULL;
        return 0;
    }
    if (out)
        *out = result;
    return 1;
}

static int tjvm_call_string_noarg(vm_thread *thr, obj_header *receiver, const char *name, const char *descriptor,
                                  char *out, size_t out_len) {
    if (!out || out_len == 0)
        return 0;
    out[0] = '\0';
    stack_value result;
    if (!tjvm_invoke_noarg(thr, receiver, name, descriptor, &result))
        return 0;
    if (!result.obj)
        return 0;
    return tjvm_java_string_copy(thr, result.obj, out, out_len);
}

static obj_header *tjvm_read_ref_field(obj_header *obj, const char *name, const char *descriptor) {
    if (!obj || !obj->descriptor)
        return NULL;
    if (obj->descriptor->kind != CD_KIND_ORDINARY)
        return NULL;
    if (obj->descriptor->state < CD_STATE_LINKED)
        return NULL;
    cp_field *field = field_lookup(obj->descriptor, tjvm_slice(name), tjvm_slice(descriptor));
    if (!field)
        return NULL;
    if (field->parsed_descriptor.repr_kind != TYPE_KIND_REFERENCE)
        return NULL;
    stack_value value = get_field(obj, field);
    return value.obj;
}

static int tjvm_is_eiie(vm_thread *thr, obj_header *throwable) {
    if (!throwable || !throwable->descriptor)
        return 0;
    if (utf8_equals_utf8(throwable->descriptor->name, STR("java/lang/ExceptionInInitializerError")))
        return 1;
    if (!thr || !thr->vm || !thr->vm->_cached_classdescs)
        return 0;
    classdesc *eiie = cached_classes(thr->vm)->exception_in_initializer_error;
    if (!eiie || eiie->state < CD_STATE_LINKED || throwable->descriptor->state < CD_STATE_LINKED)
        return 0;
    return instanceof(throwable->descriptor, eiie) ? 1 : 0;
}

static obj_header *tjvm_get_throwable_cause(vm_thread *thr, obj_header *throwable, int is_eiie) {
    if (!throwable)
        return NULL;
    stack_value result;
    obj_header *cause = NULL;
    int queried = tjvm_invoke_noarg(thr, throwable, "getCause", "()Ljava/lang/Throwable;", &result);
    if (queried && result.obj)
        cause = result.obj;

    /* ExceptionInInitializerError: legacy `exception` field / getException(). */
    if (!cause && is_eiie) {
        if (tjvm_invoke_noarg(thr, throwable, "getException", "()Ljava/lang/Throwable;", &result) && result.obj)
            cause = result.obj;
        if (!cause)
            cause = tjvm_read_ref_field(throwable, "exception", "Ljava/lang/Throwable;");
    }

    /* InvocationTargetException: getTarget()/getTargetException()/target field. */
    if (!cause) {
        if (tjvm_invoke_noarg(thr, throwable, "getTarget", "()Ljava/lang/Throwable;", &result) && result.obj)
            cause = result.obj;
        else if (tjvm_invoke_noarg(thr, throwable, "getTargetException", "()Ljava/lang/Throwable;", &result) &&
                 result.obj)
            cause = result.obj;
        if (!cause)
            cause = tjvm_read_ref_field(throwable, "target", "Ljava/lang/Throwable;");
    }

    /* If getCause() itself was unavailable, read the Throwable.cause field. */
    if (!cause && !queried)
        cause = tjvm_read_ref_field(throwable, "cause", "Ljava/lang/Throwable;");
    if (cause == throwable)
        cause = NULL;
    return cause;
}

/* Formats one java.lang.StackTraceElement from its fields. Going through the
 * element's toString() is avoided on purpose: it pulls in optional module
 * metadata helpers that are not required for a useful diagnostic trace. */
static void tjvm_append_stack_element(tjvm_err_writer *w, vm_thread *thr, obj_header *element) {
    if (!element || !element->descriptor)
        return;
    char declaring[256] = {0}, method[256] = {0}, file[256] = {0};
    obj_header *decl_obj = tjvm_read_ref_field(element, "declaringClass", "Ljava/lang/String;");
    obj_header *meth_obj = tjvm_read_ref_field(element, "methodName", "Ljava/lang/String;");
    obj_header *file_obj = tjvm_read_ref_field(element, "fileName", "Ljava/lang/String;");
    tjvm_java_string_copy(thr, decl_obj, declaring, sizeof(declaring));
    tjvm_java_string_copy(thr, meth_obj, method, sizeof(method));
    tjvm_java_string_copy(thr, file_obj, file, sizeof(file));
    int line = -1;
    if (element->descriptor->state >= CD_STATE_LINKED) {
        cp_field *line_field = field_lookup(element->descriptor, STR("lineNumber"), STR("I"));
        if (line_field && line_field->parsed_descriptor.repr_kind != TYPE_KIND_REFERENCE) {
            stack_value value = get_field(element, line_field);
            line = value.i;
        }
    }
    char line_text[1024];
    line_text[0] = '\0';
    if (method[0]) {
        char dotted[256];
        tjvm_dotted_cstr(declaring, dotted, sizeof(dotted));
        if (dotted[0] && file[0] && line >= 0)
            snprintf(line_text, sizeof(line_text), "%s.%s(%s:%d)", dotted, method, file, line);
        else if (dotted[0] && file[0])
            snprintf(line_text, sizeof(line_text), "%s.%s(%s)", dotted, method, file);
        else if (dotted[0])
            snprintf(line_text, sizeof(line_text), "%s.%s(Unknown Source)", dotted, method);
        else
            snprintf(line_text, sizeof(line_text), "%s(Unknown Source)", method);
    } else if (!tjvm_call_string_noarg(thr, element, "toString", "()Ljava/lang/String;", line_text,
                                       sizeof(line_text))) {
        return;
    }
    if (line_text[0])
        tjvm_w_appendf(w, "\n    at %s", line_text);
}

static void tjvm_append_stack_trace(tjvm_err_writer *w, vm_thread *thr, obj_header *throwable) {
    /* Throwable.backtrace (filled by fillInStackTrace) already holds the
     * StackTraceElement[] captured when the exception was created. Reading it
     * directly does not depend on Throwable.getStackTrace()'s reflection and
     * module helpers. */
    obj_header *array = tjvm_read_ref_field(throwable, "backtrace", "Ljava/lang/Object;");
    if (!array || !array->descriptor || array->descriptor->kind != CD_KIND_ORDINARY_ARRAY) {
        stack_value result;
        if (!tjvm_invoke_noarg(thr, throwable, "getStackTrace", "()[Ljava/lang/StackTraceElement;", &result))
            return;
        array = result.obj;
    }
    if (!array || !array->descriptor || array->descriptor->kind != CD_KIND_ORDINARY_ARRAY)
        return;
    handle *array_handle = make_handle(thr, array);
    int count = ArrayLength(array);
    int limit = count > 96 ? 96 : count;
    for (int i = 0; i < limit; i++) {
        obj_header *element = ((obj_header **)ArrayData(array))[i];
        tjvm_append_stack_element(w, thr, element);
        if (thr->current_exception)
            thr->current_exception = NULL;
    }
    if (count > limit)
        tjvm_w_appendf(w, "\n    ... %d more", count - limit);
    drop_handle(thr, array_handle);
}

static void tjvm_append_throwable_summary(tjvm_err_writer *w, vm_thread *thr, obj_header *throwable, int is_eiie,
                                          const char *clinit_class) {
    char class_buf[256];
    tjvm_dotted_slice(throwable && throwable->descriptor ? throwable->descriptor->name : (slice){0}, class_buf,
                      sizeof(class_buf));
    char text[1024];
    if (is_eiie) {
        tjvm_w_append_cstr(w, "ExceptionInInitializerError");
        if (clinit_class && clinit_class[0])
            tjvm_w_appendf(w, " dans %s", clinit_class);
        if (tjvm_call_string_noarg(thr, throwable, "getMessage", "()Ljava/lang/String;", text, sizeof(text)) && text[0])
            tjvm_w_appendf(w, ": %s", text);
        return;
    }
    int wrote = 0;
    if (tjvm_call_string_noarg(thr, throwable, "toString", "()Ljava/lang/String;", text, sizeof(text)) && text[0]) {
        tjvm_w_append_cstr(w, text);
        wrote = 1;
    }
    if (!wrote) {
        tjvm_w_append_cstr(w, class_buf[0] ? class_buf : "java.lang.Throwable");
        if (tjvm_call_string_noarg(thr, throwable, "getMessage", "()Ljava/lang/String;", text, sizeof(text)) && text[0])
            tjvm_w_appendf(w, ": %s", text);
    }
    if (clinit_class && clinit_class[0])
        tjvm_w_appendf(w, " (classe en échec : %s)", clinit_class);
}

static void tjvm_clinit_class_for(obj_header *throwable, char *out, size_t out_len) {
    if (!out || out_len == 0)
        return;
    out[0] = '\0';
    char raw[256] = {0};
    if (bjvm_clinit_failure_class_name(throwable, raw, sizeof(raw)))
        tjvm_dotted_cstr(raw, out, out_len);
}

/* Extracts and clears the pending Java exception into `err`. Returns 1 when an
 * exception was pending. Recursively unwraps the whole cause chain
 * (ExceptionInInitializerError, InvocationTargetException, getCause()) and
 * includes each throwable's JVM stack trace. Caller holds the bridge lock. */
static int tjvm_take_exception(tjvm_vm *bvm, char *err, size_t err_len) {
    vm_thread *thr = bvm->thread;
    obj_header *ex = thr->current_exception;
    if (!ex)
        return 0;
    thr->current_exception = NULL;
    if (err && err_len > 0)
        err[0] = '\0';

    obj_header *chain[TJVM_MAX_EXCEPTION_CHAIN + 1] = {0};
    handle *handles[TJVM_MAX_EXCEPTION_CHAIN + 1] = {0};
    int chain_count = 1;
    chain[0] = ex;
    handles[0] = make_handle(thr, ex);

    for (int i = 0; i < TJVM_MAX_EXCEPTION_CHAIN; i++) {
        int is_eiie_cur = tjvm_is_eiie(thr, chain[i]);
        obj_header *cause = tjvm_get_throwable_cause(thr, chain[i], is_eiie_cur);
        if (thr->current_exception)
            thr->current_exception = NULL;
        if (!cause || cause == chain[i])
            break;
        int duplicate = 0;
        for (int j = 0; j <= i; j++) {
            if (chain[j] == cause) {
                duplicate = 1;
                break;
            }
        }
        if (duplicate)
            break;
        chain[chain_count] = cause;
        handles[chain_count] = make_handle(thr, cause);
        chain_count++;
    }

    tjvm_err_writer writer = {.buf = err, .len = 0, .cap = (err && err_len > 0) ? err_len : 0};

    int first_is_eiie = tjvm_is_eiie(thr, chain[0]);
    char clinit_first[256] = {0};
    tjvm_clinit_class_for(chain[0], clinit_first, sizeof(clinit_first));
    tjvm_append_throwable_summary(&writer, thr, chain[0], first_is_eiie, clinit_first);
    int next_index = 1;
    if (first_is_eiie && chain_count > 1) {
        /* Keep the compact form on one line:
         * ExceptionInInitializerError dans <Classe> -> Caused by: <Cause>: <Message> */
        int second_is_eiie = tjvm_is_eiie(thr, chain[1]);
        char clinit_second[256] = {0};
        tjvm_clinit_class_for(chain[1], clinit_second, sizeof(clinit_second));
        tjvm_w_append_cstr(&writer, " -> Caused by: ");
        tjvm_append_throwable_summary(&writer, thr, chain[1], second_is_eiie, clinit_second);
        tjvm_append_stack_trace(&writer, thr, chain[1]);
        next_index = 2;
    } else {
        tjvm_append_stack_trace(&writer, thr, chain[0]);
    }
    for (int i = next_index; i < chain_count; i++) {
        int is_eiie_cur = tjvm_is_eiie(thr, chain[i]);
        char clinit_cur[256] = {0};
        tjvm_clinit_class_for(chain[i], clinit_cur, sizeof(clinit_cur));
        tjvm_w_append_cstr(&writer, "\nCaused by: ");
        tjvm_append_throwable_summary(&writer, thr, chain[i], is_eiie_cur, clinit_cur);
        tjvm_append_stack_trace(&writer, thr, chain[i]);
    }

    if (err && err_len > 0 && writer.len == 0) {
        char class_buf[256];
        tjvm_dotted_slice(ex->descriptor ? ex->descriptor->name : (slice){0}, class_buf, sizeof(class_buf));
        tjvm_w_append_cstr(&writer, class_buf[0] ? class_buf : "java/lang/Throwable");
    }
    if (thr->current_exception)
        thr->current_exception = NULL;
    for (int i = chain_count - 1; i >= 0; i--)
        drop_handle(thr, handles[i]);
    return 1;
}

/* ------------------------------------------------------------------------- */
/* Class helpers                                                             */
/* ------------------------------------------------------------------------- */

static int tjvm_init_classdesc(tjvm_vm *bvm, classdesc *cd, char *err, size_t err_len);

/* Looks up and initializes an ordinary class. Caller holds the bridge lock.
 * Returns NULL and fills status/err on failure. */
static classdesc *tjvm_lookup_initialized(tjvm_vm *bvm, const char *class_name, int *out_status,
                                          char *err, size_t err_len) {
    vm_thread *thr = bvm->thread;
    slice name = tjvm_slice(class_name);
    classdesc *cd = bootstrap_lookup_class_impl(thr, name, false);
    if (!cd) {
        if (tjvm_take_exception(bvm, err, err_len)) {
            if (out_status)
                *out_status = TJVM_ERR_EXCEPTION;
            return NULL;
        }
        tjvm_set_err(err, err_len, "classe introuvable : %s", class_name);
        if (out_status)
            *out_status = TJVM_ERR_NOT_FOUND;
        return NULL;
    }
    int init_status = tjvm_init_classdesc(bvm, cd, err, err_len);
    if (init_status != TJVM_OK) {
        if (out_status)
            *out_status = init_status;
        return NULL;
    }
    return cd;
}


/* Initializes an already looked-up class descriptor. Caller holds the bridge lock. */
static int tjvm_init_classdesc(tjvm_vm *bvm, classdesc *cd, char *err, size_t err_len) {
    if (!cd)
        return TJVM_ERR_NOT_FOUND;
    if (cd->kind != CD_KIND_ORDINARY || cd->state >= CD_STATE_INITIALIZED)
        return TJVM_OK;
    vm_thread *thr = bvm->thread;
    initialize_class_t init = {.args = {thr, cd}};
    future_t fut = initialize_class(&init);
    if (fut.status != FUTURE_READY) {
        tjvm_set_err(err, err_len, "initialisation de classe suspendue");
        return TJVM_ERR_UNSUPPORTED;
    }
    if (thr->current_exception) {
        tjvm_take_exception(bvm, err, err_len);
        return TJVM_ERR_EXCEPTION;
    }
    return TJVM_OK;
}

/* ------------------------------------------------------------------------- */
/* Value conversion                                                          */
/* ------------------------------------------------------------------------- */

static int tjvm_kind_from_type_kind(type_kind kind) {
    switch (kind) {
    case TYPE_KIND_BOOLEAN: return TJVM_KIND_BOOLEAN;
    case TYPE_KIND_CHAR: return TJVM_KIND_CHAR;
    case TYPE_KIND_FLOAT: return TJVM_KIND_FLOAT;
    case TYPE_KIND_DOUBLE: return TJVM_KIND_DOUBLE;
    case TYPE_KIND_BYTE: return TJVM_KIND_BYTE;
    case TYPE_KIND_SHORT: return TJVM_KIND_SHORT;
    case TYPE_KIND_INT: return TJVM_KIND_INT;
    case TYPE_KIND_LONG: return TJVM_KIND_LONG;
    case TYPE_KIND_VOID: return TJVM_KIND_VOID;
    case TYPE_KIND_REFERENCE: return TJVM_KIND_OBJECT;
    }
    return TJVM_KIND_VOID;
}

static int tjvm_kind_from_descriptor(const char *descriptor) {
    if (!descriptor || !descriptor[0])
        return TJVM_KIND_VOID;
    switch (descriptor[0]) {
    case 'V': return TJVM_KIND_VOID;
    case 'I': return TJVM_KIND_INT;
    case 'J': return TJVM_KIND_LONG;
    case 'F': return TJVM_KIND_FLOAT;
    case 'D': return TJVM_KIND_DOUBLE;
    case 'Z': return TJVM_KIND_BOOLEAN;
    case 'B': return TJVM_KIND_BYTE;
    case 'C': return TJVM_KIND_CHAR;
    case 'S': return TJVM_KIND_SHORT;
    case 'L': return TJVM_KIND_OBJECT;
    case '[': return TJVM_KIND_OBJECT;
    default: return TJVM_KIND_OBJECT;
    }
}

static stack_value tjvm_to_stack_value(tjvm_vm *bvm, const tjvm_value *value, type_kind kind) {
    (void)bvm;
    stack_value out;
    memset(&out, 0, sizeof(out));
    if (!value)
        return out;
    if (kind == TYPE_KIND_REFERENCE) {
        out.obj = tjvm_obj_header(value->obj);
        return out;
    }
    switch (value->kind) {
    case TJVM_KIND_LONG: out.l = value->j; break;
    case TJVM_KIND_FLOAT: out.f = value->f; break;
    case TJVM_KIND_DOUBLE: out.d = value->d; break;
    case TJVM_KIND_OBJECT: out.obj = tjvm_obj_header(value->obj); break;
    default: out.i = value->i; break;
    }
    if (kind == TYPE_KIND_INT || kind == TYPE_KIND_BOOLEAN || kind == TYPE_KIND_BYTE ||
        kind == TYPE_KIND_CHAR || kind == TYPE_KIND_SHORT) {
        /* primitive integer values are kept in .i regardless of the source kind */
        out.i = value->kind == TJVM_KIND_LONG ? (s32)value->j : value->i;
    }
    return out;
}

static tjvm_value tjvm_from_stack_value(tjvm_vm *bvm, stack_value value, type_kind kind) {
    tjvm_value out;
    memset(&out, 0, sizeof(out));
    out.kind = tjvm_kind_from_type_kind(kind);
    switch (kind) {
    case TYPE_KIND_BOOLEAN:
    case TYPE_KIND_BYTE:
    case TYPE_KIND_CHAR:
    case TYPE_KIND_SHORT:
    case TYPE_KIND_INT:
        out.i = value.i;
        break;
    case TYPE_KIND_LONG:
        out.j = value.l;
        break;
    case TYPE_KIND_FLOAT:
        out.f = value.f;
        break;
    case TYPE_KIND_DOUBLE:
        out.d = value.d;
        break;
    case TYPE_KIND_REFERENCE:
        out.kind = TJVM_KIND_OBJECT;
        out.obj = tjvm_wrap_object(bvm->thread, value.obj);
        break;
    default:
        out.kind = TJVM_KIND_VOID;
        break;
    }
    return out;
}

/* ------------------------------------------------------------------------- */
/* Native methods                                                            */
/* ------------------------------------------------------------------------- */

static stack_value tjvm_native_trampoline(vm_thread *thread, handle *receiver, value *args, u8 argc);

static void tjvm_raise_runtime_locked(tjvm_vm *bvm, const char *message) {
    vm_thread *thr = bvm->thread;
    if (!message || !message[0])
        message = "Erreur native";

    slice runtime_name = STR("java/lang/RuntimeException");
    classdesc *runtime_class = NULL;
    if (!thr->current_exception)
        runtime_class = bootstrap_lookup_class_impl(thr, runtime_name, false);
    if (runtime_class && runtime_class->state < CD_STATE_INITIALIZED && !thr->current_exception) {
        initialize_class_t init = {.args = {thr, runtime_class}};
        future_t fut = initialize_class(&init);
        if (fut.status != FUTURE_READY || thr->current_exception) {
            thr->current_exception = NULL;
            runtime_class = NULL;
        }
    }
    if (runtime_class && runtime_class->state == CD_STATE_INITIALIZED) {
        raise_vm_exception(thr, runtime_name, tjvm_slice(message));
    } else {
        if (thr->current_exception)
            thr->current_exception = NULL;
        raise_vm_exception(thr, STR("java/lang/IllegalArgumentException"), tjvm_slice(message));
    }
}

static stack_value tjvm_native_trampoline(vm_thread *thread, handle *receiver, value *args, u8 argc) {
    tjvm_vm *bvm = tjvm_find_by_jvm(thread->vm);
    if (!bvm)
        return value_null();

    pthread_mutex_lock(&bvm->lock);

    stack_frame *frame = thread->stack.top;
    cp_method *method = frame ? frame->method : NULL;
    if (!method) {
        pthread_mutex_unlock(&bvm->lock);
        return value_null();
    }

    tjvm_native_record *record = NULL;
    for (tjvm_native_record *it = bvm->natives; it; it = it->next) {
        if (tjvm_slice_equals_cstr(method->my_class->name, it->class_name) &&
            tjvm_slice_equals_cstr(method->name, it->method_name) &&
            tjvm_slice_equals_cstr(method->unparsed_descriptor, it->descriptor)) {
            record = it;
            break;
        }
    }
    if (!record) {
        /* fall back to class-only lookup for handlers registered with an empty descriptor */
        for (tjvm_native_record *it = bvm->natives; it; it = it->next) {
            if (tjvm_slice_equals_cstr(method->my_class->name, it->class_name) &&
                tjvm_slice_equals_cstr(method->name, it->method_name) &&
                it->descriptor[0] == '\0') {
                record = it;
                break;
            }
        }
    }
    if (!record) {
        pthread_mutex_unlock(&bvm->lock);
        return value_null();
    }

    char *class_name = tjvm_slice_dup(method->my_class->name);
    char *method_name = tjvm_slice_dup(method->name);
    char *descriptor = tjvm_slice_dup(method->unparsed_descriptor);
    if (!class_name || !method_name || !descriptor) {
        free(class_name);
        free(method_name);
        free(descriptor);
        tjvm_raise_runtime_locked(bvm, "Mémoire insuffisante (bridge natif)");
        pthread_mutex_unlock(&bvm->lock);
        return value_null();
    }

    tjvm_object *receiver_obj = NULL;
    if (receiver && receiver->obj)
        receiver_obj = (tjvm_object *)(void *)receiver;

    tjvm_value *targs = NULL;
    if (argc > 0) {
        targs = (tjvm_value *)calloc(argc, sizeof(tjvm_value));
        if (!targs) {
            free(class_name);
            free(method_name);
            free(descriptor);
            tjvm_raise_runtime_locked(bvm, "Mémoire insuffisante (arguments natifs)");
            pthread_mutex_unlock(&bvm->lock);
            return value_null();
        }
        int arg_count = method->descriptor ? method->descriptor->args_count : 0;
        for (int i = 0; i < argc; i++) {
            type_kind tk = i < arg_count ? method->descriptor->args[i].repr_kind : TYPE_KIND_REFERENCE;
            if (tk == TYPE_KIND_REFERENCE) {
                targs[i].kind = TJVM_KIND_OBJECT;
                targs[i].obj = (args[i].handle && args[i].handle->obj) ? (tjvm_object *)(void *)args[i].handle : NULL;
            } else {
                targs[i].kind = tjvm_kind_from_type_kind(tk);
                switch (tk) {
                case TYPE_KIND_LONG: targs[i].j = args[i].l; break;
                case TYPE_KIND_FLOAT: targs[i].f = args[i].f; break;
                case TYPE_KIND_DOUBLE: targs[i].d = args[i].d; break;
                default: targs[i].i = args[i].i; break;
                }
            }
        }
    }

    tjvm_value result;
    memset(&result, 0, sizeof(result));
    char handler_err[2048];
    handler_err[0] = '\0';
    int rc = record->handler(record->ctx, bvm, class_name, method_name, descriptor, receiver_obj, targs,
                             (int)argc, &result, handler_err, sizeof(handler_err));

    free(targs);
    free(class_name);
    free(method_name);
    free(descriptor);

    stack_value ret;
    memset(&ret, 0, sizeof(ret));
    if (rc != TJVM_OK) {
        if (!thread->current_exception)
            tjvm_raise_runtime_locked(bvm, handler_err[0] ? handler_err : "Méthode native en échec");
        pthread_mutex_unlock(&bvm->lock);
        return ret;
    }

    switch (result.kind) {
    case TJVM_KIND_OBJECT:
        ret.obj = tjvm_obj_header(result.obj);
        break;
    case TJVM_KIND_LONG:
        ret.l = result.j;
        break;
    case TJVM_KIND_FLOAT:
        ret.f = result.f;
        break;
    case TJVM_KIND_DOUBLE:
        ret.d = result.d;
        break;
    case TJVM_KIND_INT:
    case TJVM_KIND_BOOLEAN:
    case TJVM_KIND_BYTE:
    case TJVM_KIND_CHAR:
    case TJVM_KIND_SHORT:
        ret.i = result.i;
        break;
    default:
        break;
    }
    pthread_mutex_unlock(&bvm->lock);
    return ret;
}

int tjvm_register_native(tjvm_vm *vm, const char *class_name, const char *method_name, const char *descriptor,
                         tjvm_native_handler handler, void *ctx, char *err, size_t err_len) {
    if (!vm || !class_name || !method_name || !descriptor || !handler) {
        tjvm_set_err(err, err_len, "paramètres natifs invalides");
        return TJVM_ERR_INVALID;
    }
    pthread_mutex_lock(&vm->lock);

    slice cls = tjvm_slice(class_name);
    classdesc *loaded = hash_table_lookup(&vm->jvm->bootstrap_classloader->loaded, cls.chars, (int)cls.len);
    if (loaded) {
        pthread_mutex_unlock(&vm->lock);
        tjvm_set_err(err, err_len, "classe déjà chargée avant l'enregistrement natif : %s", class_name);
        return TJVM_ERR_INVALID;
    }

    tjvm_native_record *record = (tjvm_native_record *)calloc(1, sizeof(tjvm_native_record));
    if (!record) {
        pthread_mutex_unlock(&vm->lock);
        tjvm_set_err(err, err_len, "mémoire insuffisante");
        return TJVM_ERR_OUT_OF_MEMORY;
    }
    record->class_name = strdup(class_name);
    record->method_name = strdup(method_name);
    record->descriptor = strdup(descriptor);
    record->handler = handler;
    record->ctx = ctx;
    if (!record->class_name || !record->method_name || !record->descriptor) {
        free(record->class_name);
        free(record->method_name);
        free(record->descriptor);
        free(record);
        pthread_mutex_unlock(&vm->lock);
        tjvm_set_err(err, err_len, "mémoire insuffisante");
        return TJVM_ERR_OUT_OF_MEMORY;
    }
    record->next = vm->natives;
    vm->natives = record;

    native_callback callback;
    memset(&callback, 0, sizeof(callback));
    callback.async_ctx_bytes = 0;
    callback.sync = tjvm_native_trampoline;
    register_native(vm->jvm, tjvm_slice(record->class_name), tjvm_slice(record->method_name),
                    tjvm_slice(record->descriptor), callback);

    pthread_mutex_unlock(&vm->lock);
    return TJVM_OK;
}

/* ------------------------------------------------------------------------- */
/* VM lifecycle                                                              */
/* ------------------------------------------------------------------------- */

tjvm_vm *tjvm_vm_create(const char *classpath, const char *runtime_classpath, size_t heap_size, char *err,
                        size_t err_len) {
    tjvm_vm *bvm = (tjvm_vm *)calloc(1, sizeof(tjvm_vm));
    if (!bvm) {
        tjvm_set_err(err, err_len, "mémoire insuffisante");
        return NULL;
    }

    pthread_mutexattr_t attr;
    pthread_mutexattr_init(&attr);
    pthread_mutexattr_settype(&attr, PTHREAD_MUTEX_RECURSIVE);
    pthread_mutex_init(&bvm->lock, &attr);
    pthread_mutexattr_destroy(&attr);

    vm_options options = default_vm_options();
    options.classpath = tjvm_slice(classpath ? classpath : "");
    options.runtime_classpath = tjvm_slice(runtime_classpath ? runtime_classpath : "");
    options.heap_size = heap_size ? heap_size : (size_t)64 << 20;
    options.read_stdin = NULL;
    options.poll_available_stdin = NULL;
    options.write_stdout = NULL;
    options.write_stderr = NULL;
    options.stdio_override_param = NULL;

    vm *jvm = create_vm(options);
    if (!jvm) {
        tjvm_set_err(err, err_len, "création de la VM bjvm impossible (classpath invalide)");
        pthread_mutex_destroy(&bvm->lock);
        free(bvm);
        return NULL;
    }
    bvm->jvm = jvm;

    rr_scheduler *scheduler = (rr_scheduler *)calloc(1, sizeof(rr_scheduler));
    if (!scheduler) {
        tjvm_set_err(err, err_len, "mémoire insuffisante");
        free_vm(jvm);
        pthread_mutex_destroy(&bvm->lock);
        free(bvm);
        return NULL;
    }
    rr_scheduler_init(scheduler, jvm);
    jvm->scheduler = scheduler;
    bvm->scheduler = scheduler;

    tjvm_registry_add(bvm);

    vm_thread *thread = create_main_thread(jvm, default_thread_options());
    if (!thread) {
        tjvm_set_err(err, err_len, "création du thread principal bjvm impossible");
        tjvm_registry_remove(bvm);
        rr_scheduler_uninit(scheduler);
        free(scheduler);
        free_vm(jvm);
        pthread_mutex_destroy(&bvm->lock);
        free(bvm);
        return NULL;
    }
    bvm->thread = thread;

    /* java.util.ArrayList.<clinit> creates EMPTY_ELEMENTDATA and
     * DEFAULTCAPACITY_EMPTY_ELEMENTDATA (Object[0]). Run it before any native
     * shim can allocate an ArrayList/subclass without invoking its constructor,
     * so those static arrays are never observed as null. */
    pthread_mutex_lock(&bvm->lock);
    int init_status = TJVM_OK;
    char init_err[256] = {0};
    classdesc *array_list = tjvm_lookup_initialized(bvm, "java/util/ArrayList", &init_status, init_err,
                                                    sizeof(init_err));
    if (array_list && bvm->thread->current_exception)
        tjvm_take_exception(bvm, init_err, sizeof(init_err));
    pthread_mutex_unlock(&bvm->lock);
    if (!array_list) {
        tjvm_set_err(err, err_len, "initialisation de java/util/ArrayList impossible : %s",
                     init_err[0] ? init_err : "erreur");
        tjvm_registry_remove(bvm);
        rr_scheduler_uninit(scheduler);
        free(scheduler);
        free_thread(thread);
        bvm->thread = NULL;
        bvm->scheduler = NULL;
        bvm->jvm = NULL;
        free_vm(jvm);
        pthread_mutex_destroy(&bvm->lock);
        free(bvm);
        return NULL;
    }
    return bvm;
}

void tjvm_vm_destroy(tjvm_vm *bvm) {
    if (!bvm)
        return;
    pthread_mutex_lock(&bvm->lock);
    tjvm_registry_remove(bvm);
    tjvm_native_record *record = bvm->natives;
    while (record) {
        tjvm_native_record *next = record->next;
        free(record->class_name);
        free(record->method_name);
        free(record->descriptor);
        free(record);
        record = next;
    }
    bvm->natives = NULL;
    if (bvm->jvm) {
        if (bvm->scheduler) {
            rr_scheduler_uninit(bvm->scheduler);
            free(bvm->scheduler);
            bvm->jvm->scheduler = NULL;
            bvm->scheduler = NULL;
        }
        if (bvm->thread) {
            free_thread(bvm->thread);
            bvm->thread = NULL;
        }
        free_vm(bvm->jvm);
        bvm->jvm = NULL;
    }
    pthread_mutex_unlock(&bvm->lock);
    pthread_mutex_destroy(&bvm->lock);
    free(bvm);
}

/* ------------------------------------------------------------------------- */
/* Classes                                                                   */
/* ------------------------------------------------------------------------- */

int tjvm_define_class(tjvm_vm *vm, const char *class_name, const uint8_t *bytes, size_t len, char *err,
                      size_t err_len) {
    if (!vm || !class_name || !bytes || len == 0) {
        tjvm_set_err(err, err_len, "définition de classe invalide");
        return TJVM_ERR_INVALID;
    }
    pthread_mutex_lock(&vm->lock);
    classdesc *cd = define_bootstrap_class(vm->thread, tjvm_slice(class_name), bytes, len);
    if (!cd) {
        if (!tjvm_take_exception(vm, err, err_len))
            tjvm_set_err(err, err_len, "définition de classe refusée : %s", class_name);
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_EXCEPTION;
    }
    if (vm->thread->current_exception) {
        tjvm_take_exception(vm, err, err_len);
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_EXCEPTION;
    }
    pthread_mutex_unlock(&vm->lock);
    return TJVM_OK;
}

int tjvm_class_exists(tjvm_vm *vm, const char *class_name, int *out_exists) {
    if (!vm || !class_name || !out_exists)
        return TJVM_ERR_INVALID;
    pthread_mutex_lock(&vm->lock);
    classdesc *cd = bootstrap_lookup_class_impl(vm->thread, tjvm_slice(class_name), false);
    *out_exists = cd ? 1 : 0;
    pthread_mutex_unlock(&vm->lock);
    return TJVM_OK;
}

int tjvm_class_exists_quiet(tjvm_vm *vm, const char *class_name) {
    if (!vm || !class_name)
        return 0;
    pthread_mutex_lock(&vm->lock);
    classdesc *cd = bootstrap_lookup_class_impl(vm->thread, tjvm_slice(class_name), false);
    int exists = cd ? 1 : 0;
    if (vm->thread->current_exception) {
        char discard[16];
        tjvm_take_exception(vm, discard, sizeof(discard));
    }
    pthread_mutex_unlock(&vm->lock);
    return exists;
}

int tjvm_ensure_class_initialized(tjvm_vm *vm, const char *class_name, char *err, size_t err_len) {
    if (!vm || !class_name)
        return TJVM_ERR_INVALID;
    pthread_mutex_lock(&vm->lock);
    int status = TJVM_OK;
    classdesc *cd = tjvm_lookup_initialized(vm, class_name, &status, err, err_len);
    int result = cd ? TJVM_OK : (status != TJVM_OK ? status : TJVM_ERR_NOT_FOUND);
    pthread_mutex_unlock(&vm->lock);
    return result;
}

tjvm_object *tjvm_new_object(tjvm_vm *vm, const char *class_name, char *err, size_t err_len) {
    if (!vm || !class_name)
        return NULL;
    pthread_mutex_lock(&vm->lock);
    int status = TJVM_OK;
    classdesc *cd = tjvm_lookup_initialized(vm, class_name, &status, err, err_len);
    if (!cd) {
        pthread_mutex_unlock(&vm->lock);
        return NULL;
    }
    obj_header *obj = new_object(vm->thread, cd);
    if (!obj) {
        if (!tjvm_take_exception(vm, err, err_len))
            tjvm_set_err(err, err_len, "allocation impossible : %s", class_name);
        pthread_mutex_unlock(&vm->lock);
        return NULL;
    }
    tjvm_object *wrapped = tjvm_wrap_object(vm->thread, obj);
    pthread_mutex_unlock(&vm->lock);
    return wrapped;
}

/* ------------------------------------------------------------------------- */
/* Method invocation                                                         */
/* ------------------------------------------------------------------------- */

static void tjvm_free_stack_args(stack_value *sa) { free(sa); }

int tjvm_invoke(tjvm_vm *vm, const char *class_name, const char *method_name, const char *descriptor,
                tjvm_object *receiver, const tjvm_value *args, int argc, tjvm_value *out, char *err,
                size_t err_len) {
    if (!vm || !class_name || !method_name || !descriptor || !out || argc < 0 || (argc > 0 && !args)) {
        tjvm_set_err(err, err_len, "invocation invalide");
        return TJVM_ERR_INVALID;
    }
    memset(out, 0, sizeof(*out));

    pthread_mutex_lock(&vm->lock);
    vm_thread *thr = vm->thread;

    int status = TJVM_OK;
    classdesc *declaring = tjvm_lookup_initialized(vm, class_name, &status, err, err_len);
    if (!declaring) {
        pthread_mutex_unlock(&vm->lock);
        return status != TJVM_OK ? status : TJVM_ERR_NOT_FOUND;
    }

    obj_header *receiver_obj = tjvm_obj_header(receiver);
    classdesc *runtime_class = declaring;
    if (receiver_obj) {
        runtime_class = receiver_obj->descriptor;
        int init_status = tjvm_init_classdesc(vm, runtime_class, err, err_len);
        if (init_status != TJVM_OK) {
            pthread_mutex_unlock(&vm->lock);
            return init_status;
        }
    }

    slice m_name = tjvm_slice(method_name);
    slice m_desc = tjvm_slice(descriptor);
    cp_method *method = NULL;
    if (runtime_class->kind == CD_KIND_ORDINARY || runtime_class->kind == CD_KIND_ORDINARY_ARRAY ||
        runtime_class->kind == CD_KIND_PRIMITIVE_ARRAY) {
        method = method_lookup(runtime_class, m_name, m_desc, true, true);
    }
    if (!method && runtime_class != declaring)
        method = method_lookup(declaring, m_name, m_desc, true, true);
    if (!method) {
        if (tjvm_take_exception(vm, err, err_len)) {
            pthread_mutex_unlock(&vm->lock);
            return TJVM_ERR_EXCEPTION;
        }
        tjvm_set_err(err, err_len, "méthode introuvable : %s.%s%s", class_name, method_name, descriptor);
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_NOT_FOUND;
    }

    int is_static = (method->access_flags & ACCESS_STATIC) != 0;
    int total = argc + (is_static ? 0 : 1);
    if (!is_static && !receiver_obj) {
        tjvm_set_err(err, err_len, "récepteur nul pour %s.%s%s", class_name, method_name, descriptor);
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_INVALID;
    }

    stack_value *stack_args = (stack_value *)calloc((size_t)(total > 0 ? total : 1), sizeof(stack_value));
    if (!stack_args) {
        tjvm_set_err(err, err_len, "mémoire insuffisante");
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_OUT_OF_MEMORY;
    }
    int offset = 0;
    if (!is_static) {
        stack_args[0].obj = receiver_obj;
        offset = 1;
    }
    int declared_argc = method->descriptor ? method->descriptor->args_count : argc;
    for (int i = 0; i < argc; i++) {
        type_kind tk = i < declared_argc ? method->descriptor->args[i].repr_kind : TYPE_KIND_REFERENCE;
        stack_args[offset + i] = tjvm_to_stack_value(vm, &args[i], tk);
    }

    call_interpreter_t call = {.args = {thr, method, stack_args}};

    execution_record *record = rr_scheduler_run(vm->scheduler, call);
    if (!record) {
        tjvm_free_stack_args(stack_args);
        tjvm_set_err(err, err_len, "planification impossible");
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_UNSUPPORTED;
    }

    int guard = 0;
    for (;;) {
        scheduler_status_t step = rr_scheduler_step(vm->scheduler);
        if (record->status == SCHEDULER_RESULT_DONE)
            break;
        if (step == SCHEDULER_RESULT_DONE)
            break;
        u64 sleep_us = rr_scheduler_may_sleep_us(vm->scheduler);
        if (sleep_us > 0) {
            if (sleep_us > 2000)
                sleep_us = 2000;
            struct timespec ts;
            ts.tv_sec = 0;
            ts.tv_nsec = (long)sleep_us * 1000L;
            nanosleep(&ts, NULL);
        }
        if (++guard > 20000000)
            break;
    }

    stack_value result = record->returned;
    int completed = record->status == SCHEDULER_RESULT_DONE;
    int had_exception = thr->current_exception != NULL;
    type_kind return_kind = method->descriptor ? method->descriptor->return_type.repr_kind : TYPE_KIND_VOID;
    tjvm_object *result_obj_handle = NULL;
    if (!had_exception && completed && return_kind == TYPE_KIND_REFERENCE && result.obj) {
        result_obj_handle = tjvm_wrap_object(thr, result.obj);
    }
    free_execution_record(record);
    tjvm_free_stack_args(stack_args);

    if (had_exception) {
        tjvm_take_exception(vm, err, err_len);
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_EXCEPTION;
    }
    if (!completed) {
        tjvm_set_err(err, err_len, "exécution non terminée : %s.%s%s", class_name, method_name, descriptor);
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_UNSUPPORTED;
    }

    memset(out, 0, sizeof(*out));
    switch (return_kind) {
    case TYPE_KIND_VOID:
        out->kind = TJVM_KIND_VOID;
        break;
    case TYPE_KIND_BOOLEAN:
    case TYPE_KIND_BYTE:
    case TYPE_KIND_CHAR:
    case TYPE_KIND_SHORT:
    case TYPE_KIND_INT:
        out->kind = tjvm_kind_from_type_kind(return_kind);
        out->i = result.i;
        break;
    case TYPE_KIND_LONG:
        out->kind = TJVM_KIND_LONG;
        out->j = result.l;
        break;
    case TYPE_KIND_FLOAT:
        out->kind = TJVM_KIND_FLOAT;
        out->f = result.f;
        break;
    case TYPE_KIND_DOUBLE:
        out->kind = TJVM_KIND_DOUBLE;
        out->d = result.d;
        break;
    case TYPE_KIND_REFERENCE:
        out->kind = TJVM_KIND_OBJECT;
        out->obj = result_obj_handle;
        break;
    default:
        out->kind = TJVM_KIND_VOID;
        break;
    }
    pthread_mutex_unlock(&vm->lock);
    return TJVM_OK;
}

/* ------------------------------------------------------------------------- */
/* Strings                                                                   */
/* ------------------------------------------------------------------------- */

tjvm_object *tjvm_new_string(tjvm_vm *vm, const char *utf8) {
    if (!vm || !utf8)
        return NULL;
    pthread_mutex_lock(&vm->lock);
    obj_header *obj = MakeJStringFromCString(vm->thread, utf8, true);
    tjvm_object *wrapped = tjvm_wrap_object(vm->thread, obj);
    pthread_mutex_unlock(&vm->lock);
    return wrapped;
}

int tjvm_string_utf8(tjvm_vm *vm, tjvm_object *obj, char *buf, size_t buf_len, size_t *out_len) {
    if (out_len)
        *out_len = 0;
    if (!vm || !obj)
        return TJVM_ERR_INVALID;
    pthread_mutex_lock(&vm->lock);
    obj_header *header = tjvm_obj_header(obj);
    if (!header || !tjvm_object_is_string(obj)) {
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_INVALID;
    }
    heap_string text;
    memset(&text, 0, sizeof(text));
    if (read_string_to_utf8(vm->thread, &text, header) != 0) {
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_EXCEPTION;
    }
    if (out_len)
        *out_len = text.len;
    if (buf && buf_len > 0) {
        size_t copy = text.len < buf_len - 1 ? text.len : buf_len - 1;
        if (copy > 0)
            memcpy(buf, text.chars, copy);
        buf[copy] = '\0';
    }
    free_heap_str(text);
    pthread_mutex_unlock(&vm->lock);
    return TJVM_OK;
}

/* ------------------------------------------------------------------------- */
/* Fields                                                                    */
/* ------------------------------------------------------------------------- */

static cp_field *tjvm_resolve_field(tjvm_vm *vm, classdesc *cd, const char *name, const char *descriptor) {
    return field_lookup(cd, tjvm_slice(name), tjvm_slice(descriptor));
}

int tjvm_field_get(tjvm_vm *vm, tjvm_object *obj, const char *name, const char *descriptor, tjvm_value *out) {
    if (!vm || !obj || !name || !descriptor || !out)
        return TJVM_ERR_INVALID;
    pthread_mutex_lock(&vm->lock);
    obj_header *header = tjvm_obj_header(obj);
    if (!header) {
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_INVALID;
    }
    cp_field *field = tjvm_resolve_field(vm, header->descriptor, name, descriptor);
    if (!field || (field->access_flags & ACCESS_STATIC)) {
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_NOT_FOUND;
    }
    stack_value value = get_field(header, field);
    *out = tjvm_from_stack_value(vm, value, field->parsed_descriptor.repr_kind);
    pthread_mutex_unlock(&vm->lock);
    return TJVM_OK;
}

int tjvm_field_set(tjvm_vm *vm, tjvm_object *obj, const char *name, const char *descriptor, tjvm_value value) {
    if (!vm || !obj || !name || !descriptor)
        return TJVM_ERR_INVALID;
    pthread_mutex_lock(&vm->lock);
    obj_header *header = tjvm_obj_header(obj);
    if (!header) {
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_INVALID;
    }
    cp_field *field = tjvm_resolve_field(vm, header->descriptor, name, descriptor);
    if (!field || (field->access_flags & ACCESS_STATIC)) {
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_NOT_FOUND;
    }
    stack_value sv = tjvm_to_stack_value(vm, &value, field->parsed_descriptor.repr_kind);
    set_field(header, field, sv);
    pthread_mutex_unlock(&vm->lock);
    return TJVM_OK;
}

static cp_field *tjvm_find_field_named(classdesc *cd, const char *name) {
    if (!cd || !cd->super_class)
        return NULL;
    slice nm = tjvm_slice(name);
    for (int i = 0; i < cd->fields_count; ++i) {
        cp_field *field = cd->fields + i;
        if (utf8_equals_utf8(field->name, nm))
            return field;
    }
    for (int i = 0; i < cd->interfaces_count; ++i) {
        cp_field *found = tjvm_find_field_named(cd->interfaces[i]->classdesc, name);
        if (found)
            return found;
    }
    return tjvm_find_field_named(cd->super_class->classdesc, name);
}

int tjvm_field_get_by_name(tjvm_vm *vm, tjvm_object *obj, const char *name, tjvm_value *out) {
    if (!vm || !obj || !name || !out)
        return TJVM_ERR_INVALID;
    pthread_mutex_lock(&vm->lock);
    obj_header *header = tjvm_obj_header(obj);
    if (!header) {
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_INVALID;
    }
    cp_field *field = tjvm_find_field_named(header->descriptor, name);
    if (!field || (field->access_flags & ACCESS_STATIC)) {
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_NOT_FOUND;
    }
    stack_value value = get_field(header, field);
    *out = tjvm_from_stack_value(vm, value, field->parsed_descriptor.repr_kind);
    pthread_mutex_unlock(&vm->lock);
    return TJVM_OK;
}

int tjvm_field_set_by_name(tjvm_vm *vm, tjvm_object *obj, const char *name, tjvm_value value) {
    if (!vm || !obj || !name)
        return TJVM_ERR_INVALID;
    pthread_mutex_lock(&vm->lock);
    obj_header *header = tjvm_obj_header(obj);
    if (!header) {
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_INVALID;
    }
    cp_field *field = tjvm_find_field_named(header->descriptor, name);
    if (!field || (field->access_flags & ACCESS_STATIC)) {
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_NOT_FOUND;
    }
    stack_value sv = tjvm_to_stack_value(vm, &value, field->parsed_descriptor.repr_kind);
    set_field(header, field, sv);
    pthread_mutex_unlock(&vm->lock);
    return TJVM_OK;
}

int tjvm_static_field_get(tjvm_vm *vm, const char *class_name, const char *name, const char *descriptor,
                          tjvm_value *out) {
    if (!vm || !class_name || !name || !descriptor || !out)
        return TJVM_ERR_INVALID;
    pthread_mutex_lock(&vm->lock);
    int status = TJVM_OK;
    char err[256];
    err[0] = '\0';
    classdesc *cd = tjvm_lookup_initialized(vm, class_name, &status, err, sizeof(err));
    if (!cd) {
        pthread_mutex_unlock(&vm->lock);
        return status != TJVM_OK ? status : TJVM_ERR_NOT_FOUND;
    }
    cp_field *field = tjvm_resolve_field(vm, cd, name, descriptor);
    if (!field || !(field->access_flags & ACCESS_STATIC)) {
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_NOT_FOUND;
    }
    void *location = (void *)field->my_class->static_fields + field->byte_offset;
    stack_value value = load_stack_value(location, field->parsed_descriptor.repr_kind);
    *out = tjvm_from_stack_value(vm, value, field->parsed_descriptor.repr_kind);
    pthread_mutex_unlock(&vm->lock);
    return TJVM_OK;
}

int tjvm_static_field_set(tjvm_vm *vm, const char *class_name, const char *name, const char *descriptor,
                          tjvm_value value) {
    if (!vm || !class_name || !name || !descriptor)
        return TJVM_ERR_INVALID;
    pthread_mutex_lock(&vm->lock);
    int status = TJVM_OK;
    char err[256];
    err[0] = '\0';
    classdesc *cd = tjvm_lookup_initialized(vm, class_name, &status, err, sizeof(err));
    if (!cd) {
        pthread_mutex_unlock(&vm->lock);
        return status != TJVM_OK ? status : TJVM_ERR_NOT_FOUND;
    }
    cp_field *field = tjvm_resolve_field(vm, cd, name, descriptor);
    if (!field || !(field->access_flags & ACCESS_STATIC)) {
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_NOT_FOUND;
    }
    stack_value sv = tjvm_to_stack_value(vm, &value, field->parsed_descriptor.repr_kind);
    set_static_field(field, sv);
    pthread_mutex_unlock(&vm->lock);
    return TJVM_OK;
}

/* ------------------------------------------------------------------------- */
/* Arrays                                                                    */
/* ------------------------------------------------------------------------- */

static type_kind tjvm_type_kind_from_value_kind(int32_t kind) {
    switch (kind) {
    case TJVM_KIND_BOOLEAN: return TYPE_KIND_BOOLEAN;
    case TJVM_KIND_BYTE: return TYPE_KIND_BYTE;
    case TJVM_KIND_CHAR: return TYPE_KIND_CHAR;
    case TJVM_KIND_SHORT: return TYPE_KIND_SHORT;
    case TJVM_KIND_INT: return TYPE_KIND_INT;
    case TJVM_KIND_LONG: return TYPE_KIND_LONG;
    case TJVM_KIND_FLOAT: return TYPE_KIND_FLOAT;
    case TJVM_KIND_DOUBLE: return TYPE_KIND_DOUBLE;
    default: return TYPE_KIND_INT;
    }
}

tjvm_object *tjvm_new_object_array(tjvm_vm *vm, const char *element_class, int32_t length) {
    if (!vm || length < 0)
        return NULL;
    pthread_mutex_lock(&vm->lock);
    vm_thread *thr = vm->thread;
    classdesc *inner = NULL;
    if (!element_class || !element_class[0] || strcmp(element_class, "java/lang/Object") == 0) {
        inner = cached_classes(vm->jvm)->object;
    } else if (strcmp(element_class, "java/lang/String") == 0) {
        inner = cached_classes(vm->jvm)->string;
    } else {
        int status = TJVM_OK;
        char err[256];
        err[0] = '\0';
        inner = tjvm_lookup_initialized(vm, element_class, &status, err, sizeof(err));
        if (!inner) {
            pthread_mutex_unlock(&vm->lock);
            return NULL;
        }
    }
    obj_header *array = CreateObjectArray1D(thr, inner, length);
    tjvm_object *wrapped = tjvm_wrap_object(thr, array);
    pthread_mutex_unlock(&vm->lock);
    return wrapped;
}

tjvm_object *tjvm_new_array(tjvm_vm *vm, int32_t element_kind, const char *element_class, int32_t length,
                            char *err, size_t err_len) {
    if (!vm || length < 0) {
        tjvm_set_err(err, err_len, "tableau invalide");
        return NULL;
    }
    if (element_kind == TJVM_KIND_OBJECT || element_kind == TJVM_KIND_VOID)
        return tjvm_new_object_array(vm, element_class, length);
    pthread_mutex_lock(&vm->lock);
    type_kind tk = tjvm_type_kind_from_value_kind(element_kind);
    obj_header *array = CreatePrimitiveArray1D(vm->thread, tk, length);
    if (!array) {
        if (!tjvm_take_exception(vm, err, err_len))
            tjvm_set_err(err, err_len, "allocation du tableau impossible");
        pthread_mutex_unlock(&vm->lock);
        return NULL;
    }
    tjvm_object *wrapped = tjvm_wrap_object(vm->thread, array);
    pthread_mutex_unlock(&vm->lock);
    return wrapped;
}

int32_t tjvm_array_length(tjvm_object *obj) {
    obj_header *header = tjvm_obj_header(obj);
    if (!header)
        return 0;
    if (header->descriptor->kind != CD_KIND_ORDINARY_ARRAY && header->descriptor->kind != CD_KIND_PRIMITIVE_ARRAY)
        return 0;
    return (int32_t)ArrayLength(header);
}

int tjvm_array_get(tjvm_vm *vm, tjvm_object *obj, int32_t index, tjvm_value *out) {
    if (!vm || !obj || !out)
        return TJVM_ERR_INVALID;
    pthread_mutex_lock(&vm->lock);
    obj_header *header = tjvm_obj_header(obj);
    if (!header) {
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_INVALID;
    }
    classdesc_kind kind = header->descriptor->kind;
    if (kind != CD_KIND_ORDINARY_ARRAY && kind != CD_KIND_PRIMITIVE_ARRAY) {
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_INVALID;
    }
    int32_t length = (int32_t)ArrayLength(header);
    if (index < 0 || index >= length) {
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_INVALID;
    }
    memset(out, 0, sizeof(*out));
    if (kind == CD_KIND_ORDINARY_ARRAY) {
        out->kind = TJVM_KIND_OBJECT;
        out->obj = tjvm_wrap_object(vm->thread, ReferenceArrayLoad(header, index));
    } else {
        type_kind tk = header->descriptor->primitive_component;
        out->kind = tjvm_kind_from_type_kind(tk);
        switch (tk) {
        case TYPE_KIND_BOOLEAN: out->i = BooleanArrayLoad(header, index) ? 1 : 0; break;
        case TYPE_KIND_BYTE: out->i = (int32_t)ByteArrayLoad(header, index); break;
        case TYPE_KIND_CHAR: out->i = (int32_t)CharArrayLoad(header, index); break;
        case TYPE_KIND_SHORT: out->i = (int32_t)ShortArrayLoad(header, index); break;
        case TYPE_KIND_INT: out->i = IntArrayLoad(header, index); break;
        case TYPE_KIND_LONG: out->j = LongArrayLoad(header, index); break;
        case TYPE_KIND_FLOAT: out->f = FloatArrayLoad(header, index); break;
        case TYPE_KIND_DOUBLE: out->d = DoubleArrayLoad(header, index); break;
        default: out->kind = TJVM_KIND_VOID; break;
        }
    }
    pthread_mutex_unlock(&vm->lock);
    return TJVM_OK;
}

int tjvm_array_set(tjvm_vm *vm, tjvm_object *obj, int32_t index, tjvm_value value) {
    if (!vm || !obj)
        return TJVM_ERR_INVALID;
    pthread_mutex_lock(&vm->lock);
    obj_header *header = tjvm_obj_header(obj);
    if (!header) {
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_INVALID;
    }
    classdesc_kind kind = header->descriptor->kind;
    if (kind != CD_KIND_ORDINARY_ARRAY && kind != CD_KIND_PRIMITIVE_ARRAY) {
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_INVALID;
    }
    int32_t length = (int32_t)ArrayLength(header);
    if (index < 0 || index >= length) {
        pthread_mutex_unlock(&vm->lock);
        return TJVM_ERR_INVALID;
    }
    if (kind == CD_KIND_ORDINARY_ARRAY) {
        ReferenceArrayStore(header, index, tjvm_obj_header(value.obj));
    } else {
        type_kind tk = header->descriptor->primitive_component;
        switch (tk) {
        case TYPE_KIND_BOOLEAN: BooleanArrayStore(header, index, value.i != 0); break;
        case TYPE_KIND_BYTE: ByteArrayStore(header, index, (s8)value.i); break;
        case TYPE_KIND_CHAR: CharArrayStore(header, index, (u16)value.i); break;
        case TYPE_KIND_SHORT: ShortArrayStore(header, index, (s16)value.i); break;
        case TYPE_KIND_INT: IntArrayStore(header, index, value.i); break;
        case TYPE_KIND_LONG: LongArrayStore(header, index, value.kind == TJVM_KIND_LONG ? value.j : (s64)value.i); break;
        case TYPE_KIND_FLOAT: FloatArrayStore(header, index, value.f); break;
        case TYPE_KIND_DOUBLE: DoubleArrayStore(header, index, value.d); break;
        default: break;
        }
    }
    pthread_mutex_unlock(&vm->lock);
    return TJVM_OK;
}

/* ------------------------------------------------------------------------- */
/* Object inspection                                                         */
/* ------------------------------------------------------------------------- */

int tjvm_object_class_name(tjvm_object *obj, char *buf, size_t buf_len) {
    if (!buf || buf_len == 0)
        return TJVM_ERR_INVALID;
    buf[0] = '\0';
    obj_header *header = tjvm_obj_header(obj);
    if (!header)
        return TJVM_ERR_INVALID;
    slice name = header->descriptor->name;
    size_t copy = name.len < buf_len - 1 ? name.len : buf_len - 1;
    if (copy > 0)
        memcpy(buf, name.chars, copy);
    buf[copy] = '\0';
    return TJVM_OK;
}

int tjvm_object_is_instance_of(tjvm_vm *vm, tjvm_object *obj, const char *class_name) {
    if (!vm || !obj || !class_name)
        return 0;
    obj_header *header = tjvm_obj_header(obj);
    if (!header)
        return 0;
    pthread_mutex_lock(&vm->lock);
    classdesc *target = bootstrap_lookup_class_impl(vm->thread, tjvm_slice(class_name), false);
    int result = 0;
    if (target)
        result = instanceof(header->descriptor, target) ? 1 : 0;
    pthread_mutex_unlock(&vm->lock);
    return result;
}

int tjvm_object_is_array(tjvm_object *obj) {
    obj_header *header = tjvm_obj_header(obj);
    if (!header)
        return 0;
    return header->descriptor->kind == CD_KIND_ORDINARY_ARRAY || header->descriptor->kind == CD_KIND_PRIMITIVE_ARRAY;
}

int tjvm_object_is_string(tjvm_object *obj) {
    obj_header *header = tjvm_obj_header(obj);
    if (!header)
        return 0;
    return header->descriptor->kind == CD_KIND_ORDINARY &&
           utf8_equals_utf8(header->descriptor->name, STR("java/lang/String"));
}

/* ------------------------------------------------------------------------- */
/* Misc                                                                      */
/* ------------------------------------------------------------------------- */

void tjvm_raise_runtime(tjvm_vm *vm, const char *message) {
    if (!vm)
        return;
    pthread_mutex_lock(&vm->lock);
    tjvm_raise_runtime_locked(vm, message);
    pthread_mutex_unlock(&vm->lock);
}

tjvm_object *tjvm_object_retain(tjvm_vm *vm, tjvm_object *obj) {
    if (!vm || !obj)
        return NULL;
    pthread_mutex_lock(&vm->lock);
    obj_header *header = tjvm_obj_header(obj);
    tjvm_object *wrapped = header ? tjvm_wrap_object(vm->thread, header) : NULL;
    pthread_mutex_unlock(&vm->lock);
    return wrapped;
}

void *tjvm_object_identity(tjvm_object *obj) {
    return (void *)tjvm_obj_header(obj);
}
