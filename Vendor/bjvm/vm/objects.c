#include "objects.h"

#include <cached_classdescs.h>

#include <arrays.h>
#include <bjvm.h>
#include <linkage.h>
#include <util.h>

// https://github.com/openjdk/jdk11u-dev/blob/be6956b15653f0d870efae89fc1b5df657cca45f/src/java.base/share/classes/java/lang/StringLatin1.java#L52
static bool do_latin1(const u16 *chars, size_t len) {
  for (size_t i = 0; i < len; ++i) {
    if (chars[i] >> 8 != 0)
      return false;
  }
  return true;
}

static int convert_modified_utf8_to_chars(const char *bytes, int len, u16 **result, int *result_len) {
  *result = malloc(len * sizeof(short)); // conservatively large
  int i = 0, j = 0;

  u16 idxs[16] = {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15};
  for (int k = 0; k < 16; ++k)
    idxs[k] += (u16)-256;

  for (; i < len; ++i) {
    // "Code points in the range '\u0001' to '\u007F' are represented by a
    // single byte"
    u8 byte = bytes[i];
    if (byte >= 0x01 && byte <= 0x7F) {
      (*result)[j++] = byte;
    } else if ((bytes[i] & 0xE0) == 0xC0) {
      // "Code points in the range '\u0080' to '\u07FF' are represented by two
      // bytes"
      if (i >= len - 1)
        goto inval;
      (*result)[j++] = (((u16)byte & 0x1F) << 6) | ((u16)bytes[i + 1] & 0x3F);
      i++;
    } else if ((bytes[i] & 0xF0) == 0xE0) {
      // "Code points in the range '\u0800' to '\uFFFF' are represented by three
      // bytes"
      if (i >= len - 2)
        goto inval;
      (*result)[j++] = (short)((byte & 0x0F) << 12) | ((bytes[i + 1] & 0x3F) << 6) | (bytes[i + 2] & 0x3F);
      i += 2;
    } else if (byte == 0) { // TODO: check this during classfile parsing
      break;
    } else {
      // "No byte may have the value (byte)0 or lie in the range (byte)0xf0 -
      // (byte)0xff."
      goto inval;
    }
  }
  *result_len = j;
  return 0;

inval:
  free(*result);
  return -1; // invalid UTF-8 sequence
}

obj_header *make_jstring_modified_utf8(vm_thread *thread, slice string) {
  // This function is called very early at VM boot, so we can't necessarily use the cache.
  classdesc *String = thread->vm->_cached_classdescs ? cached_classes(thread->vm)->string
                                                     : bootstrap_lookup_class(thread, STR("java/lang/String"));
  handle *str = make_handle(thread, new_object(thread, String));

#define S ((struct native_String *)str->obj)
  if (!S)
    return nullptr; // oom

  obj_header *result = nullptr;

  u16 *chars = nullptr;
  int len;
  if (convert_modified_utf8_to_chars(string.chars, (int)string.len, &chars, &len) == -1)
    goto error;

  if (do_latin1(chars, len)) {
    object value = CreatePrimitiveArray1D(thread, TYPE_KIND_BYTE, len);
    if (!value)
      goto oom;
    S->value = value;
    for (int i = 0; i < len; ++i) {
      ByteArrayStore(S->value, i, (s8)chars[i]);
    }
    S->coder = STRING_CODER_LATIN1; // LATIN1
    result = (void *)S;
  } else {
    object value = CreatePrimitiveArray1D(thread, TYPE_KIND_BYTE, 2 * len);
    if (!value)
      goto oom;
    S->value = value;
    memcpy(ArrayData(S->value), chars, len * sizeof(short));
    S->coder = STRING_CODER_UTF16; // UTF-16
    result = (void *)S;
  }

oom:
  free(chars);
error:
  drop_handle(thread, str);
  return result;
}

object make_jstring_cstr(vm_thread *thread, char const *cstr) {
  handle *str = make_handle(thread, new_object(thread, cached_classes(thread->vm)->string));

#define S ((struct native_String *)str->obj)

  obj_header *result = nullptr;

  size_t len_ = strlen(cstr);
  DCHECK(len_ < INT32_MAX);
  s32 len = (s32)len_;

  object value = CreatePrimitiveArray1D(thread, TYPE_KIND_BYTE, len);
  S->value = value;
  if (!S->value)
    goto oom;
  ByteArrayStoreBlock(S->value, 0, len, (u8 *)cstr);
  S->coder = STRING_CODER_LATIN1; // LATIN1
  result = (void *)S;

oom:
  drop_handle(thread, str);
  return result;
}

static object lookup_interned_jstring(vm_thread *thread, object s) {
  object raw = RawStringData(thread, s);

  u8 *data = ArrayData(raw);
  s32 len = ArrayLength(raw);

  return hash_table_lookup(&thread->vm->interned_strings, (char const *)data, len);
}

static void insert_interned_jstring(vm_thread *thread, object s) {
  object raw = RawStringData(thread, s);

  u8 *data = ArrayData(raw);
  s32 len = ArrayLength(raw);

  (void)hash_table_insert(&thread->vm->interned_strings, (char const *)data, len, s);
}

object MakeJStringFromModifiedUTF8(vm_thread *thread, slice data, bool intern) {
  object obj = make_jstring_modified_utf8(thread, data);
  if (!obj) {
    DCHECK(thread->current_exception);
    return nullptr;
  }

  object interned = lookup_interned_jstring(thread, obj);
  if (interned)
    return interned;

  if (intern) {
    insert_interned_jstring(thread, obj);
  }

  return obj;
}
obj_header *MakeJStringFromCString(vm_thread *thread, char const *data, bool intern) {
  object obj = make_jstring_cstr(thread, data);
  if (!obj)
    return nullptr;

  object interned = lookup_interned_jstring(thread, obj);
  if (interned)
    return interned;

  if (intern) {
    insert_interned_jstring(thread, obj);
  }

  return obj;
}

obj_header *MakeJStringFromData(vm_thread *thread, slice data, string_coder_kind encoding) {
  handle *str = make_handle(thread, new_object(thread, cached_classes(thread->vm)->string));

#define S ((struct native_String *)str->obj)

  obj_header *result = nullptr;

  DCHECK(data.len < INT32_MAX);
  s32 len = (s32)data.len;

  object value = CreatePrimitiveArray1D(thread, TYPE_KIND_BYTE, len);
  S->value = value;
  if (!S->value)
    goto oom;
  ByteArrayStoreBlock(S->value, 0, len, (u8 const *)data.chars);
  S->coder = encoding; // LATIN1
  result = (void *)S;

oom:
  drop_handle(thread, str);
  return result;
}

obj_header *InternJString(vm_thread *thread, object s) {
  object lookup_result = lookup_interned_jstring(thread, s);
  if (lookup_result)
    return lookup_result;

  object raw = RawStringData(thread, s);

  u8 *data = ArrayData(raw);
  s32 len = ArrayLength(raw);

  (void)hash_table_insert(&thread->vm->interned_strings, (char const *)data, len, s);
  return s;
}

u64 hash_code_rng = 0;

s32 get_object_hash_code(vm *vm, object o) {
  u32 *hc = &get_mark_word(vm, &o->header_word)->data[1];
  if (*hc == 0) {
    // Hash not yet computed -- make it always nonzero
    while (!((*hc = ObjNextHashCode())))
      ;
  }
  return (s32)*hc;
}

u64 ObjNextHashCode() {
  hash_code_rng = hash_code_rng * 0x5DEECE66D + 0xB;
  return hash_code_rng >> 32;
}

obj_header *MakeJavaString(vm_thread *thread, slice slice) { return make_jstring_modified_utf8(thread, slice); }

// ---------------------------------------------------------------------------
// Defensive collection defaults
// ---------------------------------------------------------------------------

static cp_field *collection_instance_field(classdesc *cd, const char *name, const char *descriptor) {
  cp_field *field = field_lookup(cd, str_to_utf8(name), str_to_utf8(descriptor));
  if (!field || (field->access_flags & ACCESS_STATIC))
    return nullptr;
  return field;
}

// java.util.ArrayList and every subclass (e.g. the generated host stub
// org/jsoup/select/Elements or AnimeFilterList): elementData must never be null.
static obj_header *initialize_arraylist_defaults(vm_thread *thread, obj_header *obj) {
  cp_field *element_data = collection_instance_field(obj->descriptor, "elementData", "[Ljava/lang/Object;");
  if (!element_data || get_field(obj, element_data).obj != nullptr)
    return obj;

  handle *keep = make_handle(thread, obj);
  obj_header *empty = CreateObjectArray1D(thread, cached_classes(thread->vm)->object, 0);
  obj = keep->obj;
  if (empty) {
    set_field(obj, element_data, (stack_value){.obj = empty});
    cp_field *size = collection_instance_field(obj->descriptor, "size", "I");
    if (size)
      set_field(obj, size, (stack_value){.i = 0});
    cp_field *mod_count = collection_instance_field(obj->descriptor, "modCount", "I");
    if (mod_count)
      set_field(obj, mod_count, (stack_value){.i = 0});
  }
  drop_handle(thread, keep);
  return obj;
}

// java.util.ArrayDeque: elements must point at a power-of-two sized Object[] so
// inherited JDK methods (add/offer/poll/iterator) do not dereference null.
static obj_header *initialize_arraydeque_defaults(vm_thread *thread, obj_header *obj) {
  cp_field *elements = collection_instance_field(obj->descriptor, "elements", "[Ljava/lang/Object;");
  if (!elements || get_field(obj, elements).obj != nullptr)
    return obj;

  handle *keep = make_handle(thread, obj);
  obj_header *array = CreateObjectArray1D(thread, cached_classes(thread->vm)->object, 16);
  obj = keep->obj;
  if (array) {
    set_field(obj, elements, (stack_value){.obj = array});
    cp_field *head = collection_instance_field(obj->descriptor, "head", "I");
    if (head)
      set_field(obj, head, (stack_value){.i = 0});
    cp_field *tail = collection_instance_field(obj->descriptor, "tail", "I");
    if (tail)
      set_field(obj, tail, (stack_value){.i = 0});
  }
  drop_handle(thread, keep);
  return obj;
}

// java.util.HashMap and java.util.LinkedHashMap: table is lazily allocated by
// the JDK methods, but loadFactor must not stay 0.0f when the constructor was
// skipped.
static obj_header *initialize_hashmap_defaults(vm_thread *thread, obj_header *obj) {
  (void)thread;
  cp_field *load_factor = collection_instance_field(obj->descriptor, "loadFactor", "F");
  if (load_factor && get_field(obj, load_factor).f == 0.0f) {
    set_field(obj, load_factor, (stack_value){.f = 0.75f});
  }
  return obj;
}

// java.util.HashSet / java.util.LinkedHashSet: map must not be null when the
// constructor was skipped. The backing map is allocated here (without running
// its constructor) and receives the HashMap defaults from the guard above.
static obj_header *initialize_hashset_defaults(vm_thread *thread, obj_header *obj) {
  cp_field *map_field = collection_instance_field(obj->descriptor, "map", "Ljava/util/HashMap;");
  if (!map_field || get_field(obj, map_field).obj != nullptr)
    return obj;

  bool linked = false;
  for (classdesc *cur = obj->descriptor; cur && cur->kind == CD_KIND_ORDINARY;
       cur = cur->super_class ? cur->super_class->classdesc : nullptr) {
    if (utf8_equals(cur->name, "java/util/LinkedHashSet")) {
      linked = true;
      break;
    }
    if (utf8_equals(cur->name, "java/lang/Object"))
      break;
  }
  const char *map_name = linked ? "java/util/LinkedHashMap" : "java/util/HashMap";
  classdesc *map_cd = bootstrap_lookup_class_impl(thread, str_to_utf8(map_name), false);
  if (!map_cd || map_cd->kind != CD_KIND_ORDINARY)
    return obj;
  if (map_cd->state < CD_STATE_LINKED && link_class(thread, map_cd) != 0)
    return obj;
  if (map_cd->state < CD_STATE_LINKED)
    return obj;

  handle *keep = make_handle(thread, obj);
  obj_header *map_obj = new_object(thread, map_cd);
  obj = keep->obj;
  if (map_obj)
    set_field(obj, map_field, (stack_value){.obj = map_obj});
  drop_handle(thread, keep);
  return obj;
}

obj_header *InitializeCollectionDefaults(vm_thread *thread, obj_header *obj) {
  if (!thread || !obj || !obj->descriptor)
    return obj;
  vm *vm = thread->vm;
  if (!vm || !vm->_cached_classdescs)
    return obj;
  classdesc *cd = obj->descriptor;
  if (cd->kind != CD_KIND_ORDINARY || cd->state < CD_STATE_LINKED)
    return obj;

  for (classdesc *cur = cd; cur && cur->kind == CD_KIND_ORDINARY;
       cur = cur->super_class ? cur->super_class->classdesc : nullptr) {
    if (utf8_equals(cur->name, "java/util/ArrayList"))
      return initialize_arraylist_defaults(thread, obj);
    if (utf8_equals(cur->name, "java/util/ArrayDeque"))
      return initialize_arraydeque_defaults(thread, obj);
    if (utf8_equals(cur->name, "java/util/HashMap"))
      return initialize_hashmap_defaults(thread, obj);
    if (utf8_equals(cur->name, "java/util/HashSet"))
      return initialize_hashset_defaults(thread, obj);
    if (utf8_equals(cur->name, "java/lang/Object"))
      break;
  }
  return obj;
}
