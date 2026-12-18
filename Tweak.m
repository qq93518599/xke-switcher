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
static const uintptr_t RVA_RUN_LUA_STRING     = 0x3ED2DD4;   // AutoRunAction.RunLuaString(string)
static const uintptr_t RVA_LUA_GET_INSTANCE   = 0x41B2F18;   // Lua.get_Instance()
static const uintptr_t RVA_GET_PORTRAIT_BY_EX = 0x425F014;   // Lua2CSData.GetPortraitIDByExteriorID(int)
static const uintptr_t RVA_GET_PORTRAIT_VO    = 0x425EC70;   // Lua2CSData.GetPortraitVo(int)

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
        sub = [NSString stringWithFormat:@"款%d", idx];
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
// ★ 直接调 C# 静态：外装ID -> 头像ID -> Vo
typedef int32_t (*XKEFnPortraitByEx)(int32_t, const void *);
typedef void    *(*XKEFnPortraitVo)(int32_t, const void *);
static int32_t XKEPortraitIDByExterior(int32_t ex) {
    XKEFnPortraitByEx f = (XKEFnPortraitByEx)(XKEBase() + RVA_GET_PORTRAIT_BY_EX);
    return f(ex, NULL);   // 静态方法隐藏 MethodInfo*
}
static void *XKEPortraitVo(int32_t pid) {
    XKEFnPortraitVo f = (XKEFnPortraitVo)(XKEBase() + RVA_GET_PORTRAIT_VO);
    return f(pid, NULL);
}
// 打印 Vo 前若干字段（猜偏移，用于找图标资源名）
static NSString *XKEVoDump(void *vo) {
    if (!XKEValidPtr(vo)) return @"(null)";
    NSMutableString *m = [NSMutableString string];
    for (int off = 0x10; off <= 0x80; off += 8) {
        void *p = *(void **)((uint8_t *)vo + off);
        NSString *str = XKEReadStr(p);
        int32_t iv = *(int32_t *)((uint8_t *)vo + off);
        [m appendFormat:@"+%02X=%d/%@ ", off, iv, str ?: @"-"];
    }
    return m;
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
- (void)luaProbe:(id)s;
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
// ★ 四个组：每组一个 ID 段 + 一个函数（外观=Represent / 特效=TrackRepresent）
//   超武外观 100001~100050(50) / 复刻外观 200001~200039(38,缺200038)
//   超武特效 100001~100050(50) / 复刻特效 200001~200039(38,缺200038)
//   名字按 50 侠客表(PLAYER_FORCE_ID) 依序号套用，100010=祁进 已验证
- (NSArray *)superWeaponItems {
    NSDictionary *nameMap = XKESuperNames();
    NSMutableArray *items = [NSMutableArray array];
    struct { const char *grp; int base; int count; const char *fn; } defs[] = {
        {"超武外观", 100000, 50, "EX"},
        {"复刻外观", 200000, 39, "EX"},
        {"超武特效", 100000, 50, "FX"},
        {"复刻特效", 200000, 39, "FX"},
    };
    for (int d = 0; d < 4; d++) {
        for (int seq = 1; seq <= defs[d].count; seq++) {
            if (defs[d].base == 200000 && seq == 38) continue;   // 200038 不存在
            int iid = defs[d].base + seq;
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
        // ★ 超武四组顺序：超武外观(50) / 超武特效(50) / 复刻外观(38) / 复刻特效(38)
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
    // ★ 临时探测按钮（用完即删）
    UILabel *tip = [[UILabel alloc] initWithFrame:CGRectMake(10, 70, pw-100, 20)];
    [tip setText:@"点组名折叠 · 点击试穿，切场景会还原"];
    [tip setTextColor:[UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1]];
    [tip setFont:[UIFont systemFontOfSize:9]];
    [xkeWardBox addSubview:tip];
    UIButton *lp = [UIButton buttonWithType:UIButtonTypeSystem];
    [lp setFrame:CGRectMake(pw-86, 66, 78, 26)];
    [lp setTitle:@"头像探测" forState:UIControlStateNormal];
    [lp setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [lp setBackgroundColor:[UIColor colorWithRed:0.6 green:0.25 blue:0.7 alpha:1]];
    [[lp layer] setCornerRadius:6];
    [[lp titleLabel] setFont:[UIFont boldSystemFontOfSize:10]];
    [lp addTarget:self action:@selector(luaProbe:) forControlEvents:UIControlEventTouchUpInside];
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
- (void)luaProbe:(id)s {
    NSMutableString *out = [NSMutableString string];
    [out appendFormat:@"=== 头像联动探测 v44 ===\nbase=0x%lx\n", (unsigned long)XKEBase()];
    NSArray *tests = @[
      // 1. 确认事件与 PushEvent 可用
      @"return 'OnExteriorChanged='..tostring(UIEventType and UIEventType.OnExteriorChanged)..'|PushEvent='..tostring(UIHelper and UIHelper.PushEvent)",
      // 2. 找 UIBaseUserPortrait 实例（看能否拿到当前 HUD 头像对象）
      @"local s={} for k,v in pairs(_G) do if tostring(v)=='UIBaseUserPortrait' then s[#s+1]=tostring(k) end end return table.concat(s,',')",
      // 3. PushEvent 定义/来源（反查可调用的本地刷新）
      @"return tostring(UIHelper and UIHelper.PushEvent)",
      // 4. 试推事件：外装ID=1，看是否报错
      @"local ok,v=pcall(function() UIHelper.PushEvent(UIEventType.OnExteriorChanged,1) return 'pushed' end) return tostring(ok)..'|'..tostring(v)",
      // 5. 带 3 参数版本
      @"local ok,v=pcall(function() UIHelper.PushEvent(UIEventType.OnExteriorChanged,1,0,0) return 'pushed3' end) return tostring(ok)..'|'..tostring(v)",
      // 6. 相关事件全列
      @"return '387='..tostring(UIEventType.OnExteriorChanged)..' 388='..tostring(UIEventType.OnGeneralExteriorChanged)..' 389='..tostring(UIEventType.OnWeaponExteriorChanged)..' 382='..tostring(UIEventType.ExteriorWearResult)"
    ];
    for (NSString *code in tests) {
        void *r = NULL;
        @try { r = XKERunLua(code); }
        @catch (NSException *e) { [out appendFormat:@"%@ -> 异常 %@\n\n", code, [e reason]]; continue; }
        NSString *content = XKEReadStr(r);
        [out appendFormat:@"%@\n   -> 值: %@\n\n", code, content ?: @"(非字符串)"];
    }
    // ★ 找 HUD 头像 UI 对象 / 本地刷新入口
    NSString *luaExtras[] = {
      // 1. 常见全局里的头像面板对象
      @"local s={} for k,v in pairs(_G) do local t=tostring(k) if string.find(t,'Portrait') or string.find(t,'HeadIcon') or string.find(t,'UserInfo') or string.find(t,'MainUI') then s[#s+1]=t..'='..type(v) end end return table.concat(s,',')",
      // 2. UIBaseUserPortrait 的方法（含 UpdatePortraitIcon）签名探测
      @"return tostring(UIBaseUserPortrait and UIBaseUserPortrait.UpdatePortraitIcon)..'|'..tostring(UIBaseUserPortrait and UIBaseUserPortrait.UpdatePortraitAndFrameIcon)",
      // 3. LocalUserInfo / AccountModule 全局
      @"return tostring(LocalUserInfo)..'|'..tostring(AccountModule)..'|'..tostring(UIManager)",
      // 4. 试推 SwitchPortrait(501) 事件，看有无报错
      @"local ok,v=pcall(function() UIHelper.PushEvent(UIEventType.SwitchPortrait,4) return 'ok' end) return tostring(ok)..'|'..tostring(v)",
      // 5. 试推 ExteriorWearResult(382)
      @"local ok,v=pcall(function() UIHelper.PushEvent(UIEventType.ExteriorWearResult,1) return 'ok' end) return tostring(ok)..'|'..tostring(v)",
      // 6. 找 UIManager 的当前面板列表（可能含 HUD）
      @"local ok,v=pcall(function() return tostring(UIManager.GetPanel('UIMain')) end) return tostring(ok)..'|'..tostring(v)",
      // 7-9. 直接调 UIBaseUserPortrait 的刷新函数（各种参数形式）
      @"local ok,v=pcall(function() UIBaseUserPortrait:UpdatePortraitIcon(4) return 'ok' end) return 'colon1='..tostring(ok)..'|'..tostring(v)",
      @"local ok,v=pcall(function() UIBaseUserPortrait.UpdatePortraitIcon(4) return 'ok' end) return 'dot1='..tostring(ok)..'|'..tostring(v)",
      @"local ok,v=pcall(function() UIBaseUserPortrait:UpdatePortraitAndFrameIcon(4,0) return 'ok' end) return 'both='..tostring(ok)..'|'..tostring(v)",
      // 10. UIBaseUserPortrait 类表的所有键（找实例/单例/字段）
      @"local s={} for k,v in pairs(UIBaseUserPortrait or {}) do s[#s+1]=tostring(k)..'='..type(v) end return table.concat(s,',')",
      // 11. 冒号调用后读类表上的头像相关字段是否被写入
      @"pcall(function() UIBaseUserPortrait:UpdatePortraitIcon(4) end) local s={} for k,v in pairs(UIBaseUserPortrait or {}) do if string.find(tostring(k),'Portrait') or string.find(tostring(k),'Icon') then s[#s+1]=tostring(k)..'='..tostring(v) end end return table.concat(s,',')",
      // 12. 找所有 table 类型全局里带 UpdatePortraitIcon 的（即真实实例）
      @"local s={} for k,v in pairs(_G) do if type(v)=='table' and rawget(v,'UpdatePortraitIcon') then s[#s+1]=tostring(k) end end return table.concat(s,',')",
      // 13. _G 里所有 table 全局中含 portraitSprite/iconSprite 之类字段的
      @"local s={} for k,v in pairs(_G) do if type(v)=='table' then for k2,v2 in pairs(v) do local t=tostring(k2) if string.find(t,'prite') or string.find(t,'eadIcon') or string.find(t,'ortraitIcon') then s[#s+1]=tostring(k)..'.'..t end end end end return table.concat(s,',')",
      // 14. 关键函数存在性 + UICommon 全部方法
      @"local s={} for k,v in pairs(UICommon or {}) do s[#s+1]=tostring(k) end return 'UICommon:'..table.concat(s,',')",
      // 15. UILoadHelper 里头像相关方法
      @"local s={} for k,v in pairs(UILoadHelper or {}) do local t=tostring(k) if string.find(t,'Head') or string.find(t,'Exterior') or string.find(t,'Icon') then s[#s+1]=t end end return 'UILoadHelper:'..table.concat(s,',')",
      // 16. 直接调 UICommon.UpdateHeadIcon 试（各种参数）
      @"local ok,v=pcall(function() UICommon.UpdateHeadIcon(4) return 'ok' end) return 'UICommon1='..tostring(ok)..'|'..tostring(v)",
      @"local ok,v=pcall(function() UICommon:UpdateHeadIcon(4) return 'ok' end) return 'UICommonC='..tostring(ok)..'|'..tostring(v)",
      // 17. 直接调 UILoadHelper.LoadExteroirHeadIcon 试
      @"local ok,v=pcall(function() return tostring(UILoadHelper.LoadExteroirHeadIcon(4)) end) return 'LoadEx='..tostring(ok)..'|'..tostring(v)",
      // 18. 设 UIBaseUserPortrait.nPortraitID 再调刷新
      @"local ok,v=pcall(function() UIBaseUserPortrait.nPortraitID=4; UIBaseUserPortrait:UpdatePortraitIcon() return 'ok' end) return 'setn+'..tostring(ok)..'|'..tostring(v)",
      // 19. OnInitHeadIcon 试
      @"local ok,v=pcall(function() UIBaseUserPortrait:OnInitHeadIcon(4) return 'ok' end) return 'OnInit='..tostring(ok)..'|'..tostring(v)",
      // 20. UIPanel 全局 / list（NGUI 面板列表）
      @"return 'UIPanel='..tostring(UIPanel)..'|list='..tostring(UIPanel and UIPanel.list)",
      // 21. 枚举 UIPanel.list 里每个面板名字
      @"local s={} if UIPanel and UIPanel.list then for i=1,#UIPanel.list do s[#s+1]=tostring(UIPanel.list[i].name) end end return table.concat(s,',')",
      // 22. UIHelper.SetBtnSpriteByID 试
      @"local ok,v=pcall(function() return tostring(UIHelper.SetBtnSpriteByID) end) return 'SetBtnSpriteByID='..tostring(ok)..'|'..tostring(v)",
      // 23. UILoadHelper:GetLoadCardExteriorPortrait 试
      @"local ok,v=pcall(function() return tostring(UILoadHelper:GetLoadCardExteriorPortrait(4)) end) return 'GetLoadCardExteriorPortrait='..tostring(ok)..'|'..tostring(v)",
      // 24. 找 _G 里所有 userdata/table 全局含 name 且像 UI 对象的
      @"local s={} for k,v in pairs(_G) do if type(v)=='userdata' then s[#s+1]=tostring(k) end end return 'userdata:'..table.concat(s,',')",
      // 25. UIRoot / UICamera 等 NGUI 根
      @"return 'UIRoot='..tostring(UIRoot)..'|UICamera='..tostring(UICamera)..'|NGUITools='..tostring(NGUITools)",
      // 26. g_MainPlayer 结构
      @"local ok,v=pcall(function() return tostring(g_MainPlayer)..'|'..tostring(g_MainPlayer.GetType and g_MainPlayer:GetType()) end) return 'g_MainPlayer='..tostring(ok)..'|'..tostring(v)",
      // 27. Lua2CS.LoadImg 签名/存在
      @"return 'LoadImg='..tostring(Lua2CS and Lua2CS.LoadImg)",
      // 28. 找所有 table 全局中含 UIBasicSprite 类型字段（头像控件常挂在面板表里）
      @"local s={} for k,v in pairs(_G) do if type(v)=='table' then for k2,v2 in pairs(v) do if type(v2)=='userdata' and string.find(tostring(k2),'ortrait') or (type(v2)=='userdata' and string.find(tostring(k2),'ead')) then s[#s+1]=tostring(k)..'.'..tostring(k2) end end end end return table.concat(s,',')",
      // 29. 常见 HUD 面板全局名
      @"local s={} for k,v in pairs(_G) do local t=tostring(k) if string.find(t,'MainPanel') or string.find(t,'HeadPanel') or string.find(t,'UserInfo') or string.find(t,'UIMain') or string.find(t,'HUD') then s[#s+1]=t..'='..type(v) end end return table.concat(s,',')",
      // 30. 试调 Lua2CS.LoadImg 传 nil 看参数报错（确认签名）
      @"local ok,v=pcall(function() Lua2CS.LoadImg(nil,4,0,false,false) return 'ok' end) return 'LoadImgNil='..tostring(ok)..'|'..tostring(v)",
      // 31. UIMainCityActionView 全部键+类型（HUD 视图，找 sprite 字段）
      @"local s={} for k,v in pairs(UIMainCityActionView or {}) do s[#s+1]=tostring(k)..'='..type(v) end return 'ActionView:'..table.concat(s,',')",
      // 32. UIMainCityActionView 里 userdata 字段详情
      @"local s={} for k,v in pairs(UIMainCityActionView or {}) do if type(v)=='userdata' then s[#s+1]=tostring(k)..'='..tostring(v) end end return 'AV_ud:'..table.concat(s,',')",
      // 33. UIBaseUserPortrait 的 metatable / __index
      @"local mt=getmetatable(UIBaseUserPortrait) return 'mt='..tostring(mt)..'|idx='..tostring(mt and mt.__index)",
      // 34. 扫所有 table 全局里所有 userdata 字段（不限名字）
      @"local s={} for k,v in pairs(_G) do if type(v)=='table' then for k2,v2 in pairs(v) do if type(v2)=='userdata' then s[#s+1]=tostring(k)..'.'..tostring(k2) end end end end return 'ud:'..table.concat(s,',')",
      // 35. g_MainPlayer 上头像相关方法
      @"local s={} local ok=pcall(function() for k,v in pairs(g_MainPlayer) do local t=tostring(k) if string.find(t,'ortrait') or string.find(t,'Head') or string.find(t,'Icon') then s[#s+1]=t end end end) return 'gp='..tostring(ok)..'|'..table.concat(s,',')",
      // 36. UIMainCityActionView.instance 全部字段
      @"local s={} for k,v in pairs(UIMainCityActionView.instance or {}) do s[#s+1]=tostring(k)..'='..type(v) end return 'AVInstance:'..table.concat(s,',')",
      // 37. 自动扫描：两层嵌套找带 sprite 特征的对象并试 LoadImg
      @"local tried=0 local good={} local seen={} local function scan(t,path,depth) if depth>2 or type(t)~='table' or seen[t] then return end seen[t]=true for k,v in pairs(t) do local p=path..'.'..tostring(k) local kt=tostring(k) if type(v)=='userdata' then local ok,e=pcall(function() Lua2CS.LoadImg(v,4,0,false,false) end) tried=tried+1 if ok then good[#good+1]=p end elseif type(v)=='table' and (string.find(kt,'prite') or string.find(kt,'ead') or string.find(kt,'ortrait') or string.find(kt,'con')) then scan(v,p,depth+1) end end end for k,v in pairs(_G) do if type(v)=='table' then scan(v,tostring(k),0) end end return 'tried='..tried..'|good='..table.concat(good,',')",
      // 38. UICommon:UpdateHeadIcon 多参数形式（可能第一个是控件）
      @"local ok,v=pcall(function() UICommon:UpdateHeadIcon(4,0,0) return 'ok' end) return 'UpdateHeadIcon3='..tostring(ok)..'|'..tostring(v)",
      // 39. UIBaseUserPortrait:OnExteriorChanged 直接用
      @"local ok,v=pcall(function() UIBaseUserPortrait:OnExteriorChanged(1) return 'ok' end) return 'OnExChg='..tostring(ok)..'|'..tostring(v)",
      // 40. lbView 全部字段（★ 控件绑定表，最可能藏头像 sprite）
      @"local s={} for k,v in pairs(UIMainCityActionView.instance.lbView or {}) do s[#s+1]=tostring(k)..'='..type(v)..'/'..tostring(v) end return 'lbView:'..table.concat(s,',')",
      // 41. lbView 里 userdata 字段逐个试 LoadImg(4)
      @"local s={} for k,v in pairs(UIMainCityActionView.instance.lbView or {}) do if type(v)=='userdata' then local ok,e=pcall(function() Lua2CS.LoadImg(v,4,0,false,false) end) s[#s+1]=tostring(k)..'='..tostring(ok) end end return 'lbTry:'..table.concat(s,',')",
      // 42. 从 lbView 里找名字含 Portrait/Head/Icon 的键并试改
      @"local s={} for k,v in pairs(UIMainCityActionView.instance.lbView or {}) do local t=tostring(k) if string.find(t,'ortrait') or string.find(t,'ead') or string.find(t,'con') then local ok,e=pcall(function() Lua2CS.LoadImg(v,4,0,false,false) end) s[#s+1]=t..'='..tostring(ok)..'/'..tostring(e) end end return 'lbHead:'..table.concat(s,',')",
      // 43. instance.view 直接试 LoadImg
      @"local ok,v=pcall(function() Lua2CS.LoadImg(UIMainCityActionView.instance.view,4,0,false,false) return 'ok' end) return 'viewLoadImg='..tostring(ok)..'|'..tostring(v)",
      // 44. FindChild 找头像
      @"local ok,v=pcall(function() return tostring(UIMainCityActionView.instance.view:FindChild('HeadIcon')) end) return 'FindChild='..tostring(ok)..'|'..tostring(v)"
    };
    [out appendString:@"\n=== HUD 头像对象 / 本地刷新 ===\n"];
    for (int i = 0; i < 44; i++) {
        void *r = NULL;
        @try { r = XKERunLua(luaExtras[i]); }
        @catch (NSException *e) { [out appendFormat:@"异常 %@\n", [e reason]]; continue; }
        [out appendFormat:@"%@\n   -> 值: %@\n\n", luaExtras[i], XKEReadStr(r) ?: @"(非字符串)"];
    }
    [out appendString:@"★ 第4/5段推了 SwitchPortrait/ExteriorWearResult，请看左上角头像是否变化。"];
    [UIPasteboard generalPasteboard].string = out;
    XKELog(@"%@", out);
    xkeStatus.text = @"头像探测结果已复制→粘贴发我";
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
                for (NSString *k in order) {
                    NSArray *a = clusters[k];
                    if (a.count <= 1) {
                        // ★ 只有一套：直接作为可点行，不需要二次展开
                        NSMutableDictionary *m = [a.firstObject mutableCopy];
                        m[@"type"] = @"item";
                        m[@"variant"] = @(0);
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
    c.textLabel.text = [NSString stringWithFormat:@"%d  %@", [d[@"id"] intValue], d[@"name"]];
    c.textLabel.textColor = [UIColor whiteColor];
    c.textLabel.font = [UIFont systemFontOfSize:12];
    NSString *sub = d[@"sub"] ?: @"点击试穿";
    if (self.cat == 1 && [d[@"variant"] intValue] > 0)
        sub = [NSString stringWithFormat:@"%@ 第%d套", d[@"name"], [d[@"variant"] intValue]];
    c.detailTextLabel.text = sub;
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
    if (cat == 3) {
        // ★ 按「所在组」决定函数，传该行自己的 ID
        BOOL isFx = [d[@"func"] isEqualToString:@"FX"];
        NSString *lua = isFx
          ? [NSString stringWithFormat:
              @"FitOnData.MainCharacterFitOnWeaponTrackRepresent(%d); UIHelper.PushEvent(UIEventType.ChangeWeaponTrackRepresent,0,0); return 'FX'", iid]
          : [NSString stringWithFormat:
              @"FitOnData.MainCharacterFitOnWeaponRepresent(%d); UIHelper.PushEvent(UIEventType.ChangeWeaponRepresent,0,0); return 'EX'", iid];
        @try { XKERunLua(lua); } @catch (NSException *e) { XKELog(@"超武装备异常: %@", [e reason]); }
        xkeStatus.text = [NSString stringWithFormat:@"已装备%@ %d", isFx ? @"特效" : @"外观", iid];
    } else {
        @try { XKEApplyWardrobe(cat, iid); }
        @catch (NSException *e) { XKELog(@"试穿异常: %@", [e reason]); }
        xkeStatus.text = [NSString stringWithFormat:@"已本地试穿 %d（别人看不到）", iid];
        // ★ 外装：查官方映射拿头像ID，让 HUD 头像本地跟着变
        if (cat == 0) {
            int32_t pid = 0;
            @try { pid = XKEPortraitIDByExterior(iid); }
            @catch (NSException *e) { XKELog(@"头像映射异常: %@", [e reason]); }
            if (pid > 0) {
                NSString *lua = [NSString stringWithFormat:
                  @"local ok,v=pcall(function() if UIBaseUserPortrait and UIBaseUserPortrait.UpdatePortraitIcon then "
                   "UIBaseUserPortrait:UpdatePortraitIcon(%d); UIBaseUserPortrait:UpdatePortraitAndFrameIcon(%d,0); return 'called' end return 'nofn' end) return tostring(ok)..'|'..tostring(v)", pid, pid];
                @try { XKERunLua(lua); } @catch (NSException *e) { XKELog(@"头像刷新异常: %@", [e reason]); }
                XKELog(@"外装%d -> 头像%d 已尝试刷新", iid, pid);
            }
        }
    }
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
    }
    XKEHitRebuild(views);
}
// ★ 隐藏/显示全部悬浮按键；隐藏时命中表清空 -> 区域完全穿透到游戏
static void XKESetAllHidden(BOOL hidden) {
    xkeAllHidden = hidden;
    for (UIView *v in @[xkeListBtn, xkeWardBtn, xkeNewBtn, xkeHideBtn]) if (v) [v setHidden:hidden];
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

    // 状态提示对象保留（各处赋值安全），但★ 不再显示绿色状态字
    xkeStatus = [[UILabel alloc] initWithFrame:CGRectMake(0,0,1,1)];
    [xkeStatus setHidden:YES];

    XKERebuildHitTable();
    [xkeWindow setHidden:NO];
    XKELog(@"v56 UI 创建, base=0x%lx 按钮数=%d", (unsigned long)XKEBase(), n);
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
    XKELog(@"=== XKE v56 注入 ===");
    XKESetupVolumeListener();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3*NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        @try { XKEBuildUI(); }
        @catch (NSException *e) { XKELog(@"异常: %@", [e reason]); }
    });
}
