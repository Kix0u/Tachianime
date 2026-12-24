/*
 * Local include bridge for the SwiftPM CDalvikVM target.
 *
 * The vendored JVM bridge lives at Vendor/bjvm/bridge/tjvm_bridge.h outside the
 * TachianimeKit package directory. SwiftPM cannot add header search paths that
 * escape the package root, so JvmBackend.c resolves "tjvm_bridge.h" to this
 * wrapper, which forwards to the vendored header with a relative path.
 */
#ifndef TACHIANIME_LOCAL_TJVM_BRIDGE_H
#define TACHIANIME_LOCAL_TJVM_BRIDGE_H

#include "../../../Vendor/bjvm/bridge/tjvm_bridge.h"

#endif /* TACHIANIME_LOCAL_TJVM_BRIDGE_H */
