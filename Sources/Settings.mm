#import "Game.hpp"
#include <algorithm>
#include <cmath>

namespace {
constexpr CGFloat buttonSize = 44;
constexpr CGFloat buttonMargin = 14;
NSString *const positionKey = @"GPM.SettingsPosition";
NSString *SettingsTitle(UIView *view) {
    return view.traitCollection.userInterfaceIdiom == UIUserInterfaceIdiomPhone ?
        @"图像设置" : @"iPad 图像设置";
}
}

@interface GPMSettings : NSObject
@property(nonatomic, strong) UIButton *button;
@property(nonatomic) CGPoint position;
- (void)attach;
- (void)open;
@end

@implementation GPMSettings

- (instancetype)init {
    self = [super init];
    if (self) {
        _position = CGPointMake(1, 1);
        NSArray *saved = [NSUserDefaults.standardUserDefaults arrayForKey:positionKey];
        if (saved.count == 2 && [saved[0] isKindOfClass:NSNumber.class] &&
            [saved[1] isKindOfClass:NSNumber.class]) {
            double x = [saved[0] doubleValue], y = [saved[1] doubleValue];
            if (std::isfinite(x) && std::isfinite(y)) _position = CGPointMake(std::clamp(x, 0.0, 1.0), std::clamp(y, 0.0, 1.0));
        }
    }
    return self;
}

- (CGRect)movementBounds:(UIView *)view {
    CGRect safe = UIEdgeInsetsInsetRect(view.bounds, view.safeAreaInsets);
    const bool phone = view.traitCollection.userInterfaceIdiom == UIUserInterfaceIdiomPhone;
    const CGFloat padding = buttonSize / 2 + (phone ? 8 : buttonMargin);
    return CGRectInset(safe, std::min(padding, CGRectGetWidth(safe) / 2),
                            std::min(padding, CGRectGetHeight(safe) / 2));
}

- (void)placeButton {
    if (!self.button.superview) return;
    CGRect limit = [self movementBounds:self.button.superview];
    CGPoint center = CGPointMake(CGRectGetMinX(limit) + CGRectGetWidth(limit) * self.position.x,
                                 CGRectGetMinY(limit) + CGRectGetHeight(limit) * self.position.y);
    self.button.center = center;
}

- (void)drag:(UIPanGestureRecognizer *)gesture {
    UIView *view = self.button.superview;
    if (!view) return;
    if (gesture.state == UIGestureRecognizerStateBegan || gesture.state == UIGestureRecognizerStateChanged ||
        gesture.state == UIGestureRecognizerStateEnded) {
        CGRect limit = [self movementBounds:view];
        CGPoint delta = [gesture translationInView:view];
        CGPoint center = self.button.center;
        CGFloat width = CGRectGetWidth(limit), height = CGRectGetHeight(limit);
        self.position = CGPointMake(width > 0 ? std::clamp((center.x + delta.x - CGRectGetMinX(limit)) / width, 0.0, 1.0) : self.position.x,
                                    height > 0 ? std::clamp((center.y + delta.y - CGRectGetMinY(limit)) / height, 0.0, 1.0) : self.position.y);
        [self placeButton];
        [gesture setTranslation:CGPointZero inView:view];
    }
    if (gesture.state == UIGestureRecognizerStateEnded || gesture.state == UIGestureRecognizerStateCancelled) {
        [NSUserDefaults.standardUserDefaults setObject:@[@(self.position.x), @(self.position.y)] forKey:positionKey];
        PadMode::Log(@"settings gear position=%.3f,%.3f", self.position.x, self.position.y);
    }
}

- (void)attach {
    UIView *view = PadMode::GameWindow().rootViewController.view;
    if (!view) return;
    if (self.button.superview == view) {
        [self placeButton];
        return;
    }
    [self.button removeFromSuperview];
    UIButtonConfiguration *configuration = [UIButtonConfiguration filledButtonConfiguration];
    configuration.image = [UIImage systemImageNamed:@"gearshape"];
    configuration.baseBackgroundColor = [UIColor colorWithWhite:0.12 alpha:0.72];
    configuration.baseForegroundColor = UIColor.whiteColor;
    configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    self.button = [UIButton buttonWithConfiguration:configuration primaryAction:nil];
    [self.button addTarget:self action:@selector(open) forControlEvents:UIControlEventTouchUpInside];
    self.button.accessibilityLabel = SettingsTitle(view);
    self.button.accessibilityHint = @"轻点打开，拖动可移动按钮";
    self.button.accessibilityIdentifier = @"GPM.Settings";
    self.button.frame = CGRectMake(0, 0, buttonSize, buttonSize);
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)];
    pan.allowedTouchTypes = @[@(UITouchTypeDirect), @(UITouchTypePencil), @(UITouchTypeIndirectPointer)];
    [self.button addGestureRecognizer:pan];
    [view addSubview:self.button];
    [self placeButton];
}

- (void)configureSource:(UIAlertController *)panel {
    panel.view.accessibilityIdentifier = @"GPM.Panel";
    panel.popoverPresentationController.sourceView = self.button;
    panel.popoverPresentationController.sourceRect = self.button.bounds;
}

- (void)chooseScale {
    UIViewController *root = PadMode::GameWindow().rootViewController;
    if (!root || root.presentedViewController) return;
    UIAlertController *panel = [UIAlertController alertControllerWithTitle:@"渲染精度"
        message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    for (int percentage : PadMode::RenderScalePercentages) {
        NSString *title = percentage ? [NSString stringWithFormat:@"%.1f", percentage / 100.0] : @"游戏默认";
        NSString *name = percentage == PadMode::RenderScale() ? [title stringByAppendingString:@" ✓"] : title;
        [panel addAction:[UIAlertAction actionWithTitle:name style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) { PadMode::SetRenderScale(percentage); }]];
    }
    [panel addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self configureSource:panel];
    [root presentViewController:panel animated:YES completion:nil];
}

- (void)chooseFrameRate {
    UIViewController *root = PadMode::GameWindow().rootViewController;
    if (!root || root.presentedViewController) return;
    UIAlertController *panel = [UIAlertController alertControllerWithTitle:@"帧率"
        message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    for (int target : {0, 60, 120}) {
        if (target == 120 && !PadMode::CanRequest120()) continue;
        NSString *title = target ? [NSString stringWithFormat:@"%d 帧", target] : @"游戏默认";
        if (target == PadMode::FrameRate()) title = [title stringByAppendingString:@" ✓"];
        [panel addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) { PadMode::SetFrameRate(target); }]];
    }
    [panel addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self configureSource:panel];
    [root presentViewController:panel animated:YES completion:nil];
}

- (void)open {
    UIViewController *root = PadMode::GameWindow().rootViewController;
    if (!root || root.presentedViewController) return;
    UIAlertController *panel = [UIAlertController alertControllerWithTitle:SettingsTitle(self.button.superview)
        message:PadMode::Diagnostics() preferredStyle:UIAlertControllerStyleActionSheet];
    UIAlertAction *scale = [UIAlertAction actionWithTitle:@"渲染精度…" style:UIAlertActionStyleDefault
        handler:^(__unused UIAlertAction *action) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC),
                dispatch_get_main_queue(), ^{ [self chooseScale]; });
        }];
    scale.enabled = PadMode::GraphicsReady();
    [panel addAction:scale];
    [panel addAction:[UIAlertAction actionWithTitle:@"帧率…" style:UIAlertActionStyleDefault
        handler:^(__unused UIAlertAction *action) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 350 * NSEC_PER_MSEC),
                dispatch_get_main_queue(), ^{ [self chooseFrameRate]; });
        }]];
    if (PadMode::SpatialAvailable()) {
        NSString *title = PadMode::Spatial() ? @"关闭 MetalFX Spatial" : @"开启 MetalFX Spatial";
        [panel addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) { PadMode::SetSpatial(!PadMode::Spatial()); }]];
    }
    NSString *uidTitle = PadMode::UIDHidden() ? @"显示 UID" : @"隐藏 UID";
    [panel addAction:[UIAlertAction actionWithTitle:uidTitle style:UIAlertActionStyleDefault
        handler:^(__unused UIAlertAction *action) { PadMode::SetUIDHidden(!PadMode::UIDHidden()); }]];
    [panel addAction:[UIAlertAction actionWithTitle:@"完成" style:UIAlertActionStyleCancel handler:nil]];
    [self configureSource:panel];
    [root presentViewController:panel animated:YES completion:nil];
}

@end

namespace PadMode {
static GPMSettings *settings;

bool HandleSettingsPointer(CGPoint point, bool pressed) {
    UIButton *button = settings.button;
    if (!button.superview || button.hidden || !CGRectContainsPoint(button.frame, point)) return false;
    if (!pressed) [settings open];
    return true;
}

void StartSettings() {
    settings = [GPMSettings new];
    [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *) {
        if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) [settings attach];
    }];
}
}
