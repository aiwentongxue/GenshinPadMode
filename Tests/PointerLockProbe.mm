#import "../Sources/Game.hpp"
#import <GameController/GameController.h>

namespace {
UIWindow *probeWindow;
__weak UIWindow *gameWindow;
}

@interface GPMPointerLockProbeController : UIViewController <UIPointerInteractionDelegate>
@property(nonatomic) BOOL testCenter;
@property(nonatomic) BOOL readPreference;
@property(nonatomic) BOOL dismissing;
@property(nonatomic) BOOL sawStyle;
@property(nonatomic) CGPoint lastPoint;
@property(nonatomic) NSUInteger sampledMoves;
@end

@implementation GPMPointerLockProbeController
- (BOOL)prefersPointerLocked {
    if (!self.readPreference) {
        self.readPreference = YES;
        PadMode::Log(@"qa UIKit probe read preference=%d", !self.testCenter);
    }
    return !self.testCenter;
}

- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures {
    return UIRectEdgeAll;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.view.accessibilityIdentifier = @"GPM.PointerProbe";
    UIButton *done = [UIButton buttonWithType:UIButtonTypeSystem];
    [done setTitle:@"返回游戏" forState:UIControlStateNormal];
    [done addTarget:self action:@selector(finishProbe) forControlEvents:UIControlEventTouchUpInside];
    done.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:done];
    UILabel *instructions = [UILabel new];
    instructions.text = self.testCenter ? @"把红圈移到左侧空白处，单击一次后保持不动" : @"向左右移动鼠标，观察红圈";
    instructions.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:instructions];
    [NSLayoutConstraint activateConstraints:@[
        [done.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [done.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-32],
        [instructions.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [instructions.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:32],
    ]];
    if (!self.testCenter) return;

    UILabel *center = [UILabel new];
    center.text = @"＋";
    center.textColor = UIColor.systemBlueColor;
    center.font = [UIFont boldSystemFontOfSize:22];
    center.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:center];
    [NSLayoutConstraint activateConstraints:@[
        [center.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [center.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
    ]];
    [self.view addInteraction:[[UIPointerInteraction alloc] initWithDelegate:self]];
    UITapGestureRecognizer *click = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(testClick:)];
    click.cancelsTouchesInView = NO;
    [self.view addGestureRecognizer:click];
}

- (UIPointerRegion *)pointerInteraction:(UIPointerInteraction *)interaction
                      regionForRequest:(UIPointerRegionRequest *)request defaultRegion:(UIPointerRegion *)region {
    const CGPoint point = request.location;
    if (self.sampledMoves == 0 || !CGPointEqualToPoint(self.lastPoint, point)) {
        self.lastPoint = point;
        if (++self.sampledMoves <= 6)
            PadMode::Log(@"qa UIKit center sample=%.1f,%.1f", point.x, point.y);
    }
    return region;
}

- (UIPointerStyle *)pointerInteraction:(UIPointerInteraction *)interaction styleForRegion:(UIPointerRegion *)region {
    if (!self.sawStyle) {
        self.sawStyle = YES;
        PadMode::Log(@"qa UIKit probe requested two-axis constraint");
    }
    UIPointerShape *shape = [UIPointerShape shapeWithRoundedRect:CGRectMake(0, 0, 18, 18) cornerRadius:9];
    return [UIPointerStyle styleWithShape:shape constrainedAxes:UIAxisHorizontal | UIAxisVertical];
}

- (void)testClick:(UITapGestureRecognizer *)click {
    const CGPoint point = [click locationInView:self.view];
    self.sampledMoves = 6;
    __weak GPMPointerLockProbeController *probe = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 350 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        GPMPointerLockProbeController *active = probe;
        if (!active.view.window) return;
        const CGPoint observed = active.lastPoint;
        const CGRect bounds = active.view.bounds;
        PadMode::Log(@"qa UIKit center click=%.1f,%.1f after=%.1f,%.1f center=%.1f,%.1f",
            point.x, point.y, observed.x, observed.y, CGRectGetMidX(bounds), CGRectGetMidY(bounds));
    });
}

- (void)sampleLock {
    UIWindow *window = self.viewIfLoaded.window;
    UIWindowScene *scene = window.windowScene;
    if (!window) return;
    PadMode::Log(@"qa UIKit probe locked=%d key=%d scene=%ld mice=%lu", scene.pointerLockState.locked,
                 window.isKeyWindow, (long)scene.activationState, (unsigned long)GCMouse.mice.count);
}

- (void)finishProbe {
    if (self.dismissing || self != probeWindow.rootViewController) return;
    self.dismissing = YES;
    [self sampleLock];
    UIWindow *finished = probeWindow;
    UIWindow *original = gameWindow;
    const BOOL wasKey = finished.isKeyWindow;
    finished.hidden = YES;
    probeWindow = nil;
    gameWindow = nil;
    if (wasKey && original.windowScene == finished.windowScene) [original makeKeyWindow];
    PadMode::Log(@"qa UIKit pointer probe finished");
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self setNeedsUpdateOfPrefersPointerLocked];
    [self sampleLock];
    __weak GPMPointerLockProbeController *probe = self;
    for (int seconds : {1, 4, 10}) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, seconds * NSEC_PER_SEC),
                       dispatch_get_main_queue(), ^{ [probe sampleLock]; });
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 35 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [probe finishProbe];
    });
}
@end

namespace PadMode {
UIWindow *GameWindowDuringPointerProbe() {
    return probeWindow ? gameWindow : nil;
}

void ShowPointerLockProbe(bool testCenter) {
    if (probeWindow) return;
    UIWindow *original = GameWindow();
    UIWindowScene *scene = original.windowScene;
    if (!original.isKeyWindow || !scene || original.rootViewController.presentedViewController) {
        Log(@"qa UIKit pointer probe skipped without an unobscured game window");
        return;
    }
    auto *probe = [GPMPointerLockProbeController new];
    probe.testCenter = testCenter;
    gameWindow = original;
    probeWindow = [[UIWindow alloc] initWithWindowScene:scene];
    probeWindow.frame = scene.coordinateSpace.bounds;
    probeWindow.rootViewController = probe;
    Log(@"qa UIKit pointer probe started mode=%s", testCenter ? "center" : "lock");
    [probeWindow makeKeyAndVisible];
}
}
