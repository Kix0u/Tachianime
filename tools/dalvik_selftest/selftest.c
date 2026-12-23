#include "CDalvikVM.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int failures = 0;

#define CHECK(cond, label)                                                       \
    do {                                                                         \
        if (cond) {                                                              \
            printf("  ok   %s\n", label);                                        \
        } else {                                                                 \
            printf("  FAIL %s\n", label);                                        \
            failures++;                                                          \
        }                                                                        \
    } while (0)

static int native_twice(void *ctx, dv_vm *vm, const char *class_desc,
                        const char *method_name, const char *method_sig,
                        uint32_t receiver, const dv_value *args, int argc,
                        dv_value *out) {
    (void)ctx;
    (void)receiver;
    (void)method_sig;
    (void)argc;
    if (strcmp(class_desc, "LNative;") == 0 && strcmp(method_name, "twice") == 0 && args) {
        out->kind = DV_KIND_INT;
        out->i = args[0].i * 2;
        out->j = out->i;
        return 0;
    }
    dv_vm_raise_message(vm, "Methode native inconnue.");
    return -1;
}

static int invoke_int(dv_vm *vm, const char *name, const char *sig,
                      const dv_value *args, int argc, int *out_value) {
    dv_value out;
    char err[512];
    int rc = dv_vm_static_invoke(vm, "LTest;", name, sig, args, argc, &out, err,
                                 sizeof(err));
    if (rc != 0) {
        printf("    invoke %s failed: %s\n", name, err);
        return 0;
    }
    *out_value = out.i;
    return 1;
}

int main(int argc, char **argv) {
    const char *path = argc > 1 ? argv[1] : "fixture.dex";
    FILE *file = fopen(path, "rb");
    if (!file) {
        fprintf(stderr, "unable to open %s\n", path);
        return 1;
    }
    fseek(file, 0, SEEK_END);
    long length = ftell(file);
    fseek(file, 0, SEEK_SET);
    if (length <= 0) {
        fclose(file);
        return 1;
    }
    uint8_t *data = (uint8_t *)malloc((size_t)length);
    if (!data || fread(data, 1, (size_t)length, file) != (size_t)length) {
        fclose(file);
        free(data);
        return 1;
    }
    fclose(file);

    char err[512];
    dv_dex *dex = NULL;
    int rc = dv_dex_load(data, (size_t)length, &dex, err, sizeof(err));
    printf("DEX load: rc=%d %s\n", rc, rc == 0 ? "" : err);
    if (rc != 0 || !dex) {
        free(data);
        return 1;
    }

    printf("Inspection:\n");
    CHECK(dv_dex_class_count(dex) == 1, "one class");
    CHECK(strcmp(dv_dex_class_descriptor(dex, 0), "LTest;") == 0, "class descriptor");
    CHECK(strcmp(dv_dex_class_super(dex, 0), "Ljava/lang/Object;") == 0, "superclass");
    CHECK(dv_dex_class_method_count(dex, 0) == 10, "10 methods");
    CHECK(dv_dex_find_class(dex, "LTest;") == 0, "find class");
    CHECK(dv_dex_find_class(dex, "LMissing;") == -1, "missing class");

    dv_vm_config config;
    memset(&config, 0, sizeof(config));
    config.handler = native_twice;
    dv_vm *vm = NULL;
    rc = dv_vm_create(&config, &vm, err, sizeof(err));
    printf("VM create: rc=%d\n", rc);
    if (rc != 0 || !vm) {
        dv_dex_free(dex);
        free(data);
        return 1;
    }
    rc = dv_vm_add_dex(vm, dex, err, sizeof(err));
    CHECK(rc == 0, "add dex to VM");

    printf("Interpreter:\n");
    int value = 0;
    dv_value args[2];

    memset(args, 0, sizeof(args));
    args[0].kind = DV_KIND_INT; args[0].i = 20; args[0].j = 20;
    args[1].kind = DV_KIND_INT; args[1].i = 22; args[1].j = 22;
    CHECK(invoke_int(vm, "add", "(II)I", args, 2, &value) && value == 42, "add(20,22)=42");

    args[0].i = 5; args[0].j = 5;
    CHECK(invoke_int(vm, "fact", "(I)I", args, 1, &value) && value == 120, "fact(5)=120");

    args[0].i = 21; args[0].j = 21;
    CHECK(invoke_int(vm, "useNative", "(I)I", args, 1, &value) && value == 42, "native callback 21*2=42");

    CHECK(invoke_int(vm, "sumArray", "()I", NULL, 0, &value) && value == 42, "array fill+sum=42");

    args[0].i = 84; args[0].j = 84;
    args[1].i = 2; args[1].j = 2;
    CHECK(invoke_int(vm, "tryDiv", "(II)I", args, 2, &value) && value == 42, "tryDiv(84,2)=42");
    args[0].i = 1; args[0].j = 1;
    args[1].i = 0; args[1].j = 0;
    CHECK(invoke_int(vm, "tryDiv", "(II)I", args, 2, &value) && value == -1, "tryDiv(1,0) caught -> -1");

    {
        dv_value out;
        memset(&out, 0, sizeof(out));
        char local_err[512];
        rc = dv_vm_static_invoke(vm, "LTest;", "returnString",
                                 "()Ljava/lang/String;", NULL, 0, &out, local_err,
                                 sizeof(local_err));
        const char *text = (rc == 0 && out.kind == DV_KIND_OBJECT) ? dv_string_cstr(vm, out.ref) : NULL;
        CHECK(text != NULL && strcmp(text, "hello") == 0, "const-string hello");
    }

    CHECK(invoke_int(vm, "instanceValue", "()I", NULL, 0, &value) && value == 7,
          "instance field get/put=7");

    {
        uint32_t instance = 0;
        rc = dv_vm_new_instance(vm, "LTest;", &instance, err, sizeof(err));
        CHECK(rc == 0 && instance != 0, "new_instance LTest");
        dv_value out;
        memset(&out, 0, sizeof(out));
        rc = dv_vm_invoke_ref(vm, instance, "getX", "()I", NULL, 0, &out, err, sizeof(err));
        CHECK(rc == 0 && out.i == 7, "direct invoke getX=7");
        memset(&out, 0, sizeof(out));
        args[0].kind = DV_KIND_INT; args[0].i = 33; args[0].j = 33;
        rc = dv_vm_invoke_ref(vm, instance, "setX", "(I)V", args, 1, &out, err, sizeof(err));
        CHECK(rc == 0, "invoke setX(33)");
        memset(&out, 0, sizeof(out));
        rc = dv_vm_invoke_ref(vm, instance, "getX", "()I", NULL, 0, &out, err, sizeof(err));
        CHECK(rc == 0 && out.i == 33, "getX after setX=33");
    }

    {
        uint32_t text_ref = dv_new_string(vm, "abc");
        CHECK(text_ref != 0 && dv_ref_is_string(vm, text_ref) &&
                  strcmp(dv_string_cstr(vm, text_ref), "abc") == 0,
              "heap string helpers");
    }

    {
        dv_value out;
        char local_err[512];
        rc = dv_vm_static_invoke(vm, "LTest;", "doesNotExist", "()V", NULL, 0, &out,
                                 local_err, sizeof(local_err));
        CHECK(rc != 0, "unknown method reports an error");
    }

    dv_vm_destroy(vm);
    dv_dex_free(dex);
    free(data);

    printf(failures == 0 ? "PASS\n" : "FAILURES: %d\n", failures);
    return failures == 0 ? 0 : 1;
}
