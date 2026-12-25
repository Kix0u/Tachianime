#include <natives-dsl.h>

/* The bundled jdk23.jar has no tzdb.dat. Return a fixed, always-available
 * system zone ID so TimeZone.getDefault() and ZoneId.systemDefault() never
 * depend on external time-zone data files. */
DECLARE_NATIVE("java/util", TimeZone, getSystemTimeZoneID, "(Ljava/lang/String;)Ljava/lang/String;") {
  return (stack_value){.obj = MakeJStringFromCString(thread, "UTC", true)};
}

DECLARE_NATIVE("java/util", TimeZone, getSystemGMTOffsetID, "()Ljava/lang/String;") {
  return (stack_value){.obj = MakeJStringFromCString(thread, "GMT", true)};
}
