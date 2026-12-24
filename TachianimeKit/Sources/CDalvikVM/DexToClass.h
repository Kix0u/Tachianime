/*
 * DexToClass — self-contained DEX (Dalvik EXecutable) to standard JVM
 * ".class" translator and JAR writer.
 *
 * Used by Tachianime to translate Android extension bytecode (classes.dex /
 * classes2.dex extracted from an APK) into standard class files that the
 * embedded C JVM can execute. The writer only emits STORED (uncompressed) ZIP
 * entries so that no zlib dependency is required.
 *
 * All inputs are untrusted: every read is bounds-checked and malformed images
 * produce an error string instead of crashing.
 */
#ifndef DEX_TO_CLASS_H
#define DEX_TO_CLASS_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* One translated class. `descriptor` is a DEX type descriptor ("Lcom/foo/Bar;"),
 * `class_name` is the internal JVM binary name ("com/foo/Bar"). */
typedef struct dex_class_output {
    char *descriptor;
    char *class_name;
    uint8_t *bytes;
    size_t size;
} dex_class_output;

typedef struct dex_conversion {
    dex_class_output *classes;
    size_t count;
    char error[512];
} dex_conversion;

/*
 * Converts every class defined in one DEX image to standard `.class` bytes.
 * Returns 0 on success and writes `*out` (free with dex_conversion_free()).
 * On failure returns nonzero, still writes `*out` when possible and fills
 * `conv->error` with a human-readable message.
 */
int dex_to_class_convert(const uint8_t *dex, size_t size, dex_conversion **out);
void dex_conversion_free(dex_conversion *conv);

/*
 * Converts a DEX image to a JAR file (stored ZIP entries, valid CRC32, plus
 * META-INF/MANIFEST.MF). Returns 0 on success, nonzero with a message in
 * `err` on failure.
 */
int dex_to_jar_convert(const uint8_t *dex, size_t size, const char *jar_path,
                       char *err, size_t err_len);

/*
 * Merges several DEX images (classes.dex, classes2.dex, ...) into one JAR.
 * Duplicate class names keep the first definition. Returns 0 on success.
 */
int dex_to_jar_convert_multi(const uint8_t *const *dex_images, const size_t *dex_sizes,
                             size_t dex_count, const char *jar_path, char *err,
                             size_t err_len);

#ifdef __cplusplus
}
#endif

#endif /* DEX_TO_CLASS_H */
