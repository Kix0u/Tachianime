/*
 * Tachianime — bjvm bridge probe.
 *
 * Exercises the whole bridge API used by the extension engine on a synthetic
 * class (fixtures/TjvmProbe.class): class definition, static/instance
 * invocation, native method registration and dispatch, strings, fields and
 * object retention. Returns 0 on success.
 *
 * Usage: bridge_probe <runtime_classpath> <classfile_path>
 */
#include "tjvm_bridge.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int fail(const char *message) {
    fprintf(stderr, "bridge probe: FAIL — %s\n", message);
    return 1;
}

static int native_twice(void *ctx, tjvm_vm *vm, const char *class_name, const char *method_name,
                        const char *descriptor, tjvm_object *receiver, const tjvm_value *args, int argc,
                        tjvm_value *out, char *err, size_t err_len) {
    (void)ctx;
    (void)vm;
    (void)receiver;
    if (strcmp(class_name, "TjvmProbe") != 0 || strcmp(method_name, "nativeTwice") != 0 ||
        strcmp(descriptor, "(I)I") != 0 || argc != 1) {
        snprintf(err, err_len, "unexpected nativeTwice call %s.%s%s argc=%d", class_name, method_name,
                 descriptor, argc);
        return 1;
    }
    memset(out, 0, sizeof(*out));
    out->kind = TJVM_KIND_INT;
    out->i = args[0].i * 2;
    return TJVM_OK;
}

static int native_greet(void *ctx, tjvm_vm *vm, const char *class_name, const char *method_name,
                        const char *descriptor, tjvm_object *receiver, const tjvm_value *args, int argc,
                        tjvm_value *out, char *err, size_t err_len) {
    (void)ctx;
    (void)args;
    (void)argc;
    if (strcmp(class_name, "TjvmProbe") != 0 || strcmp(method_name, "nativeGreet") != 0 ||
        strcmp(descriptor, "()Ljava/lang/String;") != 0 || receiver == NULL) {
        snprintf(err, err_len, "unexpected nativeGreet call %s.%s%s", class_name, method_name, descriptor);
        return 1;
    }
    memset(out, 0, sizeof(*out));
    out->kind = TJVM_KIND_OBJECT;
    out->obj = tjvm_new_string(vm, "hello from swift shim");
    return out->obj ? TJVM_OK : 1;
}

static int native_join(void *ctx, tjvm_vm *vm, const char *class_name, const char *method_name,
                       const char *descriptor, tjvm_object *receiver, const tjvm_value *args, int argc,
                       tjvm_value *out, char *err, size_t err_len) {
    (void)ctx;
    (void)receiver;
    if (strcmp(class_name, "TjvmProbe") != 0 || strcmp(method_name, "nativeJoin") != 0 ||
        strcmp(descriptor, "(Ljava/lang/String;I)Ljava/lang/String;") != 0 || argc != 2 ||
        args[0].kind != TJVM_KIND_OBJECT || args[1].kind != TJVM_KIND_INT) {
        snprintf(err, err_len, "unexpected nativeJoin call %s.%s%s", class_name, method_name, descriptor);
        return 1;
    }
    char text[128];
    size_t len = 0;
    memset(text, 0, sizeof(text));
    if (tjvm_string_utf8(vm, args[0].obj, text, sizeof(text), &len) != TJVM_OK)
        return 1;
    char joined[256];
    snprintf(joined, sizeof(joined), "%.*s#%d", (int)len, text, args[1].i);
    memset(out, 0, sizeof(*out));
    out->kind = TJVM_KIND_OBJECT;
    out->obj = tjvm_new_string(vm, joined);
    return out->obj ? TJVM_OK : 1;
}

static unsigned char *read_file(const char *path, size_t *out_len) {
    FILE *file = fopen(path, "rb");
    if (!file)
        return NULL;
    fseek(file, 0, SEEK_END);
    long size = ftell(file);
    fseek(file, 0, SEEK_SET);
    if (size <= 0) {
        fclose(file);
        return NULL;
    }
    unsigned char *data = (unsigned char *)malloc((size_t)size);
    if (!data) {
        fclose(file);
        return NULL;
    }
    size_t got = fread(data, 1, (size_t)size, file);
    fclose(file);
    if (got != (size_t)size) {
        free(data);
        return NULL;
    }
    *out_len = got;
    return data;
}

int main(int argc, char **argv) {
    if (argc != 3) {
        fprintf(stderr, "usage: %s <runtime_cp> <TjvmProbe.class>\n", argv[0]);
        return 2;
    }
    char err[1024];
    err[0] = '\0';
    tjvm_vm *vm = tjvm_vm_create("", argv[1], (size_t)64 << 20, err, sizeof(err));
    if (!vm)
        return fail(err);

    int rc = TJVM_OK;
    /* Register natives before defining the class (bjvm requirement). */
    if (tjvm_register_native(vm, "TjvmProbe", "nativeTwice", "(I)I", native_twice, NULL, err, sizeof(err)) != TJVM_OK)
        return fail(err);
    if (tjvm_register_native(vm, "TjvmProbe", "nativeGreet", "()Ljava/lang/String;", native_greet, NULL, err,
                             sizeof(err)) != TJVM_OK)
        return fail(err);
    if (tjvm_register_native(vm, "TjvmProbe", "nativeJoin", "(Ljava/lang/String;I)Ljava/lang/String;", native_join,
                             NULL, err, sizeof(err)) != TJVM_OK)
        return fail(err);

    size_t class_len = 0;
    unsigned char *class_bytes = read_file(argv[2], &class_len);
    if (!class_bytes)
        return fail("cannot read TjvmProbe.class");
    rc = tjvm_define_class(vm, "TjvmProbe", class_bytes, class_len, err, sizeof(err));
    free(class_bytes);
    if (rc != TJVM_OK)
        return fail(err);

    /* Static Java bytecode method: add(20, 22) == 42 */
    tjvm_value args[2];
    memset(args, 0, sizeof(args));
    args[0].kind = TJVM_KIND_INT;
    args[0].i = 20;
    args[1].kind = TJVM_KIND_INT;
    args[1].i = 22;
    tjvm_value out;
    memset(&out, 0, sizeof(out));
    if (tjvm_invoke(vm, "TjvmProbe", "add", "(II)I", NULL, args, 2, &out, err, sizeof(err)) != TJVM_OK)
        return fail(err);
    if (out.kind != TJVM_KIND_INT || out.i != 42)
        return fail("add(20,22) != 42");
    printf("bridge probe: add(20,22) = %d\n", out.i);

    /* Native static method: nativeTwice(21) == 42 */
    args[0].i = 21;
    memset(&out, 0, sizeof(out));
    if (tjvm_invoke(vm, "TjvmProbe", "nativeTwice", "(I)I", NULL, args, 1, &out, err, sizeof(err)) != TJVM_OK)
        return fail(err);
    if (out.kind != TJVM_KIND_INT || out.i != 42)
        return fail("nativeTwice(21) != 42");
    printf("bridge probe: nativeTwice(21) = %d (native trampoline)\n", out.i);

    /* Native static method with boxed string + int args. */
    tjvm_object *prefix = tjvm_new_string(vm, "answer");
    if (!prefix)
        return fail("new_string failed");
    memset(args, 0, sizeof(args));
    args[0].kind = TJVM_KIND_OBJECT;
    args[0].obj = prefix;
    args[1].kind = TJVM_KIND_INT;
    args[1].i = 42;
    memset(&out, 0, sizeof(out));
    if (tjvm_invoke(vm, "TjvmProbe", "nativeJoin", "(Ljava/lang/String;I)Ljava/lang/String;", NULL, args, 2, &out,
                    err, sizeof(err)) != TJVM_OK)
        return fail(err);
    char text[128];
    size_t text_len = 0;
    if (out.kind != TJVM_KIND_OBJECT || tjvm_string_utf8(vm, out.obj, text, sizeof(text), &text_len) != TJVM_OK)
        return fail("nativeJoin returned invalid string");
    if (strcmp(text, "answer#42") != 0)
        return fail("nativeJoin output mismatch");
    printf("bridge probe: nativeJoin(\"answer\", 42) = \"%s\"\n", text);

    /* Instance + native instance method. */
    tjvm_object *probe = tjvm_new_object(vm, "TjvmProbe", err, sizeof(err));
    if (!probe)
        return fail(err);
    memset(&out, 0, sizeof(out));
    if (tjvm_invoke(vm, "TjvmProbe", "<init>", "()V", probe, NULL, 0, &out, err, sizeof(err)) != TJVM_OK)
        return fail(err);
    memset(&out, 0, sizeof(out));
    if (tjvm_invoke(vm, "TjvmProbe", "nativeGreet", "()Ljava/lang/String;", probe, NULL, 0, &out, err, sizeof(err)) !=
        TJVM_OK)
        return fail(err);
    if (out.kind != TJVM_KIND_OBJECT || tjvm_string_utf8(vm, out.obj, text, sizeof(text), &text_len) != TJVM_OK ||
        strcmp(text, "hello from swift shim") != 0)
        return fail("nativeGreet output mismatch");
    printf("bridge probe: nativeGreet() = \"%s\"\n", text);

    /* Instance and static fields. */
    tjvm_value field_value;
    memset(&field_value, 0, sizeof(field_value));
    field_value.kind = TJVM_KIND_INT;
    field_value.i = 7;
    if (tjvm_field_set(vm, probe, "value", "I", field_value) != TJVM_OK)
        return fail("field_set failed");
    memset(&out, 0, sizeof(out));
    if (tjvm_field_get(vm, probe, "value", "I", &out) != TJVM_OK || out.i != 7)
        return fail("field_get mismatch");
    if (tjvm_static_field_set(vm, "TjvmProbe", "staticValue", "I", field_value) != TJVM_OK)
        return fail("static_field_set failed");
    memset(&out, 0, sizeof(out));
    if (tjvm_static_field_get(vm, "TjvmProbe", "staticValue", "I", &out) != TJVM_OK || out.i != 7)
        return fail("static_field_get mismatch");
    printf("bridge probe: fields ok\n");

    /* Array + retain + class inspection. */
    tjvm_object *array = tjvm_new_object_array(vm, "java/lang/String", 2);
    if (!array || tjvm_array_length(array) != 2)
        return fail("array allocation failed");
    if (tjvm_array_set(vm, array, 0, args[0]) != TJVM_OK)
        return fail("array_set failed");
    memset(&out, 0, sizeof(out));
    if (tjvm_array_get(vm, array, 0, &out) != TJVM_OK || out.kind != TJVM_KIND_OBJECT)
        return fail("array_get failed");
    if (tjvm_string_utf8(vm, out.obj, text, sizeof(text), &text_len) != TJVM_OK || strcmp(text, "answer") != 0)
        return fail("array element mismatch");
    tjvm_object *retained = tjvm_object_retain(vm, out.obj);
    if (!retained || !tjvm_object_is_string(retained) || !tjvm_object_is_instance_of(vm, retained, "java/lang/String"))
        return fail("retain/is_string/is_instance_of failed");
    char class_name[128];
    if (tjvm_object_class_name(probe, class_name, sizeof(class_name)) != TJVM_OK ||
        strcmp(class_name, "TjvmProbe") != 0)
        return fail("object_class_name failed");
    printf("bridge probe: arrays/strings/retain ok\n");

    tjvm_vm_destroy(vm);
    printf("BRIDGE_PROBE_OK\n");
    return 0;
}
