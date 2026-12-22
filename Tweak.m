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
// ★ v117：恢复 v115 已验证成功逻辑（30s/0.5s），保留补全模板表
//   切图自停判据仅记录日志、不用于停止（v116 常驻失败疑似判据误判）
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
static void XKESetAllHidden(BOOL hidden);
static void XKERebuildHitTable(void);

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
#pragma mark v187 抽屉 / 固定（v192 小圆点：单击开抽屉，双击一键连招）
static int gXKEDotGen = 0;
- (void)dotTapped:(id)s {
    gXKEDotGen++;
    int gen = gXKEDotGen;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.28 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (gen == gXKEDotGen) XKEOpenDrawer();
    });
}
- (void)dotDoubleTapped:(UITapGestureRecognizer *)g {
    if (g.state == UIGestureRecognizerStateRecognized) {
        gXKEDotGen++;
        XKEDoToggleCombo();
    }
}
- (void)openDrawer:(id)s { XKEOpenDrawer(); }
- (void)closeDrawer:(id)s { XKECloseDrawer(); }
- (void)drawerMaskTap:(UITapGestureRecognizer *)g {
    // v188：点在抽屉框内部不算点遮罩（否则会先关抽屉导致按钮点击失效）
    CGPoint pt = [g locationInView:xkeDrawerMask];
    if (xkeDrawerBox && XKEHitContains(pt, [xkeDrawerBox frame])) return;
    XKECloseDrawer();
}
- (void)drawerItemTap:(UIButton *)b {
    NSArray *items = XKEDrawerItems();
    int idx = (int)b.tag;
    if (idx < 0 || idx >= (int)items.count) return;
    NSString *key = items[idx][@"key"];
    XKECloseDrawer();
    if ([key isEqualToString:@"combo"]) XKEDoToggleCombo();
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
        if (xkeHeroBtns) [views addObjectsFromArray:xkeHeroBtns];
        if (xkeDrawerBtn && !xkeDrawerBtn.hidden) [views addObject:xkeDrawerBtn];
        for (UIView *v in xkePinnedBtns) if (!v.hidden) [views addObject:v];
    }
    XKEHitRebuild(views);
}
// ★ 隐藏/显示全部悬浮按键；隐藏时命中表清空 -> 区域完全穿透到游戏
static void XKESetAllHidden(BOOL hidden) {
    xkeAllHidden = hidden;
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
"      if id==9622 or id==9624 then local lv=__xke_lv(s); if lv>0 then return 'ready:'..i end; return 'empty' end\n"
"      if s.bInCD then return 'cd:'..string.format('%.3f',__xke_cd(s)) end\n"
"      return 'ready:'..i\n"
"    end\n"
"  end\n"
"  return 'none'\n"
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
static int gWCurId = 0, gWIdx = 0;
static double gWPre = 0, gWNextAt = 0, gWTrigStart = 0, gWSkillT = 0, gWHoldStart = 0;

static void XKECTickWang(void) {
    if (!gXKEComboRunning || !gXKECSeq.count) return;
    NSTimeInterval t = CFAbsoluteTimeGetCurrent();
    if (t < gWNextAt) return;
    if (gWNormal) {   // 每个技能触发后：1 次 20ms 连点普攻
        XKELuaStr(@"return __xke_quick(9614,20)");
        gWNormal = NO;
        gWNextAt = t + 0.120;
        return;
    }
    if (gWPending) {   // 等触发（可迟到）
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
            gWNormal = YES;      // 先普攻 1 次
            gWNextAt = t;
            return;
        }
        if (t - gWTrigStart > 0.100) {   // 按空 → 连点重试（spam）
            gWPending = NO;
            gWNextAt = t;
        }
        return;
    }
    int id = [gXKECSeq[gWIdx] intValue];
    NSString *va = XKELuaStr([NSString stringWithFormat:@"return __xke_avail(%d)", id]);
    if (!va.length) { gWNextAt = t + 0.020; return; }
    if (![va hasPrefix:@"ready:"]) {
        if (id == 9627 || id == 9626) {   // 触发技没亮 → 等 900ms 后跳过
            if (t - gWSkillT < 0.900) { gWNextAt = t + 0.020; return; }
            XKELog(@"连招 跳过 %d(未触发) %@", id, va);
            gWIdx = (gWIdx + 1) % (int)gXKECSeq.count;
            gWSkillT = t;
            gWNextAt = t;
            return;
        }
        if (!gWHolding) {   // 等 CD → 按住普攻
            NSString *rh = XKELuaStr(@"return __xke_hold(9614)");
            if (rh.length && [rh hasPrefix:@"ok:"]) { gWHolding = YES; gWHoldStart = t; }
        }
        gWNextAt = t + 0.020;
        return;
    }
    if (gWHolding) {   // 下一个技能就绪 → 松开普攻
        XKELuaStr(@"return __xke_release()");
        gWHolding = NO;
        XKELog(@"连招 松开普攻 %.0fms", (t - gWHoldStart) * 1000);
    }
    NSString *r = XKELuaStr([NSString stringWithFormat:@"return __xke_quick(%d,15)", id]);
    if (r.length && [r hasPrefix:@"ok:"]) {
        NSArray *p = [r componentsSeparatedByString:@":"];
        gWPre = p.count >= 3 ? [p[2] doubleValue] : 0;
        gWCurId = id; gWTrigStart = t;
        gWPending = YES;
        XKELog(@"连招 按下 %d %@", id, r);
    } else {
        gWNextAt = t + 0.020;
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
            if (now - gXKECTrigt > 0.150) { gXKECPhase = 1; gXKECNextAt = now; }
            break;
        }
        case 4: { // 等读条快满
            NSString *b = XKELuaStr(@"return tostring(__xke_bar())");
            double v = b.length ? [b doubleValue] : -1;
            if (v > gXKECBarThresh) gXKECBarHigh = YES;
            if (gXKECBarHigh && v >= 0 && v <= gXKECBarThresh) {
                XKELog(@"连招 读条完成 %.3f -> 接 13519", v);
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
static void XKECStart(void) {
    int kind = XKECaptainKind();
    gXKECSeq = XKECSeqForKind(kind);
    gXKECWang = (kind == 37);
    gWPending = NO; gWHolding = NO; gWNormal = NO; gWCurId = 0; gWPre = 0;
    gWNextAt = CFAbsoluteTimeGetCurrent(); gWTrigStart = 0; gWSkillT = 0; gWHoldStart = 0;
    gWIdx = 0;
    NSMutableArray *gaps = [NSMutableArray array];
    for (NSUInteger i = 0; i < gXKECSeq.count; i++) [gaps addObject:@0];
    gXKECGaps = gaps;
    // 读条阈值：可调参数 xke_combo_bar_thresh（默认 0.15）
    double bt = [[NSUserDefaults standardUserDefaults] doubleForKey:@"xke_combo_bar_thresh"];
    if (bt <= 0.0 || bt > 1.0) bt = 0.20;
    gXKECBarThresh = bt;
    NSString *r = nil;
    @try { r = XKELuaStr([NSString stringWithUTF8String:kXKECHelperLua]); } @catch (NSException *e) { r = [e reason]; }
    XKELog(@"连招 初始化 -> %@ (kind=%d 步数=%lu 读条阈值=%.2f)", r ?: @"nil", kind, (unsigned long)gXKECSeq.count, gXKECBarThresh);
    gXKEComboRunning = YES;
    gXKEComboGen++;
    gXKECIdx = 0; gXKECPhase = 1; gXKECHasPending = NO; gXKECCurId = 0; gXKECPre = 0;
    gXKECNextAt = CFAbsoluteTimeGetCurrent();
    if (gXKECTimer) { [gXKECTimer invalidate]; gXKECTimer = nil; }
    gXKECTimer = [NSTimer scheduledTimerWithTimeInterval:0.03 repeats:YES block:^(NSTimer *t) {
        @try { if (gXKECWang) XKECTickWang(); else XKECTick(); } @catch (NSException *e) { XKELog(@"连招 tick 异常: %@", [e reason]); }
    }];
    XKELog(@"★ 自定义连招开始（kind=%d 步数=%lu 读条<=%.2f）", kind, (unsigned long)gXKECSeq.count, gXKECBarThresh);
}

static void XKECStop(void) {
    if (gWHolding) { XKELuaStr(@"return __xke_release()"); gWHolding = NO; }
    gXKEComboRunning = NO;
    gXKEComboGen++;
    if (gXKECTimer) { [gXKECTimer invalidate]; gXKECTimer = nil; }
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
        XKECStop();
        [xkeComboBtn setTitle:@"▶连招" forState:UIControlStateNormal];
        [xkeComboBtn setTitleColor:[UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1]
                           forState:UIControlStateNormal];
        [self comboToast:@"自定义连招已关"];
    } else {
        XKECStart();
        [xkeComboBtn setTitle:@"■停止" forState:UIControlStateNormal];
        [xkeComboBtn setTitleColor:[UIColor colorWithRed:1.0 green:0.45 blue:0.35 alpha:1]
                           forState:UIControlStateNormal];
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
      @{@"key":@"wardrobe", @"title":@"装扮"},
      @{@"key":@"list",     @"title":@"ID对照表"},
      @{@"key":@"new",      @"title":@"新建侠客"},
      @{@"key":@"hide",     @"title":@"隐藏全部"},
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
    CGFloat pw = 330, rowH = 54;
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
    CGFloat dw = 48;
    [xkeDrawerBtn setFrame:CGRectMake(0, 0, dw, dw)];
    CGPoint dc = CGPointMake(ls.width - 48, ls.height*0.36);
    NSString *dps = [[NSUserDefaults standardUserDefaults] stringForKey:@"xke_drawer_pos"];
    if (dps) { NSArray *a=[dps componentsSeparatedByString:@","]; if (a.count==2) dc=CGPointMake([a[0] floatValue],[a[1] floatValue]); }
    [xkeDrawerBtn setCenter:dc];
    [(XKEDragBtn *)xkeDrawerBtn setPosKey:@"xke_drawer_pos"];
    [xkeDrawerBtn setTitle:@"" forState:UIControlStateNormal];
    [xkeDrawerBtn setBackgroundColor:[UIColor colorWithWhite:0.12 alpha:0.72]];
    [[xkeDrawerBtn layer] setCornerRadius:dw/2];
    [[xkeDrawerBtn layer] setBorderColor:[[UIColor whiteColor] colorWithAlphaComponent:0.75].CGColor];
    [[xkeDrawerBtn layer] setBorderWidth:2.0];
    [xkeDrawerBtn setClipsToBounds:YES];
    UIView *dotIn = [[UIView alloc] initWithFrame:CGRectMake((dw-16)/2, (dw-16)/2, 16, 16)];
    dotIn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.9];
    [[dotIn layer] setCornerRadius:8];
    dotIn.userInteractionEnabled = NO;
    [xkeDrawerBtn addSubview:dotIn];
    [xkeDrawerBtn addTarget:xkeHelper action:@selector(dotTapped:) forControlEvents:UIControlEventTouchUpInside];
    UITapGestureRecognizer *dtap = [[UITapGestureRecognizer alloc] initWithTarget:xkeHelper action:@selector(dotDoubleTapped:)];
    dtap.numberOfTapsRequired = 2;
    [xkeDrawerBtn addGestureRecognizer:dtap];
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
    XKELog(@"=== XKE v192 注入（叶英原样 + 王遗风q20 + 小圆点UI）===");
    XKESetupVolumeListener();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3*NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        @try { XKEBuildUI(); }
        @catch (NSException *e) { XKELog(@"异常: %@", [e reason]); }
    });
}
