/* Tachianime: static configuration header generated for the vendored bjvm build.
 * Upstream CMake generates this from vm/config.h.in. The values below select a
 * portable interpreter-only configuration for iOS (arm64) and Linux. */
#ifndef CONFIG_H
#define CONFIG_H

#define HAVE_GETENV 1
#define DTRACE_ENABLED 0
#define DCHECKS_ENABLED 0
#define BJVM_INTERPRETER_ONLY 1

#if defined(__APPLE__)
#define HAVE_BYTESWAP_H 0
#define HAVE_OSBYTEORDER_H 1
#else
#define HAVE_BYTESWAP_H 1
#define HAVE_OSBYTEORDER_H 0
#endif

#if !defined(__BYTE_ORDER__)
#error "__BYTE_ORDER__ is not defined"
#endif
#define PLATFORM_LITTLE_ENDIAN (__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__)

#if HAVE_BYTESWAP_H
#include <byteswap.h>
#define bswap16 __bswap_16
#define bswap32 __bswap_32
#define bswap64 __bswap_64
#elif HAVE_OSBYTEORDER_H
#include <libkern/OSByteOrder.h>
#define bswap16 OSSwapInt16
#define bswap32 OSSwapInt32
#define bswap64 OSSwapInt64
#else
#error "no byte swap implementation available"
#endif

#endif
