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

#pragma mark - ===== v159 自动连招（可视化选技能 / 严格CD等待 / 极速）=====
// 连招状态（放在此处，供下面所有连招函数使用）
static int   gXKEComboGen     = 0;   // 代际号：开始/停止都 ++，旧 tick 自动退出
static int   gXKEComboIndex   = 0;
static BOOL  gXKEComboRunning = NO;
static NSString *gXKEComboChar = nil;
static int   gXKEComboLastWait = -1; // CD 等待日志节流
static NSMutableString *gXKEProbeLog = nil;  // v159：累积每一步探测结果
static NSArray *gXKESkillCache = nil;         // v159：缓存技能/槽位列表，避免pickSkill重复探测
static NSString *gXKESkillTag = nil;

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
// 当前出战角色：手填 ID 优先；再试 UserData.GetLocalCaptainCardPlayer()；再试 CardPlayerManager 字典
static NSString *XKEComboChar(void) {
    NSString *manual = [[NSUserDefaults standardUserDefaults] stringForKey:@"xke_ac_char_manual"];
    if (manual.length) return manual;
    NSString *lua =
      @"local function valid(x) return x~=nil and tostring(x)~='' and tostring(x)~='nil' end "
       "local ok,cp=pcall(function() return UserData.GetLocalCaptainCardPlayer() end) "
       "if ok and cp then "
       "local a,id=pcall(function() return cp.ID end) if a and valid(id) then return tostring(id) end "
       "local b,pid=pcall(function() return cp.PlayerID end) if b and valid(pid) then return tostring(pid) end "
       "end "
       "local ok2,mgr=pcall(function() return CardPlayerManager.get_Instance() end) "
       "if ok2 and mgr then "
       "local t={} local ok3=pcall(function() mgr:TraverseCardPlayer(function(cp) t[#t+1]=cp end) end) "
       "if ok3 and #t>0 then local a2,id2=pcall(function() return t[1].ID end) "
       "if a2 and valid(id2) then return tostring(id2) end end end "
       "return 'unknown'";
    NSString *r = nil;
    @try { r = XKELuaStr(lua); } @catch (NSException *e) { XKELog(@"连招读角色异常: %@", [e reason]); }
    if (!r.length) r = @"unknown";
    if ([r isEqualToString:@"unknown"])
        XKELog(@"连招警告：未能识别角色，请到『连招设置』手填角色 ID");
    return r;
}

// ---- 技能项编解码：每项 "id|中文名"，整串用逗号分隔 ----
static NSArray *XKEComboParseSkills(NSString *s) {
    if (!s.length) return @[];
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *seg in [s componentsSeparatedByString:@","]) {
        NSArray *kv = [seg componentsSeparatedByString:@"|"];
        if (!kv.count) continue;
        int sid = [kv[0] intValue];
        if (sid <= 0) continue;
        NSString *nm = kv.count >= 2 ? kv[1] : [NSString stringWithFormat:@"技能%d", sid];
        [out addObject:@{@"id":@(sid), @"name":nm}];
    }
    return out;
}
static NSString *XKEComboEncodeSkills(NSArray *skills) {
    NSMutableArray *segs = [NSMutableArray array];
    for (NSDictionary *d in skills)
        [segs addObject:[NSString stringWithFormat:@"%@|%@", d[@"id"], d[@"name"]]];
    return [segs componentsJoinedByString:@","];
}
// 当前循环（按角色分组）
static NSString *XKEComboCurKey(NSString *ch) { return [NSString stringWithFormat:@"xke_ac_v159_cur_%@", ch]; }
static NSArray *XKEComboCurrent(NSString *ch) {
    return XKEComboParseSkills([[NSUserDefaults standardUserDefaults] stringForKey:XKEComboCurKey(ch)]);
}
static void XKEComboSaveCurrent(NSString *ch, NSArray *skills) {
    [[NSUserDefaults standardUserDefaults] setObject:XKEComboEncodeSkills(skills) forKey:XKEComboCurKey(ch)];
    [[NSUserDefaults standardUserDefaults] synchronize];
}
// 循环库：NSArray of {note,char,data,ts}
static NSMutableArray *XKEComboLibrary(void) {
    NSArray *a = [[NSUserDefaults standardUserDefaults] arrayForKey:@"xke_ac_v159_lib"];
    return a ? [a mutableCopy] : [NSMutableArray array];
}
static void XKEComboLibSave(NSArray *lib) {
    [[NSUserDefaults standardUserDefaults] setObject:lib forKey:@"xke_ac_v159_lib"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

// ---- 读当前侠客技能栏技能（多通道探测，结果写日志，真机据此调准）----
// 返回 @"状态标记#id|名,id|名,..."，状态标记：BAR=技能栏 / FORCE=门派表 / NONE=失败
// v159：分步探测，每步前写标记；崩了下次诊断能看到卡在哪一步
static void XKEProbeLog2(NSString *line) {
    if (!gXKEProbeLog) gXKEProbeLog = [NSMutableString string];
    [gXKEProbeLog appendFormat:@"%@\n", line];
    // 同步落盘，诊断可直接读
    NSString *pp = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/xke_probe_steps.txt"];
    [gXKEProbeLog writeToFile:pp atomically:YES encoding:NSUTF8StringEncoding error:nil];
}
static void XKEProbeMark(NSString *step, NSString *result) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setObject:step forKey:@"xke_probe_step"];
    if (result) [ud setObject:result forKey:@"xke_probe_result"];
    [ud synchronize];
    XKEProbeLog2([NSString stringWithFormat:@"[%@] %@", step, result ?: @""]);
}
static NSString *XKEProbeStep(NSString *step, NSString *code) {
    XKEProbeMark([@"进入 " stringByAppendingString:step], nil);
    NSString *r = XKELuaStr(code);   // 可能崩溃（Mach 信号，OC 抓不住）
    XKEProbeMark([@"完成 " stringByAppendingString:step],
                 [NSString stringWithFormat:@"%@ => %@", step, r ?: @"nil"]);
    return r;
}

static NSString *XKEComboProbeSkillsRaw(void) {
    // v159：IL2CPP 直读 JX3MAuto.AutoFight._skillButtons（当前装备技能栏）
    gXKEProbeLog = [NSMutableString string];
    XKEProbeLog2(@"===== AutoFight 技能栏探测 v159 =====");
    typedef void *(*ACFnInst)(const void *);
    ACFnInst gi = (ACFnInst)(XKEBase() + RVA_AF_GET_INSTANCE);
    void *inst = NULL;
    @try { inst = gi(NULL); } @catch (NSException *e) { XKEProbeLog2([NSString stringWithFormat:@"get_Instance异常: %@", [e reason]]); }
    XKEProbeLog2([NSString stringWithFormat:@"AutoFight.Instance=%p", inst]);
    if (!XKEValidPtr(inst)) return @"NONE#AutoFight实例为空(未进战斗?)";

    void *arr = *(void **)((uint8_t *)inst + AF_SKILLBUTTONS);
    XKEProbeLog2([NSString stringWithFormat:@"_skillButtons=%p", arr]);
    if (!XKEValidPtr(arr)) return @"NONE#skillButtons为空(未FindSkillButton?)";

    int cnt = *(int *)((uint8_t *)arr + 0x18);   // Il2CppArray length
    if (cnt < 0 || cnt > 32) { XKEProbeLog2([NSString stringWithFormat:@"count异常=%d", cnt]); return @"NONE#count异常"; }
    void **data = (void **)((uint8_t *)arr + ARRAY_DATA_OFFSET);
    XKEProbeLog2([NSString stringWithFormat:@"按钮数=%d", cnt]);
    void *normal = *(void **)((uint8_t *)inst + 0x40);
    XKEProbeLog2([NSString stringWithFormat:@"normalCastSkill=%p (SkillButton*)", normal]);

    NSMutableArray *out = [NSMutableArray array];
    int nullCount = 0, validCount = 0;
    for (int k=0; k<cnt; k++) {
        void *sb = data[k];
        if (!XKEValidPtr(sb)) { nullCount++; XKEProbeLog2([NSString stringWithFormat:@"按钮%d 空指针", k]); continue; }
        validCount++;
        int type = *(int *)((uint8_t *)sb + SB_SKILLTYPE);
        int cast = *(int *)((uint8_t *)sb + SB_CASTCOUNT);
        unsigned char click = *(uint8_t *)((uint8_t *)sb + SB_ONCLICK);
        void *btnGo = *(void **)((uint8_t *)sb + 0x10);
        NSString *tname = @[@"普攻",@"主动技能",@"触发技能",@"闪避/防御",@"羁绊技能",@"跳",@"清CD",@"清Buff"][type >= 0 && type <= 7 ? type : 0];
        XKEProbeLog2([NSString stringWithFormat:@"按钮%d: 类型=%d(%@) castCount=%d onClick=%d skillBtn=%p", k, type, tname, cast, click, btnGo]);
        [out addObject:[NSString stringWithFormat:@"%d|%@%d", k+1, tname, k+1]];
    }
    XKEProbeLog2([NSString stringWithFormat:@"有效按钮=%d 空=%d", validCount, nullCount]);
    if (!out.count) {
        XKEProbeLog2(@"提示: 按钮全空通常是没开过游戏自动战斗。请手动开一次左下角『自动』让FindSkillButton()填充按钮，再点载入。");
        return @"NONE#按钮全空(请先开一次自动战斗)";
    }
    XKEProbeMark(@"DONE", [NSString stringWithFormat:@"%lu 个技能按钮", (unsigned long)out.count]);
    return [NSString stringWithFormat:@"BUDDY#%@", [out componentsJoinedByString:@","]];
}
static NSArray *XKEComboReadSkills(NSString **sourceTag) {
    // v159：用 IL2CPP 读到的 AutoFight 技能按钮列表
    if (sourceTag) *sourceTag = @"AUTOFIGHT";
    if (gXKESkillCache) return gXKESkillCache;
    NSString *raw = XKEComboProbeSkillsRaw();
    NSArray *parts = [raw componentsSeparatedByString:@"#"];
    if (parts.count >= 2 && [parts[0] isEqualToString:@"BUDDY"]) {
        gXKESkillCache = XKEComboParseSkills(parts[1]);
    }
    if (!gXKESkillCache) gXKESkillCache = @[];
    return gXKESkillCache;
}

// ---- CD 判定：严格等待当前技能 CD 好了才放（按技能ID）----
static BOOL XKEComboCanCast(int sid, int level) {
    // v159：手填技能ID模式，用官方 CanCastSkill 判定 CD
    NSString *lua = [NSString stringWithFormat:
      @"local a,b=pcall(function() return Lua2CS.CanCastSkill(%d,%d) end) if a and b then return '1' end "
       "local c,d=pcall(function() return SkillData.CanCastSkill(%d,%d) end) if c and d then return '1' end "
       "return '0'", sid, level, sid, level];
    NSString *r = nil;
    @try { r = XKELuaStr(lua); } @catch (NSException *e) {}
    return [r isEqualToString:@"1"];
}
// 释放技能：Lua2CS.CastSkill(id,level) 主通道，失败回退单参数/BeginEnd
static BOOL XKEComboCast(int sid, int level) {
    NSString *lua = [NSString stringWithFormat:
      @"local ok=pcall(function() Lua2CS.CastSkill(%d,%d) end) if ok then return '1' end "
       "local ok2=pcall(function() SkillData.CastSkill(%d,%d) end) if ok2 then return '1' end "
       "local ok3=pcall(function() Lua2CS.CastSkillBegin(%d,%d,false,0,1.0) Lua2CS.CastSkillEnd() end) "
       "return ok3 and '1' or '0'", sid, level, sid, level, sid, level];
    NSString *r = nil;
    @try { r = XKELuaStr(lua); } @catch (NSException *e) { XKELog(@"连招释放异常: %@", [e reason]); }
    return [r isEqualToString:@"1"];
}

// ---- 循环引擎：0.05 秒轮询，轮到谁等谁 CD，一好立刻放，放下移 ----
static void XKEComboStop(void);
static void XKEComboTick(int gen, NSString *ch, NSArray *skills);
static void XKEComboStart(void) {
    gXKESkillCache = nil;   // v159：每次开始重新探测当前槽位
    NSString *ch = XKEComboChar();
    NSArray *skills = XKEComboCurrent(ch);
    if (!skills.count) { XKELog(@"连招启动失败：当前角色 %@ 无循环，请先到『连招设置』配置", ch); return; }
    gXKEComboGen++;
    gXKEComboIndex = 0;
    gXKEComboChar = ch;
    gXKEComboRunning = YES;
    gXKEComboLastWait = -1;
    XKELog(@"★ 连招开始 gen=%d 角色=%@ 共%lu招（严格等CD/极速）",
           gXKEComboGen, ch, (unsigned long)skills.count);
    dispatch_async(dispatch_get_main_queue(), ^{ XKEComboTick(gXKEComboGen, ch, skills); });
}
static void XKEComboStop(void) {
    gXKEComboGen++;
    gXKEComboRunning = NO;
    XKELog(@"■ 连招停止 gen=%d", gXKEComboGen);
}
static void XKEComboTick(int gen, NSString *ch, NSArray *skills) {
    if (gen != gXKEComboGen || !gXKEComboRunning) return;
    if (!skills.count) { XKEComboStop(); return; }
    if (![XKEComboChar() isEqualToString:ch]) {
        XKELog(@"角色变化，连招自动停止"); XKEComboStop(); return;
    }
    // v159：去掉战斗场景判定——练功房/副本会误判导致连招一直被停。改为只在角色变化时才停。
    int idx = gXKEComboIndex % (int)skills.count;
    NSDictionary *item = skills[idx];
    int sid = [item[@"id"] intValue];
    NSString *nm = item[@"name"] ?: @"?";
    BOOL can = (sid > 0) ? XKEComboCanCast(sid, 1) : NO;
    if (can) {
        BOOL ok = XKEComboCast(sid, 1);
        XKELog(@"连招 释放 %d(%@) [%lu/%lu] %@", sid, nm, (unsigned long)(idx+1),
               (unsigned long)skills.count, ok ? @"OK" : @"FAIL");
        gXKEComboIndex = (idx + 1) % (int)skills.count;
        gXKEComboLastWait = -1;
    } else {
        if (gXKEComboLastWait != sid) {
            XKELog(@"连招 等CD %d(%@)", sid, nm);
            gXKEComboLastWait = sid;
        }
    }
    // 极速：0.05 秒后再看；严格等待期间不放后面的技能
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ XKEComboTick(gen, ch, skills); });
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

// ★ 官方映射：外装ID -> 头像ID（C# 静态，隐藏 MethodInfo*）
typedef int32_t (*XKEFnPortraitByEx)(int32_t, const void *);
static int32_t XKEPortraitIDByExterior(int32_t ex) {
    XKEFnPortraitByEx f = (XKEFnPortraitByEx)(XKEBase() + RVA_GET_PORTRAIT_BY_EX);
    return f(ex, NULL);
}
// ★ 让 HUD 头像跟着外装变：动态找注册表里的真实头像实例并安全刷新
//   实例特征：table 且同时含 nPortraitID 与 UserID 字段（v61 探测到的 2867 号对象）
static void XKERefreshPortrait(int32_t pid) {
    if (pid <= 0) return;
    NSString *lua = [NSString stringWithFormat:
      @"local ok=pcall(function() "
       "local reg=debug.getregistry() "
       "for k,o in pairs(reg) do "
       "if type(o)=='table' and ((rawget(o,'nPortraitID') and rawget(o,'UserID')) or (o.nPortraitID~=nil and o.UserID~=nil)) then "
       "o.nPortraitID=%d "
       "if o.UpdatePortraitIcon then pcall(function() o:UpdatePortraitIcon(%d) end) end "
       "if o.UpdatePortraitAndFrameIcon then pcall(function() o:UpdatePortraitAndFrameIcon(%d, rawget(o,'nPortraitFrameID') or 0) end) end "
       "if o.OnInitHeadIcon then pcall(function() o:OnInitHeadIcon(%d) end) end "
       "if o.UpdatePortraitIcon then pcall(function() o.UpdatePortraitIcon(o,%d) end) end "
       "end end "
        "for k,o in pairs(reg) do "
        "if type(o)=='table' then "
        "if o.UpdateHead then pcall(function() o:UpdateHead(%d) end) end "
        "if o.UpdateHeadIcon then pcall(function() o:UpdateHeadIcon(%d) end) pcall(function() o.UpdateHeadIcon(o,%d) end) end "
        "if o.UpdateHeadImage then pcall(function() o:UpdateHeadImage(%d) end) end "
        "if o.UpdateSideHead then pcall(function() o:UpdateSideHead(%d) end) end "
        "if o.OnExteriorChanged then pcall(function() o:OnExteriorChanged(%d) end) end "
        "end end "
        "if UIBaseUserPortrait then "
       "pcall(function() UIBaseUserPortrait:UpdatePortraitIcon(%d) end) "
       "pcall(function() UIBaseUserPortrait:UpdatePortraitAndFrameIcon(%d,0) end) "
       "end "
       "if UICommon and UICommon.UpdateHeadIcon then pcall(function() UICommon:UpdateHeadIcon(%d) end) end "
       "end) return tostring(ok)", pid,pid,pid,pid,pid,pid,pid,pid,pid,pid,pid,pid,pid,pid];
    @try { XKERunLua(lua); }
    @catch (NSException *e) { XKELog(@"头像刷新异常: %@", [e reason]); }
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
static void XKEWdApplyPreset(NSDictionary *p) {
    int ext = [p[@"ext"] intValue], gen = [p[@"gen"] intValue], wp = [p[@"wp"] intValue];
    int sex = [p[@"sw_ex"] intValue], sfx = [p[@"sw_fx"] intValue];
    if (ext > 0) {
        @try { XKEApplyWardrobe(0, ext); } @catch (NSException *e) {}
        int32_t pid = 0;
        @try { pid = XKEPortraitIDByExterior(ext); } @catch (NSException *e) {}
        if (pid > 0) @try { XKERefreshPortrait(pid); } @catch (NSException *e) {}
    }
    if (gen > 0) @try { XKEApplyWardrobe(1, gen); } @catch (NSException *e) {}
    if (wp > 0)  @try { XKEApplyWardrobe(2, wp); }  @catch (NSException *e) {}
    if (sex > 0) @try { XKEApplySuperEx(sex); } @catch (NSException *e) {}
    if (sfx > 0) @try { XKEApplySuperFx(sfx); } @catch (NSException *e) {}
    XKELog(@"预设切换: ext=%d gen=%d wp=%d sw_ex=%d sw_fx=%d", ext, gen, wp, sex, sfx);
}

static NSString *XKEDescObj(void *o) {
    if (!o) return @"(null)";
    if (!XKEValidPtr(o)) return [NSString stringWithFormat:@"可疑指针 %p", o];
    void *klass = *(void **)o;
    return [NSString stringWithFormat:@"obj=%p klass=%p", o, klass];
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
      @47:@"阿幼朵",@48:@"卡卢比",@49:@"小邪子",@50:@"方乾",@999:@"通用"};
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
    // 取 _ 后的最后一段并去掉末尾数字/后缀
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
//   规则：按系列出现顺序，簇内第 1~N 套依次取本表第 1~N 个名字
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

// 通用外装拼音款名 -> 中文（高置信 8 个；其余保留拼音）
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
// ★ v159：自动连招模块 UI（状态变量见文件上方连招段）
static UIButton *xkeComboBtn = nil;      // ▶连招 / ■停止 主开关
static UIButton *xkeComboSetBtn = nil;   // 连招设置
static UIButton *xkeDiagBtn = nil;       // 一键诊断
static UIView *xkeComboPanel = nil;      // 设置面板（主）
static UIView *xkeComboSkillPicker = nil;// 技能选择子面板
static UIView *xkeComboLibPanel = nil;   // 循环库面板
static NSMutableArray *xkeComboEditing = nil;  // 正在编辑的循环（技能项数组）
static UITextField *xkeComboNoteTf = nil;      // 备注输入
static UITextField *xkeComboIdTf = nil;        // v159：手填技能ID输入
static UIView *xkeSkillLibPanel = nil;          // v159：技能库面板
static NSArray *xkeSkillLibItems = nil;         // v159：当前技能库列表
static UIView *xkeSlotDiagPanel = nil;            // v159：槽位诊断面板

static UIWindow *xkeWindow = nil;
static UIView *xkePass = nil;
static UIView *editMask = nil, *editBox = nil;
static UIView *xkeWardrobePanel = nil;
static NSArray *xkeWardrobeAll = nil;
static UILabel *xkeWardrobeTitle = nil, *xkeStatus = nil;
static NSMutableArray *xkeHeroBtns = nil;   // 所有侠客按钮（按 slot 顺序）
static UIButton *xkeNewBtn = nil, *xkeListBtn = nil, *xkeWardBtn = nil;
static UIButton *xkeHideBtn = nil;
static UILabel *xkeHintLabel = nil;         // 绿字（挂在 listBtn 下方）
static BOOL xkeAllHidden = NO;   // 全部按键隐藏状态
static void XKESetAllHidden(BOOL hidden);
static void XKERebuildHitTable(void);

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
        // ★ 外装：查官方映射拿头像ID，让左上角头像本地跟着变
        if (cat == 0) {
            int32_t pid = 0;
            @try { pid = XKEPortraitIDByExterior(iid); }
            @catch (NSException *e) { XKELog(@"头像映射异常: %@", [e reason]); }
            if (pid > 0) {
                @try { XKERefreshPortrait(pid); }
                @catch (NSException *e) { XKELog(@"头像刷新异常: %@", [e reason]); }
                XKELog(@"外装%d -> 头像%d", iid, pid);
            }
        }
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
    NSData *data = [NSJSONSerialization dataWithJSONObject:list options:0 error:nil];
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
    if (![obj isKindOfClass:[NSArray class]]) { xkeStatus.text = @"剪贴板不是预设格式"; return; }
    NSMutableArray *list = [XKEWdPresetList() mutableCopy];
    int added = 0;
    for (id it in (NSArray *)obj) {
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
        if (xkeNewBtn && !xkeNewBtn.hidden)  [views addObject:xkeNewBtn];
        if (xkeListBtn && !xkeListBtn.hidden) [views addObject:xkeListBtn];
        if (xkeWardBtn && !xkeWardBtn.hidden) [views addObject:xkeWardBtn];
        if (xkeHideBtn && !xkeHideBtn.hidden) [views addObject:xkeHideBtn];
        if (xkeComboBtn && !xkeComboBtn.hidden) [views addObject:xkeComboBtn];
    }
    XKEHitRebuild(views);
}
// ★ 隐藏/显示全部悬浮按键；隐藏时命中表清空 -> 区域完全穿透到游戏
static void XKESetAllHidden(BOOL hidden) {
    xkeAllHidden = hidden;
    // ★ 逐个判空，字面量数组 @[] 遇 nil 会崩
    if (xkeListBtn) [xkeListBtn setHidden:hidden];
    if (xkeWardBtn) [xkeWardBtn setHidden:hidden];
    if (xkeNewBtn) [xkeNewBtn setHidden:hidden];
    if (xkeHideBtn) [xkeHideBtn setHidden:hidden];
    if (xkeComboBtn) [xkeComboBtn setHidden:hidden];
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

#pragma mark - ===== v159 连招 UI（可视化选技能）=====
@interface XKEComboHelper : NSObject <UITextFieldDelegate>
- (void)toggleCombo:(id)s;
- (void)openComboSettings:(id)s;
- (void)openLibrary:(id)s;
- (void)oneKeyDiag:(id)s;
- (void)loadAllSlots:(id)s;
- (void)addManualSkill:(id)s;
- (void)showSkillLibrary:(id)s;
- (void)showSlotDiag:(id)s;
- (void)testCastSlot:(UIButton *)sender;
- (void)closeSlotDiag:(id)s;
- (void)addFromLibrary:(UIButton *)sender;
- (void)closeSkillLib:(id)s;
- (void)rebuildComboPanel:(id)s;
- (void)moveSlotUp:(id)s;
- (void)moveSlotDown:(id)s;
- (void)delSlot:(id)s;
- (void)openComboSettingsSafe;
- (void)toggleComboSafe;
@end
static XKEComboHelper *xkeComboHelper = nil;

// 小工具：造一个按钮
static UIButton *XKECBtn(NSString *title, CGFloat x, CGFloat y, CGFloat w, CGFloat h,
                         UIColor *fg, UIColor *bd, id target, SEL action) {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setFrame:CGRectMake(x,y,w,h)];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:fg forState:UIControlStateNormal];
    [b setBackgroundColor:[UIColor colorWithWhite:0.15 alpha:0.95]];
    [[b layer] setCornerRadius:5];
    [[b layer] setBorderColor:bd.CGColor];
    [[b layer] setBorderWidth:1.2];
    b.titleLabel.font = [UIFont systemFontOfSize:12];
    b.titleLabel.numberOfLines = 2;
    [b addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

#pragma mark - ===== v185 自定义连招引擎（UIBattleSkill:OnPress + 读条等待）=====
// Android 已实测通过：一直点当前技能直到确认触发(CD跳变/槽位变化) -> 换下一个；
// 9538 触发后等 226 UISkillActionView 读条值 <= 0.12 再接 13519；8213 未出现在技能池则跳过。
static const char *kXKECHelperLua =
"function __xke_view() return UINavigateHelper.FindViewScriptByViewID(234) end\n"
"function __xke_cd(s) return (s.bInCD and tonumber(s._CountDownCache)) or 0 end\n"
"function __xke_down(id)\n"
"  local v=__xke_view(); if not v then return 'noview' end\n"
"  for i=1,#v.tSkillScriptList do local s=v.tSkillScriptList[i]\n"
"    if type(s)=='table' and s.nCurrentSkillID==id then\n"
"      if s._bShowSkill==false then return 'hidden:'..i end\n"
"      local pre=__xke_cd(s)\n"
"      local ok,e=pcall(function() s:OnPress(true) end)\n"
"      if not ok then return 'err:'..tostring(e) end\n"
"      _G.__xke_cur=s; _G.__xke_curi=i\n"
"      return 'ok:'..i..':'..string.format('%.3f',pre)\n"
"    end\n"
"  end\n"
"  return 'none'\n"
"end\n"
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
static double gXKECBarThresh = 0.15;
static NSTimer *gXKECTimer = nil;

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
                XKELog(@"连招 触发 %d (%@, pre=%.2f, dt=%.0fms)", gXKECCurId, c, gXKECPre, (now - gXKECDownt)*1000);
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

static void XKECStart(void) {
    if (!gXKECSeq) gXKECSeq = @[@8208, @8167, @9538, @13519, @8210, @8213, @8167, @9538];
    if (!gXKECGaps) gXKECGaps = @[@0, @0, @0, @0, @0, @0, @0, @0];
    NSString *r = nil;
    @try { r = XKELuaStr([NSString stringWithUTF8String:kXKECHelperLua]); } @catch (NSException *e) { r = [e reason]; }
    XKELog(@"连招 初始化 -> %@", r ?: @"nil");
    gXKEComboRunning = YES;
    gXKEComboGen++;
    gXKECIdx = 0; gXKECPhase = 1; gXKECHasPending = NO; gXKECCurId = 0; gXKECPre = 0;
    gXKECNextAt = CFAbsoluteTimeGetCurrent();
    if (gXKECTimer) { [gXKECTimer invalidate]; gXKECTimer = nil; }
    gXKECTimer = [NSTimer scheduledTimerWithTimeInterval:0.03 repeats:YES block:^(NSTimer *t) {
        @try { XKECTick(); } @catch (NSException *e) { XKELog(@"连招 tick 异常: %@", [e reason]); }
    }];
    XKELog(@"★ 自定义连招开始（8208-8167-9538-13519-8210-8213-8167-9538, 读条<=0.15）");
}

static void XKECStop(void) {
    gXKEComboRunning = NO;
    gXKEComboGen++;
    if (gXKECTimer) { [gXKECTimer invalidate]; gXKECTimer = nil; }
    XKELog(@"■ 自定义连招停止");
}

@implementation XKEComboHelper
- (void)toggleCombo:(id)s {
    @try {
    [self toggleComboSafe];
    } @catch (NSException *e) {
        XKELog(@"★ 连招开关异常(已拦截): %@ %@", [e name], [e reason]);
    }
}
- (void)toggleComboSafe {
    // v185：自定义连招引擎（UIBattleSkill:OnPress + CD跳变判定 + 9538读条等待）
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
        [self comboToast:@"自定义连招已开"];
    }
}

- (BOOL)textFieldShouldReturn:(UITextField *)tf { [tf resignFirstResponder]; return YES; }

#pragma mark 一键诊断（复制给开发者）
- (void)oneKeyDiag:(id)s {
    // v159：纯 Objective-C，绝不调用 Lua，保证不闪退
    NSMutableString *d = [NSMutableString string];
    [d appendString:@"===== XKE 连招诊断 v186=====\n"];
    [d appendFormat:@"base=0x%lx iOS=%@\n", (unsigned long)XKEBase(), [UIDevice currentDevice].systemVersion];
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [d appendFormat:@"手填角色ID: %@\n", [ud stringForKey:@"xke_ac_char_manual"] ?: @"(空)"];
    [d appendFormat:@"探测进度标记: %@\n", [ud stringForKey:@"xke_probe_step"] ?: @"(无)"];
    [d appendFormat:@"探测结果缓存: %@\n", [ud stringForKey:@"xke_probe_result"] ?: @"(无)"];
    @try {
        NSString *pp = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/xke_probe_steps.txt"];
        NSString *steps = [NSString stringWithContentsOfFile:pp encoding:NSUTF8StringEncoding error:nil];
        if (steps.length) [d appendFormat:@"\n===== 探测步骤 =====\n%@\n", steps];
    } @catch (NSException *e) {}
    NSString *manual = [ud stringForKey:@"xke_ac_char_manual"];
    if (manual.length) {
        [d appendFormat:@"当前循环: %@\n",
            [ud stringForKey:[NSString stringWithFormat:@"xke_ac_v128_cur_%@", manual]] ?: @"(空)"];
    }
    [d appendFormat:@"循环库套数: %lu\n", (unsigned long)[XKEComboLibrary() count]];
    // v159：实时读 AutoFight 技能按钮（自动战斗开着时才有数据）
    @try {
        typedef void *(*ACFnInst)(const void *);
        ACFnInst afGet = (ACFnInst)(XKEBase() + 0x3ECA794);   // AutoFight.get_Instance()
        void *af = afGet(NULL);
        [d appendFormat:@"\n===== AutoFight实时 =====\nInstance=%p\n", af];
        if (XKEValidPtr(af)) {
            BOOL afOn = *(BOOL *)((uint8_t *)af + 0x8);       // static bool _autoFight @0x8
            [d appendFormat:@"_autoFight(实例+8)=%d\n", afOn];
            void *arr = *(void **)((uint8_t *)af + 0x10);      // _skillButtons @0x10
            [d appendFormat:@"_skillButtons=%p\n", arr];
            if (XKEValidPtr(arr)) {
                int cnt = *(int *)((uint8_t *)arr + 0x18);     // Il2CppArray count (arm64)
                [d appendFormat:@"按钮数=%d\n", cnt];
                if (cnt>=0 && cnt<=32) {
                    void **data = (void **)((uint8_t *)arr + 0x20);  // items (arm64, 8字节指针)
                    for (int k=0;k<cnt;k++) {
                        void *sb = data[k];
                        if (!XKEValidPtr(sb)) { [d appendFormat:@"  按钮%d=空\n",k]; continue; }
                        int type = *(int *)((uint8_t *)sb + 0x38);   // skillType
                        int cc   = *(int *)((uint8_t *)sb + 0x30);   // castCount
                        void *go = *(void **)((uint8_t *)sb + 0x10); // skillBtn GameObject
                        NSArray *tn = @[@"普攻",@"主动技能",@"触发技能",@"闪避/防御",@"羁绊技能"];
                        [d appendFormat:@"  按钮%d: type=%d(%@) cast=%d btn=%p\n",
                            k, type, (type>=0&&type<tn.count)?tn[type]:@"?", cc, go];
                    }
                }
            }
            void *normal = *(void **)((uint8_t *)af + 0x40);    // normalCastSkill @0x40
            [d appendFormat:@"normalCastSkill=%p\n", normal];
        }
    } @catch (NSException *e) { [d appendFormat:@"AutoFight读取异常: %@\n",[e reason]]; }
    // v184：纯只读诊断(删除会导致闪退的table包装/debug.getinfo)
    @try {
        NSString *code = @"local M=SkillOnekeyMacro "
          "if type(M)~='table' then return 'no M' end "
          "local o={} for _,n in ipairs({'OnActivate','InitMacroQueue','GoToNextMacro','CastSkill'}) do "
          "o[#o+1]=n..'='..type(M[n]) end return table.concat(o,'|') ";
        NSString *r=nil;
        @try { r=XKELuaStr(code); } @catch (NSException *e) { r=@"EX"; }
        [d appendFormat:@"\\n===== v184只读 =====\\n%@\\n", r ?: @"nil"];
    } @catch (NSException *e) { [d appendFormat:@"\\n只读异常: %@\\n", [e reason]]; }
    // 读之前可能抓到的演示参数
    @try {
        NSString *pp = @"/var/mobile/Documents/xke_startdemo.txt";
        NSString *captured = [NSString stringWithContentsOfFile:pp encoding:NSUTF8StringEncoding error:nil];
        if (captured.length) [d appendFormat:@"\\n===== 演示参数(抓到) =====\\n%@\\n", captured];
    } @catch (NSException *e) {}
    @try {
        NSString *lp = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/xke_switcher.log"];
        NSString *log = [NSString stringWithContentsOfFile:lp encoding:NSUTF8StringEncoding error:nil];
        if (log.length) {
            NSUInteger from = log.length > 3000 ? log.length - 3000 : 0;
            [d appendFormat:@"\n===== 日志末尾 =====\n%@\n", [log substringFromIndex:from]];
        } else { [d appendString:@"\n(日志为空)\n"]; }
    } @catch (NSException *e) { [d appendFormat:@"\n日志读取异常: %@\n", [e reason]]; }
    [UIPasteboard generalPasteboard].string = d;
    XKELog(@"诊断已复制(%lu字)", (unsigned long)d.length);
    @try {
        UILabel *toast = [[UILabel alloc] initWithFrame:CGRectMake(0, [xkeWindow bounds].size.height*0.5,
                            [xkeWindow bounds].size.width, 40)];
        toast.text = @"诊断已复制，粘贴发给开发者";
        toast.textColor = [UIColor whiteColor];
        toast.backgroundColor = [UIColor colorWithWhite:0 alpha:0.8];
        toast.textAlignment = NSTextAlignmentCenter;
        toast.font = [UIFont boldSystemFontOfSize:14];
        [xkeWindow addSubview:toast];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2*NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [toast removeFromSuperview]; });
    } @catch (NSException *e) {}
}

#pragma mark 主设置面板
// 从外部进入设置：加载当前角色的循环
- (void)openComboSettings:(id)s {
    NSString *ch0 = XKEComboChar();
    xkeComboEditing = [XKEComboCurrent(ch0) mutableCopy];
    if (!xkeComboEditing) xkeComboEditing = [NSMutableArray array];
    [self rebuildComboPanel:nil];
}
// 内部重建（保留 xkeComboEditing，不从存储覆盖）—— 修v159载入槽位丢失的bug
- (void)rebuildComboPanel:(id)s {
    @try {
        [self openComboSettingsSafe];
    } @catch (NSException *e) {
        XKELog(@"★ 连招面板异常(已拦截): %@ %@", [e name], [e reason]);
        if (xkeComboPanel) { [xkeComboPanel removeFromSuperview]; xkeComboPanel = nil; }
        gHit.overlayActive = NO;
    }
}
// 真正的面板构建（可被上面 try/catch 兜底）
- (void)openComboSettingsSafe {
    if (gXKEComboRunning) XKEComboStop();
    if (xkeComboBtn) {
        [xkeComboBtn setTitle:@"▶连招" forState:UIControlStateNormal];
        [xkeComboBtn setTitleColor:[UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1]
                           forState:UIControlStateNormal];
    }
    // ★ 修复闪退：字面量数组 @[] 不能含 nil，必须逐个判空移除
    if (xkeComboPanel) [xkeComboPanel removeFromSuperview];
    if (xkeComboSkillPicker) [xkeComboSkillPicker removeFromSuperview];
    if (xkeComboLibPanel) [xkeComboLibPanel removeFromSuperview];
    xkeComboPanel = xkeComboSkillPicker = xkeComboLibPanel = nil;
    NSString *ch = XKEComboChar();
    // v159：不在这里重新加载（数据由 openComboSettings/loadAllSlots 准备好），避免覆盖

    CGRect sf = [xkeWindow bounds];
    CGFloat bw = 300;
    CGFloat bh = MIN(sf.size.height - 20, 420);
    CGFloat py = MAX(10, (sf.size.height - bh)/2);
    xkeComboPanel = [[UIView alloc] initWithFrame:CGRectMake((sf.size.width-bw)/2, py, bw, bh)];
    [xkeComboPanel setBackgroundColor:[UIColor colorWithRed:0.08 green:0.09 blue:0.13 alpha:0.98]];
    [[xkeComboPanel layer] setCornerRadius:10];
    [[xkeComboPanel layer] setBorderColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1].CGColor];
    [[xkeComboPanel layer] setBorderWidth:1.2];
    [xkeWindow addSubview:xkeComboPanel];
    gHit.overlayActive = YES;
    // v159：顶部醒目 ✕ 关闭
    UIButton *xBtn1 = XKECBtn(@"✕", bw-34, 4, 28, 24, [UIColor whiteColor],
        [UIColor colorWithRed:1 green:0.4 blue:0.35 alpha:1], self, @selector(closeComboPanel:));
    [xkeComboPanel addSubview:xBtn1];

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(8,6,bw-16,22)];
    title.text = [NSString stringWithFormat:@"自动连招 · 角色 %@", ch];
    title.textColor = [UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1];
    title.font = [UIFont boldSystemFontOfSize:13];
    title.textAlignment = NSTextAlignmentCenter;
    [xkeComboPanel addSubview:title];

    // 当前循环槽位列表（可排序：每行 序号.槽位X  ▲ ▼ ✕）
    UIScrollView *row = [[UIScrollView alloc] initWithFrame:CGRectMake(8,32,bw-16, MAX(60, bh-250))];
    row.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.6];
    [[row layer] setCornerRadius:6];
    CGFloat rowH = 30;
    for (int i=0; i<(int)xkeComboEditing.count; i++) {
        NSDictionary *it = xkeComboEditing[i];
        CGFloat yy = 4 + i*(rowH+2);
        UILabel *lab = [[UILabel alloc] initWithFrame:CGRectMake(8, yy, 130, rowH)];
        lab.text = [NSString stringWithFormat:@"%d. %@", i+1, it[@"name"]];
        lab.textColor = [UIColor colorWithRed:0.7 green:0.95 blue:0.75 alpha:1];
        lab.font = [UIFont boldSystemFontOfSize:13];
        [row addSubview:lab];
        UIButton *up = XKECBtn(@"▲", 140, yy, 40, rowH, [UIColor whiteColor],
             [UIColor colorWithRed:0.5 green:0.9 blue:0.6 alpha:1], self, @selector(moveSlotUp:));
        up.tag = 1000+i; [row addSubview:up];
        UIButton *dn = XKECBtn(@"▼", 184, yy, 40, rowH, [UIColor whiteColor],
             [UIColor colorWithRed:0.5 green:0.9 blue:0.6 alpha:1], self, @selector(moveSlotDown:));
        dn.tag = 1000+i; [row addSubview:dn];
        UIButton *del = XKECBtn(@"✕", 228, yy, 44, rowH, [UIColor whiteColor],
             [UIColor colorWithRed:1 green:0.45 blue:0.35 alpha:1], self, @selector(delSlot:));
        del.tag = 1000+i; [row addSubview:del];
    }
    row.contentSize = CGSizeMake(bw-16, 8 + xkeComboEditing.count*(rowH+2));
    [xkeComboPanel addSubview:row];

    // 备注输入
    xkeComboNoteTf = [[UITextField alloc] initWithFrame:CGRectMake(12, bh-180, bw-24,26)];
    xkeComboNoteTf.borderStyle = UITextBorderStyleRoundedRect;
    xkeComboNoteTf.backgroundColor = [UIColor whiteColor];
    xkeComboNoteTf.font = [UIFont systemFontOfSize:12];
    xkeComboNoteTf.placeholder = @"备注名（如：天策爆发循环）";
    xkeComboNoteTf.text = [[NSUserDefaults standardUserDefaults] stringForKey:@"xke_ac_v159_lastnote"] ?: @"";
    xkeComboNoteTf.delegate = self;
    [xkeComboPanel addSubview:xkeComboNoteTf];

    // v159：诊断 + 读取技能库 并排
    [xkeComboPanel addSubview:XKECBtn(@"🔧槽位诊断", 12, bh-214, (bw-30)/2, 26,
        [UIColor colorWithRed:1 green:0.55 blue:0.3 alpha:1],
        [UIColor colorWithRed:1 green:0.55 blue:0.3 alpha:1], self, @selector(showSlotDiag:))];
    [xkeComboPanel addSubview:XKECBtn(@"📋读取技能", 18+(bw-30)/2, bh-214, (bw-30)/2, 26,
        [UIColor colorWithRed:1.0 green:0.8 blue:0.3 alpha:1],
        [UIColor colorWithRed:1.0 green:0.8 blue:0.3 alpha:1], self, @selector(showSkillLibrary:))];
    // v159：手填技能ID输入 + 添加按钮
    xkeComboIdTf = [[UITextField alloc] initWithFrame:CGRectMake(12, bh-148, bw-96, 26)];
    xkeComboIdTf.borderStyle = UITextBorderStyleRoundedRect;
    xkeComboIdTf.backgroundColor = [UIColor whiteColor];
    xkeComboIdTf.font = [UIFont systemFontOfSize:13];
    xkeComboIdTf.placeholder = @"技能ID(如100010)或 名称=ID";
    xkeComboIdTf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    xkeComboIdTf.delegate = self;
    [xkeComboPanel addSubview:xkeComboIdTf];
    [xkeComboPanel addSubview:XKECBtn(@"＋添加", bw-80, bh-148, 68, 26,
        [UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1],
        [UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1], self, @selector(addManualSkill:))];

    // 操作按钮：从底部往上排，两行各30高，行距4，底部留8pt间隙，绝不超出面板
    CGFloat btnH = 30, gapY = 4, bottomPad = 8;
    CGFloat row2Y = bh - bottomPad - btnH;          // 第二行(应用/关闭)
    CGFloat row1Y = row2Y - gapY - btnH;            // 第一行(保存/循环库)
    [xkeComboPanel addSubview:XKECBtn(@"保存循环", 12, row1Y, (bw-30)/2, btnH,
        [UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1],
        [UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1], self, @selector(saveToLibrary:))];
    [xkeComboPanel addSubview:XKECBtn(@"循环库", 18+(bw-30)/2, row1Y, (bw-30)/2, btnH,
        [UIColor colorWithRed:0.4 green:0.75 blue:1.0 alpha:1],
        [UIColor colorWithRed:0.4 green:0.75 blue:1.0 alpha:1], self, @selector(openLibrary:))];
    [xkeComboPanel addSubview:XKECBtn(@"应用循环", 12, row2Y, (bw-30)/2, btnH,
        [UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1],
        [UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1], self, @selector(applyCurrent:))];
    [xkeComboPanel addSubview:XKECBtn(@"关闭", 18+(bw-30)/2, row2Y, (bw-30)/2, btnH,
        [UIColor lightGrayColor], [UIColor lightGrayColor], self, @selector(closeComboPanel:))];
}

#pragma mark 技能选择子面板
- (void)openSkillPicker:(id)s {
    NSString *tag = nil;
    NSArray *skills = XKEComboReadSkills(&tag);
    CGRect sf = [xkeWindow bounds];
    CGFloat bw = MIN(300, sf.size.width-24);
    CGFloat bh = MIN(420, sf.size.height-24);
    CGFloat py = MAX(12, (sf.size.height-bh)/2);
    xkeComboSkillPicker = [[UIView alloc] initWithFrame:CGRectMake((sf.size.width-bw)/2, py, bw, bh)];
    [xkeComboSkillPicker setBackgroundColor:[UIColor colorWithRed:0.06 green:0.07 blue:0.11 alpha:0.99]];
    [[xkeComboSkillPicker layer] setCornerRadius:10];
    [[xkeComboSkillPicker layer] setBorderColor:[UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1].CGColor];
    [[xkeComboSkillPicker layer] setBorderWidth:1.2];
    [xkeWindow addSubview:xkeComboSkillPicker];
    UIButton *xBtn2 = XKECBtn(@"✕", bw-34, 4, 28, 24, [UIColor whiteColor],
        [UIColor colorWithRed:1 green:0.4 blue:0.35 alpha:1], self, @selector(closeSkillPicker:));
    [xkeComboSkillPicker addSubview:xBtn2];

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(8,6,bw-16,22)];
    title.text = [NSString stringWithFormat:@"选择技能槽位（共%lu个，点一下加入循环）", (unsigned long)skills.count];
    title.textColor = [UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1];
    title.font = [UIFont boldSystemFontOfSize:12];
    title.textAlignment = NSTextAlignmentCenter;
    [xkeComboSkillPicker addSubview:title];

    UIScrollView *list = [[UIScrollView alloc] initWithFrame:CGRectMake(8,32,bw-16,bh-80)];
    list.backgroundColor = [UIColor clearColor];
    CGFloat ly = 4;
    if (skills.count == 0) {
        UILabel *none = [[UILabel alloc] initWithFrame:CGRectMake(8,20,bw-32,60)];
        none.text = @"没读到技能槽位。\n请先进战斗地图/练功房，再点『新建技能』重试";
        none.textColor = [UIColor orangeColor]; none.font = [UIFont systemFontOfSize:11]; none.numberOfLines = 3;
        [list addSubview:none]; ly = 80;
    }
    for (int i=0; i<(int)skills.count; i++) {
        NSDictionary *it = skills[i];
        NSString *t = [NSString stringWithFormat:@"%@  (ID %@)", it[@"name"], it[@"id"]];
        UIButton *b = XKECBtn(t, 6, ly, bw-28, 32,
            [UIColor whiteColor], [UIColor colorWithWhite:0.4 alpha:1], self, @selector(pickSkill:));
        b.tag = 2000+i;
        b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        [list addSubview:b];
        ly += 36;
    }
    list.contentSize = CGSizeMake(bw-16, ly+8);
    [xkeComboSkillPicker addSubview:list];

    [xkeComboSkillPicker addSubview:XKECBtn(@"关闭", 12, bh-42, bw-24, 32,
        [UIColor lightGrayColor], [UIColor lightGrayColor], self, @selector(closeSkillPicker:))];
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
// 一键载入全部技能栏槽位到循环（按顺序 1..N）
- (void)loadAllSlots:(id)s {
    gXKESkillCache = nil;   // v159：强制重新探测当前槽位
    NSString *tag = nil;
    NSArray *slots = XKEComboReadSkills(&tag);
    if (!xkeComboEditing) xkeComboEditing = [NSMutableArray array];
    [xkeComboEditing removeAllObjects];
    [xkeComboEditing addObjectsFromArray:slots];
    XKELog(@"连招 载入全部槽位 %lu 个", (unsigned long)slots.count);
    [self comboToast:[NSString stringWithFormat:@"已载入 %lu 个槽位", (unsigned long)slots.count]];
    [self rebuildComboPanel:nil];
}
- (void)pickSkill:(UIButton *)sender {
    NSString *tag=nil;
    NSArray *skills = XKEComboReadSkills(&tag);
    NSInteger i = sender.tag - 2000;
    if (i<0 || i>=(NSInteger)skills.count) return;
    if (!xkeComboEditing) xkeComboEditing = [NSMutableArray array];
    [xkeComboEditing addObject:skills[i]];   // ★ 不设上限，一直往后加
    XKELog(@"连招 加入槽位 %@（当前%lu招）", skills[i][@"name"], (unsigned long)xkeComboEditing.count);
    [self comboToast:[NSString stringWithFormat:@"已加 %@（共%lu招）", skills[i][@"name"], (unsigned long)xkeComboEditing.count]];
    [self closeSkillPicker:nil];
    [self rebuildComboPanel:nil];   // 重建设置面板显示技能按钮排
}
- (void)closeSkillPicker:(id)s {
    [xkeComboSkillPicker removeFromSuperview]; xkeComboSkillPicker = nil;
}
// v159：槽位诊断面板 - 列出11个槽位，点击测试CastSkill(槽位)
- (void)showSlotDiag:(id)s {
    if (xkeSlotDiagPanel) { [xkeSlotDiagPanel removeFromSuperview]; xkeSlotDiagPanel=nil; }
    CGRect sf=[xkeWindow bounds];
    CGFloat bw=MIN(300, sf.size.width-24);
    CGFloat bh=MIN(440, sf.size.height-24);
    CGFloat py=MAX(12,(sf.size.height-bh)/2);
    xkeSlotDiagPanel=[[UIView alloc] initWithFrame:CGRectMake((sf.size.width-bw)/2,py,bw,bh)];
    [xkeSlotDiagPanel setBackgroundColor:[UIColor colorWithRed:0.06 green:0.07 blue:0.11 alpha:0.99]];
    [[xkeSlotDiagPanel layer] setCornerRadius:10];
    [[xkeSlotDiagPanel layer] setBorderColor:[UIColor colorWithRed:1 green:0.55 blue:0.3 alpha:1].CGColor];
    [[xkeSlotDiagPanel layer] setBorderWidth:1.2];
    [xkeWindow addSubview:xkeSlotDiagPanel];
    [xkeSlotDiagPanel addSubview:XKECBtn(@"✕",bw-34,4,28,24,[UIColor whiteColor],
        [UIColor colorWithRed:1 green:0.4 blue:0.35 alpha:1],self,@selector(closeSlotDiag:))];
    UILabel *tt=[[UILabel alloc] initWithFrame:CGRectMake(8,6,bw-50,34)];
    tt.text=@"槽位诊断：点一个，看角色放哪个技能\n(日志记 OK/FAIL)";
    tt.textColor=[UIColor colorWithRed:1 green:0.55 blue:0.3 alpha:1];
    tt.font=[UIFont boldSystemFontOfSize:11]; tt.numberOfLines=2; tt.textAlignment=NSTextAlignmentCenter;
    [xkeSlotDiagPanel addSubview:tt];
    NSArray *labels=@[@"槽位1(技能1)",@"槽位2(技能2)",@"槽位3(技能3)",@"槽位4(技能4)",
                      @"槽位5(触发1)",@"槽位6(触发2)",@"槽位7(触发3)",
                      @"槽位8(普攻)",@"槽位9(防御)",@"槽位10(羁绊)",@"槽位11(跳跃)"];
    UIScrollView *list=[[UIScrollView alloc] initWithFrame:CGRectMake(8,44,bw-16,bh-90)];
    CGFloat ly=4;
    for (int i=0;i<(int)labels.count;i++) {
        UIButton *b=XKECBtn(labels[i],6,ly,bw-28,30,[UIColor whiteColor],
            [UIColor colorWithRed:0.5 green:0.8 blue:0.5 alpha:1],self,@selector(testCastSlot:));
        b.tag=4000+(i+1);  // 槽位号 1..11
        [list addSubview:b]; ly+=34;
    }
    list.contentSize=CGSizeMake(bw-16,ly+8);
    [xkeSlotDiagPanel addSubview:list];
    [xkeSlotDiagPanel addSubview:XKECBtn(@"关闭",12,bh-42,bw-24,32,[UIColor lightGrayColor],
        [UIColor lightGrayColor],self,@selector(closeSlotDiag:))];
}
- (void)testCastSlot:(UIButton *)sender {
    int slot=(int)sender.tag-4000;
    NSString *lua=[NSString stringWithFormat:
      @"local ok=pcall(function() Lua2CS.CastSkill(%d) end) if ok then return '1' end "
       "local ok2=pcall(function() SkillData.CastSkill(%d,1) end) if ok2 then return '1' end return '0'", slot, slot];
    NSString *r=nil;
    @try { r=XKELuaStr(lua); } @catch (NSException *e) { r=[e reason]; }
    XKELog(@"槽位诊断: CastSkill(槽位%d) -> %@", slot, r ?: @"nil");
    [self comboToast:[NSString stringWithFormat:@"槽位%d -> %@", slot, r ?: @"nil"]];
}
- (void)closeSlotDiag:(id)s {
    [xkeSlotDiagPanel removeFromSuperview]; xkeSlotDiagPanel=nil;
}
// v159：读取当前侠客技能库（用已验证的 SkillRecipeList 读真实技能ID）
- (void)showSkillLibrary:(id)s {
    // 用已验证的 Lua：读 cp.SkillRecipeList 每个元素的 Id
    NSString *lua = @"local ok,cp=pcall(function() return UserData.GetLocalCaptainCardPlayer() end) "
      "if not ok or not cp then return '' end "
      "local orl,rl=pcall(function() return cp.SkillRecipeList end) "
      "if not orl or type(rl)~='table' then return '' end "
      "local out={} for k,v in pairs(rl) do local id=nil "
      "for _,f in ipairs({'Id','ID','RecipeID','recipeId','SkillID','skillId','id'}) do "
      "local ok2,val=pcall(function() return v[f] end) if ok2 and val and tonumber(val) then id=tonumber(val) break end end "
      "if id and id>1000 then out[#out+1]=tostring(id) end end "
      "return table.concat(out,',')";
    NSString *csv = nil;
    @try { csv = XKELuaStr(lua); } @catch (NSException *e) {}
    NSMutableArray *items = [NSMutableArray array];
    int idx=1;
    for (NSString *part in [csv componentsSeparatedByString:@","]) {
        int sid = [part intValue];
        if (sid>1000) {
            [items addObject:@{@"id":@(sid), @"name":[NSString stringWithFormat:@"技能%d-%d", ((idx-1)/3)+1, ((idx-1)%3)+1]}];
            idx++;
        }
    }
    xkeSkillLibItems = items;
    XKELog(@"技能库读取 %lu 个: %@", (unsigned long)items.count, csv ?: @"nil");
    if (xkeSkillLibPanel) { [xkeSkillLibPanel removeFromSuperview]; xkeSkillLibPanel=nil; }
    CGRect sf=[xkeWindow bounds];
    CGFloat bw=MIN(300, sf.size.width-24);
    CGFloat bh=MIN(420, sf.size.height-24);
    CGFloat py=MAX(12,(sf.size.height-bh)/2);
    xkeSkillLibPanel=[[UIView alloc] initWithFrame:CGRectMake((sf.size.width-bw)/2,py,bw,bh)];
    [xkeSkillLibPanel setBackgroundColor:[UIColor colorWithRed:0.06 green:0.07 blue:0.11 alpha:0.99]];
    [[xkeSkillLibPanel layer] setCornerRadius:10];
    [[xkeSkillLibPanel layer] setBorderColor:[UIColor colorWithRed:1 green:0.8 blue:0.3 alpha:1].CGColor];
    [[xkeSkillLibPanel layer] setBorderWidth:1.2];
    [xkeWindow addSubview:xkeSkillLibPanel];
    [xkeSkillLibPanel addSubview:XKECBtn(@"✕",bw-34,4,28,24,[UIColor whiteColor],
        [UIColor colorWithRed:1 green:0.4 blue:0.35 alpha:1],self,@selector(closeSkillLib:))];
    UILabel *tt=[[UILabel alloc] initWithFrame:CGRectMake(8,6,bw-50,22)];
    tt.text=[NSString stringWithFormat:@"当前技能 (%lu个,点选加入)",(unsigned long)items.count];
    tt.textColor=[UIColor colorWithRed:1 green:0.8 blue:0.3 alpha:1];
    tt.font=[UIFont boldSystemFontOfSize:12]; tt.textAlignment=NSTextAlignmentCenter;
    [xkeSkillLibPanel addSubview:tt];
    UIScrollView *list=[[UIScrollView alloc] initWithFrame:CGRectMake(8,32,bw-16,bh-80)];
    CGFloat ly=4;
    for (int i=0;i<(int)items.count;i++) {
        UIButton *b=XKECBtn([NSString stringWithFormat:@"%@ (ID %@)",items[i][@"name"],items[i][@"id"]],
            6,ly,bw-28,32,[UIColor whiteColor],[UIColor colorWithWhite:0.4 alpha:1],self,@selector(addFromLibrary:));
        b.tag=3000+i; b.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeft;
        [list addSubview:b]; ly+=36;
    }
    list.contentSize=CGSizeMake(bw-16,ly+8);
    [xkeSkillLibPanel addSubview:list];
    if (!items.count) {
        UILabel *none=[[UILabel alloc] initWithFrame:CGRectMake(10,50,bw-30,60)];
        none.text=@"没读到技能。请进战斗地图后重试。"; none.textColor=[UIColor orangeColor];
        none.font=[UIFont systemFontOfSize:11]; none.numberOfLines=2;
        [xkeSkillLibPanel addSubview:none];
    }
}
- (void)addFromLibrary:(UIButton *)sender {
    NSInteger i=sender.tag-3000;
    if (i<0 || i>=(NSInteger)xkeSkillLibItems.count) return;
    if (!xkeComboEditing) xkeComboEditing=[NSMutableArray array];
    [xkeComboEditing addObject:xkeSkillLibItems[i]];
    XKELog(@"连招 从技能库加入 %@ ID%@ 当前%lu招",xkeSkillLibItems[i][@"name"],xkeSkillLibItems[i][@"id"],(unsigned long)xkeComboEditing.count);
    [self comboToast:[NSString stringWithFormat:@"已加 %@（共%lu招）",xkeSkillLibItems[i][@"name"],(unsigned long)xkeComboEditing.count]];
    [self closeSkillLib:nil];
    [self rebuildComboPanel:nil];
}
- (void)closeSkillLib:(id)s {
    [xkeSkillLibPanel removeFromSuperview]; xkeSkillLibPanel=nil;
}
// v159：手填技能ID添加到循环
- (void)addManualSkill:(id)s {
    NSString *raw = [xkeComboIdTf.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (!raw.length) { [self comboToast:@"请先填技能ID"]; return; }
    NSString *name = nil;
    NSString *idStr = raw;
    NSRange eq = [raw rangeOfString:@"="];
    if (eq.location != NSNotFound) {
        name = [raw substringToIndex:eq.location];
        idStr = [raw substringFromIndex:eq.location+1];
    }
    int sid = [idStr intValue];
    if (sid <= 0) { [self comboToast:@"ID必须是数字"]; return; }
    if (!xkeComboEditing) xkeComboEditing = [NSMutableArray array];
    [xkeComboEditing addObject:@{@"id":@(sid), @"name":name ?: [NSString stringWithFormat:@"技能%d", sid]}];
    xkeComboIdTf.text = @"";
    XKELog(@"连招 添加技能 %d(%@) 当前%lu招", sid, name ?: @"?", (unsigned long)xkeComboEditing.count);
    [self comboToast:[NSString stringWithFormat:@"已加 %d（共%lu招）", sid, (unsigned long)xkeComboEditing.count]];
    [self rebuildComboPanel:nil];
}
- (void)moveSlotUp:(id)sender {
    NSInteger i = ((UIButton *)sender).tag - 1000;
    if (i<=0 || i>=(NSInteger)xkeComboEditing.count) return;
    [xkeComboEditing exchangeObjectAtIndex:i withObjectAtIndex:i-1];
    [self rebuildComboPanel:nil];
}
- (void)moveSlotDown:(id)sender {
    NSInteger i = ((UIButton *)sender).tag - 1000;
    if (i<0 || i>=(NSInteger)xkeComboEditing.count-1) return;
    [xkeComboEditing exchangeObjectAtIndex:i withObjectAtIndex:i+1];
    [self rebuildComboPanel:nil];
}
- (void)delSlot:(id)sender {
    NSInteger i = ((UIButton *)sender).tag - 1000;
    if (i<0 || i>=(NSInteger)xkeComboEditing.count) return;
    [xkeComboEditing removeObjectAtIndex:i];
    [self rebuildComboPanel:nil];
}
- (void)tapSkillBtn:(UIButton *)sender {
    NSInteger i = sender.tag - 1000;
    if (i<0 || i>=(NSInteger)xkeComboEditing.count) return;
    NSDictionary *it = xkeComboEditing[i];
    NSString *msg = [NSString stringWithFormat:@"技能 %ld：%@（ID %@）\n再点一次删除", (long)(i+1), it[@"name"], it[@"id"]];
    XKELog(@"%@", msg);
    // 二次点击删除：用按钮标题标记
    if ([sender.titleLabel.text hasPrefix:@"✕"]) {
        [xkeComboEditing removeObjectAtIndex:i];
        [self rebuildComboPanel:nil];
    } else {
        [sender setTitle:[NSString stringWithFormat:@"✕%ld.%@", (long)(i+1), it[@"name"]]
                forState:UIControlStateNormal];
        [sender setTitleColor:[UIColor colorWithRed:1 green:0.45 blue:0.35 alpha:1] forState:UIControlStateNormal];
    }
}

#pragma mark 保存 / 循环库
- (void)applyCurrent:(id)s {
    NSString *ch = XKEComboChar();
    XKEComboSaveCurrent(ch, xkeComboEditing);
    XKELog(@"连招 应用 %lu 招：%@", (unsigned long)xkeComboEditing.count, XKEComboEncodeSkills(xkeComboEditing));
    [self closeComboPanel:nil];
}
- (void)saveToLibrary:(id)s {
    if (!xkeComboEditing.count) { XKELog(@"连招 循环为空，未保存"); return; }
    NSString *note = xkeComboNoteTf.text.length ? xkeComboNoteTf.text : @"未命名循环";
    NSMutableArray *lib = XKEComboLibrary();
    [lib addObject:@{@"note":note, @"char":XKEComboChar(),
                     @"data":XKEComboEncodeSkills(xkeComboEditing),
                     @"ts":[NSDate date].description}];
    XKEComboLibSave(lib);
    [[NSUserDefaults standardUserDefaults] setObject:note forKey:@"xke_ac_v159_lastnote"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    XKELog(@"连招 已存入循环库：%@（%lu招，库内%lu套）", note,
           (unsigned long)xkeComboEditing.count, (unsigned long)lib.count);
    [self closeComboPanel:nil];
}
- (void)openLibrary:(id)s {
    CGRect sf = [xkeWindow bounds];
    CGFloat bw = MIN(300, sf.size.width-24);
    CGFloat bh = MIN(420, sf.size.height-24);
    CGFloat py = MAX(12, (sf.size.height-bh)/2);
    xkeComboLibPanel = [[UIView alloc] initWithFrame:CGRectMake((sf.size.width-bw)/2, py, bw, bh)];
    [xkeComboLibPanel setBackgroundColor:[UIColor colorWithRed:0.06 green:0.07 blue:0.11 alpha:0.99]];
    [[xkeComboLibPanel layer] setCornerRadius:10];
    [[xkeComboLibPanel layer] setBorderColor:[UIColor colorWithRed:0.4 green:0.75 blue:1 alpha:1].CGColor];
    [[xkeComboLibPanel layer] setBorderWidth:1.2];
    [xkeWindow addSubview:xkeComboLibPanel];
    UIButton *xBtn3 = XKECBtn(@"✕", bw-34, 4, 28, 24, [UIColor whiteColor],
        [UIColor colorWithRed:1 green:0.4 blue:0.35 alpha:1], self, @selector(closeLibrary:));
    [xkeComboLibPanel addSubview:xBtn3];
    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(8,6,bw-16,22)];
    title.text = @"循环库（点一套载入）"; title.textColor=[UIColor colorWithRed:0.4 green:0.75 blue:1 alpha:1];
    title.font=[UIFont boldSystemFontOfSize:13]; title.textAlignment=NSTextAlignmentCenter;
    [xkeComboLibPanel addSubview:title];
    UIScrollView *list = [[UIScrollView alloc] initWithFrame:CGRectMake(8,32,bw-16,bh-80)];
    NSMutableArray *lib = XKEComboLibrary();
    CGFloat ly=4;
    if (!lib.count) {
        UILabel *none=[[UILabel alloc] initWithFrame:CGRectMake(8,20,bw-32,50)];
        none.text=@"(空) 先在设置里保存一套循环"; none.textColor=[UIColor lightGrayColor]; none.font=[UIFont systemFontOfSize:11];
        [list addSubview:none]; ly=70;
    }
    for (int i=0;i<(int)lib.count;i++) {
        NSDictionary *d=lib[i];
        NSArray *sk=XKEComboParseSkills(d[@"data"]);
        NSString *t=[NSString stringWithFormat:@"%@ · %lu招 · %@", d[@"note"], (unsigned long)sk.count, d[@"char"]];
        UIButton *b=XKECBtn(t,6,ly,bw-28,32,[UIColor whiteColor],[UIColor colorWithWhite:0.4 alpha:1],self,@selector(loadLibrary:));
        b.tag=3000+i;
        [list addSubview:b]; ly+=36;
    }
    list.contentSize=CGSizeMake(bw-16,ly+8);
    [xkeComboLibPanel addSubview:list];
    [xkeComboLibPanel addSubview:XKECBtn(@"关闭",12,bh-42,bw-24,32,[UIColor lightGrayColor],[UIColor lightGrayColor],self,@selector(closeLibrary:))];
}
- (void)loadLibrary:(UIButton *)sender {
    NSInteger i=sender.tag-3000;
    NSMutableArray *lib=XKEComboLibrary();
    if (i<0||i>=(NSInteger)lib.count) return;
    NSDictionary *d=lib[i];
    xkeComboEditing=[XKEComboParseSkills(d[@"data"]) mutableCopy];
    XKEComboSaveCurrent(XKEComboChar(), xkeComboEditing);
    if (d[@"note"]) [[NSUserDefaults standardUserDefaults] setObject:d[@"note"] forKey:@"xke_ac_v159_lastnote"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    XKELog(@"连招 从循环库载入：%@", d[@"note"]);
    [self closeLibrary:nil];
    [self rebuildComboPanel:nil];
}
- (void)closeLibrary:(id)s { [xkeComboLibPanel removeFromSuperview]; xkeComboLibPanel=nil; }
- (void)closeComboPanel:(id)s {
    [xkeComboNoteTf resignFirstResponder];
    [xkeComboPanel removeFromSuperview]; xkeComboPanel=nil;
    [xkeComboSkillPicker removeFromSuperview]; xkeComboSkillPicker=nil;
    [xkeComboLibPanel removeFromSuperview]; xkeComboLibPanel=nil;
    gHit.overlayActive=NO;
}
@end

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
    // 首次安装(无 xke_count) 默认 3 个；之后以磁盘值为准，可为 0
    int n;
    if ([[NSUserDefaults standardUserDefaults] objectForKey:@"xke_count"] == nil) n = 3;
    else n = (int)[[NSUserDefaults standardUserDefaults] integerForKey:@"xke_count"];
    if (n < 0) n = 0; if (n > 12) n = 12;
    for (int i = 0; i < n; i++) XKEAddHeroButton(i);

    // 按文字宽度算按钮宽度，贴合文字一圈（★ 字号大四号 10→14）
    UIFont *fSmall = [UIFont boldSystemFontOfSize:14];
    UIFont *fMid   = [UIFont boldSystemFontOfSize:14];
    CGFloat (^fitW)(NSString *, UIFont *, CGFloat) = ^CGFloat(NSString *t, UIFont *f, CGFloat pad) {
        return [t sizeWithAttributes:@{NSFontAttributeName:f}].width + pad;
    };
    CGFloat lh = 26;   // 外框缩小，文字字号不变
    CGFloat lw = fitW(@"ID对照表", fSmall, 8);
    CGFloat ww = fitW(@"装扮", fSmall, 8);
    CGFloat nw = fitW(@"新建", fSmall, 8);
    CGFloat hw = fitW(@"隐藏", fSmall, 8);
    CGFloat gap = 6;

    // ★ 四个按钮作为一整组水平居中（隐藏按钮也计入）
    CGFloat totalW = hw + gap + ww + gap + lw + gap + nw;
    CGFloat leftX = (ls.width - totalW) / 2;
    CGPoint lc = CGPointMake(leftX + hw + gap + ww + gap + lw/2, ls.height*0.033);
    NSString *lps = [[NSUserDefaults standardUserDefaults] stringForKey:@"xke_list_pos2"];
    if (lps) {
        NSArray *a = [lps componentsSeparatedByString:@","];
        if (a.count == 2) lc = CGPointMake([a[0] floatValue], [a[1] floatValue]);
    }
    lc.x = MAX(lw/2, MIN(lc.x, ls.width-lw/2));
    lc.y = MAX(lh/2, MIN(lc.y, ls.height-lh/2));
    xkeListBtn = [XKEDragBtn buttonWithType:UIButtonTypeCustom];
    [xkeListBtn setFrame:CGRectMake(0,0,lw,lh)];
    [xkeListBtn setCenter:lc];
    [(XKEDragBtn *)xkeListBtn setPosKey:@"xke_list_pos2"];
    [xkeListBtn setTitle:@"ID对照表" forState:UIControlStateNormal];
    [xkeListBtn setTitleColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1] forState:UIControlStateNormal];
    [xkeListBtn setBackgroundColor:[UIColor colorWithWhite:0.15 alpha:0.8]];
    [[xkeListBtn layer] setCornerRadius:5];
    [[xkeListBtn layer] setBorderColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1].CGColor];
    [[xkeListBtn layer] setBorderWidth:1.5];
    [[xkeListBtn titleLabel] setFont:fSmall];
    [xkeListBtn addTarget:xkeHelper action:@selector(listHeroes:) forControlEvents:UIControlEventTouchUpInside];
    [xkeListBtn addGestureRecognizer:[[UIPanGestureRecognizer alloc]
                                      initWithTarget:xkeListBtn action:@selector(onPan:)]];
    // ★ 绿字描述已按需求删除
    [xkePass addSubview:xkeListBtn];

    // 「装扮」按钮（ID 对照表左边，贴文字）
    xkeWardBtn = [XKEDragBtn buttonWithType:UIButtonTypeCustom];
    CGFloat wardX = lc.x - lw/2 - gap - ww;
    NSString *wps = [[NSUserDefaults standardUserDefaults] stringForKey:@"xke_ward_pos2"];
    if (wps) { NSArray *a=[wps componentsSeparatedByString:@","]; if (a.count==2) wardX=[a[0] floatValue]-ww/2; }
    [xkeWardBtn setFrame:CGRectMake(wardX, lc.y - lh/2, ww, lh)];
    [(XKEDragBtn *)xkeWardBtn setPosKey:@"xke_ward_pos2"];
    [xkeWardBtn setTitle:@"装扮" forState:UIControlStateNormal];
    [xkeWardBtn setTitleColor:[UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1] forState:UIControlStateNormal];
    [xkeWardBtn setBackgroundColor:[UIColor colorWithWhite:0.15 alpha:0.8]];
    [[xkeWardBtn layer] setCornerRadius:5];
    [[xkeWardBtn layer] setBorderColor:[UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1].CGColor];
    [[xkeWardBtn layer] setBorderWidth:1.5];
    [[xkeWardBtn titleLabel] setFont:fSmall];
    [xkeWardBtn addTarget:xkeWardrobeHelper action:@selector(open:) forControlEvents:UIControlEventTouchUpInside];
    [xkeWardBtn addGestureRecognizer:[[UIPanGestureRecognizer alloc]
                                      initWithTarget:xkeWardBtn action:@selector(onPan:)]];
    [xkePass addSubview:xkeWardBtn];

    // 「新建」按钮：★ 放到 ID 对照表右边，不可移动（长按动态添加）
    xkeNewBtn = [XKEDragBtn buttonWithType:UIButtonTypeCustom];
    CGFloat newX = lc.x + lw/2 + gap;
    NSString *nps = [[NSUserDefaults standardUserDefaults] stringForKey:@"xke_new_pos2"];
    if (nps) { NSArray *a=[nps componentsSeparatedByString:@","]; if (a.count==2) newX=[a[0] floatValue]-nw/2; }
    [xkeNewBtn setFrame:CGRectMake(newX, lc.y - lh/2, nw, lh)];
    [(XKEDragBtn *)xkeNewBtn setPosKey:@"xke_new_pos2"];
    [xkeNewBtn setTitle:@"新建" forState:UIControlStateNormal];
    [xkeNewBtn setTitleColor:[UIColor colorWithRed:0.35 green:0.65 blue:1.0 alpha:1] forState:UIControlStateNormal];  // 蓝色，与绿色装扮区分
    [xkeNewBtn setBackgroundColor:[UIColor colorWithWhite:0.15 alpha:0.85]];
    [[xkeNewBtn layer] setCornerRadius:5];
    [[xkeNewBtn layer] setBorderColor:[UIColor colorWithRed:0.35 green:0.65 blue:1.0 alpha:1].CGColor];
    [[xkeNewBtn layer] setBorderWidth:1.5];
    [[xkeNewBtn titleLabel] setFont:fSmall];
    UILongPressGestureRecognizer *nlp = [[UILongPressGestureRecognizer alloc]
                                         initWithTarget:xkeHelper action:@selector(onNewLong:)];
    [nlp setMinimumPressDuration:0.7];
    [xkeNewBtn addGestureRecognizer:nlp];
    [xkeNewBtn addGestureRecognizer:[[UIPanGestureRecognizer alloc]
                                     initWithTarget:xkeNewBtn action:@selector(onPan:)]];
    [xkePass addSubview:xkeNewBtn];

    // ★「隐藏」按钮：装扮按钮左边；长按隐藏全部按键（含自己），按音量键恢复
    xkeHideBtn = [XKEDragBtn buttonWithType:UIButtonTypeCustom];
    CGFloat hideX = wardX - gap - hw;
    NSString *hps = [[NSUserDefaults standardUserDefaults] stringForKey:@"xke_hide_pos"];
    if (hps) { NSArray *a=[hps componentsSeparatedByString:@","]; if (a.count==2) hideX=[a[0] floatValue]-hw/2; }
    [xkeHideBtn setFrame:CGRectMake(hideX, lc.y - lh/2, hw, lh)];
    [(XKEDragBtn *)xkeHideBtn setPosKey:@"xke_hide_pos"];
    [xkeHideBtn setTitle:@"隐藏" forState:UIControlStateNormal];
    [xkeHideBtn setTitleColor:[UIColor colorWithRed:0.95 green:0.55 blue:0.3 alpha:1] forState:UIControlStateNormal];
    [xkeHideBtn setBackgroundColor:[UIColor colorWithWhite:0.15 alpha:0.8]];
    [[xkeHideBtn layer] setCornerRadius:5];
    [[xkeHideBtn layer] setBorderColor:[UIColor colorWithRed:0.95 green:0.55 blue:0.3 alpha:1].CGColor];
    [[xkeHideBtn layer] setBorderWidth:1.5];
    [[xkeHideBtn titleLabel] setFont:fSmall];
    // ★ 长按才隐藏（防误触），按音量键恢复
    UILongPressGestureRecognizer *hlp = [[UILongPressGestureRecognizer alloc]
                                          initWithTarget:xkeHelper action:@selector(onHideLong:)];
    [hlp setMinimumPressDuration:0.7];
    [xkeHideBtn addGestureRecognizer:hlp];
    [xkeHideBtn addGestureRecognizer:[[UIPanGestureRecognizer alloc]
                                      initWithTarget:xkeHideBtn action:@selector(onPan:)]];
    [xkePass addSubview:xkeHideBtn];

    // ★ v159：连招按钮（左对齐独立一行，避开右侧侠客按钮，不与主行重叠）
    if (!xkeComboHelper) xkeComboHelper = [[XKEComboHelper alloc] init];
    CGFloat cy = lc.y + lh + 14;
    // 用最长文字算统一宽度，避免「连招设置」文字溢出重叠
    CGFloat cw = fitW(@"连招设置", fSmall, 14);
    xkeComboBtn = [XKEDragBtn buttonWithType:UIButtonTypeCustom];
    [xkeComboBtn setFrame:CGRectMake(0,0,cw,lh)];
    CGPoint cc = CGPointMake(12 + cw/2, cy);
    NSString *cps = [[NSUserDefaults standardUserDefaults] stringForKey:@"xke_combo_pos"];
    if (cps) { NSArray *a=[cps componentsSeparatedByString:@","]; if (a.count==2) cc=CGPointMake([a[0] floatValue],[a[1] floatValue]); }
    [xkeComboBtn setCenter:cc];
    [(XKEDragBtn *)xkeComboBtn setPosKey:@"xke_combo_pos"];
    [xkeComboBtn setTitle:@"▶连招" forState:UIControlStateNormal];
    [xkeComboBtn setTitleColor:[UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1] forState:UIControlStateNormal];
    [xkeComboBtn setBackgroundColor:[UIColor colorWithWhite:0.15 alpha:0.8]];
    [[xkeComboBtn layer] setCornerRadius:5];
    [[xkeComboBtn layer] setBorderColor:[UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1].CGColor];
    [[xkeComboBtn layer] setBorderWidth:1.5];
    [[xkeComboBtn titleLabel] setFont:fSmall];
    [xkeComboBtn addTarget:xkeComboHelper action:@selector(toggleCombo:) forControlEvents:UIControlEventTouchUpInside];
    [xkeComboBtn addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:xkeComboBtn action:@selector(onPan:)]];
    [xkePass addSubview:xkeComboBtn];

    // v184：移除「连招设置」按钮（实验功能已废弃，面板UI遮挡根源）


    // v186：移除「诊断」按钮

    // 状态提示对象保留（各处赋值安全），但★ 不再显示绿色状态字
    xkeStatus = [[UILabel alloc] initWithFrame:CGRectMake(0,0,1,1)];
    [xkeStatus setHidden:YES];

    XKERebuildHitTable();
    [xkeWindow setHidden:NO];
    XKELog(@"v186 UI 创建, base=0x%lx 按钮数=%d 连招+预设版就绪", (unsigned long)XKEBase(), n);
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
    XKELog(@"=== XKE v186 注入（连招+装扮预设+FxIndex修复）===");
    XKESetupVolumeListener();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3*NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        @try { XKEBuildUI(); }
        @catch (NSException *e) { XKELog(@"异常: %@", [e reason]); }
    });
}
