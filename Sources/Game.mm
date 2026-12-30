#import "Options.hpp"
#import "Game.hpp"
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <os/log.h>
#include <array>

namespace PadMode {

intptr_t gameSlide;
bool supportedGame;
const GameLayout *gameLayout;

#if defined(GPM_DEVICE_TESTS)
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

#endif

static bool HasExpectedDispatchers(const GameLayout &layout, uintptr_t slide,
                                   const segment_command_64 *text) {
    if (!text || text->vmsize < GameHookSize) return false;
    const auto slots = layout.addresses[static_cast<size_t>(GameSymbol::InputSlots)];
    for (size_t index = 0; index < std::size(gameHookSymbols); ++index) {
        const auto entry = layout.addresses[static_cast<size_t>(gameHookSymbols[index])];
        if (!entry && index >= CoreHookCount && layout.managed.revision != 73) continue;
        if (entry < text->vmaddr || entry - text->vmaddr > text->vmsize - GameHookSize)
            return false;
        const auto slot = slots + index * sizeof(void *);
        const auto pages = static_cast<int64_t>(slot / AddressPageSize) -
                           static_cast<int64_t>(entry / AddressPageSize);
        if (pages < -(1 << 20) || pages >= (1 << 20)) return false;
        const uint32_t immediate = static_cast<uint32_t>(pages);
        const uint32_t page = 0x90000010 | ((immediate & 3) << 29) |
                              (((immediate >> 2) & 0x7ffff) << 5);
        const uint32_t pointer = 0xf9400210 |
            (((slot % AddressPageSize) / sizeof(void *)) << 10);
        const auto *code = reinterpret_cast<const uint32_t *>(entry + slide);
        if (code[0] != page || code[1] != pointer || code[2] != 0xd61f0200 ||
            code[3] != 0xd503201f) return false;
    }
    return true;
}

bool IdentifyGame() {
    NSBundle *bundle = NSBundle.mainBundle;
    NSString *bundleID = bundle.bundleIdentifier.lowercaseString;
    if (!bundleID.length) return false;
    if (![bundle.infoDictionary[@"GPMLayoutManifestSHA256"]
            isEqual:[NSString stringWithUTF8String:LayoutManifestDigest]]) return false;

    NSString *profileName = bundle.infoDictionary[@"GPMRuntimeLayout"];
    NSString *imageID = bundle.infoDictionary[@"GPMExecutableUUID"];
    if (![profileName isKindOfClass:NSString.class] ||
        ![imageID isKindOfClass:NSString.class]) return false;
    const bool cn = [bundleID isEqualToString:@"com.mihoyo.yuanshen"];
    const bool global = [bundleID isEqualToString:@"com.mihoyo.genshinimpact"];
    if (cn || global) {
        if (![bundle.infoDictionary[@"GPMOriginalBundleTest"] isEqual:@YES] ||
            ![profileName hasPrefix:cn ? @"mainland-" : @"global-"]) return false;
    }
    const GameLayout *selected = nullptr;
    for (const auto &layout : gameLayouts) {
        if ([profileName isEqualToString:[NSString stringWithUTF8String:layout.name]]) {
            selected = &layout;
            break;
        }
    }
    NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:imageID];
    if (!selected || !uuid) return false;
    GameLayout resolved = *selected;
    if (id value = bundle.infoDictionary[@"GPMLayoutRelocation"]) {
        if (![value isKindOfClass:NSNumber.class]) return false;
        CFNumberRef number = (__bridge CFNumberRef)value;
        int64_t delta;
        if (CFGetTypeID(number) != CFNumberGetTypeID() || CFNumberIsFloatType(number) ||
            !CFNumberGetValue(number, kCFNumberSInt64Type, &delta) ||
            delta % static_cast<int64_t>(AddressPageSize)) return false;
        if (resolved.managed.revision == 73 && delta) return false;
        for (auto &address : resolved.addresses) {
            if (!address) continue;
            if (__builtin_add_overflow(address, delta, &address)) return false;
        }
    }
    uuid_t expectedUUID;
    [uuid getUUIDBytes:expectedUUID];
    const auto *header = reinterpret_cast<const mach_header_64 *>(_dyld_get_image_header(0));
    if (!header || header->magic != MH_MAGIC_64 || header->cputype != CPU_TYPE_ARM64 ||
        header->sizeofcmds > (1 << 20)) return false;
    const auto *cursor = reinterpret_cast<const uint8_t *>(header + 1);
    const auto *end = cursor + header->sizeofcmds;
    const auto slots = resolved.addresses[static_cast<size_t>(GameSymbol::InputSlots)];
    const segment_command_64 *text = nullptr;
    bool uuidMatches = false, iOS = false, slotsMapped = false;
    for (unsigned index = 0; index < header->ncmds; ++index) {
        if (end - cursor < static_cast<ptrdiff_t>(sizeof(load_command))) return false;
        const auto *command = reinterpret_cast<const load_command *>(cursor);
        if (command->cmdsize < sizeof(*command) || command->cmdsize > end - cursor) return false;
        if (command->cmd == LC_UUID && command->cmdsize == sizeof(uuid_command)) {
            const auto *identity = reinterpret_cast<const uuid_command *>(command);
            uuidMatches = memcmp(expectedUUID, identity->uuid, sizeof(expectedUUID)) == 0;
        } else if (command->cmd == LC_BUILD_VERSION && command->cmdsize >= sizeof(build_version_command)) {
            iOS = reinterpret_cast<const build_version_command *>(command)->platform == PLATFORM_IOS;
        } else if (command->cmd == LC_SEGMENT_64 && command->cmdsize >= sizeof(segment_command_64)) {
            const auto *segment = reinterpret_cast<const segment_command_64 *>(command);
            if (!strncmp(segment->segname, "__TEXT", sizeof(segment->segname)) &&
                segment->initprot == (VM_PROT_READ | VM_PROT_EXECUTE)) text = segment;
            if (!strncmp(segment->segname, "__DATA", sizeof(segment->segname)) &&
                segment->initprot == (VM_PROT_READ | VM_PROT_WRITE) && slots >= segment->vmaddr) {
                const auto offset = slots - segment->vmaddr;
                slotsMapped = offset >= segment->filesize && offset <= segment->vmsize &&
                    segment->vmsize - offset >= sizeof(void *) * static_cast<size_t>(GameHook::Count);
            }
        }
        cursor += command->cmdsize;
    }
    if (cursor != end || !uuidMatches || !iOS || !slotsMapped) return false;
    const auto slide = _dyld_get_image_vmaddr_slide(0);
    if (!HasExpectedDispatchers(resolved, slide, text)) return false;
    static GameLayout validatedLayout;
    validatedLayout = resolved;
    gameLayout = &validatedLayout;
    gameSlide = slide;
    return true;
}

void *FindClass(const char *image, const char *space, const char *name) {
    return GameAddress<void *(*)(const char *, const char *, const char *)>(GameSymbol::FindClass)(image, space, name);
}

void *FindMethod(void *type, const char *name, int arguments) {
    if (!type) return nullptr;
    return GameAddress<void *(*)(void *, const char *, int, int)>(GameSymbol::FindMethod)(type, name, arguments, 0);
}

void *Call(void *method, void *object, void **arguments, bool *ok) {
    if (ok) *ok = false;
    if (!method) return nullptr;
    void *exception = nullptr;
    void *result = GameAddress<void *(*)(void *, void *, void **, void **)>(GameSymbol::Invoke)(
        method, object, arguments, &exception);
    if (ok) *ok = exception == nullptr;
    return exception ? nullptr : result;
}

bool HasType(void *object, const char *name) {
    if (!object) return false;
    void *type = *static_cast<void **>(object);
    if (!type) return false;
    const char *actual = GameAddress<const char *(*)(void *)>(GameSymbol::ClassName)(type);
    return actual && !strcmp(actual, name);
}

bool HasField(void *type, unsigned offset, const char *name) {
    if (!type) return false;
    const auto next = GameAddress<void *(*)(void *, void **)>(GameSymbol::ClassFields);
    const auto fieldType = GameAddress<void *(*)(void *)>(GameSymbol::FieldType);
    const auto fieldOffset = GameAddress<unsigned (*)(void *)>(GameSymbol::FieldOffset);
    const auto fromType = GameAddress<void *(*)(void *)>(GameSymbol::ClassFromType);
    const auto typeName = GameAddress<const char *(*)(void *)>(GameSymbol::ClassName);
    const auto parent = GameAddress<void *(*)(void *)>(GameSymbol::ClassParent);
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
    const auto next = GameAddress<void *(*)(void *, void **)>(GameSymbol::ClassFields);
    const auto name = GameAddress<const char *(*)(void *)>(GameSymbol::FieldName);
    const auto flags = GameAddress<unsigned (*)(void *)>(GameSymbol::FieldFlags);
    const auto location = GameAddress<unsigned (*)(void *)>(GameSymbol::FieldOffset);
    const auto parent=GameAddress<void *(*)(void *)>(GameSymbol::ClassParent);
    const auto metadata=GameAddress<void *(*)(void *)>(GameSymbol::FieldType);
    const auto from=GameAddress<void *(*)(void *)>(GameSymbol::ClassFromType);
    const auto typeName=GameAddress<const char *(*)(void *)>(GameSymbol::ClassName);
    // Value fields have their own alignment. An inherited field still belongs
    // to its declaring class, e.g. Action.method_ptr is declared on Delegate.
    unsigned alignment=alignof(void *);
    if (!strcmp(fieldType,"Single") || !strcmp(fieldType,"Int32") || !strcmp(fieldType,"UInt32")) alignment=4;
    if (!strcmp(fieldType,"Boolean") || !strcmp(fieldType,"Byte")) alignment=1;
    for (unsigned level=0; type && level<32; ++level,type=parent(type)) {
        void *iterator=nullptr;
        for (unsigned index=0;index<4096;++index) {
            auto field=next(type,&iterator);
            if (!field) break;
            auto key=name(field);
            if (!key || strcmp(key,fieldName) || (flags(field)&0x10)) continue;
            unsigned candidate=location(field);
            if (candidate<16 || candidate>=8192 || candidate%alignment) continue;
            auto cls=from(metadata(field));
            const char *kind=cls ? typeName(cls) : nullptr;
            if (!kind || strcmp(kind,fieldType)) continue;
            offset=candidate;
            return true;
        }
    }
    return false;
}

void *ManagedTypeObject(void *type) {
    if (!type) return nullptr;
    const auto klassType = GameAddress<void *(*)(void *)>(GameSymbol::ClassType);
    const auto typeObject = GameAddress<void *(*)(void *)>(GameSymbol::TypeObject);
    return typeObject(klassType(type));
}

void *FindSingleArgumentMethod(void *type, const char *wanted, const char *argumentType) {
    if (!type) return nullptr;
    const auto next = GameAddress<void *(*)(void *, void **)>(GameSymbol::ClassMethods);
    const auto name = GameAddress<const char *(*)(void *)>(GameSymbol::MethodName);
    const auto count = GameAddress<unsigned (*)(void *)>(GameSymbol::MethodParameterCount);
    const auto param = GameAddress<void *(*)(void *, unsigned)>(GameSymbol::MethodParameter);
    const auto fromType = GameAddress<void *(*)(void *)>(GameSymbol::ClassFromType);
    const auto typeName = GameAddress<const char *(*)(void *)>(GameSymbol::ClassName);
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
    if (!*GameAddress<void **>(GameSymbol::GraphicsClass)) return nullptr;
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
        InitializeMobileBindings();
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
            NSDictionary *info = NSBundle.mainBundle.infoDictionary;
            Log(@"loaded client=%@ build=%@ plugin_build=%@ layout=%s relocation=%@",
                info[@"CFBundleShortVersionString"], info[@"CFBundleVersion"], build, gameLayout->name,
                info[@"GPMLayoutRelocation"] ?: @0);
            StartGraphics();
            StartInput();
            StartUIDVisibility();
            StartEnhancements();
            StartSettings();
        });
    }
}

}  // namespace PadMode
