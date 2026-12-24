/* Tachianime: interpreter-only build of bjvm.
 *
 * The upstream tree ships a WebAssembly code generator ("dumb JIT") and a
 * macOS executable-memory arena helper (jit_allocator.c using mmap with
 * PROT_WRITE | PROT_EXEC). iOS forbids writable+executable pages, so both
 * files are excluded from the vendored build and the symbols the interpreter
 * references are stubbed here. No code is ever compiled or emitted, and no
 * executable memory is allocated.
 */
#include "dumb_jit.h"
#include "jit_allocator.h"

dumb_jit_result *dumb_jit_compile(cp_method *method, dumb_jit_options options) {
  (void)method;
  (void)options;
  return nullptr;
}

void free_dumb_jit_result(dumb_jit_result *result) {
  (void)result;
}

void initialize_jit_arena(void) {
  /* intentionally empty: interpreter-only mode */
}
