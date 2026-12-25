
#include "cached_classdescs.h"
#include "objects.h"
#include <natives-dsl.h>

#include <unistd.h>

// COPIED FROM https://github.com/openjdk/jdk/blob/jdk23/src/java.base/share/classes/jdk/internal/util/SystemProps.java
enum {
  _display_country_NDX = 0,
  _display_language_NDX = 1 + _display_country_NDX,
  _display_script_NDX = 1 + _display_language_NDX,
  _display_variant_NDX = 1 + _display_script_NDX,
  _file_encoding_NDX = 1 + _display_variant_NDX,
  _file_separator_NDX = 1 + _file_encoding_NDX,
  _format_country_NDX = 1 + _file_separator_NDX,
  _format_language_NDX = 1 + _format_country_NDX,
  _format_script_NDX = 1 + _format_language_NDX,
  _format_variant_NDX = 1 + _format_script_NDX,
  _ftp_nonProxyHosts_NDX = 1 + _format_variant_NDX,
  _ftp_proxyHost_NDX = 1 + _ftp_nonProxyHosts_NDX,
  _ftp_proxyPort_NDX = 1 + _ftp_proxyHost_NDX,
  _http_nonProxyHosts_NDX = 1 + _ftp_proxyPort_NDX,
  _http_proxyHost_NDX = 1 + _http_nonProxyHosts_NDX,
  _http_proxyPort_NDX = 1 + _http_proxyHost_NDX,
  _https_proxyHost_NDX = 1 + _http_proxyPort_NDX,
  _https_proxyPort_NDX = 1 + _https_proxyHost_NDX,
  _java_io_tmpdir_NDX = 1 + _https_proxyPort_NDX,
  _line_separator_NDX = 1 + _java_io_tmpdir_NDX,
  _os_arch_NDX = 1 + _line_separator_NDX,
  _os_name_NDX = 1 + _os_arch_NDX,
  _os_version_NDX = 1 + _os_name_NDX,
  _path_separator_NDX = 1 + _os_version_NDX,
  _socksNonProxyHosts_NDX = 1 + _path_separator_NDX,
  _socksProxyHost_NDX = 1 + _socksNonProxyHosts_NDX,
  _socksProxyPort_NDX = 1 + _socksProxyHost_NDX,
  _stderr_encoding_NDX = 1 + _socksProxyPort_NDX,
  _stdout_encoding_NDX = 1 + _stderr_encoding_NDX,
  _sun_arch_abi_NDX = 1 + _stdout_encoding_NDX,
  _sun_arch_data_model_NDX = 1 + _sun_arch_abi_NDX,
  _sun_cpu_endian_NDX = 1 + _sun_arch_data_model_NDX,
  _sun_cpu_isalist_NDX = 1 + _sun_cpu_endian_NDX,
  _sun_io_unicode_encoding_NDX = 1 + _sun_cpu_isalist_NDX,
  _sun_jnu_encoding_NDX = 1 + _sun_io_unicode_encoding_NDX,
  _sun_os_patch_level_NDX = 1 + _sun_jnu_encoding_NDX,
  _user_dir_NDX = 1 + _sun_os_patch_level_NDX,
  _user_home_NDX = 1 + _user_dir_NDX,
  _user_name_NDX = 1 + _user_home_NDX,
  FIXED_LENGTH = 1 + _user_name_NDX,
};

static handle *make_string_array(vm_thread *thread, int length) {
  handle *arr =
      make_handle(thread, CreateArray(thread, cached_classes(thread->vm)->string->array_type, (int[]){length}, 1));
  DCHECK(arr->obj);
  return arr;
}

// TODO read the properties from the VM instead of hardcoding them

/* The upstream module bootstrap needs a modular runtime image (jdk23/lib/modules)
 * which is absent when only jdk23.jar is bundled. Without a java.base module,
 * every JDK class mirror has a null Module, which makes standard library
 * initializers (Class.getResourceAsStream, StackTraceElement, Currency,
 * NumberFormat, TimeZone, ...) throw NullPointerException. Register a minimal
 * java.base Module object before the system properties are read so all
 * builtin classes (including already-loaded ones) get a non-null module. */
static void tjvm_ensure_java_base_module(vm_thread *thread) {
  static __thread int in_progress = 0;
  if (in_progress)
    return;
  in_progress = 1;
  vm *vm = thread->vm;
  if (!get_module(vm, STR("java.base"))) {
    classdesc *module_class = cached_classes(vm)->module;
    if (module_class && module_class->state >= CD_STATE_INITIALIZED) {
      obj_header *module = new_object(thread, module_class);
      if (module) {
        handle *module_handle = make_handle(thread, module);
        /* Keep the module unnamed (name left null): Module.isNamed() is false,
         * so Module.canUse/canRead/isOpen and Class.getResourceAsStream take
         * the permissive unnamed-module path instead of dereferencing module
         * descriptors that the missing modular runtime image never built. */
        StoreFieldObject(module, "java/lang/String", "name", nullptr);
        StoreFieldObject(module, "java/lang/ClassLoader", "loader", nullptr);
        define_module(vm, STR("java.base"), module);
        drop_handle(thread, module_handle);
      }
    }
  }

  /* ModuleBootstrap.boot() fails when no modular runtime image is bundled, which
   * leaves System.bootLayer null. Seed an empty boot layer so stack traces and
   * reflection stay stable. */
  classdesc *ml = bootstrap_lookup_class_impl(thread, STR("java/lang/ModuleLayer"), false);
  if (ml && !thread->current_exception) {
    if (ml->state < CD_STATE_INITIALIZED) {
      initialize_class_t init = {.args = {thread, ml}};
      thread->stack.synchronous_depth++;
      future_t fut = initialize_class(&init);
      thread->stack.synchronous_depth--;
      if (fut.status != FUTURE_READY) {
        if (thread->current_exception)
          thread->current_exception = nullptr;
      }
    }
    if (ml->state == CD_STATE_INITIALIZED && !thread->current_exception) {
      cp_method *empty = method_lookup(ml, STR("empty"), STR("()Ljava/lang/ModuleLayer;"), false, false);
      classdesc *system_class = cached_classes(vm)->system;
      if (empty && system_class) {
        stack_value layer = call_interpreter_synchronous(thread, empty, (stack_value[]){});
        if (!thread->current_exception && layer.obj) {
          StoreStaticFieldObject(system_class, "java/lang/ModuleLayer", "bootLayer", layer.obj);
        } else if (thread->current_exception) {
          thread->current_exception = nullptr;
        }
      }
    }
  }
  in_progress = 0;
}

DECLARE_NATIVE("jdk/internal/util", SystemProps_Raw, platformProperties, "()[Ljava/lang/String;") {
  tjvm_ensure_java_base_module(thread);
  handle *props = make_string_array(thread, FIXED_LENGTH);

  INIT_STACK_STRING(cwd, 1024);
  CHECK(cwd.chars == getcwd(cwd.chars, 1024));
  cwd.len = (int)strlen(cwd.chars);

  INIT_STACK_STRING(jre, 1024);
  jre = bprintf(jre, "%.*s/jre", fmt_slice(cwd));

#define SET_PROP(index, value)                                                                                         \
  {                                                                                                                    \
    obj_header *str = MakeJStringFromCString(thread, value, true);                                                     \
    ReferenceArrayStore(props->obj, index, str);                                                                       \
  }

  SET_PROP(_file_encoding_NDX, "UTF-8");
  SET_PROP(_stdout_encoding_NDX, "UTF-8");
  SET_PROP(_stderr_encoding_NDX, "UTF-8");
  SET_PROP(_file_separator_NDX, "/");
  SET_PROP(_java_io_tmpdir_NDX, "/tmp");
  SET_PROP(_line_separator_NDX, "\n");
  SET_PROP(_path_separator_NDX, ":");
  SET_PROP(_os_name_NDX, "Linux");
  SET_PROP(_os_arch_NDX, "x86_64");
  SET_PROP(_os_version_NDX, "5.4.0-1043-azure");
  SET_PROP(_sun_arch_abi_NDX, "64");
  SET_PROP(_sun_arch_data_model_NDX, "64");
  SET_PROP(_sun_cpu_endian_NDX, "little");
  SET_PROP(_sun_cpu_isalist_NDX, "");
  SET_PROP(_sun_io_unicode_encoding_NDX, "UTF-8");
  SET_PROP(_sun_jnu_encoding_NDX, "UTF-8");
  SET_PROP(_sun_os_patch_level_NDX, "azure");
  SET_PROP(_display_country_NDX, "US");
  SET_PROP(_display_language_NDX, "en");
  SET_PROP(_display_script_NDX, "");
  SET_PROP(_display_variant_NDX, "");
  SET_PROP(_format_country_NDX, "US");
  SET_PROP(_format_language_NDX, "en");
  SET_PROP(_format_script_NDX, "");
  SET_PROP(_format_variant_NDX, "");
  SET_PROP(_ftp_nonProxyHosts_NDX, "");
  SET_PROP(_ftp_proxyHost_NDX, "");
  SET_PROP(_ftp_proxyPort_NDX, "");
  SET_PROP(_http_nonProxyHosts_NDX, "");
  SET_PROP(_http_proxyHost_NDX, "");
  SET_PROP(_http_proxyPort_NDX, "");
  SET_PROP(_https_proxyHost_NDX, "");
  SET_PROP(_https_proxyPort_NDX, "");
  SET_PROP(_socksNonProxyHosts_NDX, "");
  SET_PROP(_socksProxyHost_NDX, "");
  SET_PROP(_socksProxyPort_NDX, "");
  SET_PROP(_user_dir_NDX, cwd.chars);
  SET_PROP(_user_name_NDX, "user");
  SET_PROP(_user_home_NDX, "/home/user");

  stack_value result = (stack_value){.obj = props->obj};
  drop_handle(thread, props);
  return result;
}

DECLARE_NATIVE("jdk/internal/util", SystemProps_Raw, vmProperties, "()[Ljava/lang/String;") {
  tjvm_ensure_java_base_module(thread);
  handle *props = make_string_array(thread, 4);

  SET_PROP(0, "java.home");
  char cwd[1024] = {0};
  CHECK(cwd == getcwd(cwd, 1024));

  INIT_STACK_STRING(java_home, 1024);
  java_home = bprintf(java_home, "%s/jdk23", cwd);

  SET_PROP(1, java_home.chars);
  SET_PROP(2, "java.class.path");
  SET_PROP(3, thread->vm->application_classpath.chars);

  return (stack_value){.obj = props->obj};
}