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
static const uintptr_t RVA_GET_PORTRAIT_BY_EX = 0x425F014;   // Lua2CSData.GetPortraitIDByExteriorID(int)
static const uintptr_t RVA_RUN_LUA_STRING     = 0x3ED2DD4;   // AutoRunAction.RunLuaString(string)
static const uintptr_t RVA_LUA_GET_INSTANCE   = 0x41B2F18;   // Lua.get_Instance()
// v159：JX3MAuto.AutoFight（游戏官方自动战斗，_skillButtons=当前装备技能栏）
static const uintptr_t RVA_AF_GET_INSTANCE = 0x3ECA794;   // AutoFight.get_Instance()
static const uintptr_t RVA_AF_CAST_SKILL   = 0x3ECB5BC;   // AutoFight.CastSkill() 私有
static const uintptr_t RVA_AF_SELECT_SKILL = 0x3ECB9A0;   // AutoFight.SelectSkill() 私有
#define AF_SKILLBUTTONS  0x10   // AutoFight._skillButtons (SkillButton[])
#define AF_AUTOfightFLAG 0x8    // static bool _autoFight
#define SB_SKILLTYPE     0x38   // SkillButton.skillType
#define SB_CASTCOUNT     0x30   // SkillButton.castCount
#define SB_ONCLICK       0x34   // SkillButton.onClick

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
// 命名/显示辅助（定义在探测段，先声明）
static NSString *XKEForceName(int f);
static NSString *XKEWeaponType(NSString *res);
static NSString *XKEGeneralName(NSString *py);
static NSString *XKEBodyType(NSString *modelName);
static NSString *XKEStr(void *vo, int off);

static void XKELog(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap]; va_end(ap);
    static double t0 = 0;
    double now = CFAbsoluteTimeGetCurrent();
    if (t0 == 0) t0 = now;
    NSString *line = [NSString stringWithFormat:@"[%7.2f] %@", now - t0, s];
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/xke_switcher.log"];
    FILE *f = fopen([p fileSystemRepresentation], "a");
    if (f) { fprintf(f, "%s\n", [line UTF8String]); fclose(f); }
    NSLog(@"[XKE] %@", line);
}

// IL2CPP System.String: klass(8)+monitor(8)+length(4)+UTF16(@0x14)
static NSString *XKEReadStr(void *p) {
    if (!p) return nil;
    uintptr_t a = (uintptr_t)p;
    if (a < 0x100000000ULL || (a & 0x7)) return nil;
    int32_t len = *(int32_t *)((uint8_t *)p + 0x10);
    if (len <= 0 || len > 8192) return nil;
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
// 依据探测数据为每条装扮生成显示名、分组键、组内排序键
static NSDictionary *XKEDecorateItem(int cat, int32_t id, void *vo) {
    NSString *name = nil, *group = nil, *sub = nil;
    int sortKey = id;
    if (cat == 0) {           // 外装：中文名 + 侠客 + 款号
        name = XKEReadStr(*(void **)((uint8_t *)vo + 0x20)) ?: [NSString stringWithFormat:@"外装%d", id];
        int fid = *(int32_t *)((uint8_t *)vo + 0x28);
        int idx = *(int32_t *)((uint8_t *)vo + 0x2C);
        int fx  = *(int32_t *)((uint8_t *)vo + 0xEC);
        int suit= *(int32_t *)((uint8_t *)vo + 0xF0);
        group = [NSString stringWithFormat:@"%d %@", fid, XKEForceName(fid)];
        sub = [NSString stringWithFormat:@"款%d", idx];
        if (fx) sub = [sub stringByAppendingFormat:@" Fx%d", fx];
        if (suit) sub = [sub stringByAppendingFormat:@" Suit%d", suit];
        sortKey = idx * 1000 + id;
    } else if (cat == 1) {    // 通用：月/日/萝 + 中文款名 + 款号 + 变体
        NSString *py = XKEReadStr(*(void **)((uint8_t *)vo + 0x20)) ?: @"-";
        NSString *mn = XKEReadStr(*(void **)((uint8_t *)vo + 0x30)) ?: @"-";
        NSString *bt = XKEBodyType(mn);
        int idx = *(int32_t *)((uint8_t *)vo + 0x48);
        group = bt;
        name = XKEGeneralName(py);
        sub = @"";   // ★ v119：成衣去掉"款N"副标题
        sortKey = idx * 1000 + id;
    } else {                  // 武器：侠客中文名 + 武器类型 + 款号 + 价格
        void *arr = *(void **)((uint8_t *)vo + 0x20);
        int fid = 0;
        if (XKEValidPtr(arr)) {
            uint64_t len = *(uint64_t *)((uint8_t *)arr + 0x18);
            if (len > 0) fid = *(int32_t *)((uint8_t *)arr + 0x20);
        }
        NSString *res = XKEStr(vo, 0x28);
        if ([res isEqualToString:@"-"]) res = XKEStr(vo, 0x30);
        if ([res isEqualToString:@"-"]) res = XKEStr(vo, 0x40);
        if ([res isEqualToString:@"-"]) res = XKEStr(vo, 0x50);
        NSString *wt = XKEWeaponType(res) ?: @"武器";
        int price = *(int32_t *)((uint8_t *)vo + 0x58);
        NSString *tier = price >= 888 ? @"888" : (price >= 288 ? @"288" : @"基础");
        NSString *num = @"";
        NSArray *parts = [res componentsSeparatedByString:@"_"];
        NSString *tail = parts.lastObject;
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"([0-9]{1,2})" options:0 error:nil];
        NSTextCheckingResult *mr = [re firstMatchInString:tail options:0 range:NSMakeRange(0, tail.length)];
        if (mr) num = [tail substringWithRange:mr.range];
        group = fid ? [NSString stringWithFormat:@"%d %@", fid, XKEForceName(fid)] : @"其他";
        name = [NSString stringWithFormat:@"%@·%@", XKEForceName(fid), wt];
        sub = [NSString stringWithFormat:@"款%@ %@", num.length ? num : @"1", tier];
        sortKey = id;
    }
    return @{@"id":@(id), @"name":name, @"group":group, @"sub":sub,
             @"cat":@(cat), @"sort":@(sortKey)};
}

#define WARDROBE_SCAN_MAX 6000
static NSArray *XKEScanWardrobe(void) {
    NSMutableArray *out = [NSMutableArray array];
    XKEFnVoById getEx  = (XKEFnVoById)(XKEBase() + RVA_GET_EXTERIOR_VO);
    XKEFnVoById getGen = (XKEFnVoById)(XKEBase() + RVA_GET_GENERAL_VO);
    XKEFnVoById getWp  = (XKEFnVoById)(XKEBase() + RVA_GET_WEAPON_VO);
    struct { XKEFnVoById fn; int cat; } kinds[] = {
        {getEx, 0}, {getGen, 1}, {getWp, 2},
    };
    for (int k = 0; k < 3; k++) {
        int maxId = (kinds[k].cat == 2) ? 100000 : WARDROBE_SCAN_MAX;  // 武器扩大找橙武/超武
        int hits = 0;
        for (int32_t id = 1; id <= maxId; id++) {
            void *vo = kinds[k].fn(id, NULL);
            if (!XKEValidPtr(vo)) continue;
            if (*(int32_t *)((uint8_t *)vo + EX_VO_ID) != id) continue;
            [out addObject:XKEDecorateItem(kinds[k].cat, id, vo)];
            if (++hits >= 1000) break;   // 安全阀
        }
        XKELog(@"扫描 cat=%d max=%d 命中=%d", kinds[k].cat, maxId, hits);
    }
    return out;
}
static void XKEApplyWardrobe(int cat, int32_t itemId) {
    if (cat == 0)      ((XKEFnFitInt)(XKEBase()+RVA_FIT_EXTERIOR))(itemId, NULL);
    else if (cat == 1) ((XKEFnFitInt)(XKEBase()+RVA_FIT_GENERAL))(itemId, NULL);
    else if (cat == 2) ((XKEFnFitInt)(XKEBase()+RVA_FIT_WEAPON))(itemId, NULL);
    XKELog(@"本地试穿 cat=%d id=%d", cat, itemId);
}
#pragma mark - ===== Lua 执行（V22 验证版）=====
typedef void *(*XKEFnRunLua)(void *, const void *);
// 拿 System_String 的 Il2CppClass*：从外装 Vo 的 _Name 字符串对象读 +0x00
static void *XKEStringKlass(void) {
    XKEFnVoById get = (XKEFnVoById)(XKEBase() + RVA_GET_EXTERIOR_VO);
    void *vo = get(1, NULL);
    if (!XKEValidPtr(vo)) return NULL;
    void *so = *(void **)((uint8_t *)vo + 0x20);   // _Name
    if (!XKEValidPtr(so)) return NULL;
    return *(void **)so;                            // klass @0x00
}
// 手工拼 Il2CppString：klass(8)+monitor(8)+length(4)+UTF16 chars(@0x14)
static void *XKEMakeIl2CppString(void *klass, NSString *text) {
    NSUInteger n = text.length;
    uint8_t *p = (uint8_t *)calloc(1, 16 + 4 + (n + 1) * 2);
    *(void **)(p) = klass;
    *(int32_t *)(p + 0x10) = (int32_t)n;
    unichar *buf = (unichar *)(p + 0x14);
    [text getCharacters:buf range:NSMakeRange(0, n)];
    buf[n] = 0;
    return p;
}
// 在游戏主 Lua VM 里执行一段代码；返回 IL2CPP 对象（不 free，避免悬垂）
static void *XKERunLua(NSString *code) {
    void *klass = XKEStringKlass();
    if (!klass) return NULL;
    void *str = XKEMakeIl2CppString(klass, code);
    XKEFnRunLua f = (XKEFnRunLua)(XKEBase() + RVA_RUN_LUA_STRING);
    return f(str, NULL);   // 静态方法隐藏 MethodInfo*
}

#pragma mark - ===== 连招状态（v187：旧 v159 引擎已清理，只留新引擎共用状态）=====
static int   gXKEComboGen     = 0;   // 代际号：开始/停止都 ++
static BOOL  gXKEComboRunning = NO;

// 读回 XKERunLua 返回的字符串（IL2CPP System.String @0x14 UTF16）
static NSString *XKELuaStr(NSString *code) {
    void *rv = XKERunLua(code);
    if (!XKEValidPtr(rv)) return nil;
    // v159：校验 isa 是否为 System.String，非字符串一律不读，避免把 C# 对象当字符串读导致越界崩溃
    void *strKlass = XKEStringKlass();
    if (strKlass && *(void **)rv != strKlass) return nil;
    int32_t len = *(int32_t *)((uint8_t *)rv + 0x10);
    if (len <= 0 || len > 8192) return nil;
    @try { return [NSString stringWithCharacters:(const unichar *)((uint8_t *)rv + 0x14)
                                          length:(NSUInteger)len]; }
    @catch (NSException *e) { return nil; }
}
static int gXKEFxGen = 0;
static NSArray *XKEPersistentTemplates(void) {
    return @[@15270,@15515,@15526,@18562,@19548,@12583,@14544,@14546,@16944,
             @20509,@22068,@22087,@22205,@11349,@11354,@11355,@11356,
             @12520,@13245,@13709,@13717,@14218,@19609,@20220,@20251,
             @21319,@21578,@21594,@22064,@22986,@23010,@22932,@22628,
             @22352];
}
static void XKEFxRefreshTick(int gen, int iid, int n) {
    if (gen != gXKEFxGen || n <= 0) return;
    NSString *diag = @"";
    @try {
        NSString *d = XKEReadStr(XKERunLua(
          @"return 'dwID='..tostring(KScene and KScene.dwID or 'NA')..'|battle='..tostring(IsInUIBattleScene and IsInUIBattleScene())"));
        if (d) diag = d;
    } @catch (NSException *e) {}
    NSString *lua = [NSString stringWithFormat:
      @"local tp={%@} local id=%d local hit={} "
       "for _,t in ipairs(tp) do "
       "local a,so=pcall(function() return Scene.GetSceneObjectByTemplateID(t) end) "
       "if a and so then "
       "pcall(function() so:UpdateWeaponTrackRepresent(id) end) "
       "pcall(function() so:UpdateWeaponRepresent(id) end) "
       "hit[#hit+1]=tostring(t) "
       "end end return table.concat(hit,',')",
      [XKEPersistentTemplates() componentsJoinedByString:@","], iid];
    @try {
        void *rv = XKERunLua(lua);
        NSString *rs = XKEReadStr(rv);
        if (rs && rs.length) XKELog(@"刷物件 gen=%d n=%d %@ hit=%@", gen, n, diag, rs);
    } @catch (NSException *e) { XKELog(@"刷物件异常: %@", [e reason]); }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        XKEFxRefreshTick(gen, iid, n - 1);
    });
}

// ★ v159：直接改 WeaponRepresentTableVo.FxIndex（堆上对象，不碰 __TEXT、不抢时机）
//   dump.cs:762743 <FxIndex>k__BackingField @0x88；WP_VO_FX 已定义
// ★ v186：改写 WeaponRepresentTableVo.FxIndex。
//   原来只扫 1..60 段；叶英等侠客的 weaponRepresentID 在 100 万段(1000033)，
//   必须把队长当前 weaponRepresentID 对应的段也纳入改写，否则读到 FxIndex=0 → 普通特效。
static void XKENativeSetFxIndex(int fxval) {
    XKEFnVoById getWp = (XKEFnVoById)(XKEBase() + RVA_GET_WEAPON_VO);
    int changed = 0;
    NSString *wid = XKEReadStr(XKERunLua(
      @"local a,cp=pcall(function() return UserData.GetLocalCaptainCardPlayer() end) if a and cp then local b,x=pcall(function() return cp.weaponRepresentID end) return tostring(b and x or 'NA') end return 'NA'"));
    XKELog(@"v186 队长武器ID=%@ 目标FxIndex=%d", wid ?: @"NA", fxval);
    // 1..60 段
    for (int32_t id = 1; id <= 60; id++) {
        uint8_t *vo = (uint8_t *)getWp(id, NULL);
        if (!XKEValidPtr(vo)) continue;
        int32_t *fx = (int32_t *)(vo + WP_VO_FX);
        if (*fx != fxval) { *fx = fxval; changed++; }
    }
    // ★ v186：队长当前 weaponRepresentID 相关段（含 100000/200000/1000000/2000000 段）
    int wrep = (wid && ![wid isEqualToString:@"NA"]) ? [wid intValue] : 0;
    if (wrep > 0) {
        int base = wrep % 100000;
        NSMutableSet *cand = [NSMutableSet set];
        int ids[] = { base, 100000 + base, 200000 + base, wrep,
                      100000 + wrep, 200000 + wrep, 1000000 + base, 2000000 + base };
        for (int i = 0; i < 8; i++) if (ids[i] > 0) [cand addObject:@(ids[i])];
        for (NSNumber *num in cand) {
            int32_t id = [num intValue];
            uint8_t *vo = (uint8_t *)getWp(id, NULL);
            if (!XKEValidPtr(vo)) continue;
            int32_t *fx = (int32_t *)(vo + WP_VO_FX);
            if (*fx != fxval) { *fx = fxval; changed++; }
        }
    }
    XKELog(@"v186 已改 FxIndex=%d 的 Vo 数=%d（wrep=%d）", fxval, changed, wrep);
}

#pragma mark - ===== v186 装扮预设 + 剪贴板分享 =====
static NSString *kXKEWdCurExt  = @"xke_wd_cur_ext";
static NSString *kXKEWdCurGen  = @"xke_wd_cur_gen";
static NSString *kXKEWdCurWp   = @"xke_wd_cur_wp";
static NSString *kXKEWdCurSwEx = @"xke_wd_cur_sw_ex";
static NSString *kXKEWdCurSwFx = @"xke_wd_cur_sw_fx";
static NSString *kXKEWdPresets = @"xke_wd_presets";
static UIView *xkePresetPanel = nil;
static UIScrollView *xkePresetScroll = nil;
static UITextField *xkePresetNameTf = nil;

static NSArray *XKEWdPresetList(void) {
    NSArray *a = [[NSUserDefaults standardUserDefaults] arrayForKey:kXKEWdPresets];
    return a ?: @[];
}
static void XKEWdPresetSave(NSArray *a) {
    [[NSUserDefaults standardUserDefaults] setObject:a forKey:kXKEWdPresets];
    [[NSUserDefaults standardUserDefaults] synchronize];
}
static NSDictionary *XKEWdCurrent(void) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    return @{ @"ext": @([ud integerForKey:kXKEWdCurExt]),
              @"gen": @([ud integerForKey:kXKEWdCurGen]),
              @"wp": @([ud integerForKey:kXKEWdCurWp]),
              @"sw_ex": @([ud integerForKey:kXKEWdCurSwEx]),
              @"sw_fx": @([ud integerForKey:kXKEWdCurSwFx]) };
}
static void XKEApplySuperEx(int32_t iid) {
    NSString *lua = [NSString stringWithFormat:
      @"FitOnData.MainCharacterFitOnWeaponRepresent(%d); UIHelper.PushEvent(UIEventType.ChangeWeaponRepresent,0,0); return 'EX'", iid];
    @try { XKERunLua(lua); } @catch (NSException *e) { XKELog(@"超武外观异常: %@", [e reason]); }
}
static void XKEApplySuperFx(int32_t iid) {
    int fxval = (iid >= 200000) ? 2 : 1;
    @try { XKENativeSetFxIndex(fxval); } @catch (NSException *e) { XKELog(@"特效Fx异常: %@", [e reason]); }
    NSString *lua = [NSString stringWithFormat:
      @"local log={} "
       "local ok=pcall(function() "
       "FitOnData.MainCharacterFitOnWeaponTrackRepresent(%d) "
       "if Lua2CS and Lua2CS.MainCharacterFitOnWeaponTrackRepresent then pcall(function() Lua2CS.MainCharacterFitOnWeaponTrackRepresent(%d) end) end "
       "local a,cp=pcall(function() return UserData.GetLocalCaptainCardPlayer() end) "
       "if a and cp then pcall(function() cp.UpdateAniTrack(%d) end) end "
       "UIHelper.PushEvent(UIEventType.ChangeWeaponTrackRepresent,0,0) "
       "end) return tostring(ok)", iid,iid,iid];
    @try { XKERunLua(lua); } @catch (NSException *e) { XKELog(@"超武特效异常: %@", [e reason]); }
    gXKEFxGen++;
    XKEFxRefreshTick(gXKEFxGen, iid, 60);
}
// v187：五项之间各留 150ms，避免连续调用互相覆盖
static void XKEWdApplyPreset(NSDictionary *p) {
    int ext = [p[@"ext"] intValue], gen = [p[@"gen"] intValue], wp = [p[@"wp"] intValue];
    int sex = [p[@"sw_ex"] intValue], sfx = [p[@"sw_fx"] intValue];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 0),
                   dispatch_get_main_queue(), ^{ if (ext > 0) @try { XKEApplyWardrobe(0, ext); } @catch (NSException *e) {} });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ if (gen > 0) @try { XKEApplyWardrobe(1, gen); } @catch (NSException *e) {} });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.30 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ if (wp > 0) @try { XKEApplyWardrobe(2, wp); } @catch (NSException *e) {} });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ if (sex > 0) @try { XKEApplySuperEx(sex); } @catch (NSException *e) {} });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.60 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ if (sfx > 0) @try { XKEApplySuperFx(sfx); } @catch (NSException *e) {} });
    XKELog(@"预设切换: ext=%d gen=%d wp=%d sw_ex=%d sw_fx=%d", ext, gen, wp, sex, sfx);
}

// ===== v187b：恢复装扮名称映射（XKEDecorateItem / 成衣名 仍需要）=====
// PLAYER_FORCE_ID -> 中文（dump.cs TypeDefIndex 8714）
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
      @47:@"阿幼朵",@48:@"卡卢比",@49:@"小邪子",@50:@"方乾",@999:@"通用"};
    NSString *n = m[@(f)];
    return n ?: [NSString stringWithFormat:@"F%d", f];
}
static NSString *XKEStr(void *vo, int off) {
    return XKEReadStr(*(void **)((uint8_t *)vo + off)) ?: @"-";
}
static NSString *XKEBodyType(NSString *modelName) {
    if ([modelName hasPrefix:@"Body_F3_"]) return @"萝";
    if ([modelName hasPrefix:@"Body_F_"])  return @"月";
    if ([modelName hasPrefix:@"Body_M_"])  return @"日";
    return @"?";
}
// 武器类型拼音 -> 中文（从 RH/LH/Orn/Pet 资源名里提取）
static NSString *XKEWeaponType(NSString *res) {
    static NSDictionary *m = nil;
    if (!m) m = @{
      @"Jian":@"剑", @"JianQiao":@"剑鞘", @"Qiang":@"枪", @"ShanZi":@"扇",
      @"Bi":@"笔", @"ChanZhang":@"禅杖", @"QuanTao":@"拳套", @"ShuQin":@"琴",
      @"San":@"伞", @"Dao":@"刀", @"WanDao":@"弯刀", @"Diao":@"雕",
      @"FoZhu":@"佛珠", @"Deng":@"灯", @"FaZhang":@"法杖", @"WanOu":@"玩偶",
      @"FuChen":@"拂尘", @"Gong":@"弓", @"ZhenNang":@"针囊", @"DiZi":@"笛",
      @"Shu":@"书", @"Fu":@"符", @"horse":@"坐骑", @"Pet":@"宠物"};
    if (!res || [res isEqualToString:@"-"]) return nil;
    NSArray *parts = [res componentsSeparatedByString:@"_"];
    NSString *tail = parts.lastObject;
    NSString *key = [[tail componentsSeparatedByCharactersInSet:
        [NSCharacterSet decimalDigitCharacterSet]] firstObject];
    for (NSString *k in @[@"JianQiao",@"ChanZhang",@"QuanTao",@"ShuQin",@"ShanZi",@"WanDao",@"WanOu",@"FuChen",@"FaZhang",@"ZhenNang",@"FoZhu",@"Jian",@"Qiang",@"Bi",@"San",@"Dao",@"Diao",@"Deng",@"Gong",@"DiZi",@"Shu",@"Fu"]) {
        if ([tail hasPrefix:k]) return m[k];
    }
    return m[key] ?: nil;
}
// ★ v116：成衣"第N套"改为具体套装名（用户给定顺序 + 截图识别补齐）
static NSArray *XKEChengYiNames(void) {
    return @[@"红楼", @"金雪", @"蓝田", @"墨韵", @"妃栖", @"茶秋", @"绀棠", @"藏莲",
             @"绝雅", @"盛棠", @"漫罗", @"桥夭", @"雀羽", @"湘忆", @"晓雾", @"篝夜",
             @"金乌", @"长霄", @"唐宫", @"求凰", @"望阙", @"浣溪", @"芙宴", @"桃筏",
             @"满堂星", @"挽宸", @"乘烛", @"倾梦", @"醉歌", @"蟠卧-风啸", @"投鞭",
             @"鹤唳", @"断流",
             // ↓ 截图识别补齐（系列后续套）
             @"赤景", @"剖灯", @"烟墨", @"孤离", @"春杏", @"霜枫", @"欢喜", @"燕然",
             @"昭华", @"沉璧", @"楚天", @"涧生", @"流金", @"夜行", @"燎原", @"子星",
             @"浮白", @"野兰", @"夏蕊", @"静影", @"遴挑", @"歌乐", @"秦霞", @"云阙",
             @"洗铅", @"曲水", @"破茧", @"孤云", @"安秋", @"知古", @"轻尘"];
}
// 通用外装拼音款名 -> 中文（高置信；其余保留拼音）
static NSString *XKEGeneralName(NSString *py) {
    static NSDictionary *m = nil;
    if (!m) m = @{
      @"ZhanYeBai":@"夜斩白", @"LuoMuTao":@"罗姆", @"CangHaiJian":@"沧海间",
      @"CaiYunGui":@"彩云归", @"MoYunQingSui":@"墨韵", @"ZhiXian":@"纸仙鹤",
      @"TangFeng":@"唐宫", @"QingLuo":@"蔓萝",
      @"YeSa":@"踏宵客", @"FeiTian":@"煌天", @"TuNian":@"桂宫染",
      @"QiXi":@"绝雅", @"WuDu":@"湘忆", @"HongYiJiao":@"满堂星",
      @"XianDai":@"蟠卧", @"XinNian":@"啸人间", @"XiYangYang":@"春寒",
      @"HuiTaiLang":@"狼烟", @"YanZi":@"衔竹",
      @"QingLong":@"苍溟", @"TanLing":@"非烟"};
    NSString *n = m[py];
    return n ?: py;
}

#pragma mark - ===== 全局 UI 状态 =====
// ★ v187：抽屉式 UI —— 主屏只留 侠客按钮 + ☰功能抽屉 + 已固定的功能按钮
static UIButton *xkeComboBtn = nil;      // ▶连招 / ■停止（固定到主屏时）
static UIButton *xkeDrawerBtn = nil;     // ☰ 功能抽屉
static NSMutableArray *xkePinnedBtns = nil;
static UIView *xkeDrawerMask = nil;
static UIView *xkeDrawerBox = nil;
static NSArray *XKEDrawerItems(void);
static NSArray *XKEPinKeys(void);
static void XKEPinKeysSet(NSArray *a);
static int XKEPinItemIndex(NSString *key);
static void XKEOpenDrawer(void);
static void XKECloseDrawer(void);
static void XKEBuildComboSel(void);
static void XKEBuildComboRename(int kind);
static void XKEComboSelClose(void);
static UIView *xkeCselMask = nil, *xkeCselBox = nil;
static UIView *xkeCrenMask = nil;
static UITextField *xkeCrenTf = nil;
static int xkeCrenKind = 0;
static NSArray *XKEComboKinds(void);
static BOOL XKEComboFollowGet(void);
static void XKEComboFollowSet(BOOL v);
static int XKEComboSelGet(void);
static void XKEComboSelSet(int k);
static NSString *XKEComboNameGet(int kind);
static void XKEComboNameSet(int kind, NSString *v);
static NSString *XKEComboSelLabel(void);
static void XKEAddPinnedButton(int idx);
static void XKEXToast(NSString *msg);
static void XKEDoToggleCombo(void);
static void XKEDoOpenWardrobe(void);

static UIWindow *xkeWindow = nil;
static UIView *xkePass = nil;
static UIView *editMask = nil, *editBox = nil;
static UIView *xkeWardrobePanel = nil;
static NSArray *xkeWardrobeAll = nil;
static UILabel *xkeWardrobeTitle = nil, *xkeStatus = nil;
static NSMutableArray *xkeHeroBtns = nil;   // 所有侠客按钮（按 slot 顺序）
static BOOL xkeAllHidden = NO;   // 全部按键隐藏状态
static BOOL xkeHeroHidden = NO;  // v195：切人按钮单独隐藏状态
static void XKESetAllHidden(BOOL hidden);
static void XKERebuildHitTable(void);

// v193：原版 iPhone 辅助触控图标（从桌面「小圆点」图抠出的透明 PNG，180x180，base64）
// v194：原版 iPhone 辅助触控图标（桌面 小圆点.png 裁 240x240，透明底，base64）
static const char *kXKEDotIconB64 =
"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";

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
// ★ 允许 0 个（全部删完）；以 xkeHeroBtns 实际数量为准，避免与磁盘计数不一致
static int XKEHeroCount(void) {
    if (xkeHeroBtns) return (int)[xkeHeroBtns count];
    int n = (int)[[NSUserDefaults standardUserDefaults] integerForKey:@"xke_count"];
    return n < 0 ? 0 : (n > 12 ? 12 : n);
}
static void XKESetHeroCount(int n) {
    if (n < 0) n = 0;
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
static NSString *XKEGetName(int slot) {
    return [[NSUserDefaults standardUserDefaults]
            stringForKey:[NSString stringWithFormat:@"xke_name_%d", slot]];
}
static void XKESetName(int slot, NSString *v) {
    NSString *k = [NSString stringWithFormat:@"xke_name_%d", slot];
    if (v.length) [[NSUserDefaults standardUserDefaults] setObject:v forKey:k];
    else [[NSUserDefaults standardUserDefaults] removeObjectForKey:k];
    [[NSUserDefaults standardUserDefaults] synchronize];
}
// 按钮标题：自定义名优先，否则 ID 末 6 位或「侠客N」
static NSString *XKEHeroTitle(int slot) {
    NSString *nm = XKEGetName(slot);
    if (nm.length) return nm.length > 4 ? [nm substringToIndex:4] : nm;
    int64_t hid = XKEGetId(slot);
    if (hid) {
        NSString *s = [NSString stringWithFormat:@"%lld", (long long)hid];
        return s.length > 6 ? [s substringFromIndex:s.length-6] : s;
    }
    return [NSString stringWithFormat:@"侠客%d", slot+1];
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
- (void)onHideLong:(UILongPressGestureRecognizer *)g;
- (void)openDrawer:(id)s;
- (void)closeDrawer:(id)s;
- (void)dotTapped:(id)s;
- (void)dotDoubleTapped:(UITapGestureRecognizer *)g;
- (void)dotLong:(UILongPressGestureRecognizer *)g;
- (void)cselTap:(UIButton *)b;
- (void)cselRename:(UIButton *)b;
- (void)cselClose:(id)s;
- (void)cselMaskTap:(UITapGestureRecognizer *)g;
- (void)crenOk:(id)s;
- (void)crenCancel:(id)s;
- (void)drawerMaskTap:(UITapGestureRecognizer *)g;
- (void)drawerItemTap:(UIButton *)b;
- (void)drawerItemLong:(UILongPressGestureRecognizer *)g;
- (void)pinLong:(UILongPressGestureRecognizer *)g;
@property (nonatomic, strong) UITextField *tf;
@property (nonatomic, strong) UITextField *nameTf;
@property (nonatomic, assign) int slot;
@property (nonatomic, assign) BOOL isNew;
@end
static XKEHelper *xkeHelper = nil;

@implementation XKEHelper
- (void)closeEdit:(id)s {
    [self.tf resignFirstResponder];
    [self.nameTf resignFirstResponder];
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
    NSString *nm = self.nameTf.text ?: @"";
    if (v.length) {
        if (self.isNew) {
            int n = XKEHeroCount();
            if (n >= 12) { xkeStatus.text = @"已达上限 12 个"; [self closeEdit:nil]; return; }
            XKESetId(n, v);
            XKESetName(n, nm);
            XKESetHeroCount(n + 1);
            XKEAddHeroButton(n);
        } else {
            XKESetId(self.slot, v);
            XKESetName(self.slot, nm);
            UIButton *b = [xkeHeroBtns objectAtIndex:self.slot];
            [b setTitle:XKEHeroTitle(self.slot) forState:UIControlStateNormal];
        }
    }
    [self closeEdit:nil];
}
- (void)delEdit:(id)s {
    @try {
        // ★ 一律以数组实际数量为准，允许删到 0 个
        NSInteger cnt = [xkeHeroBtns count];
        if (self.slot < 0 || self.slot >= cnt) { [self closeEdit:nil]; return; }
        UIButton *b = [xkeHeroBtns objectAtIndex:self.slot];
        if ([b isKindOfClass:[UIView class]]) [b removeFromSuperview];
        [xkeHeroBtns removeObjectAtIndex:self.slot];

        // 后面的 slot 全部前移一位，ID/名称/位置也跟着挪
        NSInteger newCnt = [xkeHeroBtns count];
        for (NSInteger i = self.slot; i < newCnt; i++) {
            NSInteger src = i + 1;
            NSString *sid = [[NSUserDefaults standardUserDefaults]
                             stringForKey:[NSString stringWithFormat:@"xke_id_%ld", (long)src]];
            NSString *snm = [[NSUserDefaults standardUserDefaults]
                             stringForKey:[NSString stringWithFormat:@"xke_name_%ld", (long)src]];
            NSString *spos = [[NSUserDefaults standardUserDefaults]
                              stringForKey:[NSString stringWithFormat:@"xke_pos_%ld", (long)src]];
            if (sid) XKESetId((int)i, sid); else
                [[NSUserDefaults standardUserDefaults] removeObjectForKey:
                 [NSString stringWithFormat:@"xke_id_%ld", (long)i]];
            XKESetName((int)i, snm);
            if (spos) [[NSUserDefaults standardUserDefaults] setObject:spos
                      forKey:[NSString stringWithFormat:@"xke_pos_%ld", (long)i]];
            else [[NSUserDefaults standardUserDefaults] removeObjectForKey:
                  [NSString stringWithFormat:@"xke_pos_%ld", (long)i]];
            id hb = [xkeHeroBtns objectAtIndex:i];
            if ([hb isKindOfClass:[XKEHeroBtn class]]) {
                [(XKEHeroBtn *)hb setSlot:(int)i];
                [hb setTitle:XKEHeroTitle((int)i) forState:UIControlStateNormal];
            }
        }
        // 清掉最后一个残留 key，避免下次新建读到旧数据
        NSInteger last = newCnt;
        for (NSString *pre in @[@"xke_id_", @"xke_name_", @"xke_pos_"])
            [[NSUserDefaults standardUserDefaults] removeObjectForKey:
             [NSString stringWithFormat:@"%@%ld", pre, (long)last]];
        [[NSUserDefaults standardUserDefaults] synchronize];
        XKESetHeroCount((int)newCnt);
        XKERebuildHitTable();
        xkeStatus.text = @"已删除该按钮";
    }
    @catch (NSException *e) { XKELog(@"删除按钮异常: %@", [e reason]); }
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
- (void)onHideLong:(UILongPressGestureRecognizer *)g {
    if (g.state == UIGestureRecognizerStateBegan) XKESetAllHidden(YES);   // 按音量键恢复
}
#pragma mark v187 抽屉 / 固定（单击=开始/立即停止连招，长按=功能抽屉）
static double gXKEDotLongAt = 0;
- (void)dotTapped:(id)s {
    if (CFAbsoluteTimeGetCurrent() - gXKEDotLongAt < 1.0) return;   // 长按后松手的 touchUp 不切换
    XKEDoToggleCombo();   // 单击立即切换，无延迟
}
- (void)dotDoubleTapped:(UITapGestureRecognizer *)g {
    // 双击不再单独处理，避免与单击切换冲突
}
- (void)dotLong:(UILongPressGestureRecognizer *)g {
    if (g.state == UIGestureRecognizerStateBegan) { gXKEDotLongAt = CFAbsoluteTimeGetCurrent(); XKEOpenDrawer(); }
}
- (void)openDrawer:(id)s { XKEOpenDrawer(); }
- (void)closeDrawer:(id)s { XKECloseDrawer(); }
- (void)drawerMaskTap:(UITapGestureRecognizer *)g {
    // v188：点在抽屉框内部不算点遮罩（否则会先关抽屉导致按钮点击失效）
    CGPoint pt = [g locationInView:xkeDrawerMask];
    if (xkeDrawerBox && XKEHitContains(pt, [xkeDrawerBox frame])) return;
    XKECloseDrawer();
}
- (void)cselTap:(UIButton *)b {
    if (b.tag == 100) {
        XKEComboFollowSet(!XKEComboFollowGet());
    } else {
        XKEComboSelSet((int)b.tag);
        XKEComboFollowSet(NO);
    }
    XKEBuildComboSel();
}
- (void)cselRename:(UIButton *)b {
    XKEBuildComboRename((int)b.tag);
}
- (void)cselClose:(id)s { XKEComboSelClose(); }
- (void)cselMaskTap:(UITapGestureRecognizer *)g {
    CGPoint pt = [g locationInView:xkeCselMask];
    if (xkeCselBox && XKEHitContains(pt, [xkeCselBox frame])) return;
    XKEComboSelClose();
}
- (void)crenOk:(id)s {
    if (xkeCrenTf) XKEComboNameSet(xkeCrenKind, xkeCrenTf.text);
    [xkeCrenMask removeFromSuperview]; xkeCrenMask = nil; xkeCrenTf = nil;
    gHit.overlayActive = NO;
    XKEBuildComboSel();
}
- (void)crenCancel:(id)s {
    [xkeCrenMask removeFromSuperview]; xkeCrenMask = nil; xkeCrenTf = nil;
    gHit.overlayActive = NO;
    XKEBuildComboSel();
}
- (void)drawerItemTap:(UIButton *)b {
    NSArray *items = XKEDrawerItems();
    int idx = (int)b.tag;
    if (idx < 0 || idx >= (int)items.count) return;
    NSString *key = items[idx][@"key"];
    XKECloseDrawer();
    if ([key isEqualToString:@"combo_sel"]) XKEBuildComboSel();
    else if ([key isEqualToString:@"hidehero"]) {
        xkeHeroHidden = !xkeHeroHidden;
        for (UIView *v in xkeHeroBtns) if ([v isKindOfClass:[UIView class]]) [v setHidden:xkeHeroHidden];
        XKERebuildHitTable();
        XKELog(@"切人按钮%@", xkeHeroHidden ? @"已隐藏" : @"已显示");
    }
    else if ([key isEqualToString:@"combo"]) XKEDoToggleCombo();
    else if ([key isEqualToString:@"wardrobe"]) XKEDoOpenWardrobe();
    else if ([key isEqualToString:@"list"]) { [self listHeroes:nil]; XKEXToast(@"ID对照表已复制到剪贴板"); }
    else if ([key isEqualToString:@"new"]) XKEBuildEdit(XKEHeroCount(), YES);
    else if ([key isEqualToString:@"hide"]) XKESetAllHidden(YES);
}
- (void)drawerItemLong:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    int idx = (int)g.view.tag;
    NSArray *items = XKEDrawerItems();
    if (idx < 0 || idx >= (int)items.count) return;
    NSString *key = items[idx][@"key"];
    NSMutableArray *pins = [XKEPinKeys() mutableCopy];
    if ([pins containsObject:key]) { XKEXToast([NSString stringWithFormat:@"%@ 已在主屏", items[idx][@"title"]]); return; }
    [pins addObject:key];
    XKEPinKeysSet(pins);
    XKEAddPinnedButton(idx);
    XKERebuildHitTable();
    XKEXToast([NSString stringWithFormat:@"已固定 %@ 到主屏", items[idx][@"title"]]);
    XKECloseDrawer();
}
- (void)pinLong:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    int idx = (int)g.view.tag;
    NSArray *items = XKEDrawerItems();
    if (idx < 0 || idx >= (int)items.count) return;
    NSString *key = items[idx][@"key"];
    NSMutableArray *pins = [XKEPinKeys() mutableCopy];
    [pins removeObject:key];
    XKEPinKeysSet(pins);
    UIView *v = g.view;
    [v removeFromSuperview];
    if (xkePinnedBtns) [xkePinnedBtns removeObject:v];
    if (v == xkeComboBtn) xkeComboBtn = nil;
    XKERebuildHitTable();
    XKEXToast([NSString stringWithFormat:@"已取消固定 %@", items[idx][@"title"]]);
}
@end

#pragma mark - ===== 输入 ID 对话框 =====
static void XKEBuildEdit(int slot, BOOL isNew) {
    if (editMask || gHit.overlayActive) return;   // 同一时刻只允许一个浮层
    xkeHelper.slot = slot; xkeHelper.isNew = isNew;
    CGRect sf = [xkeWindow bounds];
    CGFloat bw = 240;
    CGFloat bh = 152;
    editMask = [[UIView alloc] initWithFrame:sf];
    [editMask setBackgroundColor:[UIColor colorWithWhite:0 alpha:0.45]];
    [xkeWindow addSubview:editMask];
    gHit.overlayActive = YES;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
                                   initWithTarget:xkeHelper action:@selector(maskTap:)];
    [tap setCancelsTouchesInView:NO];
    [editMask addGestureRecognizer:tap];

    editBox = [[UIView alloc] initWithFrame:CGRectMake((sf.size.width-bw)/2,
                                                        sf.size.height*0.10, bw, bh)];
    [editBox setBackgroundColor:[UIColor colorWithRed:0.1 green:0.11 blue:0.15 alpha:0.98]];
    [[editBox layer] setCornerRadius:10];
    [[editBox layer] setBorderColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1].CGColor];
    [[editBox layer] setBorderWidth:1.2];
    [editMask addSubview:editBox];

    UILabel *lab = [[UILabel alloc] initWithFrame:CGRectMake(6,4,bw-12,20)];
    [lab setText:isNew ? [NSString stringWithFormat:@"新建侠客%d · ID与名称", slot+1] :
                         [NSString stringWithFormat:@"侠客%d · ID与名称", slot+1]];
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
    [xkeHelper.tf setPlaceholder:@"侠客 ID（int64 数字）"];
    [editBox addSubview:xkeHelper.tf];

    // ★ 自定义名称输入（与 ID 一起保存，按钮上显示）
    xkeHelper.nameTf = [[UITextField alloc] initWithFrame:CGRectMake(12,64,bw-24,32)];
    [xkeHelper.nameTf setBorderStyle:UITextBorderStyleRoundedRect];
    [xkeHelper.nameTf setBackgroundColor:[UIColor whiteColor]];
    [xkeHelper.nameTf setTextAlignment:NSTextAlignmentCenter];
    [xkeHelper.nameTf setFont:[UIFont systemFontOfSize:13]];
    [xkeHelper.nameTf setText:isNew ? @"" : (XKEGetName(slot) ?: @"")];
    [xkeHelper.nameTf setPlaceholder:@"自定义名称（4字内）"];
    [editBox addSubview:xkeHelper.nameTf];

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

    // ★ 右上角叉号：点一下删除这个切人按钮（新建弹框不显示）
    if (!isNew) {
        UIButton *x = [UIButton buttonWithType:UIButtonTypeSystem];
        [x setFrame:CGRectMake(bw-32, 2, 28, 26)];
        [x setTitle:@"✕" forState:UIControlStateNormal];
        [x setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [x setBackgroundColor:[UIColor colorWithRed:0.75 green:0.15 blue:0.15 alpha:1]];
        [[x layer] setCornerRadius:6];
        [[x titleLabel] setFont:[UIFont boldSystemFontOfSize:13]];
        [x addTarget:xkeHelper action:@selector(delEdit:) forControlEvents:UIControlEventTouchUpInside];
        [editBox addSubview:x];
    }
}

#pragma mark - ===== 装扮面板 =====
@interface XKEWardrobeHelper : NSObject <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) NSArray *groups;       // 组名（侠客 或 月/日/萝）
@property (nonatomic, strong) NSArray *rowsByGroup;  // NSArray of NSArray
@property (nonatomic, strong) NSMutableSet *collapsed;
@property (nonatomic, assign) int cat;
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) NSMutableSet *expandedClusters;   // 已展开的款名簇
@property (nonatomic, strong) NSArray *displayRows;             // 每 section 当前显示的行
- (void)open:(id)s;
- (void)close:(id)s;
- (void)cat0:(id)s;
- (void)cat1:(id)s;
- (void)cat2:(id)s;
- (void)rescan:(id)s;
- (void)panelTap:(UITapGestureRecognizer *)g;
- (void)toggleSection:(UIButton *)b;
- (void)openPresets:(id)s;
- (void)closePresets:(id)s;
- (void)reloadPresetList;
- (void)presetApply:(UIButton *)b;
- (void)presetDelete:(UIButton *)b;
- (void)presetSaveCur:(id)s;
- (void)presetExport:(id)s;
- (void)presetImport:(id)s;
@end
static XKEWardrobeHelper *xkeWardrobeHelper = nil;
static UIView *xkeWardBox = nil;

@implementation XKEWardrobeHelper
// 按 group 分组：外装/武器按侠客ID顺序，通用按 月/日/萝 固定顺序；组内按 sort(款式序号)
// ★ 超武名字映射表（按 ID 索引）：留空，用户查到更准的名字后覆盖 XKEForceName 的结果
static NSDictionary *XKESuperNames(void) {
    static NSDictionary *m = nil;
    if (!m) m = @{
        // 例：@100010:@"祁进·红超武",
    };
    return m;
}
// ★ v118：恢复 v86「少的那版」——四组统一用 FxIndex!=0 的真实条目
//   超武外观/特效：37 个 100xxx；复刻外观/特效：18 个 200xxx，且去掉前 5 个序号
static const int kXKEFi100[] = {
    100001,100002,100003,100004,100005,100006,100007,100008,
    100010,100011,100012,100015,100016,100017,100019,100020,
    100021,100023,100024,100026,100027,100028,100029,100030,
    100031,100032,100033,100034,100035,100036,100037,100038,
    100039,100040,100045,100047,100050
};
static const int kXKEFi200[] = {
    200006,200008,200010,200011,200012,200015,200017,200019,
    200023,200024,200027,200028,200029,200033,200034,200036,
    200037,200039
};
- (NSArray *)superWeaponItems {
    NSDictionary *nameMap = XKESuperNames();
    NSMutableArray *items = [NSMutableArray array];
    struct { const char *grp; const int *ids; int count; const char *fn; } defs[] = {
        {"超武外观", kXKEFi100, (int)(sizeof(kXKEFi100)/sizeof(kXKEFi100[0])), "EX"},
        {"超武特效", kXKEFi100, (int)(sizeof(kXKEFi100)/sizeof(kXKEFi100[0])), "FX"},
        {"复刻外观", kXKEFi200, (int)(sizeof(kXKEFi200)/sizeof(kXKEFi200[0])), "EX"},
        {"复刻特效", kXKEFi200, (int)(sizeof(kXKEFi200)/sizeof(kXKEFi200[0])), "FX"},
    };
    for (int d = 0; d < 4; d++) {
        for (int j = 0; j < defs[d].count; j++) {
            int iid = defs[d].ids[j];
            int seq = (iid >= 200000) ? (iid - 200000) : (iid - 100000);
            if (iid >= 200000 && seq <= 5) continue;   // 复刻去掉前 5 个
            NSString *nm = nameMap[@(iid)] ?: XKEForceName(seq);
            NSString *sub = [NSString stringWithFormat:@"ID%d · 序号%d", iid, seq];
            [items addObject:@{@"id":@(iid), @"name":nm,
                               @"group":[NSString stringWithUTF8String:defs[d].grp],
                               @"sub":sub, @"cat":@3, @"sort":@(seq),
                               @"func":[NSString stringWithUTF8String:defs[d].fn]}];
        }
    }
    XKELog(@"超武四组共 %lu 条", (unsigned long)items.count);
    return items;
}
- (void)reloadCat:(int)c {
    self.cat = c;
    NSArray *source = (c == 3) ? [self superWeaponItems] : xkeWardrobeAll;
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    for (NSDictionary *d in source) {
        if ([d[@"cat"] intValue] != c) continue;
        NSString *g = d[@"group"] ?: @"其他";
        NSMutableArray *arr = dict[g];
        if (!arr) { arr = [NSMutableArray array]; dict[g] = arr; }
        [arr addObject:d];
    }
    NSArray *keys = [dict allKeys];
    if (c == 1) {
        NSArray *order = @[@"日", @"月", @"萝"];  // 用户指定顺序：日/月/萝
        keys = [keys sortedArrayUsingComparator:^NSComparisonResult(NSString *x, NSString *y) {
            NSUInteger ix = [order indexOfObject:x], iy = [order indexOfObject:y];
            if (ix == NSNotFound) ix = 99;
            if (iy == NSNotFound) iy = 99;
            if (ix != iy) return ix < iy ? NSOrderedAscending : NSOrderedDescending;
            return [x compare:y];
        }];
    } else if (c == 3) {
        // ★ 超武四组顺序：超武外观(37) / 超武特效(37) / 复刻外观(18) / 复刻特效(18)
        NSArray *order = @[@"超武外观", @"超武特效", @"复刻外观", @"复刻特效"];
        keys = [keys sortedArrayUsingComparator:^NSComparisonResult(NSString *x, NSString *y) {
            NSUInteger ix = [order indexOfObject:x], iy = [order indexOfObject:y];
            if (ix == NSNotFound) ix = 99;
            if (iy == NSNotFound) iy = 99;
            if (ix != iy) return ix < iy ? NSOrderedAscending : NSOrderedDescending;
            return [x compare:y];
        }];
    } else {
        keys = [keys sortedArrayUsingComparator:^NSComparisonResult(NSString *x, NSString *y) {
            int ix = [x intValue], iy = [y intValue];
            if (ix != iy) return ix < iy ? NSOrderedAscending : NSOrderedDescending;
            return [x compare:y];
        }];
    }
    NSMutableArray *rows = [NSMutableArray array];
    for (NSString *k in keys) {
        NSArray *arr = [dict[k] sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) {
            int sx = [x[@"sort"] intValue], sy = [y[@"sort"] intValue];
            return sx < sy ? NSOrderedAscending : (sx > sy ? NSOrderedDescending : NSOrderedSame);
        }];
        [rows addObject:arr];
    }
    // ★ 成衣(c==1) 两级：款名簇行 + 展开后的「第N套」子行
    NSMutableArray *decorated = [NSMutableArray array];
    for (NSArray *groupRows in rows) {
        NSMutableDictionary *counter = [NSMutableDictionary dictionary];
        NSMutableArray *g = [NSMutableArray array];
        for (NSDictionary *d in groupRows) {
            NSMutableDictionary *m = [d mutableCopy];
            int cnt = 0;
            if (c == 1) {
                NSString *k = d[@"name"] ?: @"?";
                cnt = [counter[k] intValue] + 1;
                counter[k] = @(cnt);
                m[@"variant"] = @(cnt);
            }
            [g addObject:m];
        }
        [decorated addObject:g];
    }
    self.groups = keys;
    self.rowsByGroup = decorated;
    self.expandedClusters = [NSMutableSet set];
    // ★ 默认全部收起（先初始化再生成 displayRows，保证同步）
    self.collapsed = [NSMutableSet set];
    for (NSUInteger i = 0; i < keys.count; i++) [self.collapsed addObject:@(i)];
    [self rebuildDisplayRows];
    [self.table reloadData];
    NSArray *names = @[@"外装", @"成衣", @"武器", @"超武"];
    xkeWardrobeTitle.text = [NSString stringWithFormat:@"装扮 · %@ (%lu组)",
                             names[c], (unsigned long)keys.count];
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
    // 冗余关闭 1：点面板外遮罩
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
                                   initWithTarget:self action:@selector(panelTap:)];
    [tap setCancelsTouchesInView:NO];
    [mask addGestureRecognizer:tap];

    xkeWardBox = [[UIView alloc] initWithFrame:CGRectMake((sf.size.width-pw)/2,
                                                           (sf.size.height-ph)/2, pw, ph)];
    [xkeWardBox setBackgroundColor:[UIColor colorWithRed:0.09 green:0.10 blue:0.14 alpha:0.98]];
    [[xkeWardBox layer] setCornerRadius:12];
    [[xkeWardBox layer] setBorderColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1].CGColor];
    [[xkeWardBox layer] setBorderWidth:1.5];
    [mask addSubview:xkeWardBox];

    // 标题 + 冗余关闭 2：右上角「✕ 关闭」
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
    NSArray *caps = @[@"外装", @"成衣", @"武器", @"超武"];
    SEL sels[4] = {@selector(cat0:), @selector(cat1:), @selector(cat2:), @selector(cat3:)};
    for (int i = 0; i < 4; i++) {
        UIButton *cb = [UIButton buttonWithType:UIButtonTypeSystem];
        [cb setFrame:CGRectMake(8 + i*74, 38, 68, 26)];
        [cb setTitle:caps[i] forState:UIControlStateNormal];
        [cb setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [cb setBackgroundColor:[UIColor colorWithRed:0.12 green:0.45 blue:0.78 alpha:1]];
        [[cb layer] setCornerRadius:6];
        [[cb titleLabel] setFont:[UIFont boldSystemFontOfSize:11]];
        [cb addTarget:self action:sels[i] forControlEvents:UIControlEventTouchUpInside];
        [xkeWardBox addSubview:cb];
    }
    // v186：移除「叶英排查」按钮，原位置改为「预设」入口
    UIButton *lp = [UIButton buttonWithType:UIButtonTypeSystem];
    [lp setFrame:CGRectMake(pw-86, 66, 78, 26)];
    [lp setTitle:@"预设" forState:UIControlStateNormal];
    [lp setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [lp setBackgroundColor:[UIColor colorWithRed:0.30 green:0.55 blue:0.75 alpha:1]];
    [[lp layer] setCornerRadius:6];
    [[lp titleLabel] setFont:[UIFont boldSystemFontOfSize:11]];
    [lp addTarget:self action:@selector(openPresets:) forControlEvents:UIControlEventTouchUpInside];
    [xkeWardBox addSubview:lp];

    UITableView *tv = [[UITableView alloc] initWithFrame:CGRectMake(8, 94, pw-16, ph-142)
                                                     style:UITableViewStylePlain];
    [tv setBackgroundColor:[UIColor colorWithWhite:0.13 alpha:1]];
    [tv setDataSource:self]; [tv setDelegate:self]; [tv setRowHeight:36];
    // ★ 底部留白：保证任意组都能滚到页面顶部（手风琴锚定用）
    [tv setContentInset:UIEdgeInsetsMake(0, 0, tv.bounds.size.height + 400, 0)];
    [tv setSectionIndexColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1]];
    [tv setSectionIndexBackgroundColor:[UIColor colorWithWhite:0.1 alpha:0.7]];
    [xkeWardBox addSubview:tv];
    self.table = tv;

    // 冗余关闭 3：底部「返回游戏」整条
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
    // 只移除视图，不碰游戏装扮状态
    if (xkePresetPanel) { [xkePresetPanel removeFromSuperview]; xkePresetPanel = nil; xkePresetScroll = nil; xkePresetNameTf = nil; }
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
- (void)cat0:(id)s { [self reloadCat:0]; }
- (void)cat1:(id)s { [self reloadCat:1]; }
- (void)cat2:(id)s { [self reloadCat:2]; }
- (void)cat3:(id)s { [self reloadCat:3]; }
- (void)rescan:(id)s {
    @try { xkeWardrobeAll = XKEScanWardrobe(); }
    @catch (NSException *e) { XKELog(@"重扫异常: %@", [e reason]); }
    [self reloadCat:self.cat];
}
- (void)toggleSection:(UIButton *)b {
    NSInteger sec = b.tag;
    NSNumber *k = @(sec);
    // ★ 只切换这一组，不动其它组（不做手风琴，避免上方内容消失导致跳动）
    if ([self.collapsed containsObject:k]) [self.collapsed removeObject:k];
    else [self.collapsed addObject:k];
    [self rebuildDisplayRows];

    // 外装/武器：记录点击前该组 header 的屏幕相对位置，reload 后让它回到同一位置
    BOOL anchor = (self.cat == 0 || self.cat == 2);
    CGFloat visibleY = 0;
    if (anchor) {
        CGRect r = [self.table rectForHeaderInSection:sec];
        visibleY = r.origin.y - self.table.contentOffset.y;
    }
    [self.table reloadData];
    if (!anchor) return;
    // 同步设一次，再异步兜底一次（防 reloadData 的布局覆盖）
    for (int pass = 0; pass < 2; pass++) {
        void (^apply)(void) = ^{
            [self.table layoutIfNeeded];
            CGFloat newHeaderY = [self.table rectForHeaderInSection:sec].origin.y;
            CGFloat y = newHeaderY - visibleY;   // ★ 该 header 屏幕位置不变
            CGFloat maxY = MAX(0, self.table.contentSize.height + self.table.contentInset.bottom
                                  - self.table.bounds.size.height);
            y = MAX(0, MIN(y, maxY));
            [self.table setContentOffset:CGPointMake(0, y) animated:NO];
        };
        if (pass == 0) apply();
        else dispatch_async(dispatch_get_main_queue(), apply);
    }
}
// 依据 collapsed / expandedClusters 生成每个 section 当前显示的行
- (void)rebuildDisplayRows {
    NSMutableArray *disp = [NSMutableArray array];
    for (NSInteger sec = 0; sec < (NSInteger)self.rowsByGroup.count; sec++) {
        NSMutableArray *out = [NSMutableArray array];
        if (![self.collapsed containsObject:@(sec)]) {
            NSArray *groupRows = self.rowsByGroup[sec];
            if (self.cat != 1) {
                [out addObjectsFromArray:groupRows];
            } else {
                // 按款名聚簇：先收集每个款名的行，保持首次出现顺序
                NSMutableArray *order = [NSMutableArray array];
                NSMutableDictionary *clusters = [NSMutableDictionary dictionary];
                for (NSDictionary *d in groupRows) {
                    NSString *k = d[@"name"] ?: @"?";
                    NSMutableArray *a = clusters[k];
                    if (!a) { a = [NSMutableArray array]; clusters[k] = a; [order addObject:k]; }
                    [a addObject:d];
                }
                int gi = 0;   // 全局套序号（按系列出现顺序从头到尾）
                for (NSString *k in order) {
                    NSArray *a = clusters[k];
                    if (a.count <= 1) {
                        // ★ 只有一套：直接作为可点行，不需要二次展开
                        NSMutableDictionary *m = [a.firstObject mutableCopy];
                        m[@"type"] = @"item";
                        m[@"variant"] = @(0);
                        m[@"gi"] = @(gi++);
                        [out addObject:m];
                        continue;
                    }
                    NSString *key = [NSString stringWithFormat:@"%d|%@", (int)sec, k];
                    BOOL open = [self.expandedClusters containsObject:key];
                    [out addObject:@{@"type":@"cluster", @"name":k,
                                     @"count":@(a.count), @"sec":@(sec), @"key":key, @"open":@(open)}];
                    if (open) {
                        int n = 1;
                        for (NSDictionary *d in a) {
                            NSMutableDictionary *m = [d mutableCopy];
                            m[@"type"] = @"item";
                            m[@"variant"] = @(n++);
                            m[@"gi"] = @(gi++);
                            [out addObject:m];
                        }
                    }
                }
            }
        }
        [disp addObject:out];
    }
    self.displayRows = disp;
}
#pragma mark - UITableView 分组数据源
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv {
    return (NSInteger)self.groups.count;
}
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)sec {
    if ([self.collapsed containsObject:@(sec)]) return 0;
    return (NSInteger)[self.displayRows[sec] count];
}
- (CGFloat)tableView:(UITableView *)tv heightForHeaderInSection:(NSInteger)sec { return 26; }
- (UIView *)tableView:(UITableView *)tv viewForHeaderInSection:(NSInteger)sec {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setFrame:CGRectMake(0, 0, tv.bounds.size.width, 26)];
    [b setTag:sec];
    NSString *g = self.groups[sec];
    NSUInteger n = [self.rowsByGroup[sec] count];
    BOOL col = [self.collapsed containsObject:@(sec)];
    [b setTitle:[NSString stringWithFormat:@"%@ %@ (%lu)", col ? @"▸" : @"▾", g, (unsigned long)n]
       forState:UIControlStateNormal];
    [b setTitleColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1] forState:UIControlStateNormal];
    [b setBackgroundColor:[UIColor colorWithWhite:0.18 alpha:1]];
    [[b titleLabel] setFont:[UIFont boldSystemFontOfSize:11]];
    [b setContentHorizontalAlignment:UIControlContentHorizontalAlignmentLeft];
    [b setTitleEdgeInsets:UIEdgeInsetsMake(0, 8, 0, 0)];
    [b addTarget:self action:@selector(toggleSection:) forControlEvents:UIControlEventTouchUpInside];
    return b;
}
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"xkecell"];
    if (!c) c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"xkecell"];
    NSDictionary *d = self.displayRows[ip.section][ip.row];
    if ([d[@"type"] isEqualToString:@"cluster"]) {
        BOOL open = [d[@"open"] boolValue];
        c.textLabel.text = [NSString stringWithFormat:@"%@ %@ (%d套)",
                            open ? @"▾" : @"▸", d[@"name"], [d[@"count"] intValue]];
        c.textLabel.textColor = [UIColor whiteColor];       // 与其它行一致：白+黄
        c.textLabel.font = [UIFont systemFontOfSize:12];
        c.detailTextLabel.text = open ? @"点此收起" : @"点此展开细选";
        c.detailTextLabel.textColor = [UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1];
        c.detailTextLabel.font = [UIFont systemFontOfSize:9];
        c.backgroundColor = [UIColor colorWithWhite:0.13 alpha:1];
        return c;
    }
    if (self.cat == 1) {
        // ★ v119：成衣所有行去掉 ID 数字与"款N"
        NSString *sub = d[@"sub"];
        if ([sub hasPrefix:@"款"]) sub = @"";
        if ([d[@"variant"] intValue] > 0) {
            int gi = [d[@"gi"] intValue];
            NSArray *nm = XKEChengYiNames();
            NSString *vn = (gi >= 0 && gi < (int)nm.count) ? nm[gi]
                         : [NSString stringWithFormat:@"第%d套", [d[@"variant"] intValue]];
            // 「款名 套名」：款名白，套名黄
            NSString *full = [NSString stringWithFormat:@"%@ %@", d[@"name"], vn];
            NSMutableAttributedString *as = [[NSMutableAttributedString alloc] initWithString:full];
            UIColor *yellow = [UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1];
            NSUInteger loc = [d[@"name"] length] + 1;
            if (loc < full.length)
                [as addAttribute:NSForegroundColorAttributeName value:yellow
                           range:NSMakeRange(loc, full.length - loc)];
            [as addAttribute:NSForegroundColorAttributeName value:[UIColor whiteColor]
                        range:NSMakeRange(0, loc)];
            c.textLabel.attributedText = as;
        } else {
            c.textLabel.text = d[@"name"] ?: @"?";
        }
        c.detailTextLabel.text = sub.length ? sub : @"点击试穿";
    } else {
        c.textLabel.text = [NSString stringWithFormat:@"%d  %@", [d[@"id"] intValue], d[@"name"]];
        c.detailTextLabel.text = d[@"sub"] ?: @"点击试穿";
    }
    c.textLabel.textColor = [UIColor whiteColor];
    c.textLabel.font = [UIFont systemFontOfSize:12];
    c.detailTextLabel.textColor = [UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1];
    c.detailTextLabel.font = [UIFont systemFontOfSize:9];
    c.backgroundColor = [UIColor colorWithWhite:0.13 alpha:1];
    return c;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    NSDictionary *d = self.displayRows[ip.section][ip.row];
    if ([d[@"type"] isEqualToString:@"cluster"]) {
        NSString *key = d[@"key"];
        if ([self.expandedClusters containsObject:key]) [self.expandedClusters removeObject:key];
        else [self.expandedClusters addObject:key];
        [self rebuildDisplayRows];
        [self.table reloadSections:[NSIndexSet indexSetWithIndex:ip.section]
                  withRowAnimation:UITableViewRowAnimationNone];
        return;
    }
    int32_t iid = (int32_t)[d[@"id"] intValue];
    int cat = [d[@"cat"] intValue];
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if (cat == 3) {
        BOOL isFx = [d[@"func"] isEqualToString:@"FX"];
        if (isFx) {
            @try { XKEApplySuperFx(iid); } @catch (NSException *e) { XKELog(@"v186 特效异常: %@", [e reason]); }
            [ud setInteger:iid forKey:kXKEWdCurSwFx];
        } else {
            @try { XKEApplySuperEx(iid); } @catch (NSException *e) { XKELog(@"v186 外观异常: %@", [e reason]); }
            [ud setInteger:iid forKey:kXKEWdCurSwEx];
        }
        [ud synchronize];
        xkeStatus.text = [NSString stringWithFormat:@"已装备%@ %d", isFx ? @"特效" : @"外观", iid];
    } else {
        @try { XKEApplyWardrobe(cat, iid); }
        @catch (NSException *e) { XKELog(@"试穿异常: %@", [e reason]); }
        NSString *key = (cat == 0) ? kXKEWdCurExt : (cat == 1 ? kXKEWdCurGen : kXKEWdCurWp);
        [ud setInteger:iid forKey:key];
        [ud synchronize];
        xkeStatus.text = [NSString stringWithFormat:@"已本地试穿 %d（别人看不到）", iid];
    }
}

#pragma mark - ===== v186 预设面板 =====
static UIButton *XKEWdBtn(NSString *t, CGFloat x, CGFloat y, CGFloat w, CGFloat h, id tgt, SEL sel, UIColor *bg) {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setFrame:CGRectMake(x, y, w, h)];
    [b setTitle:t forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [b setBackgroundColor:bg];
    [[b layer] setCornerRadius:5];
    b.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    [b addTarget:tgt action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}
- (void)openPresets:(id)s {
    if (xkePresetPanel || !xkeWardBox) return;
    CGRect sf = [xkeWardBox bounds];
    CGFloat pw = 320, ph = 380;
    if (pw > sf.size.width - 16) pw = sf.size.width - 16;
    if (ph > sf.size.height - 16) ph = sf.size.height - 16;
    xkePresetPanel = [[UIView alloc] initWithFrame:CGRectMake((sf.size.width-pw)/2, (sf.size.height-ph)/2, pw, ph)];
    xkePresetPanel.backgroundColor = [UIColor colorWithRed:0.08 green:0.09 blue:0.13 alpha:0.99];
    [[xkePresetPanel layer] setCornerRadius:10];
    [[xkePresetPanel layer] setBorderColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1].CGColor];
    [[xkePresetPanel layer] setBorderWidth:1.2];
    [xkeWardBox addSubview:xkePresetPanel];
    UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(10, 6, pw-50, 22)];
    t.text = @"装扮预设（外装+成衣+武器+超武外观+特效）";
    t.textColor = [UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1];
    t.font = [UIFont boldSystemFontOfSize:11];
    [xkePresetPanel addSubview:t];
    [xkePresetPanel addSubview:XKEWdBtn(@"✕", pw-34, 4, 28, 24, self, @selector(closePresets:), [UIColor colorWithRed:0.75 green:0.15 blue:0.15 alpha:1])];
    xkePresetScroll = [[UIScrollView alloc] initWithFrame:CGRectMake(8, 32, pw-16, ph-140)];
    xkePresetScroll.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.6];
    [[xkePresetScroll layer] setCornerRadius:6];
    [xkePresetPanel addSubview:xkePresetScroll];
    xkePresetNameTf = [[UITextField alloc] initWithFrame:CGRectMake(10, ph-102, pw-100, 28)];
    xkePresetNameTf.borderStyle = UITextBorderStyleRoundedRect;
    xkePresetNameTf.backgroundColor = [UIColor whiteColor];
    xkePresetNameTf.font = [UIFont systemFontOfSize:12];
    xkePresetNameTf.placeholder = @"预设名（可留空）";
    [xkePresetPanel addSubview:xkePresetNameTf];
    [xkePresetPanel addSubview:XKEWdBtn(@"保存当前", pw-86, ph-102, 76, 28, self, @selector(presetSaveCur:), [UIColor colorWithRed:0.35 green:0.7 blue:0.45 alpha:1])];
    [xkePresetPanel addSubview:XKEWdBtn(@"复制全部配置", 10, ph-66, (pw-28)/2, 28, self, @selector(presetExport:), [UIColor colorWithRed:0.25 green:0.45 blue:0.75 alpha:1])];
    [xkePresetPanel addSubview:XKEWdBtn(@"粘贴导入", 18+(pw-28)/2, ph-66, (pw-28)/2, 28, self, @selector(presetImport:), [UIColor colorWithRed:0.25 green:0.45 blue:0.75 alpha:1])];
    [xkePresetPanel addSubview:XKEWdBtn(@"关闭", 10, ph-32, pw-20, 26, self, @selector(closePresets:), [UIColor colorWithRed:0.25 green:0.25 blue:0.3 alpha:1])];
    [self reloadPresetList];
}
- (void)closePresets:(id)s {
    [xkePresetPanel removeFromSuperview];
    xkePresetPanel = nil; xkePresetScroll = nil; xkePresetNameTf = nil;
}
- (void)reloadPresetList {
    for (UIView *v in [xkePresetScroll subviews]) [v removeFromSuperview];
    NSArray *list = XKEWdPresetList();
    CGFloat y = 4;
    for (int i = 0; i < (int)list.count; i++) {
        NSDictionary *p = list[i];
        UILabel *lab = [[UILabel alloc] initWithFrame:CGRectMake(8, y, 140, 30)];
        lab.text = [NSString stringWithFormat:@"%d. %@", i+1, p[@"name"] ?: @"预设"];
        lab.textColor = [UIColor whiteColor];
        lab.font = [UIFont systemFontOfSize:12];
        [xkePresetScroll addSubview:lab];
        UIButton *ap = XKEWdBtn(@"切换", 158, y+2, 52, 26, self, @selector(presetApply:), [UIColor colorWithRed:0.35 green:0.7 blue:0.45 alpha:1]);
        ap.tag = 1000 + i;
        [xkePresetScroll addSubview:ap];
        UIButton *dl = XKEWdBtn(@"删除", 214, y+2, 52, 26, self, @selector(presetDelete:), [UIColor colorWithRed:0.75 green:0.25 blue:0.2 alpha:1]);
        dl.tag = 1000 + i;
        [xkePresetScroll addSubview:dl];
        y += 34;
    }
    if (list.count == 0) {
        UILabel *e = [[UILabel alloc] initWithFrame:CGRectMake(8, 8, 280, 24)];
        e.text = @"还没有预设，先选好装扮再点「保存当前」";
        e.textColor = [UIColor colorWithWhite:0.7 alpha:1];
        e.font = [UIFont systemFontOfSize:11];
        [xkePresetScroll addSubview:e];
    }
    xkePresetScroll.contentSize = CGSizeMake(xkePresetScroll.bounds.size.width, y + 10);
}
- (void)presetApply:(UIButton *)b {
    NSArray *list = XKEWdPresetList();
    int i = (int)b.tag - 1000;
    if (i < 0 || i >= (int)list.count) return;
    NSDictionary *p = list[i];
    xkeStatus.text = [NSString stringWithFormat:@"切换预设 %@", p[@"name"] ?: @""];
    @try { XKEWdApplyPreset(p); } @catch (NSException *e) { XKELog(@"预设切换异常: %@", [e reason]); }
    [self closePresets:nil];
}
- (void)presetDelete:(UIButton *)b {
    NSMutableArray *list = [XKEWdPresetList() mutableCopy];
    int i = (int)b.tag - 1000;
    if (i < 0 || i >= (int)list.count) return;
    [list removeObjectAtIndex:i];
    XKEWdPresetSave(list);
    [self reloadPresetList];
    xkeStatus.text = @"已删除预设";
}
- (void)presetSaveCur:(id)s {
    NSMutableArray *list = [XKEWdPresetList() mutableCopy];
    NSMutableDictionary *p = [XKEWdCurrent() mutableCopy];
    NSString *nm = xkePresetNameTf.text.length ? xkePresetNameTf.text
                                               : [NSString stringWithFormat:@"预设%d", (int)list.count + 1];
    p[@"name"] = nm;
    [list addObject:p];
    XKEWdPresetSave(list);
    xkePresetNameTf.text = @"";
    [self reloadPresetList];
    xkeStatus.text = [NSString stringWithFormat:@"已保存预设 %@", nm];
}
- (void)presetExport:(id)s {
    NSArray *list = XKEWdPresetList();
    NSDictionary *pack = @{@"version": @1, @"presets": list};
    NSData *data = [NSJSONSerialization dataWithJSONObject:pack options:0 error:nil];
    if (!data) { xkeStatus.text = @"导出失败"; return; }
    NSString *json = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    [UIPasteboard generalPasteboard].string = json;
    xkeStatus.text = [NSString stringWithFormat:@"已复制 %d 套预设到剪贴板", (int)list.count];
    XKELog(@"预设导出 %lu 套: %@", (unsigned long)list.count, json);
}
- (void)presetImport:(id)s {
    NSString *js = [UIPasteboard generalPasteboard].string;
    if (!js.length) { xkeStatus.text = @"剪贴板为空"; return; }
    NSData *d = [js dataUsingEncoding:NSUTF8StringEncoding];
    id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    NSArray *arr = nil;
    if ([obj isKindOfClass:[NSDictionary class]]) {
        id pv = ((NSDictionary *)obj)[@"presets"];
        if ([pv isKindOfClass:[NSArray class]]) arr = pv;
        NSNumber *ver = ((NSDictionary *)obj)[@"version"];
        XKELog(@"预设导入 version=%@", ver ?: @"?");
    } else if ([obj isKindOfClass:[NSArray class]]) {
        arr = (NSArray *)obj;   // 兼容旧格式（纯数组）
    }
    if (!arr) { xkeStatus.text = @"剪贴板不是预设格式"; return; }
    NSMutableArray *list = [XKEWdPresetList() mutableCopy];
    int added = 0;
    for (id it in arr) {
        if (![it isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *p = it;
        if (![p[@"name"] isKindOfClass:[NSString class]]) continue;
        [list addObject:p];
        added++;
    }
    if (added == 0) { xkeStatus.text = @"没有可导入的预设"; return; }
    XKEWdPresetSave(list);
    [self reloadPresetList];
    xkeStatus.text = [NSString stringWithFormat:@"已导入 %d 套，共 %d 套", added, (int)list.count];
    XKELog(@"预设导入 %d 套", added);
}

@end

#pragma mark - ===== 构建 UI =====
static void XKERebuildHitTable(void) {
    NSMutableArray *views = [NSMutableArray array];
    if (!xkeAllHidden) {
        if (xkeHeroBtns) for (UIView *v in xkeHeroBtns) if (!v.hidden) [views addObject:v];
        if (xkeDrawerBtn && !xkeDrawerBtn.hidden) [views addObject:xkeDrawerBtn];
        for (UIView *v in xkePinnedBtns) if (!v.hidden) [views addObject:v];
    }
    XKEHitRebuild(views);
}
// ★ 隐藏/显示全部悬浮按键；隐藏时命中表清空 -> 区域完全穿透到游戏
static void XKESetAllHidden(BOOL hidden) {
    xkeAllHidden = hidden;
    if (!hidden) xkeHeroHidden = NO;
    if (xkeDrawerBtn) [xkeDrawerBtn setHidden:hidden];
    for (UIView *v in xkePinnedBtns) [v setHidden:hidden];
    for (UIView *v in xkeHeroBtns) if ([v isKindOfClass:[UIView class]]) [v setHidden:hidden];
    XKERebuildHitTable();
    XKELog(@"全部按键%@", hidden ? @"已隐藏" : @"已恢复");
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
    [b setTitle:XKEHeroTitle(slot) forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [b setBackgroundColor:[UIColor colorWithRed:0.12 green:0.48 blue:0.85 alpha:0.35]];  // 半透明
    [[b layer] setCornerRadius:8];
    [[b layer] setBorderColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:0.9].CGColor];
    [[b layer] setBorderWidth:2.5];   // 边框加粗
    [[b titleLabel] setFont:[UIFont boldSystemFontOfSize:14]];   // 文字再加两号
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

#pragma mark - ===== v187 连招助手（仅开关）=====
@interface XKEComboHelper : NSObject
- (void)toggleCombo:(id)s;
- (void)comboToast:(NSString *)msg;
- (void)toggleComboSafe;
@end
static XKEComboHelper *xkeComboHelper = nil;

#pragma mark - ===== v185 自定义连招引擎（UIBattleSkill:OnPress + 读条等待）=====
// Android 已实测通过：一直点当前技能直到确认触发(CD跳变/槽位变化) -> 换下一个；
// 9538 触发后等 226 UISkillActionView 读条值 <= 0.12 再接 13519；8213 未出现在技能池则跳过。
static const char *kXKECHelperLua =
"function __xke_view() return UINavigateHelper.FindViewScriptByViewID(234) end\n"
"function __xke_cd(s) return (s.bInCD and tonumber(s._CountDownCache)) or 0 end\n"
"function __xke_lv(s) local ok,x=pcall(function() return s.labelChargedLevel and s.labelChargedLevel.text end); if ok and x and tonumber(x) then return tonumber(x) end return -1 end\n"
"function __xke_down(id)\n"
"  local v=__xke_view(); if not v then return 'noview' end\n"
"  for i=1,#v.tSkillScriptList do local s=v.tSkillScriptList[i]\n"
"    if type(s)=='table' and s.nCurrentSkillID==id then\n"
"      if s._bShowSkill==false then return 'hidden:'..i end\n"
"      local pre=__xke_cd(s); local lv=__xke_lv(s)\n"
"      local ok,e=pcall(function() s:OnPress(true) end)\n"
"      if not ok then return 'err:'..tostring(e) end\n"
"      _G.__xke_cur=s; _G.__xke_curi=i; _G.__xke_prelv=lv\n"
"      return 'ok:'..i..':'..string.format('%.3f',pre)..':'..lv\n"
"    end\n"
"  end\n"
"  return 'none'\n"
"end\n"
"function __xke_avail(id)\n"
"  local v=__xke_view(); if not v then return 'noview' end\n"
"  for i=1,#v.tSkillScriptList do local s=v.tSkillScriptList[i]\n"
"    if type(s)=='table' and s.nCurrentSkillID==id then\n"
"      if s._bShowSkill==false then return 'hidden' end\n"
"      if id>=9625 and s.bShowTriggerSkill==false then return 'hidden' end\n"
"      if id==9622 or id==9624 then local lv=__xke_lv(s); if lv>0 then return 'ready:'..i end; if lv<0 then if s.bInCD then return 'cd:'..string.format('%.3f',__xke_cd(s)) end; return 'ready:'..i end; return 'empty' end\n"
"      if s.bInCD then return 'cd:'..string.format('%.3f',__xke_cd(s)) end\n"
"      return 'ready:'..i\n"
"    end\n"
"  end\n"
"  return 'none'\n"
"end\n"
"function __xke_slots()\n"
"  local v=__xke_view(); if not v then return 'noview' end\n"
"  local out={}\n"
"  for i=1,#v.tSkillScriptList do local s=v.tSkillScriptList[i]\n"
"    if type(s)=='table' then\n"
"      local id=tostring(s.nCurrentSkillID)\n"
"      local ok,lv=pcall(function() return s.labelChargedLevel and s.labelChargedLevel.text end)\n"
"      local o=i..':'..id..',show='..tostring(s._bShowSkill)..',trig='..tostring(s.bShowTriggerSkill)..',inCD='..tostring(s.bInCD)..',cd='..tostring(s._CountDownCache)..',lv='..tostring(ok and lv or '?')\n"
"      if id=='9614' then o=o..',interval='..tostring(s.bIntervalCastSkillSlot)..',castType='..tostring(s.nCastType)..',prev='..tostring(s.nPrevSkillID)..',sky='..tostring(s.nSkySlotID) end\n"
"      out[#out+1]=o\n"
"    end\n"
"  end\n"
"  return table.concat(out,' | ')\n"
"end\n"
"function __xke_dbg(id)\n"
"  local v=__xke_view(); if not v then return 'noview' end\n"
"  for i=1,#v.tSkillScriptList do local s=v.tSkillScriptList[i]\n"
"    if type(s)=='table' and s.nCurrentSkillID==id then\n"
"      local ok,x=pcall(function() return s.labelChargedLevel and s.labelChargedLevel.text end)\n"
"      local has=pcall(function() return s.labelChargedLevel end)\n"
"      return 'slot'..i..' id='..id..' show='..tostring(s._bShowSkill)..' trig='..tostring(s.bShowTriggerSkill)..' inCD='..tostring(s.bInCD)..' cd='..tostring(s._CountDownCache)..' lv='..tostring(ok)..':'..tostring(x)..' hasLv='..tostring(has)\n"
"    end\n"
"  end\n"
"  return 'notfound:'..id\n"
"end\n"
"function __xke_quick(id, ms)\n"
"  local r=__xke_down(id)\n"
"  if type(r)=='string' and r:sub(1,3)=='ok:' then\n"
"    local t0=os.clock()\n"
"    while os.clock()-t0 < (ms/1000) do end\n"
"    __xke_up()\n"
"  end\n"
"  return r\n"
"end\n"
"function __xke_repress(id)\n"
"  local v=__xke_view(); if not v then return 'noview' end\n"
"  local s=nil\n"
"  for i=1,#v.tSkillScriptList do local t=v.tSkillScriptList[i]\n"
"    if type(t)=='table' and t.nCurrentSkillID==id then s=t; break end\n"
"  end\n"
"  if not s then return 'none' end\n"
"  local ok,e=pcall(function() s:OnPress(true) end)\n"
"  if not ok then return 'err:'..tostring(e) end\n"
"  local t0=os.clock()\n"
"  while os.clock()-t0 < 0.015 do end\n"
"  pcall(function() s:OnPress(false) end)\n"
"  return 'ok'\n"
"end\n"
"function __xke_pa_down()\n"
"  local v=__xke_view(); if not v then return 'noview' end\n"
"  local s=nil\n"
"  for i=1,#v.tSkillScriptList do local t=v.tSkillScriptList[i]\n"
"    if type(t)=='table' and t.bIntervalCastSkillSlot==true then s=t; break end\n"
"  end\n"
"  if type(s)~='table' then s=v.tSkillScriptList[1] end\n"
"  if type(s)~='table' then return 'noslot' end\n"
"  local ok,e=pcall(function() s:OnPress(true) end)\n"
"  if not ok then return 'err:'..tostring(e) end\n"
"  _G.__xke_pa_cur=s\n"
"  return 'ok:'..tostring(s.nCurrentSkillID)\n"
"end\n"
"function __xke_pa_up()\n"
"  local s=_G.__xke_pa_cur; _G.__xke_pa_cur=nil\n"
"  if not s then return 'none' end\n"
"  local ok,e=pcall(function() s:OnPress(false) end)\n"
"  return ok and 'ok' or ('err:'..tostring(e))\n"
"end\n"
"function __xke_hold(id) return __xke_down(id) end\n"
"function __xke_release() return __xke_up() end\n"
"function __xke_up()\n"
"  local s=_G.__xke_cur; _G.__xke_cur=nil\n"
"  if not s then return 'none' end\n"
"  local ok,e=pcall(function() s:OnPress(false) end)\n"
"  return ok and 'ok' or ('err:'..tostring(e))\n"
"end\n"
"function __xke_check(id)\n"
"  local v=__xke_view(); if not v then return 'noview' end\n"
"  local i=_G.__xke_curi; if not i then return 'noi' end\n"
"  local s=v.tSkillScriptList[i]\n"
"  if type(s)~='table' then return 'gone' end\n"
"  if s.nCurrentSkillID~=id then return 'changed:'..tostring(s.nCurrentSkillID) end\n"
"  local lv=__xke_lv(s); local plv=_G.__xke_prelv or -1\n"
"  if plv>=0 and lv>=0 and lv<plv then return 'lv:'..plv..'->'..lv end\n"
"  return 'cd:'..string.format('%.3f',__xke_cd(s))\n"
"end\n"
"function __xke_trig(id)\n"
"  local v=__xke_view(); if not v then return false end\n"
"  for i=1,#v.tSkillScriptList do local s=v.tSkillScriptList[i]\n"
"    if type(s)=='table' and s.nCurrentSkillID==id then\n"
"      if s._bShowSkill==false then return false end\n"
"      if s.bShowTriggerSkill==false then return false end\n"
"      if s.bInCD then return false end\n"
"      return true\n"
"    end\n"
"  end\n"
"  return false\n"
"end\n"
"function __xke_qj_avail(id)\n"
"  local v=__xke_view(); if not v then return 'noview' end\n"
"  for i=1,#v.tSkillScriptList do local s=v.tSkillScriptList[i]\n"
"    if type(s)=='table' and s.nCurrentSkillID==id then\n"
"      if s._bShowSkill==false then return 'hidden' end\n"
"      local cd=tonumber(s._CountDownCache) or 0\n"
"      if id==11010 then if s.bInCD and cd>1.0 then return 'cd:'..string.format('%.3f',cd) end; return 'ready:'..i end\n"
"      if s.bInCD then return 'cd:'..string.format('%.3f',cd) end\n"
"      return 'ready:'..i\n"
"    end\n"
"  end\n"
"  return 'none'\n"
"end\n"
"function __xke_qj_px()\n"
"  local oke,res=pcall(function()\n"
"    local v=__xke_view(); if not v then return 'noview' end\n"
"    local idx=nil\n"
"    for i=1,#v.tSkillScriptList do local s=v.tSkillScriptList[i]\n"
"      if type(s)=='table' then\n"
"        local ok,e=pcall(function() return s.nCurrentSkillID end)\n"
"        if ok and tostring(e)=='11009' then\n"
"          local okt,tg=pcall(function() return s.bShowTriggerSkill end)\n"
"          if okt and tg~=false then idx=i; break end\n"
"        end\n"
"      end\n"
"    end\n"
"    if not idx then return 'wait' end\n"
"    local s=v.tSkillScriptList[idx]\n"
"    local a,r=pcall(function() s:OnPress(true) end)\n"
"    if not a then _G.__xke_qj_err=r; return 'err' end\n"
"    local t0=os.clock()\n"
"    while os.clock()-t0 < 0.015 do end\n"
"    pcall(function() s:OnPress(false) end)\n"
"    _G.__xke_cur=s; _G.__xke_curi=idx; _G.__xke_prelv=-1\n"
"    return 'ok:px:'..idx\n"
"  end)\n"
"  if oke then return res end\n"
"  _G.__xke_qj_err=res\n"
"  return 'err'\n"
"end\n"
"function __xke_qj_errinfo()\n"
"  local r=_G.__xke_qj_err\n"
"  if r==nil then return '-' end\n"
"  local t=type(r)\n"
"  local o={'type='..t}\n"
"  local s=''\n"
"  pcall(function() s=tostring(r) end)\n"
"  if #s>0 then\n"
"    s=s:gsub('[^%w%p ]','?')\n"
"    o[#o+1]='msg='..s:sub(1,140)\n"
"  end\n"
"  if t=='table' then\n"
"    for _,k in ipairs({'msg','message','Message','description','name'}) do\n"
"      local v=nil\n"
"      pcall(function() v=r[k] end)\n"
"      if v~=nil then local q=''\n"
"        pcall(function() q=tostring(v) end)\n"
"        q=q:gsub('[^%w%p ]','?')\n"
"        o[#o+1]=k..'='..q:sub(1,100)\n"
"      end\n"
"    end\n"
"  end\n"
"  return table.concat(o,' ')\n"
"end\n"
"function __xke_qj_px_done()\n"
"  local s=_G.__xke_cur\n"
"  if type(s)=='table' then pcall(function() s:OnPress(false) end) end\n"
"  _G.__xke_cur=nil\n"
"  return 'ok'\n"
"end\n"
"function __xke_qj_pxstate()\n"
"  local v=__xke_view(); if not v then return 'noview' end\n"
"  local s=nil; local idx=0\n"
"  for i=1,#v.tSkillScriptList do local t=v.tSkillScriptList[i]\n"
"    if type(t)=='table' then\n"
"      local ok,e=pcall(function() return t.nCurrentSkillID end)\n"
"      if ok and tostring(e)=='11009' then s=t; idx=i; break end\n"
"    end\n"
"  end\n"
"  if not s then return 'nil' end\n"
"  local a,id=pcall(function() return s.nCurrentSkillID end)\n"
"  local b,tg=pcall(function() return s.bShowTriggerSkill end)\n"
"  local c,sh=pcall(function() return s._bShowSkill end)\n"
"  local d,bc=pcall(function() return s.bInCD end)\n"
"  local e,cd=pcall(function() return s._CountDownCache end)\n"
"  return 'idx='..idx..','..tostring(a and id or '?')..',trig='..tostring(b and tg or '?')..',show='..tostring(c and sh or '?')..',inCD='..(d and tostring(bc) or '?')..',cd='..(e and tostring(cd) or '?')\n"
"end\n"
"function __xke_qj_slotdump()\n"
"  local v=__xke_view(); if not v then return 'noview' end\n"
"  local found=nil; local idxs={}\n"
"  for i=1,#v.tSkillScriptList do local s=v.tSkillScriptList[i]\n"
"    if type(s)=='table' then\n"
"      local ok,e=pcall(function() return s.nCurrentSkillID end)\n"
"      if ok and tostring(e)=='11009' then idxs[#idxs+1]=i; if not found then found=s end end\n"
"    end\n"
"  end\n"
"  if not found then return 'nil idxs='..table.concat(idxs,',') end\n"
"  local o={'idxs='..table.concat(idxs,',')}; local n=0\n"
"  local ok=pcall(function()\n"
"    for k2,val in pairs(found) do\n"
"      local t=type(val)\n"
"      if t~='function' and t~='table' and t~='userdata' then\n"
"        n=n+1\n"
"        if n<=60 then o[#o+1]=tostring(k2)..'='..tostring(val) end\n"
"      end\n"
"    end\n"
"  end)\n"
"  if not ok then return 'pairs_err' end\n"
"  local cfg=found.tCurrentSkillConfig\n"
"  o[#o+1]='cfgtype='..type(cfg)\n"
"  if type(cfg)=='table' then\n"
"    local m=0\n"
"    pcall(function()\n"
"      for k3,v3 in pairs(cfg) do\n"
"        local t3=type(v3)\n"
"        if t3~='function' and t3~='table' and t3~='userdata' then\n"
"          m=m+1\n"
"          if m<=40 then o[#o+1]='cfg.'..tostring(k3)..'='..tostring(v3) end\n"
"        end\n"
"      end\n"
"    end)\n"
"  end\n"
"  return table.concat(o,' ')\n"
"end\n"
"function __xke_bar()\n"
"  local ok,v=pcall(function() return UINavigateHelper.FindViewByID(226) end)\n"
"  if not ok or not v or not v.view then return -1 end\n"
"  local tr=v.view.transform\n"
"  local ok2,arr=pcall(function() return tr:GetComponentsInChildren('UISlider',true) end)\n"
"  if not ok2 or not arr or arr.Length==0 then return -2 end\n"
"  local ok3,val=pcall(function() return arr[1].value end)\n"
"  if ok3 and val~=nil then return val end\n"
"  return -3\n"
"end\n"
"function __yqf_down(slot)\n"
"  local v=__xke_view(); if not v then return 'noview' end\n"
"  local s=v.tSkillScriptList[slot]\n"
"  if type(s)~='table' then return 'noslot' end\n"
"  if s._bShowSkill==false then return 'hidden' end\n"
"  local pre=__xke_cd(s); local lv=__xke_lv(s)\n"
"  local ok,e=pcall(function() s:OnPress(true) end)\n"
"  if not ok then return 'err:'..tostring(e) end\n"
"  _G.__xke_cur=s; _G.__xke_curi=slot; _G.__xke_prelv=lv\n"
"  return 'ok:'..slot..':'..string.format('%.3f',pre)..':'..lv..':'..tostring(s.nCurrentSkillID)\n"
"end\n"
"function __yqf_check(slot)\n"
"  local v=__xke_view(); if not v then return 'noview' end\n"
"  local s=v.tSkillScriptList[slot]\n"
"  if type(s)~='table' then return 'gone' end\n"
"  local lv=__xke_lv(s); local plv=_G.__xke_prelv or -1\n"
"  if plv>=0 and lv>=0 and lv<plv then return 'lv:'..plv..'->'..lv end\n"
"  return 'cd:'..string.format('%.3f',__xke_cd(s))\n"
"end\n"
"function __yqf_slot(slot)\n"
"  local v=__xke_view(); if not v then return 'noview' end\n"
"  local s=v.tSkillScriptList[slot]\n"
"  if type(s)~='table' then return 'gone' end\n"
"  if s._bShowSkill==false then return 'hidden' end\n"
"  local cd=tonumber(s._CountDownCache) or 0\n"
"  if s.bInCD and cd>0 then return 'cd:'..string.format('%.3f',cd) end\n"
"  return 'ready'\n"
"end\n"
"function __yqf_ft()\n"
"  local v=__xke_view(); if not v then return '0' end\n"
"  for i=1,#v.tSkillScriptList do local s=v.tSkillScriptList[i]\n"
"    if type(s)=='table' and s.nCurrentSkillID==9764 and s._bShowSkill~=false then\n"
"      local ok,tg=pcall(function() return s.bShowTriggerSkill end)\n"
"      if ok and tg~=false then return '1:'..i end\n"
"    end\n"
"  end\n"
"  return '0'\n"
"end\n"
"function __xke_repress_slot(slot)\n"
"  local v=__xke_view(); if not v then return 'noview' end\n"
"  local s=v.tSkillScriptList[slot]\n"
"  if type(s)~='table' then return 'noslot' end\n"
"  local ok,e=pcall(function() s:OnPress(true) end)\n"
"  if not ok then return 'err:'..tostring(e) end\n"
"  local t0=os.clock(); while os.clock()-t0<0.015 do end\n"
"  pcall(function() s:OnPress(false) end)\n"
"  return 'ok'\n"
"end\n"
"function __yqf_quick_slot(slot, ms)\n"
"  local r=__yqf_down(slot)\n"
"  if type(r)=='string' and r:sub(1,3)=='ok:' then\n"
"    local t0=os.clock(); while os.clock()-t0<(ms/1000) do end\n"
"    __xke_up()\n"
"  end\n"
"  return r\n"
"end\n"
"function __yqf_id(slot)\n"
"  local v=__xke_view(); if not v then return '' end\n"
"  local s=v.tSkillScriptList[slot]\n"
"  if type(s)~='table' then return '' end\n"
"  return tostring(s.nCurrentSkillID)\n"
"end\n"
"return 'defs-ok'";

static NSArray *gXKECSeq = nil;
static NSArray *gXKECGaps = nil;
static int gXKECIdx = 0, gXKECPhase = 0, gXKECCurId = 0;
static double gXKECPre = 0, gXKECDownt = 0, gXKECTrigt = 0, gXKECNextAt = 0, gXKECBarStart = 0;
static BOOL gXKECHasPending = NO, gXKECBarHigh = NO;
static double gXKECBarThresh = 0.20;
static NSTimer *gXKECTimer = nil;
// ---- v192 王遗风(kind=37) 模式：按 Android q20 实测的 wang_seq.py 逻辑移植 ----
static BOOL gXKECWang = NO;
static BOOL gWPending = NO, gWHolding = NO, gWNormal = NO;
static BOOL gWPA = NO;            // v203：普攻真实按住中（跨帧）
static double gWPAEnd = 0;        // 松开时间
static double gWPendStart = 0;    // v212：本次 pending 开始时间（2.5s 兜底）
static int gWCurId = 0, gWIdx = 0;
static double gWPre = 0, gWNextAt = 0, gWTrigStart = 0, gWSkillT = 0, gWHoldStart = 0;

// ---- 祁进(kind=10) 一键循环：安卓实测 90 秒 15 轮验证版 ----
// 2=1965(剑冲阴阳), 1=1100401(三环套月), 凭虚=11009, 3=11006(无我无剑), 4=11010(八荒归原)
// 不含普攻 11001；只新增祁进分支，公共函数与其它侠客路径不动。
static BOOL gXKECQiJin = NO;
static BOOL gQJWaiting = NO;
static int  gQJCurId = 0;
static double gQJPre = 0, gQJNextAt = 0, gQJWaitStart = 0, gQJRepressAt = 0, gQJReadyStart = 0;
static int  gQJStage = 0, gQJIdx = 0;      // 0=BASE 1=PAD3241 2=PXLOOP
static NSArray *gQJSeq = nil;
static int  gQJBarId = 0;
static BOOL gQJBarPhase = NO;
static double gQJBarStart = 0, gQJBarPrev = -1;
static BOOL gQJBarHigh = NO;
static int  gQJBarDropFrames = 0, gQJHoldMs = 0;
static int  gQJWaitLogged = 0;
static double gQJErrLogAt = 0;

static void XKECQiJinLoadSeq(void) {
    // v226: 3→2→1 起手，然后一直 凭虚→3→2→4→1（不再有 4→3→2 路径）
    if (gQJStage == 2) gQJSeq = @[@11009, @11006, @1965, @11010, @1100401]; // 凭虚→3→2→4→1
    else               gQJSeq = @[@11006, @1965, @1100401];                  // 起手 3→2→1
    gQJIdx = 0; gQJReadyStart = 0; gQJWaitLogged = 0;
}
static void XKECQiJinEnterBar(int id) {
    if (id == 1100401) { // 1 技能读条到 0.085 打断接凭虚
        gQJBarPhase = YES; gQJBarStart = CFAbsoluteTimeGetCurrent();
        gQJBarId = id; gQJBarHigh = NO; gQJBarPrev = -1; gQJBarDropFrames = 0; gQJHoldMs = 0;
    } else if (id == 11006) { // 3 技能三连击后 0.9s
        gQJBarPhase = YES; gQJBarStart = CFAbsoluteTimeGetCurrent();
        gQJBarId = id; gQJBarPrev = -1; gQJBarDropFrames = 0; gQJHoldMs = 900;
    }
}
static void XKECQiJinAdvance(void) {
    gQJWaiting = NO; gQJCurId = 0; gQJIdx++; gQJReadyStart = 0; gQJWaitLogged = 0;
    if (gQJIdx >= (int)gQJSeq.count) {
        // 起手 2→1 打完 → 进 凭虚→3→2→4→1；此后一直是它
        gQJStage = 2;
        XKECQiJinLoadSeq();
    }
    gQJNextAt = CFAbsoluteTimeGetCurrent();
}
static NSString *XKECQiJinAvail(int id) {
    NSString *r = XKELuaStr([NSString stringWithFormat:@"return __xke_qj_avail(%d)", id]);
    return (r.length) ? r : @"";
}
static void XKECTickQiJin(void) {
    if (!gXKEComboRunning || !gQJSeq.count) return;
    NSTimeInterval t = CFAbsoluteTimeGetCurrent();
    if (t < gQJNextAt) return;
    // 1) 读条/三连击等待：1 技能读到 0.085 打断读条直接接凭虚
    if (gQJBarPhase) {
        NSString *bs = XKELuaStr(@"return tostring(__xke_bar())");
        double bv = bs.length ? [bs doubleValue] : -1;
        BOOL done = NO;
        if (gQJHoldMs > 0) {
            done = (t - gQJBarStart) * 1000.0 >= gQJHoldMs;
        } else {
            if (bv > 0.085) gQJBarHigh = YES;
            done = (gQJBarHigh && bv >= 0 && bv <= 0.085);
        }
        BOOL force = (!gQJHoldMs) && (t - gQJBarStart) > 2.7;
        if (done || force || (t - gQJBarStart) > 5.0) {
            XKELog(@"连招 祁进 读条完成 id=%d v=%.3f%@", gQJBarId, bv, force ? @" (2.7s兜底)" : @"");
            gQJBarPhase = NO; gQJBarHigh = NO; gQJBarPrev = -1; gQJBarDropFrames = 0; gQJHoldMs = 0;
            gQJNextAt = t;
        }
        return;
    }
    // 2) 等待已按下的技能触发
    if (gQJWaiting) {
        NSString *c = XKELuaStr([NSString stringWithFormat:@"return __xke_check(%d)", gQJCurId]);
        BOOL trig = NO;
        if (c.length) {
            if ([c hasPrefix:@"changed:"] || [c isEqualToString:@"gone"] || [c hasPrefix:@"lv:"]) trig = YES;
            else if ([c hasPrefix:@"cd:"]) {
                double post = [[c substringFromIndex:3] doubleValue];
                if (post - gQJPre >= 1.0 || (post > 0 && gQJPre == 0)) trig = YES;
            }
        }
        if (gQJCurId == 11009) {
            // 凭虚按下后等 trig 变 false 或槽位消失才算放出
            NSString *pd = XKELuaStr(@"local s=_G.__xke_cur; if type(s)~='table' then return '1' end; local ok,tg=pcall(function() return s.bShowTriggerSkill end); return (ok and tg==false) and '1' or '0'");
            if ([c isEqualToString:@"gone"] || [c isEqualToString:@"changed:nil"] || [c hasPrefix:@"changed:-1"] || (pd.length && [pd isEqualToString:@"1"])) {
                XKELuaStr(@"return __xke_qj_px_done()");
                XKELog(@"连招 祁进 触发 凭虚 %@", c);
                XKECQiJinEnterBar(11009); XKECQiJinAdvance();
                return;
            }
            if (t >= gQJRepressAt) { XKELuaStr(@"return __xke_qj_px()"); gQJRepressAt = t + 0.400; }
            if (t - gQJWaitStart > 2.500) { XKELuaStr(@"return __xke_qj_px_done()"); XKECQiJinAdvance(); }
            return;
        }
        if (trig && ((![c hasPrefix:@"cd:"]) || ([[c substringFromIndex:3] doubleValue] - gQJPre) >= 1.0)) {
            XKELuaStr(@"return __xke_up()");
            XKELog(@"连招 祁进 触发 %d %@", gQJCurId, c);
            XKECQiJinEnterBar(gQJCurId); XKECQiJinAdvance(); return;
        }
        if (t >= gQJRepressAt) {
            XKELuaStr([NSString stringWithFormat:@"return __xke_repress(%d)", gQJCurId]);
            gQJRepressAt = t + 0.400;
        }
        if (t - gQJWaitStart > 2.500) {
            XKELuaStr(@"return __xke_up()");
            XKELog(@"连招 祁进 等待超时 %d -> 跳过", gQJCurId);
            XKECQiJinAdvance();
        }
        return;
    }
    int id = [gQJSeq[gQJIdx] intValue];
    // 3) 走到 4(11010)：剩余 CD>5s 跳过（原逻辑保留）
    if (id == 11010) {
        NSString *va4 = XKECQiJinAvail(11010);
        if ([va4 hasPrefix:@"cd:"] && [[va4 substringFromIndex:3] doubleValue] > 5.0) {
            XKELog(@"连招 祁进 4剩余CD>5s->跳过4 (%@)", va4);
            XKECQiJinAdvance(); return;
        }
    }
    // 4) 凭虚(11009) 槽7触发技能：等点亮再按（按失败要退避，不能 30ms 连点刷 GCD）
    if (id == 11009) {
        if (gQJReadyStart <= 0) gQJReadyStart = t;
        double waited = t - gQJReadyStart;
        NSString *px = @"backoff";
        if (t >= gQJRepressAt) px = XKELuaStr(@"return __xke_qj_px()");
        if (px.length && [px hasPrefix:@"ok:px"]) {
            gQJCurId = 11009; gQJWaiting = YES; gQJWaitStart = t; gQJRepressAt = t + 0.400; gQJPre = 0; gQJWaitLogged = 0;
            XKELog(@"连招 祁进 按下 凭虚 %@", px);
        } else {
            if (![px isEqualToString:@"backoff"]) {
                if (px.length == 0 || ![px isEqualToString:@"wait"]) {
                    gQJRepressAt = t + 0.800;   // 按失败/异常退避，避免连点刷 GCD
                    if (t - gQJErrLogAt > 1.0) {
                        gQJErrLogAt = t;
                        XKELog(@"连招 祁进 凭虚按失败 %@", px ?: @"nil");
                    }
                }
            }
            if (waited > 2.0) {
                XKELog(@"连招 祁进 凭虚等待超时->跳过");
                gQJReadyStart = 0;
                XKECQiJinAdvance();
            } else {
                if ((int)waited > gQJWaitLogged) {
                    gQJWaitLogged = (int)waited;
                    NSString *st = XKELuaStr(@"return __xke_qj_pxstate()");
                    XKELog(@"连招 祁进 凭虚等待%ds slot7=%@ px=%@", gQJWaitLogged, st ?: @"-", px ?: @"-");
                }
                gQJNextAt = t + 0.030;
            }
        }
        return;
    }
    NSString *va = XKECQiJinAvail(id);
    if ([va isEqualToString:@"hidden"] || [va isEqualToString:@"none"]) {
        XKELog(@"连招 祁进 跳过不可用 %d (%@)", id, va);
        XKECQiJinAdvance(); return;
    }
    if (![va hasPrefix:@"ready:"]) { gQJNextAt = t + 0.020; return; }
    NSString *r = XKELuaStr([NSString stringWithFormat:@"return __xke_down(%d)", id]);
    if (r.length && [r hasPrefix:@"ok:"]) {
        // v215: 15ms 后松手放到主队列，不阻塞当前帧（按住时长与原来一致）
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.015 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ XKELuaStr(@"return __xke_up()"); });
        NSArray *p = [r componentsSeparatedByString:@":"];
        gQJPre = p.count >= 3 ? [p[2] doubleValue] : 0;
        gQJCurId = id; gQJWaiting = YES; gQJWaitStart = t; gQJRepressAt = t + 0.400;
        XKELog(@"连招 祁进 按下 %d %@", id, r);
    } else {
        gQJNextAt = t + 0.030;
    }
}



// ---- 叶琦菲(kind=40) 一键循环（最终版，与安卓 ivW05 完全一致）----
// 安卓实测：8 圈顺序一致、锋涛 100% 接 3 横刀后、2技能 CD 自然等均值 0.54s、DPS 256349（与基准 256375 持平）
// SEQ（槽位）= 3,5,4,1,3,5,4,2,1,2 ；intervals（到达后最少等 ms）= 0,150,720,150,120,60,150,0,0,130
static BOOL gXKECYQF = NO;
static int  gYQFIdx = 0;
static BOOL gYQFWaiting = NO, gYQFBarPhase = NO, gYQFBarHigh = NO, gYQFPaDown = NO;
static BOOL gYQFFtWait = NO, gYQFS2Wait = NO;
static int  gYQFCurSlot = 0, gYQFBarRetries = 0, gYQFExpectHD = 0;
static double gYQFPre = 0, gYQFNextAt = 0, gYQFWaitStart = 0, gYQFRepressAt = 0;
static double gYQFBarStart = 0, gYQFBarRetryAt = 0, gYQFRelAt = 0;
static double gYQFPaEnd = 0, gYQFFtEnd = 0, gYQFFtWinEnd = 0, gYQFS2End = 0;
static double gYQFLastSkillAt = 0, gYQFArriveAt = 0, gYQFLastPressT = 0;
static NSArray *gYQFSeq = nil, *gYQFIntervals = nil;

static void XKECYQFReset(void) {
    gYQFIdx = 0;
    gYQFWaiting = NO; gYQFBarPhase = NO; gYQFBarHigh = NO; gYQFPaDown = NO;
    gYQFFtWait = NO; gYQFS2Wait = NO;
    gYQFCurSlot = 0; gYQFBarRetries = 0; gYQFExpectHD = 0;
    gYQFPre = 0; gYQFWaitStart = 0; gYQFRepressAt = 0;
    gYQFBarStart = 0; gYQFBarRetryAt = 0; gYQFRelAt = 0;
    gYQFPaEnd = 0; gYQFFtEnd = 0; gYQFFtWinEnd = 0; gYQFS2End = 0;
    gYQFLastSkillAt = 0; gYQFArriveAt = 0; gYQFLastPressT = 0;
    gYQFSeq = @[@3, @5, @4, @1, @3, @5, @4, @2, @1, @2];
    gYQFIntervals = @[@0, @150, @720, @150, @120, @60, @150, @0, @0, @130];
    NSTimeInterval now = CFAbsoluteTimeGetCurrent();
    gYQFNextAt = now; gYQFArriveAt = now; gYQFLastPressT = now;
}
static void XKECYQFAdvance(void) {
    gYQFWaiting = NO; gYQFCurSlot = 0;
    gYQFIdx++;
    if (gYQFIdx >= (int)gYQFSeq.count) gYQFIdx = 0;
    NSTimeInterval now = CFAbsoluteTimeGetCurrent();
    NSTimeInterval iv = gYQFIntervals[gYQFIdx] ? [gYQFIntervals[gYQFIdx] doubleValue] : 0;
    gYQFArriveAt = now;
    gYQFNextAt = now + iv / 1000.0;
}
static void XKECTickYQF(void) {
    if (!gXKEComboRunning || !gYQFSeq.count) return;
    NSTimeInterval t = CFAbsoluteTimeGetCurrent();
    // 0) 锋涛窗口：只在横刀 3 技能(9774)触发确认后开启；窗口内立即轮询，优先于 nextAt 早退
    if (gYQFFtWinEnd > 0) {
        if (t > gYQFFtWinEnd) {
            gYQFFtWinEnd = 0;
            NSTimeInterval nx = (gYQFLastPressT > 0 ? gYQFLastPressT : t) + (gYQFIntervals[gYQFIdx] ? [gYQFIntervals[gYQFIdx] doubleValue] : 0) / 1000.0;
            gYQFNextAt = (nx > t ? nx : t);
            gYQFArriveAt = gYQFNextAt;
            if (gYQFNextAt > t) return;
        } else {
            NSString *fsw = XKELuaStr(@"return __yqf_ft()");
            if (fsw.length && [fsw hasPrefix:@"1"]) {
                gYQFFtWinEnd = 0;
                NSArray *fp = [fsw componentsSeparatedByString:@":"];
                int fslot = fp.count >= 2 ? [fp[1] intValue] : 0;
                NSString *rw = fslot > 0 ? XKELuaStr([NSString stringWithFormat:@"return __yqf_down(%d)", fslot]) : nil;
                if (rw.length && [rw hasPrefix:@"ok:"]) {
                    gYQFCurSlot = fslot;
                    gYQFFtWait = YES; gYQFFtEnd = t + 1.200;   // ftHold = 1200ms
                    gYQFLastPressT = t;
                    gYQFRelAt = t + 0.015; gYQFNextAt = t + 0.015;
                    XKELog(@"连招 叶琦菲 按下 锋涛流影 槽%d", fslot);
                    return;
                }
                XKELog(@"连招 叶琦菲 锋涛按下失败 %@", rw ?: @"nil");
            }
            gYQFNextAt = t + 0.020; return;
        }
    }
    if (t < gYQFNextAt) return;
    // 0.5) 平a 按住中 → 松开 + 横刀自检（与安卓一致）
    if (gYQFPaDown) {
        if (t >= gYQFPaEnd) {
            XKELuaStr(@"return __xke_up()"); gYQFPaDown = NO; gYQFLastPressT = t;
            XKECYQFAdvance();
            NSTimeInterval iv = gYQFIntervals[gYQFIdx] ? [gYQFIntervals[gYQFIdx] doubleValue] : 0;
            int nslot = [gYQFSeq[gYQFIdx] intValue];
            if (nslot == 3 || nslot == 4 || nslot == 5) {
                NSString *idc = XKELuaStr([NSString stringWithFormat:@"return __yqf_id(%d)", nslot]);
                if ([idc isEqualToString:@"9761"] || [idc isEqualToString:@"9766"] || [idc isEqualToString:@"9763"]) {
                    XKELuaStr(@"return __yqf_quick_slot(1,15)");
                    gYQFPaDown = YES; gYQFPaEnd = t + 0.320; gYQFLastPressT = t;
                    gYQFNextAt = t + 0.320; gYQFArriveAt = gYQFNextAt;
                    XKELog(@"连招 叶琦菲 平a 后横刀自检补按槽1 (原id=%@)", idc);
                    return;
                }
            }
            double nx = gYQFNextAt > (t + iv / 1000.0) ? gYQFNextAt : (t + iv / 1000.0);
            gYQFNextAt = nx; gYQFArriveAt = nx;
        }
        return;
    }
    if (gYQFRelAt > 0 && t >= gYQFRelAt) { XKELuaStr(@"return __xke_up()"); gYQFRelAt = 0; }
    // 1) 锋涛段等待：ftHold 后按 intervals 计算下一拍（与安卓 ftDone 分支一致）
    if (gYQFFtWait) {
        if (t >= gYQFFtEnd) {
            gYQFFtWait = NO;
            NSTimeInterval iv = gYQFIntervals[gYQFIdx] ? [gYQFIntervals[gYQFIdx] doubleValue] : 0;
            NSTimeInterval nx0 = (gYQFLastPressT > 0 ? gYQFLastPressT : t) + iv / 1000.0;
            gYQFCurSlot = 0; gYQFNextAt = (nx0 > t ? nx0 : t); gYQFArriveAt = gYQFNextAt;
            gYQFBarPhase = NO; gYQFBarHigh = NO; gYQFBarRetries = 0; gYQFBarRetryAt = 0; gYQFRelAt = 0;
            return;
        } else {
            gYQFNextAt = gYQFFtEnd;
            return;
        }
    }
    // 2) 2 技能固定 750ms
    if (gYQFS2Wait) {
        if (t >= gYQFS2End) {
            gYQFS2Wait = NO; gYQFCurSlot = 0;
            XKECYQFAdvance(); return;
        } else {
            gYQFNextAt = gYQFS2End;
            return;
        }
    }
    // 3) 读条：1/4 技能(含横刀)读到 <=0.02；250ms 后才允许判定高位（防残留读条）
    if (gYQFBarPhase) {
        NSString *bs = XKELuaStr(@"return tostring(__xke_bar())");
        double bv = bs.length ? [bs doubleValue] : -1;
        if (bv > 0.10 && (t - gYQFBarStart) > 0.250) gYQFBarHigh = YES;
        if (gYQFBarHigh) {
            double thr = (gYQFCurSlot == 2 || gYQFCurSlot == 5) ? 0.02 : 0.10;
            if (bv >= 0 && bv <= thr) {
                gYQFBarPhase = NO; gYQFBarHigh = NO;
                XKECYQFAdvance(); return;
            }
            gYQFNextAt = t + 0.025; return;
        }
        if (t - gYQFBarStart > 0.800 && t >= gYQFBarRetryAt) {
            if (gYQFBarRetries < 4) {
                gYQFBarRetries++;
                XKELuaStr([NSString stringWithFormat:@"return __yqf_quick_slot(%d,15)", gYQFCurSlot]);
                gYQFBarRetryAt = t + 0.800;
                gYQFNextAt = t + 0.025; return;
            }
            gYQFBarPhase = NO; gYQFBarHigh = NO;
            XKECYQFAdvance(); return;
        }
        gYQFNextAt = t + 0.025; return;
    }
    // 4) 无读条等待触发确认（CD 跳变）
    if (gYQFWaiting) {
        NSString *c = XKELuaStr([NSString stringWithFormat:@"return __yqf_check(%d)", gYQFCurSlot]);
        BOOL trig = NO;
        if (c.length) {
            if ([c hasPrefix:@"changed:"] || [c isEqualToString:@"gone"] || [c hasPrefix:@"lv:"]) trig = YES;
            else if ([c hasPrefix:@"cd:"]) {
                double post = [[c substringFromIndex:3] doubleValue];
                if (post - gYQFPre >= 1.0 || (post > 0 && gYQFPre == 0)) trig = YES;
            }
        }
        if (trig) {
            XKELuaStr(@"return __xke_up()");
            if (gYQFCurSlot == 4 && gYQFExpectHD == 1 && gYQFFtWinEnd <= 0) gYQFFtWinEnd = t + 1.500;
            XKECYQFAdvance(); return;
        }
        if (t >= gYQFRepressAt) {
            XKELuaStr([NSString stringWithFormat:@"return __xke_repress_slot(%d)", gYQFCurSlot]);
            gYQFRepressAt = t + 0.400;
        }
        if (t - gYQFWaitStart > 2.500) {
            XKELuaStr(@"return __xke_up()");
            XKELog(@"连招 叶琦菲 等待超时 槽%d -> 下一拍", gYQFCurSlot);
            XKECYQFAdvance();
        }
        gYQFNextAt = t + 0.025; return;
    }
    // 5) 平a = 槽1（gate 460ms、按下 15ms、持住 300ms）
    int slot = [gYQFSeq[gYQFIdx] intValue];
    if (slot == 1) {
        double gate = gYQFLastSkillAt + 0.460;
        if (t < gate) { gYQFNextAt = gate; return; }
        NSString *pv = XKELuaStr(@"return __yqf_slot(1)");
        if (pv.length == 0 || ![pv hasPrefix:@"ready"]) { gYQFNextAt = t + 0.020; return; }
        NSString *rq = XKELuaStr(@"return __yqf_quick_slot(1,15)");
        if (rq.length && [rq hasPrefix:@"ok:"]) {
            gYQFPaDown = YES; gYQFPaEnd = t + 0.300; gYQFLastPressT = t;
        } else {
            gYQFNextAt = t + 0.030;
        }
        return;
    }
    // 6) 技能：槽内 ready 才按
    NSString *rv = XKELuaStr([NSString stringWithFormat:@"return __yqf_slot(%d)", slot]);
    if (rv.length == 0 || ![rv hasPrefix:@"ready"]) { gYQFNextAt = t + 0.020; return; }
    NSString *r3 = XKELuaStr([NSString stringWithFormat:@"return __yqf_down(%d)", slot]);
    if (r3.length && [r3 hasPrefix:@"ok:"]) {
        NSArray *p = [r3 componentsSeparatedByString:@":"];
        gYQFPre = p.count >= 3 ? [p[2] doubleValue] : 0;
        NSString *idNow = p.count >= 5 ? p[4] : @"";
        BOOL hasBar = [idNow isEqualToString:@"9760"] || [idNow isEqualToString:@"9761"]
                   || [idNow isEqualToString:@"9772"] || [idNow isEqualToString:@"10433"];
        gYQFCurSlot = slot;
        gYQFLastSkillAt = t; gYQFLastPressT = t;
        gYQFExpectHD = [idNow isEqualToString:@"9774"] ? 1 : 0;
        if (hasBar) {
            if (slot == 3) {
                gYQFS2Wait = YES; gYQFS2End = t + 0.750;
                gYQFRelAt = t + 0.015; gYQFNextAt = t + 0.015;
            } else {
                gYQFBarPhase = YES; gYQFBarStart = t; gYQFBarHigh = NO;
                gYQFBarRetries = 0; gYQFBarRetryAt = 0;
                gYQFRelAt = t + 0.015; gYQFNextAt = t + 0.015;
            }
        } else {
            gYQFWaiting = YES; gYQFWaitStart = t; gYQFRepressAt = t + 0.400;
            gYQFRelAt = t + 0.015; gYQFNextAt = t + 0.015;
        }
    } else {
        gYQFNextAt = t + 0.030;
    }
}

static void XKECTickWang(void) {
    if (!gXKEComboRunning || !gXKECSeq.count) return;
    NSTimeInterval t = CFAbsoluteTimeGetCurrent();
    if (t < gWNextAt) return;
    // 0) 普攻按住中 → 到点松开
    if (gWPA) {
        if (t >= gWPAEnd) {
            XKELuaStr(@"return __xke_pa_up()");
            gWPA = NO;
            gWNextAt = t + 0.030;   // v208: 100→30ms
        }
        return;
    }
    // 1) 技能后 1 次普攻（跨帧按住 150ms）
    if (gWNormal) {
        NSString *rq = XKELuaStr(@"return __xke_pa_down()");
        XKELog(@"连招 普攻按住 %@", rq ?: @"nil");
        gWNormal = NO;
        gWPA = YES; gWPAEnd = t + 0.150;   // v210: 150ms（够出第一下普攻，不加长）
        return;
    }
    // 2) 等触发
    if (gWPending) {
        NSString *c = XKELuaStr([NSString stringWithFormat:@"return __xke_check(%d)", gWCurId]);
        BOOL trig = NO;
        if (c.length) {
            if ([c hasPrefix:@"changed:"] || [c isEqualToString:@"gone"] || [c hasPrefix:@"lv:"]) trig = YES;
            else if ([c hasPrefix:@"cd:"]) {
                double post = [[c substringFromIndex:3] doubleValue];
                if (post - gWPre >= 1.0 || (post > 0 && gWPre == 0)) trig = YES;
            }
        }
        if (trig) {
            XKELuaStr(@"return __xke_up()");
            gWPending = NO;
            XKELog(@"连招 触发 %d %@", gWCurId, c);
            gWIdx = (gWIdx + 1) % (int)gXKECSeq.count;
            gWSkillT = t;
            gWNormal = YES;   // 技能后 1 次普攻（跨帧按住150ms）
            gWNextAt = t;
            return;
        }
        if (t - gWPendStart > 2.500) {   // v212：兜底——2.5s 还没触发 → 清 pending 回到 avail
            gWPending = NO;
            gWNextAt = t;
            return;
        }
        if (t - gWTrigStart > 0.400) {
            // v213：重按超时 80→400ms —— 施法延迟可达 260~890ms，等它结算；否则 2 充能技能会"一按两放"多扣充能
            // 重按前再确认一次：充能/CD 若已变化 → 说明已经放出去了，只等触发，不补按
            gWTrigStart = t;
            NSString *rr = XKELuaStr([NSString stringWithFormat:@"return __xke_repress(%d)", gWCurId]);
            XKELog(@"连招 重按 %d %@", gWCurId, rr ?: @"nil");
            gWNextAt = t + 0.020;
        }
        return;
    }
    // 2) 当前技能
    int id = [gXKECSeq[gWIdx] intValue];
    NSString *va = XKELuaStr([NSString stringWithFormat:@"return __xke_avail(%d)", id]);
    if (!va.length) { gWNextAt = t + 0.030; return; }
    if (![va hasPrefix:@"ready:"]) {
        if (id == 9627 || id == 9626) {
            if ([va isEqualToString:@"none"]) {   // 槽位没了 = 已经放出去
                XKELog(@"连招 触发 %d (槽位已消失) %@", id, va);
                gWIdx = (gWIdx + 1) % (int)gXKECSeq.count;
                gWSkillT = t;
                gWNextAt = t;
                return;
            }
            if (t - gWSkillT < 0.900) { gWNextAt = t + 0.030; return; }
            XKELog(@"连招 跳过 %d(未触发) %@", id, va);
            gWIdx = (gWIdx + 1) % (int)gXKECSeq.count;
            gWSkillT = t;
            gWNextAt = t;
            return;
        }
        // v206：等 CD / 等充能——不跳过（跳过会乱序），该等就等；按住普攻 150ms（跨帧）
        if (!gWPA) {
            NSString *rh = XKELuaStr(@"return __xke_pa_down()");
            if (rh.length && [rh hasPrefix:@"ok:"]) { gWPA = YES; gWPAEnd = t + 0.150; }
        }
        gWNextAt = t + 0.020;
        return;
    }
    // 3) 按技能
    NSString *r = XKELuaStr([NSString stringWithFormat:@"return __xke_down(%d)", id]);
    if (r.length && [r hasPrefix:@"ok:"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.015 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ XKELuaStr(@"return __xke_up()"); });
        NSArray *p = [r componentsSeparatedByString:@":"];
        gWPre = p.count >= 3 ? [p[2] doubleValue] : 0;
        gWCurId = id; gWTrigStart = t; gWPendStart = t;
        gWPending = YES;
        XKELog(@"连招 按下 %d %@", id, r);
    } else {
        gWNextAt = t + 0.030;
    }
}

static void XKECNextSkill(void) {
    int doneIdx = gXKECIdx;
    gXKECIdx = (gXKECIdx + 1) % (int)gXKECSeq.count;
    gXKECHasPending = NO;
    gXKECPhase = 1;
    NSTimeInterval now = CFAbsoluteTimeGetCurrent();
    double gap = 0;
    if (doneIdx >= 0 && doneIdx < (int)gXKECGaps.count) gap = [gXKECGaps[doneIdx] doubleValue] / 1000.0;
    gXKECNextAt = now + gap;
    int nextId = [gXKECSeq[gXKECIdx] intValue];
    // 9538 -> 13519：等读条快满再接
    if (gXKECCurId == 9538 && nextId == 13519 && gXKECBarThresh > 0) {
        gXKECPhase = 4; gXKECBarStart = now; gXKECBarHigh = NO;
    }
}

static void XKECTick(void) {
    if (!gXKEComboRunning || !gXKECSeq.count) return;
    NSTimeInterval now = CFAbsoluteTimeGetCurrent();
    // 1) 有挂起的按下：持续检测是否触发（可迟到）
    if (gXKECHasPending) {
        NSString *c = XKELuaStr([NSString stringWithFormat:@"return __xke_check(%d)", gXKECCurId]);
        if (c.length) {
            BOOL trig = NO;
            if ([c hasPrefix:@"changed:"] || [c isEqualToString:@"gone"]) trig = YES;
            else if ([c hasPrefix:@"cd:"]) {
                double post = [[c substringFromIndex:3] doubleValue];
                if (post - gXKECPre >= 1.0) trig = YES;
            }
            if (trig) {
                // v189：触发恰好发生在 up 阶段(该抬手那帧)时，必须先补一次 OnPress(false)，
                // 否则该技能保持按下状态(nPressStartTime 不归零) -> 几秒后游戏弹出技能详情。
                if (gXKECPhase == 2) XKELuaStr(@"return __xke_up()");
                XKELog(@"连招 触发 %d (%@, pre=%.2f, dt=%.0fms, ph=%d)", gXKECCurId, c, gXKECPre, (now - gXKECDownt)*1000, gXKECPhase);
                XKECNextSkill();
                return;
            }
        }
    }
    // 2) 状态机
    switch (gXKECPhase) {
        case 1: { // 按下
            if (now < gXKECNextAt) break;
            int id = [gXKECSeq[gXKECIdx] intValue];
            NSString *r = XKELuaStr([NSString stringWithFormat:@"return __xke_down(%d)", id]);
            if (r && [r hasPrefix:@"ok:"]) {
                NSArray *p = [r componentsSeparatedByString:@":"];
                gXKECPre = p.count >= 3 ? [p[2] doubleValue] : 0;
                gXKECCurId = id; gXKECDownt = now; gXKECHasPending = YES;
                gXKECPhase = 2; gXKECNextAt = now + 0.010;
                XKELog(@"连招 按下 %d %@", id, r);
            } else if (r && ([r hasPrefix:@"none"] || [r hasPrefix:@"hidden"])) {
                if (id == 8213) { XKELog(@"连招 跳过 8213(未触发)"); XKECNextSkill(); }
                else gXKECNextAt = now + 0.030;
            } else {
                gXKECNextAt = now + 0.030;
            }
            break;
        }
        case 2: { // 抬起
            if (now < gXKECNextAt) break;
            XKELuaStr(@"return __xke_up()");
            gXKECPhase = 3; gXKECTrigt = now;
            break;
        }
        case 3: { // 没触发 -> 重新点
            if (now - gXKECTrigt > 0.090) { gXKECPhase = 1; gXKECNextAt = now; }   // v199: 150→90ms
            break;
        }
        case 4: { // 等读条快满
            NSString *b = XKELuaStr(@"return tostring(__xke_bar())");
            double v = b.length ? [b doubleValue] : -1;
            if (v > gXKECBarThresh) gXKECBarHigh = YES;
            if (gXKECBarHigh && v >= 0 && v <= gXKECBarThresh) {
                XKELog(@"连招 读条完成 %.3f -> 接 13519", v);
                gXKECPhase = 1; gXKECNextAt = now;
            } else if (now - gXKECBarStart > 1.85) {
                XKELog(@"连招 读条1.85秒兜底(读数%.3f) -> 接 13519", v);
                gXKECPhase = 1; gXKECNextAt = now;
            } else if (now - gXKECBarStart > 3.5) {
                XKELog(@"连招 读条超时 %.3f", v);
                gXKECPhase = 1; gXKECNextAt = now;
            }
            break;
        }
        default: break;
    }
}

static int XKECaptainKind(void) {
    NSString *r = nil;
    @try {
        r = XKELuaStr(@"local a,cp=pcall(function() return UserData.GetLocalCaptainCardPlayer() end) if a and cp then local b,k=pcall(function() return cp.kind end) return tostring(b and k or 'NA') end return 'NA'");
    } @catch (NSException *e) { r = nil; }
    return (r.length && ![r isEqualToString:@"NA"]) ? [r intValue] : 0;
}
// v192：一个侠客(kind)一套循环；没存过：kind 37(王遗风)=王遗风主循环，其余(含 33 叶英)=叶英循环
static NSArray *XKECSeqForKind(int kind) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *key = [NSString stringWithFormat:@"xke_combo_seq_%d", kind];
    NSString *str = [ud stringForKey:key];
    if (!str.length) {
        if (kind == 37) str = @"9623,9621,9622,9624,9623,9622,9621,9623,9622,9624,9627,9622";
        else if (kind == 10) str = @"1965,1100401,11009,11010,11006";
        else if (kind == 40) str = @"9761,9766,9763,9754,9761,9766,9763,9760,9754,9760";
        else str = @"8208,8167,9538,13519,8210,8213,8167,9538";
        [ud setObject:str forKey:key];
        [ud synchronize];
        XKELog(@"连招 侠客kind=%d 首次使用，写入默认循环", kind);
    }
    // v192 兜底：v190 曾误把叶英(kind 33)的默认写成王遗风循环，发现就纠正回来
    if (kind == 33 && ![str hasPrefix:@"8208,"]) {
        str = @"8208,8167,9538,13519,8210,8213,8167,9538";
        [ud setObject:str forKey:key];
        [ud synchronize];
        XKELog(@"连招 修正 kind33 叶英循环");
    }
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *seg in [str componentsSeparatedByString:@","]) {
        int v = [seg intValue];
        if (v > 0) [out addObject:@(v)];
    }
    if (!out.count) [out addObjectsFromArray:@[@8208, @8167, @9538, @13519, @8210, @8213, @8167, @9538]];
    return out;
}
// ---- v193 连招选择：跟随当前侠客(默认) / 锁定某套；名字可备注 ----
static NSArray *XKEComboKinds(void) { return @[@10, @33, @37, @40]; }
static BOOL XKEComboFollowGet(void) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if ([ud objectForKey:@"xke_combo_follow"] == nil) return YES;
    return [ud boolForKey:@"xke_combo_follow"];
}
static void XKEComboFollowSet(BOOL v) {
    [[NSUserDefaults standardUserDefaults] setBool:v forKey:@"xke_combo_follow"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}
static int XKEComboSelGet(void) {
    return (int)[[NSUserDefaults standardUserDefaults] integerForKey:@"xke_combo_sel"];
}
static void XKEComboSelSet(int k) {
    [[NSUserDefaults standardUserDefaults] setInteger:k forKey:@"xke_combo_sel"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}
static NSString *XKEComboNameGet(int kind) {
    NSString *s = [[NSUserDefaults standardUserDefaults] stringForKey:[NSString stringWithFormat:@"xke_combo_name_%d", kind]];
    if (s.length) return s;
    if (kind == 10) return @"祁进连招";
    if (kind == 40) return @"叶琦菲连招";
    if (kind == 37) return @"王遗风连招";
    if (kind == 33) return @"叶英连招";
    return [NSString stringWithFormat:@"连招%d", kind];
}
static void XKEComboNameSet(int kind, NSString *v) {
    NSString *k = [NSString stringWithFormat:@"xke_combo_name_%d", kind];
    if (v.length) [[NSUserDefaults standardUserDefaults] setObject:v forKey:k];
    else [[NSUserDefaults standardUserDefaults] removeObjectForKey:k];
    [[NSUserDefaults standardUserDefaults] synchronize];
}
static NSString *XKEComboSelLabel(void) {
    if (XKEComboFollowGet()) return @"跟随侠客";
    int k = XKEComboSelGet();
    return k > 0 ? XKEComboNameGet(k) : @"未选";
}

static NSArray *XKEComboKinds(void);
static void XKECStart(void) {
    int kind = XKECaptainKind();
    if (!XKEComboFollowGet()) {
        int sel = XKEComboSelGet();
        NSArray *valid = XKEComboKinds();
        BOOL ok = NO;
        for (NSNumber *n in valid) if ([n intValue] == sel) { ok = YES; break; }
        if (ok) kind = sel;
        else { XKEComboFollowSet(YES); }
    }
    gXKECSeq = XKECSeqForKind(kind);
    gXKECWang = (kind == 37);
    gXKECQiJin = (kind == 10);
    gXKECYQF = (kind == 40);
    if (gXKECYQF) XKECYQFReset();
    if (gXKECQiJin) {
        gQJStage = 0; gQJIdx = 0; gQJWaiting = NO; gQJCurId = 0;
        gQJBarPhase = NO; gQJBarHigh = NO; gQJBarPrev = -1; gQJBarDropFrames = 0; gQJHoldMs = 0;
        gQJNextAt = CFAbsoluteTimeGetCurrent();
        XKECQiJinLoadSeq();
    }
    gWPending = NO; gWHolding = NO; gWNormal = NO; gWCurId = 0; gWPre = 0;
    gWPA = NO; gWPAEnd = 0; gWPendStart = 0;
    gWNextAt = CFAbsoluteTimeGetCurrent(); gWTrigStart = 0; gWSkillT = 0; gWHoldStart = 0;
    gWIdx = 0;
    NSMutableArray *gaps = [NSMutableArray array];
    for (NSUInteger i = 0; i < gXKECSeq.count; i++) [gaps addObject:@0];
    gXKECGaps = gaps;
    // 读条阈值：可调参数 xke_combo_bar_thresh（v196 默认 0.27；旧的 0.20 也自动升到 0.27）
    double bt = [[NSUserDefaults standardUserDefaults] doubleForKey:@"xke_combo_bar_thresh"];
    if (bt <= 0.0 || bt > 1.0) bt = 0.27;
    if (bt > 0.195 && bt < 0.205) bt = 0.27;
    gXKECBarThresh = bt;
    NSString *r = nil;
    @try { r = XKELuaStr([NSString stringWithUTF8String:kXKECHelperLua]); } @catch (NSException *e) { r = [e reason]; }
    XKELog(@"连招 初始化 -> %@ (kind=%d 步数=%lu 读条阈值=%.2f)", r ?: @"nil", kind, (unsigned long)gXKECSeq.count, gXKECBarThresh);
    if (gXKECQiJin) {
    }
    gXKEComboRunning = YES;
    gXKEComboGen++;
    gXKECIdx = 0; gXKECPhase = 1; gXKECHasPending = NO; gXKECCurId = 0; gXKECPre = 0;
    gXKECNextAt = CFAbsoluteTimeGetCurrent();
    if (gXKECTimer) { [gXKECTimer invalidate]; gXKECTimer = nil; }
    gXKECTimer = [NSTimer scheduledTimerWithTimeInterval:0.03 repeats:YES block:^(NSTimer *t) {
        @try { if (gXKECWang) XKECTickWang(); else if (gXKECQiJin) XKECTickQiJin(); else if (gXKECYQF) XKECTickYQF(); else XKECTick(); } @catch (NSException *e) { XKELog(@"连招 tick 异常: %@", [e reason]); }
    }];
    if (gXKECWang) {
        XKELog(@"连招 槽位 %@", XKELuaStr(@"return __xke_slots()") ?: @"nil");
        for (NSNumber *n in @[@9622, @9624, @9627]) {
            NSString *d = XKELuaStr([NSString stringWithFormat:@"return __xke_dbg(%d)", [n intValue]]);
            XKELog(@"连招 调试 %@", d ?: @"nil");
        }
    }
    XKELog(@"★ 自定义连招开始（kind=%d 步数=%lu 读条<=%.2f）", kind, (unsigned long)gXKECSeq.count, gXKECBarThresh);
}

static void XKECStop(void) {
    // 先立刻停 tick 与运行标志，抬手放到下一轮主队列，点击后立刻返回不卡手
    gXKEComboRunning = NO;
    gXKEComboGen++;
    if (gXKECTimer) { [gXKECTimer invalidate]; gXKECTimer = nil; }
    BOOL wh = gWHolding, wpa = gWPA, qjw = gQJWaiting;
    BOOL yqfw = gYQFWaiting || gYQFBarPhase || gYQFS2Wait || gYQFPaDown || gYQFFtWait;
    int qjid = gQJCurId;
    gWHolding = NO; gWPA = NO; gQJWaiting = NO;
    gYQFWaiting = NO; gYQFBarPhase = NO; gYQFS2Wait = NO; gYQFPaDown = NO; gYQFFtWait = NO; gYQFFtWinEnd = 0;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (wh) { XKELuaStr(@"return __xke_release()"); }
        if (wpa) { XKELuaStr(@"return __xke_pa_up()"); }
        if (qjw) {
            if (qjid == 11009) XKELuaStr(@"return __xke_qj_px_done()");
            else XKELuaStr(@"return __xke_up()");
        }
        if (yqfw) { XKELuaStr(@"return __xke_up()"); }
    });
    XKELog(@"■ 自定义连招停止");
}

@implementation XKEComboHelper
- (void)toggleCombo:(id)s {
    @try { [self toggleComboSafe]; } @catch (NSException *e) {
        XKELog(@"★ 连招开关异常(已拦截): %@ %@", [e name], [e reason]);
    }
}
- (void)toggleComboSafe {
    // v187：自定义连招引擎（UIBattleSkill:OnPress + CD跳变判定 + 9538读条等待）
    if (gXKEComboRunning) {
        // 先更新按钮反馈再停，点击后立即有响应
        [xkeComboBtn setTitle:@"▶连招" forState:UIControlStateNormal];
        [xkeComboBtn setTitleColor:[UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1]
                           forState:UIControlStateNormal];
        if (xkeDrawerBtn) xkeDrawerBtn.alpha = 0.55;   // v199：关闭 → 半透明
        XKECStop();
    } else {
        [xkeComboBtn setTitle:@"■停止" forState:UIControlStateNormal];
        [xkeComboBtn setTitleColor:[UIColor colorWithRed:1.0 green:0.45 blue:0.35 alpha:1]
                           forState:UIControlStateNormal];
        if (xkeDrawerBtn) xkeDrawerBtn.alpha = 1.0;    // v199：运行中 → 原图不透明
        XKECStart();
    }
}
- (void)comboToast:(NSString *)msg {
    @try {
        UILabel *toast = [[UILabel alloc] initWithFrame:CGRectMake(0, [xkeWindow bounds].size.height*0.42,
                            [xkeWindow bounds].size.width, 40)];
        toast.text = msg;
        toast.textColor = [UIColor whiteColor];
        toast.backgroundColor = [UIColor colorWithWhite:0 alpha:0.85];
        toast.textAlignment = NSTextAlignmentCenter;
        toast.font = [UIFont boldSystemFontOfSize:15];
        [xkeWindow addSubview:toast];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5*NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [toast removeFromSuperview]; });
    } @catch (NSException *e) {}
}
@end

#pragma mark - ===== v187 抽屉式功能面板 + 长按固定到主屏 =====
static NSArray *XKEDrawerItems(void) {
    return @[
      @{@"key":@"combo",    @"title":@"一键连招"},
      @{@"key":@"combo_sel",@"title":[NSString stringWithFormat:@"连招：%@", XKEComboSelLabel()]},
      @{@"key":@"wardrobe", @"title":@"装扮"},
      @{@"key":@"list",     @"title":@"ID对照表"},
      @{@"key":@"new",      @"title":@"新建侠客"},
      @{@"key":@"hide",     @"title":@"隐藏全部"},
      @{@"key":@"hidehero", @"title":@"隐藏切人"},
    ];
}
static int XKEPinItemIndex(NSString *key) {
    NSArray *items = XKEDrawerItems();
    for (int i = 0; i < (int)items.count; i++)
        if ([items[i][@"key"] isEqualToString:key]) return i;
    return -1;
}
static NSArray *XKEPinKeys(void) {
    NSString *s = [[NSUserDefaults standardUserDefaults] stringForKey:@"xke_pin_keys"];
    return s.length ? [s componentsSeparatedByString:@","] : @[];
}
static void XKEPinKeysSet(NSArray *a) {
    [[NSUserDefaults standardUserDefaults] setObject:[a componentsJoinedByString:@","] forKey:@"xke_pin_keys"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}
static void XKEXToast(NSString *msg) {
    @try {
        UILabel *toast = [[UILabel alloc] initWithFrame:CGRectMake(0, [xkeWindow bounds].size.height*0.42,
                            [xkeWindow bounds].size.width, 40)];
        toast.text = msg;
        toast.textColor = [UIColor whiteColor];
        toast.backgroundColor = [UIColor colorWithWhite:0 alpha:0.85];
        toast.textAlignment = NSTextAlignmentCenter;
        toast.font = [UIFont boldSystemFontOfSize:15];
        [xkeWindow addSubview:toast];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5*NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [toast removeFromSuperview]; });
    } @catch (NSException *e) {}
}
static void XKEDoToggleCombo(void) {
    if (xkeComboHelper) [xkeComboHelper toggleCombo:nil];
}
static void XKEDoOpenWardrobe(void) {
    if (xkeWardrobeHelper) [xkeWardrobeHelper open:nil];
}
static void XKEAddPinnedButton(int idx) {
    NSArray *items = XKEDrawerItems();
    if (idx < 0 || idx >= (int)items.count) return;
    NSDictionary *it = items[idx];
    NSString *key = it[@"key"];
    UIFont *f = [UIFont boldSystemFontOfSize:16];
    CGFloat w = [it[@"title"] sizeWithAttributes:@{NSFontAttributeName:f}].width + 20;
    XKEDragBtn *b = [XKEDragBtn buttonWithType:UIButtonTypeCustom];
    [b setFrame:CGRectMake(0, 0, w, 34)];
    [b setTitle:it[@"title"] forState:UIControlStateNormal];
    [b setTitleColor:[UIColor colorWithRed:0.55 green:0.85 blue:1 alpha:1] forState:UIControlStateNormal];
    [b setBackgroundColor:[UIColor colorWithWhite:0.15 alpha:0.8]];
    [[b layer] setCornerRadius:5];
    [[b layer] setBorderColor:[UIColor colorWithRed:0.55 green:0.85 blue:1 alpha:1].CGColor];
    [[b layer] setBorderWidth:1.5];
    [b.titleLabel setFont:f];
    b.tag = idx;
    [b addTarget:xkeHelper action:@selector(drawerItemTap:) forControlEvents:UIControlEventTouchUpInside];
    NSString *pk = [NSString stringWithFormat:@"xke_pin_pos_%@", key];
    [(XKEDragBtn *)b setPosKey:pk];
    CGPoint c = CGPointMake(90, 120 + idx*42);
    NSString *ps = [[NSUserDefaults standardUserDefaults] stringForKey:pk];
    if (ps) { NSArray *a=[ps componentsSeparatedByString:@","]; if (a.count==2) c=CGPointMake([a[0] floatValue],[a[1] floatValue]); }
    [b setCenter:c];
    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:xkeHelper action:@selector(pinLong:)];
    [lp setMinimumPressDuration:0.7];
    [b addGestureRecognizer:lp];
    [b addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:b action:@selector(onPan:)]];
    [xkePass addSubview:b];
    if (xkePinnedBtns) [xkePinnedBtns addObject:b];
    if ([key isEqualToString:@"combo"]) {
        xkeComboBtn = b;   // 连招开关按钮（标题随状态更新）
        if (gXKEComboRunning) {
            [b setTitle:@"■停止" forState:UIControlStateNormal];
            [b setTitleColor:[UIColor colorWithRed:1.0 green:0.45 blue:0.35 alpha:1] forState:UIControlStateNormal];
        }
    }
}
static void XKECloseDrawer(void) {
    [xkeDrawerMask removeFromSuperview];
    xkeDrawerMask = nil;
    xkeDrawerBox = nil;
    gHit.overlayActive = NO;
}
static void XKEOpenDrawer(void) {
    if (xkeDrawerMask || gHit.overlayActive) return;
    CGRect sf = [xkeWindow bounds];
    xkeDrawerMask = [[UIView alloc] initWithFrame:sf];
    xkeDrawerMask.backgroundColor = [UIColor colorWithWhite:0 alpha:0.45];
    [xkeWindow addSubview:xkeDrawerMask];
    gHit.overlayActive = YES;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:xkeHelper action:@selector(drawerMaskTap:)];
    [tap setCancelsTouchesInView:NO];
    [xkeDrawerMask addGestureRecognizer:tap];

    NSArray *items = XKEDrawerItems();
    CGFloat pw = MIN(330, sf.size.width - 24), rowH = MIN(54, (sf.size.height - 80) / (items.count + 1));
    CGFloat ph = 44 + items.count * rowH + 10;
    CGFloat x0 = (sf.size.width - pw) / 2;
    CGFloat y0 = (sf.size.height - ph) / 2;
    UIView *box = [[UIView alloc] initWithFrame:CGRectMake(x0, y0, pw, ph)];
    box.backgroundColor = [UIColor colorWithRed:0.08 green:0.09 blue:0.13 alpha:0.98];
    [[box layer] setCornerRadius:10];
    [[box layer] setBorderColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1].CGColor];
    [[box layer] setBorderWidth:1.2];
    [xkeDrawerMask addSubview:box];
    xkeDrawerBox = box;

    UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(10, 6, pw-50, 22)];
    t.text = @"功能抽屉（长按一项 = 固定到主屏）";
    t.textColor = [UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1];
    t.font = [UIFont boldSystemFontOfSize:12];
    [box addSubview:t];
    UIButton *x = [UIButton buttonWithType:UIButtonTypeSystem];
    [x setFrame:CGRectMake(pw-34, 4, 28, 24)];
    [x setTitle:@"✕" forState:UIControlStateNormal];
    [x setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [x setBackgroundColor:[UIColor colorWithRed:0.75 green:0.15 blue:0.15 alpha:1]];
    [[x layer] setCornerRadius:5];
    [x addTarget:xkeHelper action:@selector(closeDrawer:) forControlEvents:UIControlEventTouchUpInside];
    [box addSubview:x];

    NSArray *pins = XKEPinKeys();
    for (int i = 0; i < (int)items.count; i++) {
        NSDictionary *it = items[i];
        CGFloat yy = 40 + i * rowH;
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        [b setFrame:CGRectMake(10, yy, pw-20, 44)];
        [b setBackgroundColor:[UIColor colorWithWhite:0.15 alpha:0.95]];
        [[b layer] setCornerRadius:6];
        [[b layer] setBorderColor:[UIColor colorWithRed:0.45 green:0.6 blue:0.8 alpha:1].CGColor];
        [[b layer] setBorderWidth:1];
        BOOL pinned = [pins containsObject:it[@"key"]];
        [b setTitle:[NSString stringWithFormat:@"%@%@", it[@"title"], pinned ? @"  ✓已固定" : @""]
            forState:UIControlStateNormal];
        [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [b.titleLabel setFont:[UIFont boldSystemFontOfSize:16]];
        b.tag = i;
        [b addTarget:xkeHelper action:@selector(drawerItemTap:) forControlEvents:UIControlEventTouchUpInside];
        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:xkeHelper action:@selector(drawerItemLong:)];
        [lp setMinimumPressDuration:0.6];
        [b addGestureRecognizer:lp];
        [box addSubview:b];
    }
}


#pragma mark - ===== v193 连招选择面板 / 备注名字 =====

static void XKEComboSelClose(void) {
    [xkeCselMask removeFromSuperview];
    xkeCselMask = nil; xkeCselBox = nil;
    gHit.overlayActive = NO;
}

static void XKEBuildComboSel(void) {
    XKEComboSelClose();
    if (gHit.overlayActive) return;
    CGRect sf = [xkeWindow bounds];
    xkeCselMask = [[UIView alloc] initWithFrame:sf];
    xkeCselMask.backgroundColor = [UIColor colorWithWhite:0 alpha:0.45];
    [xkeWindow addSubview:xkeCselMask];
    gHit.overlayActive = YES;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:xkeHelper action:@selector(cselMaskTap:)];
    [tap setCancelsTouchesInView:NO];
    [xkeCselMask addGestureRecognizer:tap];

    NSArray *kinds = XKEComboKinds();
    CGFloat pw = MIN(320, sf.size.width - 24), rowH = MIN(48, (sf.size.height - 120) / (kinds.count + 2));
    CGFloat ph = 44 + (1 + kinds.count) * rowH + 10;
    CGFloat x0 = (sf.size.width - pw) / 2, y0 = (sf.size.height - ph) / 2;
    UIView *box = [[UIView alloc] initWithFrame:CGRectMake(x0, y0, pw, ph)];
    box.backgroundColor = [UIColor colorWithRed:0.08 green:0.09 blue:0.13 alpha:0.98];
    [[box layer] setCornerRadius:10];
    [[box layer] setBorderColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1].CGColor];
    [[box layer] setBorderWidth:1.2];
    [xkeCselMask addSubview:box];
    xkeCselBox = box;

    UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(12, 8, pw-60, 22)];
    t.text = @"连招选择";
    t.textColor = [UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1];
    t.font = [UIFont boldSystemFontOfSize:13];
    [box addSubview:t];
    UIButton *x = [UIButton buttonWithType:UIButtonTypeSystem];
    [x setFrame:CGRectMake(pw-34, 4, 28, 24)];
    [x setTitle:@"✕" forState:UIControlStateNormal];
    [x setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [x setBackgroundColor:[UIColor colorWithRed:0.75 green:0.15 blue:0.15 alpha:1]];
    [[x layer] setCornerRadius:5];
    [x addTarget:xkeHelper action:@selector(cselClose:) forControlEvents:UIControlEventTouchUpInside];
    [box addSubview:x];

    BOOL follow = XKEComboFollowGet();
    int sel = XKEComboSelGet();

    UIButton *fb = [UIButton buttonWithType:UIButtonTypeSystem];
    [fb setFrame:CGRectMake(10, 40, pw-20, 44)];
    [fb setBackgroundColor:[UIColor colorWithWhite:0.15 alpha:0.95]];
    [[fb layer] setCornerRadius:6];
    [[fb layer] setBorderColor:[UIColor colorWithRed:0.45 green:0.6 blue:0.8 alpha:1].CGColor];
    [[fb layer] setBorderWidth:1];
    [fb setTitle:[NSString stringWithFormat:@"%@ 跟随当前侠客", follow ? @"✓" : @"○"] forState:UIControlStateNormal];
    [fb setTitleColor:(follow ? [UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1] : [UIColor whiteColor]) forState:UIControlStateNormal];
    [fb.titleLabel setFont:[UIFont boldSystemFontOfSize:16]];
    fb.tag = 100;
    [fb addTarget:xkeHelper action:@selector(cselTap:) forControlEvents:UIControlEventTouchUpInside];
    [box addSubview:fb];

    for (int i = 0; i < (int)kinds.count; i++) {
        int kind = [kinds[i] intValue];
        CGFloat yy = 40 + (i+1) * rowH;
        BOOL chosen = (!follow && sel == kind);
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        [b setFrame:CGRectMake(10, yy, pw-20, 44)];
        [b setBackgroundColor:[UIColor colorWithWhite:0.15 alpha:0.95]];
        [[b layer] setCornerRadius:6];
        [[b layer] setBorderColor:[UIColor colorWithRed:0.45 green:0.6 blue:0.8 alpha:1].CGColor];
        [[b layer] setBorderWidth:1];
        [b setTitle:[NSString stringWithFormat:@"%@ %@", chosen ? @"✓" : @"", XKEComboNameGet(kind)] forState:UIControlStateNormal];
        [b setTitleColor:(chosen ? [UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1] : [UIColor whiteColor]) forState:UIControlStateNormal];
        [b.titleLabel setFont:[UIFont boldSystemFontOfSize:16]];
        b.tag = kind;
        [b addTarget:xkeHelper action:@selector(cselTap:) forControlEvents:UIControlEventTouchUpInside];
        [box addSubview:b];
        UIButton *rn = [UIButton buttonWithType:UIButtonTypeSystem];
        [rn setFrame:CGRectMake(pw-60, yy, 48, 44)];
        [rn setTitle:@"改名" forState:UIControlStateNormal];
        [rn setTitleColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1] forState:UIControlStateNormal];
        [rn.titleLabel setFont:[UIFont boldSystemFontOfSize:12]];
        rn.tag = kind;
        [rn addTarget:xkeHelper action:@selector(cselRename:) forControlEvents:UIControlEventTouchUpInside];
        [box addSubview:rn];
    }
}

static void XKEBuildComboRename(int kind) {
    [xkeCrenMask removeFromSuperview];
    xkeCrenMask = nil; xkeCrenTf = nil;
    xkeCrenKind = kind;
    CGRect sf = [xkeWindow bounds];
    xkeCrenMask = [[UIView alloc] initWithFrame:sf];
    xkeCrenMask.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55];
    [xkeWindow addSubview:xkeCrenMask];
    gHit.overlayActive = YES;
    CGFloat rbw = MIN(280, sf.size.width - 40);
    UIView *box = [[UIView alloc] initWithFrame:CGRectMake((sf.size.width-rbw)/2, sf.size.height*0.28, rbw, 150)];
    box.backgroundColor = [UIColor colorWithRed:0.08 green:0.09 blue:0.13 alpha:0.98];
    [[box layer] setCornerRadius:10];
    [[box layer] setBorderColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1].CGColor];
    [[box layer] setBorderWidth:1.2];
    [xkeCrenMask addSubview:box];
    UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(12, 8, 256, 22)];
    t.text = @"连招备注名字";
    t.textColor = [UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1];
    t.font = [UIFont boldSystemFontOfSize:13];
    [box addSubview:t];
    UITextField *tf = [[UITextField alloc] initWithFrame:CGRectMake(12, 40, 256, 34)];
    [tf setBorderStyle:UITextBorderStyleRoundedRect];
    [tf setBackgroundColor:[UIColor whiteColor]];
    [tf setTextColor:[UIColor blackColor]];
    [tf setTextAlignment:NSTextAlignmentCenter];
    [tf setFont:[UIFont systemFontOfSize:14]];
    [tf setText:XKEComboNameGet(kind)];
    [box addSubview:tf];
    xkeCrenTf = tf;
    UIButton *ok = [UIButton buttonWithType:UIButtonTypeSystem];
    [ok setFrame:CGRectMake(150, 92, 110, 36)];
    [ok setTitle:@"确定" forState:UIControlStateNormal];
    [ok setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [ok setBackgroundColor:[UIColor colorWithRed:0.2 green:0.5 blue:0.9 alpha:1]];
    [[ok layer] setCornerRadius:6];
    [ok addTarget:xkeHelper action:@selector(crenOk:) forControlEvents:UIControlEventTouchUpInside];
    [box addSubview:ok];
    UIButton *cc = [UIButton buttonWithType:UIButtonTypeSystem];
    [cc setFrame:CGRectMake(20, 92, 110, 36)];
    [cc setTitle:@"取消" forState:UIControlStateNormal];
    [cc setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [cc setBackgroundColor:[UIColor colorWithWhite:0.3 alpha:1]];
    [[cc layer] setCornerRadius:6];
    [cc addTarget:xkeHelper action:@selector(crenCancel:) forControlEvents:UIControlEventTouchUpInside];
    [box addSubview:cc];
    [tf becomeFirstResponder];
}

static void XKEBuildUI(void) {
    if (xkeWindow) return;
    if (!xkeHelper) xkeHelper = [[XKEHelper alloc] init];
    if (!xkeWardrobeHelper) xkeWardrobeHelper = [[XKEWardrobeHelper alloc] init];
    if (!xkeComboHelper) xkeComboHelper = [[XKEComboHelper alloc] init];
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
    // 首次安装(无 xke_count) 默认 3 个；之后以磁盘值为准，可为 0
    int n;
    if ([[NSUserDefaults standardUserDefaults] objectForKey:@"xke_count"] == nil) n = 3;
    else n = (int)[[NSUserDefaults standardUserDefaults] integerForKey:@"xke_count"];
    if (n < 0) n = 0; if (n > 12) n = 12;
    for (int i = 0; i < n; i++) XKEAddHeroButton(i);

    // ★ v192：iPhone 辅助触控式小圆点 —— 单击打开功能抽屉，双击直接运行一键连招
    UIFont *fSmall = [UIFont boldSystemFontOfSize:14];
    CGFloat lh = 26;
    xkeDrawerBtn = [XKEDragBtn buttonWithType:UIButtonTypeCustom];
    CGFloat dw = 58;
    [xkeDrawerBtn setFrame:CGRectMake(0, 0, dw, dw)];
    CGPoint dc = CGPointMake(ls.width - 58, ls.height*0.36);
    NSString *dps = [[NSUserDefaults standardUserDefaults] stringForKey:@"xke_drawer_pos"];
    if (dps) { NSArray *a=[dps componentsSeparatedByString:@","]; if (a.count==2) dc=CGPointMake([a[0] floatValue],[a[1] floatValue]); }
    [xkeDrawerBtn setCenter:dc];
    [(XKEDragBtn *)xkeDrawerBtn setPosKey:@"xke_drawer_pos"];
    [xkeDrawerBtn setTitle:@"" forState:UIControlStateNormal];
    [xkeDrawerBtn setBackgroundColor:[UIColor clearColor]];
    [[xkeDrawerBtn layer] setBorderWidth:0.0];
    [xkeDrawerBtn setClipsToBounds:NO];
    // v193：原版辅助触控图标（透明 PNG，base64 内嵌）
    NSData *dotIconData = [[NSData alloc] initWithBase64EncodedString:[NSString stringWithUTF8String:kXKEDotIconB64] options:0];
    UIImage *dotIconImg = dotIconData ? [UIImage imageWithData:dotIconData] : nil;
    if (dotIconImg) {
        [xkeDrawerBtn setImage:dotIconImg forState:UIControlStateNormal];
        [xkeDrawerBtn setImage:dotIconImg forState:UIControlStateHighlighted];
        [xkeDrawerBtn setAdjustsImageWhenHighlighted:NO];
        [xkeDrawerBtn setContentMode:UIViewContentModeScaleAspectFit];
    }
    [xkeDrawerBtn setAlpha:0.55];   // v199：闲置=半透明（降低透明度）；运行中=原图不透明
    [xkeDrawerBtn addTarget:xkeHelper action:@selector(dotTapped:) forControlEvents:UIControlEventTouchUpInside];
    UILongPressGestureRecognizer *dlp = [[UILongPressGestureRecognizer alloc] initWithTarget:xkeHelper action:@selector(dotLong:)];
    dlp.minimumPressDuration = 0.6;
    [xkeDrawerBtn addGestureRecognizer:dlp];
    [xkeDrawerBtn addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:xkeDrawerBtn action:@selector(onPan:)]];
    [xkePass addSubview:xkeDrawerBtn];

    // 已固定的功能按钮（长按抽屉里的项可固定到主屏；长按固定按钮可取消）
    xkePinnedBtns = [NSMutableArray array];
    NSUserDefaults *ud0 = [NSUserDefaults standardUserDefaults];
    if ([ud0 objectForKey:@"xke_pin_keys"] == nil) {
        XKEPinKeysSet(@[@"combo", @"wardrobe"]);   // 首次默认固定 连招+装扮
    }
    for (NSString *k in XKEPinKeys()) {
        int idx = XKEPinItemIndex(k);
        if (idx >= 0) XKEAddPinnedButton(idx);
    }

    // 状态提示对象保留（各处赋值安全），但★ 不再显示绿色状态字
    xkeStatus = [[UILabel alloc] initWithFrame:CGRectMake(0,0,1,1)];
    [xkeStatus setHidden:YES];

    XKERebuildHitTable();
    [xkeWindow setHidden:NO];
    XKELog(@"v192 UI 创建, base=0x%lx 侠客数=%d 小圆点版就绪", (unsigned long)XKEBase(), n);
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


// ★ 音量键恢复：监听 AVAudioSession 的 outputVolume（公开 API，音量键必触发）
static void *XKEVolumeKVOContext = &XKEVolumeKVOContext;
@interface XKEVolumeObserver : NSObject
@end
static XKEVolumeObserver *xkeVolObserver = nil;
@implementation XKEVolumeObserver
- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object
                        change:(NSDictionary *)change context:(void *)context {
    if (context == XKEVolumeKVOContext) {
        if (xkeAllHidden) XKESetAllHidden(NO);
    }
}
@end
static void XKESetupVolumeListener(void) {
    xkeVolObserver = [[XKEVolumeObserver alloc] init];
    Class sessionCls = NSClassFromString(@"AVAudioSession");
    id session = nil;
    if (sessionCls && [sessionCls respondsToSelector:@selector(sharedInstance)])
        session = [sessionCls performSelector:@selector(sharedInstance)];
    if (session) {
        @try {
            [session addObserver:xkeVolObserver forKeyPath:@"outputVolume"
                         options:NSKeyValueObservingOptionNew | NSKeyValueObservingOptionOld
                         context:XKEVolumeKVOContext];
        } @catch (NSException *e) { XKELog(@"音量KVO失败: %@", [e reason]); }
    }
    // 私有通知名兜底（不同 iOS 版本）
    for (NSString *name in @[@"AVSystemController_SystemVolumeDidChangeNotification",
                             @"AVSystemController_EffectiveVolumeDidChangeNotification",
                             @"_AVSystemController_AudioVolumeDidChangeNotification"]) {
        [[NSNotificationCenter defaultCenter]
            addObserverForName:name object:nil queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) {
                        if (xkeAllHidden) XKESetAllHidden(NO);
                    }];
    }
}

#pragma mark - ===== 入口 =====
__attribute__((constructor)) static void XKEInit(void) {
    XKELog(@"=== XKE v213（修一按两放：重按80→400ms；普攻按interval槽；pending兜底2.5s）===");
    XKESetupVolumeListener();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3*NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        @try { XKEBuildUI(); }
        @catch (NSException *e) { XKELog(@"异常: %@", [e reason]); }
    });
}
