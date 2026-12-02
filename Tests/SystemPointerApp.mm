#import <GameController/GameController.h>
#import <UIKit/UIKit.h>
#include <cmath>
#include <initializer_list>

namespace {
void Record(NSString *message) {
    static NSFileHandle *file;
    if (!file) {
        NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory
                                                            inDomains:NSUserDomainMask].firstObject;
        NSURL *url = [caches URLByAppendingPathComponent:@"GPMSystemPointer.log"];
        if (![NSData.data writeToURL:url atomically:YES]) return;
        file = [NSFileHandle fileHandleForWritingAtPath:url.path];
    }
    [file writeData:[[message stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding]];
}

enum class Phase { Lock, Default, Offset, Done };
}

@interface GPMSystemPointerViewController : UIViewController <UIPointerInteractionDelegate>
@property(nonatomic) Phase phase;
@property(nonatomic) BOOL started;
@property(nonatomic) NSUInteger motions;
@property(nonatomic) NSUInteger samples;
@property(nonatomic) NSUInteger styles;
@property(nonatomic, strong) UILabel *heading;
@property(nonatomic, strong) UIPointerInteraction *interaction;
@end

@implementation GPMSystemPointerViewController
- (BOOL)prefersPointerLocked { return self.phase == Phase::Lock; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.heading = [UILabel new];
    self.heading.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle2];
    self.heading.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.heading];
    UILabel *target = [UILabel new];
    target.text = @"＋";
    target.textColor = UIColor.systemBlueColor;
    target.font = [UIFont boldSystemFontOfSize:28];
    target.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:target];
    [NSLayoutConstraint activateConstraints:@[
        [self.heading.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [self.heading.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:28],
        [target.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [target.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
    ]];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(sampleLock)
                                               name:UIPointerLockStateDidChangeNotification object:nil];
    for (GCMouse *mouse in GCMouse.mice) [self observeMouse:mouse];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(mouseConnected:)
                                               name:GCMouseDidConnectNotification object:nil];
}

- (void)mouseConnected:(NSNotification *)note { [self observeMouse:note.object]; }

- (void)observeMouse:(GCMouse *)mouse {
    __weak GPMSystemPointerViewController *probe = self;
    mouse.handlerQueue = dispatch_get_main_queue();
    mouse.mouseInput.mouseMovedHandler = ^(GCMouseInput *, float x, float y) {
        GPMSystemPointerViewController *active = probe;
        if (active && active.motions < 3 && (x || y)) {
            active.motions++;
            Record([NSString stringWithFormat:@"phase=%d motion=%.1f,%.1f", (int)active.phase, x, y]);
            [active sampleLock];
        }
    };
}

- (void)sampleLock {
    UIWindow *window = self.viewIfLoaded.window;
    if (!window) return;
    UIWindowScene *scene = window.windowScene;
    const CGSize size = window.bounds.size;
    const CGSize screen = scene.screen.bounds.size;
    Record([NSString stringWithFormat:@"phase=%d requested=%d locked=%d key=%d scene=%ld bounds=%.0fx%.0f screen=%.0fx%.0f mice=%lu",
            (int)self.phase, self.prefersPointerLocked, scene.pointerLockState.locked, window.isKeyWindow,
            (long)scene.activationState, size.width, size.height, screen.width, screen.height, (unsigned long)GCMouse.mice.count]);
}

- (void)beginPhase:(Phase)next {
    if (self.interaction) {
        [self.view removeInteraction:self.interaction];
        self.interaction = nil;
    }
    self.phase = next;
    self.motions = self.samples = self.styles = 0;
    switch (next) {
        case Phase::Lock: self.heading.text = @"1 / 3  系统锁定：左右移动鼠标"; break;
        case Phase::Default: self.heading.text = @"2 / 3  系统原样：左右移动鼠标"; break;
        case Phase::Offset: self.heading.text = @"3 / 3  居中样式：左右移动鼠标"; break;
        case Phase::Done: self.heading.text = @"对照完成，正在恢复原神测试版"; break;
    }
    if (next == Phase::Default || next == Phase::Offset) {
        self.interaction = [[UIPointerInteraction alloc] initWithDelegate:self];
        [self.view addInteraction:self.interaction];
    }
    [self setNeedsUpdateOfPrefersPointerLocked];
    [self sampleLock];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (self.started) return;
    self.started = YES;
    [self beginPhase:Phase::Lock];
    __weak GPMSystemPointerViewController *probe = self;
    for (int seconds : {2, 8, 16}) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, seconds * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            [probe sampleLock];
        });
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 28 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [probe beginPhase:Phase::Default];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 48 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [probe beginPhase:Phase::Offset];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 76 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [probe beginPhase:Phase::Done];
    });
}

- (UIPointerRegion *)pointerInteraction:(UIPointerInteraction *)interaction
                      regionForRequest:(UIPointerRegionRequest *)request defaultRegion:(UIPointerRegion *)region {
    const CGPoint position = request.location;
    if (self.samples++ < 10)
        Record([NSString stringWithFormat:@"phase=%d location=%.1f,%.1f", (int)self.phase, position.x, position.y]);
    if (self.phase != Phase::Offset) return region;
    constexpr CGFloat tile = 2;
    CGRect rect = CGRectMake(std::floor(position.x / tile) * tile, std::floor(position.y / tile) * tile, tile, tile);
    CGPoint midpoint = CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect));
    return [UIPointerRegion regionWithRect:CGRectIntersection(self.view.bounds, rect)
                                identifier:[NSValue valueWithCGPoint:midpoint]];
}

- (UIPointerStyle *)pointerInteraction:(UIPointerInteraction *)interaction styleForRegion:(UIPointerRegion *)region {
    if (self.phase != Phase::Offset) return UIPointerStyle.systemPointerStyle;
    NSValue *identifier = (NSValue *)region.identifier;
    if (![identifier isKindOfClass:NSValue.class]) return UIPointerStyle.systemPointerStyle;
    CGPoint position = identifier.CGPointValue;
    CGRect bounds = self.view.bounds;
    CGPoint offset = CGPointMake(CGRectGetMidX(bounds) - position.x, CGRectGetMidY(bounds) - position.y);
    if (self.styles++ < 10)
        Record([NSString stringWithFormat:@"phase=2 style offset=%.1f,%.1f", offset.x, offset.y]);
    UIPointerShape *shape = [UIPointerShape shapeWithRoundedRect:CGRectMake(offset.x, offset.y, 20, 20) cornerRadius:10];
    return [UIPointerStyle styleWithShape:shape constrainedAxes:(UIAxis)0];
}
@end

@interface GPMSystemPointerScene : UIResponder <UIWindowSceneDelegate>
@property(nonatomic, strong) UIWindow *window;
@end

@implementation GPMSystemPointerScene
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.window.rootViewController = [GPMSystemPointerViewController new];
    [self.window makeKeyAndVisible];
}
@end

@interface GPMSystemPointerApp : UIResponder <UIApplicationDelegate>
@end

@implementation GPMSystemPointerApp
- (UISceneConfiguration *)application:(UIApplication *)application
       configurationForConnectingSceneSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    UISceneConfiguration *configuration = [[UISceneConfiguration alloc] initWithName:@"PointerAudit" sessionRole:session.role];
    configuration.delegateClass = GPMSystemPointerScene.class;
    return configuration;
}
@end

int main(int argc, char **argv) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(GPMSystemPointerApp.class));
    }
}
