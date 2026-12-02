#import "Game.hpp"
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <os/log.h>
#include <array>

namespace PadMode {

intptr_t gameSlide;
bool supportedGame;

void Log(NSString *format, ...) {
    @autoreleasepool {
        va_list args;
        va_start(args, format);
        NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
        va_end(args);
        static os_log_t logger = os_log_create("com.iven.genshinpadmode", "runtime");
        os_log_with_type(logger, OS_LOG_TYPE_DEFAULT, "%{public}@", message);
        static FILE *file = [] {
            NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/GenshinPadMode.log"];
            return fopen(path.fileSystemRepresentation, "w");
        }();
        if (file) {
            flockfile(file);
            if (ftell(file) < 1024 * 1024) {
                fprintf(file, "%s\n", message.UTF8String);
                fflush(file);
            }
            funlockfile(file);
        }
    }
}

bool IdentifyGame() {
    NSBundle *bundle = NSBundle.mainBundle;
    if (![bundle.infoDictionary[@"CFBundleVersion"] isEqual:@"1257"] ||
        ![bundle.infoDictionary[@"CFBundleShortVersionString"] isEqual:@"7.2.0"] ||
        ![bundle.executableURL.lastPathComponent isEqualToString:@"Yuanshen"] ||
        [bundle.bundleIdentifier isEqualToString:@"com.miHoYo.Yuanshen"]) return false;
    const auto *header = reinterpret_cast<const mach_header_64 *>(_dyld_get_image_header(0));
    if (!header || header->magic != MH_MAGIC_64 || header->cputype != CPU_TYPE_ARM64 ||
        header->sizeofcmds > (1 << 20)) return false;
    const uint8_t expectedUUID[] = {0x2a, 0x90, 0x76, 0x3f, 0xbd, 0x0e, 0x3a, 0x09,
                                   0x95, 0x4d, 0x93, 0x1a, 0x58, 0x15, 0xa5, 0xb2};
    const auto *cursor = reinterpret_cast<const uint8_t *>(header + 1);
    const auto *end = cursor + header->sizeofcmds;
    for (unsigned index = 0; index < header->ncmds; ++index) {
        if (end - cursor < static_cast<ptrdiff_t>(sizeof(load_command))) return false;
        const auto *command = reinterpret_cast<const load_command *>(cursor);
        if (command->cmdsize < sizeof(*command) || command->cmdsize > end - cursor) return false;
        if (command->cmd == LC_UUID && command->cmdsize == sizeof(uuid_command)) {
            const auto *identity = reinterpret_cast<const uuid_command *>(command);
            if (memcmp(expectedUUID, identity->uuid, sizeof(expectedUUID))) return false;
            gameSlide = _dyld_get_image_vmaddr_slide(0);
            return true;
        }
        cursor += command->cmdsize;
    }
    return false;
}

void *FindClass(const char *image, const char *space, const char *name) {
    return GameAddress<void *(*)(const char *, const char *, const char *)>(0x10F4B2664)(image, space, name);
}

void *FindMethod(void *type, const char *name, int arguments) {
    if (!type) return nullptr;
    return GameAddress<void *(*)(void *, const char *, int, int)>(0x10F4B1D78)(type, name, arguments, 0);
}

void *Call(void *method, void *object, void **arguments, bool *ok) {
    if (ok) *ok = false;
    if (!method) return nullptr;
    void *exception = nullptr;
    void *result = GameAddress<void *(*)(void *, void *, void **, void **)>(0x10EE11FFC)(
        method, object, arguments, &exception);
    if (ok) *ok = exception == nullptr;
    return exception ? nullptr : result;
}

bool HasType(void *object, const char *name) {
    if (!object) return false;
    void *type = *static_cast<void **>(object);
    if (!type) return false;
    const char *actual = GameAddress<const char *(*)(void *)>(0x10EE11E90)(type);
    return actual && !strcmp(actual, name);
}

bool HasField(void *type, unsigned offset, const char *name) {
    if (!type) return false;
    const auto next = GameAddress<void *(*)(void *, void **)>(0x10EE11E7C);
    const auto fieldType = GameAddress<void *(*)(void *)>(0x10EE11F30);
    const auto fieldOffset = GameAddress<unsigned (*)(void *)>(0x10EE11F2C);
    const auto fromType = GameAddress<void *(*)(void *)>(0x10EE11E70);
    const auto typeName = GameAddress<const char *(*)(void *)>(0x10EE11E90);
    const auto parent = GameAddress<void *(*)(void *)>(0x10EE11E98);
    for (unsigned depth = 0; type && depth < 16; ++depth, type = parent(type)) {
        void *iterator = nullptr;
        for (unsigned index = 0; index < 256; ++index) {
            void *field = next(type, &iterator);
            if (!field) break;
            if (fieldOffset(field) != offset) continue;
            void *fieldClass = fromType(fieldType(field));
            const char *actual = fieldClass ? typeName(fieldClass) : nullptr;
            if (actual && !strcmp(actual, name)) return true;
        }
    }
    return false;
}

bool FindFieldOffset(void *type, const char *fieldName, const char *fieldType, unsigned &offset) {
    if (!type) return false;
    const auto next = GameAddress<void *(*)(void *, void **)>(0x10EE11E7C);
    const auto name = GameAddress<const char *(*)(void *)>(0x10EE11F20);
    const auto flags = GameAddress<unsigned (*)(void *)>(0x10EE11F24);
    const auto location = GameAddress<unsigned (*)(void *)>(0x10EE11F2C);
    void *iterator = nullptr;
    for (unsigned index = 0; index < 256; ++index) {
        void *field = next(type, &iterator);
        if (!field) break;
        const char *actual = name(field);
        if (!actual || strcmp(actual, fieldName) || (flags(field) & 0x10)) continue;
        const unsigned candidate = location(field);
        if (candidate >= 16 && candidate < 8192 && candidate % alignof(void *) == 0 &&
            HasField(type, candidate, fieldType)) {
            offset = candidate;
            return true;
        }
    }
    return false;
}

void *ManagedTypeObject(void *type) {
    if (!type) return nullptr;
    const auto klassType = GameAddress<void *(*)(void *)>(0x10EE11EE4);
    const auto typeObject = GameAddress<void *(*)(void *)>(0x10EE1204C);
    return typeObject(klassType(type));
}

void *FindSingleArgumentMethod(void *type, const char *wanted, const char *argumentType) {
    if (!type) return nullptr;
    const auto next = GameAddress<void *(*)(void *, void **)>(0x10EE11E88);
    const auto name = GameAddress<const char *(*)(void *)>(0x10EE11F80);
    const auto count = GameAddress<unsigned (*)(void *)>(0x10EE11F90);
    const auto param = GameAddress<void *(*)(void *, unsigned)>(0x10EE11F94);
    const auto fromType = GameAddress<void *(*)(void *)>(0x10EE11E70);
    const auto typeName = GameAddress<const char *(*)(void *)>(0x10EE11E90);
    void *iterator = nullptr;
    while (void *method = next(type, &iterator)) {
        if (strcmp(name(method), wanted) || count(method) != 1) continue;
        void *value = fromType(param(method, 0));
        if (value && !strcmp(typeName(value), argumentType)) return method;
    }
    return nullptr;
}

void *FindTypeArgumentMethod(void *type, const char *name) {
    return FindSingleArgumentMethod(type, name, "Type");
}

SceneComponents FindSceneComponents(void *typeObject) {
    if (!typeObject) return {};
    static void *finder;
    if (!finder)
        finder = FindTypeArgumentMethod(FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "Object"),
                                        "FindObjectsOfType");
    if (!finder) return {};
    void *arguments[] = {typeObject};
    const auto *array = static_cast<const char *>(Call(finder, nullptr, arguments));
    if (!array) return {};
    const uint64_t count = *reinterpret_cast<const uint64_t *>(array + 24);
    if (count > 32) return {};
    return {reinterpret_cast<void *const *>(array + 32), count};
}

bool ActiveSceneComponent(void *object) {
    if (!object) return false;
    void *result = Call(FindMethod(*static_cast<void **>(object), "get_isActiveAndEnabled", 0), object);
    return HasType(result, "Boolean") && *(static_cast<const char *>(result) + 16);
}

void *MainCamera() {
    if (!*GameAddress<void **>(0x115BD6280)) return nullptr;
    static void *getMain;
    if (!getMain) getMain = FindMethod(FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "Camera"), "get_main", 0);
    return Call(getMain);
}

bool IsWorldCamera(void *camera) {
    if (!camera) return false;
    void *name = Call(FindMethod(*static_cast<void **>(camera), "get_name", 0), camera);
    if (!name) return false;
    constexpr char16_t expected[] = u"MainCamera(Clone)";
    const auto *object = static_cast<const char *>(name);
    return *reinterpret_cast<const int32_t *>(object + 16) == std::size(expected) - 1 &&
        memcmp(object + 20, expected, sizeof(expected) - sizeof(char16_t)) == 0;
}

UIWindow *GameWindow() {
#if defined(GPM_DEVICE_TESTS)
    if (UIWindow *original = GameWindowDuringPointerProbe()) return original;
#endif
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] ||
            scene.activationState == UISceneActivationStateBackground) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isKeyWindow && window.rootViewController) return window;
        }
    }
    id delegate = UIApplication.sharedApplication.delegate;
    return [delegate respondsToSelector:@selector(window)] ? [delegate window] : nil;
}

CGSize NativeOutput() {
    UIWindow *window = GameWindow();
    UIScreen *screen = window.windowScene.screen ?: window.screen;
    if (!screen || !window) return CGSizeZero;
    CGSize bounds = window.bounds.size;
    CGSize native = screen.nativeBounds.size;
    bool landscape = bounds.width >= bounds.height;
    CGFloat longEdge = MAX(native.width, native.height);
    CGFloat shortEdge = MIN(native.width, native.height);
    CGSize pixels = landscape ? CGSizeMake(longEdge, shortEdge) : CGSizeMake(shortEdge, longEdge);
    CGFloat width = round(bounds.width * screen.nativeScale);
    CGFloat height = round(bounds.height * screen.nativeScale);
    return CGSizeMake(MIN(width, pixels.width), MIN(height, pixels.height));
}

__attribute__((constructor)) static void LoadPadMode() {
    @autoreleasepool {
        supportedGame = IdentifyGame();
        if (!supportedGame) return;
        InitializeInput();
        InitializeDeviceMenu();
        InitializeDesktopPointer();
        InitializeShortcutWheel();
        InitializeMapDrag();
        InitializeUIDVisibility();
        InitializeGraphics();
        dispatch_async(dispatch_get_main_queue(), ^{
            NSURL *framework = [NSBundle.mainBundle.privateFrameworksURL
                URLByAppendingPathComponent:@"GenshinPadMode.framework" isDirectory:YES];
            NSString *build = [NSBundle bundleWithURL:framework].infoDictionary[@"CFBundleVersion"];
            Log(@"loaded client=7.2.0 build=1257 plugin_build=%@", build);
            StartGraphics();
            StartInput();
            StartUIDVisibility();
            StartSettings();
        });
    }
}

}  // namespace PadMode
