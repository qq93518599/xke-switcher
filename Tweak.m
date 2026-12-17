//
//  XKE v10 — 指尖江湖 iOS 切人版（RVA 直调）
//  ============================================================================
//  iOS 版符号被 strip（dlsym 全 MISS），但函数体仍在二进制里。
//  从砸壳 IPA 用 Il2CppDumper dump 出方法 RVA，运行时 = ASLR slide + RVA 直接调用。
//
//  PlayerData.ReqChangeCaptain(long playerID) RVA = 0x41D57C8  (版本 3.3.0, jx3m2)
//  IL2CPP 静态方法签名末尾有隐藏 const MethodInfo* 参数，必须传第二个参数(NULL)。
//
//  v10 改动：
//   1) 修复"取消"关不掉对话框：closeEdit 之前用从未赋值的 self.mask（nil），
//      改成直接使用全局 editMask。
//   2) 删除扫描功能及其 UI（扫描按钮、XKEScan、scan selector）。
//   3) 删除"复制日志"按钮，界面只留三个侠客按钮 + 一行状态提示。
//   4) 三个按钮缩小：58 -> 42。
//   5) 保留自定义 XKEWindow：只有点在按钮/编辑框上才吃触摸，其余穿透给游戏。
//   6) 点击编辑框外的遮罩也能关闭对话框。
//
//  用法：长按按钮填侠客 ID(int64) -> 点按钮切人。
//  日志仍写入 Documents/xke_switcher.log（可用 Filza 查看）。
//
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <mach-o/dyld.h>
#import <stdarg.h>

#pragma mark - ===== RVA 常量 =====
static const uintptr_t RVA_REQ_CHANGE_CAPTAIN = 0x41D57C8;
static const uintptr_t RVA_CPM_INSTANCE       = 0x33759C4;   // CardPlayerManager.get_Instance()

// il2cpp.h 精确字段偏移（arm64）
#define DIC_FIELD_OFFSET      0x18   // CardPlayerManager._cardPlayerDic
#define DIC_VALUESLOTS        0x28   // Dictionary.valueSlots (CardPlayer_array*)
#define DIC_COUNT             0x38   // Dictionary.count
#define ARRAY_DATA_OFFSET      0x20   // Il2CppArray: klass+monitor+bounds+max_length
#define CP_PLAYERID           0x20   // CardPlayer._playerID (int64)
#define CP_FIGHTINGCAPACITY   0x3C   // CardPlayer._fightingCapacity (int32)
#define CP_SATIETY_OFFSET     0x00   // 见下方说明（不参与核心逻辑）

static uintptr_t gBase = 0;
static NSMutableString *xkeLogBuffer = nil;
static void XKESetStatus(NSString *s);   // 前置声明
static void XKERegisterHitRect(CGRect r);   // 前置声明
static void XKEUpdateHitRect(int idx, CGRect r);   // 前置声明

// ★ 关键修复：Il2CppDumper 的 RVA 是相对 __TEXT 段 vmaddr(0x100000000) 的偏移，
//   dump 里 VA = 0x100000000 + RVA。之前用 slide + RVA 少了 0x100000000，
//   跳到非代码地址 -> 闪退（点ID对照表闪退的真正原因，切人也从未成功过）。
//   __TEXT 恰好在 Mach-O 头部，故 image_header(0) = 0x100000000 + slide 就是正确基址。
static uintptr_t XKESlide(void) {
    if (gBase) return gBase;
    gBase = (uintptr_t)_dyld_get_image_header(0);   // 主二进制 jx3m 的 __TEXT 基址
    return gBase;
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
typedef void (*FnReqChangeCaptain)(int64_t, const void *);

static void XKEDoSwitch(int64_t heroId) {
    uintptr_t fnaddr = XKESlide() + RVA_REQ_CHANGE_CAPTAIN;
    XKELog(@"切人: base=0x%lx fn=0x%lx id=%lld", (unsigned long)XKESlide(),
           (unsigned long)fnaddr, (long long)heroId);
    FnReqChangeCaptain fn = (FnReqChangeCaptain)fnaddr;
    fn(heroId, NULL);   // 隐藏 MethodInfo* 参数
    XKELog(@"ReqChangeCaptain 已调用；等 2~5 秒看屏幕战力变化");
}

#pragma mark - ===== 侠客ID对照表 =====
typedef void *(*FnGetInstance)(const void *);

// 遍历 CardPlayerManager._cardPlayerDic，把所有侠客 ID/战力复制到剪贴板
static NSString *XKEListHeroes(void) {
    uintptr_t instFn = XKESlide() + RVA_CPM_INSTANCE;
    XKELog(@"列角色: base=0x%lx instFn=0x%lx", (unsigned long)XKESlide(), (unsigned long)instFn);
    FnGetInstance gi = (FnGetInstance)instFn;
    uint8_t *mgr = (uint8_t *)gi(NULL);   // 静态方法隐藏 MethodInfo* 参数
    if (!mgr) return @"get_Instance 返回空";
    // 基本指针合法性：避免解引用野指针导致闪退
    uintptr_t mp = (uintptr_t)mgr;
    if (mp < 0x100000000ULL || (mp & 0x7) != 0) {
        return [NSString stringWithFormat:@"get_Instance 返回可疑指针 0x%lx", (unsigned long)mp];
    }
    uint8_t *dic = *(uint8_t **)(mgr + DIC_FIELD_OFFSET);
    if (!dic) return @"_cardPlayerDic 为空（可能还没进游戏/未加载角色）";
    uintptr_t dp = (uintptr_t)dic;
    if (dp < 0x100000000ULL || (dp & 0x7) != 0) {
        return @"字典指针可疑，已停止遍历（避免闪退）";
    }
    uint8_t *valueSlots = *(uint8_t **)(dic + DIC_VALUESLOTS);
    int32_t count = *(int32_t *)(dic + DIC_COUNT);
    if (!valueSlots || count <= 0 || count > 500) return [NSString stringWithFormat:@"字典异常 count=%d", count];

    NSMutableString *out = [NSMutableString string];
    [out appendFormat:@"共 %d 个侠客（ID=可填的int64, 战力=屏幕显示值）\n", count];
    int ok = 0;
    for (int32_t i = 0; i < count; i++) {
        uint8_t *cp = *(uint8_t **)(valueSlots + ARRAY_DATA_OFFSET + i * sizeof(void *));
        if (!cp) continue;
        int64_t pid = *(int64_t *)(cp + CP_PLAYERID);
        int32_t fc  = *(int32_t *)(cp + CP_FIGHTINGCAPACITY);
        if (pid <= 0) continue;
        [out appendFormat:@"%d. ID=%lld  战力=%d\n", ok + 1, (long long)pid, fc];
        ok++;
    }
    [out appendFormat:@"\n有效 %d 个。长按按钮把想切的ID填进去即可。", ok];
    return out;
}

#pragma mark - ===== UI =====
static UIWindow *xkeWindow = nil;
static UIView *editMask = nil;
static UIView *editBox = nil;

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
    // 同步命中矩形（slot 0/1/2 对应三个侠客按钮）
    CGFloat sz = 42;
    XKEUpdateHitRect(slot, CGRectMake(c.x - sz/2, c.y - sz/2, sz, sz));
}
static int64_t XKEGetId(int slot) {
    NSString *s = [[NSUserDefaults standardUserDefaults]
                   stringForKey:[NSString stringWithFormat:@"xke6_id_%d", slot]];
    return s ? [s longLongValue] : 0;
}

@implementation XKEBtn
- (void)onTap {
    int64_t hid = XKEGetId(self.slot);
    if (hid == 0) { XKESetStatus(@"长按按钮填侠客ID"); return; }
    XKESetStatus([NSString stringWithFormat:@"切到侠客%d…", self.slot + 1]);
    XKEDoSwitch(hid);
    NSString *old = self.currentTitle;
    [self setTitle:@"✓" forState:UIControlStateNormal];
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

// 「ID对照表」按钮：可拖动 + 点击复制对照表，位置持久化
@interface XKEListBtn : UIButton
- (void)onPan:(UIPanGestureRecognizer *)g;
@end
static void XKESaveListPos(CGPoint c) {
    [[NSUserDefaults standardUserDefaults] setObject:
     [NSString stringWithFormat:@"%0.0f,%0.0f", c.x, c.y] forKey:@"xke_list_pos"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    XKEUpdateHitRect(5, CGRectMake(c.x - 60, c.y - 14, 120, 28));  // listBtn 尺寸(索引5)
}
@implementation XKEListBtn
- (void)onPan:(UIPanGestureRecognizer *)g {
    CGPoint t = [g translationInView:[self superview]];
    [self setCenter:CGPointMake(self.center.x+t.x, self.center.y+t.y)];
    [g setTranslation:CGPointMake(0, 0) inView:[self superview]];
    if (g.state == UIGestureRecognizerStateEnded) XKESaveListPos(self.center);
}
@end

@interface XKEPass : UIView @end
@implementation XKEPass
// window.pointInside 已保证只有落在按钮矩形上的触摸才会走到这里，
// 故这里直接让系统命中具体子控件，不再额外做穿透判断。
@end

static BOOL XKEInRect(CGPoint p, CGRect r);   // 前置声明

// ★ 命中矩形表：pointInside 每帧每次触摸都会被调用，绝不能在这里做递归/坐标变换/遍历子视图。
//   这里只保存 window 坐标系下各交互控件的 frame，pointInside 里只做几个矩形比较。
#define XKE_MAX_HITRECT 12
static CGRect xkeHitRects[XKE_MAX_HITRECT];
static int xkeHitCount = 0;
static BOOL xkeEditActive = NO;
static void XKERegisterHitRect(CGRect r) {
    if (xkeHitCount < XKE_MAX_HITRECT) xkeHitRects[xkeHitCount++] = r;
}
static void XKEUpdateHitRect(int idx, CGRect r) {
    if (idx >= 0 && idx < xkeHitCount) xkeHitRects[idx] = r;
}

@interface XKEWindow : UIWindow
@end
@implementation XKEWindow
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    // 编辑浮层弹出时，整屏都交给它（输入框/确定/取消/点外部关闭）
    if (xkeEditActive) return YES;
    // 否则只做静态矩形比较，零递归、零 convertPoint、零视图遍历
    for (int i = 0; i < xkeHitCount; i++) {
        if (XKEInRect(point, xkeHitRects[i])) return YES;
    }
    return NO;   // 空白处穿透到游戏
}
@end

@interface XKEHelper : NSObject
- (void)closeEdit:(id)s;
- (void)okEdit:(id)s;
- (void)maskTap:(UITapGestureRecognizer *)g;
- (void)listHeroes:(id)s;
@property (nonatomic, strong) UITextField *tf;
@property (nonatomic, assign) int slot;
@property (nonatomic, strong) XKEBtn *btn;
@end

static XKEHelper *xkeHelper = nil;
static UILabel *xkeStatus = nil;
static BOOL XKEInRect(CGPoint p, CGRect r) {
    return p.x >= r.origin.x && p.x <= r.origin.x + r.size.width &&
           p.y >= r.origin.y && p.y <= r.origin.y + r.size.height;
}
static void XKESetStatus(NSString *s) { if (xkeStatus) xkeStatus.text = s; }

@implementation XKEHelper
// ★ 修复：之前用从未赋值的 self.mask（nil）导致 [nil removeFromSuperview] 什么都没做，
//   对话框关不掉。改成直接使用全局 editMask 并置空。
- (void)closeEdit:(id)s {
    [self.tf resignFirstResponder];
    [editMask removeFromSuperview];
    editMask = nil;
    editBox = nil;
    xkeEditActive = NO;
}
- (void)maskTap:(UITapGestureRecognizer *)g {
    CGPoint p = [g locationInView:editMask];
    if (editBox && !XKEInRect(p, [editBox frame])) [self closeEdit:nil];
}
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
- (void)listHeroes:(id)s {
    NSString *r = XKEListHeroes();
    [UIPasteboard generalPasteboard].string = r;
    XKELog(@"列角色: %@", r.length > 300 ? [r substringToIndex:300] : r);
    XKESetStatus(@"ID对照表已复制到剪贴板→粘贴查看");
}
@end

static void XKEBuildEdit(int slot, XKEBtn *btn) {
    if (editMask) return;
    CGRect sf = [xkeWindow bounds];
    // 缩小后的输入面板：放在屏幕上部（红框位置），键盘弹出时不会被下半屏键盘遮住
    CGFloat bw = 240, bh = 118;
    CGFloat bx = (sf.size.width - bw) / 2;
    CGFloat by = sf.size.height * 0.10;   // 上部约 10% 处
    editMask = [[UIView alloc] initWithFrame:sf];
    [editMask setTag:999];
    [editMask setBackgroundColor:[UIColor colorWithWhite:0 alpha:0.45]];
    [xkeWindow addSubview:editMask];
    xkeEditActive = YES;   // 编辑期间整屏交给浮层，pointInside 直接返回 YES
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
                                   initWithTarget:xkeHelper action:@selector(maskTap:)];
    [editMask addGestureRecognizer:tap];

    editBox = [[UIView alloc] initWithFrame:CGRectMake(bx, by, bw, bh)];
    [editBox setBackgroundColor:[UIColor colorWithRed:0.1 green:0.11 blue:0.15 alpha:0.98]];
    [[editBox layer] setCornerRadius:10];
    [[editBox layer] setBorderColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1].CGColor];
    [[editBox layer] setBorderWidth:1.2];
    [editMask addSubview:editBox];

    UILabel *lab = [[UILabel alloc] initWithFrame:CGRectMake(6,4,bw-12,20)];
    [lab setText:[NSString stringWithFormat:@"侠客%d ID", slot+1]];
    [lab setTextColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1]];
    [lab setFont:[UIFont boldSystemFontOfSize:12]];
    [lab setTextAlignment:NSTextAlignmentCenter];
    [editBox addSubview:lab];

    xkeHelper.tf = [[UITextField alloc] initWithFrame:CGRectMake(12,28,bw-24,32)];
    [xkeHelper.tf setBorderStyle:UITextBorderStyleRoundedRect];
    [xkeHelper.tf setBackgroundColor:[UIColor whiteColor]];
    [xkeHelper.tf setTextAlignment:NSTextAlignmentCenter];
    [xkeHelper.tf setFont:[UIFont systemFontOfSize:13]];
    [xkeHelper.tf setKeyboardType:UIKeyboardTypeNumberPad];
    NSString *cur = [[NSUserDefaults standardUserDefaults]
                     stringForKey:[NSString stringWithFormat:@"xke6_id_%d", slot]];
    [xkeHelper.tf setText:cur ?: @""];
    [xkeHelper.tf setPlaceholder:@"int64 数字"];
    [editBox addSubview:xkeHelper.tf];
    xkeHelper.slot = slot; xkeHelper.btn = btn;

    UIButton *ok = [UIButton buttonWithType:UIButtonTypeSystem];
    [ok setFrame:CGRectMake(bw/2+6, bh-42, bw/2-16, 32)];
    [ok setTitle:@"确定" forState:UIControlStateNormal];
    [ok setBackgroundColor:[UIColor colorWithRed:0.12 green:0.45 blue:0.78 alpha:1]];
    [ok setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [[ok titleLabel] setFont:[UIFont boldSystemFontOfSize:13]];
    [ok addTarget:xkeHelper action:@selector(okEdit:) forControlEvents:UIControlEventTouchUpInside];
    [editBox addSubview:ok];

    UIButton *cl = [UIButton buttonWithType:UIButtonTypeSystem];
    [cl setFrame:CGRectMake(10, bh-42, bw/2-16, 32)];
    [cl setTitle:@"取消" forState:UIControlStateNormal];
    [cl setBackgroundColor:[UIColor colorWithWhite:0.3 alpha:1]];
    [cl setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [[cl titleLabel] setFont:[UIFont boldSystemFontOfSize:13]];
    [cl addTarget:xkeHelper action:@selector(closeEdit:) forControlEvents:UIControlEventTouchUpInside];
    [editBox addSubview:cl];
}

static void XKEBuildUI(void) {
    if (xkeWindow) return;
    if (!xkeHelper) xkeHelper = [[XKEHelper alloc] init];
    // 用 window scene 的真实坐标空间，绝不交换宽高（否则整体旋转 90°）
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
    // 不设 rootViewController，避免方向 transform 把浮层旋转 90°
    XKEPass *pass = [[XKEPass alloc] initWithFrame:realBounds];
    [pass setBackgroundColor:[UIColor clearColor]];
    [pass setUserInteractionEnabled:YES];
    [xkeWindow addSubview:pass];

    CGFloat sz = 42;   // ★ 缩小：58 -> 42
    for (int i = 0; i < 5; i++) {   // ★ 5 个侠客按钮
        XKEBtn *b = [XKEBtn buttonWithType:UIButtonTypeCustom];
        [b setFrame:CGRectMake(0,0,sz,sz)]; [b setSlot:i];
        CGPoint c = CGPointMake(ls.width - 55 - i*52, 90 + i*56);   // 斜排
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
        NSString *tt = hid ? [NSString stringWithFormat:@"%d:%@", i+1,
                               [NSString stringWithFormat:@"%lld", (long long)hid]] :
                             [NSString stringWithFormat:@"侠客%d\n填ID", i+1];
        [b setTitle:tt forState:UIControlStateNormal];
        [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [b setBackgroundColor:[UIColor colorWithRed:0.12 green:0.48 blue:0.85 alpha:0.92]];
        [[b layer] setCornerRadius:8];
        [[b layer] setBorderColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1].CGColor];
        [[b layer] setBorderWidth:1];
        [[b titleLabel] setFont:[UIFont boldSystemFontOfSize:8]];
        [[b titleLabel] setNumberOfLines:2];
        [[b titleLabel] setLineBreakMode:NSLineBreakByTruncatingTail];
        [b addTarget:b action:@selector(onTap) forControlEvents:UIControlEventTouchUpInside];
        [b addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:b action:@selector(onPan:)]];
        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc]
                                            initWithTarget:b action:@selector(onLong:)];
        [lp setMinimumPressDuration:0.7];
        [b addGestureRecognizer:lp];
        [pass addSubview:b];
        // 注册命中矩形（slot i -> 索引 i）
        XKERegisterHitRect([b frame]);
    }

    // 「ID对照表」按钮：放到屏幕顶部中间（蓝框位置），可拖动，位置持久化
    // ★ 缩小到刚好包住文字
    CGFloat lw = 120, lh = 28;
    CGPoint lc = CGPointMake(ls.width * 0.50, ls.height * 0.033);
    NSString *lp = [[NSUserDefaults standardUserDefaults] stringForKey:@"xke_list_pos"];
    if (lp) {
        NSArray *a = [lp componentsSeparatedByString:@","];
        if (a.count == 2) lc = CGPointMake([a[0] floatValue], [a[1] floatValue]);
    }
    lc.x = MAX(lw/2, MIN(lc.x, ls.width - lw/2));
    lc.y = MAX(lh/2, MIN(lc.y, ls.height - lh/2));
    XKEListBtn *listBtn = [XKEListBtn buttonWithType:UIButtonTypeCustom];
    [listBtn setFrame:CGRectMake(0, 0, lw, lh)];
    [listBtn setCenter:lc];
    [listBtn setTitle:@"ID对照表" forState:UIControlStateNormal];
    [listBtn setTitleColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1] forState:UIControlStateNormal];
    [listBtn setBackgroundColor:[UIColor colorWithWhite:0.15 alpha:0.8]];
    [[listBtn layer] setCornerRadius:6];
    [[listBtn titleLabel] setFont:[UIFont boldSystemFontOfSize:10]];
    [listBtn addTarget:xkeHelper action:@selector(listHeroes:) forControlEvents:UIControlEventTouchUpInside];
    [listBtn addGestureRecognizer:[[UIPanGestureRecognizer alloc]
                                   initWithTarget:listBtn action:@selector(onPan:)]];
    [pass addSubview:listBtn];
    XKERegisterHitRect([listBtn frame]);   // 索引 3

    // 一行小状态提示：★ 移到聊天频道栏上方（屏幕 ~0.81H 处），不再压在聊天栏下面
    xkeStatus = [[UILabel alloc] initWithFrame:CGRectMake(10, ls.height - 220, ls.width-20, 20)];
    [xkeStatus setText:@"长按填ID / 点按切换"];
    [xkeStatus setTextColor:[UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1]];
    [xkeStatus setFont:[UIFont systemFontOfSize:9]];
    [xkeStatus setTextAlignment:NSTextAlignmentCenter];
    [xkeStatus setUserInteractionEnabled:NO];
    [pass addSubview:xkeStatus];

    [xkeWindow setHidden:NO];
    XKELog(@"v15 UI 创建, base=0x%lx", (unsigned long)XKESlide());
}

#pragma mark - ===== 入口 =====
__attribute__((constructor)) static void XKEInit(void) {
    XKELog(@"=== XKE v15 注入 ===");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3*NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        @try { XKEBuildUI(); }
        @catch (NSException *e) { XKELog(@"异常: %@", [e reason]); }
    });
}
