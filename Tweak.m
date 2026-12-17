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

// ==== 本地装扮（FitOn 系列只改本地渲染，不发服务器 -> 别人看不到）====
static const uintptr_t RVA_GET_EXTERIOR_VO   = 0x425D340;   // GetPlayerExteriroTableVo(int)
static const uintptr_t RVA_GET_GENERAL_VO    = 0x425D41C;   // GetPlayerGeneralExteriroTableVo(int)
static const uintptr_t RVA_GET_WEAPON_VO     = 0x425CDFC;   // GetWeaponRepresentTableVo(int)
static const uintptr_t RVA_FIT_EXTERIOR      = 0x41E62EC;   // MainCharacterFitOnExterior(int)
static const uintptr_t RVA_FIT_GENERAL       = 0x41E6530;   // MainCharacterFitOnGeneralExterior(int)
static const uintptr_t RVA_FIT_WEAPON        = 0x41E6A40;   // MainCharacterFitOnWeaponRepresent(int)
static const uintptr_t RVA_FIT_WEAPON_TRACK  = 0x41E6C2C;   // MainCharacterFitOnWeaponTrackRepresent(int)
static const uintptr_t RVA_FIT_PENDANT       = 0x41E6774;   // MainCharacterFitOnPendantRepresent(int,int)
static const uintptr_t RVA_GET_EXTERIOR_LIST = 0x3BD80F8;   // GetAllExteriorList(int)
static const uintptr_t RVA_GET_GENERAL_LIST  = 0x3BDBA00;   // GetAllGeneralExteriorList(int)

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

#pragma mark - ===== 本地装扮：读字符串 / 枚举 / 试穿 =====
// IL2CPP System.String: klass(8)+monitor(8)+length(4)+UTF16 chars(@0x14)
static NSString *XKEReadIl2CppString(void *p) {
    if (!p) return nil;
    uintptr_t a = (uintptr_t)p;
    if (a < 0x100000000ULL || (a & 0x7)) return nil;
    int32_t len = *(int32_t *)((uint8_t *)p + 0x10);
    if (len <= 0 || len > 128) return nil;
    const unichar *ch = (const unichar *)((uint8_t *)p + 0x14);
    @try { return [NSString stringWithCharacters:ch length:(NSUInteger)len]; }
    @catch (NSException *e) { return nil; }
}

// IL2CPP 静态方法：返回值/参数后跟隐藏 const MethodInfo*
typedef void *(*FnVoById)(int32_t, const void *);
typedef void  (*FnFitInt)(int32_t, const void *);
typedef void  (*FnFitInt2)(int32_t, int32_t, const void *);

#define WARDROBE_SCAN_MAX 6000
// 类别: 0=外装 1=通用外装 2=武器外观/特效 3=挂件(用武器表近似)
// 返回 NSArray of NSDictionary{id,name,fx,cat}
static NSArray *XKEScanWardrobe(void) {
    NSMutableArray *out = [NSMutableArray array];
    FnVoById getEx  = (FnVoById)(XKESlide() + RVA_GET_EXTERIOR_VO);
    FnVoById getGen = (FnVoById)(XKESlide() + RVA_GET_GENERAL_VO);
    FnVoById getWp  = (FnVoById)(XKESlide() + RVA_GET_WEAPON_VO);
    struct { const char *tag; FnVoById fn; int cat; int nameOff; int fxOff; } kinds[] = {
        {"外装",   getEx,  0, 0x20, 0xEC},
        {"通用",   getGen, 1, 0x20, 0x00},
        {"武器",   getWp,  2, 0x00, 0x88},
    };
    for (int k = 0; k < 3; k++) {
        for (int32_t id = 1; id <= WARDROBE_SCAN_MAX; id++) {
            void *vo = kinds[k].fn(id, NULL);
            if (!vo) continue;
            uintptr_t va = (uintptr_t)vo;
            if (va < 0x100000000ULL || (va & 0x7)) continue;   // 野指针保护
            int32_t vid = *(int32_t *)((uint8_t *)vo + 0x18);   // _ID/_RepresentID
            if (vid != id) continue;                            // 确认 Vo 有效且 ID 对应
            NSString *nm = nil;
            if (kinds[k].nameOff) {
                void *sp = *(void **)((uint8_t *)vo + kinds[k].nameOff);
                nm = XKEReadIl2CppString(sp);
            }
            int32_t fx = 0;
            if (kinds[k].fxOff) fx = *(int32_t *)((uint8_t *)vo + kinds[k].fxOff);
            if (!nm) nm = [NSString stringWithFormat:@"%@%d", [NSString stringWithUTF8String:kinds[k].tag], id];
            [out addObject:@{@"id":@(id), @"name":nm, @"fx":@(fx), @"cat":@(kinds[k].cat)}];
        }
    }
    return out;
}

// 本地试穿（不发服务器，别人看不到）
static void XKEApplyWardrobe(int cat, int32_t itemId) {
    switch (cat) {
        case 0: { FnFitInt f=(FnFitInt)(XKESlide()+RVA_FIT_EXTERIOR); f(itemId, NULL); break; }
        case 1: { FnFitInt f=(FnFitInt)(XKESlide()+RVA_FIT_GENERAL);  f(itemId, NULL); break; }
        case 2: {
            FnFitInt f=(FnFitInt)(XKESlide()+RVA_FIT_WEAPON); f(itemId, NULL);
            break;   // 武器特效(_FxIndex)随武器外观 Vo 一起加载，不额外调 Track
        }
    }
    XKELog(@"本地试穿 cat=%d id=%d", cat, itemId);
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
static BOOL xkePanelActive = NO;   // 装扮面板打开时整屏交给它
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
    // 编辑浮层 / 装扮面板打开时，整屏都交给它
    if (xkeEditActive || xkePanelActive) return YES;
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

#pragma mark - ===== 装扮面板 =====
static UIView *xkeWardrobePanel = nil;
static NSArray *xkeWardrobeAll = nil;      // 扫描到的全部装扮
static UILabel *xkeWardrobeTitle = nil;

@interface XKEWardrobeHelper : NSObject <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) NSArray *items;   // 当前类别
@property (nonatomic, assign) int cat;
@property (nonatomic, strong) UITableView *table;
- (void)open:(id)s;
- (void)close:(id)s;
- (void)cat0:(id)s;
- (void)cat1:(id)s;
- (void)cat2:(id)s;
- (void)rescan:(id)s;
@end
static XKEWardrobeHelper *xkeWardrobeHelper = nil;

@implementation XKEWardrobeHelper
- (NSArray *)itemsForCat:(int)c {
    NSMutableArray *a = [NSMutableArray array];
    for (NSDictionary *d in xkeWardrobeAll) {
        if ([d[@"cat"] intValue] == c) [a addObject:d];
    }
    return a;
}
- (void)reloadCat:(int)c {
    self.cat = c;
    self.items = [self itemsForCat:c];
    [self.table reloadData];
    NSArray *names = @[@"外装", @"通用外装", @"武器外观/特效"];
    xkeWardrobeTitle.text = [NSString stringWithFormat:@"装扮 · %@ (%lu)", names[c], (unsigned long)self.items.count];
}
- (void)open:(id)s {
    if (xkeWardrobePanel) return;
    // 首次打开扫描全部装扮（本地配置表，不联网）
    if (!xkeWardrobeAll) {
        XKELog(@"开始扫描装扮表…");
        @try { xkeWardrobeAll = XKEScanWardrobe(); }
        @catch (NSException *e) { XKELog(@"扫描异常: %@", [e reason]); xkeWardrobeAll = @[]; }
        XKELog(@"扫描到 %lu 个装扮", (unsigned long)xkeWardrobeAll.count);
    }
    CGRect sf = [xkeWindow bounds];
    CGFloat pw = 380, ph = 460;
    UIView *mask = [[UIView alloc] initWithFrame:sf];
    [mask setBackgroundColor:[UIColor colorWithWhite:0 alpha:0.55]];
    [mask setTag:998];
    [xkeWindow addSubview:mask];
    xkeWardrobePanel = mask;

    UIView *box = [[UIView alloc] initWithFrame:CGRectMake((sf.size.width-pw)/2,
                                                           (sf.size.height-ph)/2, pw, ph)];
    [box setBackgroundColor:[UIColor colorWithRed:0.09 green:0.10 blue:0.14 alpha:0.98]];
    [[box layer] setCornerRadius:12];
    [[box layer] setBorderColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1].CGColor];
    [[box layer] setBorderWidth:1.5];
    [mask addSubview:box];

    xkeWardrobeTitle = [[UILabel alloc] initWithFrame:CGRectMake(10, 6, pw-100, 26)];
    [xkeWardrobeTitle setTextColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1]];
    [xkeWardrobeTitle setFont:[UIFont boldSystemFontOfSize:13]];
    [box addSubview:xkeWardrobeTitle];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setFrame:CGRectMake(pw-84, 6, 74, 26)];
    [close setTitle:@"关闭" forState:UIControlStateNormal];
    [close setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [close setBackgroundColor:[UIColor colorWithRed:0.6 green:0.2 blue:0.2 alpha:1]];
    [[close layer] setCornerRadius:6];
    [[close titleLabel] setFont:[UIFont boldSystemFontOfSize:12]];
    [close addTarget:self action:@selector(close:) forControlEvents:UIControlEventTouchUpInside];
    [box addSubview:close];

    // 类别切换
    NSArray *caps = @[@"外装", @"通用", @"武器特效"];
    SEL sels[3] = {@selector(cat0:), @selector(cat1:), @selector(cat2:)};
    for (int i = 0; i < 3; i++) {
        UIButton *cb = [UIButton buttonWithType:UIButtonTypeSystem];
        [cb setFrame:CGRectMake(10 + i*100, 38, 92, 26)];
        [cb setTitle:caps[i] forState:UIControlStateNormal];
        [cb setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [cb setBackgroundColor:[UIColor colorWithRed:0.12 green:0.45 blue:0.78 alpha:1]];
        [[cb layer] setCornerRadius:6];
        [[cb titleLabel] setFont:[UIFont boldSystemFontOfSize:11]];
        [cb addTarget:self action:sels[i] forControlEvents:UIControlEventTouchUpInside];
        [box addSubview:cb];
    }
    UIButton *rs = [UIButton buttonWithType:UIButtonTypeSystem];
    [rs setFrame:CGRectMake(310, 38, 60, 26)];
    [rs setTitle:@"重扫" forState:UIControlStateNormal];
    [rs setTitleColor:[UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1] forState:UIControlStateNormal];
    [[rs titleLabel] setFont:[UIFont systemFontOfSize:11]];
    [rs addTarget:self action:@selector(rescan:) forControlEvents:UIControlEventTouchUpInside];
    [box addSubview:rs];

    UITableView *tv = [[UITableView alloc] initWithFrame:CGRectMake(8, 72, pw-16, ph-80)
                                                    style:UITableViewStylePlain];
    [tv setBackgroundColor:[UIColor colorWithWhite:0.13 alpha:1]];
    [tv setDataSource:self];
    [tv setDelegate:self];
    [tv setRowHeight:34];
    [box addSubview:tv];
    self.table = tv;

    xkePanelActive = YES;
    [self reloadCat:0];
    XKESetStatus(@"装扮面板已打开");
}
- (void)close:(id)s {
    [xkeWardrobePanel removeFromSuperview];
    xkeWardrobePanel = nil;
    xkeWardrobeTitle = nil;
    self.table = nil;
    xkePanelActive = NO;
    XKESetStatus(@"装扮面板已关闭");
}
- (void)cat0:(id)s { [self reloadCat:0]; }
- (void)cat1:(id)s { [self reloadCat:1]; }
- (void)cat2:(id)s { [self reloadCat:2]; }
- (void)rescan:(id)s {
    @try { xkeWardrobeAll = XKEScanWardrobe(); }
    @catch (NSException *e) { XKELog(@"重扫异常: %@", [e reason]); }
    [self reloadCat:self.cat];
}
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)sec {
    return (NSInteger)self.items.count;
}
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"xkecell"];
    if (!c) c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"xkecell"];
    NSDictionary *d = self.items[(NSUInteger)ip.row];
    int fx = [d[@"fx"] intValue];
    c.textLabel.text = [NSString stringWithFormat:@"%d  %@", [d[@"id"] intValue], d[@"name"]];
    c.textLabel.textColor = [UIColor whiteColor];
    c.textLabel.font = [UIFont systemFontOfSize:12];
    c.detailTextLabel.text = fx ? [NSString stringWithFormat:@"特效Fx=%d", fx] : @"点此本地试穿";
    c.detailTextLabel.textColor = [UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1];
    c.detailTextLabel.font = [UIFont systemFontOfSize:9];
    c.backgroundColor = [UIColor colorWithWhite:0.13 alpha:1];
    return c;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    NSDictionary *d = self.items[(NSUInteger)ip.row];
    int32_t iid = (int32_t)[d[@"id"] intValue];
    int cat = [d[@"cat"] intValue];
    @try { XKEApplyWardrobe(cat, iid); }
    @catch (NSException *e) { XKELog(@"试穿异常: %@", [e reason]); }
    XKESetStatus([NSString stringWithFormat:@"已本地试穿 %d（别人看不到）", iid]);
}
@end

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
    XKERegisterHitRect([listBtn frame]);   // 索引 5（5 个侠客按钮占 0~4）

    // 「装扮」按钮：打开本地装扮浏览器（只改本机显示，别人看不到）
    if (!xkeWardrobeHelper) xkeWardrobeHelper = [[XKEWardrobeHelper alloc] init];
    UIButton *wardBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    [wardBtn setFrame:CGRectMake(lc.x - 90 - lw/2, lc.y - lh/2, 84, lh)];
    [wardBtn setTitle:@"装扮" forState:UIControlStateNormal];
    [wardBtn setTitleColor:[UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1] forState:UIControlStateNormal];
    [wardBtn setBackgroundColor:[UIColor colorWithWhite:0.15 alpha:0.8]];
    [[wardBtn layer] setCornerRadius:6];
    [[wardBtn titleLabel] setFont:[UIFont boldSystemFontOfSize:11]];
    [wardBtn addTarget:xkeWardrobeHelper action:@selector(open:) forControlEvents:UIControlEventTouchUpInside];
    [pass addSubview:wardBtn];
    XKERegisterHitRect([wardBtn frame]);   // 索引 6

    // 一行小状态提示：★ 移到聊天频道栏上方（屏幕 ~0.81H 处），不再压在聊天栏下面
    xkeStatus = [[UILabel alloc] initWithFrame:CGRectMake(10, ls.height - 220, ls.width-20, 20)];
    [xkeStatus setText:@"长按填ID / 点按切换"];
    [xkeStatus setTextColor:[UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1]];
    [xkeStatus setFont:[UIFont systemFontOfSize:9]];
    [xkeStatus setTextAlignment:NSTextAlignmentCenter];
    [xkeStatus setUserInteractionEnabled:NO];
    [pass addSubview:xkeStatus];

    [xkeWindow setHidden:NO];
    XKELog(@"v16 UI 创建, base=0x%lx", (unsigned long)XKESlide());
}

#pragma mark - ===== 入口 =====
__attribute__((constructor)) static void XKEInit(void) {
    XKELog(@"=== XKE v16 注入 ===");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3*NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        @try { XKEBuildUI(); }
        @catch (NSException *e) { XKELog(@"异常: %@", [e reason]); }
    });
}
