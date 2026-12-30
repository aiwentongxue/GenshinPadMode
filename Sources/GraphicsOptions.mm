#import "GameUI.hpp"
#import "FramePolicy.hpp"
#include <atomic>

namespace PadMode {
namespace {
using namespace UI;
enum class Row { Other = 0, FPS = 1, TAA = 8, Spatial = 20 };
FramePolicy policy;
std::atomic<bool> spatialObserved;

Row Identify(void *dropdown) {
    if (!HasType(dropdown, "MonoDropdownExtention") || !NSThread.isMainThread) return Row::Other;
    void *event = Reference(dropdown, 272, "DropdownEvent");
    void *calls = Reference(event, 16, "InvokableCallList");
    void *listeners = Reference(calls, 24, "List`1");
    if (Count(listeners) != 1) return Row::Other;
    void *action = Reference(Item(listeners, 0),16,"UnityAction`1");
    void *wrapper = Reference(action,32,"Object");
    if (!HasType(wrapper, Mainland73() ? "LFMGDFOGFIN" : "MEJFAENGGIJ")) return Row::Other;
    void *inner = Reference(wrapper,16,"UnityAction`1");
    void *target = Reference(inner,32,"Object");
    bool matches = Mainland73() ? (HasType(target,"MOBBDKGJFAA") || HasType(target,"BKPHIMBBCNC")) :
                                  HasType(target, "MMEDGIDJABO");
    if (!matches || !HasField(Type(target),24,Mainland73() ? "GNIMKLEAKOA" : "OJBCBBBGDMN") ||
        !Reference(target,16,GameNames().settings) || !HasField(Type(dropdown),256,"Int32")) return Row::Other;
    return static_cast<Row>(Read<int>(target,24));
}

bool Inspect(void *dropdown, Row row) {
    if (row != Row::FPS && row != Row::Spatial && row != Row::TAA) return false;
    void *list = Property(dropdown, "get_options");
    int count = Count(list);
    int index = Read<int>(dropdown,256);
    if (count < 2 || count > 12 || index < 0 || index >= count) return false;
    if (row == Row::FPS) {
        int entries[12]{};
        for (int i=0; i<count; ++i) {
            NSString *label = Text(Property(Item(list,i), "get_text"));
            if (!label.length || [label rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location != NSNotFound) return false;
            entries[i] = label.intValue;
        }
        FrameMenu menu;
        if (!menu.read(entries,count,{})) return false;
        auto observed = menu.normal120 < 0 ? Capability::Absent : Capability::Native;
        if (policy.rate != observed) Log(@"native fps choices=%d selected=%d includes120=%d",count,entries[index],menu.normal120>=0);
        policy.rate = observed;
    } else if (row == Row::Spatial) {
        if (policy.spatial != Capability::Native || policy.spatialEnabled != (index == 1)) {
            Log(@"native MetalFX choices=%d selected=%d",count,index);
        }
        policy.spatial = Capability::Native;
        policy.spatialEnabled = index == 1;
    } else if (count == 2) {
        if (policy.taaEnabled != (index == 1)) Log(@"native TAA selected=%d",index);
        policy.taaEnabled = index == 1;
    }
    return true;
}
} // namespace
bool CanOfferSpatial() { return !spatialObserved.load() && policy.spatial == Capability::Absent; }
void ObserveNativeSpatial() { spatialObserved.store(true); }
void ObserveGraphicsRow(void *dropdown) { Inspect(dropdown, Identify(dropdown)); }

void UpdateGraphicsOptions() {
    if (!NSThread.isMainThread) return;
    if (spatialObserved.load()) policy.spatial = Capability::Native;
    void *tab = FindObject("TabGraphics");
    if (!tab || !Bool(tab,"get_activeInHierarchy")) return;
    static void *componentType, *children;
    if (!componentType) componentType = ManagedTypeObject(FindClass("Assembly-CSharp.dll","MoleMole","MonoDropdownExtention"));
    if (!children) children = FindMethod(Type(tab),"GetComponentsInChildren",2);
    if (!children || !componentType) return;
    bool inactive = false;
    void *args[] = {componentType,&inactive};
    void *rows = Call(children,tab,args);
    auto count = Read<uint64_t>(rows,24);
    if (count == 0 || count>128) return;
    bool fps=false, taa=false, spatial=false;
    for (uint64_t i=0; i<count; ++i) {
        void *dropdown = Read<void *>(rows, 32+8*i);
        Row row = Identify(dropdown);
        if (!Inspect(dropdown,row)) continue;
        fps |= row == Row::FPS;
        taa |= row == Row::TAA;
        spatial |= row == Row::Spatial;
    }
    // A partial page (for example the pre-download menu) cannot prove absence.
    static int fullPages;
    fullPages = fps && taa && !spatial && count >= 6 ? fullPages + 1 : 0;
    if (fullPages >= 3 && policy.spatial == Capability::Unknown && !spatialObserved) {
        policy.spatial = Capability::Absent;
        Log(@"complete graphics page lacks MetalFX");
    }
}
} // namespace PadMode
