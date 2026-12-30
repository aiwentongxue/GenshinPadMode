// Adapted from Paimonia f75e3c2 (GPL-3.0), MetalFXProbe/SceneLightingConstants.h.
#pragma once

#if defined(__METAL_VERSION__)
typedef metal::float4 MFXLightVector;
#else
#include <simd/simd.h>
typedef simd_float4 MFXLightVector;
#endif

typedef struct {
    MFXLightVector sky;
    MFXLightVector ground;
    MFXLightVector sunlight;
    MFXLightVector sunDirection;
} MFXLightingEnvironment;

enum {
    MFXLightingIndirect = 1,
    MFXLightingReflection = 2,
    MFXLightingSubsurface = 4,
    MFXLightingFog = 8,
    MFXFogCandidateCount = 128,
    MFXFogLightCount = 32,
    MFXFogTileColumns = 32,
    MFXFogTileRows = 18,
    MFXFogDepthSlices = 48,
    MFXFogSliceWidth = 2,
    MFXFogMaxWidth = 640,
    MFXLampColumns = 64,
    MFXLampRows = 36,
    MFXLampCount = MFXLampColumns * MFXLampRows,
    MFXSubsurfaceMushroom = 17,
    MFXSubsurfaceIce = 18,
    MFXProbeGridSize = 16,
    MFXProbeCellCount = MFXProbeGridSize * MFXProbeGridSize * MFXProbeGridSize,
    MFXProbeLevelCount = 2,
    MFXProbeCoarseScale = 3,
    MFXProbeCaptureWidth = 256,
    MFXProbeCaptureHeight = 144,
    MFXProbeWeightWord = 9,
    MFXProbeAreaWord = MFXProbeWeightWord + 1,
    MFXProbeAgeWord = MFXProbeAreaWord + 1,
    MFXProbeWordCount = MFXProbeAgeWord + 1,
    MFXProbeWeightScale = 1024,
    MFXProbeAreaScale = 65535,
    MFXProbeResolvedVectors = 3,
    MFXSkyProbeCount = 2,
    MFXSkyProbeWordCount = 7,
    MFXSkyProbeResolvedVectors = 2,
    MFXSkyProbeOffset = MFXProbeCellCount * MFXProbeLevelCount * MFXProbeWordCount,
    MFXSkyProbeResolvedOffset = MFXProbeCellCount * MFXProbeLevelCount * MFXProbeResolvedVectors,
    MFXLightingProbeWords = MFXSkyProbeOffset + MFXSkyProbeCount * MFXSkyProbeWordCount,
    MFXLightingResolvedVectors = MFXSkyProbeResolvedOffset + MFXSkyProbeCount * MFXSkyProbeResolvedVectors,
    MFXProbeLifetimeMS = 450,
    MFXVisibilitySubdivisions = 3,
    MFXVisibilityGridSize = MFXProbeGridSize * MFXVisibilitySubdivisions,
    MFXVisibilityCellCount = MFXVisibilityGridSize * MFXVisibilityGridSize * MFXVisibilityGridSize,
    MFXVisibilityClear = 1,
    MFXVisibilitySurface = 2,
    MFXVisibilityStateMask = 3
};

// Kept separate from the GI environment so either effect can be enabled
// on its own. The bridge publishes world-space sources. The renderer
// converts the active set to view space once per frame, before encoding.
typedef struct {
    MFXLightVector positionRange;    // xyz origin, w radius in world units
    MFXLightVector directionCone;    // xyz forward, w outer cosine (-1 for a point)
    MFXLightVector colorIntensity;
} MFXFogLight;

typedef struct {
    MFXFogLight sources[MFXFogCandidateCount];  // zero range ends the array
} MFXFogLights;

// One mask bit per light potentially intersecting this screen tile. The
// final fragment clips the volume against the receiver's own depth.
typedef struct {
    MFXFogLight sources[MFXFogLightCount];
    unsigned int masks[MFXFogTileColumns * MFXFogTileRows];
    MFXLightVector sunlight;
    // Cumulative masks in positive view depth. The last slice extends to infinity.
    unsigned int depthMasks[MFXFogDepthSlices];
} MFXFogFrame;

// One compact, depth-resolved emissive patch per reduction cell.
typedef struct {
    MFXLightVector centerArea;
    MFXLightVector radiance;
} MFXFogLamp;

enum {
    MFXLampFieldWidth = 112,
    MFXLampFieldHeight = 64,
    MFXLampFieldDepth = 64,
    MFXLampGroupWidth = 8,
    MFXLampGroupHeight = 4,
    MFXLampBatch = 9,
    MFXLampWorkers = MFXLampCount / MFXLampBatch
};

typedef struct {
    MFXLightVector centerRadius;  // view space, zero radius skips the direct draw
    MFXLightVector emission;      // RGB scattering, w clipped quad area in screens
} MFXLampVolume;

// The partition pass rewrites sources in place and compacts the portion
// to integrate into the field. Only fieldSources[0..count) is live.
typedef struct {
    MFXLampVolume sources[MFXLampCount];
    MFXLampVolume fieldSources[MFXLampCount];
    unsigned int count;
} MFXLampSet;
