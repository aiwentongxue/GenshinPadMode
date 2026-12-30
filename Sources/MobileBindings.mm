#import "MobileBindings.hpp"
#import <mach-o/dyld.h>
#import <mach-o/loader.h>

extern "C" {
__attribute__((visibility("hidden"))) void *gpmResume[PadMode::MobileHookCount];
__attribute__((visibility("hidden"))) void *gpmFadePaths[2];
__attribute__((visibility("hidden"))) uint8_t gpmVisibleCharacter;
}

namespace PadMode {
void SetVisibleCharacter(bool requested) {
    __atomic_store_n(&gpmVisibleCharacter, requested && Mainland73(), __ATOMIC_RELEASE);
}

void InitializeMobileBindings() {
    if (!Mainland73()) return;
    gpmFadePaths[0] = GameAddress<void *>(GameSymbol::FadeVisible);
    gpmFadePaths[1] = GameAddress<void *>(GameSymbol::FadeAlternate);
    for (size_t i=0; i<MobileHookCount; ++i) {
        auto hook = static_cast<GameHook>(CoreHookCount+i);
        gpmResume[i] = GameAddress<void *>(gameHookSymbols[CoreHookCount+i],GameHookSize);
        GameHookSlot(hook) = reinterpret_cast<void *>(mobileOriginals[i]);
    }
}

const void *RuntimeImageRange(uintptr_t address, size_t length, bool writable) {
    if (!Mainland73() || !length) return nullptr;
    auto header = reinterpret_cast<const mach_header_64 *>(_dyld_get_image_header(0));
    auto cursor = reinterpret_cast<const unsigned char *>(header + 1);
    for (unsigned i=0; i<header->ncmds; ++i) {
        auto command = reinterpret_cast<const load_command *>(cursor);
        if (command->cmd == LC_SEGMENT_64) {
            auto seg = reinterpret_cast<const segment_command_64 *>(command);
            auto permission = writable ? VM_PROT_WRITE : VM_PROT_EXECUTE;
            if ((seg->initprot & permission) && length <= seg->vmsize &&
                address >= seg->vmaddr && address - seg->vmaddr <= seg->vmsize - length)
                return reinterpret_cast<void *>(address + gameSlide);
        }
        cursor += command->cmdsize;
    }
    return nullptr;
}

bool EntryMatches(uintptr_t address, const void *expected, size_t length) {
    auto ptr = RuntimeImageRange(address,length,false);
    if (!ptr) return false;
    for (size_t index=0; index<MobileHookCount; ++index) {
        if (GameAddress<void *>(gameHookSymbols[CoreHookCount+index]) == ptr)
            return length <= 16 && memcmp(mobileOriginalWords[index],expected,length) == 0;
    }
    return !memcmp(ptr,expected,length);
}

const char *ClassName(void *type) {
    if (!type) return "";
    auto name = GameAddress<const char *(*)(void *)>(GameSymbol::ClassName)(type);
    return name ?: "";
}
bool HasManagedField(void *type, const char *name, unsigned offset, const char *expected) {
    if (!name) return HasField(type,offset,expected);
    unsigned actual = 0;
    return FindFieldOffset(type,name,expected,actual) && actual == offset;
}

void *TypedMethod(void *type, const char *name, const char *result, std::initializer_list<const char *> args) {
    if (!type || !Mainland73()) return nullptr;
    auto next = GameAddress<void *(*)(void *,void **)>(GameSymbol::ClassMethods);
    auto base = GameAddress<void *(*)(void *)>(GameSymbol::ClassParent);
    auto methodName = GameAddress<const char *(*)(void *)>(GameSymbol::MethodName);
    auto argc = GameAddress<unsigned (*)(void *)>(GameSymbol::MethodParameterCount);
    auto arg = GameAddress<void *(*)(void *,unsigned)>(GameSymbol::MethodParameter);
    auto from = GameAddress<void *(*)(void *)>(GameSymbol::ClassFromType);
    auto returns = GameAddress<void *(*)(void *)>(GameSymbol::MethodResult);
    for (int layer=0; type && layer<12; ++layer,type=base(type)) {
        void *it=nullptr;
        while (auto method = next(type,&it)) {
            if (argc(method)!=args.size() || strcmp(methodName(method),name) ||
                (result && strcmp(ClassName(from(returns(method))),result))) continue;
            unsigned i=0;
            bool matches=true;
            for (const char *expected:args) {
                if (strcmp(ClassName(from(arg(method,i++))),expected)) { matches=false; break; }
            }
            if (matches) return method;
        }
    }
    return nullptr;
}
void *UIOwner() {
    if (!Mainland73() || !NSThread.isMainThread || !InputReady()) return nullptr;
    auto statics = *GameAddress<void **>(GameSymbol::OwnerStatics);
    auto owner = UI::Read<void *>(statics,GameMembers().uiOwnerStatic);
    return HasType(owner,GameNames().uiOwner) ? owner : nullptr;
}
const char *CurrentPageName() {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive ||
        GameWindow().rootViewController.presentedViewController || !GameRenderView()) return nullptr;
    auto owner = UIOwner();
    if (!owner) return nullptr;
    static void *getter;
    if (!getter) getter=TypedMethod(UI::Type(owner),"ANIFFNCPKPB","DPFJEKBHBOK",{});
    auto page = Call(getter,owner);
    return page ? ClassName(UI::Type(page)) : nullptr;
}
bool WorldPage() {
    auto name=CurrentPageName();
    return name && !strcmp(name,"DBAMOOKHKNE");
}
}
