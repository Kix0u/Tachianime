/*
 * Tachianime — executes classes translated from the fixture DEX on bjvm.
 *
 * Usage: run_translated <runtime_cp> <classpath>
 *   runtime_cp  ./jdk23.jar loaded from its own directory
 *   classpath   directory that holds the converted .class files
 */
#include "tjvm_bridge.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int failures = 0;

#define CHECK(cond, label)                                                     \
    do {                                                                       \
        if (cond) {                                                            \
            printf("  ok   %s\n", label);                                      \
        } else {                                                               \
            printf("  FAIL %s\n", label);                                      \
            failures++;                                                        \
        }                                                                      \
    } while (0)

static int call_int(tjvm_vm *vm, const char *cls, const char *name, const char *desc,
                    tjvm_object *receiver, const tjvm_value *args, int argc, int32_t *out,
                    char *err, size_t err_len) {
    tjvm_value result;
    memset(&result, 0, sizeof(result));
    int rc = tjvm_invoke(vm, cls, name, desc, receiver, args, argc, &result, err, err_len);
    if (rc != TJVM_OK) return 0;
    if (result.kind != TJVM_KIND_INT && result.kind != TJVM_KIND_BOOLEAN &&
        result.kind != TJVM_KIND_BYTE && result.kind != TJVM_KIND_CHAR &&
        result.kind != TJVM_KIND_SHORT) {
        return 0;
    }
    *out = result.i;
    return 1;
}

static tjvm_value int_arg(int32_t v) {
    tjvm_value a;
    memset(&a, 0, sizeof(a));
    a.kind = TJVM_KIND_INT;
    a.i = v;
    return a;
}

static tjvm_value long_arg(int64_t v) {
    tjvm_value a;
    memset(&a, 0, sizeof(a));
    a.kind = TJVM_KIND_LONG;
    a.j = v;
    return a;
}

static const char *call_string(tjvm_vm *vm, const char *cls, const char *name, const char *desc,
                               tjvm_object *receiver, char *buf, size_t buf_len) {
    tjvm_value result;
    memset(&result, 0, sizeof(result));
    char err[512] = {0};
    int rc = tjvm_invoke(vm, cls, name, desc, receiver, NULL, 0, &result, err, sizeof(err));
    if (rc != TJVM_OK || result.kind != TJVM_KIND_OBJECT || !result.obj) {
        fprintf(stderr, "call %s.%s failed (%d): %s\n", cls, name, rc, err);
        return NULL;
    }
    if (tjvm_string_utf8(vm, result.obj, buf, buf_len, NULL) != 0) return NULL;
    return buf;
}

int main(int argc, char **argv) {
    if (argc != 3) {
        fprintf(stderr, "usage: %s <runtime_cp> <classpath>\n", argv[0]);
        return 2;
    }
    char err[1024] = {0};
    tjvm_vm *vm = tjvm_vm_create(argv[2], argv[1], (size_t)64 << 20, err, sizeof(err));
    if (!vm) {
        fprintf(stderr, "VM creation failed: %s\n", err);
        return 1;
    }

    int32_t v = 0;
    char err2[512] = {0};
    tjvm_value a[2];

    /* Arithmetic and recursion. */
    a[0] = int_arg(20);
    a[1] = int_arg(22);
    CHECK(call_int(vm, "Test", "add", "(II)I", NULL, a, 2, &v, err2, sizeof(err2)) && v == 42,
          "Test.add(20,22)=42");
    a[0] = int_arg(5);
    CHECK(call_int(vm, "Test", "fact", "(I)I", NULL, a, 1, &v, err2, sizeof(err2)) && v == 120,
          "Test.fact(5)=120");

    /* Arrays. */
    CHECK(call_int(vm, "Test", "sumArray", "()I", NULL, NULL, 0, &v, err2, sizeof(err2)) && v == 42,
          "Test.sumArray()=42");
    CHECK(call_int(vm, "Test", "filled", "()I", NULL, NULL, 0, &v, err2, sizeof(err2)) && v == 4,
          "Test.filled()=4");

    /* Division and exception handlers. */
    a[0] = int_arg(84);
    a[1] = int_arg(2);
    CHECK(call_int(vm, "Test", "tryDiv", "(II)I", NULL, a, 2, &v, err2, sizeof(err2)) && v == 42,
          "Test.tryDiv(84,2)=42");
    a[0] = int_arg(1);
    a[1] = int_arg(0);
    CHECK(call_int(vm, "Test", "tryDiv", "(II)I", NULL, a, 2, &v, err2, sizeof(err2)) && v == -1,
          "Test.tryDiv(1,0) caught -> -1");
    a[0] = int_arg(7);
    a[1] = int_arg(-2);
    CHECK(call_int(vm, "Test", "tryDiv", "(II)I", NULL, a, 2, &v, err2, sizeof(err2)) && v == -3,
          "Test.tryDiv(7,-2)=-3");

    /* Strings and instance fields. */
    char text[256] = {0};
    CHECK(call_string(vm, "Test", "returnString", "()Ljava/lang/String;", NULL, text, sizeof(text)) != NULL &&
              strcmp(text, "hello") == 0,
          "Test.returnString()=hello");

    tjvm_object *test = tjvm_new_object(vm, "Test", err2, sizeof(err2));
    CHECK(test != NULL, "allocate Test instance");
    int rc = TJVM_ERR_INVALID;
    if (test) {
        tjvm_value ignored;
        memset(&ignored, 0, sizeof(ignored));
        rc = tjvm_invoke(vm, "Test", "<init>", "()V", test, NULL, 0, &ignored, err2, sizeof(err2));
    }
    CHECK(rc == TJVM_OK, "Test.<init>()V");
    CHECK(call_int(vm, "Test", "getX", "()I", test, NULL, 0, &v, err2, sizeof(err2)) && v == 7,
          "Test.getX()=7");
    a[0] = int_arg(33);
    tjvm_value ignored;
    memset(&ignored, 0, sizeof(ignored));
    rc = tjvm_invoke(vm, "Test", "setX", "(I)V", test, a, 1, &ignored, err2, sizeof(err2));
    CHECK(rc == TJVM_OK && call_int(vm, "Test", "getX", "()I", test, NULL, 0, &v, err2, sizeof(err2)) &&
              v == 33,
          "Test.setX(33) then getX()=33");

    /* Switches. */
    a[0] = int_arg(1);
    CHECK(call_int(vm, "Test", "switchPacked", "(I)I", NULL, a, 1, &v, err2, sizeof(err2)) && v == 10,
          "packed-switch key 1 -> 10");
    a[0] = int_arg(2);
    CHECK(call_int(vm, "Test", "switchPacked", "(I)I", NULL, a, 1, &v, err2, sizeof(err2)) && v == 20,
          "packed-switch key 2 -> 20");
    a[0] = int_arg(9);
    CHECK(call_int(vm, "Test", "switchPacked", "(I)I", NULL, a, 1, &v, err2, sizeof(err2)) && v == -1,
          "packed-switch default -> -1");
    a[0] = int_arg(-5);
    CHECK(call_int(vm, "Test", "switchSparse", "(I)I", NULL, a, 1, &v, err2, sizeof(err2)) && v == 10,
          "sparse-switch key -5 -> 10");
    a[0] = int_arg(7);
    CHECK(call_int(vm, "Test", "switchSparse", "(I)I", NULL, a, 1, &v, err2, sizeof(err2)) && v == 20,
          "sparse-switch key 7 -> 20");
    a[0] = int_arg(100);
    CHECK(call_int(vm, "Test", "switchSparse", "(I)I", NULL, a, 1, &v, err2, sizeof(err2)) && v == 30,
          "sparse-switch key 100 -> 30");
    a[0] = int_arg(0);
    CHECK(call_int(vm, "Test", "switchSparse", "(I)I", NULL, a, 1, &v, err2, sizeof(err2)) && v == -1,
          "sparse-switch default -> -1");

    /* Throw / catch / casts / static fields. */
    CHECK(call_int(vm, "Test", "throwCatch", "()I", NULL, NULL, 0, &v, err2, sizeof(err2)) && v == 5,
          "throw + typed catch -> 5");
    CHECK(call_int(vm, "Test", "castFail", "()I", NULL, NULL, 0, &v, err2, sizeof(err2)) && v == -1,
          "check-cast mismatch caught -> -1");
    CHECK(call_int(vm, "Test", "bumpCounter", "()I", NULL, NULL, 0, &v, err2, sizeof(err2)) && v == 1,
          "static field bump -> 1");
    CHECK(call_int(vm, "Test", "bumpCounter", "()I", NULL, NULL, 0, &v, err2, sizeof(err2)) && v == 2,
          "static field bump -> 2");

    /* Range invoke, interfaces, 64-bit and floating point. */
    a[0] = int_arg(20);
    a[1] = int_arg(22);
    CHECK(call_int(vm, "Test", "rangeSum", "(II)I", NULL, a, 2, &v, err2, sizeof(err2)) && v == 42,
          "invoke-static/range add=42");
    CHECK(call_int(vm, "Test", "invokeInterface", "()I", NULL, NULL, 0, &v, err2, sizeof(err2)) && v == 42,
          "invoke-interface add=42");
    CHECK(call_int(vm, "Test", "negIntMin", "()I", NULL, NULL, 0, &v, err2, sizeof(err2)) &&
              v == INT32_MIN,
          "neg-int INT32_MIN wraps");
    CHECK(call_int(vm, "Test", "cmpFloat", "()I", NULL, NULL, 0, &v, err2, sizeof(err2)) && v == -1,
          "cmpg-float 1.0 vs 2.0 = -1");
    CHECK(call_int(vm, "Test", "cmpDouble", "()I", NULL, NULL, 0, &v, err2, sizeof(err2)) && v == -1,
          "cmpl-double 1.5 vs 2.5 = -1");

    a[0] = long_arg(10);
    memset(&ignored, 0, sizeof(ignored));
    rc = tjvm_invoke(vm, "Test", "longMath", "(J)J", NULL, a, 1, &ignored, err2, sizeof(err2));
    CHECK(rc == TJVM_OK && ignored.kind == TJVM_KIND_LONG && ignored.j == 35, "longMath(10)=35");
    memset(&ignored, 0, sizeof(ignored));
    rc = tjvm_invoke(vm, "Test", "negLongMin", "()J", NULL, NULL, 0, &ignored, err2, sizeof(err2));
    CHECK(rc == TJVM_OK && ignored.kind == TJVM_KIND_LONG && ignored.j == INT64_MIN,
          "neg-long INT64_MIN wraps");
    memset(&ignored, 0, sizeof(ignored));
    rc = tjvm_invoke(vm, "Test", "doubleMath", "()D", NULL, NULL, 0, &ignored, err2, sizeof(err2));
    CHECK(rc == TJVM_OK && ignored.kind == TJVM_KIND_DOUBLE && fabs(ignored.d - 7.75) < 1e-9,
          "doubleMath()=7.75");

    /* Inheritance, interface default methods and lambda dispatch. */
    tjvm_object *derived = tjvm_new_object(vm, "Derived", err2, sizeof(err2));
    CHECK(derived != NULL, "allocate Derived instance");
    memset(&ignored, 0, sizeof(ignored));
    rc = derived ? tjvm_invoke(vm, "Derived", "<init>", "()V", derived, NULL, 0, &ignored, err2,
                               sizeof(err2))
                 : TJVM_ERR_INVALID;
    CHECK(rc == TJVM_OK, "Derived.<init>()V");
    CHECK(call_int(vm, "Derived", "value", "()I", derived, NULL, 0, &v, err2, sizeof(err2)) && v == 7,
          "Derived.value()=7");
    CHECK(call_int(vm, "Derived", "callSuper", "()I", derived, NULL, 0, &v, err2, sizeof(err2)) && v == 6,
          "Derived.callSuper()=6");
    CHECK(call_int(vm, "Derived", "callVirtual", "()I", derived, NULL, 0, &v, err2, sizeof(err2)) && v == 7,
          "Derived.callVirtual()=7");
    CHECK(call_int(vm, "Derived", "callInterfaceDefault", "()I", derived, NULL, 0, &v, err2, sizeof(err2)) &&
              v == 9,
          "Derived.callInterfaceDefault()=9");
    a[0] = int_arg(20);
    a[1] = int_arg(22);
    CHECK(call_int(vm, "Derived", "add", "(II)I", derived, a, 2, &v, err2, sizeof(err2)) && v == 42,
          "inherited Base.add(20,22)=42");

    tjvm_object *lambda = tjvm_new_object(vm, "Lambda", err2, sizeof(err2));
    if (lambda) {
        memset(&ignored, 0, sizeof(ignored));
        tjvm_invoke(vm, "Lambda", "<init>", "()V", lambda, NULL, 0, &ignored, err2, sizeof(err2));
    }
    CHECK(call_string(vm, "Lambda", "invoke", "()Ljava/lang/Object;", lambda, text, sizeof(text)) != NULL &&
              strcmp(text, "lambda") == 0,
          "Lambda.invoke() runs DEX body and returns lambda");

    tjvm_object *impl = tjvm_new_object(vm, "DefaultImpl", err2, sizeof(err2));
    if (impl) {
        memset(&ignored, 0, sizeof(ignored));
        tjvm_invoke(vm, "DefaultImpl", "<init>", "()V", impl, NULL, 0, &ignored, err2, sizeof(err2));
    }
    CHECK(call_int(vm, "DefaultImpl", "defaultValue", "()I", impl, NULL, 0, &v, err2, sizeof(err2)) &&
              v == 11,
          "DefaultImpl.defaultValue()=11 (interface default)");

    tjvm_object *bridge = tjvm_new_object(vm, "Bridge", err2, sizeof(err2));
    if (bridge) {
        memset(&ignored, 0, sizeof(ignored));
        tjvm_invoke(vm, "Bridge", "<init>", "()V", bridge, NULL, 0, &ignored, err2, sizeof(err2));
    }
    CHECK(call_string(vm, "Bridge", "get", "()Ljava/lang/String;", bridge, text, sizeof(text)) != NULL &&
              strcmp(text, "bridge") == 0,
          "Bridge.get()String returns bridge");

    tjvm_vm_destroy(vm);

    if (failures) {
        printf("translated execution: %d failure(s)\n", failures);
        return 1;
    }
    printf("translated execution: OK\n");
    return 0;
}
