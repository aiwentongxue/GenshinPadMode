#import "Game.hpp"
#import "InputState.hpp"
#include <algorithm>
#include <cmath>

extern "C" {
__attribute__((visibility("hidden"))) void *gpmCursorTextureContinuation;
void GPMOriginalCursorTexture(void *, const float *, int, float);
}

namespace {
UIImage *cursorImage;
CGPoint cursorHotspot;
}

@interface GPMCursorHoverView : UIView
@end

@implementation GPMCursorHoverView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (event && event.type != UIEventTypeHover) return nil;
    return [super hitTest:point withEvent:event];
}
@end

@interface GPMDesktopPointer : NSObject <UIPointerInteractionDelegate>
@property(nonatomic, strong) UIPointerInteraction *systemPointer;
@property(nonatomic, strong) GPMCursorHoverView *hoverSurface;
@property(nonatomic, strong) UIImageView *cursor;
@property(nonatomic, weak) UIView *host;
@property(nonatomic) PadMode::PointerUse pointerUse;
@property(nonatomic) BOOL pointerLocked;
- (void)drawInView:(UIView *)view use:(PadMode::PointerUse)use position:(CGPoint)position known:(BOOL)known;
@end

static GPMDesktopPointer *desktopPointer;

@implementation GPMDesktopPointer
- (void)drawInView:(UIView *)view use:(PadMode::PointerUse)use position:(CGPoint)position known:(BOOL)known {
    if (self.host != view) {
        [self.cursor removeFromSuperview];
        [self.hoverSurface removeFromSuperview];
        self.host = view;
    }
    UIWindow *window = view.window;
    const BOOL locked = window.windowScene.pointerLockState.locked;
    // Prepare the hidden style before a menu releases scene capture.
    const bool usesAbsolutePosition = PadMode::UsesSystemPointerPosition(use);
    const bool hasStyle = window && use != PadMode::PointerUse::System &&
        (usesAbsolutePosition || !locked);
    const bool pointerChanged = self.pointerUse != use || self.pointerLocked != locked;
    self.pointerUse = use;
    self.pointerLocked = locked;
    if (!hasStyle) {
        [self.hoverSurface removeFromSuperview];
    } else {
        if (!self.hoverSurface) {
            self.hoverSurface = [[GPMCursorHoverView alloc] initWithFrame:view.bounds];
            self.hoverSurface.accessibilityElementsHidden = YES;
            self.hoverSurface.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            self.systemPointer = [[UIPointerInteraction alloc] initWithDelegate:self];
            [self.hoverSurface addInteraction:self.systemPointer];
        }
        const bool needsAttachment = self.hoverSurface.superview != view;
        if (needsAttachment) {
            self.hoverSurface.frame = view.bounds;
            [view addSubview:self.hoverSurface];
        }
        if (needsAttachment || pointerChanged) [self.systemPointer invalidate];
    }
    if (!known || !PadMode::ShowsGamePointer(use) || !view) {
        self.cursor.hidden = YES;
        return;
    }
    if (!self.cursor) {
        self.cursor = [UIImageView new];
        self.cursor.userInteractionEnabled = NO;
        self.cursor.accessibilityElementsHidden = YES;
    }
    if (self.cursor.superview != view) [view addSubview:self.cursor];
    static UIImage *fallbackImage = [UIImage systemImageNamed:@"cursorarrow"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightMedium]];
    UIImage *image = cursorImage ?: fallbackImage;
    bool showChanged = self.cursor.hidden || self.cursor.image != image;
    self.cursor.image = image;
    self.cursor.tintColor = UIColor.whiteColor;
    const CGSize size = image.size;
    const CGFloat scale = std::min<CGFloat>(1, 30 / std::max<CGFloat>(1, std::max(size.width, size.height)));
    CGRect frame = CGRectMake(position.x - cursorHotspot.x * scale, position.y - cursorHotspot.y * scale,
                              size.width * scale, size.height * scale);
    if (!CGRectEqualToRect(self.cursor.frame, frame)) self.cursor.frame = frame;
    if (showChanged) [view bringSubviewToFront:self.cursor];
    self.cursor.hidden = NO;
}

- (UIPointerRegion *)pointerInteraction:(UIPointerInteraction *)interaction
                      regionForRequest:(UIPointerRegionRequest *)request defaultRegion:(UIPointerRegion *)region {
    if (!interaction.view.window || !CGRectContainsPoint(interaction.view.bounds, request.location)) return nil;
    PadMode::TrackSystemPointer(interaction.view, request.location, false);
    return region;
}

- (UIPointerStyle *)pointerInteraction:(UIPointerInteraction *)interaction styleForRegion:(UIPointerRegion *)region {
    if (!interaction.view.window) return nil;
#if defined(GPM_DEVICE_TESTS)
    static unsigned logged = 0;
    constexpr const char *modeNames[] = {"system", "camera", "menu", "option", "shortcut", "native-menu"};
    const unsigned mode = static_cast<unsigned>(self.pointerUse);
    const unsigned mask = 1u << mode;
    if (!(logged & mask)) {
        logged |= mask;
        PadMode::Log(@"system pointer style=hidden use=%s surface=%@",
                     modeNames[mode], NSStringFromClass(interaction.view.class));
    }
#endif
    return [UIPointerStyle hiddenPointerStyle];
}
@end

namespace PadMode {
namespace {
constexpr uintptr_t cursorTextureAddress = 0x10FE542DC;
constexpr size_t cursorTextureSlot = 8;

void SetCursorTexture(void *texture, const float *hotspot, int mode, float unused) {
    // Keep Unity's native call and use its own texture for the iPad cursor.
    GPMOriginalCursorTexture(texture, hotspot, mode, unused);
    if (!NSThread.isMainThread || !texture || !HasType(texture, "Texture2D")) return;
    const CGPoint point = hotspot && std::isfinite(hotspot[0]) && std::isfinite(hotspot[1]) ?
        CGPointMake(hotspot[0], hotspot[1]) : CGPointZero;
    static void *previousTexture;
    if (texture == previousTexture) {
        if (cursorImage) cursorHotspot = point;
        return;
    }
    previousTexture = texture;
    void *conversion = FindClass("UnityEngine.ImageConversionModule.dll", "UnityEngine", "ImageConversion");
    void *encode = FindMethod(conversion, "EncodeToPNG", 1);
    void *args[] = {texture};
    auto *png = static_cast<const char *>(Call(encode, nullptr, args));
    if (!png) return;
    const uint64_t length = *reinterpret_cast<const uint64_t *>(png + 24);
    if (length < 8 || length > 512 * 1024) return;
    UIImage *image = [UIImage imageWithData:[NSData dataWithBytes:png + 32 length:length]];
    if (!image || image.size.width <= 0 || image.size.height <= 0 ||
        image.size.width > 256 || image.size.height > 256) return;
    cursorImage = image;
    cursorHotspot = point;
    Log(@"game pointer texture %.0fx%.0f hotspot=%.1f,%.1f", image.size.width, image.size.height, point.x, point.y);
}
}

void InitializeDesktopPointer() {
    gpmCursorTextureContinuation = GameAddress<void *>(cursorTextureAddress + 16);
    GameAddress<void **>(InputSlots)[cursorTextureSlot] = reinterpret_cast<void *>(SetCursorTexture);
}

void UpdateDesktopPointer(UIView *view, PointerUse use, CGPoint position, bool positionKnown) {
    if (!desktopPointer) desktopPointer = [GPMDesktopPointer new];
    [desktopPointer drawInView:view use:use position:position known:positionKnown];
}

}
