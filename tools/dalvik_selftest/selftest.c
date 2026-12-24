#include "CDalvikVM.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int failures = 0;
static int object_native_calls = 0;
static int native_iface_calls = 0;
static int fallback_interface_calls = 0;
static char fallback_interface_desc[128];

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

static int native_object_guard(void *ctx, dv_vm *vm, const char *class_desc,
                               const char *method_name, const char *method_sig,
                               uint32_t receiver, const dv_value *args, int argc,
                               dv_value *out) {
    (void)ctx;
    (void)class_desc;
    (void)receiver;
    (void)args;
    (void)argc;
    (void)out;
    object_native_calls++;
    char message[256];
    snprintf(message, sizeof(message), "Object guard: %s%s", method_name, method_sig);
    dv_vm_raise_message(vm, message);
    return -1;
}

static int native_iface_handler(void *ctx, dv_vm *vm, const char *class_desc,
                                const char *method_name, const char *method_sig,
                                uint32_t receiver, const dv_value *args, int argc,
                                dv_value *out) {
    (void)ctx;
    (void)method_sig;
    (void)receiver;
    (void)args;
    (void)argc;
    if (strcmp(class_desc, "LNativeIface;") == 0 && strcmp(method_name, "ping") == 0) {
        native_iface_calls++;
        out->kind = DV_KIND_INT;
        out->i = 77;
        out->j = 77;
        return 0;
    }
    dv_vm_raise_message(vm, "Methode native d'interface inconnue.");
    return -1;
}

static int native_fallback_handler(void *ctx, dv_vm *vm, const char *class_desc,
                                   const char *method_name, const char *method_sig,
                                   uint32_t receiver, const dv_value *args, int argc,
                                   dv_value *out) {
    (void)ctx;
    (void)method_sig;
    (void)receiver;
    (void)args;
    (void)argc;
    if (strcmp(class_desc, "LCustomIface;") == 0 && strcmp(method_name, "custom") == 0) {
        fallback_interface_calls++;
        snprintf(fallback_interface_desc, sizeof(fallback_interface_desc), "%s", class_desc);
        out->kind = DV_KIND_INT;
        out->i = 55;
        out->j = 55;
        return 0;
    }
    char message[256];
    snprintf(message, sizeof(message), "Methode native inconnue : %s->%s", class_desc, method_name);
    dv_vm_raise_message(vm, message);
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
    CHECK(dv_dex_class_count(dex) == 12, "twelve classes");
    CHECK(strcmp(dv_dex_class_descriptor(dex, 0), "LTest;") == 0, "class descriptor");
    CHECK(strcmp(dv_dex_class_super(dex, 0), "Ljava/lang/Object;") == 0, "superclass");
    CHECK(dv_dex_class_method_count(dex, 0) == 25, "25 methods");
    CHECK(dv_dex_find_class(dex, "LLambda;") > 0, "find LLambda");
    CHECK(dv_dex_find_class(dex, "LFunctional;") > 0, "find LFunctional");
    CHECK(dv_dex_find_class(dex, "LTest;") == 0, "find class");
    CHECK(dv_dex_find_class(dex, "LMissing;") == -1, "missing class");
    CHECK(dv_dex_find_class(dex, "LBase;") == 1, "find LBase");
    CHECK(dv_dex_find_class(dex, "LDerived;") == 2, "find LDerived");
    CHECK(dv_dex_find_class(dex, "LAdder;") == 3, "find LAdder");
    CHECK(strcmp(dv_dex_class_super(dex, 2), "LBase;") == 0, "LDerived extends LBase");
    CHECK(dv_dex_class_interface_count(dex, 1) == 1 &&
              strcmp(dv_dex_class_interface(dex, 1, 0), "LAdder;") == 0,
          "LBase implements LAdder");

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
    CHECK(dv_vm_register_native_class(vm, "Ljava/lang/Object;", native_object_guard, NULL) == DV_OK,
          "register native Object guard");
    CHECK(dv_vm_register_native_class(vm, "LNativeIface;", native_iface_handler, NULL) == DV_OK,
          "register native interface handler");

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
    args[0].i = INT32_MIN; args[0].j = INT32_MIN;
    args[1].i = -1; args[1].j = -1;
    CHECK(invoke_int(vm, "tryDiv", "(II)I", args, 2, &value) && value == INT32_MIN,
          "tryDiv(INT32_MIN,-1) wraps -> INT32_MIN");
    args[0].i = INT32_MIN; args[0].j = INT32_MIN;
    args[1].i = 0; args[1].j = 0;
    CHECK(invoke_int(vm, "tryDiv", "(II)I", args, 2, &value) && value == -1,
          "tryDiv(INT32_MIN,0) caught -> -1");
    args[0].i = 7; args[0].j = 7;
    args[1].i = -2; args[1].j = -2;
    CHECK(invoke_int(vm, "tryDiv", "(II)I", args, 2, &value) && value == -3,
          "tryDiv(7,-2)=-3 (truncating division)");
    CHECK(invoke_int(vm, "negIntMin", "()I", NULL, 0, &value) && value == INT32_MIN,
          "neg-int INT32_MIN wraps");
    {
        dv_value out;
        memset(&out, 0, sizeof(out));
        char local_err[512];
        rc = dv_vm_static_invoke(vm, "LTest;", "negLongMin", "()J", NULL, 0, &out,
                                 local_err, sizeof(local_err));
        CHECK(rc == 0 && out.kind == DV_KIND_LONG && out.j == INT64_MIN,
              "neg-long INT64_MIN wraps");
    }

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

    printf("Opcode coverage:\n");
    args[0].kind = DV_KIND_INT;
    args[0].i = 1; args[0].j = 1;
    CHECK(invoke_int(vm, "switchPacked", "(I)I", args, 1, &value) && value == 10, "packed-switch key 1 -> 10");
    args[0].i = 2; args[0].j = 2;
    CHECK(invoke_int(vm, "switchPacked", "(I)I", args, 1, &value) && value == 20, "packed-switch key 2 -> 20");
    args[0].i = 3; args[0].j = 3;
    CHECK(invoke_int(vm, "switchPacked", "(I)I", args, 1, &value) && value == 30, "packed-switch key 3 -> 30");
    args[0].i = 9; args[0].j = 9;
    CHECK(invoke_int(vm, "switchPacked", "(I)I", args, 1, &value) && value == -1, "packed-switch default -> -1");
    args[0].i = -5; args[0].j = -5;
    CHECK(invoke_int(vm, "switchSparse", "(I)I", args, 1, &value) && value == 10, "sparse-switch key -5 -> 10");
    args[0].i = 7; args[0].j = 7;
    CHECK(invoke_int(vm, "switchSparse", "(I)I", args, 1, &value) && value == 20, "sparse-switch key 7 -> 20");
    args[0].i = 100; args[0].j = 100;
    CHECK(invoke_int(vm, "switchSparse", "(I)I", args, 1, &value) && value == 30, "sparse-switch key 100 -> 30");
    args[0].i = 0; args[0].j = 0;
    CHECK(invoke_int(vm, "switchSparse", "(I)I", args, 1, &value) && value == -1, "sparse-switch default -> -1");

    CHECK(invoke_int(vm, "throwCatch", "()I", NULL, 0, &value) && value == 5, "throw + typed catch -> 5");
    CHECK(invoke_int(vm, "castFail", "()I", NULL, 0, &value) && value == -1, "check-cast mismatch caught -> -1");

    args[0].kind = DV_KIND_INT; args[0].i = 20; args[0].j = 20;
    args[1].kind = DV_KIND_INT; args[1].i = 22; args[1].j = 22;
    CHECK(invoke_int(vm, "rangeSum", "(II)I", args, 2, &value) && value == 42, "invoke-static/range add(20,22)=42");
    CHECK(invoke_int(vm, "filled", "()I", NULL, 0, &value) && value == 4, "filled-new-array first+length=4");
    CHECK(invoke_int(vm, "invokeInterface", "()I", NULL, 0, &value) && value == 42, "invoke-interface add(20,22)=42");
    CHECK(invoke_int(vm, "bumpCounter", "()I", NULL, 0, &value) && value == 1, "sget/sput static field=1");
    CHECK(invoke_int(vm, "bumpCounter", "()I", NULL, 0, &value) && value == 2, "sget/sput static field=2");

    {
        dv_value wide;
        memset(&wide, 0, sizeof(wide));
        wide.kind = DV_KIND_LONG;
        wide.j = 10;
        dv_value out;
        memset(&out, 0, sizeof(out));
        char local_err[512];
        rc = dv_vm_static_invoke(vm, "LTest;", "longMath", "(J)J", &wide, 1, &out,
                                 local_err, sizeof(local_err));
        CHECK(rc == 0 && out.kind == DV_KIND_LONG && out.j == 35, "longMath(10)=35");
        memset(&out, 0, sizeof(out));
        rc = dv_vm_static_invoke(vm, "LTest;", "doubleMath", "()D", NULL, 0, &out,
                                 local_err, sizeof(local_err));
        CHECK(rc == 0 && out.kind == DV_KIND_DOUBLE && fabs(out.d - 7.75) < 1e-9,
              "doubleMath()=7.75");
    }
    CHECK(invoke_int(vm, "cmpFloat", "()I", NULL, 0, &value) && value == -1, "cmpg-float 1.0 vs 2.0 = -1");
    CHECK(invoke_int(vm, "cmpDouble", "()I", NULL, 0, &value) && value == -1, "cmpl-double 1.5 vs 2.5 = -1");

    printf("Inheritance and dispatch:\n");
    {
        uint32_t derived = 0;
        rc = dv_vm_new_instance(vm, "LDerived;", &derived, err, sizeof(err));
        CHECK(rc == 0 && derived != 0, "new_instance LDerived");
        dv_value out;
        memset(&out, 0, sizeof(out));
        rc = dv_vm_invoke_ref(vm, derived, "value", "()I", NULL, 0, &out, err, sizeof(err));
        CHECK(rc == 0 && out.i == 7, "virtual override LDerived.value=7");
        memset(&out, 0, sizeof(out));
        rc = dv_vm_invoke_ref(vm, derived, "callSuper", "()I", NULL, 0, &out, err, sizeof(err));
        CHECK(rc == 0 && out.i == 6, "invoke-super LBase.value+1=6");
        memset(&out, 0, sizeof(out));
        rc = dv_vm_invoke_ref(vm, derived, "callVirtual", "()I", NULL, 0, &out, err, sizeof(err));
        CHECK(rc == 0 && out.i == 7, "invoke-virtual dispatches override=7");
        memset(&out, 0, sizeof(out));
        rc = dv_vm_invoke_ref(vm, derived, "add", "(II)I", args, 2, &out, err, sizeof(err));
        CHECK(rc == 0 && out.i == 42, "inherited LBase.add(20,22)=42");
        memset(&out, 0, sizeof(out));
        rc = dv_vm_invoke_ref(vm, derived, "callInterfaceDefault", "()I", NULL, 0, &out, err, sizeof(err));
        CHECK(rc == 0 && out.i == 9, "invoke-super interface default=9");

        uint32_t base = dv_new_object(vm, "LBase;");
        memset(&out, 0, sizeof(out));
        rc = dv_vm_invoke_ref(vm, base, "value", "()I", NULL, 0, &out, err, sizeof(err));
        CHECK(rc == 0 && out.i == 5, "LBase.value=5");
    }

    printf("Lambda, interface and bridge dispatch:\n");
    {
        uint32_t lambda = 0;
        rc = dv_vm_new_instance(vm, "LLambda;", &lambda, err, sizeof(err));
        CHECK(rc == 0 && lambda != 0, "new_instance LLambda");
        dv_value out;
        memset(&out, 0, sizeof(out));
        rc = dv_vm_invoke_ref(vm, lambda, "invoke", "()Ljava/lang/Object;", NULL, 0, &out, err, sizeof(err));
        const char *lambda_text = (rc == 0 && out.kind == DV_KIND_OBJECT) ? dv_string_cstr(vm, out.ref) : NULL;
        CHECK(lambda_text != NULL && strcmp(lambda_text, "lambda") == 0,
              "lambda invoke()Object runs DEX body (not Object)");

        memset(&out, 0, sizeof(out));
        rc = dv_vm_invoke_ref(vm, lambda, "invoke", "()D", NULL, 0, &out, err, sizeof(err));
        lambda_text = (rc == 0 && out.kind == DV_KIND_OBJECT) ? dv_string_cstr(vm, out.ref) : NULL;
        CHECK(rc == 0 && lambda_text != NULL && strcmp(lambda_text, "lambda") == 0,
              "covariant invoke()D resolves to the lambda method");
        CHECK(object_native_calls == 0, "Object native handler not used for lambda invoke");

        dv_value call_out;
        memset(&call_out, 0, sizeof(call_out));
        rc = dv_vm_static_invoke(vm, "LTest;", "lambdaCall", "()Ljava/lang/String;", NULL, 0,
                                 &call_out, err, sizeof(err));
        const char *call_text = (rc == 0 && call_out.kind == DV_KIND_OBJECT) ? dv_string_cstr(vm, call_out.ref) : NULL;
        CHECK(call_text != NULL && strcmp(call_text, "lambda") == 0,
              "invoke-interface on lambda runs DEX body");
        CHECK(object_native_calls == 0, "Object native handler not used for invoke-interface");

        char sig[128];
        memset(sig, 0, sizeof(sig));
        rc = dv_vm_resolve_signature(vm, lambda, "invoke", 0, sig, sizeof(sig));
        CHECK(rc == DV_OK && strcmp(sig, "()Ljava/lang/Object;") == 0,
              "resolve_signature lambda invoke()Object");

        memset(&out, 0, sizeof(out));
        rc = dv_vm_invoke_ref(vm, lambda, "doesNotExist", "()V", NULL, 0, &out, err, sizeof(err));
        CHECK(rc != 0, "missing method on lambda reports an error");
        memset(&out, 0, sizeof(out));
        rc = dv_vm_invoke_ref(vm, lambda, "invoke", "()Ljava/lang/Object;", NULL, 0, &out, err, sizeof(err));
        lambda_text = (rc == 0 && out.kind == DV_KIND_OBJECT) ? dv_string_cstr(vm, out.ref) : NULL;
        CHECK(rc == 0 && lambda_text != NULL && strcmp(lambda_text, "lambda") == 0,
              "invoke works after a failed call");
    }

    {
        int object_calls_before = object_native_calls;
        uint32_t impl = 0;
        rc = dv_vm_new_instance(vm, "LDefaultImpl;", &impl, err, sizeof(err));
        dv_value out;
        memset(&out, 0, sizeof(out));
        if (rc == 0) rc = dv_vm_invoke_ref(vm, impl, "defaultValue", "()I", NULL, 0, &out, err, sizeof(err));
        CHECK(rc == 0 && out.i == 11, "DEX interface default method found before Object");
        CHECK(object_native_calls == object_calls_before, "Object native handler not used for interface default");
        char sig[128];
        memset(sig, 0, sizeof(sig));
        rc = dv_vm_resolve_signature(vm, impl, "defaultValue", 0, sig, sizeof(sig));
        CHECK(rc == DV_OK && strcmp(sig, "()I") == 0, "resolve_signature finds an interface default method");
    }

    {
        uint32_t bridge = 0;
        rc = dv_vm_new_instance(vm, "LBridge;", &bridge, err, sizeof(err));
        dv_value out;
        memset(&out, 0, sizeof(out));
        if (rc == 0) rc = dv_vm_invoke_ref(vm, bridge, "get", "()Ljava/lang/Object;", NULL, 0, &out, err, sizeof(err));
        const char *bridge_text = (rc == 0 && out.kind == DV_KIND_OBJECT) ? dv_string_cstr(vm, out.ref) : NULL;
        CHECK(rc == 0 && bridge_text != NULL && strcmp(bridge_text, "bridge") == 0,
              "covariant get()Object resolves get()String");
        char sig[128];
        memset(sig, 0, sizeof(sig));
        rc = dv_vm_resolve_signature(vm, bridge, "get", 0, sig, sizeof(sig));
        CHECK(rc == DV_OK && strcmp(sig, "()Ljava/lang/String;") == 0,
              "resolve_signature returns the covariant String signature");
    }

    {
        uint32_t native_lambda = 0;
        rc = dv_vm_new_instance(vm, "LLambdaNative;", &native_lambda, err, sizeof(err));
        dv_value out;
        memset(&out, 0, sizeof(out));
        if (rc == 0) rc = dv_vm_invoke_ref(vm, native_lambda, "ping", "()I", NULL, 0, &out, err, sizeof(err));
        CHECK(rc == 0 && out.i == 77 && native_iface_calls == 1,
              "native interface handler chosen before Object");
    }

    {
        char sig[128];
        memset(sig, 0, sizeof(sig));
        rc = dv_vm_resolve_signature(vm, 0, "setX", 1, sig, sizeof(sig));
        CHECK(rc != DV_OK, "resolve_signature rejects an invalid receiver");

        uint32_t test_instance = 0;
        rc = dv_vm_new_instance(vm, "LTest;", &test_instance, err, sizeof(err));
        memset(sig, 0, sizeof(sig));
        rc = dv_vm_resolve_signature(vm, test_instance, "setX", 1, sig, sizeof(sig));
        CHECK(rc == DV_OK && strcmp(sig, "(I)V") == 0, "resolve_signature LTest.setX/1");
        memset(sig, 0, sizeof(sig));
        rc = dv_vm_resolve_signature(vm, test_instance, "setX", 0, sig, sizeof(sig));
        CHECK(rc == DV_ERR_NOT_FOUND, "resolve_signature wrong arity is not found");
        memset(sig, 0, sizeof(sig));
        rc = dv_vm_resolve_signature(vm, test_instance, "getX", 0, sig, sizeof(sig));
        CHECK(rc == DV_OK && strcmp(sig, "()I") == 0, "resolve_signature LTest.getX/0");
        memset(sig, 0, sizeof(sig));
        rc = dv_vm_resolve_signature(vm, test_instance, "missing", 0, sig, sizeof(sig));
        CHECK(rc == DV_ERR_NOT_FOUND, "resolve_signature missing method is not found");
    }

    {
        /* Without a registered Object handler, the default handler receives the unregistered
         * interface descriptor rather than java.lang.Object. */
        dv_vm_config config2;
        memset(&config2, 0, sizeof(config2));
        config2.handler = native_fallback_handler;
        dv_vm *vm2 = NULL;
        rc = dv_vm_create(&config2, &vm2, err, sizeof(err));
        if (rc == 0 && vm2) {
            dv_vm_add_dex(vm2, dex, err, sizeof(err));
            uint32_t custom = 0;
            rc = dv_vm_new_instance(vm2, "LCustomImpl;", &custom, err, sizeof(err));
            dv_value out;
            memset(&out, 0, sizeof(out));
            if (rc == 0) rc = dv_vm_invoke_ref(vm2, custom, "custom", "()I", NULL, 0, &out, err, sizeof(err));
            CHECK(rc == 0 && out.i == 55 && fallback_interface_calls == 1 &&
                      strcmp(fallback_interface_desc, "LCustomIface;") == 0,
                  "default handler receives the owning interface, not Object");
            dv_vm_destroy(vm2);
        } else {
            CHECK(0, "second VM for fallback test");
        }
    }

    {
        dv_value out;
        char local_err[512];
        rc = dv_vm_static_invoke(vm, "LTest;", "doesNotExist", "()V", NULL, 0, &out,
                                 local_err, sizeof(local_err));
        CHECK(rc != 0, "unknown method reports an error");
        int value_after = 0;
        dv_value add_args[2];
        memset(add_args, 0, sizeof(add_args));
        add_args[0].kind = DV_KIND_INT; add_args[0].i = 20; add_args[0].j = 20;
        add_args[1].kind = DV_KIND_INT; add_args[1].i = 22; add_args[1].j = 22;
        CHECK(invoke_int(vm, "add", "(II)I", add_args, 2, &value_after) && value_after == 42,
              "call after a failed static invoke still works");
    }

    dv_vm_destroy(vm);
    dv_dex_free(dex);
    free(data);

    printf(failures == 0 ? "PASS\n" : "FAILURES: %d\n", failures);
    return failures == 0 ? 0 : 1;
}
