// Adapted from Paimonia f75e3c2 (GPL-3.0), MetalFXProbe/SubsurfaceMaterials.m.
#import "SubsurfaceMaterials.h"
#import "SceneLightingConstants.h"
#import <objc/runtime.h>

typedef void (^MFXRenderCommand)(id<MTLRenderCommandEncoder> encoder);

typedef struct {
    NSUInteger slot, enabledOffset, profileOffset;
    MTLDataType enabledType;
} MFXSubsurfaceLayout;

@interface MFXMaskRecipe : NSObject
@property (strong) MTLRenderPipelineDescriptor *descriptor;
@property (strong) id<MTLRenderPipelineState> pipeline;
@property (copy) NSIndexSet *vertexBuffers;
@property (copy) NSIndexSet *vertexTextures;
@property (copy) NSIndexSet *vertexSamplers;
@property NSUInteger mainTextureSlot;
@property NSUInteger iceShapeSlot, iceDetailNormalSlot;
@property MFXSubsurfaceLayout material;
@property BOOL character;
@property BOOL mushroomShader;
@end
@implementation MFXMaskRecipe
@end

@interface MFXMaskDraw : NSObject
@property (strong) MFXMaskRecipe *recipe;
@property (copy) MFXRenderCommand draw;
@property (copy) NSDictionary<NSNumber *, NSArray *> *vertexBindings;
@property (copy) NSDictionary<NSNumber *, id<MTLTexture>> *vertexTextures;
@property (copy) NSArray<MFXRenderCommand> *vertexSamplers;
@property (copy) NSArray<NSInvocation *> *rasterState;
@property float profile;
@end
@implementation MFXMaskDraw
@end

static id<MTLFunction> maskFragment;
static id<MTLDepthStencilState> visibleGeometry;
static NSMapTable<id<MTLTexture>, NSNumber *> *profiles;
static char recipeKey;

BOOL MFXSubsurfacePrepare(id<MTLLibrary> library) {
    maskFragment = [library newFunctionWithName:@"subsurfaceProfileMask"];
    if (!maskFragment) return NO;
    MTLDepthStencilDescriptor *descriptor = [MTLDepthStencilDescriptor new];
    descriptor.depthCompareFunction = MTLCompareFunctionEqual;
    descriptor.depthWriteEnabled = NO;
    visibleGeometry = [library.device newDepthStencilStateWithDescriptor:descriptor];
    profiles = [NSMapTable weakToStrongObjectsMapTable];
    return visibleGeometry != nil;
}

void PaimoniaPublishSubsurfaceProfiles(const void *const *textures,
                                                                              const uint8_t *codes, size_t count) {
    if (!profiles || !NSThread.isMainThread || count > 128) return;
    @synchronized (profiles) {
        [profiles removeAllObjects];
        for (size_t i = 0; i < count; ++i) {
            id<MTLTexture> texture = (__bridge id<MTLTexture>)textures[i];
            if (texture && codes[i] && codes[i] <= 15) [profiles setObject:@(codes[i]) forKey:texture];
        }
    }
}

BOOL MFXSubsurfaceCandidate(MTLRenderPipelineDescriptor *descriptor) {
    NSString *label = descriptor.label;
    return maskFragment && ([label localizedCaseInsensitiveContainsString:@"Character"] ||
        [label hasPrefix:@"miHoYo/Scene/"] || [label hasPrefix:@"miHoYo/Uber/"]) &&
        descriptor.vertexFunction && descriptor.rasterSampleCount == 1 &&
        descriptor.depthAttachmentPixelFormat == MTLPixelFormatDepth32Float &&
        descriptor.colorAttachments[0].pixelFormat == MTLPixelFormatBGRA8Unorm &&
        descriptor.colorAttachments[1].pixelFormat == MTLPixelFormatBGRA8Unorm_sRGB &&
        descriptor.colorAttachments[2].pixelFormat == MTLPixelFormatBGRA8Unorm_sRGB;
}

static MFXSubsurfaceLayout SubsurfaceLayout(MTLRenderPipelineReflection *reflection) {
    for (id<MTLBinding> binding in reflection.fragmentBindings) {
        if (!binding.isUsed || binding.type != MTLBindingTypeBuffer || binding.index >= 31 ||
            binding.access != MTLBindingAccessReadOnly) continue;
        id<MTLBufferBinding> buffer = (id<MTLBufferBinding>)binding;
        MTLStructMember *enabled = [buffer.bufferStructType memberByName:@"_EnableSSS"];
        MTLStructMember *profile = [buffer.bufferStructType memberByName:@"_CustomSSSProfile"];
        if (!enabled || !profile || profile.dataType != MTLDataTypeFloat || buffer.bufferDataSize < sizeof(float)) continue;
        if (enabled.dataType != MTLDataTypeFloat && enabled.dataType != MTLDataTypeUInt &&
            enabled.dataType != MTLDataTypeInt) continue;
        if (MAX(enabled.offset, profile.offset) > buffer.bufferDataSize - sizeof(float)) continue;
        return (MFXSubsurfaceLayout){binding.index, enabled.offset, profile.offset, enabled.dataType};
    }
    return (MFXSubsurfaceLayout){.slot = NSNotFound};
}

static NSNumber *ReadSubsurfaceProfile(const void *data, NSUInteger length, MFXSubsurfaceLayout layout) {
    if (!data || layout.slot == NSNotFound || length < sizeof(float) ||
        MAX(layout.enabledOffset, layout.profileOffset) > length - sizeof(float)) return nil;
    const uint8_t *bytes = data;
    float profile;
    memcpy(&profile, bytes + layout.profileOffset, sizeof(profile));
    BOOL enabled;
    if (layout.enabledType == MTLDataTypeFloat) {
        float value;
        memcpy(&value, bytes + layout.enabledOffset, sizeof(value));
        enabled = isfinite(value) && value > 0.5f;
    } else {
        uint32_t value;
        memcpy(&value, bytes + layout.enabledOffset, sizeof(value));
        enabled = value == 1;
    }
    if (!enabled || !isfinite(profile) || profile < 1 || profile > 15 || profile != floorf(profile)) return @0;
    return @((uint8_t)profile);
}

void MFXSubsurfaceReflect(id<MTLRenderPipelineState> pipeline, MTLRenderPipelineDescriptor *descriptor,
                          MTLRenderPipelineReflection *reflection) {
    if (!reflection) return;
    NSUInteger slot = NSNotFound, iceShapeSlot = NSNotFound, iceDetailNormalSlot = NSNotFound;
    const BOOL iceShader = [descriptor.label isEqualToString:@"miHoYo/Scene/Ice"];
    for (id<MTLBinding> binding in reflection.fragmentBindings) {
        if (!binding.isUsed || binding.type != MTLBindingTypeTexture || binding.index >= 128) continue;
        if ([binding.name isEqualToString:@"_MainTex"]) slot = binding.index;
        if (iceShader && [binding.name isEqualToString:@"_ShapeTex"]) iceShapeSlot = binding.index;
        if (iceShader && [binding.name isEqualToString:@"_DetailBumpMap"]) iceDetailNormalSlot = binding.index;
    }
    const BOOL character = [descriptor.label localizedCaseInsensitiveContainsString:@"Character"];
    const MFXSubsurfaceLayout material = SubsurfaceLayout(reflection);
    const BOOL iceTextures = iceShapeSlot != NSNotFound && iceDetailNormalSlot != NSNotFound;
    if (material.slot == NSNotFound && slot == NSNotFound && !iceTextures) return;
    NSMutableIndexSet *buffers = [NSMutableIndexSet indexSet];
    NSMutableIndexSet *textures = [NSMutableIndexSet indexSet];
    NSMutableIndexSet *samplers = [NSMutableIndexSet indexSet];
    for (id<MTLBinding> binding in reflection.vertexBindings) {
        if (!binding.isUsed) continue;
        if (binding.access != MTLBindingAccessReadOnly) return;
        if (binding.type == MTLBindingTypeBuffer && binding.index < 31) {
            [buffers addIndex:binding.index];
        } else if (binding.type == MTLBindingTypeTexture && binding.index < 128) {
            const NSUInteger count = MAX(1, ((id<MTLTextureBinding>)binding).arrayLength);
            if (count > 128 - binding.index) return;
            [textures addIndexesInRange:NSMakeRange(binding.index, count)];
        } else if (binding.type == MTLBindingTypeSampler && binding.index < 16) {
            [samplers addIndex:binding.index];
        } else {
            return;
        }
    }
    MTLRenderPipelineDescriptor *mask = [MTLRenderPipelineDescriptor new];
    mask.label = @"Paimonia Subsurface Material Mask";
    mask.vertexFunction = descriptor.vertexFunction;
    mask.vertexDescriptor = descriptor.vertexDescriptor;
    mask.fragmentFunction = maskFragment;
    mask.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    mask.inputPrimitiveTopology = descriptor.inputPrimitiveTopology;
    mask.colorAttachments[0].pixelFormat = MTLPixelFormatR8Unorm;
    MFXMaskRecipe *recipe = [MFXMaskRecipe new];
    recipe.descriptor = mask;
    recipe.vertexBuffers = buffers;
    recipe.vertexTextures = textures;
    recipe.vertexSamplers = samplers;
    recipe.mainTextureSlot = slot;
    recipe.iceShapeSlot = iceTextures ? iceShapeSlot : NSNotFound;
    recipe.iceDetailNormalSlot = iceDetailNormalSlot;
    recipe.material = material;
    recipe.character = character;
    recipe.mushroomShader = [descriptor.label isEqualToString:@"miHoYo/Scene/Iridescence"] ||
        [descriptor.label isEqualToString:@"miHoYo/Scene/lamp"];
    objc_setAssociatedObject(pipeline, &recipeKey, recipe, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static uint8_t DiffusionProfile(id<MTLTexture> texture, BOOL character) {
    if (!texture) return 0;
    NSNumber *profile;
    @synchronized (profiles) { profile = [profiles objectForKey:texture]; }
    if (profile) return profile.unsignedCharValue;

    // The mobile renderer may omit a profile for the avatar's face texture.
    // Reserve a profile outside Unity's authored range for this material.
    NSString *label = texture.label;
    if (character && texture.textureType == MTLTextureType2D &&
        [label hasPrefix:@"Avatar_"] && [label hasSuffix:@"_Tex_Face_Diffuse"]) return 16;
    return 0;
}

@interface MFXMaskRecorder : NSProxy
@property (strong) id<MTLRenderCommandEncoder> encoder;
@property (strong) id<MTLTexture> depth;
@property (strong) MFXMaskRecipe *recipe;
@property (strong) NSMutableDictionary<NSNumber *, NSArray *> *vertexBindings;
@property (strong) NSMutableDictionary<NSNumber *, id<MTLTexture>> *vertexTextures;
@property (strong) NSMutableDictionary<NSNumber *, MFXRenderCommand> *vertexSamplers;
@property (strong) NSMutableDictionary<NSNumber *, id<MTLTexture>> *fragmentTextures;
@property (strong) NSMutableDictionary<NSString *, NSInvocation *> *rasterState;
@property (strong) NSMutableArray<MFXMaskDraw *> *draws;
@property (strong) id<MTLBuffer> materialBuffer;
@property NSUInteger materialOffset;
@property (strong) NSNumber *inlineProfile;
@property (copy) MFXMaskEncoderFactory makeEncoder;
@property (copy) MFXMaskFinished finish;
@property BOOL unsupportedRaster;
@end

@implementation MFXMaskRecorder
- (BOOL)respondsToSelector:(SEL)selector { return [self.encoder respondsToSelector:selector]; }
- (BOOL)conformsToProtocol:(Protocol *)protocol { return [self.encoder conformsToProtocol:protocol]; }
- (NSMethodSignature *)methodSignatureForSelector:(SEL)selector {
    return [(NSObject *)self.encoder methodSignatureForSelector:selector];
}

- (void)setRenderPipelineState:(id<MTLRenderPipelineState>)state {
    [self.encoder setRenderPipelineState:state];
    MFXMaskRecipe *recipe = objc_getAssociatedObject(state, &recipeKey);
    if (self.recipe == recipe) return;
    self.materialBuffer = nil;
    self.inlineProfile = nil;
    self.recipe = recipe;
}

- (void)setFragmentBytes:(const void *)bytes length:(NSUInteger)length atIndex:(NSUInteger)index {
    [self.encoder setFragmentBytes:bytes length:length atIndex:index];
    if (self.recipe && index == self.recipe.material.slot) {
        self.inlineProfile = ReadSubsurfaceProfile(bytes, length, self.recipe.material);
        self.materialBuffer = nil;
    }
}

- (void)setFragmentTexture:(id<MTLTexture>)texture atIndex:(NSUInteger)index {
    [self.encoder setFragmentTexture:texture atIndex:index];
    self.fragmentTextures[@(index)] = texture;
}

- (void)setVertexBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index {
    [self.encoder setVertexBuffer:buffer offset:offset atIndex:index];
    self.vertexBindings[@(index)] = buffer ? @[buffer, @(offset)] : nil;
}

- (void)setVertexBufferOffset:(NSUInteger)offset atIndex:(NSUInteger)index {
    [self.encoder setVertexBufferOffset:offset atIndex:index];
    NSArray *binding = self.vertexBindings[@(index)];
    self.vertexBindings[@(index)] = binding.count == 2 ? @[binding[0], @(offset)] : nil;
}

- (void)setVertexBytes:(const void *)bytes length:(NSUInteger)length atIndex:(NSUInteger)index {
    [self.encoder setVertexBytes:bytes length:length atIndex:index];
    self.vertexBindings[@(index)] = bytes && length && length <= 16384
        ? @[[NSData dataWithBytes:bytes length:length]] : nil;
}

- (void)setVertexTexture:(id<MTLTexture>)texture atIndex:(NSUInteger)index {
    [self.encoder setVertexTexture:texture atIndex:index];
    self.vertexTextures[@(index)] = texture;
}

- (void)recordVertexSampler:(id<MTLSamplerState>)sampler index:(NSUInteger)index
                    clamped:(BOOL)clamped minimum:(float)minimum maximum:(float)maximum {
    if (!sampler) {
        [self.vertexSamplers removeObjectForKey:@(index)];
        return;
    }
    self.vertexSamplers[@(index)] = ^(id<MTLRenderCommandEncoder> encoder) {
        if (clamped) [encoder setVertexSamplerState:sampler lodMinClamp:minimum lodMaxClamp:maximum atIndex:index];
        else [encoder setVertexSamplerState:sampler atIndex:index];
    };
}

- (uint8_t)profileForPrimitive:(MTLPrimitiveType)primitive {
    if (primitive != MTLPrimitiveTypeTriangle || self.unsupportedRaster || !self.recipe || self.draws.count >= 96) return 0;
    NSNumber *authored = self.inlineProfile;
    id<MTLBuffer> buffer = self.materialBuffer;
    if (!authored && buffer.storageMode == MTLStorageModeShared && buffer.contents && self.materialOffset <= buffer.length)
        authored = ReadSubsurfaceProfile((const uint8_t *)buffer.contents + self.materialOffset,
            buffer.length - self.materialOffset, self.recipe.material);
    if (authored.unsignedCharValue) return authored.unsignedCharValue;
    id<MTLTexture> texture = self.fragmentTextures[@(self.recipe.mainTextureSlot)];
    // The mobile cap and stem share a texture but omit their desktop
    // diffusion profile. Other shaders also use that texture.
    if (self.recipe.mushroomShader &&
        [texture.label isEqualToString:@"Area_Cyjy_Prop_DOWN_Mogu_Diffuse"]) return MFXSubsurfaceMushroom;
    if (self.recipe.iceShapeSlot != NSNotFound) {
        id<MTLTexture> shape = self.fragmentTextures[@(self.recipe.iceShapeSlot)];
        id<MTLTexture> detailNormal = self.fragmentTextures[@(self.recipe.iceDetailNormalSlot)];
        if ([shape.label isEqualToString:@"Stages_Ice_Detail_01_T4_Mask"] &&
            [detailNormal.label isEqualToString:@"Stages_Crystal_Reflect_T4_Normal"]) return MFXSubsurfaceIce;
    }
    if (authored) return authored.unsignedCharValue;
    return DiffusionProfile(texture, self.recipe.character);
}

- (void)captureDraw:(MFXRenderCommand)command profile:(uint8_t)profile {
    NSMutableDictionary *bindings = [NSMutableDictionary new];
    [self.recipe.vertexBuffers enumerateIndexesUsingBlock:^(NSUInteger index, BOOL *stop) {
        NSArray *binding = self.vertexBindings[@(index)];
        if (binding) bindings[@(index)] = binding;
        else *stop = YES;
    }];
    if (bindings.count != self.recipe.vertexBuffers.count) return;
    NSMutableDictionary *textures = [NSMutableDictionary new];
    [self.recipe.vertexTextures enumerateIndexesUsingBlock:^(NSUInteger index, BOOL *stop) {
        id<MTLTexture> texture = self.vertexTextures[@(index)];
        if (texture && texture != self.depth && texture.parentTexture != self.depth) textures[@(index)] = texture;
        else *stop = YES;
    }];
    if (textures.count != self.recipe.vertexTextures.count) return;
    NSMutableArray<MFXRenderCommand> *samplers = [NSMutableArray new];
    [self.recipe.vertexSamplers enumerateIndexesUsingBlock:^(NSUInteger index, BOOL *stop) {
        MFXRenderCommand sampler = self.vertexSamplers[@(index)];
        if (sampler) [samplers addObject:sampler];
        else *stop = YES;
    }];
    if (samplers.count != self.recipe.vertexSamplers.count) return;
    MFXMaskDraw *draw = [MFXMaskDraw new];
    draw.draw = command;
    draw.recipe = self.recipe;
    draw.vertexBindings = bindings;
    draw.vertexTextures = textures;
    draw.vertexSamplers = samplers;
    draw.rasterState = self.rasterState.allValues;
    draw.profile = profile / 255.0f;
    [self.draws addObject:draw];
}

// Most draws do not use a diffusion profile. Record a replay command only for eligible draws.
- (void)drawPrimitives:(MTLPrimitiveType)type vertexStart:(NSUInteger)start vertexCount:(NSUInteger)count {
    [self.encoder drawPrimitives:type vertexStart:start vertexCount:count];
    uint8_t profile = [self profileForPrimitive:type];
    if (profile) [self captureDraw:^(id<MTLRenderCommandEncoder> out) {
        [out drawPrimitives:type vertexStart:start vertexCount:count];
    } profile:profile];
}

- (void)drawPrimitives:(MTLPrimitiveType)type vertexStart:(NSUInteger)start vertexCount:(NSUInteger)count
        instanceCount:(NSUInteger)instances {
    [self.encoder drawPrimitives:type vertexStart:start vertexCount:count instanceCount:instances];
    uint8_t profile = [self profileForPrimitive:type];
    if (profile) [self captureDraw:^(id<MTLRenderCommandEncoder> out) {
        [out drawPrimitives:type vertexStart:start vertexCount:count instanceCount:instances];
    } profile:profile];
}

- (void)drawPrimitives:(MTLPrimitiveType)type vertexStart:(NSUInteger)start vertexCount:(NSUInteger)count
        instanceCount:(NSUInteger)instances baseInstance:(NSUInteger)baseInstance {
    [self.encoder drawPrimitives:type vertexStart:start vertexCount:count instanceCount:instances baseInstance:baseInstance];
    uint8_t profile = [self profileForPrimitive:type];
    if (profile) [self captureDraw:^(id<MTLRenderCommandEncoder> out) {
        [out drawPrimitives:type vertexStart:start vertexCount:count instanceCount:instances baseInstance:baseInstance];
    } profile:profile];
}

- (void)drawIndexedPrimitives:(MTLPrimitiveType)type indexCount:(NSUInteger)count indexType:(MTLIndexType)indexType
                  indexBuffer:(id<MTLBuffer>)indices indexBufferOffset:(NSUInteger)offset {
    [self.encoder drawIndexedPrimitives:type indexCount:count indexType:indexType indexBuffer:indices indexBufferOffset:offset];
    uint8_t profile = [self profileForPrimitive:type];
    if (profile) [self captureDraw:^(id<MTLRenderCommandEncoder> out) {
        [out drawIndexedPrimitives:type indexCount:count indexType:indexType indexBuffer:indices indexBufferOffset:offset];
    } profile:profile];
}

- (void)drawIndexedPrimitives:(MTLPrimitiveType)type indexCount:(NSUInteger)count indexType:(MTLIndexType)indexType
                  indexBuffer:(id<MTLBuffer>)indices indexBufferOffset:(NSUInteger)offset instanceCount:(NSUInteger)instances {
    [self.encoder drawIndexedPrimitives:type indexCount:count indexType:indexType indexBuffer:indices
                      indexBufferOffset:offset instanceCount:instances];
    uint8_t profile = [self profileForPrimitive:type];
    if (profile) [self captureDraw:^(id<MTLRenderCommandEncoder> out) {
        [out drawIndexedPrimitives:type indexCount:count indexType:indexType indexBuffer:indices
                 indexBufferOffset:offset instanceCount:instances];
    } profile:profile];
}

- (void)drawIndexedPrimitives:(MTLPrimitiveType)type indexCount:(NSUInteger)count indexType:(MTLIndexType)indexType
                  indexBuffer:(id<MTLBuffer>)indices indexBufferOffset:(NSUInteger)offset instanceCount:(NSUInteger)instances
                    baseVertex:(NSInteger)baseVertex baseInstance:(NSUInteger)baseInstance {
    [self.encoder drawIndexedPrimitives:type indexCount:count indexType:indexType indexBuffer:indices
                      indexBufferOffset:offset instanceCount:instances baseVertex:baseVertex baseInstance:baseInstance];
    uint8_t profile = [self profileForPrimitive:type];
    if (profile) [self captureDraw:^(id<MTLRenderCommandEncoder> out) {
        [out drawIndexedPrimitives:type indexCount:count indexType:indexType indexBuffer:indices
                 indexBufferOffset:offset instanceCount:instances baseVertex:baseVertex baseInstance:baseInstance];
    } profile:profile];
}

- (void)encodeMask {
    if (!self.draws.count || !self.makeEncoder) return;
    id<MTLDevice> device = self.depth.device;
    MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
        width:self.depth.width height:self.depth.height mipmapped:NO];
    descriptor.storageMode = MTLStorageModePrivate;
    descriptor.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    id<MTLTexture> mask = [device newTextureWithDescriptor:descriptor];
    if (!mask) return;
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = mask;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.depthAttachment.texture = self.depth;
    pass.depthAttachment.loadAction = MTLLoadActionLoad;
    pass.depthAttachment.storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> outEncoder = self.makeEncoder(pass);
    if (!outEncoder) return;
    outEncoder.label = @"Paimonia Subsurface Material Mask";
    [outEncoder setDepthStencilState:visibleGeometry];
    unsigned rendered = 0;
    for (MFXMaskDraw *draw in self.draws) {
        MFXMaskRecipe *recipe = draw.recipe;
        @synchronized (recipe) {
            if (!recipe.pipeline && recipe.descriptor) {
                recipe.pipeline = [device newRenderPipelineStateWithDescriptor:recipe.descriptor error:nil];
                recipe.descriptor = nil;
            }
        }
        if (!recipe.pipeline) continue;
        [outEncoder setRenderPipelineState:recipe.pipeline];
        [outEncoder setViewport:(MTLViewport){0, 0, self.depth.width, self.depth.height, 0, 1}];
        [outEncoder setScissorRect:(MTLScissorRect){0, 0, self.depth.width, self.depth.height}];
        [outEncoder setCullMode:MTLCullModeNone];
        [outEncoder setFrontFacingWinding:MTLWindingClockwise];
        [outEncoder setTriangleFillMode:MTLTriangleFillModeFill];
        [outEncoder setDepthClipMode:MTLDepthClipModeClip];
        [outEncoder setDepthBias:0 slopeScale:0 clamp:0];
        for (NSInvocation *state in draw.rasterState) [state invokeWithTarget:outEncoder];
        for (NSNumber *key in draw.vertexBindings) {
            NSArray *binding = draw.vertexBindings[key];
            if (binding.count == 1) {
                NSData *bytes = binding.firstObject;
                [outEncoder setVertexBytes:bytes.bytes length:bytes.length atIndex:key.unsignedIntegerValue];
            } else {
                [outEncoder setVertexBuffer:binding[0] offset:[binding[1] unsignedIntegerValue] atIndex:key.unsignedIntegerValue];
            }
        }
        for (NSNumber *index in draw.vertexTextures)
            [outEncoder setVertexTexture:draw.vertexTextures[index] atIndex:index.unsignedIntegerValue];
        for (MFXRenderCommand bind in draw.vertexSamplers) bind(outEncoder);
        const float profile = draw.profile;
        [outEncoder setFragmentBytes:&profile length:sizeof(profile) atIndex:0];
        draw.draw(outEncoder);
        ++rendered;
    }
    [outEncoder endEncoding];
    if (rendered && self.finish) self.finish(mask);
}

- (void)forwardInvocation:(NSInvocation *)invocation {
    SEL selector = invocation.selector;
    [invocation invokeWithTarget:self.encoder];
    if (selector == @selector(endEncoding)) {
        [self encodeMask];
        return;
    }
    if (self.recipe && self.recipe.material.slot != NSNotFound &&
        selector == @selector(setFragmentBuffer:offset:atIndex:)) {
        __unsafe_unretained id<MTLBuffer> buffer;
        NSUInteger offset, index;
        [invocation getArgument:&buffer atIndex:2];
        [invocation getArgument:&offset atIndex:3];
        [invocation getArgument:&index atIndex:4];
        if (index == self.recipe.material.slot) {
            self.materialBuffer = buffer;
            self.materialOffset = offset;
            self.inlineProfile = nil;
        }
    } else if (self.recipe && self.recipe.material.slot != NSNotFound &&
               selector == @selector(setFragmentBuffers:offsets:withRange:)) {
        __unsafe_unretained id<MTLBuffer> const *buffers;
        const NSUInteger *offsets;
        NSRange range;
        [invocation getArgument:&buffers atIndex:2];
        [invocation getArgument:&offsets atIndex:3];
        [invocation getArgument:&range atIndex:4];
        const NSUInteger slot = self.recipe.material.slot;
        if (NSLocationInRange(slot, range)) {
            self.materialBuffer = buffers && offsets ? buffers[slot - range.location] : nil;
            self.materialOffset = offsets ? offsets[slot - range.location] : 0;
            self.inlineProfile = nil;
        }
    } else if (self.recipe && self.recipe.material.slot != NSNotFound &&
               selector == @selector(setFragmentBufferOffset:atIndex:)) {
        NSUInteger offset, index;
        [invocation getArgument:&offset atIndex:2];
        [invocation getArgument:&index atIndex:3];
        if (index == self.recipe.material.slot) {
            self.materialOffset = offset;
            self.inlineProfile = nil;
        }
    } else if (selector == @selector(setVertexBuffers:offsets:withRange:)) {
        __unsafe_unretained id const *buffers;
        const NSUInteger *offsets;
        NSRange range;
        [invocation getArgument:&buffers atIndex:2];
        [invocation getArgument:&offsets atIndex:3];
        [invocation getArgument:&range atIndex:4];
        if (range.location <= 31 && range.length <= 31 - range.location)
            for (NSUInteger index = 0; index < range.length; ++index) {
                id buffer = buffers ? buffers[index] : nil;
                self.vertexBindings[@(range.location + index)] = buffer && offsets ? @[buffer, @(offsets[index])] : nil;
            }
    } else if (selector == @selector(setVertexTextures:withRange:) || selector == @selector(setFragmentTextures:withRange:)) {
        const id<MTLTexture> __unsafe_unretained *textures;
        NSRange range;
        [invocation getArgument:&textures atIndex:2];
        [invocation getArgument:&range atIndex:3];
        NSMutableDictionary *bindings = selector == @selector(setVertexTextures:withRange:) ? self.vertexTextures : self.fragmentTextures;
        if (range.location <= 128 && range.length <= 128 - range.location)
            for (NSUInteger index = 0; index < range.length; ++index)
                bindings[@(range.location + index)] = textures ? textures[index] : nil;
    } else if (selector == @selector(setVertexSamplerState:atIndex:) ||
               selector == @selector(setVertexSamplerState:lodMinClamp:lodMaxClamp:atIndex:)) {
        __unsafe_unretained id<MTLSamplerState> sampler;
        NSUInteger index;
        float minimum = 0, maximum = 0;
        const BOOL clamped = selector == @selector(setVertexSamplerState:lodMinClamp:lodMaxClamp:atIndex:);
        [invocation getArgument:&sampler atIndex:2];
        [invocation getArgument:&index atIndex:clamped ? 5 : 3];
        if (clamped) {
            [invocation getArgument:&minimum atIndex:3];
            [invocation getArgument:&maximum atIndex:4];
        }
        [self recordVertexSampler:sampler index:index clamped:clamped minimum:minimum maximum:maximum];
    } else if (selector == @selector(setVertexSamplerStates:withRange:) ||
               selector == @selector(setVertexSamplerStates:lodMinClamps:lodMaxClamps:withRange:)) {
        const id<MTLSamplerState> __unsafe_unretained *samplers;
        const float *minimums = NULL, *maximums = NULL;
        NSRange range;
        const BOOL clamped = selector == @selector(setVertexSamplerStates:lodMinClamps:lodMaxClamps:withRange:);
        [invocation getArgument:&samplers atIndex:2];
        [invocation getArgument:&range atIndex:clamped ? 5 : 3];
        if (clamped) {
            [invocation getArgument:&minimums atIndex:3];
            [invocation getArgument:&maximums atIndex:4];
        }
        if (range.location <= 16 && range.length <= 16 - range.location && samplers &&
            (!clamped || (minimums && maximums))) {
            for (NSUInteger index = 0; index < range.length; ++index) {
                [self recordVertexSampler:samplers[index] index:range.location + index clamped:clamped
                                  minimum:clamped ? minimums[index] : 0 maximum:clamped ? maximums[index] : 0];
            }
        }
    } else if (selector == @selector(setViewport:) || selector == @selector(setScissorRect:) ||
               selector == @selector(setCullMode:) || selector == @selector(setFrontFacingWinding:) ||
               selector == @selector(setTriangleFillMode:) || selector == @selector(setDepthClipMode:) ||
               selector == @selector(setDepthBias:slopeScale:clamp:)) {
        [invocation retainArguments];
        invocation.target = nil;
        self.rasterState[NSStringFromSelector(selector)] = invocation;
    } else if (selector == @selector(setViewports:count:) || selector == @selector(setScissorRects:count:)) {
        self.unsupportedRaster = YES;
    }
}
@end

id<MTLRenderCommandEncoder> MFXSubsurfaceRecord(id<MTLRenderCommandEncoder> encoder, id<MTLTexture> depth,
                                                MFXMaskEncoderFactory makeEncoder, MFXMaskFinished finish) {
    if (!encoder || !depth || !visibleGeometry || !profiles) return encoder;
    MFXMaskRecorder *recorder = [MFXMaskRecorder alloc];
    recorder.encoder = encoder;
    recorder.depth = depth;
    recorder.makeEncoder = makeEncoder;
    recorder.finish = finish;
    recorder.vertexBindings = [NSMutableDictionary new];
    recorder.vertexTextures = [NSMutableDictionary new];
    recorder.vertexSamplers = [NSMutableDictionary new];
    recorder.fragmentTextures = [NSMutableDictionary new];
    recorder.rasterState = [NSMutableDictionary new];
    recorder.draws = [NSMutableArray new];
    return (id<MTLRenderCommandEncoder>)recorder;
}
