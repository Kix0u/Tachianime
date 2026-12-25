/* Fallback natives for sun.util.calendar.ZoneInfoFile and java.time.zone.TzdbZoneRulesProvider. */
/*
 * Generic fallback implementations for the JDK time-zone loaders.
 *
 * jdk23.jar is shipped without the external tzdb.dat / modular runtime image.
 * The stock sunrise ZoneInfoFile and TzdbZoneRulesProvider initializers throw
 * FileNotFoundException, which poisons TimeZone, Calendar, SimpleDateFormat,
 * ZoneId and DateTimeFormatter through ExceptionInInitializerError. These
 * replacements expose the same method signatures as native methods and serve
 * a deterministic GMT/UTC fallback plus the standard IANA zone identifiers so
 * every initializer and lookup succeeds without external data files.
 */
#include "cached_classdescs.h"
#include <natives-dsl.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const char *const TJV_ZONE_IDS[] = {
    "UTC",
    "GMT",
    "Etc/UTC",
    "Etc/GMT",
    "Europe/Andorra",
    "Asia/Dubai",
    "Asia/Kabul",
    "America/Antigua",
    "America/Anguilla",
    "Europe/Tirane",
    "Asia/Yerevan",
    "Africa/Luanda",
    "Antarctica/McMurdo",
    "Antarctica/Casey",
    "Antarctica/Davis",
    "Antarctica/DumontDUrville",
    "Antarctica/Mawson",
    "Antarctica/Palmer",
    "Antarctica/Rothera",
    "Antarctica/Syowa",
    "Antarctica/Troll",
    "Antarctica/Vostok",
    "America/Argentina/Buenos_Aires",
    "America/Argentina/Cordoba",
    "America/Argentina/Salta",
    "America/Argentina/Jujuy",
    "America/Argentina/Tucuman",
    "America/Argentina/Catamarca",
    "America/Argentina/La_Rioja",
    "America/Argentina/San_Juan",
    "America/Argentina/Mendoza",
    "America/Argentina/San_Luis",
    "America/Argentina/Rio_Gallegos",
    "America/Argentina/Ushuaia",
    "Pacific/Pago_Pago",
    "Europe/Vienna",
    "Australia/Lord_Howe",
    "Antarctica/Macquarie",
    "Australia/Hobart",
    "Australia/Melbourne",
    "Australia/Sydney",
    "Australia/Broken_Hill",
    "Australia/Brisbane",
    "Australia/Lindeman",
    "Australia/Adelaide",
    "Australia/Darwin",
    "Australia/Perth",
    "Australia/Eucla",
    "America/Aruba",
    "Europe/Mariehamn",
    "Asia/Baku",
    "Europe/Sarajevo",
    "America/Barbados",
    "Asia/Dhaka",
    "Europe/Brussels",
    "Africa/Ouagadougou",
    "Europe/Sofia",
    "Asia/Bahrain",
    "Africa/Bujumbura",
    "Africa/Porto-Novo",
    "America/St_Barthelemy",
    "Atlantic/Bermuda",
    "Asia/Brunei",
    "America/La_Paz",
    "America/Kralendijk",
    "America/Noronha",
    "America/Belem",
    "America/Fortaleza",
    "America/Recife",
    "America/Araguaina",
    "America/Maceio",
    "America/Bahia",
    "America/Sao_Paulo",
    "America/Campo_Grande",
    "America/Cuiaba",
    "America/Santarem",
    "America/Porto_Velho",
    "America/Boa_Vista",
    "America/Manaus",
    "America/Eirunepe",
    "America/Rio_Branco",
    "America/Nassau",
    "Asia/Thimphu",
    "Africa/Gaborone",
    "Europe/Minsk",
    "America/Belize",
    "America/St_Johns",
    "America/Halifax",
    "America/Glace_Bay",
    "America/Moncton",
    "America/Goose_Bay",
    "America/Blanc-Sablon",
    "America/Toronto",
    "America/Iqaluit",
    "America/Atikokan",
    "America/Winnipeg",
    "America/Resolute",
    "America/Rankin_Inlet",
    "America/Regina",
    "America/Swift_Current",
    "America/Edmonton",
    "America/Cambridge_Bay",
    "America/Inuvik",
    "America/Vancouver",
    "America/Creston",
    "America/Dawson_Creek",
    "America/Fort_Nelson",
    "America/Whitehorse",
    "America/Dawson",
    "Indian/Cocos",
    "Africa/Kinshasa",
    "Africa/Lubumbashi",
    "Africa/Bangui",
    "Africa/Brazzaville",
    "Europe/Zurich",
    "Africa/Abidjan",
    "Pacific/Rarotonga",
    "America/Santiago",
    "America/Coyhaique",
    "America/Punta_Arenas",
    "Pacific/Easter",
    "Africa/Douala",
    "Asia/Shanghai",
    "Asia/Urumqi",
    "America/Bogota",
    "America/Costa_Rica",
    "America/Havana",
    "Atlantic/Cape_Verde",
    "America/Curacao",
    "Indian/Christmas",
    "Asia/Nicosia",
    "Asia/Famagusta",
    "Europe/Prague",
    "Europe/Berlin",
    "Europe/Busingen",
    "Africa/Djibouti",
    "Europe/Copenhagen",
    "America/Dominica",
    "America/Santo_Domingo",
    "Africa/Algiers",
    "America/Guayaquil",
    "Pacific/Galapagos",
    "Europe/Tallinn",
    "Africa/Cairo",
    "Africa/El_Aaiun",
    "Africa/Asmara",
    "Europe/Madrid",
    "Africa/Ceuta",
    "Atlantic/Canary",
    "Africa/Addis_Ababa",
    "Europe/Helsinki",
    "Pacific/Fiji",
    "Atlantic/Stanley",
    "Pacific/Chuuk",
    "Pacific/Pohnpei",
    "Pacific/Kosrae",
    "Atlantic/Faroe",
    "Europe/Paris",
    "Africa/Libreville",
    "Europe/London",
    "America/Grenada",
    "Asia/Tbilisi",
    "America/Cayenne",
    "Europe/Guernsey",
    "Africa/Accra",
    "Europe/Gibraltar",
    "America/Nuuk",
    "America/Danmarkshavn",
    "America/Scoresbysund",
    "America/Thule",
    "Africa/Banjul",
    "Africa/Conakry",
    "America/Guadeloupe",
    "Africa/Malabo",
    "Europe/Athens",
    "Atlantic/South_Georgia",
    "America/Guatemala",
    "Pacific/Guam",
    "Africa/Bissau",
    "America/Guyana",
    "Asia/Hong_Kong",
    "America/Tegucigalpa",
    "Europe/Zagreb",
    "America/Port-au-Prince",
    "Europe/Budapest",
    "Asia/Jakarta",
    "Asia/Pontianak",
    "Asia/Makassar",
    "Asia/Jayapura",
    "Europe/Dublin",
    "Asia/Jerusalem",
    "Europe/Isle_of_Man",
    "Asia/Kolkata",
    "Indian/Chagos",
    "Asia/Baghdad",
    "Asia/Tehran",
    "Atlantic/Reykjavik",
    "Europe/Rome",
    "Europe/Jersey",
    "America/Jamaica",
    "Asia/Amman",
    "Asia/Tokyo",
    "Africa/Nairobi",
    "Asia/Bishkek",
    "Asia/Phnom_Penh",
    "Pacific/Tarawa",
    "Pacific/Kanton",
    "Pacific/Kiritimati",
    "Indian/Comoro",
    "America/St_Kitts",
    "Asia/Pyongyang",
    "Asia/Seoul",
    "Asia/Kuwait",
    "America/Cayman",
    "Asia/Almaty",
    "Asia/Qyzylorda",
    "Asia/Qostanay",
    "Asia/Aqtobe",
    "Asia/Aqtau",
    "Asia/Atyrau",
    "Asia/Oral",
    "Asia/Vientiane",
    "Asia/Beirut",
    "America/St_Lucia",
    "Europe/Vaduz",
    "Asia/Colombo",
    "Africa/Monrovia",
    "Africa/Maseru",
    "Europe/Vilnius",
    "Europe/Luxembourg",
    "Europe/Riga",
    "Africa/Tripoli",
    "Africa/Casablanca",
    "Europe/Monaco",
    "Europe/Chisinau",
    "Europe/Podgorica",
    "America/Marigot",
    "Indian/Antananarivo",
    "Pacific/Majuro",
    "Pacific/Kwajalein",
    "Europe/Skopje",
    "Africa/Bamako",
    "Asia/Yangon",
    "Asia/Ulaanbaatar",
    "Asia/Hovd",
    "Asia/Macau",
    "Pacific/Saipan",
    "America/Martinique",
    "Africa/Nouakchott",
    "America/Montserrat",
    "Europe/Malta",
    "Indian/Mauritius",
    "Indian/Maldives",
    "Africa/Blantyre",
    "America/Mexico_City",
    "America/Cancun",
    "America/Merida",
    "America/Monterrey",
    "America/Matamoros",
    "America/Chihuahua",
    "America/Ciudad_Juarez",
    "America/Ojinaga",
    "America/Mazatlan",
    "America/Bahia_Banderas",
    "America/Hermosillo",
    "America/Tijuana",
    "Asia/Kuala_Lumpur",
    "Asia/Kuching",
    "Africa/Maputo",
    "Africa/Windhoek",
    "Pacific/Noumea",
    "Africa/Niamey",
    "Pacific/Norfolk",
    "Africa/Lagos",
    "America/Managua",
    "Europe/Amsterdam",
    "Europe/Oslo",
    "Asia/Kathmandu",
    "Pacific/Nauru",
    "Pacific/Niue",
    "Pacific/Auckland",
    "Pacific/Chatham",
    "Asia/Muscat",
    "America/Panama",
    "America/Lima",
    "Pacific/Tahiti",
    "Pacific/Marquesas",
    "Pacific/Gambier",
    "Pacific/Port_Moresby",
    "Pacific/Bougainville",
    "Asia/Manila",
    "Asia/Karachi",
    "Europe/Warsaw",
    "America/Miquelon",
    "Pacific/Pitcairn",
    "America/Puerto_Rico",
    "Asia/Gaza",
    "Asia/Hebron",
    "Europe/Lisbon",
    "Atlantic/Madeira",
    "Atlantic/Azores",
    "Pacific/Palau",
    "America/Asuncion",
    "Asia/Qatar",
    "Indian/Reunion",
    "Europe/Bucharest",
    "Europe/Belgrade",
    "Europe/Kaliningrad",
    "Europe/Moscow",
    "Europe/Simferopol",
    "Europe/Kirov",
    "Europe/Volgograd",
    "Europe/Astrakhan",
    "Europe/Saratov",
    "Europe/Ulyanovsk",
    "Europe/Samara",
    "Asia/Yekaterinburg",
    "Asia/Omsk",
    "Asia/Novosibirsk",
    "Asia/Barnaul",
    "Asia/Tomsk",
    "Asia/Novokuznetsk",
    "Asia/Krasnoyarsk",
    "Asia/Irkutsk",
    "Asia/Chita",
    "Asia/Yakutsk",
    "Asia/Khandyga",
    "Asia/Vladivostok",
    "Asia/Ust-Nera",
    "Asia/Magadan",
    "Asia/Sakhalin",
    "Asia/Srednekolymsk",
    "Asia/Kamchatka",
    "Asia/Anadyr",
    "Africa/Kigali",
    "Asia/Riyadh",
    "Pacific/Guadalcanal",
    "Indian/Mahe",
    "Africa/Khartoum",
    "Europe/Stockholm",
    "Asia/Singapore",
    "Atlantic/St_Helena",
    "Europe/Ljubljana",
    "Arctic/Longyearbyen",
    "Europe/Bratislava",
    "Africa/Freetown",
    "Europe/San_Marino",
    "Africa/Dakar",
    "Africa/Mogadishu",
    "America/Paramaribo",
    "Africa/Juba",
    "Africa/Sao_Tome",
    "America/El_Salvador",
    "America/Lower_Princes",
    "Asia/Damascus",
    "Africa/Mbabane",
    "America/Grand_Turk",
    "Africa/Ndjamena",
    "Indian/Kerguelen",
    "Africa/Lome",
    "Asia/Bangkok",
    "Asia/Dushanbe",
    "Pacific/Fakaofo",
    "Asia/Dili",
    "Asia/Ashgabat",
    "Africa/Tunis",
    "Pacific/Tongatapu",
    "Europe/Istanbul",
    "America/Port_of_Spain",
    "Pacific/Funafuti",
    "Asia/Taipei",
    "Africa/Dar_es_Salaam",
    "Europe/Kyiv",
    "Africa/Kampala",
    "Pacific/Midway",
    "Pacific/Wake",
    "America/New_York",
    "America/Detroit",
    "America/Kentucky/Louisville",
    "America/Kentucky/Monticello",
    "America/Indiana/Indianapolis",
    "America/Indiana/Vincennes",
    "America/Indiana/Winamac",
    "America/Indiana/Marengo",
    "America/Indiana/Petersburg",
    "America/Indiana/Vevay",
    "America/Chicago",
    "America/Indiana/Tell_City",
    "America/Indiana/Knox",
    "America/Menominee",
    "America/North_Dakota/Center",
    "America/North_Dakota/New_Salem",
    "America/North_Dakota/Beulah",
    "America/Denver",
    "America/Boise",
    "America/Phoenix",
    "America/Los_Angeles",
    "America/Anchorage",
    "America/Juneau",
    "America/Sitka",
    "America/Metlakatla",
    "America/Yakutat",
    "America/Nome",
    "America/Adak",
    "Pacific/Honolulu",
    "America/Montevideo",
    "Asia/Samarkand",
    "Asia/Tashkent",
    "Europe/Vatican",
    "America/St_Vincent",
    "America/Caracas",
    "America/Tortola",
    "America/St_Thomas",
    "Asia/Ho_Chi_Minh",
    "Pacific/Efate",
    "Pacific/Wallis",
    "Pacific/Apia",
    "Asia/Aden",
    "Indian/Mayotte",
    "Africa/Johannesburg",
    "Africa/Lusaka",
    "Africa/Harare",
    "Etc/Universal",
    "Etc/Zulu",
    "Universal",
    "Zulu",
    "US/Eastern",
    "US/Central",
    "US/Pacific",
    "US/Alaska",
    "US/Hawaii",
    "US/Arizona",
    "US/Mountain",
    "GMT+0",
    "GMT-0",
    "GMT0",
    "UTC+0",
    "UTC-0",
    "Etc/Greenwich",
    "Greenwich",
    "UCT",
};
static const int TJV_ZONE_ID_COUNT = (int)(sizeof(TJV_ZONE_IDS) / sizeof(TJV_ZONE_IDS[0]));

static slice tjv_slice(const char *text) {
  slice s;
  s.chars = (char *)text;
  s.len = (uint32_t)strlen(text);
  return s;
}

static classdesc *tjv_lookup_ready(vm_thread *thread, const char *name) {
  classdesc *cd = bootstrap_lookup_class_impl(thread, tjv_slice(name), false);
  if (!cd) {
    if (thread->current_exception)
      thread->current_exception = nullptr;
    return nullptr;
  }
  if (cd->state < CD_STATE_INITIALIZED) {
    initialize_class_t init = {.args = {thread, cd}};
    thread->stack.synchronous_depth++;
    future_t fut = initialize_class(&init);
    thread->stack.synchronous_depth--;
    if (fut.status != FUTURE_READY || cd->state != CD_STATE_INITIALIZED || thread->current_exception) {
      if (thread->current_exception)
        thread->current_exception = nullptr;
      return nullptr;
    }
  }
  return cd;
}

static int tjv_has_exception(vm_thread *thread) {
  if (thread->current_exception) {
    thread->current_exception = nullptr;
    return 1;
  }
  return 0;
}

static stack_value tjv_string_array(vm_thread *thread, int count) {
  vm *vm = thread->vm;
  obj_header *raw = CreateArray(thread, cached_classes(vm)->string->array_type, (int[]){count}, 1);
  if (!raw)
    return value_null();
  handle *arr = make_handle(thread, raw);
  if (!arr || !arr->obj) {
    if (arr)
      drop_handle(thread, arr);
    return value_null();
  }
  for (int i = 0; i < count; i++) {
    obj_header *s = MakeJStringFromCString(thread, TJV_ZONE_IDS[i], true);
    if (!s)
      break;
    ReferenceArrayStore(arr->obj, i, s);
  }
  stack_value result = {.obj = arr->obj};
  drop_handle(thread, arr);
  return result;
}

static stack_value tjv_zoneinfo_new(vm_thread *thread, obj_header *id_str, int raw_offset) {
  classdesc *zi = tjv_lookup_ready(thread, "sun/util/calendar/ZoneInfo");
  if (!zi)
    return value_null();
  cp_method *ctor = method_lookup(zi, STR("<init>"), STR("(Ljava/lang/String;I)V"), false, false);
  if (!ctor)
    return value_null();
  obj_header *obj = new_object(thread, zi);
  if (!obj)
    return value_null();
  handle *h = make_handle(thread, obj);
  if (!h || !h->obj) {
    if (h)
      drop_handle(thread, h);
    return value_null();
  }
  stack_value args[3] = {{.obj = obj}, {.obj = id_str}, {.i = raw_offset}};
  call_interpreter_synchronous(thread, ctor, args);
  if (tjv_has_exception(thread)) {
    drop_handle(thread, h);
    return value_null();
  }
  stack_value result = {.obj = obj};
  drop_handle(thread, h);
  return result;
}

DECLARE_NATIVE("sun/util/calendar", ZoneInfoFile, getZoneIds, "()[Ljava/lang/String;") {
  return tjv_string_array(thread, TJV_ZONE_ID_COUNT);
}

DECLARE_NATIVE_OVERLOADED("sun/util/calendar", ZoneInfoFile, getZoneIds, "(I)[Ljava/lang/String;", 2) {
  int raw_offset = args[0].i;
  if (raw_offset == 0)
    return tjv_string_array(thread, TJV_ZONE_ID_COUNT);
  return tjv_string_array(thread, 0);
}

DECLARE_NATIVE("sun/util/calendar", ZoneInfoFile, getZoneInfo, "(Ljava/lang/String;)Lsun/util/calendar/ZoneInfo;") {
  if (!args[0].handle || !args[0].handle->obj)
    return value_null();
  heap_string id = AsHeapString(args[0].handle->obj, on_oom);
  int len = (int)id.len;
  int custom = 0;
  if ((len > 3 && strncmp(id.chars, "GMT", 3) == 0) || (len > 3 && strncmp(id.chars, "UTC", 3) == 0) ||
      (len > 2 && strncmp(id.chars, "UT", 2) == 0 && (id.chars[2] == '+' || id.chars[2] == '-'))) {
    custom = 1;
  }
  free_heap_str(id);
  if (custom)
    return value_null();
  return tjv_zoneinfo_new(thread, args[0].handle->obj, 0);

on_oom:
  return value_null();
}

DECLARE_NATIVE("sun/util/calendar", ZoneInfoFile, getCustomTimeZone, "(Ljava/lang/String;I)Lsun/util/calendar/ZoneInfo;") {
  if (!args[0].handle || !args[0].handle->obj)
    return value_null();
  return tjv_zoneinfo_new(thread, args[0].handle->obj, args[1].i);
}

DECLARE_NATIVE("sun/util/calendar", ZoneInfoFile, toCustomID, "(I)Ljava/lang/String;") {
  int total_seconds = args[0].i / 1000;
  int sign = total_seconds < 0 ? -1 : 1;
  int abs_seconds = total_seconds < 0 ? -total_seconds : total_seconds;
  int hours = abs_seconds / 3600;
  int minutes = (abs_seconds % 3600) / 60;
  char buffer[64];
  if (hours == 0 && minutes == 0) {
    snprintf(buffer, sizeof(buffer), "GMT");
  } else {
    snprintf(buffer, sizeof(buffer), "GMT%c%02d:%02d", sign < 0 ? '-' : '+', hours, minutes);
  }
  return (stack_value){.obj = MakeJStringFromCString(thread, buffer, true)};
}

DECLARE_NATIVE("sun/util/calendar", ZoneInfoFile, getAliasMap, "()Ljava/util/Map;") {
  classdesc *collections = tjv_lookup_ready(thread, "java/util/Collections");
  if (!collections)
    return value_null();
  cp_method *empty = method_lookup(collections, STR("emptyMap"), STR("()Ljava/util/Map;"), false, false);
  if (!empty)
    return value_null();
  return call_interpreter_synchronous(thread, empty, (stack_value[]){});
}

DECLARE_NATIVE("sun/util/calendar", ZoneInfoFile, getVersion, "()Ljava/lang/String;") {
  return (stack_value){.obj = MakeJStringFromCString(thread, "GMT-fallback", true)};
}

DECLARE_NATIVE("sun/util/calendar", ZoneInfoFile, useOldMapping, "()Z") {
  return (stack_value){.i = 0};
}


/*
 * Generic fallback implementations for the JDK time-zone loaders.
 *
 * jdk23.jar is shipped without the external tzdb.dat / modular runtime image.
 * The stock sunrise ZoneInfoFile and TzdbZoneRulesProvider initializers throw
 * FileNotFoundException, which poisons TimeZone, Calendar, SimpleDateFormat,
 * ZoneId and DateTimeFormatter through ExceptionInInitializerError. These
 * replacements expose the same method signatures as native methods and serve
 * a deterministic GMT/UTC fallback plus the standard IANA zone identifiers so
 * every initializer and lookup succeeds without external data files.
 */
#include "cached_classdescs.h"
#include <natives-dsl.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
