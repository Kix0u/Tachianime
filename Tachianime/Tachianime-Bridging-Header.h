#ifndef TACHIANIME_BRIDGING_HEADER_H
#define TACHIANIME_BRIDGING_HEADER_H

/* C <-> Swift bridge for the embedded DEX/Dalvik engine (CDalvikVM target). */
#if __has_include(<CDalvikVM/CDalvikVM.h>)
#include <CDalvikVM/CDalvikVM.h>
#elif __has_include("CDalvikVM.h")
#include "CDalvikVM.h"
#endif

#endif /* TACHIANIME_BRIDGING_HEADER_H */
