/*
 * Tachianime — DexToClass self-test.
 *
 * Converts the synthetic fixture DEX image to class files and a JAR, writes the
 * class files into <outdir>/classes (so bjvm can load them from a classpath),
 * validates the CAFEBABE header and rejects malformed input.
 *
 * Usage: selftest <fixture.dex> <outdir>
 */
#include "DexToClass.h"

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

static uint8_t *read_file(const char *path, size_t *size_out) {
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    if (fseek(f, 0, SEEK_END) != 0) {
        fclose(f);
        return NULL;
    }
    long length = ftell(f);
    if (length <= 0) {
        fclose(f);
        return NULL;
    }
    rewind(f);
    uint8_t *data = (uint8_t *)malloc((size_t)length);
    if (!data) {
        fclose(f);
        return NULL;
    }
    if (fread(data, 1, (size_t)length, f) != (size_t)length) {
        free(data);
        fclose(f);
        return NULL;
    }
    fclose(f);
    *size_out = (size_t)length;
    return data;
}

static int write_file(const char *path, const void *data, size_t size) {
    FILE *f = fopen(path, "wb");
    if (!f) return 0;
    int ok = fwrite(data, 1, size, f) == size;
    if (fclose(f) != 0) ok = 0;
    return ok;
}

static int class_has_name(const dex_conversion *conv, const char *name) {
    for (size_t i = 0; i < conv->count; i++) {
        if (strcmp(conv->classes[i].class_name, name) == 0) return 1;
    }
    return 0;
}

int main(int argc, char **argv) {
    if (argc != 3) {
        fprintf(stderr, "usage: %s <fixture.dex> <outdir>\n", argv[0]);
        return 2;
    }
    const char *dex_path = argv[1];
    const char *outdir = argv[2];

    size_t dex_size = 0;
    uint8_t *dex = read_file(dex_path, &dex_size);
    if (!dex) {
        fprintf(stderr, "cannot read %s\n", dex_path);
        return 1;
    }

    dex_conversion *conv = NULL;
    int rc = dex_to_class_convert(dex, dex_size, &conv);
    CHECK(rc == 0, "fixture DEX converts");
    CHECK(conv != NULL && conv->count > 0, "conversion yields classes");
    if (rc != 0 || !conv || conv->count == 0) {
        fprintf(stderr, "conversion error: %s\n", conv && conv->error[0] ? conv->error : "(none)");
        dex_conversion_free(conv);
        free(dex);
        return 1;
    }
    printf("  converted %zu classes\n", conv->count);

    int all_magic = 1;
    int all_major = 1;
    int all_minor = 1;
    for (size_t i = 0; i < conv->count; i++) {
        const dex_class_output *co = &conv->classes[i];
        if (co->size < 10 || co->bytes[0] != 0xCA || co->bytes[1] != 0xFE || co->bytes[2] != 0xBA ||
            co->bytes[3] != 0xBE) {
            all_magic = 0;
        }
        if (co->size < 10 || co->bytes[6] != 0x00 || co->bytes[7] != 0x31) all_major = 0;
        if (co->size < 10 || co->bytes[4] != 0x00 || co->bytes[5] != 0x00) all_minor = 0;
    }
    CHECK(all_magic, "every class starts with CAFEBABE");
    CHECK(all_minor && all_major, "every class is version 49.0");
    CHECK(class_has_name(conv, "Test"), "Test class present");
    CHECK(class_has_name(conv, "Derived"), "Derived class present");
    CHECK(class_has_name(conv, "Adder"), "Adder interface present");
    CHECK(class_has_name(conv, "Lambda"), "Lambda class present");

    char path[1024];
    snprintf(path, sizeof(path), "%s/classes", outdir);
    char cmd[1100];
    snprintf(cmd, sizeof(cmd), "mkdir -p '%s'", path);
    if (system(cmd) != 0) {
        fprintf(stderr, "cannot create %s\n", path);
        dex_conversion_free(conv);
        free(dex);
        return 1;
    }
    int write_ok = 1;
    for (size_t i = 0; i < conv->count; i++) {
        const dex_class_output *co = &conv->classes[i];
        snprintf(path, sizeof(path), "%s/classes/%s.class", outdir, co->class_name);
        if (!write_file(path, co->bytes, co->size)) {
            fprintf(stderr, "cannot write %s\n", path);
            write_ok = 0;
        }
    }
    CHECK(write_ok, "class files written to disk");

    snprintf(path, sizeof(path), "%s/converted.jar", outdir);
    char err[512] = {0};
    rc = dex_to_jar_convert(dex, dex_size, path, err, sizeof(err));
    CHECK(rc == 0, "single DEX converts to JAR");
    if (rc != 0) fprintf(stderr, "jar error: %s\n", err);

    size_t jar_size = 0;
    uint8_t *jar = read_file(path, &jar_size);
    CHECK(jar != NULL && jar_size > 22 && jar[0] == 'P' && jar[1] == 'K' && jar[2] == 0x03 && jar[3] == 0x04,
          "JAR starts with a stored ZIP local header");
    CHECK(jar != NULL && jar[0] == 'P' && jar_size > 4 && memcmp(jar + jar_size - 22, "PK\x05\x06", 4) == 0,
          "JAR ends with an end-of-central-directory record");
    free(jar);

    /* Multi-DEX merge with a duplicate image must keep one copy of each class. */
    const uint8_t *images[2] = {dex, dex};
    size_t sizes[2] = {dex_size, dex_size};
    snprintf(path, sizeof(path), "%s/merged.jar", outdir);
    memset(err, 0, sizeof(err));
    rc = dex_to_jar_convert_multi(images, sizes, 2, path, err, sizeof(err));
    CHECK(rc == 0, "duplicate DEX images merge into one JAR");
    if (rc != 0) fprintf(stderr, "merge error: %s\n", err);

    /* Malformed inputs must be rejected with a message. */
    uint8_t garbage[64];
    memset(garbage, 0x5A, sizeof(garbage));
    dex_conversion *bad = NULL;
    rc = dex_to_class_convert(garbage, sizeof(garbage), &bad);
    CHECK(rc != 0, "garbage input is rejected");
    CHECK(bad && bad->error[0] != 0, "garbage input reports an error message");
    dex_conversion_free(bad);

    uint8_t truncated[32];
    memcpy(truncated, dex, sizeof(truncated));
    bad = NULL;
    rc = dex_to_class_convert(truncated, sizeof(truncated), &bad);
    CHECK(rc != 0, "truncated DEX is rejected");
    dex_conversion_free(bad);

    memset(err, 0, sizeof(err));
    rc = dex_to_jar_convert(garbage, sizeof(garbage), path, err, sizeof(err));
    CHECK(rc != 0 && err[0] != 0, "JAR conversion rejects garbage with a message");

    dex_conversion_free(conv);
    free(dex);

    if (failures) {
        printf("dex_to_class selftest: %d failure(s)\n", failures);
        return 1;
    }
    printf("dex_to_class selftest: OK\n");
    return 0;
}
