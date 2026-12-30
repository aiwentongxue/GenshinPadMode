#pragma once
@class GCController;

namespace PadMode {
void ObserveController(GCController *active);
void RefreshControllerGlyphs(void *inputOwner);
bool HasDualSense();
int DualSenseStyle();
bool SetDualSenseStyle(int style);
}
