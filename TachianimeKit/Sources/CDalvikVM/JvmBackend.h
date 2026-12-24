/*
 * JvmBackend — additional entry points of the bjvm-backed Dalvik engine.
 *
 * CDalvikVM.h exposes the historical engine API. These functions connect it
 * to the embedded JVM runtime:
 *   - the directory that holds jdk23.jar and the Kotlin runtime jars;
 *   - the per-extension JAR produced once by DexToClass at install time;
 *   - a direct helper for that install-time DEX -> JAR conversion.
 */
#ifndef TACHIANIME_JVM_BACKEND_H
#define TACHIANIME_JVM_BACKEND_H

#include "CDalvikVM.h"

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Directory holding jdk23.jar and the Kotlin runtime JARs. Must be called before
 * the first DEX is added or the first VM operation that needs the JVM. */
DV_API int dv_vm_set_runtime_dir(dv_vm *vm, const char *directory);

/* Registers a cached extension JAR (built by dv_dex_to_jar_cache) used as the
 * class source for the DEX images added to this VM. Call before the first
 * operation that needs the JVM. */
DV_API void dv_vm_set_cached_jar(dv_vm *vm, const char *jar_path);

/* Converts one or more DEX images into a stored-entry JAR (no compression).
 * Returns 0 on success; writes a message into `err` on failure. */
DV_API int dv_dex_to_jar_cache(const uint8_t *const *dex_images, const size_t *dex_sizes,
                               size_t dex_count, const char *jar_path, char *err,
                               size_t err_len);

#ifdef __cplusplus
}
#endif

#endif /* TACHIANIME_JVM_BACKEND_H */
