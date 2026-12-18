//
//  XKE v17 — 指尖江湖 iOS：侠客一键切换 + 本地装扮浏览器（单 dylib）
//  ============================================================================
//  基址 = _dyld_get_image_header(0)（__TEXT vmaddr 0x100000000 + ASLR slide）
//  IL2CPP 静态方法签名末尾有隐藏 const MethodInfo*，传 NULL。
//  FitOn 系列只改本地渲染、不发服务器（别人看不到）；ReqWear 系列一概不调用。
//
//  v17 改动（按讨论结论）：
//   1) 装扮面板：修「关不掉」+ 三套冗余关闭（✕ / 点遮罩 / 返回游戏条）
//   2) 新增「还原」按钮：一键退回服务器下发的真实装扮，面板保持打开
//   3) 侠客按钮：3 个固定 + 1 个「新建」，长按新建动态添加第 4/5/6… 个
//   4) 数据：数量键 + 删除/上限
//   5) 命中表：按视图对象动态注册/摘除，不写死索引
//   6) 绿字：挂到 ID 对照表按钮下方联动，禁用交互
//   7) 保留 v14 卡顿优化、v12 地址修复、切人/ID对照表/输入框/触摸穿透
//
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <mach-o/dyld.h>
#import <stdarg.h>

#pragma mark - ===== RVA 常量 =====
static const uintptr_t RVA_REQ_CHANGE_CAPTAIN = 0x41D57C8;
static const uintptr_t RVA_CPM_INSTANCE       = 0x33759C4;
static const uintptr_t RVA_GET_EXTERIOR_VO    = 0x425D340;
static const uintptr_t RVA_GET_GENERAL_VO     = 0x425D41C;
static const uintptr_t RVA_GET_WEAPON_VO      = 0x425CDFC;
static const uintptr_t RVA_FIT_EXTERIOR       = 0x41E62EC;
static const uintptr_t RVA_FIT_GENERAL        = 0x41E6530;
static const uintptr_t RVA_FIT_WEAPON         = 0x41E6A40;
static const uintptr_t RVA_FITOFF_WEAPON      = 0x41DE030;
static const uintptr_t RVA_FITOFF_PENDANT     = 0x41DDECC;
static const uintptr_t RVA_GET_WEARED_EX      = 0x4251F48;
static const uintptr_t RVA_GET_WEARED_GEN     = 0x4252024;

#pragma mark - ===== 内存布局偏移（il2cpp.h 实测）=====
#define DIC_FIELD_OFFSET    0x18
#define DIC_VALUESLOTS      0x28
#define DIC_COUNT           0x38
#define ARRAY_DATA_OFFSET   0x20
#define CP_PLAYERID         0x20
#define CP_FIGHTINGCAPACITY 0x3C
#define EX_VO_ID            0x18
#define EX_VO_NAME          0x20
#define EX_VO_FX            0xEC
#define WP_VO_ID            0x18
#define WP_VO_FX            0x88

#pragma mark - ===== 基础辅助 =====
static uintptr_t XKEBase(void) { return (uintptr_t)_dyld_get_image_header(0); }
// 坐标空间辅助（定义在文件末尾，先声明）
static CGSize XKERealSizeLocal(void);
static UIWindowScene *XKERealSceneLocal(void);

static void XKELog(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap]; va_end(ap);
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/xke_switcher.log"];
    FILE *f = fopen([p fileSystemRepresentation], "a");
    if (f) { fprintf(f, "%s\n", [s UTF8String]); fclose(f); }
    NSLog(@"[XKE] %@", s);
}

// IL2CPP System.String: klass(8)+monitor(8)+length(4)+UTF16(@0x14)
static NSString *XKEReadStr(void *p) {
    if (!p) return nil;
    uintptr_t a = (uintptr_t)p;
    if (a < 0x100000000ULL || (a & 0x7)) return nil;
    int32_t len = *(int32_t *)((uint8_t *)p + 0x10);
    if (len <= 0 || len > 128) return nil;
    @try { return [NSString stringWithCharacters:(const unichar *)((uint8_t *)p + 0x14)
                                          length:(NSUInteger)len]; }
    @catch (NSException *e) { return nil; }
}
static BOOL XKEValidPtr(void *p) {
    uintptr_t a = (uintptr_t)p;
    return p && a >= 0x100000000ULL && (a & 0x7) == 0;
}

#pragma mark - ===== IL2CPP 调用约定 typedef =====
typedef void  (*XKEFnSwitch)(int64_t, const void *);       // ReqChangeCaptain
typedef void *(*XKEFnInstance)(const void *);              // get_Instance
typedef void *(*XKEFnVoById)(int32_t, const void *);
typedef void  (*XKEFnFitInt)(int32_t, const void *);
typedef void  (*XKEFnVoid1)(const void *);                 // 无参静态方法
typedef void  (*XKEFnVoidLong)(int64_t, const void *);
typedef int32_t (*XKEFnGetWeared)(int64_t, const void *);

#pragma mark - ===== 命中矩形表（v14 卡顿优化 + 动态注册）=====
#define XKE_HIT_MAX 24
typedef struct { CGRect rects[XKE_HIT_MAX]; int count; BOOL overlayActive; } XKEHitTable;
static XKEHitTable gHit;
static UIView *gHitViews[XKE_HIT_MAX];
static BOOL XKEHitContains(CGPoint p, CGRect r) {
    return p.x >= r.origin.x && p.x <= r.origin.x + r.size.width &&
           p.y >= r.origin.y && p.y <= r.origin.y + r.size.height;
}
static void XKEHitRebuild(NSArray *views) {
    gHit.count = 0;
    for (int i = 0; i < XKE_HIT_MAX; i++) gHitViews[i] = nil;
    for (UIView *v in views) {
        if (gHit.count >= XKE_HIT_MAX) break;
        if (![v isKindOfClass:[UIView class]]) continue;
        gHit.rects[gHit.count] = [v frame];
        gHitViews[gHit.count] = v;
        gHit.count++;
    }
}
static void XKEHitUpdate(UIView *v) {
    for (int i = 0; i < gHit.count; i++) {
        if (gHitViews[i] == v) { gHit.rects[i] = [v frame]; return; }
    }
}
static BOOL XKEHitShouldAccept(CGPoint p) {
    if (gHit.overlayActive) return YES;
    for (int i = 0; i < gHit.count; i++) {
        if (gHit.rects[i].size.width <= 0) continue;
        if (XKEHitContains(p, gHit.rects[i])) return YES;
    }
    return NO;
}

#pragma mark - ===== 切人核心 =====
static void XKEDoSwitch(int64_t heroId) {
    uintptr_t fnaddr = XKEBase() + RVA_REQ_CHANGE_CAPTAIN;
    XKELog(@"切人: base=0x%lx fn=0x%lx id=%lld", (unsigned long)XKEBase(),
           (unsigned long)fnaddr, (long long)heroId);
    XKEFnSwitch fn = (XKEFnSwitch)fnaddr;
    fn(heroId, NULL);
}

// 取第一个有效 CardPlayer（用于读主角 playerID / 列角色）
static uint8_t *XKEFirstCardPlayer(void) {
    XKEFnInstance gi = (XKEFnInstance)(XKEBase() + RVA_CPM_INSTANCE);
    uint8_t *mgr = (uint8_t *)gi(NULL);
    if (!XKEValidPtr(mgr)) return NULL;
    uint8_t *dic = *(uint8_t **)(mgr + DIC_FIELD_OFFSET);
    if (!XKEValidPtr(dic)) return NULL;
    uint8_t *vs = *(uint8_t **)(dic + DIC_VALUESLOTS);
    int32_t cnt = *(int32_t *)(dic + DIC_COUNT);
    if (!XKEValidPtr(vs) || cnt <= 0 || cnt > 500) return NULL;
    for (int32_t i = 0; i < cnt; i++) {
        uint8_t *cp = *(uint8_t **)(vs + ARRAY_DATA_OFFSET + i * sizeof(void *));
        if (XKEValidPtr(cp)) return cp;
    }
    return NULL;
}

// 列侠客 ID/战力对照表
static NSString *XKEListHeroes(void) {
    XKEFnInstance gi = (XKEFnInstance)(XKEBase() + RVA_CPM_INSTANCE);
    uint8_t *mgr = (uint8_t *)gi(NULL);
    if (!XKEValidPtr(mgr)) return @"get_Instance 返回空";
    uint8_t *dic = *(uint8_t **)(mgr + DIC_FIELD_OFFSET);
    if (!XKEValidPtr(dic)) return @"_cardPlayerDic 为空（可能还没进游戏）";
    uint8_t *vs = *(uint8_t **)(dic + DIC_VALUESLOTS);
    int32_t cnt = *(int32_t *)(dic + DIC_COUNT);
    if (!XKEValidPtr(vs) || cnt <= 0 || cnt > 500)
        return [NSString stringWithFormat:@"字典异常 count=%d", cnt];
    NSMutableString *out = [NSMutableString string];
    [out appendFormat:@"共 %d 个侠客（ID=可填的int64, 战力=屏幕显示值）\n", cnt];
    int ok = 0;
    for (int32_t i = 0; i < cnt; i++) {
        uint8_t *cp = *(uint8_t **)(vs + ARRAY_DATA_OFFSET + i * sizeof(void *));
        if (!XKEValidPtr(cp)) continue;
        int64_t pid = *(int64_t *)(cp + CP_PLAYERID);
        int32_t fc  = *(int32_t *)(cp + CP_FIGHTINGCAPACITY);
        if (pid <= 0) continue;
        [out appendFormat:@"%d. ID=%lld  战力=%d\n", ok + 1, (long long)pid, fc];
        ok++;
    }
    [out appendFormat:@"\n有效 %d 个。长按按钮把想切的ID填进去即可。", ok];
    return out;
}

#pragma mark - ===== 装扮：枚举 / 试穿 / 还原 =====
#define WARDROBE_SCAN_MAX 6000
static NSArray *XKEScanWardrobe(void) {
    NSMutableArray *out = [NSMutableArray array];
    XKEFnVoById getEx  = (XKEFnVoById)(XKEBase() + RVA_GET_EXTERIOR_VO);
    XKEFnVoById getGen = (XKEFnVoById)(XKEBase() + RVA_GET_GENERAL_VO);
    XKEFnVoById getWp  = (XKEFnVoById)(XKEBase() + RVA_GET_WEAPON_VO);
    struct { const char *tag; XKEFnVoById fn; int cat; int nameOff; int fxOff; } kinds[] = {
        {"外装", getEx,  0, EX_VO_NAME, EX_VO_FX},
        {"通用", getGen, 1, EX_VO_NAME, 0},
        {"武器", getWp,  2, 0, WP_VO_FX},
    };
    for (int k = 0; k < 3; k++) {
        for (int32_t id = 1; id <= WARDROBE_SCAN_MAX; id++) {
            void *vo = kinds[k].fn(id, NULL);
            if (!XKEValidPtr(vo)) continue;
            int32_t vid = *(int32_t *)((uint8_t *)vo + EX_VO_ID);
            if (vid != id) continue;
            NSString *nm = nil;
            if (kinds[k].nameOff) {
                void *sp = *(void **)((uint8_t *)vo + kinds[k].nameOff);
                nm = XKEReadStr(sp);
            }
            int32_t fx = 0;
            if (kinds[k].fxOff) fx = *(int32_t *)((uint8_t *)vo + kinds[k].fxOff);
            if (!nm) nm = [NSString stringWithFormat:@"%@%d",
                           [NSString stringWithUTF8String:kinds[k].tag], id];
            [out addObject:@{@"id":@(id), @"name":nm, @"fx":@(fx), @"cat":@(kinds[k].cat)}];
        }
    }
    return out;
}
static void XKEApplyWardrobe(int cat, int32_t itemId) {
    if (cat == 0)      ((XKEFnFitInt)(XKEBase()+RVA_FIT_EXTERIOR))(itemId, NULL);
    else if (cat == 1) ((XKEFnFitInt)(XKEBase()+RVA_FIT_GENERAL))(itemId, NULL);
    else if (cat == 2) ((XKEFnFitInt)(XKEBase()+RVA_FIT_WEAPON))(itemId, NULL);
    XKELog(@"本地试穿 cat=%d id=%d", cat, itemId);
}
#pragma mark - ===== 装扮探测 v19（4 段全量，重点武器详细数据）=====
static NSString *XKEHexDump(void *vo, int bytes) {
    NSMutableString *h = [NSMutableString string];
    for (int k = 0; k < bytes; k += 8) {
        uint64_t v = *(uint64_t *)((uint8_t *)vo + k);
        [h appendFormat:@"%016llx ", (unsigned long long)v];
    }
    return h;
}
// PLAYER_FORCE_ID -> 中文（dump.cs TypeDefIndex 8714）；最终版直接复用
static NSString *XKEForceName(int f) {
    static NSDictionary *m = nil;
    if (!m) m = @{
      @1:@"纯阳",@2:@"天策",@3:@"万花",@4:@"七秀",@5:@"少林",@6:@"李复",
      @7:@"李承恩",@8:@"李旺生",@9:@"秋叶青",@10:@"祁进",@11:@"于睿",
      @12:@"曹雪阳",@13:@"小七",@14:@"穆师傅",@15:@"东方宇轩",@16:@"高绛婷",
      @17:@"陈月",@18:@"唐简",@19:@"洛风",@20:@"姬别情",@21:@"玄正",
      @22:@"朱剑秋",@23:@"叶芷青",@24:@"谷之岚",@25:@"渡会",@26:@"莫雨",
      @27:@"穆玄英",@28:@"裴元",@29:@"杨宁",@30:@"藏剑弟子",@31:@"叶凡",
      @32:@"叶炜",@33:@"叶英",@34:@"沈剑心",@35:@"源明雅",@36:@"谢云流",
      @37:@"王遗风",@38:@"谢渊",@39:@"赵涵雅",@40:@"叶琦菲",@41:@"公孙姊妹",
      @42:@"卫栖梧",@43:@"拓拔思南",@44:@"五毒弟子",@45:@"曲云",@46:@"孙飞亮",
      @47:@"阿幼朵",@999:@"通用"};
    NSString *n = m[@(f)];
    return n ?: [NSString stringWithFormat:@"F%d", f];
}
// 读 IL2CPP int32 数组（数据 @0x20，长度 @0x18）
static NSString *XKEForceListStr(void *arr) {
    if (!XKEValidPtr(arr)) return @"-";
    uint64_t len = *(uint64_t *)((uint8_t *)arr + 0x18);
    if (len > 12) len = 12;
    NSMutableString *s = [NSMutableString string];
    for (uint64_t i = 0; i < len; i++) {
        int32_t v = *(int32_t *)((uint8_t *)arr + 0x20 + i * 4);
        [s appendFormat:@"%@%d", i ? @"," : @"", v];
    }
    return s.length ? s : @"-";
}
static NSString *XKEStr(void *vo, int off) {
    return XKEReadStr(*(void **)((uint8_t *)vo + off)) ?: @"-";
}
static NSString *XKEBodyType(NSString *modelName) {
    if ([modelName hasPrefix:@"F3_"]) return @"萝";
    if ([modelName hasPrefix:@"F_"])  return @"月";
    if ([modelName hasPrefix:@"M_"])  return @"男";
    return @"?";
}

static NSArray *xkeProbeSegs = nil;
static NSArray *XKEProbeWardrobe2(void) {
    XKEFnVoById getEx  = (XKEFnVoById)(XKEBase() + RVA_GET_EXTERIOR_VO);
    XKEFnVoById getGen = (XKEFnVoById)(XKEBase() + RVA_GET_GENERAL_VO);
    XKEFnVoById getWp  = (XKEFnVoById)(XKEBase() + RVA_GET_WEAPON_VO);

    // ---- 段1：武器全量精简 ----
    NSMutableString *s1 = [NSMutableString string];
    [s1 appendFormat:@"=== 段1 武器全量 ===\nbase=0x%lx\n", (unsigned long)XKEBase()];
    NSMutableString *fxDetail = [NSMutableString string];
    int wpTotal = 0, fxCount = 0;
    for (int32_t id = 1; id <= WARDROBE_SCAN_MAX; id++) {
        void *vo = getWp(id, NULL);
        if (!XKEValidPtr(vo)) continue;
        if (*(int32_t *)((uint8_t *)vo + 0x18) != id) continue;
        wpTotal++;
        int32_t fx   = *(int32_t *)((uint8_t *)vo + 0x88);
        int32_t suit = *(int32_t *)((uint8_t *)vo + 0x98);
        int32_t ani  = *(int32_t *)((uint8_t *)vo + 0x84);
        int32_t beh  = *(int32_t *)((uint8_t *)vo + 0x9C);
        int32_t fc   = *(int32_t *)((uint8_t *)vo + 0x6C);
        int32_t price= *(int32_t *)((uint8_t *)vo + 0x58);
        NSString *fl = XKEForceListStr(*(void **)((uint8_t *)vo + 0x20));
        [s1 appendFormat:@"ID=%d Fx=%d Suit=%d Ani=%d Behit=%d FC=%d Price=%d Forces=[%@] RH=%@ LH=%@ Orn=%@ Pet=%@\n",
         id, fx, suit, ani, beh, fc, price, fl,
         XKEStr(vo,0x28), XKEStr(vo,0x30), XKEStr(vo,0x40), XKEStr(vo,0x50)];
        // 特效样本：Fx/Suit 非零 或 Ani 不是默认 1
        if (fx != 0 || suit != 0 || ani != 1) {
            fxCount++;
            if (fxCount <= 80) {
                [fxDetail appendFormat:
                 @"ID=%d Fx=%d Suit=%d Ani=%d Behit=%d FC=%d Price=%d PriceFaction=%d Forces=[%@]\n RH=%@ LH=%@ Sock=%@ Orn=%@ PetAB=%@ Pet=%@\n raw=%@\n",
                 id, fx, suit, ani, beh, fc, price,
                 *(int32_t *)((uint8_t *)vo + 0x8C), fl,
                 XKEStr(vo,0x28), XKEStr(vo,0x30), XKEStr(vo,0x38),
                 XKEStr(vo,0x40), XKEStr(vo,0x48), XKEStr(vo,0x50), XKEHexDump(vo,0x40)];
            }
        }
    }
    // ---- 段2：特效样本详细 ----
    NSMutableString *s2 = [NSMutableString string];
    [s2 appendFormat:@"=== 段2 武器特效样本 (共%d, 列前80) ===\n", fxCount];
    [s2 appendString:fxDetail];

    // ---- 段3：通用外装全量（含体型/款式序号/门派）----
    NSMutableString *s3 = [NSMutableString string];
    [s3 appendString:@"=== 段3 通用外装全量 (ID 拼音名 体型 款式 门派) ===\n"];
    int genTotal = 0;
    for (int32_t id = 1; id <= WARDROBE_SCAN_MAX; id++) {
        void *vo = getGen(id, NULL);
        if (!XKEValidPtr(vo)) continue;
        if (*(int32_t *)((uint8_t *)vo + 0x18) != id) continue;
        genTotal++;
        NSString *nm = XKEReadStr(*(void **)((uint8_t *)vo + 0x20)) ?: @"-";
        NSString *mn = XKEReadStr(*(void **)((uint8_t *)vo + 0x30)) ?: @"-";
        int32_t idx  = *(int32_t *)((uint8_t *)vo + 0x48);
        int32_t suit = *(int32_t *)((uint8_t *)vo + 0x88);
        int32_t fc   = *(int32_t *)((uint8_t *)vo + 0x70);
        NSString *fl = XKEForceListStr(*(void **)((uint8_t *)vo + 0x38));
        [s3 appendFormat:@"ID=%d %@ %@ I%d Suit=%d FC=%d Forces=[%@] Model=%@\n",
         id, nm, XKEBodyType(mn), idx, suit, fc, fl, mn];
    }
    // ---- 段4：外装全量（中文名 + 门派中文）----
    NSMutableString *s4 = [NSMutableString string];
    [s4 appendString:@"=== 段4 外装全量 (ID 中文名 门派 款式 Fx Suit 模型) ===\n"];
    int exTotal = 0;
    for (int32_t id = 1; id <= WARDROBE_SCAN_MAX; id++) {
        void *vo = getEx(id, NULL);
        if (!XKEValidPtr(vo)) continue;
        if (*(int32_t *)((uint8_t *)vo + 0x18) != id) continue;
        exTotal++;
        NSString *nm = XKEReadStr(*(void **)((uint8_t *)vo + 0x20)) ?: @"-";
        int32_t fid  = *(int32_t *)((uint8_t *)vo + 0x28);
        int32_t idx  = *(int32_t *)((uint8_t *)vo + 0x2C);
        int32_t fx   = *(int32_t *)((uint8_t *)vo + 0xEC);
        int32_t suit = *(int32_t *)((uint8_t *)vo + 0xF0);
        [s4 appendFormat:@"ID=%d %@ 门派=%d(%@) I%d Fx=%d Suit=%d Model=%@\n",
         id, nm, fid, XKEForceName(fid), idx, fx, suit, XKEStr(vo,0x40)];
    }
    NSString *head = [NSString stringWithFormat:
      @"=== 装扮探测 v19 ===\n武器=%d 特效样本=%d 通用=%d 外装=%d\n",
      wpTotal, fxCount, genTotal, exTotal];
    NSArray *segs = @[[head stringByAppendingString:s1], s2, s3, s4];
    xkeProbeSegs = segs;
    // 完整数据落盘（剪贴板分段发不便时可用 Filza 取）
    NSString *all = [segs componentsJoinedByString:@"\n\n"];
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/xke_probe2.txt"];
    [all writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    XKELog(@"探测2 完成: 武器=%d 特效=%d 通用=%d 外装=%d 共%lu字",
           wpTotal, fxCount, genTotal, exTotal, (unsigned long)all.length);
    return segs;
}

#pragma mark - ===== 全局 UI 状态 =====
static UIWindow *xkeWindow = nil;
static UIView *xkePass = nil;
static UIView *editMask = nil, *editBox = nil;
static UIView *xkeWardrobePanel = nil;
static NSArray *xkeWardrobeAll = nil;
static UILabel *xkeWardrobeTitle = nil, *xkeStatus = nil;
static NSMutableArray *xkeHeroBtns = nil;   // 所有侠客按钮（按 slot 顺序）
static UIButton *xkeNewBtn = nil, *xkeListBtn = nil, *xkeWardBtn = nil;
static UILabel *xkeHintLabel = nil;         // 绿字（挂在 listBtn 下方）
static XKEHitTable *xkeHitForWindow(void) { return &gHit; }

#pragma mark - ===== 自定义 Window =====
@interface XKEWindow : UIWindow @end
@implementation XKEWindow
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    return XKEHitShouldAccept(point);   // 静态矩形比较，零递归
}
@end

#pragma mark - ===== 按钮类 =====
@interface XKEHeroBtn : UIButton
@property (nonatomic, assign) int slot;
- (void)onTap;
- (void)onPan:(UIPanGestureRecognizer *)g;
- (void)onLong:(UILongPressGestureRecognizer *)g;
@end

static void XKEBuildEdit(int slot, BOOL isNew);
static void XKEAddHeroButton(int slot);
static int XKEHeroCount(void) {
    int n = (int)[[NSUserDefaults standardUserDefaults] integerForKey:@"xke_count"];
    return n < 3 ? 3 : (n > 12 ? 12 : n);
}
static void XKESetHeroCount(int n) {
    [[NSUserDefaults standardUserDefaults] setInteger:n forKey:@"xke_count"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}
static int64_t XKEGetId(int slot) {
    NSString *s = [[NSUserDefaults standardUserDefaults]
                   stringForKey:[NSString stringWithFormat:@"xke_id_%d", slot]];
    return s ? [s longLongValue] : 0;
}
static void XKESetId(int slot, NSString *v) {
    [[NSUserDefaults standardUserDefaults] setObject:v
        forKey:[NSString stringWithFormat:@"xke_id_%d", slot]];
    [[NSUserDefaults standardUserDefaults] synchronize];
}
static void XKESavePos(int slot, CGPoint c) {
    [[NSUserDefaults standardUserDefaults] setObject:
     [NSString stringWithFormat:@"%0.0f,%0.0f", c.x, c.y]
     forKey:[NSString stringWithFormat:@"xke_pos_%d", slot]];
    [[NSUserDefaults standardUserDefaults] synchronize];
    XKEHitUpdate([xkeHeroBtns objectAtIndex:slot]);
}

@implementation XKEHeroBtn
- (void)onTap {
    int64_t hid = XKEGetId(self.slot);
    if (hid == 0) { xkeStatus.text = @"长按按钮填侠客ID"; return; }
    XKEDoSwitch(hid);   // ★ 不再显示「✓」与状态文字，按钮上的自定义侠客名就是标识
}
- (void)onPan:(UIPanGestureRecognizer *)g {
    CGPoint t = [g translationInView:[self superview]];
    [self setCenter:CGPointMake(self.center.x+t.x, self.center.y+t.y)];
    [g setTranslation:CGPointMake(0, 0) inView:[self superview]];
    if (g.state == UIGestureRecognizerStateEnded) XKESavePos(self.slot, self.center);
}
- (void)onLong:(UILongPressGestureRecognizer *)g {
    if (g.state == UIGestureRecognizerStateBegan) XKEBuildEdit(self.slot, NO);
}
@end

@interface XKEDragBtn : UIButton
@property (nonatomic, copy) NSString *posKey;
- (void)onPan:(UIPanGestureRecognizer *)g;
@end
@implementation XKEDragBtn
- (void)onPan:(UIPanGestureRecognizer *)g {
    CGPoint t = [g translationInView:[self superview]];
    [self setCenter:CGPointMake(self.center.x+t.x, self.center.y+t.y)];
    [g setTranslation:CGPointMake(0, 0) inView:[self superview]];
    if (g.state == UIGestureRecognizerStateEnded) {
        if (self.posKey) {
            [[NSUserDefaults standardUserDefaults] setObject:
             [NSString stringWithFormat:@"%0.0f,%0.0f", self.center.x, self.center.y]
             forKey:self.posKey];
            [[NSUserDefaults standardUserDefaults] synchronize];
        }
        XKEHitUpdate(self);
    }
}
@end

#pragma mark - ===== Helper（编辑框 / 新建 / 删除）=====
@interface XKEHelper : NSObject
- (void)closeEdit:(id)s;
- (void)okEdit:(id)s;
- (void)delEdit:(id)s;
- (void)maskTap:(UITapGestureRecognizer *)g;
- (void)listHeroes:(id)s;
- (void)onNewLong:(UILongPressGestureRecognizer *)g;
@property (nonatomic, strong) UITextField *tf;
@property (nonatomic, assign) int slot;
@property (nonatomic, assign) BOOL isNew;
@end
static XKEHelper *xkeHelper = nil;

@implementation XKEHelper
- (void)closeEdit:(id)s {
    [self.tf resignFirstResponder];
    [editMask removeFromSuperview];
    editMask = nil; editBox = nil;
    gHit.overlayActive = NO;     // ★ 只移除视图，不碰游戏装扮状态
}
- (void)maskTap:(UITapGestureRecognizer *)g {
    CGPoint p = [g locationInView:editMask];
    if (editBox && !XKEHitContains(p, [editBox frame])) [self closeEdit:nil];
}
- (void)okEdit:(id)s {
    NSString *v = self.tf.text ?: @"";
    if (v.length) {
        if (self.isNew) {
            int n = XKEHeroCount();
            if (n >= 12) { xkeStatus.text = @"已达上限 12 个"; [self closeEdit:nil]; return; }
            XKESetId(n, v);
            XKESetHeroCount(n + 1);
            XKEAddHeroButton(n);
            xkeStatus.text = [NSString stringWithFormat:@"已新建侠客%d", n + 1];
        } else {
            XKESetId(self.slot, v);
            UIButton *b = [xkeHeroBtns objectAtIndex:self.slot];
            [b setTitle:[NSString stringWithFormat:@"%d:%@", self.slot+1, v]
               forState:UIControlStateNormal];
            xkeStatus.text = [NSString stringWithFormat:@"侠客%d 已设ID", self.slot + 1];
        }
    }
    [self closeEdit:nil];
}
- (void)delEdit:(id)s {
    int n = XKEHeroCount();
    if (self.slot < 3 || self.slot >= n) { [self closeEdit:nil]; return; }
    UIButton *b = [xkeHeroBtns objectAtIndex:self.slot];
    [b removeFromSuperview];
    [xkeHeroBtns removeObjectAtIndex:self.slot];
    // 后面的 slot 全部前移一位，ID/位置也跟着挪
    for (int i = self.slot; i < n - 1; i++) {
        NSString *sid = [[NSUserDefaults standardUserDefaults]
                         stringForKey:[NSString stringWithFormat:@"xke_id_%d", i+1]];
        NSString *spos = [[NSUserDefaults standardUserDefaults]
                          stringForKey:[NSString stringWithFormat:@"xke_pos_%d", i+1]];
        if (sid) XKESetId(i, sid); else
            [[NSUserDefaults standardUserDefaults] removeObjectForKey:
             [NSString stringWithFormat:@"xke_id_%d", i]];
        if (spos) {
            [[NSUserDefaults standardUserDefaults] setObject:spos
             forKey:[NSString stringWithFormat:@"xke_pos_%d", i]];
        }
        XKEHeroBtn *hb = [xkeHeroBtns objectAtIndex:i];
        hb.slot = i;
        int64_t hid = XKEGetId(i);
        [hb setTitle:hid ? [NSString stringWithFormat:@"%d:%lld", i+1, (long long)hid] :
                          [NSString stringWithFormat:@"侠客%d\n填ID", i+1]
            forState:UIControlStateNormal];
    }
    XKESetHeroCount(n - 1);
    xkeStatus.text = @"已删除该按钮";
    [self closeEdit:nil];
}
- (void)listHeroes:(id)s {
    NSString *r = XKEListHeroes();
    [UIPasteboard generalPasteboard].string = r;
    XKELog(@"列角色: %@", r.length > 300 ? [r substringToIndex:300] : r);
    xkeStatus.text = @"ID对照表已复制到剪贴板→粘贴查看";
}
- (void)onNewLong:(UILongPressGestureRecognizer *)g {
    if (g.state == UIGestureRecognizerStateBegan) XKEBuildEdit(XKEHeroCount(), YES);
}
@end

#pragma mark - ===== 输入 ID 对话框 =====
static void XKEBuildEdit(int slot, BOOL isNew) {
    if (editMask || gHit.overlayActive) return;   // 同一时刻只允许一个浮层
    xkeHelper.slot = slot; xkeHelper.isNew = isNew;
    CGRect sf = [xkeWindow bounds];
    CGFloat bw = 240, bh = isNew ? 118 : 150;
    editMask = [[UIView alloc] initWithFrame:sf];
    [editMask setBackgroundColor:[UIColor colorWithWhite:0 alpha:0.45]];
    [xkeWindow addSubview:editMask];
    gHit.overlayActive = YES;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
                                   initWithTarget:xkeHelper action:@selector(maskTap:)];
    [tap setCancelsTouchesInView:NO];   // ★ 否则会吞掉「确定/取消/删除」按钮点击
    [editMask addGestureRecognizer:tap];

    editBox = [[UIView alloc] initWithFrame:CGRectMake((sf.size.width-bw)/2,
                                                        sf.size.height*0.10, bw, bh)];
    [editBox setBackgroundColor:[UIColor colorWithRed:0.1 green:0.11 blue:0.15 alpha:0.98]];
    [[editBox layer] setCornerRadius:10];
    [[editBox layer] setBorderColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1].CGColor];
    [[editBox layer] setBorderWidth:1.2];
    [editMask addSubview:editBox];

    UILabel *lab = [[UILabel alloc] initWithFrame:CGRectMake(6,4,bw-12,20)];
    [lab setText:isNew ? [NSString stringWithFormat:@"新建侠客%d 的 ID", slot+1] :
                         [NSString stringWithFormat:@"侠客%d 的 ID", slot+1]];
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
    [xkeHelper.tf setText:isNew ? @"" : (XKEGetId(slot) ?
        [NSString stringWithFormat:@"%lld", (long long)XKEGetId(slot)] : @"")];
    [xkeHelper.tf setPlaceholder:@"int64 数字"];
    [editBox addSubview:xkeHelper.tf];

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

    // 动态新增的按钮可删除（固定 3 个不可删）
    if (!isNew && slot >= 3) {
        UIButton *del = [UIButton buttonWithType:UIButtonTypeSystem];
        [del setFrame:CGRectMake(10, bh-78, bw-20, 30)];
        [del setTitle:@"删除此按钮" forState:UIControlStateNormal];
        [del setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [del setBackgroundColor:[UIColor colorWithRed:0.65 green:0.2 blue:0.2 alpha:1]];
        [[del titleLabel] setFont:[UIFont boldSystemFontOfSize:12]];
        [del addTarget:xkeHelper action:@selector(delEdit:) forControlEvents:UIControlEventTouchUpInside];
        [editBox addSubview:del];
    }
}

#pragma mark - ===== 装扮面板 =====
@interface XKEWardrobeHelper : NSObject <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) NSArray *items;
@property (nonatomic, assign) int cat;
@property (nonatomic, strong) UITableView *table;
- (void)open:(id)s;
- (void)close:(id)s;
- (void)seg0:(id)s;
- (void)seg1:(id)s;
- (void)seg2:(id)s;
- (void)seg3:(id)s;
- (void)copySeg:(int)i;
- (void)cat0:(id)s;
- (void)cat1:(id)s;
- (void)cat2:(id)s;
- (void)rescan:(id)s;
- (void)panelTap:(UITapGestureRecognizer *)g;
@end
static XKEWardrobeHelper *xkeWardrobeHelper = nil;
static UIView *xkeWardBox = nil;

@implementation XKEWardrobeHelper
- (NSArray *)itemsForCat:(int)c {
    NSMutableArray *a = [NSMutableArray array];
    for (NSDictionary *d in xkeWardrobeAll) if ([d[@"cat"] intValue] == c) [a addObject:d];
    return a;
}
- (void)reloadCat:(int)c {
    self.cat = c; self.items = [self itemsForCat:c];
    [self.table reloadData];
    NSArray *names = @[@"外装", @"通用外装", @"武器外观/特效"];
    xkeWardrobeTitle.text = [NSString stringWithFormat:@"装扮 · %@ (%lu)",
                             names[c], (unsigned long)self.items.count];
}
- (void)open:(id)s {
    if (xkeWardrobePanel || gHit.overlayActive) return;   // 浮层互斥
    if (!xkeWardrobeAll) {
        XKELog(@"开始扫描装扮表…");
        @try { xkeWardrobeAll = XKEScanWardrobe(); }
        @catch (NSException *e) { XKELog(@"扫描异常: %@", [e reason]); xkeWardrobeAll = @[]; }
        XKELog(@"扫描到 %lu 个装扮", (unsigned long)xkeWardrobeAll.count);
    }
    CGRect sf = [xkeWindow bounds];
    CGFloat pw = 380, ph = 470;
    UIView *mask = [[UIView alloc] initWithFrame:sf];
    [mask setBackgroundColor:[UIColor colorWithWhite:0 alpha:0.55]];
    [xkeWindow addSubview:mask];
    xkeWardrobePanel = mask;
    gHit.overlayActive = YES;
    // ★ 冗余关闭 1：点面板外遮罩任意处关闭
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
                                   initWithTarget:self action:@selector(panelTap:)];
    [tap setCancelsTouchesInView:NO];   // ★ 否则会吞掉「✕关闭/还原/类别」等按钮点击
    [mask addGestureRecognizer:tap];

    xkeWardBox = [[UIView alloc] initWithFrame:CGRectMake((sf.size.width-pw)/2,
                                                           (sf.size.height-ph)/2, pw, ph)];
    [xkeWardBox setBackgroundColor:[UIColor colorWithRed:0.09 green:0.10 blue:0.14 alpha:0.98]];
    [[xkeWardBox layer] setCornerRadius:12];
    [[xkeWardBox layer] setBorderColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1].CGColor];
    [[xkeWardBox layer] setBorderWidth:1.5];
    [mask addSubview:xkeWardBox];

    // 标题 + ★ 冗余关闭 2：右上角加大高对比「✕ 关闭」
    xkeWardrobeTitle = [[UILabel alloc] initWithFrame:CGRectMake(10, 6, pw-120, 26)];
    [xkeWardrobeTitle setTextColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1]];
    [xkeWardrobeTitle setFont:[UIFont boldSystemFontOfSize:13]];
    [xkeWardBox addSubview:xkeWardrobeTitle];
    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setFrame:CGRectMake(pw-104, 4, 94, 30)];
    [close setTitle:@"✕ 关闭" forState:UIControlStateNormal];
    [close setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [close setBackgroundColor:[UIColor colorWithRed:0.75 green:0.15 blue:0.15 alpha:1]];
    [[close layer] setCornerRadius:6];
    [[close titleLabel] setFont:[UIFont boldSystemFontOfSize:13]];
    [close addTarget:self action:@selector(close:) forControlEvents:UIControlEventTouchUpInside];
    [xkeWardBox addSubview:close];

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
        [xkeWardBox addSubview:cb];
    }
    UIButton *rs = [UIButton buttonWithType:UIButtonTypeSystem];
    [rs setFrame:CGRectMake(310, 38, 60, 26)];
    [rs setTitle:@"重扫" forState:UIControlStateNormal];
    [rs setTitleColor:[UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1] forState:UIControlStateNormal];
    [[rs titleLabel] setFont:[UIFont systemFontOfSize:11]];
    [rs addTarget:self action:@selector(rescan:) forControlEvents:UIControlEventTouchUpInside];
    [xkeWardBox addSubview:rs];

    // v19：4 个分段复制按钮（数据量大，分段粘贴不丢）
    NSArray *caps2 = @[@"武器", @"特效", @"通用", @"外装"];
    SEL sels2[4] = {@selector(seg0:), @selector(seg1:), @selector(seg2:), @selector(seg3:)};
    for (int i = 0; i < 4; i++) {
        UIButton *sb = [UIButton buttonWithType:UIButtonTypeSystem];
        [sb setFrame:CGRectMake(8 + i*94, 70, 88, 26)];
        [sb setTitle:caps2[i] forState:UIControlStateNormal];
        [sb setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [sb setBackgroundColor:[UIColor colorWithRed:0.85 green:0.45 blue:0.1 alpha:1]];
        [[sb layer] setCornerRadius:6];
        [[sb titleLabel] setFont:[UIFont boldSystemFontOfSize:11]];
        [sb addTarget:self action:sels2[i] forControlEvents:UIControlEventTouchUpInside];
        [xkeWardBox addSubview:sb];
    }

    UITableView *tv = [[UITableView alloc] initWithFrame:CGRectMake(8, 102, pw-16, ph-148)
                                                    style:UITableViewStylePlain];
    [tv setBackgroundColor:[UIColor colorWithWhite:0.13 alpha:1]];
    [tv setDataSource:self]; [tv setDelegate:self]; [tv setRowHeight:34];
    [xkeWardBox addSubview:tv];
    self.table = tv;

    // ★ 冗余关闭 3：底部「返回游戏」整条
    UIButton *back = [UIButton buttonWithType:UIButtonTypeSystem];
    [back setFrame:CGRectMake(8, ph-42, pw-16, 34)];
    [back setTitle:@"返回游戏（关闭面板）" forState:UIControlStateNormal];
    [back setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [back setBackgroundColor:[UIColor colorWithRed:0.2 green:0.2 blue:0.25 alpha:1]];
    [[back layer] setCornerRadius:6];
    [[back titleLabel] setFont:[UIFont boldSystemFontOfSize:12]];
    [back addTarget:self action:@selector(close:) forControlEvents:UIControlEventTouchUpInside];
    [xkeWardBox addSubview:back];

    [self reloadCat:0];
    xkeStatus.text = @"装扮面板已打开";
}
- (void)close:(id)s {
    // ★ 只移除视图，不碰游戏装扮状态（否则会被误判成"试穿没生效"）
    [xkeWardrobePanel removeFromSuperview];
    xkeWardrobePanel = nil; xkeWardBox = nil;
    xkeWardrobeTitle = nil; self.table = nil;
    gHit.overlayActive = NO;
    xkeStatus.text = @"装扮面板已关闭";
}
- (void)panelTap:(UITapGestureRecognizer *)g {
    CGPoint p = [g locationInView:xkeWardrobePanel];
    if (xkeWardBox && !XKEHitContains(p, [xkeWardBox frame])) [self close:nil];
}
- (void)copySeg:(int)i {
    if (!xkeProbeSegs) {
        @try { XKEProbeWardrobe2(); }
        @catch (NSException *e) { XKELog(@"探测异常: %@", [e reason]); }
    }
    if (!xkeProbeSegs || i >= (int)xkeProbeSegs.count) { xkeStatus.text = @"探测失败"; return; }
    NSString *r = xkeProbeSegs[i];
    [UIPasteboard generalPasteboard].string = r;
    XKELog(@"复制段%d %lu 字", i, (unsigned long)r.length);
    xkeStatus.text = [NSString stringWithFormat:@"第%d段已复制(%lu字)→粘贴发我",
                      i+1, (unsigned long)r.length];
}
- (void)seg0:(id)s { [self copySeg:0]; }
- (void)seg1:(id)s { [self copySeg:1]; }
- (void)seg2:(id)s { [self copySeg:2]; }
- (void)seg3:(id)s { [self copySeg:3]; }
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
    c.detailTextLabel.text = fx ? [NSString stringWithFormat:@"特效Fx=%d · 点此本地试穿", fx] : @"点此本地试穿";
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
    xkeStatus.text = [NSString stringWithFormat:@"已本地试穿 %d（别人看不到）", iid];
}
@end

#pragma mark - ===== 构建 UI =====
static void XKERebuildHitTable(void) {
    NSMutableArray *views = [NSMutableArray array];
    if (xkeHeroBtns) [views addObjectsFromArray:xkeHeroBtns];
    if (xkeNewBtn)  [views addObject:xkeNewBtn];
    if (xkeListBtn) [views addObject:xkeListBtn];
    if (xkeWardBtn) [views addObject:xkeWardBtn];
    XKEHitRebuild(views);
}
static void XKEAddHeroButton(int slot) {
    CGSize ls = [xkePass bounds].size;
    CGFloat sz = 42;
    XKEHeroBtn *b = [XKEHeroBtn buttonWithType:UIButtonTypeCustom];
    [b setFrame:CGRectMake(0,0,sz,sz)]; [b setSlot:slot];
    CGPoint c = CGPointMake(ls.width - 55 - slot*52, 90 + slot*56);
    NSString *ps = [[NSUserDefaults standardUserDefaults]
                    stringForKey:[NSString stringWithFormat:@"xke_pos_%d", slot]];
    if (ps) {
        NSArray *a = [ps componentsSeparatedByString:@","];
        if (a.count == 2) c = CGPointMake([a[0] floatValue], [a[1] floatValue]);
    }
    c.x = MAX(sz/2, MIN(c.x, ls.width-sz/2));
    c.y = MAX(sz/2, MIN(c.y, ls.height-sz/2));
    [b setCenter:c];
    int64_t hid = XKEGetId(slot);
    [b setTitle:hid ? [NSString stringWithFormat:@"%d:%lld", slot+1, (long long)hid] :
                      [NSString stringWithFormat:@"侠客%d\n填ID", slot+1]
       forState:UIControlStateNormal];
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
    [xkePass addSubview:b];
    while ([xkeHeroBtns count] <= slot) [xkeHeroBtns addObject:[NSNull null]];
    [xkeHeroBtns replaceObjectAtIndex:slot withObject:b];
    XKERebuildHitTable();
}

static void XKEBuildUI(void) {
    if (xkeWindow) return;
    if (!xkeHelper) xkeHelper = [[XKEHelper alloc] init];
    if (!xkeWardrobeHelper) xkeWardrobeHelper = [[XKEWardrobeHelper alloc] init];
    CGSize ls = XKERealSizeLocal();
    UIWindowScene *scene = XKERealSceneLocal();
    CGRect realBounds = CGRectMake(0, 0, ls.width, ls.height);
    if (scene) xkeWindow = [[XKEWindow alloc] initWithWindowScene:scene];
    else xkeWindow = [[XKEWindow alloc] initWithFrame:realBounds];
    [xkeWindow setFrame:realBounds];
    [xkeWindow setWindowLevel:UIWindowLevelAlert + 500];
    [xkeWindow setBackgroundColor:[UIColor clearColor]];
    [xkeWindow setUserInteractionEnabled:YES];
    xkePass = [[UIView alloc] initWithFrame:realBounds];
    [xkePass setBackgroundColor:[UIColor clearColor]];
    [xkePass setUserInteractionEnabled:YES];
    [xkeWindow addSubview:xkePass];

    xkeHeroBtns = [NSMutableArray array];
    int n = XKEHeroCount();
    for (int i = 0; i < n; i++) XKEAddHeroButton(i);

    // 「新建」按钮（长按动态添加）
    xkeNewBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    [xkeNewBtn setFrame:CGRectMake(ls.width - 55 - n*52, 90 + n*56, 42, 42)];
    [xkeNewBtn setTitle:@"＋新建" forState:UIControlStateNormal];
    [xkeNewBtn setTitleColor:[UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1] forState:UIControlStateNormal];
    [xkeNewBtn setBackgroundColor:[UIColor colorWithWhite:0.15 alpha:0.85]];
    [[xkeNewBtn layer] setCornerRadius:8];
    [[xkeNewBtn layer] setBorderColor:[UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1].CGColor];
    [[xkeNewBtn layer] setBorderWidth:1];
    [[xkeNewBtn titleLabel] setFont:[UIFont boldSystemFontOfSize:9]];
    UILongPressGestureRecognizer *nlp = [[UILongPressGestureRecognizer alloc]
                                         initWithTarget:xkeHelper action:@selector(onNewLong:)];
    [nlp setMinimumPressDuration:0.7];
    [xkeNewBtn addGestureRecognizer:nlp];
    [xkePass addSubview:xkeNewBtn];

    // 「ID对照表」按钮（可拖动）+ 绿字挂到它下方联动
    CGFloat lw = 120, lh = 28;
    CGPoint lc = CGPointMake(ls.width*0.50, ls.height*0.033);
    NSString *lps = [[NSUserDefaults standardUserDefaults] stringForKey:@"xke_list_pos"];
    if (lps) {
        NSArray *a = [lps componentsSeparatedByString:@","];
        if (a.count == 2) lc = CGPointMake([a[0] floatValue], [a[1] floatValue]);
    }
    lc.x = MAX(lw/2, MIN(lc.x, ls.width-lw/2));
    lc.y = MAX(lh/2, MIN(lc.y, ls.height-lh/2));
    xkeListBtn = [XKEDragBtn buttonWithType:UIButtonTypeCustom];
    [xkeListBtn setFrame:CGRectMake(0,0,lw,lh)];
    [xkeListBtn setCenter:lc];
    [(XKEDragBtn *)xkeListBtn setPosKey:@"xke_list_pos"];
    [xkeListBtn setTitle:@"ID对照表" forState:UIControlStateNormal];
    [xkeListBtn setTitleColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1] forState:UIControlStateNormal];
    [xkeListBtn setBackgroundColor:[UIColor colorWithWhite:0.15 alpha:0.8]];
    [[xkeListBtn layer] setCornerRadius:6];
    [[xkeListBtn titleLabel] setFont:[UIFont boldSystemFontOfSize:10]];
    [xkeListBtn addTarget:xkeHelper action:@selector(listHeroes:) forControlEvents:UIControlEventTouchUpInside];
    [xkeListBtn addGestureRecognizer:[[UIPanGestureRecognizer alloc]
                                      initWithTarget:xkeListBtn action:@selector(onPan:)]];
    // ★ 绿字作为按钮子视图，永远贴着按钮下方；禁用交互，不参与命中表
    xkeHintLabel = [[UILabel alloc] initWithFrame:CGRectMake(-20, lh, lw+40, 18)];
    [xkeHintLabel setText:@"长按填ID / 点按切换"];
    [xkeHintLabel setTextColor:[UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1]];
    [xkeHintLabel setFont:[UIFont systemFontOfSize:9]];
    [xkeHintLabel setTextAlignment:NSTextAlignmentCenter];
    [xkeHintLabel setUserInteractionEnabled:NO];
    [xkeListBtn addSubview:xkeHintLabel];
    [xkePass addSubview:xkeListBtn];

    // 「装扮」按钮
    xkeWardBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    [xkeWardBtn setFrame:CGRectMake(lc.x - 90 - lw/2, lc.y - lh/2, 84, lh)];
    [xkeWardBtn setTitle:@"装扮" forState:UIControlStateNormal];
    [xkeWardBtn setTitleColor:[UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1] forState:UIControlStateNormal];
    [xkeWardBtn setBackgroundColor:[UIColor colorWithWhite:0.15 alpha:0.8]];
    [[xkeWardBtn layer] setCornerRadius:6];
    [[xkeWardBtn titleLabel] setFont:[UIFont boldSystemFontOfSize:11]];
    [xkeWardBtn addTarget:xkeWardrobeHelper action:@selector(open:) forControlEvents:UIControlEventTouchUpInside];
    [xkePass addSubview:xkeWardBtn];

    // 状态提示（显示动态操作结果，不与绿字重复）
    xkeStatus = [[UILabel alloc] initWithFrame:CGRectMake(10, ls.height*0.14, ls.width-20, 20)];
    [xkeStatus setText:@""];
    [xkeStatus setTextColor:[UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1]];
    [xkeStatus setFont:[UIFont systemFontOfSize:9]];
    [xkeStatus setTextAlignment:NSTextAlignmentCenter];
    [xkeStatus setUserInteractionEnabled:NO];
    [xkePass addSubview:xkeStatus];

    XKERebuildHitTable();
    [xkeWindow setHidden:NO];
    XKELog(@"v19 探测版 UI 创建, base=0x%lx 按钮数=%d", (unsigned long)XKEBase(), n);
}

#pragma mark - ===== 坐标空间辅助（放在最后，供 XKEBuildUI 用）=====
static CGSize XKERealSizeLocal(void) {
    UIWindowScene *scene = nil;
    if (@available(iOS 13.0, *)) {
        for (UIScene *s in [[UIApplication sharedApplication] connectedScenes])
            if ([s isKindOfClass:[UIWindowScene class]]) { scene = (UIWindowScene *)s; break; }
    }
    if (@available(iOS 13.0, *)) {
        return scene ? scene.coordinateSpace.bounds.size : [UIScreen mainScreen].bounds.size;
    }
    return [UIScreen mainScreen].bounds.size;
}
static UIWindowScene *XKERealSceneLocal(void) {
    if (@available(iOS 13.0, *)) {
        for (UIScene *s in [[UIApplication sharedApplication] connectedScenes])
            if ([s isKindOfClass:[UIWindowScene class]]) return (UIWindowScene *)s;
    }
    return nil;
}

#pragma mark - ===== 入口 =====
__attribute__((constructor)) static void XKEInit(void) {
    XKELog(@"=== XKE v19 探测版注入 ===");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3*NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        @try { XKEBuildUI(); }
        @catch (NSException *e) { XKELog(@"异常: %@", [e reason]); }
    });
}
