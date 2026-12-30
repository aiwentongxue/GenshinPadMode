#pragma once
#include "Options.hpp"
namespace PadMode {
bool CameraOptionReady(Option id);
bool ApplyCameraOption(Option id,int value);
void TrackCamera(void *camera,bool world);
void BeforeWorldCull(void *layer);
void AfterWorldCull(void *layer);
}
