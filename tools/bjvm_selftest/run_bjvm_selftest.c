/*
 * Tachianime — bjvm self-test.
 *
 * Boots the vendored bjvm interpreter through the Tachianime bridge and runs
 * the `main(String[])` method of a real compiled Java or Kotlin class file.
 *
 * Usage: run_bjvm_selftest <runtime_classpath> <classpath> <main_class>
 *   runtime_classpath  jar/dir containing java.base classes (jdk23.jar)
 *   classpath          colon-separated extension/fixture classpath
 *   main_class         slash-separated binary class name ("Main", "HelloKt")
 */
#include "tjvm_bridge.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    if (argc != 4) {
        fprintf(stderr, "usage: %s <runtime_cp> <classpath> <main_class>\n", argv[0]);
        return 2;
    }
    const char *runtime_cp = argv[1];
    const char *classpath = argv[2];
    const char *main_class = argv[3];

    char err[1024];
    err[0] = '\0';

    tjvm_vm *vm = tjvm_vm_create(classpath, runtime_cp, (size_t)64 << 20, err, sizeof(err));
    if (!vm) {
        fprintf(stderr, "bjvm selftest: create failed: %s\n", err);
        return 1;
    }

    int status = tjvm_ensure_class_initialized(vm, main_class, err, sizeof(err));
    if (status != TJVM_OK) {
        fprintf(stderr, "bjvm selftest: class %s init failed (%d): %s\n", main_class, status, err);
        tjvm_vm_destroy(vm);
        return 1;
    }

    tjvm_object *args_array = tjvm_new_array(vm, TJVM_KIND_OBJECT, "java/lang/String", 0, err, sizeof(err));
    if (!args_array) {
        fprintf(stderr, "bjvm selftest: String[] allocation failed: %s\n", err);
        tjvm_vm_destroy(vm);
        return 1;
    }

    tjvm_value main_arg;
    memset(&main_arg, 0, sizeof(main_arg));
    main_arg.kind = TJVM_KIND_OBJECT;
    main_arg.obj = args_array;

    tjvm_value result;
    memset(&result, 0, sizeof(result));
    status = tjvm_invoke(vm, main_class, "main", "([Ljava/lang/String;)V", NULL, &main_arg, 1, &result, err,
                         sizeof(err));
    printf("\n");
    if (status != TJVM_OK) {
        fprintf(stderr, "bjvm selftest: invoke %s.main failed (%d): %s\n", main_class, status, err);
        tjvm_vm_destroy(vm);
        return 1;
    }

    printf("SELFTEST_OK %s\n", main_class);
    tjvm_vm_destroy(vm);
    return 0;
}
