#import "Game.hpp"

namespace PadMode {
namespace {

bool PageVisible(void *type, const char *name) {
    const auto pages = FindSceneComponents(type);
    for (uint64_t index = 0; index < pages.count; ++index) {
        void *page = pages.items[index];
        if (HasType(page, name) && ActiveSceneComponent(page)) return true;
    }
    return false;
}

}  // namespace

bool ScanHousingEditor() {
    static constexpr auto name = "MonoHomeworldEditorPage";
    static void *editorType;
    if (!editorType) editorType = ManagedTypeObject(FindClass("Assembly-CSharp.dll", "MoleMole", name));
    return PageVisible(editorType, name);
}

bool ScanPaimonMenu() {
    static constexpr const char *names[] = {"MonoInLevelPlayerProfilePage", "MonoInLevelPlayerProfilePageV3"};
    static std::array<void *, std::size(names)> types;
    for (size_t index = 0; index < types.size(); ++index) {
        const char *name = names[index];
        if (!types[index]) types[index] = ManagedTypeObject(FindClass("Assembly-CSharp.dll", "MoleMole", name));
        if (PageVisible(types[index], name)) return true;
    }
    return false;
}

namespace {

struct ScreenPoint { float x, y; };

bool ActiveMaterialSelection(ScreenPoint *press) {
    static void *pickerClass, *pickerType, *selectArea, *parentComponent;
    static void *synthesisType, *enhancementType;
    if (!pickerClass) pickerClass = FindClass("Assembly-CSharp.dll", "MoleMole", "MonoItemSlideSelect");
    if (!pickerType) pickerType = ManagedTypeObject(pickerClass);
    if (press && !selectArea) selectArea = FindSingleArgumentMethod(pickerClass, "CheckInSelectArea", "Vector2");
    if (!parentComponent)
        parentComponent = FindTypeArgumentMethod(FindClass("UnityEngine.CoreModule.dll", "UnityEngine", "Component"),
                                                  "GetComponentInParent");
    if (!synthesisType)
        synthesisType = ManagedTypeObject(FindClass("Assembly-CSharp.dll", "MoleMole", "MonoSmeltItemSelect"));
    if (!enhancementType)
        enhancementType = ManagedTypeObject(FindClass("Assembly-CSharp.dll", "MoleMole", "MonoEquipSelect"));
    if (!pickerType || (press && !selectArea) || !parentComponent || (!synthesisType && !enhancementType)) return false;

    const auto pickers = FindSceneComponents(pickerType);
    for (uint64_t index = 0; index < pickers.count; ++index) {
        void *picker = pickers.items[index];
        if (!HasType(picker, "MonoItemSlideSelect") || !ActiveSceneComponent(picker)) continue;
        if (press) {
            // The game's recognizer owns the hit area where a drag can begin.
            void *positionArguments[] = {press};
            void *inside = Call(selectArea, picker, positionArguments);
            if (!HasType(inside, "Boolean") || !*(static_cast<const char *>(inside) + 16)) continue;
        }
        for (void *ownerType : {synthesisType, enhancementType}) {
            if (!ownerType) continue;
            void *ownerArguments[] = {ownerType};
            void *owner = Call(parentComponent, picker, ownerArguments);
            if (!ActiveSceneComponent(owner)) continue;
            void *getter = FindMethod(*static_cast<void **>(owner), "get_itemSlideSelect", 0);
            if (Call(getter, owner) == picker) return true;
        }
    }
    return false;
}

}  // namespace

bool ScanMaterialSelection() { return ActiveMaterialSelection(nullptr); }

bool StartsMaterialSelection(float x, float y) {
    ScreenPoint press{x, y};
    return ActiveMaterialSelection(&press);
}

}  // namespace PadMode
