#pragma once
#import <Foundation/Foundation.h>
#import "SceneLightingConstants.h"
#include <stdbool.h>
#if defined(GPM_DEVICE_TESTS)
#define GPM_LIGHTING_DIAGNOSTICS 1
#else
#define GPM_LIGHTING_DIAGNOSTICS 0
#endif

#ifdef __cplusplus
extern "C" {
#endif
void GPMWorldLog(NSString *format,...) NS_FORMAT_FUNCTION(1,2);
bool PaimoniaPublishReflectionScene(uint32_t scene);
bool PaimoniaReflectionsSuspended(void);
int32_t PaimoniaGlobalIlluminationState(void);
int32_t PaimoniaReflectionsState(void);
int32_t PaimoniaSubsurfaceScatteringState(void);
int32_t PaimoniaVolumetricFogState(void);
bool PaimoniaSetGlobalIllumination(int32_t enabled);
bool PaimoniaSetReflections(int32_t mode);
bool PaimoniaSetSubsurfaceScattering(int32_t enabled);
bool PaimoniaSetVolumetricFog(int32_t enabled);
bool PaimoniaSubsurfaceNeedsMaterials(void);
bool PaimoniaSceneLightingNeedsCamera(void);
void PaimoniaPublishLightingCameraForView(const float *projection,const float *view,const void *viewIdentity);
void PaimoniaPublishLightingEnvironment(const MFXLightingEnvironment *,const void *viewIdentity);
void PaimoniaPublishFogLightsV2(const MFXFogLights *,const void *viewIdentity);
void PaimoniaPublishSubsurfaceProfiles(const void *const *textures,const uint8_t *codes,size_t count);
#ifdef __cplusplus
}
#endif
