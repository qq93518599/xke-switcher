//
//  XKE v5 — 指尖江湖 iOS 悬浮按钮（斜排三块 / 可拖动 / 可编辑文字 / 锁定横屏）
//  ==============================================================================
//  v5 改动：
//   1) 三个斜排小方块按钮（仿蓝框大小），每个可独立拖动，位置持久化
//   2) 蓝底 + 长按编辑文字（头像拿不到，用文字代替），文字持久化
//   3) 【锁定横屏】固定横屏坐标系 + rootVC 只支持 landscape，按钮不再横竖乱跳
//   4) 空白触摸穿透到游戏，不影响游戏操作
//
//  注：v3 日志显示 lua/il2cpp 符号全 MISS，iOS 版暂无法走 ReqChangeCaptain。
//      本版先把悬浮按钮做到好用，点击仅反馈日志，切人逻辑待后续方案。
//

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <stdarg.h>
#import <string.h>

#pragma mark - ===== 日志 =====
static NSMutableString *xkeLogBuffer = nil;

static NSString *XKEDocLogPath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/xke_switcher.log"];
}

static void XKELog(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (!xkeLogBuffer) xkeLogBuffer = [NSMutableString string];
    if (xkeLogBuffer.length < 60000) [xkeLogBuffer appendFormat:@"%@\n", s];
    FILE *f = fopen([XKEDocLogPath() fileSystemRepresentation], "a");
    if (f) { fprintf(f, "%s\n", [s UTF8String]); fclose(f); }
    NSLog(@"[XKE] %@", s);
}

#pragma mark - ===== 固定横屏尺寸 =====
static CGSize XKELandscapeSize(void) {
    CGRect b = [[UIScreen mainScreen] bounds];
    return CGSizeMake(MAX(b.size.width, b.size.height), MIN(b.size.width, b.size.height));
}

#pragma mark - ===== 锁横屏的 rootVC =====
@interface XKERootVC : UIViewController
@end
@implementation XKERootVC
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskLandscape;   // 只支持横屏 -> 悬浮窗不再竖屏
}
- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation {
    return UIInterfaceOrientationLandscapeRight;
}
- (BOOL)prefersStatusBarHidden { return YES; }
@end

#pragma mark - ===== 穿透容器 =====
@interface XKEPassView : UIView
@end
@implementation XKEPassView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return (hit == self) ? nil : hit;   // 空白穿透游戏
}
@end

#pragma mark - ===== 按钮 =====
static UIWindow *xkeWindow = nil;
static UIView *editMask = nil;
static XKERootVC *xkeRoot = nil;

@interface XKEHeroButton : UIButton
@property (nonatomic, assign) int slot;
- (void)onTap;
- (void)onLong:(UILongPressGestureRecognizer *)g;
- (void)onPan:(UIPanGestureRecognizer *)g;
@end

static void XKESavePos(int slot, CGPoint c) {
    NSString *v = [NSString stringWithFormat:@"%0.0f,%0.0f", c.x, c.y];
    [[NSUserDefaults standardUserDefaults] setObject:v
        forKey:[NSString stringWithFormat:@"xke5_pos_%d", slot + 1]];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

static void XKEShowEditor(int slot, XKEHeroButton *btn);

@implementation XKEHeroButton
- (void)onTap {
    XKELog(@"[点击] 侠客%d（探测版，暂不切人）", self.slot + 1);
    NSString *old = self.currentTitle ?: @"";
    [self setTitle:@"✓" forState:UIControlStateNormal];
    __weak XKEHeroButton *w = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [w setTitle:old forState:UIControlStateNormal];
    });
}
- (void)onLong:(UILongPressGestureRecognizer *)g {
    if (g.state == UIGestureRecognizerStateBegan) XKEShowEditor(self.slot, self);
}
- (void)onPan:(UIPanGestureRecognizer *)g {
    CGPoint t = [g translationInView:[self superview]];
    [self setCenter:CGPointMake(self.center.x + t.x, self.center.y + t.y)];
    [g setTranslation:CGPointZero inView:[self superview]];
    if (g.state == UIGestureRecognizerStateEnded) XKESavePos(self.slot, self.center);
}
@end

#pragma mark - ===== 文字编辑浮层（横屏坐标） =====
@interface XKEEditor : NSObject
@property (nonatomic, assign) int slot;
@property (nonatomic, strong) UITextField *tf;
@property (nonatomic, strong) UIView *mask;
@property (nonatomic, strong) XKEHeroButton *btn;
- (void)onOK;
- (void)onCancel;
@end

@implementation XKEEditor
- (void)onOK {
    NSString *t = [self.tf text];
    if (!t || [t length] == 0) t = [NSString stringWithFormat:@"侠客%d", self.slot + 1];
    [[NSUserDefaults standardUserDefaults] setObject:t
        forKey:[NSString stringWithFormat:@"xke5_title_%d", self.slot + 1]];
    [[NSUserDefaults standardUserDefaults] synchronize];
    [self.btn setTitle:t forState:UIControlStateNormal];
    XKELog(@"[编辑] 按钮%d 文字=%@", self.slot + 1, t);
    [self onCancel];
}
- (void)onCancel {
    [self.mask removeFromSuperview];
    if (editMask == self.mask) editMask = nil;
}
@end

static XKEEditor *xkeEditor = nil;

static void XKEShowEditor(int slot, XKEHeroButton *btn) {
    if (editMask) return;
    CGSize ls = XKELandscapeSize();
    editMask = [[UIView alloc] initWithFrame:CGRectMake(0, 0, ls.width, ls.height)];
    [editMask setBackgroundColor:[UIColor colorWithWhite:0 alpha:0.55]];
    [xkeRoot.view addSubview:editMask];

    CGFloat bw = 260, bh = 140;
    UIView *box = [[UIView alloc] initWithFrame:CGRectMake((ls.width - bw) / 2,
                                                           (ls.height - bh) / 2, bw, bh)];
    [box setBackgroundColor:[UIColor colorWithRed:0.11 green:0.12 blue:0.16 alpha:0.98]];
    [[box layer] setCornerRadius:12];
    [[box layer] setBorderColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1].CGColor];
    [[box layer] setBorderWidth:1.5];
    [editMask addSubview:box];

    UILabel *lab = [[UILabel alloc] initWithFrame:CGRectMake(10, 8, bw - 20, 22)];
    [lab setText:[NSString stringWithFormat:@"编辑按钮%d 文字（侠客名字）", slot + 1]];
    [lab setTextColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1]];
    [lab setFont:[UIFont boldSystemFontOfSize:13]];
    [lab setTextAlignment:NSTextAlignmentCenter];
    [box addSubview:lab];

    if (!xkeEditor) xkeEditor = [[XKEEditor alloc] init];
    [xkeEditor setSlot:slot];
    [xkeEditor setBtn:btn];
    [xkeEditor setMask:editMask];

    UITextField *tf = [[UITextField alloc] initWithFrame:CGRectMake(14, 36, bw - 28, 36)];
    [tf setBorderStyle:UITextBorderStyleRoundedRect];
    [tf setBackgroundColor:[UIColor whiteColor]];
    [tf setTextAlignment:NSTextAlignmentCenter];
    [tf setReturnKeyType:UIReturnKeyDone];
    [tf setPlaceholder:@"输入侠客名字"];
    NSString *saved = [[NSUserDefaults standardUserDefaults]
                       stringForKey:[NSString stringWithFormat:@"xke5_title_%d", slot + 1]];
    [tf setText:saved ?: (btn.currentTitle ?: [NSString stringWithFormat:@"侠客%d", slot + 1])];
    [box addSubview:tf];
    [xkeEditor setTf:tf];

    UIButton *ok = [UIButton buttonWithType:UIButtonTypeSystem];
    [ok setFrame:CGRectMake(bw - 90, 88, 76, 38)];
    [ok setTitle:@"确定" forState:UIControlStateNormal];
    [ok setBackgroundColor:[UIColor colorWithRed:0.12 green:0.45 blue:0.78 alpha:1]];
    [ok setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [[ok layer] setCornerRadius:8];
    [ok addTarget:xkeEditor action:@selector(onOK) forControlEvents:UIControlEventTouchUpInside];
    [box addSubview:ok];

    UIButton *cancel = [UIButton buttonWithType:UIButtonTypeSystem];
    [cancel setFrame:CGRectMake(14, 88, 76, 38)];
    [cancel setTitle:@"取消" forState:UIControlStateNormal];
    [cancel setBackgroundColor:[UIColor colorWithWhite:0.3 alpha:1]];
    [cancel setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [[cancel layer] setCornerRadius:8];
    [cancel addTarget:xkeEditor action:@selector(onCancel) forControlEvents:UIControlEventTouchUpInside];
    [box addSubview:cancel];

    [tf becomeFirstResponder];
}

#pragma mark - ===== 构建（固定横屏坐标） =====
static void XKEBuildUI(void) {
    if (xkeWindow) return;

    UIWindowScene *scene = nil;
    if (@available(iOS 13.0, *)) {
        for (UIScene *s in [[UIApplication sharedApplication] connectedScenes]) {
            if ([s isKindOfClass:[UIWindowScene class]]) { scene = (UIWindowScene *)s; break; }
        }
    }
    CGSize ls = XKELandscapeSize();
    CGRect frame = CGRectMake(0, 0, ls.width, ls.height);   // 固定横屏尺寸

    if (scene) xkeWindow = [[UIWindow alloc] initWithWindowScene:scene];
    else xkeWindow = [[UIWindow alloc] initWithFrame:frame];
    [xkeWindow setFrame:frame];
    [xkeWindow setWindowLevel:UIWindowLevelAlert + 500];
    [xkeWindow setBackgroundColor:[UIColor clearColor]];
    [xkeWindow setUserInteractionEnabled:YES];

    xkeRoot = [[XKERootVC alloc] init];
    [xkeWindow setRootViewController:xkeRoot];
    [xkeRoot.view setFrame:frame];
    [xkeRoot.view setBackgroundColor:[UIColor clearColor]];

    XKEPassView *pass = [[XKEPassView alloc] initWithFrame:frame];
    [pass setBackgroundColor:[UIColor clearColor]];
    [pass setUserInteractionEnabled:YES];
    [xkeRoot.view addSubview:pass];

    CGFloat size = 58;
    for (int i = 0; i < 3; i++) {
        XKEHeroButton *b = [XKEHeroButton buttonWithType:UIButtonTypeCustom];
        [b setFrame:CGRectMake(0, 0, size, size)];
        [b setSlot:i];

        // 斜着排：右上 -> 左下（基于固定横屏尺寸，不再随方向跳）
        CGPoint c = CGPointMake(ls.width - 70 - i * 64, 130 + i * 78);
        NSString *pk = [NSString stringWithFormat:@"xke5_pos_%d", i + 1];
        NSString *ps = [[NSUserDefaults standardUserDefaults] stringForKey:pk];
        if (ps) {
            NSArray *a = [ps componentsSeparatedByString:@","];
            if ([a count] == 2)
                c = CGPointMake([[a objectAtIndex:0] floatValue], [[a objectAtIndex:1] floatValue]);
        }
        // 越界保护（横竖屏尺寸变化时把按钮拉回可见区）
        c.x = MAX(size / 2, MIN(c.x, ls.width - size / 2));
        c.y = MAX(size / 2, MIN(c.y, ls.height - size / 2));
        [b setCenter:c];

        NSString *tk = [NSString stringWithFormat:@"xke5_title_%d", i + 1];
        NSString *tt = [[NSUserDefaults standardUserDefaults] stringForKey:tk];
        if (!tt) tt = [NSString stringWithFormat:@"侠客%d", i + 1];
        [b setTitle:tt forState:UIControlStateNormal];
        [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [b setBackgroundColor:[UIColor colorWithRed:0.12 green:0.48 blue:0.85 alpha:0.92]];
        [[b layer] setCornerRadius:10];
        [[b layer] setBorderColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1].CGColor];
        [[b layer] setBorderWidth:1.5];
        [[b titleLabel] setFont:[UIFont boldSystemFontOfSize:10]];
        [[b titleLabel] setNumberOfLines:2];
        [[b titleLabel] setLineBreakMode:NSLineBreakByWordWrapping];
        [b addTarget:b action:@selector(onTap) forControlEvents:UIControlEventTouchUpInside];

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:b action:@selector(onPan:)];
        [b addGestureRecognizer:pan];
        UILongPressGestureRecognizer *longp = [[UILongPressGestureRecognizer alloc] initWithTarget:b action:@selector(onLong:)];
        [longp setMinimumPressDuration:0.7];
        [b addGestureRecognizer:longp];

        [pass addSubview:b];
    }
    [xkeWindow setHidden:NO];
    XKELog(@"v5 三个斜排按钮已创建（横屏锁定 尺寸%.0fx%.0f）", ls.width, ls.height);
}

#pragma mark - ===== 入口 =====
__attribute__((constructor)) static void XKEInit(void) {
    XKELog(@"=== XKE v5 注入成功 ===");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        @try { XKEBuildUI(); }
        @catch (NSException *e) { XKELog(@"异常: %@", [e reason]); }
    });
}
