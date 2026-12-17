//
//  XKE v6 — 指尖江湖 iOS 真正的切人版（基于砸壳 IPA 静态分析得到的函数 RVA）
//  ============================================================================
//  核心：iOS 版符号被 strip（dlsym 全 MISS），但函数体仍在二进制里。
//  从砸壳 IPA 用 Il2CppDumper dump 出方法 RVA，运行时 = ASLR slide + RVA 直接调用。
//
//  已确认 RVA（相对主二进制基址，版本 3.3.0，bundle jx3m2）：
//    PlayerData.ReqChangeCaptain(long playerID)   = 0x41D57C8   << 切人核心
//    CardPlayerManager.get_Instance()             = 0x33759C4
//    CardPlayer.get_ID()                          = 0x3229C04
//    CardPlayer.get_fightingCapacity()            = 0x3229FBC
//    CardPlayer.get_Satiety()                     = 0x322AFAC
//
//  用法：
//    1) 游戏里先点「扫描侠客」按钮 -> 角色列表复制到剪贴板 -> 发给我（确定 ID）
//    2) 长按三个按钮填入侠客 ID（int64 数字）
//    3) 点按钮 -> 调 ReqChangeCaptain(id) 切人
//
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <mach-o/dyld.h>
#import <stdarg.h>
#import <string.h>

#pragma mark - ===== RVA 常量 =====
static const uintptr_t RVA_REQ_CHANGE_CAPTAIN = 0x41D57C8;
static const uintptr_t RVA_CPM_INSTANCE       = 0x33759C4;
static const uintptr_t RVA_CP_GET_ID          = 0x3229C04;
static const uintptr_t RVA_CP_GET_FC          = 0x3229FBC;
static const uintptr_t RVA_CP_GET_SAT         = 0x322AFAC;

static uintptr_t gSlide = 0;
static NSMutableString *xkeLogBuffer = nil;
static void XKESetStatus(NSString *s);   // 前置声明
static void XKESetClip(NSString *s);     // 前置声明

static uintptr_t XKESlide(void) {
    if (gSlide) return gSlide;
    gSlide = _dyld_get_image_vmaddr_slide(0);   // 主二进制 jx3m
    return gSlide;
}

static void XKELog(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap]; va_end(ap);
    if (!xkeLogBuffer) xkeLogBuffer = [NSMutableString string];
    if (xkeLogBuffer.length < 60000) [xkeLogBuffer appendFormat:@"%@\n", s];
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/xke_switcher.log"];
    FILE *f = fopen([p fileSystemRepresentation], "a");
    if (f) { fprintf(f, "%s\n", [s UTF8String]); fclose(f); }
    NSLog(@"[XKE] %@", s);
}

#pragma mark - ===== 切人核心 =====
typedef void (*FnReqChangeCaptain)(int64_t);
typedef void *(*FnGetInstance)(void);

static void XKEDoSwitch(int64_t heroId) {
    uintptr_t fnaddr = XKESlide() + RVA_REQ_CHANGE_CAPTAIN;
    XKELog(@"切人: slide=0x%lx fn=0x%lx id=%lld", (unsigned long)XKESlide(),
           (unsigned long)fnaddr, (long long)heroId);
    FnReqChangeCaptain fn = (FnReqChangeCaptain)fnaddr;
    fn(heroId);   // 裸调用 PlayerData.ReqChangeCaptain(long)
    XKELog(@"ReqChangeCaptain 已调用；等 2~5 秒看屏幕战力变化");
}

// 扫描：dump CardPlayerManager 实例内存到剪贴板（用于确定字典布局）
static void XKEScan(void) {
    uintptr_t instFn = XKESlide() + RVA_CPM_INSTANCE;
    FnGetInstance gi = (FnGetInstance)instFn;
    void *mgr = gi();
    XKELog(@"CardPlayerManager 实例 = %p", mgr);
    if (!mgr) { XKESetClip(@"manager=null"); return; }

    NSMutableString *out = [NSMutableString string];
    [out appendFormat:@"slide=0x%lx mgr=%p\n", (unsigned long)XKESlide(), mgr];
    // dump manager 前 0x40 字节（_cardPlayerDic 在 +0x18）
    uint8_t *p = (uint8_t *)mgr;
    [out appendString:@"manager bytes:\n"];
    for (int i = 0; i < 0x40; i += 8) {
        uint64_t v = *(uint64_t *)(p + i);
        [out appendFormat:@"  +0x%02X: 0x%016llx\n", i, (unsigned long long)v];
    }
    // 读 _cardPlayerDic (偏移 0x18)
    uintptr_t dic = *(uintptr_t *)(p + 0x18);
    [out appendFormat:@"_cardPlayerDic = 0x%lx\n", (unsigned long)dic];
    if (dic) {
        uint8_t *dp = (uint8_t *)dic;
        [out appendString:@"dict bytes (first 0x50):\n"];
        for (int i = 0; i < 0x50; i += 8) {
            uint64_t v = *(uint64_t *)(dp + i);
            [out appendFormat:@"  +0x%02X: 0x%016llx\n", i, (unsigned long long)v];
        }
    }
    XKESetClip(out);
    XKELog(@"扫描结果已复制到剪贴板");
}

static void XKESetClip(NSString *s) {
    [UIPasteboard generalPasteboard].string = s;
}

#pragma mark - ===== UI（斜排三按钮 + 扫描 + 日志） =====
static UIWindow *xkeWindow = nil;
static UIView *editMask = nil;

@interface XKEBtn : UIButton
@property (nonatomic, assign) int slot;
- (void)onTap;
- (void)onPan:(UIPanGestureRecognizer *)g;
- (void)onLong:(UILongPressGestureRecognizer *)g;
@end

static void XKEBuildEdit(int slot, XKEBtn *btn);
static void XKESavePos(int slot, CGPoint c) {
    [[NSUserDefaults standardUserDefaults] setObject:
     [NSString stringWithFormat:@"%0.0f,%0.0f", c.x, c.y]
     forKey:[NSString stringWithFormat:@"xke7_pos_%d", slot]];
    [[NSUserDefaults standardUserDefaults] synchronize];
}
static int64_t XKEGetId(int slot) {
    NSString *s = [[NSUserDefaults standardUserDefaults]
                   stringForKey:[NSString stringWithFormat:@"xke6_id_%d", slot]];
    return s ? [s longLongValue] : 0;
}

@implementation XKEBtn
- (void)onTap {
    int64_t hid = XKEGetId(self.slot);
    if (hid == 0) { XKESetStatus(@"未配置ID：长按按钮填侠客ID，或先点扫描"); return; }
    XKESetStatus([NSString stringWithFormat:@"切到侠客%d…", self.slot + 1]);
    XKEDoSwitch(hid);
    NSString *old = self.currentTitle;
    [self setTitle:@"✓切中" forState:UIControlStateNormal];
    __weak XKEBtn *w = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2*NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [w setTitle:old forState:UIControlStateNormal]; });
}
- (void)onPan:(UIPanGestureRecognizer *)g {
    CGPoint t = [g translationInView:[self superview]];
    [self setCenter:CGPointMake(self.center.x+t.x, self.center.y+t.y)];
    [g setTranslation:CGPointMake(0, 0) inView:[self superview]];
    if (g.state == UIGestureRecognizerStateEnded) XKESavePos(self.slot, self.center);
}
- (void)onLong:(UILongPressGestureRecognizer *)g {
    if (g.state == UIGestureRecognizerStateBegan) XKEBuildEdit(self.slot, self);
}
@end

@interface XKEPass : UIView @end
@implementation XKEPass
- (UIView *)hitTest:(CGPoint)pt withEvent:(UIEvent *)e {
    UIView *h = [super hitTest:pt withEvent:e];
    return (h == self) ? nil : h;   // 空白穿透
}
@end

static BOOL XKEInRect(CGPoint p, CGRect r);   // 前置声明

// ★ 自定义 Window：只有点在按钮/编辑框上才吃触摸，其余全部穿透给游戏。
@interface XKEWindow : UIWindow
@end
@implementation XKEWindow
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    // 编辑浮层弹出时，整屏都要响应（输入框/确定/取消）
    for (UIView *sv in [self subviews]) {
        if ([sv isKindOfClass:[UIView class]] && sv.tag == 999) {
            if (XKEInRect(point, [sv frame])) return YES;
        }
    }
    // 递归检查所有子视图（按钮、编辑框），命中才返回 YES
    for (UIView *sv in [self subviews]) {
        if ([self hitTestInView:sv pointInWindow:point event:event]) return YES;
    }
    return NO;   // 空白处穿透到游戏
}
- (BOOL)hitTestInView:(UIView *)v pointInWindow:(CGPoint)pw event:(UIEvent *)e {
    // p 始终是 window 坐标系；convertPoint 会正确换算到 v 的 bounds
    CGPoint lv = [v convertPoint:pw fromView:self];
    if (!XKEInRect(lv, [v bounds])) return NO;
    for (UIView *sub in [v subviews]) {
        if ([self hitTestInView:sub pointInWindow:pw event:e]) return YES;
    }
    if ([v isKindOfClass:[UIButton class]] || [v isKindOfClass:[UITextField class]]) {
        return [v isUserInteractionEnabled] && ![v isHidden];
    }
    return NO;
}
@end

@interface XKEHelper : NSObject
- (void)scan:(id)s;
- (void)copyLog:(id)s;
- (void)closeEdit:(id)s;
- (void)okEdit:(id)s;
@property (nonatomic, strong) UITextField *tf;
@property (nonatomic, strong) UIView *mask;
@property (nonatomic, assign) int slot;
@property (nonatomic, strong) XKEBtn *btn;
@end

static XKEHelper *xkeHelper = nil;
static UILabel *xkeStatus = nil;
// 手写矩形命中，避免 CGRectContainsPoint 在精简 SDK 链接不到
static BOOL XKEInRect(CGPoint p, CGRect r) {
    return p.x >= r.origin.x && p.x <= r.origin.x + r.size.width &&
           p.y >= r.origin.y && p.y <= r.origin.y + r.size.height;
}
static void XKESetStatus(NSString *s) { if (xkeStatus) xkeStatus.text = s; }

@implementation XKEHelper
- (void)scan:(id)s { XKEScan(); XKESetStatus(@"扫描结果已复制→粘贴发我"); }
- (void)copyLog:(id)s {
    [UIPasteboard generalPasteboard].string = xkeLogBuffer ?: @"(空)";
    XKESetStatus(@"日志已复制");
}
- (void)closeEdit:(id)s { [self.mask removeFromSuperview]; if (editMask == self.mask) editMask = nil; }
- (void)okEdit:(id)s {
    NSString *v = self.tf.text ?: @"";
    if (v.length) {
        [[NSUserDefaults standardUserDefaults] setObject:v
            forKey:[NSString stringWithFormat:@"xke6_id_%d", self.slot]];
        [[NSUserDefaults standardUserDefaults] synchronize];
        [self.btn setTitle:[NSString stringWithFormat:@"%d:%@", self.slot+1, v]
                  forState:UIControlStateNormal];
    }
    [self closeEdit:nil];
}
@end

static void XKEBuildEdit(int slot, XKEBtn *btn) {
    if (editMask) return;
    CGRect sf = [xkeWindow bounds];
    editMask = [[UIView alloc] initWithFrame:sf];
    [editMask setTag:999];
    [editMask setBackgroundColor:[UIColor colorWithWhite:0 alpha:0.6]];
    [xkeWindow addSubview:editMask];
    UIView *box = [[UIView alloc] initWithFrame:CGRectMake((sf.size.width-280)/2, 120, 280, 150)];
    [box setBackgroundColor:[UIColor colorWithRed:0.1 green:0.11 blue:0.15 alpha:0.98]];
    [[box layer] setCornerRadius:12];
    [[box layer] setBorderColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1].CGColor];
    [[box layer] setBorderWidth:1.5];
    [editMask addSubview:box];
    UILabel *lab = [[UILabel alloc] initWithFrame:CGRectMake(10,8,260,24)];
    [lab setText:[NSString stringWithFormat:@"侠客%d 的 ID（int64 数字）", slot+1]];
    [lab setTextColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1]];
    [lab setTextAlignment:NSTextAlignmentCenter];
    [box addSubview:lab];
    xkeHelper.tf = [[UITextField alloc] initWithFrame:CGRectMake(14,40,252,36)];
    [xkeHelper.tf setBorderStyle:UITextBorderStyleRoundedRect];
    [xkeHelper.tf setBackgroundColor:[UIColor whiteColor]];
    [xkeHelper.tf setTextAlignment:NSTextAlignmentCenter];
    NSString *cur = [[NSUserDefaults standardUserDefaults]
                     stringForKey:[NSString stringWithFormat:@"xke6_id_%d", slot]];
    [xkeHelper.tf setText:cur ?: @""];
    [xkeHelper.tf setPlaceholder:@"例：2278006888595210752"];
    [box addSubview:xkeHelper.tf];
    xkeHelper.slot = slot; xkeHelper.btn = btn;
    UIButton *ok = [UIButton buttonWithType:UIButtonTypeSystem];
    [ok setFrame:CGRectMake(160,90,100,40)]; [ok setTitle:@"确定" forState:UIControlStateNormal];
    [ok setBackgroundColor:[UIColor colorWithRed:0.12 green:0.45 blue:0.78 alpha:1]];
    [ok setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [ok addTarget:xkeHelper action:@selector(okEdit:) forControlEvents:UIControlEventTouchUpInside];
    [box addSubview:ok];
    UIButton *cl = [UIButton buttonWithType:UIButtonTypeSystem];
    [cl setFrame:CGRectMake(20,90,100,40)]; [cl setTitle:@"取消" forState:UIControlStateNormal];
    [cl setBackgroundColor:[UIColor colorWithWhite:0.3 alpha:1]];
    [cl setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [cl addTarget:xkeHelper action:@selector(closeEdit:) forControlEvents:UIControlEventTouchUpInside];
    [box addSubview:cl];
}

static void XKEBuildUI(void) {
    if (xkeWindow) return;
    if (!xkeHelper) xkeHelper = [[XKEHelper alloc] init];
    // ★ 用 window scene 的真实坐标空间，绝不交换宽高：
    //   游戏是横屏内容，但 scene.bounds 反映系统真实方向；交换宽高会让 window 被旋转90°，
    //   文字和按钮全跟着竖过来（用户截图里"扫描侠客ID"竖排就是这个原因）。
    UIWindowScene *scene = nil;
    if (@available(iOS 13.0, *)) {
        for (UIScene *s in [[UIApplication sharedApplication] connectedScenes])
            if ([s isKindOfClass:[UIWindowScene class]]) { scene = (UIWindowScene *)s; break; }
    }
    CGRect realBounds;
    if (@available(iOS 13.0, *)) {
        realBounds = scene ? scene.coordinateSpace.bounds : [UIScreen mainScreen].bounds;
    } else {
        realBounds = [UIScreen mainScreen].bounds;
    }
    CGSize ls = realBounds.size;
    if (scene) xkeWindow = [[XKEWindow alloc] initWithWindowScene:scene];
    else xkeWindow = [[XKEWindow alloc] initWithFrame:realBounds];
    [xkeWindow setFrame:realBounds];
    [xkeWindow setWindowLevel:UIWindowLevelAlert + 500];
    [xkeWindow setBackgroundColor:[UIColor clearColor]];
    [xkeWindow setUserInteractionEnabled:YES];
    // ★ 不设 rootViewController：rootVC 会按设备方向做 transform，
    //   在强制横屏游戏里会把整个悬浮层旋转90°。直接加 view 到 window 最稳。
    XKEPass *pass = [[XKEPass alloc] initWithFrame:realBounds];
    [pass setBackgroundColor:[UIColor clearColor]];
    [pass setUserInteractionEnabled:YES];
    [xkeWindow addSubview:pass];

    CGFloat sz = 58;
    for (int i = 0; i < 3; i++) {
        XKEBtn *b = [XKEBtn buttonWithType:UIButtonTypeCustom];
        [b setFrame:CGRectMake(0,0,sz,sz)]; [b setSlot:i];
        CGPoint c = CGPointMake(ls.width - 75 - i*66, 120 + i*80);
        NSString *ps = [[NSUserDefaults standardUserDefaults]
                        stringForKey:[NSString stringWithFormat:@"xke7_pos_%d", i]];
        if (ps) {
            NSArray *a = [ps componentsSeparatedByString:@","];
            if (a.count == 2) c = CGPointMake([a[0] floatValue], [a[1] floatValue]);
        }
        c.x = MAX(sz/2, MIN(c.x, ls.width-sz/2));
        c.y = MAX(sz/2, MIN(c.y, ls.height-sz/2));
        [b setCenter:c];
        int64_t hid = XKEGetId(i);
        NSString *tt = hid ? [NSString stringWithFormat:@"%d:%lld", i+1, (long long)hid] :
                             [NSString stringWithFormat:@"侠客%d\n点我填ID", i+1];
        [b setTitle:tt forState:UIControlStateNormal];
        [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [b setBackgroundColor:[UIColor colorWithRed:0.12 green:0.48 blue:0.85 alpha:0.92]];
        [[b layer] setCornerRadius:10];
        [[b layer] setBorderColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1].CGColor];
        [[b layer] setBorderWidth:1.5];
        [[b titleLabel] setFont:[UIFont boldSystemFontOfSize:9]];
        [[b titleLabel] setNumberOfLines:2];
        [b addTarget:b action:@selector(onTap) forControlEvents:UIControlEventTouchUpInside];
        [b addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:b action:@selector(onPan:)]];
        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:b action:@selector(onLong:)];
        [lp setMinimumPressDuration:0.7];
        [b addGestureRecognizer:lp];
        [pass addSubview:b];
    }
    // 扫描按钮
    UIButton *scan = [UIButton buttonWithType:UIButtonTypeSystem];
    [scan setFrame:CGRectMake(10, ls.height-140, 130, 36)];
    [scan setTitle:@"扫描侠客ID" forState:UIControlStateNormal];
    [scan setBackgroundColor:[UIColor colorWithRed:0.6 green:0.2 blue:0.2 alpha:0.9]];
    [scan setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [scan addTarget:xkeHelper action:@selector(scan:) forControlEvents:UIControlEventTouchUpInside];
    [pass addSubview:scan];
    // 复制日志
    UIButton *logb = [UIButton buttonWithType:UIButtonTypeSystem];
    [logb setFrame:CGRectMake(150, ls.height-140, 130, 36)];
    [logb setTitle:@"复制日志" forState:UIControlStateNormal];
    [logb setBackgroundColor:[UIColor colorWithWhite:0.2 alpha:0.9]];
    [logb setTitleColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1] forState:UIControlStateNormal];
    [logb addTarget:xkeHelper action:@selector(copyLog:) forControlEvents:UIControlEventTouchUpInside];
    [pass addSubview:logb];

    xkeStatus = [[UILabel alloc] initWithFrame:CGRectMake(10, ls.height-96, ls.width-20, 30)];
    [xkeStatus setText:@"长按按钮填ID / 先扫描"];
    [xkeStatus setTextColor:[UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1]];
    [xkeStatus setFont:[UIFont systemFontOfSize:11]];
    [xkeStatus setTextAlignment:NSTextAlignmentCenter];
    [pass addSubview:xkeStatus];

    [xkeWindow setHidden:NO];
    XKELog(@"v6 UI 创建, slide=0x%lx", (unsigned long)XKESlide());
}

#pragma mark - ===== 入口 =====
__attribute__((constructor)) static void XKEInit(void) {
    XKELog(@"=== XKE v6 注入（RVA直调版）===");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3*NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        @try { XKEBuildUI(); }
        @catch (NSException *e) { XKELog(@"异常: %@", [e reason]); }
    });
}
