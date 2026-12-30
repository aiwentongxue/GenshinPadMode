#import "Game.hpp"
#import "ControllerGlyphs.hpp"
#import "Options.hpp"
#import "FrameGeneration.hpp"
#include <algorithm>
#include <cmath>

using namespace PadMode;

namespace {
enum : NSInteger { Render=-1,UID=-2,SpatialRow=-3,ResetRow=-4,Actions=-5,ControllerStyle=-6 };
NSArray<NSString *> *Labels() {
    return @[@"场景细节增强",@"全局光照",@"体积雾（实验性）",@"反射",@"次表面散射",@"各向异性采样",
        @"广角视野",@"镜头距离",@"关闭雾气效果",@"关闭角色虚化",@"远程合成",@"远程派遣",
        @"派蒙跟随",@"跳过队伍加载进度条",@"允许在秘境内跳转地图",@"跳过传送动画和后摇"];
}
NSString *TextFor(NSInteger key,int value) {
    if (key==ControllerStyle) return @[@"自动",@"白色",@"黑底彩色"][value];
    if (!value) return @"游戏默认";
    if (key==Render) return [NSString stringWithFormat:@"%.1f",value/100.];
    if (key==int(Option::SceneDetail)) return @[@"游戏默认",@"中",@"高",@"极高"][value];
    if (key==int(Option::Reflection)) return @[@"游戏默认",@"自动（室内）",@"始终开启"][value];
    if (key==int(Option::Anisotropy)) return [NSString stringWithFormat:@"%d×",value];
    if (key==int(Option::WideAngle)) return [NSString stringWithFormat:@"%d°",value];
    if (key==int(Option::Distance)) return [NSString stringWithFormat:@"%.1f 米",value/10.];
    return @"已开启";
}
NSArray<NSNumber *> *Choices(NSInteger key) {
    if (key==ControllerStyle) return @[@0,@1,@2];
    if (key==Render) {
        auto result=[NSMutableArray array];
        for (int scale:RenderScalePercentages) [result addObject:@(scale)];
        return result;
    }
    if (key==int(Option::SceneDetail)) return @[@0,@1,@2,@3];
    if (key==int(Option::Reflection)) return @[@0,@1,@2];
    if (key==int(Option::Anisotropy)) return @[@0,@2,@4,@8,@16];
    return nil;
}
void Toast(NSString *message) {
    UIView *view=GameWindow().rootViewController.view;
    if (!view || !message.length) return;
    static __weak UILabel *last;
    [last removeFromSuperview];
    UILabel *label=[UILabel new];
    label.accessibilityIdentifier=@"GPM.Notice";
    label.userInteractionEnabled=NO;
    label.backgroundColor=[UIColor colorWithWhite:.08 alpha:.88];
    label.textColor=UIColor.whiteColor;
    label.font=[UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    label.textAlignment=NSTextAlignmentCenter;
    label.text=message;
    label.numberOfLines=2;
    CGSize size=[label sizeThatFits:CGSizeMake(MAX(120.,view.bounds.size.width-128),88)];
    label.frame=CGRectMake((view.bounds.size.width-size.width-40)/2,view.safeAreaInsets.top+16,size.width+40,size.height+18);
    label.layer.cornerRadius=13;
    label.clipsToBounds=YES;
    [view addSubview:label];
    last=label;
    [UIView animateWithDuration:.24 delay:1.45 options:UIViewAnimationOptionCurveEaseIn
        animations:^{label.alpha=0;} completion:^(BOOL){ [label removeFromSuperview]; }];
}
}

void PadMode::ShowActionResult(QuickAction action,bool success) {
    if (action==QuickAction::Dialogue) {
        Toast(success ? (DialogueActive()?@"自动交互已开启":@"自动交互已停止") : @"请在大世界或对话中开启");
    } else if (!success) {
        if (action==QuickAction::Expedition && !Value(Option::RemoteExpedition))
            Toast(@"请先在「游玩优化」开启远程派遣");
        else if (action==QuickAction::Craft && !Value(Option::RemoteCraft))
            Toast(@"请先在「游玩优化」开启远程合成");
        else Toast(@"请回到大世界后再试");
    }
}

@interface GPMMobilePanel : UITableViewController
@property(nonatomic,copy) NSArray<NSArray<NSNumber *> *> *rows;
@property(nonatomic,copy) NSArray<NSString *> *headings;
@property(nonatomic,copy) NSArray<NSString *> *footers;
@end

@implementation GPMMobilePanel
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title=@"Paimonia";
    self.view.accessibilityIdentifier=@"GPM.Panel";
    self.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
        target:self action:@selector(closePanel)];
    self.tableView.rowHeight=UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight=52;
    self.tableView.cellLayoutMarginsFollowReadableWidth=YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(frameStatusChanged:)
        name:FrameStatusChanged object:nil];
    [self reload];
}
- (void)frameStatusChanged:(NSNotification *)note {
    if (!self.viewIfLoaded.window) return;
    NSUInteger index=[self.headings indexOfObject:@"画面"];
    if (index==NSNotFound || index>=self.footers.count) return;
    NSMutableArray *updated=[self.footers mutableCopy];
    updated[index]=[NSString stringWithFormat:@"%@\n%@",Diagnostics(),FrameMenuStatus() ?: @""];
    self.footers=updated;
    [UIView performWithoutAnimation:^{
        [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:index] withRowAnimation:UITableViewRowAnimationNone];
    }];
}
- (void)closePanel { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)reload {
    NSMutableArray *rows=[NSMutableArray array], *headers=[NSMutableArray array], *footers=[NSMutableArray array];
    auto section=^(NSString *header, NSArray *items, NSString *footer) {
        if (!items.count) return;
        [headers addObject:header];
        [rows addObject:items];
        [footers addObject:footer ?: @""];
    };
    section(@"快捷操作",@[@(Actions)],nil);
    if (HasDualSense()) section(@"手柄",@[@(ControllerStyle)],@"自动模式在无法判断连接方式时使用白色键标。");
    NSMutableArray *base=[NSMutableArray arrayWithObjects:@(Render),@(UID),nil];
    if (SpatialAvailable()) [base addObject:@(SpatialRow)];
    section(@"画面",base,[NSString stringWithFormat:@"%@\n%@",Diagnostics(),FrameMenuStatus() ?: @""]);
    NSArray *names=@[@"画质增强",@"镜头和画面",@"游玩优化"];
    const int limits[]={0,6,10,16};
    for (int j=0;j<3;++j) {
        auto items=[NSMutableArray array];
        for (int i=limits[j];i<limits[j+1];++i)
            if (Ready(Option(i)) || Value(Option(i))) [items addObject:@(i)];
        section(names[j],items,j==1 && !IsWorldCamera(MainCamera()) ? @"广角和雾气设置将在返回大世界后应用。" : j==2 ? @"派遣和合成只打开游戏页面。秘境内可从天赋书、圣遗物等物品来源查看已解锁的秘境位置。" : nil);
    }
    section(@"",@[@(ResetRow)],@"恢复 16 项增强功能的游戏默认值，保留渲染精度和 UID 设置。");
#if defined(GPM_DEVICE_TESTS)
    Log(@"panel world=%d fog=%d wide=%d fogValue=%d",IsWorldCamera(MainCamera()),
        Ready(Option::HideFog),Ready(Option::WideAngle),Value(Option::HideFog));
#endif
    self.rows=rows; self.headings=headers; self.footers=footers;
    [self.tableView reloadData];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return self.rows.count; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.rows[section].count;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return self.headings[section].length ? self.headings[section] : nil;
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return self.footers[section].length ? self.footers[section] : nil;
}
- (void)addActions:(UIView *)host {
    auto stack=[UIStackView new];
    stack.translatesAutoresizingMaskIntoConstraints=NO;
    stack.spacing=8;
    stack.distribution=UIStackViewDistributionFillEqually;
    NSArray *titles=@[DialogueActive() ? @"停止交互" : @"自动交互", @"远程派遣",@"远程合成"];
    NSArray *keys=@[@"F9",@"F10",@"F12"];
    NSArray *symbols=@[@"text.bubble",@"map",@"flask"];
    for (NSInteger i=0;i<3;++i) {
        auto config=[UIButtonConfiguration tintedButtonConfiguration];
        config.title=titles[i];
        config.subtitle=keys[i];
        config.titleAlignment=UIButtonConfigurationTitleAlignmentCenter;
        config.cornerStyle=UIButtonConfigurationCornerStyleMedium;
        if (self.view.bounds.size.width>480) {
            config.image=[UIImage systemImageNamed:symbols[i]];
            config.imagePadding=9;
        }
        config.contentInsets=NSDirectionalEdgeInsetsMake(7,4,7,4);
        auto button=[UIButton buttonWithConfiguration:config primaryAction:nil];
        button.tag=i;
        button.accessibilityIdentifier=[@"GPM." stringByAppendingString:keys[i]];
        button.titleLabel.adjustsFontSizeToFitWidth=YES;
        button.titleLabel.minimumScaleFactor=.75;
        [button addTarget:self action:@selector(performAction:) forControlEvents:UIControlEventTouchUpInside];
        [stack addArrangedSubview:button];
    }
    [host addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:host.leadingAnchor constant:8],
        [stack.trailingAnchor constraintEqualToAnchor:host.trailingAnchor constant:-8],
        [stack.topAnchor constraintEqualToAnchor:host.topAnchor constant:8],
        [stack.bottomAnchor constraintEqualToAnchor:host.bottomAnchor constant:-8],
        [stack.heightAnchor constraintGreaterThanOrEqualToConstant:55]]];
}
- (void)performAction:(UIButton *)button {
    if (self.navigationController.isBeingDismissed) return;
    QuickAction action=static_cast<QuickAction>(button.tag);
    if ((action==QuickAction::Expedition && !Value(Option::RemoteExpedition)) ||
        (action==QuickAction::Craft && !Value(Option::RemoteCraft))) {
        Option option=action==QuickAction::Expedition ? Option::RemoteExpedition : Option::RemoteCraft;
        for (NSInteger s=0;s<(NSInteger)self.rows.count;++s) {
            NSUInteger r=[self.rows[s] indexOfObject:@(static_cast<int>(option))];
            if (r==NSNotFound) continue;
            [self.tableView scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:r inSection:s]
                atScrollPosition:UITableViewScrollPositionMiddle animated:YES];
            [self alert:@"功能尚未开启" body:[NSString stringWithFormat:@"请先开启「%@」，然后使用快捷操作。",Labels()[static_cast<int>(option)]]];
            return;
        }
        [self alert:@"暂时无法使用" body:@"请先进入大世界，再打开设置。"];
        return;
    }
    self.view.userInteractionEnabled=NO;
    [self dismissViewControllerAnimated:YES completion:^{
        bool success=RunQuickAction(action);
        ShowActionResult(action,success);
        Log(@"quick tap=%u mode=%d handled=%d",static_cast<unsigned>(action),static_cast<int>(CurrentInputMode()),success);
    }];
}
- (void)alert:(NSString *)title body:(NSString *)body {
    auto alert=[UIAlertController alertControllerWithTitle:title message:body preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)apply:(NSInteger)key value:(int)value {
    bool ok=true;
    if (key==Render) SetRenderScale(value);
    else if (key==UID) SetUIDHidden(value);
    else if (key==SpatialRow) SetSpatial(value);
    else if (key==ControllerStyle) ok=SetDualSenseStyle(value);
    else ok=SetOption(static_cast<Option>(key),value);
    [self reload];
    if (!ok) {
        Log(@"mobile option failed id=%ld",(long)key);
        NSString *cause=key==int(Option::SceneDetail) ? @"请在大世界加载完成后再调整场景细节。若可用内存不足，请尝试较低档位。" :
            key==int(Option::ShortTeleport) ? @"传送页面或遮罩暂未就绪，原有传送流程保持不变。" :
            @"未能确认游戏页面或渲染状态，已保留原设置。";
        [self alert:@"暂时无法应用" body:cause];
    }
}
- (void)changed:(UISwitch *)sender { [self apply:sender.tag value:sender.on]; }
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSInteger key=self.rows[indexPath.section][indexPath.row].integerValue;
    auto cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.selectionStyle=UITableViewCellSelectionStyleNone;
    cell.accessibilityIdentifier=[NSString stringWithFormat:@"GPM.Row.%ld",(long)key];
    if (key==Actions) { [self addActions:cell.contentView]; return cell; }
    if (key==ResetRow) {
        cell.textLabel.text=@"恢复增强功能默认值";
        cell.textLabel.textColor=UIColor.systemRedColor;
        cell.selectionStyle=UITableViewCellSelectionStyleDefault;
        return cell;
    }
    cell.textLabel.text = key==Render ? @"渲染精度" : key==UID ? @"隐藏 UID" :
        key==SpatialRow ? @"MetalFX Spatial" : key==ControllerStyle ? @"DualSense 键标" : Labels()[key];
    cell.textLabel.adjustsFontSizeToFitWidth=YES;
    cell.textLabel.minimumScaleFactor=.75;
    int value=key==Render ? RenderScale() : key==UID ? UIDHidden() : key==SpatialRow ? Spatial() : key==ControllerStyle ? DualSenseStyle() :
        Value(static_cast<Option>(key));
    if (Choices(key) || key==int(Option::WideAngle) || key==int(Option::Distance)) {
        cell.detailTextLabel.text=TextFor(key,value);
        cell.accessoryType=UITableViewCellAccessoryDisclosureIndicator;
        cell.selectionStyle=UITableViewCellSelectionStyleDefault;
        cell.userInteractionEnabled=key!=Render || GraphicsReady();
    } else {
        auto toggle=[UISwitch new];
        toggle.tag=key;
        toggle.on=value!=0;
        toggle.accessibilityLabel=cell.textLabel.text;
        [toggle addTarget:self action:@selector(changed:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView=toggle;
    }
    return cell;
}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)path {
    [t deselectRowAtIndexPath:path animated:YES];
    NSInteger key=self.rows[path.section][path.row].integerValue;
    auto cell=[t cellForRowAtIndexPath:path];
    NSString *title=cell.textLabel.text;
    if (key==ResetRow) {
        auto alert=[UIAlertController alertControllerWithTitle:@"恢复增强功能默认值？"
            message:@"将停止自动交互，并关闭画质、镜头和游玩增强。" preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:@"恢复" style:UIAlertActionStyleDestructive
            handler:^(UIAlertAction *) { ResetEnhancements(); [self reload]; }]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    if (key==int(Option::Distance) || key==int(Option::WideAngle)) {
        [self chooseNumber:key title:title];
        return;
    }
    NSArray *choices=Choices(key);
    if (!choices) return;
    auto sheet=[UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    int current=key==Render ? RenderScale() : key==ControllerStyle ? DualSenseStyle() : Value(static_cast<Option>(key));
    for (NSNumber *n in choices) {
        int value=n.intValue;
        NSString *label=TextFor(key,value);
        if (value==current) label=[label stringByAppendingString:@"   ✓"];
        [sheet addAction:[UIAlertAction actionWithTitle:label style:UIAlertActionStyleDefault
            handler:^(UIAlertAction *) { [self apply:key value:value]; }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView=cell;
    sheet.popoverPresentationController.sourceRect=cell.bounds;
    sheet.view.accessibilityIdentifier=@"GPM.Panel.Options";
    [self presentViewController:sheet animated:YES completion:nil];
}
- (void)chooseNumber:(NSInteger)key title:(NSString *)title {
    BOOL distance=key==int(Option::Distance);
    auto panel=[UIViewController new];
    panel.title=title;
    panel.view.accessibilityIdentifier=@"GPM.Panel.Range";
    panel.view.backgroundColor=UIColor.systemGroupedBackgroundColor;
    auto label=[UILabel new];
    label.font=[UIFont monospacedDigitSystemFontOfSize:28 weight:UIFontWeightSemibold];
    label.textAlignment=NSTextAlignmentCenter;
    auto slider=[UISlider new];
    slider.minimumValue=distance ? 60 : 45;
    slider.maximumValue=distance ? 300 : 100;
    slider.accessibilityLabel=title;
    int current=Value(static_cast<Option>(key));
    slider.value=current ? current : distance ? 100 : 60;
    label.text=TextFor(key,lroundf(slider.value));
    [slider addAction:[UIAction actionWithHandler:^(UIAction *action) {
        UISlider *sender=action.sender;
        sender.value=roundf(sender.value);
        label.text=TextFor(key,lroundf(sender.value));
        sender.accessibilityValue=label.text;
    }] forControlEvents:UIControlEventValueChanged];
    auto subtitle=[UILabel new];
    subtitle.text=distance ? @"最大镜头距离  6.0 – 30.0 米" : @"视野角度  45° – 100°";
    subtitle.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    subtitle.textAlignment=NSTextAlignmentCenter;
    subtitle.textColor=UIColor.secondaryLabelColor;
    auto buttons=[UIStackView new];
    buttons.axis=UILayoutConstraintAxisHorizontal;
    buttons.spacing=14;
    buttons.distribution=UIStackViewDistributionFillEqually;
    __weak GPMMobilePanel *weakSelf=self;
    for (int i=0;i<2;++i) {
        auto config=i ? [UIButtonConfiguration filledButtonConfiguration] : [UIButtonConfiguration tintedButtonConfiguration];
        config.title=i ? @"应用" : @"游戏默认";
        auto action=[UIAction actionWithHandler:^(UIAction *) {
            [weakSelf apply:key value:i ? int(lroundf(slider.value)) : 0];
            [weakSelf.navigationController popViewControllerAnimated:YES];
        }];
        [buttons addArrangedSubview:[UIButton buttonWithConfiguration:config primaryAction:action]];
    }
    auto group=[[UIStackView alloc] initWithArrangedSubviews:@[label,slider,subtitle,buttons]];
    group.axis=UILayoutConstraintAxisVertical;
    group.spacing=18;
    group.translatesAutoresizingMaskIntoConstraints=NO;
    [panel.view addSubview:group];
    auto guide=panel.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [group.centerYAnchor constraintEqualToAnchor:guide.centerYAnchor],
        [group.centerXAnchor constraintEqualToAnchor:guide.centerXAnchor],
        [group.widthAnchor constraintEqualToAnchor:guide.widthAnchor multiplier:.78]]];
    [self.navigationController pushViewController:panel animated:YES];
}
@end

void PadMode::PresentMobileSettings(UIViewController *root) {
    auto table=[[GPMMobilePanel alloc] initWithStyle:UITableViewStyleInsetGrouped];
    auto nav=[[UINavigationController alloc] initWithRootViewController:table];
    nav.modalPresentationStyle=UIModalPresentationPageSheet;
    nav.view.accessibilityIdentifier=@"GPM.Panel";
    nav.sheetPresentationController.detents=@[[UISheetPresentationControllerDetent largeDetent]];
    nav.sheetPresentationController.prefersGrabberVisible=YES;
    nav.sheetPresentationController.prefersEdgeAttachedInCompactHeight=YES;
    nav.preferredContentSize=CGSizeMake(540,600);
    [root presentViewController:nav animated:YES completion:nil];
}
