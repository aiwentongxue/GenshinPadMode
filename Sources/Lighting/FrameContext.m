// Adapted from Paimonia f75e3c2 (GPL-3.0), MetalFXProbe/FrameContext.m.
#import "FrameContext.h"
#import <objc/runtime.h>
#import <stdatomic.h>

static char kCommandContextKey;
static char kEncoderContextKey;
static atomic_ullong gNextContextID = 1;

@interface GPMWorldPassRecord : NSObject
@property (nonatomic, strong) id<MTLTexture> color;
@property (nonatomic, strong) id<MTLTexture> secondaryColor;
@property (nonatomic, strong) id<MTLTexture> thirdColor;
@property (nonatomic, strong) id<MTLTexture> depth;
@property (nonatomic, strong) id<MTLTexture> stencil;
@property (nonatomic, copy) NSArray<id<MTLTexture>> *attachments;
@property (nonatomic) NSUInteger number;
@property (nonatomic) MTLStoreAction colorStoreAction;
@property (nonatomic) MTLStoreAction secondaryStoreAction;
@property (nonatomic) MTLStoreAction thirdStoreAction;
@property (nonatomic) MTLStoreAction depthStoreAction;
@property (nonatomic) MTLLoadAction depthLoadAction;
@property (nonatomic) MTLStoreAction stencilStoreAction;
@property (nonatomic) MTLLoadAction stencilLoadAction;
@property (nonatomic) BOOL colorIsBaseSubresource;
@property (nonatomic) BOOL secondaryIsBaseSubresource;
@property (nonatomic) BOOL thirdIsBaseSubresource;
@property (nonatomic) BOOL depthIsBaseSubresource;
@property (nonatomic) BOOL ended;
@end

@implementation GPMWorldPassRecord
@end

@interface GPMWorldFrameContext ()
@property (nonatomic, readwrite) uint64_t identifier;
@property (nonatomic, readwrite, weak) id<MTLCommandBuffer> commandBuffer;
@property (nonatomic, strong) NSMutableArray<GPMWorldPassRecord *> *passes;
@property (nonatomic) const void *activeEncoder;
@end

@implementation GPMWorldFrameContext
- (instancetype)init {
    if ((self = [super init])) {
        _identifier = atomic_fetch_add(&gNextContextID, 1);
        _passes = [NSMutableArray new];
    }
    return self;
}

- (void)beginRenderEncoder:(id<MTLRenderCommandEncoder>)encoder
               descriptor:(MTLRenderPassDescriptor *)descriptor {
    if (!encoder || !descriptor) return;
    GPMWorldPassRecord *pass = [GPMWorldPassRecord new];
    MTLRenderPassColorAttachmentDescriptorArray *colors = descriptor.colorAttachments;
    MTLRenderPassColorAttachmentDescriptor *color = colors[0];
    pass.color = color.texture;
    pass.colorStoreAction = color.storeAction;
    pass.colorIsBaseSubresource = color.level == 0 && color.slice == 0 && color.depthPlane == 0;
    MTLRenderPassColorAttachmentDescriptor *secondary = colors[1];
    pass.secondaryColor = secondary.texture;
    pass.secondaryStoreAction = secondary.storeAction;
    pass.secondaryIsBaseSubresource = secondary.level == 0 && secondary.slice == 0 && secondary.depthPlane == 0;
    MTLRenderPassColorAttachmentDescriptor *third = colors[2];
    pass.thirdColor = third.texture;
    pass.thirdStoreAction = third.storeAction;
    pass.thirdIsBaseSubresource = third.level == 0 && third.slice == 0 && third.depthPlane == 0;
    MTLRenderPassDepthAttachmentDescriptor *depth = descriptor.depthAttachment;
    pass.depth = depth.texture;
    pass.depthStoreAction = depth.storeAction;
    pass.depthLoadAction = depth.loadAction;
    pass.depthIsBaseSubresource = depth.level == 0 && depth.slice == 0 && depth.depthPlane == 0;
    MTLRenderPassStencilAttachmentDescriptor *stencil = descriptor.stencilAttachment;
    pass.stencil = stencil.texture;
    pass.stencilStoreAction = stencil.storeAction;
    pass.stencilLoadAction = stencil.loadAction;
    MTLRenderPassColorAttachmentDescriptor * const firstAttachments[] = {color, secondary, third};
    id<MTLTexture> __unsafe_unretained firstTextures[] = {pass.color, pass.secondaryColor, pass.thirdColor};
    // Keep every attachment and resolve for later alias and overwrite checks.
    id<MTLTexture> __unsafe_unretained attachments[18];
    NSUInteger attachmentCount = 0;
    for (NSUInteger index = 0; index < 8; index++) {
        MTLRenderPassColorAttachmentDescriptor *attachment = index < 3 ? firstAttachments[index] : colors[index];
        id<MTLTexture> texture = index < 3 ? firstTextures[index] : attachment.texture;
        id<MTLTexture> resolve = attachment.resolveTexture;
        if (texture) attachments[attachmentCount++] = texture;
        if (resolve) attachments[attachmentCount++] = resolve;
    }
    if (pass.depth) attachments[attachmentCount++] = pass.depth;
    id<MTLTexture> depthResolve = depth.resolveTexture;
    if (depthResolve) attachments[attachmentCount++] = depthResolve;
    pass.attachments = [[NSArray alloc] initWithObjects:attachments count:attachmentCount];
    @synchronized (self) {
        pass.number = _passes.count + 1;
        [_passes addObject:pass];
        _activeEncoder = (__bridge const void *)encoder;
    }
}

// Each observed command buffer has a single active regular render encoder.
- (GPMWorldPassRecord *)activePassForEncoder:(id<MTLRenderCommandEncoder>)encoder {
    return _activeEncoder && _activeEncoder == (__bridge const void *)encoder ? _passes.lastObject : nil;
}
- (void)endRenderEncoder:(id<MTLRenderCommandEncoder>)encoder {
    @synchronized (self) {
        GPMWorldPassRecord *pass = [self activePassForEncoder:encoder];
        if (!pass) return;
        pass.ended = YES;
        _activeEncoder = NULL;
    }
}

- (void)setColorStoreAction:(MTLStoreAction)action
                    atIndex:(NSUInteger)index
                    encoder:(id<MTLRenderCommandEncoder>)encoder {
    if (index > 2) return;
    @synchronized (self) {
        GPMWorldPassRecord *pass = [self activePassForEncoder:encoder];
        if (index == 0) pass.colorStoreAction = action;
        else if (index == 1) pass.secondaryStoreAction = action;
        else pass.thirdStoreAction = action;
    }
}

- (void)setDepthStoreAction:(MTLStoreAction)action encoder:(id<MTLRenderCommandEncoder>)encoder {
    @synchronized (self) {
        [self activePassForEncoder:encoder].depthStoreAction = action;
    }
}

- (void)setStencilStoreAction:(MTLStoreAction)action encoder:(id<MTLRenderCommandEncoder>)encoder {
    @synchronized (self) {
        [self activePassForEncoder:encoder].stencilStoreAction = action;
    }
}

- (GPMWorldPassRecord *)nearestAttachmentTo:(id<MTLTexture>)texture beforeIndex:(NSUInteger)index {
    for (NSUInteger i = index; i > 0; i--) {
        GPMWorldPassRecord *candidate = _passes[i - 1];
        for (id<MTLTexture> attachment in candidate.attachments) {
            if (attachment == texture || attachment.parentTexture == texture) return candidate;
        }
    }
    return nil;
}

- (BOOL)hasStoredColor:(id<MTLTexture>)color alongside:(id<MTLTexture>)secondary {
    if (!color || color == secondary) return NO;
    @synchronized (self) {
        GPMWorldPassRecord *pass = [self nearestAttachmentTo:color beforeIndex:_passes.count];
        if (!pass.ended || pass.color != color || !pass.colorIsBaseSubresource ||
            pass.colorStoreAction != MTLStoreActionStore) return NO;
        return !secondary || (pass.secondaryColor == secondary && pass.secondaryIsBaseSubresource &&
            pass.secondaryStoreAction == MTLStoreActionStore &&
            [self nearestAttachmentTo:secondary beforeIndex:_passes.count] == pass);
    }
}

- (BOOL)hasStoredDepthAtBoundary:(id<MTLTexture>)depth reason:(NSString **)reason {
    @synchronized (self) {
        GPMWorldPassRecord *pass = [self nearestAttachmentTo:depth beforeIndex:_passes.count];
        BOOL stored = pass.ended && pass.depth == depth && pass.depthIsBaseSubresource &&
                      pass.depthStoreAction == MTLStoreActionStore;
        if (!stored && reason)
            *reason = [NSString stringWithFormat:@"priorPass=%lu depth=%p store=%lu base=%d ended=%d",
                       pass.number, pass.depth, pass.depthStoreAction, pass.depthIsBaseSubresource, pass.ended];
        return stored;
    }
}

- (BOOL)hasStoredNormals:(id<MTLTexture>)normals albedo:(id<MTLTexture>)albedo specular:(id<MTLTexture>)specular {
    if (!normals || !albedo || !specular || normals == albedo || normals == specular || albedo == specular) return NO;
    @synchronized (self) {
        GPMWorldPassRecord *pass = [self nearestAttachmentTo:normals beforeIndex:_passes.count];
        if (!pass.ended || pass.color != normals || !pass.colorIsBaseSubresource ||
            !pass.secondaryIsBaseSubresource || !pass.thirdIsBaseSubresource ||
            pass.colorStoreAction != MTLStoreActionStore || pass.secondaryStoreAction != MTLStoreActionStore ||
            pass.thirdStoreAction != MTLStoreActionStore) return NO;
        const BOOL pairMatches = (pass.secondaryColor == albedo && pass.thirdColor == specular) ||
            (pass.secondaryColor == specular && pass.thirdColor == albedo);
        return pairMatches && [self nearestAttachmentTo:albedo beforeIndex:_passes.count] == pass &&
            [self nearestAttachmentTo:specular beforeIndex:_passes.count] == pass;
    }
}

@end

GPMWorldFrameContext *MFXExistingContextForCommandBuffer(id<MTLCommandBuffer> commandBuffer) {
    return commandBuffer ? objc_getAssociatedObject(commandBuffer, &kCommandContextKey) : nil;
}

GPMWorldFrameContext *MFXContextForCommandBuffer(id<MTLCommandBuffer> commandBuffer) {
    if (!commandBuffer) return nil;
    @synchronized (commandBuffer) {
        GPMWorldFrameContext *context = MFXExistingContextForCommandBuffer(commandBuffer);
        if (!context) {
            context = [GPMWorldFrameContext new];
            context.commandBuffer = commandBuffer;
            objc_setAssociatedObject(commandBuffer, &kCommandContextKey, context, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return context;
    }
}

GPMWorldFrameContext *MFXContextForEncoder(id<MTLRenderCommandEncoder> encoder) {
    return encoder ? objc_getAssociatedObject(encoder, &kEncoderContextKey) : nil;
}

void MFXAttachEncoder(id<MTLRenderCommandEncoder> encoder, GPMWorldFrameContext *context) {
    if (encoder)
        objc_setAssociatedObject(encoder, &kEncoderContextKey, context, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
