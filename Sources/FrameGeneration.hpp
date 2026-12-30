#pragma once
#include "FramePolicy.hpp"
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>

namespace PadMode {
bool SceneSupportsANR();
bool InterpolationActive();
bool InterpolationFailed();
#if defined(GPM_DEVICE_TESTS)
struct FrameCounts {
    uint64_t generated, mid, real, dropped, pairs;
};
FrameCounts DisplayCounts();
#endif
void Interpolate(bool requested);
void InvalidateHistory();
void CalibrateClip(float nearZ,float farZ);
bool PreparingSecondDrawable();
void PrepareInterpolation(CAMetalLayer *layer);
void MarkInterpolationDrawable(id<CAMetalDrawable> drawable);
MTLRenderPassDescriptor *InterpolationPass(id<MTLCommandBuffer> buffer,MTLRenderPassDescriptor *pass,bool world);
FramePreview PreviewFrameMenu(void *dropdown,bool opening);
bool ANRChosen();
void ConfigureFrameMenu();
void RefreshFrameCaptionBeforeCanvas();
NSString *FrameMenuStatus();
bool UpdateFrameConditions(bool world,int gameFPS,uint64_t nativePresentations);
extern NSNotificationName const FrameStatusChanged;
} // namespace PadMode
