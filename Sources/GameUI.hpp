#pragma once
#import "Game.hpp"

namespace PadMode::UI {
template<class T> inline T Read(void *value, size_t offset = 0) {
    return value ? *reinterpret_cast<T *>(static_cast<char *>(value) + offset) : T{};
}
inline void *Type(void *obj) { return Read<void *>(obj); }
inline void *Property(void *obj, const char *name) {
    return obj ? Call(FindMethod(Type(obj), name, 0), obj) : nullptr;
}
inline int Integer(void *value, int fallback = -1) {
    return HasType(value, "Int32") ? Read<int>(value, 16) : fallback;
}
inline bool Bool(void *obj, const char *name) {
    void *value = Property(obj, name);
    return HasType(value, "Boolean") && Read<bool>(value, 16);
}
inline void *Reference(void *object, unsigned offset, const char *expected) {
    return HasField(Type(object), offset, expected) ? Read<void *>(object, offset) : nullptr;
}
inline void *String(const char *s) { return GameAddress<void *(*)(const char *)>(GameSymbol::StringNew)(s); }
inline NSString *Text(void *s, int maximum = 48) {
    if (!HasType(s, "String")) return nil;
    int n = Read<int>(s, 16);
    if (n < 0 || n > maximum) return nil;
    return [NSString stringWithCharacters:reinterpret_cast<const unichar *>(static_cast<char *>(s)+20)
                                  length:static_cast<NSUInteger>(n)];
}
inline void *Item(void *list, int index) {
    void *arguments[] = {&index};
    return Call(FindMethod(Type(list), "get_Item", 1), list, arguments);
}
inline int Count(void *list) { return Integer(Property(list, "get_Count")); }
inline bool Invoke(void *obj, void *method, void **args = nullptr) {
    bool ok;
    Call(method, obj, args, &ok);
    return ok;
}
inline void *FindObject(const char *path) {
    static void *find;
    if (!find) find = FindSingleArgumentMethod(FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "GameObject"), "Find", "String");
    if (!find) return nullptr;
    void *args[] = {String(path)};
    return Call(find, nullptr, args);
}
inline void *Child(void *transform, const char *name) {
    if (!transform) return nullptr;
    void *args[] = {String(name)};
    return Call(FindMethod(Type(transform),"Find",1),transform,args);
}
inline bool Visible(void *transform) { return Bool(Property(transform, "get_gameObject"), "get_activeInHierarchy"); }
inline void *Component(void *object, void *managedType) {
    if (!object || !managedType) return nullptr;
    void *args[] = {managedType};
    return Call(FindTypeArgumentMethod(Type(object), "GetComponent"),object,args);
}
}  // namespace PadMode::UI

namespace PadMode::UI {
inline void *PostProcessLayer(void *camera) {
    if (!camera) return nullptr;
    auto component = ManagedTypeObject(FindClass("UnityEngine.CoreModule.dll","UnityEngine","Component"));
    void *gameObject = Property(camera, "get_gameObject");
    auto method = FindTypeArgumentMethod(Type(gameObject), "GetComponents");
    if (!method || !component) return nullptr;
    void *arguments[] = {component};
    void *array = Call(method,gameObject,arguments);
    if (!HasType(array, "Component[]")) return nullptr;
    auto count = Read<uint64_t>(array,24);
    if (count > 96) return nullptr;
    for (uint64_t i=0; i<count; ++i) {
        void *item = Read<void *>(array,32+8*i);
        if (HasType(item,"PostProcessLayer")) return item;
    }
    return nullptr;
}
}
