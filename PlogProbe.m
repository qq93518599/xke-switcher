//
//  PlogProbe.m — 跨平台登录只读探针（不修改任何逻辑）
//
//  用途：在 iOS 端读取 PlatformLogin 的平台相关状态，确认 iOS 包里
//        安卓登录分支是否还在、当前值是什么、区服地址是什么。
//
//  方法：按固定 RVA 调用 IL2CPP 方法（与 Tweak.m 同一套调用约定），
//        只读字段/调 getter，不做任何修改。
//
//  日志：Documents/plog.log
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <mach/mach.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <Security/SecureTransport.h>
#import <sys/socket.h>
#import <sys/utsname.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <stdarg.h>
#import <string.h>
#import "fishhook.h"
#if defined(PLOG_FLIP19) || defined(PLOG_FLIP20)
#import "lua_paths.h"
#endif

// PLOG_FLIP2 = 登录中压 Android、登录成功后恢复 iOS（新实验）
// PLOG_FLIP3 = Flip2 + 更早 armed + 入站抓包（recv/recvfrom/SSLRead）
// PLOG_FLIP4 = Flip3 基础上：平台登录成功后不立刻恢复 iOS，保持 Android 15 秒再恢复
//              （验证 gate 登录阶段是否需要在 Android 身份下完成）
// PLOG_FLIP5 = 全程保持 Android：登录中压 1，登录成功后也不恢复（验证「恢复 iOS 即掉线」）
// PLOG_FLIP6 = Flip5 + 读 LoginModule/NetworkManager 状态（gate 登录是否拿到 userInfo、错误码）
// PLOG_FLIP7 = Flip5 + 把 UserSave 的 LAST_PLATFORMTYPE 强制成 AndroidQQ(102)（从源头固定平台）
// PLOG_FLIP8 = Flip7 + 无条件打印 LAST_PLATFORMTYPE 字段/UserSave 读写结果 + LoginModule/NetworkManager 状态
// PLOG_FLIP9 = Flip8 + 修好 50ms 定时器（ARC 下局部 dispatch_source 会被释放导致从不触发）
// PLOG_FLIP10 = Flip9 去掉未验证的 NetworkManager 槽读取（Flip9 崩溃点），只保留已验证的 UserSave 写入
// PLOG_FLIP11 = Flip10 + 修掉 UserSave 传参 bug（IL2CPP 要 Il2CppString* 不是 NSString*）+ 安全检查 + 转储 UserSave
// PLOG_FLIP12 = 最小安全版：Flip5（osType 一直压 1）+ 修好的 50ms 定时器；不碰 UserSave、不读模块槽
// PLOG_FLIP13 = Flip12 + 打开 LM6 监控（LoginModule/NetworkManager 状态 + 错误码 + GameUID）
// PLOG_FLIP14 = Flip13 + 只读观察弹窗来源（UINavigationManager 顶层视图变化 + 游戏自身日志尾部）
// PLOG_FLIP15 = Flip14 + 枚举 UIWindowManager 已经打开的全部 UI 视图（弹窗在游戏内不在导航栈里）
// PLOG_FLIP16 = Flip15 + 弹窗(2304:SystemDialog)出现时深挖：C# 类名、UIView 参数、LuaBind 脚本路径
// PLOG_FLIP17 = Flip16 + 修类名跨页读取 + 解 LuaTable 参数(弹窗文案) + 弹窗瞬间 dump 游戏日志尾部
// PLOG_FLIP18 = Flip17 + 弹窗(登录过期)出现时全进程内存扫描该文案，定位是哪段 Lua/字符串常量弹的
// PLOG_FLIP19 = Flip18 + 调游戏自带 LuaLoader.LoadLuaFileSync 导出解密后的 Lua 脚本并搜"过期/重新登录"
// PLOG_FLIP20 = Flip19 + 扫全部 3988 条 Lua 路径，命中「登录过期」整串时把整份脚本内容打进日志
// PLOG_FLIP21 = Flip20 + 拦截 MIDAS 的 LoginExpired 回调（OnMidasLoginExpired 虚表槽），不再弹「登录过期」
// PLOG_FLIP22 = Flip17 + 纯数据修复：把 UIEventSystem 里 449(OnMidasServerError) 的监听列表清空（不碰代码页）
// PLOG_FLIP23 = Flip22 安静版：只保留 osType 强制 + 449 静音，关掉 50ms UI 枚举/抓包/快照（治一卡一卡）
// PLOG_FLIP24 = 正式版：和 Flip23 行为一致，但完全静音（不写任何日志、不建任何格式化字符串）
#if defined(PLOG_FLIP2) || defined(PLOG_FLIP3) || defined(PLOG_FLIP4) || defined(PLOG_FLIP5) || defined(PLOG_FLIP6) || defined(PLOG_FLIP7) || defined(PLOG_FLIP8) || defined(PLOG_FLIP9) || defined(PLOG_FLIP10) || defined(PLOG_FLIP11) || defined(PLOG_FLIP12) || defined(PLOG_FLIP13) || defined(PLOG_FLIP14) || defined(PLOG_FLIP15) || defined(PLOG_FLIP16) || defined(PLOG_FLIP17) || defined(PLOG_FLIP18) || defined(PLOG_FLIP19) || defined(PLOG_FLIP20) || defined(PLOG_FLIP21) || defined(PLOG_FLIP22) || defined(PLOG_FLIP23) || defined(PLOG_FLIP24)
#ifndef PLOG_FLIP_OS
#define PLOG_FLIP_OS 1
#endif
#endif

#if defined(PLOG_FLIP4) && !defined(PLOG_FLIP3)
#define PLOG_FLIP3 1
#endif

#if defined(PLOG_FLIP5) && !defined(PLOG_FLIP3)
#define PLOG_FLIP3 1
#endif

#if defined(PLOG_FLIP6) && !defined(PLOG_FLIP3)
#define PLOG_FLIP3 1
#endif

#if defined(PLOG_FLIP7) && !defined(PLOG_FLIP3)
#define PLOG_FLIP3 1
#endif

#if defined(PLOG_FLIP8) && !defined(PLOG_FLIP3)
#define PLOG_FLIP3 1
#endif

// Flip9 = Flip8 的全部功能 + 修好定时器，所以把它名下需要的都打开
#if defined(PLOG_FLIP9)
#ifndef PLOG_FLIP3
#define PLOG_FLIP3 1
#endif
#ifndef PLOG_FLIP7
#define PLOG_FLIP7 1
#endif
#ifndef PLOG_FLIP8
#define PLOG_FLIP8 1
#endif
#endif

// Flip10 = 修好的定时器 + osType 保持 Android + UserSave 写入（已验证的），但去掉 Flip6/8 的
// LoginModule/NetworkManager 读取（那里用了没验证的类槽 0x7DEB8D0，导致 Flip9 启动即闪退）
#if defined(PLOG_FLIP10)
#ifndef PLOG_FLIP3
#define PLOG_FLIP3 1
#endif
#ifndef PLOG_FLIP7
#define PLOG_FLIP7 1
#endif
#endif

// Flip12 = Flip5 最小安全版 + 修好的定时器
#if defined(PLOG_FLIP12)
#ifndef PLOG_FLIP3
#define PLOG_FLIP3 1
#endif
#ifndef PLOG_FLIP5
#define PLOG_FLIP5 1
#endif
#endif

// Flip11 = Flip10 + 修好 IL2CPP 传参 + UserSave 转储
#if defined(PLOG_FLIP11)
#ifndef PLOG_FLIP3
#define PLOG_FLIP3 1
#endif
#ifndef PLOG_FLIP7
#define PLOG_FLIP7 1
#endif
#endif

// Flip24 = 正式版：Flip23 的行为 + 全部日志静音
#if defined(PLOG_FLIP24)
#ifndef PLOG_FLIP23
#define PLOG_FLIP23 1
#endif
#ifndef PLOG_QUIET
#define PLOG_QUIET 1
#endif
#endif

// Flip23 = Flip22 的安静版（诊断全关）
#if defined(PLOG_FLIP23)
#ifndef PLOG_FLIP22
#define PLOG_FLIP22 1
#endif
#ifndef PLOG_FLIP_OS
#define PLOG_FLIP_OS 1
#endif
#endif

// Flip22 = Flip17 + 纯数据修复（不改代码页）：清空 UIEventSystem 里 449 的监听列表
#if defined(PLOG_FLIP22)
#ifndef PLOG_FLIP17
#define PLOG_FLIP17 1
#endif
#endif

// Flip21 = Flip17 + 把 MIDAS 的 LoginExpired 回调改成空操作（只做修复，不做 18/19/20 的重活）
#if defined(PLOG_FLIP21)
#ifndef PLOG_FLIP17
#define PLOG_FLIP17 1
#endif
#endif

// Flip20 = Flip19 + 扫全量路径 + 整份脚本入日志
#if defined(PLOG_FLIP20)
#ifndef PLOG_FLIP19
#define PLOG_FLIP19 1
#endif
#endif

// Flip19 = Flip18 + 导出解密 Lua
#if defined(PLOG_FLIP19)
#ifndef PLOG_FLIP18
#define PLOG_FLIP18 1
#endif
#endif

// Flip18 = Flip17 + 弹窗文案内存扫描
#if defined(PLOG_FLIP18)
#ifndef PLOG_FLIP17
#define PLOG_FLIP17 1
#endif
#endif

// Flip17 = Flip16 + 类名/参数解码修复
#if defined(PLOG_FLIP17)
#ifndef PLOG_FLIP16
#define PLOG_FLIP16 1
#endif
#endif

// Flip16 = Flip15 + SystemDialog(2304) 深挖
#if defined(PLOG_FLIP16)
#ifndef PLOG_FLIP15
#define PLOG_FLIP15 1
#endif
#endif

// Flip15 = Flip14 + 枚举 UIWindowManager 已打开的全部视图（弹窗在游戏内、不上导航栈）
#if defined(PLOG_FLIP15)
#ifndef PLOG_FLIP14
#define PLOG_FLIP14 1
#endif
#endif

// Flip14 = Flip13 + 只读观察弹窗来源（UINavigationManager 顶层视图变化 + 游戏自身日志尾部）
// （放在 Flip13 宏块之前，因为 Flip14 会把 PLOG_FLIP13 打开）
#if defined(PLOG_FLIP14)
#ifndef PLOG_FLIP13
#define PLOG_FLIP13 1
#endif
#endif

// Flip13 = Flip12（osType 保持 + 修好的定时器）+ 打开 LM6 监控（LoginModule/NetworkManager 状态）
#if defined(PLOG_FLIP13)
#ifndef PLOG_FLIP3
#define PLOG_FLIP3 1
#endif
#ifndef PLOG_FLIP5
#define PLOG_FLIP5 1
#endif
#ifndef PLOG_FLIP6
#define PLOG_FLIP6 1
#endif
#endif

static NSMutableSet *gSeen = nil;

static void plog_write(NSString *s) {
#if defined(PLOG_SAFE_LOG)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogsafe.log"];
#elif defined(PLOG_FLIP24)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip24.log"];
#elif defined(PLOG_FLIP23)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip23.log"];
#elif defined(PLOG_FLIP22)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip22.log"];
#elif defined(PLOG_FLIP21)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip21.log"];
#elif defined(PLOG_FLIP20)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip20.log"];
#elif defined(PLOG_FLIP19)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip19.log"];
#elif defined(PLOG_FLIP18)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip18.log"];
#elif defined(PLOG_FLIP17)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip17.log"];
#elif defined(PLOG_FLIP16)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip16.log"];
#elif defined(PLOG_FLIP15)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip15.log"];
#elif defined(PLOG_FLIP14)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip14.log"];
#elif defined(PLOG_FLIP13)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip13.log"];
#elif defined(PLOG_FLIP11)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip11.log"];
#elif defined(PLOG_FLIP12)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip12.log"];
#elif defined(PLOG_FLIP10)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip10.log"];
#elif defined(PLOG_FLIP9)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip9.log"];
#elif defined(PLOG_FLIP8)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip8.log"];
#elif defined(PLOG_FLIP7)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip7.log"];
#elif defined(PLOG_FLIP6)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip6.log"];
#elif defined(PLOG_FLIP5)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip5.log"];
#elif defined(PLOG_FLIP4)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip4.log"];
#elif defined(PLOG_FLIP3)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip3.log"];
#elif defined(PLOG_FLIP2)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip2.log"];
#elif defined(PLOG_FLIP_OS)
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plogflip.log"];
#else
    NSString *p = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/plog.log"];
#endif
    FILE *f = fopen([p fileSystemRepresentation], "a");
    if (f) { fprintf(f, "%s\n", [s UTF8String]); fclose(f); }
}

static void plog(NSString *fmt, ...) {
#ifdef PLOG_QUIET
    (void)fmt;
    return;          // 正式版：不写日志、不格式化、不打 NSLog（零开销）
#else
    va_list ap; va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    static double t0 = 0;
    double now = CFAbsoluteTimeGetCurrent();
    if (t0 == 0) t0 = now;
    NSString *line = [NSString stringWithFormat:@"[%7.2f] %@", now - t0, msg];
    plog_write(line);
    NSLog(@"[Plog] %@", msg);
#endif
}

// 只记录变化，避免刷屏
static void plog_once(NSString *key, NSString *fmt, ...) {
#ifdef PLOG_QUIET
    (void)key; (void)fmt;
    return;
#else
    va_list ap; va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (!gSeen) gSeen = [NSMutableSet set];
    if ([gSeen containsObject:key]) return;
    [gSeen addObject:key];
    plog(@"%@", msg);
#endif
}

#pragma mark - ===== 基础 =====

static uintptr_t PlogBase(void) {
    return (uintptr_t)_dyld_get_image_header(0);
}

// 精确校验：每个 RVA 只接受它在 3.3.0.974785 里的真实序言字节（8 字节）。
// 用一张表，避免"任意 stp 序言都放行"的误判。
typedef struct { uintptr_t rva; const char *hex; } PlogExpect;

static const PlogExpect gPlogExpect[] = {
    { 0x2C14940, "F657BDA9F44F01A9" },  // PlatformLogin.get_Instance()
    { 0x2C158C0, "F44FBEA9FD7B01A9" },  // get_PlatformType()
    { 0x2C15920, "F44FBEA9FD7B01A9" },  // get_OsType()
    { 0x2C153F8, "F44FBEA9FD7B01A9" },  // get_RegChannel()
    { 0x2C15458, "F44FBEA9FD7B01A9" },  // get_LoginChannel()
    { 0x2C15248, "F44FBEA9FD7B01A9" },  // get_PUID()
    { 0x2C152A8, "F44FBEA9FD7B01A9" },  // get_IsLogin()
    { 0x2C148C0, "F44FBEA9FD7B01A9" },  // get_IsEntertain()
    { 0x2C15500, "F44FBEA9FD7B01A9" },  // get_ServerList()
    { 0x2C15560, "F44FBEA9FD7B01A9" },  // get_UserServerList()
    { 0x2C156E0, "F44FBEA9FD7B01A9" },  // get_LastServer()
    { 0x2C15AB0, "F44FBEA9FD7B01A9" },  // get_LoginServerAddr()
    { 0x2C163B8, "F44FBEA9FD7B01A9" },  // GetConfig()
    { 0x423DC48, "F44FBEA9FD7B01A9" },  // Lua2CSData.GetPlatformLoginType()
    { 0x423DBD8, "F44FBEA9FD7B01A9" },  // Lua2CSData.RunEnviroment()
    { 0x423DF20, "F44FBEA9FD7B01A9" },  // Lua2CSData.GetRegisterChannelId()
    { 0x41C0020, "F44FBEA9FD7B01A9" },  // Lua2CS.GetPlatform()
};

static BOOL PlogVerifyPrologue(uintptr_t rva) {
    for (size_t i = 0; i < sizeof(gPlogExpect)/sizeof(gPlogExpect[0]); i++) {
        if (gPlogExpect[i].rva != rva) continue;
        const uint8_t *p = (const uint8_t *)(PlogBase() + rva);
        char hex[17];
        for (int j = 0; j < 8; j++) snprintf(hex + j*2, 3, "%02X", p[j]);
        hex[16] = 0;
        if (strcmp(hex, gPlogExpect[i].hex) == 0) return YES;
        plog(@"!!! prologue mismatch @0x%lx: got %s want %s",
             (unsigned long)rva, hex, gPlogExpect[i].hex);
        return NO;
    }
    return NO;
}

// 就绪判据：本游戏 IL2CPP 是静态链接、符号不导出，dlsym 查不到。
// 改为：App 进入活跃态 + 启动已满 8 秒（Unity 早已完成初始化）+ 入口指令校验。
static BOOL gPlogAppActive = NO;

static void PlogWatchActive(void) {
    [[NSNotificationCenter defaultCenter]
        addObserverForName:UIApplicationDidBecomeActiveNotification
                    object:nil queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
                    (void)note;
                    if (!gPlogAppActive) {
                        gPlogAppActive = YES;
                        plog(@"app active");
                    }
                }];
}

static BOOL PlogValidPtr(void *p) {
    uintptr_t a = (uintptr_t)p;
    return p && a >= 0x100000000ULL && (a & 0x7) == 0;
}

// 读取 IL2CPP string 需要 Runtime 已就绪；这里只在 armed 之后被调用
static NSString *PlogReadIl2CppStr(void *p) {
    if (!PlogValidPtr(p)) return nil;
    @try {
        int32_t len = *(int32_t *)((uint8_t *)p + 0x10);
        if (len <= 0 || len > 8192) return nil;
        return [NSString stringWithCharacters:(const unichar *)((uint8_t *)p + 0x14)
                                      length:(NSUInteger)len];
    } @catch (NSException *e) { return nil; }
}

#pragma mark - ===== RVA =====

static const uintptr_t RVA_PL_INSTANCE         = 0x2C14940;  // PlatformLogin.get_Instance()
static const uintptr_t RVA_PL_PLATFORM_TYPE    = 0x2C158C0;  // get_PlatformType()
static const uintptr_t RVA_PL_OS_TYPE          = 0x2C15920;  // get_OsType()
static const uintptr_t RVA_PL_REG_CHANNEL      = 0x2C153F8;  // get_RegChannel()
static const uintptr_t RVA_PL_LOGIN_CHANNEL    = 0x2C15458;  // get_LoginChannel()
static const uintptr_t RVA_PL_PUID             = 0x2C15248;  // get_PUID()
static const uintptr_t RVA_PL_IS_LOGIN         = 0x2C152A8;  // get_IsLogin()
static const uintptr_t RVA_PL_IS_ENTERTAIN      = 0x2C148C0; // get_IsEntertain()
static const uintptr_t RVA_PL_IS_WHITELIST      = 0x2C15520; // get_IsInsider() / IsCustomerServiceGM 附近，待验证
static const uintptr_t RVA_PL_SERVERLIST_JSON   = 0x2C154F0; // get_ServerListJsonText()
static const uintptr_t RVA_PL_SERVERLIST        = 0x2C15500; // get_ServerList()
static const uintptr_t RVA_PL_USER_SERVERLIST   = 0x2C15560; // get_UserServerList()
static const uintptr_t RVA_PL_LAST_SERVER       = 0x2C156E0; // get_LastServer()
static const uintptr_t RVA_PL_LOGIN_SERVER_ADDR = 0x2C15AB0; // get_LoginServerAddr()
static const uintptr_t RVA_PL_CONFIG            = 0x2C163B8; // GetConfig()
static const uintptr_t RVA_PL_APPID             = 0x2C14AE0; // 占位：get_APP_ID 另算

static const uintptr_t RVA_L2CSDATA_RUNENV      = 0x423DBD8; // Lua2CSData.RunEnviroment()
static const uintptr_t RVA_L2CSDATA_PLTYPE      = 0x423DC48; // Lua2CSData.GetPlatformLoginType()
static const uintptr_t RVA_L2CSDATA_CHANNELID   = 0x423DF20; // Lua2CSData.GetRegisterChannelId()
static const uintptr_t RVA_L2CS_GETPLATFORM     = 0x41C0020; // Lua2CS.GetPlatform()
static const uintptr_t RVA_L2CS_TRY_AUTOLOGIN   = 0x41CF6DC; // Lua2CS.TryAutoLoginPlatform()

#pragma mark - ===== 调用 =====

static void *PLInstance(void) {
    void *(*fn)(const void *) = (void *(*)(const void *))(PlogBase() + RVA_PL_INSTANCE);
    void *inst = fn(NULL);
    return PlogValidPtr(inst) ? inst : NULL;
}

static int PLInt(void *inst, uintptr_t rva) {
    if (!PlogValidPtr(inst)) return -1;
    int (*fn)(void *, const void *) = (int (*)(void *, const void *))(PlogBase() + rva);
    return fn(inst, NULL);
}

static BOOL PLBool(void *inst, uintptr_t rva) {
    if (!PlogValidPtr(inst)) return NO;
    BOOL (*fn)(void *, const void *) = (BOOL (*)(void *, const void *))(PlogBase() + rva);
    return fn(inst, NULL);
}

static void *PLObj(void *inst, uintptr_t rva) {
    if (!PlogValidPtr(inst)) return NULL;
    void *(*fn)(void *, const void *) = (void *(*)(void *, const void *))(PlogBase() + rva);
    void *o = fn(inst, NULL);
    return PlogValidPtr(o) ? o : NULL;
}

static int PLStaticInt(uintptr_t rva) {
    int (*fn)(const void *) = (int (*)(const void *))(PlogBase() + rva);
    return fn(NULL);
}

static void *PLStaticObj(uintptr_t rva) {
    void *(*fn)(const void *) = (void *(*)(const void *))(PlogBase() + rva);
    void *o = fn(NULL);
    return PlogValidPtr(o) ? o : NULL;
}

static const char *PLEnumName(int v) {
    switch (v) {
        case 0: return "INVALID";
        case 1: return "WX";
        case 2: return "QQ";
        case 5: return "Guest";
        case 7: return "Apple";
        case 99: return "Test";
        case 101: return "AndroidWX";
        case 102: return "AndroidQQ";
        case 103: return "iOSWX";
        case 104: return "iOSQQ";
        default: return "?";
    }
}

static const char *PLOsName(int v) {
    switch (v) { case 0: return "iOS"; case 1: return "Android"; case 99: return "Test"; default: return "?"; }
}

#pragma mark - ===== 直接读字段（不调用 getter，避免崩溃） =====

// PlatformLogin 字段偏移（来自 dump.cs，3.3.0.974785）
#define PL_OFF_CONFIG            0x50
#define PL_OFF_IS_LOGIN          0x8A
#define PL_OFF_REG_CHANNEL       0x98
#define PL_OFF_LOGIN_CHANNEL     0x9C
#define PL_OFF_PUID              0xA0
#define PL_OFF_PLATFORM_TYPE     0xA8
#define PL_OFF_OS_TYPE           0xAC
#define PL_OFF_SERVER_LIST       0xE8
#define PL_OFF_USER_SERVER_LIST  0x100
#define PL_OFF_LAST_SERVER       0x108
#define PL_OFF_RUN_ENV           0x13C
#define PL_OFF_SERVERLIST_JSON   0x198
#define PL_OFF_M_CONFIG_DEFAULT  0x48
#define PL_OFF_WAKEUP_PLATFORM   0x68
#define PL_OFF_ACCOUNT_TOKEN     0x78
#define PL_OFF_LOGIN_CB_PENDING  0x80
#define PL_OFF_DONE_TRY_AUTOLOGIN 0x8B
#define PL_OFF_LAST_ERROR        0x8C
#define PL_OFF_LAST_ERROR_MSG    0x90
#define PL_OFF_HTTP_RESP_TEXT    0x140
#define PL_OFF_AUTH_CLIENT_RESULT 0x148

static const char *PLErrorName(int v) {
    switch (v) {
        case 0: return "Success";
        case 1: return "InvalidArgs";
        case 2: return "Network";
        case 3: return "Timeout";
        case 4: return "Authentication";
        case 5: return "MaxRegister";
        case 6: return "ServerInternal";
        case 7: return "WXNotInstalled";
        case 8: return "QQNotInstalled";
        case 9: return "UserCancel";
        case 10: return "MaxUserCount";
        case 11: return "MaxUserCountHard";
        case 12: return "ClientVersionError";
        case 13: return "GetPermissionFaild";
        case 14: return "WhiteListUserOnly";
        case 15: return "NeedWait";
        case 16: return "NeedWaitLong";
        case 17: return "Banned";
        case 18: return "RedirectToReviewServer";
        default: return "?";
    }
}

#define SC_OFF_NAME              0x10
#define SC_OFF_GENERALADDR       0x28
#define SC_OFF_LOGIN_SERVER_ADDR 0x30

static int32_t PLReadInt(void *base, int off) {
    if (!PlogValidPtr(base)) return -1;
    return *(int32_t *)((uint8_t *)base + off);
}

static BOOL PLReadBool(void *base, int off) {
    if (!PlogValidPtr(base)) return NO;
    return *(uint8_t *)((uint8_t *)base + off) ? YES : NO;
}

static void *PLReadPtr(void *base, int off) {
    if (!PlogValidPtr(base)) return NULL;
    void *p = *(void **)((uint8_t *)base + off);
    return PlogValidPtr(p) ? p : NULL;
}

static NSString *PLReadStr(void *base, int off) {
    void *p = PLReadPtr(base, off);
    if (!p) return nil;
    return PlogReadIl2CppStr(p);
}

#pragma mark - ===== 读服务器列表 =====

static void plog_server_list(void *inst) {
    if (!PlogValidPtr(inst)) return;

    NSString *s = PLReadStr(inst, PL_OFF_SERVERLIST_JSON);
    if (s.length) {
        NSString *key = [NSString stringWithFormat:@"json:%lu", (unsigned long)s.length];
        plog_once(key, @"ServerListJson(len=%lu): %@", (unsigned long)s.length,
                  s.length > 500 ? [[s substringToIndex:500] stringByAppendingString:@"..."] : s);
    }

    void *list = PLReadPtr(inst, PL_OFF_SERVER_LIST);
    if (!PlogValidPtr(list)) {
        plog_once(@"list-nil", @"ServerList: nil");
        return;
    }
    // Il2Cpp List<T>: array(0x10) size(0x18 int32)
    void *items = PLReadPtr(list, 0x10);
    int32_t size = PLReadInt(list, 0x18);
    if (!PlogValidPtr(items) || size < 0 || size > 5000) {
        plog_once(@"list-bad", @"ServerList: items=%p size=%d", items, size);
        return;
    }
    int32_t maxLen = PLReadInt(items, 0x18);
    NSString *key = [NSString stringWithFormat:@"list:%d", size];
    if ([gSeen containsObject:key]) return;
    [gSeen addObject:key];
    plog(@"ServerList: size=%d arrayLen=%d", size, maxLen);
    int show = size < 12 ? size : 12;
    for (int i = 0; i < show; i++) {
        void *item = *(void **)((uint8_t *)items + 0x20 + i * sizeof(void *));
        if (!PlogValidPtr(item)) continue;
        int sid = PLReadInt(item, 0x10);
        int idx = PLReadInt(item, 0x14);
        NSString *name = PLReadStr(item, 0x18);
        NSString *addr = PLReadStr(item, 0x28);
        plog(@"  #%d id=%d idx=%d name=%@ addr=%@", i, sid, idx, name ?: @"-", addr ?: @"-");
    }
    if (size > show) plog(@"  ... (%d more)", size - show);
}

#pragma mark - ===== 实验：把 osType 改成 Android（仅 PLOG_FLIP_OS=1 时编译进来） =====

#ifdef PLOG_FLIP_OS
// 只改 m_osType(0xAC)，不动 m_platfromLoginType(0xA8)。
// 效果：登录 URL 里的 platType 从 0(iOS) 变 1(Android)；
//       get_Pf() 在非手游助手环境下本来就是原样返回 m_loginRet.pf，这里不改它。
//
// 19:56 更新（Flip2）：只在 isLogin==0（登录进行中）时压 1；
// 一旦 isLogin==1（登录成功、已进游戏），立刻恢复 0 并停手。
// 原因：上一版进游戏后仍每 100ms 压 1，客户端一直自称安卓，
// 服务端/心跳校验发现平台不符 → 几秒后判「登录过期」踢下线。
static int gFlipRestored = 0;
static int gFlipCount = 0;

#ifdef PLOG_FLIP4
// Flip4 只做一件事：登录成功后先不恢复 iOS，继续保持 Android 15 秒。
// 依据：loginGameCor 进游戏后有 10 秒超时（等 GS 下发 _userInfo），超时→ERROR+DoLogoutGame
// →弹「登录超时」。Flip3 在平台登录成功那一瞬恢复 iOS，等于 gate 登录握手又按 iOS 走。
// 这里不读任何未验证的类槽/偏移，只用已验证的 PlatformLogin 字段，避免崩溃。
#endif

#if !defined(PLOG_FLIP5) && !defined(PLOG_FLIP6) && !defined(PLOG_FLIP7) && !defined(PLOG_FLIP8) && !defined(PLOG_FLIP10) && !defined(PLOG_FLIP12)
static void plog_maybe_flip_ostype(void *inst) {
    if (!PlogValidPtr(inst)) return;
    int cur = *(int32_t *)((uint8_t *)inst + PL_OFF_OS_TYPE);
    BOOL isLogin = *(uint8_t *)((uint8_t *)inst + PL_OFF_IS_LOGIN) != 0;

#ifdef PLOG_FLIP4
    {
        static double tLoginOk = 0;
        static double lastLog = 0;
        if (!isLogin) {
            tLoginOk = 0;
            if (cur == 1) return;
            *(int32_t *)((uint8_t *)inst + PL_OFF_OS_TYPE) = 1;
            gFlipCount++;
            plog(@"### FLIP4 osType: %d -> 1 (Android) [登录中, 第 %d 次, m_platfromLoginType=%d]",
                 cur, gFlipCount, *(int32_t *)((uint8_t *)inst + PL_OFF_PLATFORM_TYPE));
            return;
        }
        if (tLoginOk == 0) {
            tLoginOk = CFAbsoluteTimeGetCurrent();
            plog(@"### FLIP4-LOGINOK 平台登录成功(osType=%d)，保持 Android 15s 再恢复 iOS", cur);
        }
        double wait = CFAbsoluteTimeGetCurrent() - tLoginOk;
        if (wait < 15.0) {
            if (cur != 1) *(int32_t *)((uint8_t *)inst + PL_OFF_OS_TYPE) = 1;
            if (CFAbsoluteTimeGetCurrent() - lastLog >= 2.0) {
                lastLog = CFAbsoluteTimeGetCurrent();
                plog(@"### FLIP4-HOLD osType=%d wait=%.1fs (继续 Android)", cur, wait);
            }
            return;
        }
        if (cur != 0) {
            *(int32_t *)((uint8_t *)inst + PL_OFF_OS_TYPE) = 0;
            gFlipRestored++;
            plog(@"### FLIP4-RESTORE osType: %d -> 0 (iOS) [保持 %.1fs 后恢复]", cur, wait);
        }
        return;
    }
#endif

    if (isLogin) {
        // 已登录：恢复真实平台（iOS=0），只记一次，之后不再碰
        if (cur != 0) {
            *(int32_t *)((uint8_t *)inst + PL_OFF_OS_TYPE) = 0;
            gFlipRestored++;
            plog(@"### FLIP-RESTORE osType: %d -> 0 (iOS)  [已登录，停止翻转]", cur);
        }
        return;
    }

    if (cur == 1) return;
    *(int32_t *)((uint8_t *)inst + PL_OFF_OS_TYPE) = 1;
    gFlipCount++;
    plog(@"### FLIP osType: %d -> 1 (Android)  [登录中, 第 %d 次, m_platfromLoginType=%d]",
         cur, gFlipCount, *(int32_t *)((uint8_t *)inst + PL_OFF_PLATFORM_TYPE));
}
#endif
#endif

#if defined(PLOG_FLIP5) || defined(PLOG_FLIP6) || defined(PLOG_FLIP7) || defined(PLOG_FLIP8) || defined(PLOG_FLIP9) || defined(PLOG_FLIP10) || defined(PLOG_FLIP11) || defined(PLOG_FLIP12)
// Flip5/6/7：全程保持 Android（登录中、进游戏后都不恢复）。
static void plog_maybe_flip_ostype(void *inst) {
    if (!PlogValidPtr(inst)) return;
    int cur = *(int32_t *)((uint8_t *)inst + PL_OFF_OS_TYPE);
    if (cur == 1) return;
    *(int32_t *)((uint8_t *)inst + PL_OFF_OS_TYPE) = 1;
    gFlipCount++;
    plog(@"### FLIP5 osType: %d -> 1 (Android，保持不恢复) [第 %d 次, isLogin=%d m_platfromLoginType=%d]",
         cur, gFlipCount, *(uint8_t *)((uint8_t *)inst + PL_OFF_IS_LOGIN) ? 1 : 0,
         *(int32_t *)((uint8_t *)inst + PL_OFF_PLATFORM_TYPE));
}
#endif

#if defined(PLOG_FLIP7) || defined(PLOG_FLIP8) || defined(PLOG_FLIP9) || defined(PLOG_FLIP10) || defined(PLOG_FLIP11)
// Flip7：从源头固定平台。
// TryAutoLogin 里 `w21 = UserSave.GetInt(this.LAST_PLATFORMTYPE, 0)`（0x2c2c42c），
// 然后 setPlatformLoginType(w21) / setOsType(w21)。也就是说「上次用的平台类型」是持久化的，
// 只要它还是 iOS 值，每次重连/重登都会被算回 osType=0。
// 这里把那个 key 的值直接写成 102(AndroidQQ)，让登录入口算出来的就是安卓。
static const uintptr_t RVA_USERSAVE_GETINSTANCE = 0x341788C;
static const uintptr_t RVA_USERSAVE_GETINT      = 0x3418178;  // static int GetInt(string key, int def)
static const uintptr_t RVA_USERSAVE_SETINT      = 0x3418080;  // static void SetInt(string key, int val)
static const uintptr_t RVA_USERSAVE_SAVE        = 0x3417CC0;  // instance void Save()
#define PL_OFF_LAST_PLATFORMTYPE 0x20

static void plog_flip7_fix_platform_key(void) {
    // 0.5s 一次足够；50ms 一次调 IL2CPP 太频繁
    static int tick = 0;
    if ((tick++ % 10) != 0) return;
    void *inst = PLInstance();
    if (!PlogValidPtr(inst)) return;
    // 注意：raw 才是 IL2CPP 认的 Il2CppString*。key 是 NSString，只能用于日志显示，
    // 传给 IL2CPP 的 GetInt/SetInt 会被当成字符串解引用直接闪退（Flip9 就是这么崩的）。
    void *raw = *(void **)((uint8_t *)inst + PL_OFF_LAST_PLATFORMTYPE);
    NSString *key = PLReadStr(inst, PL_OFF_LAST_PLATFORMTYPE);
    static BOOL loggedKey = NO;
    if (!loggedKey) {
        loggedKey = YES;
        plog(@"### FLIP7 raw@0x20=%p key=%@", raw, key ?: @"(nil)");
    }
    if (!PlogValidPtr(raw)) return;
    // 基本校验：Il2CppString 布局 [0..0xF]=klass/monitor，[0x10]=length，[0x14]=utf16 chars
    int32_t slen = *(int32_t *)((uint8_t *)raw + 0x10);
    if (slen <= 0 || slen > 256) {
        static BOOL loggedBadLen = NO;
        if (!loggedBadLen) { loggedBadLen = YES; plog(@"### FLIP7 raw@0x20 length=%d 异常，跳过", slen); }
        return;
    }

    // 这两个是 IL2CPP 静态方法：x0 = key(Il2CppString*)，没有 this 指针
    int (*getInt)(const void *, int, const void *) = (int (*)(const void *, int, const void *))(PlogBase() + RVA_USERSAVE_GETINT);
    void (*setInt)(const void *, int, const void *) = (void (*)(const void *, int, const void *))(PlogBase() + RVA_USERSAVE_SETINT);
    void *(*getInst)(const void *) = (void *(*)(const void *))(PlogBase() + RVA_USERSAVE_GETINSTANCE);

    void *us = getInst(NULL);
    if (!PlogValidPtr(us)) {
        static BOOL loggedNoUs = NO;
        if (!loggedNoUs) { loggedNoUs = YES; plog(@"### FLIP7 UserSave=null，跳过"); }
        return;
    }
    // 安全闸：UserSave._properties(0x20) 必须已加载，否则 SetInt 里 Dictionary.TryGetValue 会崩
    void *props = *(void **)((uint8_t *)us + 0x20);
    if (!PlogValidPtr(props)) {
        static BOOL loggedNoProps = NO;
        if (!loggedNoProps) { loggedNoProps = YES; plog(@"### FLIP7 UserSave._properties=null，跳过"); }
        return;
    }

    int cur = getInt(raw, 0, NULL);
    static int lastLogged = -999;
    if (cur == 102) {
        if (lastLogged != 102) { lastLogged = 102; plog(@"### FLIP7 key=%@ already=102(AndroidQQ)", key); }
        return;
    }
    // SetInt 内部最后会自动调 UserSave.Save()（0x3418160 处 bl 0x3417cc0），这里不用再手动 Save。
    setInt(raw, 102, NULL);
    int after = getInt(raw, 0, NULL);
    lastLogged = after;
    plog(@"### FLIP7 key=%@ %d -> %d (AndroidQQ)，已写入", key, cur, after);
}

#ifdef PLOG_FLIP11
// 一次性把 UserSave 的存储位置和内容转储出来（只读），确认「平台类型」到底存在哪里
static void plog_flip11_dump_usersave(void) {
    static BOOL done = NO;
    if (done) return;
    done = YES;
    @try {
        void *(*getInst)(const void *) = (void *(*)(const void *))(PlogBase() + RVA_USERSAVE_GETINSTANCE);
        void *us = getInst(NULL);
        if (PlogValidPtr(us)) {
            void *(*getPath)(void *, const void *) = (void *(*)(void *, const void *))(PlogBase() + 0x34177C4);
            NSString *path = PlogReadIl2CppStr(getPath(us, NULL));
            plog(@"### US path=%@", path ?: @"(nil)");
            if (path.length) {
                NSString *content = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
                plog(@"### US content len=%lu", (unsigned long)content.length);
                int shown = 0;
                for (NSString *line in [content componentsSeparatedByString:@"\n"]) {
                    if ([line rangeOfString:@"PLATFORM"].location != NSNotFound ||
                        [line rangeOfString:@"LAST_"].location != NSNotFound) {
                        plog(@"### US %@", line.length > 300 ? [line substringToIndex:300] : line);
                        if (++shown >= 10) break;
                    }
                }
                if (!shown) plog(@"### US (no PLATFORM/LAST_ keys found)");
            }
        }
        NSString *docs = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
        NSArray *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:docs error:nil];
        plog(@"### US Documents: %@", [names componentsJoinedByString:@", "]);
    } @catch (NSException *e) {
        plog(@"### US dump exception: %@", [e reason]);
    }
}
#endif
#endif

#if defined(PLOG_FLIP6) || defined(PLOG_FLIP8) || defined(PLOG_FLIP13)
// 读 LoginModule / NetworkManager 的关键状态：
//   GameModule<T> 类槽 = 0x7deb880 (LoginModule) / 0x7deb8d0 (NetworkManager)
//   get_Instance 通用 RVA = 0x4C11878（x0 = 类对象）
//   LoginModule: _isLoginInterrupt 0x2C, _userInfo 0x30 ; NetworkManager: lastLoginErr 0x150, banReason 0x158
static const uintptr_t RVA_GAMEMODULE_INSTANCE = 0x4C11878;
static const uintptr_t SLOT_LOGINMODULE   = 0x7DEB880;
static const uintptr_t SLOT_NETWORKMGR    = 0x7DEB8D0;

static void *plog_module_instance(uintptr_t slotOff) {
    void **slot = (void **)(PlogBase() + slotOff);
    void *klass = *slot;
    if (!PlogValidPtr(klass)) return NULL;
    void *(*fn)(void *, const void *) = (void *(*)(void *, const void *))(PlogBase() + RVA_GAMEMODULE_INSTANCE);
    void *inst = fn(klass, NULL);
    return PlogValidPtr(inst) ? inst : NULL;
}

static const char *plog_lserr_name(int v) {
    switch (v) {
        case 0: return "Success";
        case 101: return "AuthNotPass";
        case 102: return "CannotRecover";
        case 103: return "AlreadyIn";
        case 104: return "ProtoVerMismatch";
        case 105: return "CannotCreateUser";
        case 106: return "Banned";
        case 107: return "WhiteListOnly";
        case 108: return "NeedQueue";
        case 109: return "Timeout";
        case 110: return "TooManyClients";
        case 111: return "AreaPlatfromMismatch";
        case 112: return "NeedInitUser";
        case 113: return "NoSceneServer";
        case 114: return "MaxUserCount";
        case 115: return "MaxUserCountHard";
        case 116: return "BannedByJiaZhang";
        case 117: return "BannedBySafeIdip";
        case 118: return "BannedBySafeIdipGM";
        case 119: return "CrossRealmPlayDone";
        default: return "?";
    }
}

static void plog_flip6_watch(void) {
    void *lm = plog_module_instance(SLOT_LOGINMODULE);
    void *nm = plog_module_instance(SLOT_NETWORKMGR);
    if (!PlogValidPtr(lm)) return;
    void *ui = *(void **)((uint8_t *)lm + 0x30);
    int intr = *(uint8_t *)((uint8_t *)lm + 0x2C) ? 1 : 0;
    int isLoginSrv = *(uint8_t *)((uint8_t *)lm + 0x60) ? 1 : 0;
    int hasLogin = *(uint8_t *)((uint8_t *)lm + 0x61) ? 1 : 0;
    int lserr = PlogValidPtr(nm) ? *(int32_t *)((uint8_t *)nm + 0x150) : -1;
    NSString *ban = PlogValidPtr(nm) ? PLReadStr(nm, 0x158) : nil;
    static NSString *lastKey = nil;
    NSString *key = [NSString stringWithFormat:@"%d|%d|%d|%d|%d|%@",
                     PlogValidPtr(ui) ? 1 : 0, intr, isLoginSrv, hasLogin, lserr, ban ?: @"-"];
    if (![key isEqualToString:lastKey]) {
        lastKey = key;
        plog(@"### LM6 userInfo=%d interrupt=%d loginSrv=%d isHaveLogin=%d lastLoginErr=%d(%s) ban=%@",
             PlogValidPtr(ui) ? 1 : 0, intr, isLoginSrv, hasLogin, lserr,
             plog_lserr_name(lserr), ban ?: @"-");
    }
#ifdef PLOG_FLIP13
    // Flip13 追加：把「重新登录/建号失败」相关的状态一次性看全
    //   NetworkManager: m_StateMachine(0x160), m_GameUID(0x100), m_LocalGateServerId(0xF8),
    //                   m_LoginChannel(0x118), m_ReconnectNum(0x128), m_DelayConnect(0x124)
    //   LoginModule: _loginServerId(0x38), _isLoginInterrupt(0x2C), IsRelogin(0x50)
    static NSString *lastKey13 = nil;
    long long gsUid = PlogValidPtr(nm) ? *(long long *)((uint8_t *)nm + 0x100) : -1;
    int gateId = PlogValidPtr(nm) ? *(int32_t *)((uint8_t *)nm + 0xF8) : -1;
    int loginCh = PlogValidPtr(nm) ? *(int32_t *)((uint8_t *)nm + 0x118) : -1;
    int reconn = PlogValidPtr(nm) ? *(int32_t *)((uint8_t *)nm + 0x128) : -1;
    int stateM = -1;
    if (PlogValidPtr(nm)) {
        void *sm = *(void **)((uint8_t *)nm + 0x160);
        if (PlogValidPtr(sm)) stateM = *(int32_t *)((uint8_t *)sm + 0x10);
    }
    int loginSrvId = *(int32_t *)((uint8_t *)lm + 0x38);
    int isRelogin = *(uint8_t *)((uint8_t *)lm + 0x50) ? 1 : 0;
    int st = PlogValidPtr(lm) ? *(int32_t *)((uint8_t *)lm + 0x18) : -1;   // _serverVersion 首字段，仅作参考
    NSString *key13 = [NSString stringWithFormat:@"%lld|%d|%d|%d|%d|%d|%d",
                       gsUid, gateId, loginCh, reconn, stateM, loginSrvId, isRelogin];
    if (![key13 isEqualToString:lastKey13]) {
        lastKey13 = key13;
        plog(@"### LM13 gsUid=%lld gate=%d loginCh=%d reconn=%d state=%d loginSrvId=%d isRelogin=%d (lm+0x18=%d)",
             gsUid, gateId, loginCh, reconn, stateM, loginSrvId, isRelogin, st);
    }
#endif
#ifdef PLOG_FLIP8
    // 顺便读 ConfigConst 的超时参数（PlatformLoginTimeout 0x20 / PlatformAutoLoginTimeout 0x1C）
    static const uintptr_t RVA_CONSTCONST_GETINSTANCE = 0x3782278;
    void *(*getInst)(const void *) = (void *(*)(const void *))(PlogBase() + RVA_CONSTCONST_GETINSTANCE);
    void *cc = getInst(NULL);
    static float lastT1 = -1, lastT2 = -1;
    if (PlogValidPtr(cc)) {
        float autoTo = *(float *)((uint8_t *)cc + 0x1C);
        float loginTo = *(float *)((uint8_t *)cc + 0x20);
        if (autoTo != lastT1 || loginTo != lastT2) {
            lastT1 = autoTo; lastT2 = loginTo;
            plog(@"### CFG PlatformAutoLoginTimeout=%.1f PlatformLoginTimeout=%.1f", autoTo, loginTo);
        }
    }
#endif
}
#endif

#ifdef PLOG_FLIP14
#pragma mark - ===== Flip14 弹窗来源观察（只读） =====

// 安全读：任何可疑指针都先过 mach_vm_read_overwrite，读不到就返回 NO，不会崩
// iOS SDK 的 mach/mach_vm.h 会 #error unsupported，所以这里手写声明。
extern kern_return_t mach_vm_read_overwrite(vm_map_t target_task,
                                            mach_vm_address_t address,
                                            mach_vm_size_t size,
                                            mach_vm_address_t data,
                                            mach_vm_size_t *outsize);
static BOOL PlogSafeRead(const void *addr, void *dst, size_t n) {
    if (!addr || !dst || n == 0) return NO;
    mach_vm_size_t out = 0;
    kern_return_t kr = mach_vm_read_overwrite(mach_task_self(),
                                              (mach_vm_address_t)(uintptr_t)addr, (mach_vm_size_t)n,
                                              (mach_vm_address_t)(uintptr_t)dst, &out);
    return kr == KERN_SUCCESS && out == n;
}
static int32_t PlogSafeInt32(const void *addr) {
    int32_t v = 0;
    if (PlogSafeRead(addr, &v, 4)) return v;
    return 0;
}
static NSString *PlogSafeIl2CppStr(void *p) {    if (!p || ((uintptr_t)p & 7)) return nil;
    int32_t len = 0;
    if (!PlogSafeRead((const uint8_t *)p + 0x10, &len, 4)) return nil;
    if (len <= 0 || len > 512) return nil;
    unichar *buf = (unichar *)malloc((size_t)len * 2);
    if (!buf) return nil;
    NSString *s = nil;
    if (PlogSafeRead((const uint8_t *)p + 0x14, buf, (size_t)len * 2)) {
        s = [NSString stringWithCharacters:buf length:(NSUInteger)len];
    }
    free(buf);
    return s;
}

static void plog_flip14_dump_shell(void *shell, const char *tag) {
    if (!PlogValidPtr(shell)) return;
    int vid = PlogSafeInt32((const uint8_t *)shell + 0x10);
    void *vo = NULL;
    if (!PlogSafeRead((const uint8_t *)shell + 0x20, &vo, 8)) vo = NULL;
    NSString *vname = nil, *vpath = nil;
    if (PlogValidPtr(vo)) {
        void *s = NULL;
        if (PlogSafeRead((const uint8_t *)vo + 0x18, &s, 8)) vname = PlogSafeIl2CppStr(s);
        s = NULL;
        if (PlogSafeRead((const uint8_t *)vo + 0x20, &s, 8)) vpath = PlogSafeIl2CppStr(s);
    }
    void *args = NULL;
    NSMutableString *argstr = [NSMutableString string];
    if (PlogSafeRead((const uint8_t *)shell + 0x28, &args, 8) && PlogValidPtr(args)) {
        int len = PlogSafeInt32((const uint8_t *)args + 0x18);
        if (len > 0 && len <= 16) {
            for (int i = 0; i < len; i++) {
                void *e = NULL;
                if (!PlogSafeRead((const uint8_t *)args + 0x20 + 8 * i, &e, 8)) break;
                NSString *s = PlogSafeIl2CppStr(e);
                if (s.length) {
                    [argstr appendFormat:@"[%d]=%@ ", i, s.length > 140 ? [s substringToIndex:140] : s];
                } else {
                    [argstr appendFormat:@"[%d]=%p ", i, e];
                }
            }
        } else {
            [argstr appendFormat:@"len=%d", len];
        }
    }
    plog(@"### V14 %s id=%d name=%@ path=%@ args=%@",
         tag, vid, vname ?: @"-", vpath ?: @"-", argstr.length ? argstr : @"-");
}

// 游戏自己的日志（Documents/logs 下最新文件的新增部分）
static void plog_flip14_gamelog(void) {
    static NSString *curPath = nil;
    static long long lastSize = -1;
    static time_t lastPick = 0;
    time_t now = time(NULL);
    if (!curPath || now - lastPick > 3) {
        lastPick = now;
        NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/logs"];
        NSArray *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil];
        NSString *best = nil;
        NSDate *bestDate = nil;
        static BOOL listed = NO;
        if (!listed) {
            listed = YES;
            plog(@"### V14 logs dir: %@", [files componentsJoinedByString:@", "] ?: @"(nil)");
        }
        for (NSString *n in files) {
            NSString *p = [dir stringByAppendingPathComponent:n];
            NSDictionary *attr = [[NSFileManager defaultManager] attributesOfItemAtPath:p error:nil];
            NSDate *d = attr[NSFileModificationDate];
            if (!d) continue;
            if (!bestDate || [d compare:bestDate] == NSOrderedDescending) { bestDate = d; best = p; }
        }
        if (best && ![best isEqualToString:curPath]) {
            curPath = best;
            lastSize = 0;
            plog(@"### V14 gamelog -> %@", curPath.lastPathComponent);
        }
    }
    if (!curPath) return;
    NSDictionary *attr = [[NSFileManager defaultManager] attributesOfItemAtPath:curPath error:nil];
    long long size = [attr[NSFileSize] longLongValue];
    if (size <= lastSize) { lastSize = size; return; }
    long long from = lastSize;
    if (size - from > 65536) from = size - 65536;
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:curPath];
    if (!fh) return;
    NSString *chunk = nil;
    @try {
        [fh seekToFileOffset:(unsigned long long)from];
        NSData *data = [fh readDataToEndOfFile];
        chunk = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        if (!chunk) chunk = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
    } @catch (NSException *e) { chunk = nil; }
    @try { [fh closeFile]; } @catch (NSException *e) {}
    lastSize = size;
    if (!chunk.length) return;
    int shown = 0;
    for (NSString *line in [chunk componentsSeparatedByString:@"\n"]) {
        NSString *l = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (l.length < 4) continue;
        NSString *low = l.lowercaseString;
        if ([low containsString:@"login"] || [low containsString:@"relogin"] ||
            [low containsString:@"logout"] || [low containsString:@"kick"] ||
            [low containsString:@"timeout"] || [low containsString:@"expire"] ||
            [low containsString:@"error"] || [low containsString:@"平台"] ||
            [l containsString:@"登录"] || [l containsString:@"超时"] || [l containsString:@"过期"]) {
            plog(@"### GAMELOG %@", l.length > 260 ? [l substringToIndex:260] : l);
            if (++shown >= 12) break;
        }
    }
}

static void plog_flip14_watch(void) {
    // 1) PlatformLogin 自身错误/超时相关字段
    void *pl = PLInstance();
    static NSString *lastPlKey = nil;
    if (PlogValidPtr(pl)) {
        uint8_t pending = 0;
        float to = 0;
        int32_t lerr = 0;
        void *msgp = NULL;
        PlogSafeRead((const uint8_t *)pl + 0x80, &pending, 1);
        PlogSafeRead((const uint8_t *)pl + 0x84, &to, 4);
        PlogSafeRead((const uint8_t *)pl + 0x8C, &lerr, 4);
        if (PlogSafeRead((const uint8_t *)pl + 0x90, &msgp, 8)) { /* msgp may be nil */ }
        NSString *lmsg = PlogSafeIl2CppStr(msgp);
        NSString *k = [NSString stringWithFormat:@"%d|%.1f|%d|%@", pending, to, lerr, lmsg ?: @"-"];
        if (![k isEqualToString:lastPlKey]) {
            lastPlKey = k;
            plog(@"### V14 pl pending=%d timeout=%.1f lastError=%d(%s) msg=%@",
                 pending, to, lerr, plog_lserr_name(lerr), lmsg ?: @"-");
        }
    }

    // 2) 顶层视图（弹窗会是某个 UIView 名字 + Args 里带文案）
    void *nav = NULL;
    void *(*getNav)(const void *) = (void *(*)(const void *))(PlogBase() + 0x32C85B8);
    @try { nav = getNav(NULL); } @catch (NSException *e) { nav = NULL; }
    static NSString *lastKey = nil;
    if (PlogValidPtr(nav)) {
        void *(*getTop)(void *, const void *) = (void *(*)(void *, const void *))(PlogBase() + 0x32CD5AC);
        void *(*getSecond)(void *, const void *) = (void *(*)(void *, const void *))(PlogBase() + 0x32CD6F4);
        int (*cnt)(void *, const void *) = (int (*)(void *, const void *))(PlogBase() + 0x32CD04C);
        int c = -1;
        @try { c = cnt(nav, NULL); } @catch (NSException *e) {}
        void *top = NULL, *sec = NULL;
        @try { top = getTop(nav, NULL); } @catch (NSException *e) {}
        @try { sec = getSecond(nav, NULL); } @catch (NSException *e) {}
        int topId = PlogValidPtr(top) ? PlogSafeInt32((const uint8_t *)top + 0x10) : 0;
        int secId = PlogValidPtr(sec) ? PlogSafeInt32((const uint8_t *)sec + 0x10) : 0;
        NSString *k = [NSString stringWithFormat:@"%d|%p|%p", c, top, sec];
        if (![k isEqualToString:lastKey]) {
            lastKey = k;
            plog(@"### V14 stack=%d top=%p(id=%d) second=%p(id=%d)", c, top, topId, sec, secId);
            if (PlogValidPtr(top)) plog_flip14_dump_shell(top, "top");
            if (PlogValidPtr(sec)) plog_flip14_dump_shell(sec, "second");
        }
    }

    // 3) 游戏日志新增行
    plog_flip14_gamelog();
}
#endif

#ifdef PLOG_FLIP15
#pragma mark - ===== Flip15 枚举 UIWindowManager 所有已打开视图（只读） =====

// IL2CPP Dictionary<int, UIViewShell> 布局（由 TryGetValue 0x4B0D6D4 反汇编确认）：
//   +0x10 buckets  int[]        +0x18 entries   Entry[]
//   +0x20 keySlots int[]        +0x28 valueSlots T[]      +0x30 count
// 数组：+0x18 = length，+0x20 = 元素起始。
static void plog_flip15_dump_shell_fast(void *shell, NSMutableString *out) {
    if (!PlogValidPtr(shell)) return;
    int vid = PlogSafeInt32((const uint8_t *)shell + 0x10);
    uint8_t show = 0;
    PlogSafeRead((const uint8_t *)shell + 0xA0, &show, 1);
    void *vo = NULL;
    if (!PlogSafeRead((const uint8_t *)shell + 0x20, &vo, 8)) vo = NULL;
    NSString *vname = nil;
    if (PlogValidPtr(vo)) {
        void *s = NULL;
        if (PlogSafeRead((const uint8_t *)vo + 0x18, &s, 8)) vname = PlogSafeIl2CppStr(s);
    }
    [out appendFormat:@"%d:%s%@%s ", vid, show ? "" : "!", vname ?: @"?", show ? "" : "(hidden)"];
}

static void plog_flip15_watch(void) {
    static NSString *lastKey = nil;
    // UIWindowManager.get_Instance() RVA 0x3399AB8；m_Views 在 +0x20
    void *(*getWM)(const void *) = (void *(*)(const void *))(PlogBase() + 0x3399AB8);
    void *wm = NULL;
    @try { wm = getWM(NULL); } @catch (NSException *e) { wm = NULL; }
    if (!PlogValidPtr(wm)) return;

    void *dict = NULL;
    if (!PlogSafeRead((const uint8_t *)wm + 0x20, &dict, 8) || !PlogValidPtr(dict)) return;
    int32_t count = PlogSafeInt32((const uint8_t *)dict + 0x30);
    if (count < 0 || count > 512) return;

    void *keys = NULL, *vals = NULL;
    if (!PlogSafeRead((const uint8_t *)dict + 0x20, &keys, 8)) keys = NULL;
    if (!PlogSafeRead((const uint8_t *)dict + 0x28, &vals, 8)) vals = NULL;
    if (!PlogValidPtr(keys) || !PlogValidPtr(vals)) return;

    int32_t klen = PlogSafeInt32((const uint8_t *)keys + 0x18);
    int32_t vlen = PlogSafeInt32((const uint8_t *)vals + 0x18);
    int32_t n = klen < vlen ? klen : vlen;
    if (n <= 0 || n > 512) return;

    NSMutableString *out = [NSMutableString string];
    int shown = 0;
    for (int i = 0; i < n; i++) {
        void *sh = NULL;
        if (!PlogSafeRead((const uint8_t *)vals + 0x20 + 8 * i, &sh, 8)) continue;
        if (!PlogValidPtr(sh)) continue;
        plog_flip15_dump_shell_fast(sh, out);
        if (++shown >= 48) { [out appendString:@"... "]; break; }
    }
    NSString *key = out.length ? out : @"(empty)";
    if ([key isEqualToString:lastKey]) return;
    lastKey = key;
    plog(@"### V15 views(%d/%d)=%@", count, n, key);
}
#endif

#ifdef PLOG_FLIP16
#pragma mark - ===== Flip16 SystemDialog(2304) 深挖 =====

static NSString *PlogSafeCStr(const void *p, size_t max) {
    // 注意：C 字符串字面量在二进制里的地址可以是奇数的，不能做对齐检查（Flip16 的 bug：
    // 原来 if ((uintptr_t)p & 1) return nil 会把一半的类名挡掉）
    if (!p) return nil;
    char buf[192];
    if (max > sizeof(buf)) max = sizeof(buf);
    if (!PlogSafeRead(p, buf, max - 1)) return nil;
    buf[max - 1] = 0;
    // 只取到第一个 NUL，再过滤掉不可打印字符
    size_t n = 0;
    while (n < max - 1 && buf[n]) n++;
    if (n == 0) return nil;
    int printable = 0;
    for (size_t i = 0; i < n; i++) {
        unsigned char c = (unsigned char)buf[i];
        if (c >= 0x20 && c < 0x7f) printable++;
        else buf[i] = '?';
    }
    if (printable * 10 < (int)n * 7) return nil;   // 不像 ASCII 字符串，别当类名
    return [NSString stringWithUTF8String:buf];
}

// 对象的 C# 类名：Il2CppObject.klass(0x0) -> Il2CppClass.name(0x10)
// Flip17：0x10 读不到时，再在 klass 头 0x60 字节里扫候选指针（不同 il2cpp 版本布局可能有差异）
static NSString *PlogClassNameOf(const void *obj) {
    if (!PlogValidPtr(obj)) return @"-";
    void *klass = NULL;
    if (!PlogSafeRead(obj, &klass, 8) || !PlogValidPtr(klass)) return @"?";
    const char *namep = NULL;
    if (PlogSafeRead((const uint8_t *)klass + 0x10, &namep, 8) && namep) {
        NSString *s = PlogSafeCStr(namep, 128);
        if (s.length) return s;
    }
    for (size_t off = 0x08; off <= 0x60; off += 8) {
        void *cand = NULL;
        if (!PlogSafeRead((const uint8_t *)klass + off, &cand, 8) || !cand) continue;
        NSString *s = PlogSafeCStr(cand, 64);
        if (s.length && s.length <= 48) return s;
    }
    return @"?";
}

// 深挖一个参数对象：打印类名，并把对象内部像是 Il2CppString 的指针都解出来（弹窗文案就在里面）
static NSString *PlogDeepObj(void *obj, int depth) {
    if (!obj) return @"null";
    if (depth > 2) return @"...";
    NSString *cls = PlogClassNameOf(obj);
    if ([cls.lowercaseString containsString:@"string"]) {
        NSString *s = PlogSafeIl2CppStr(obj);
        if (s.length > 200) s = [[s substringToIndex:200] stringByAppendingString:@"..."];
        return [NSString stringWithFormat:@"%@{%@}", cls, s ?: @"?"];
    }
    NSMutableString *out = [NSMutableString stringWithFormat:@"%@<%p>", cls, obj];
    // 扫 0x10..0x80 的指针槽，找 Il2CppString
    for (size_t off = 0x10; off <= 0x80; off += 8) {
        void *slot = NULL;
        if (!PlogSafeRead((const uint8_t *)obj + off, &slot, 8) || !slot) continue;
        if (!PlogValidPtr(slot)) continue;
        NSString *s = PlogSafeIl2CppStr(slot);
        if (s.length) {
            NSString *t = s.length > 160 ? [[s substringToIndex:160] stringByAppendingString:@"..."] : s;
            [out appendFormat:@" (+0x%lx)=String{%@}", (unsigned long)off, t];
            continue;
        }
        // 也可能是指向另一个对象，浅看一眼类名
        NSString *c2 = PlogClassNameOf(slot);
        if (c2.length && ![c2 isEqualToString:@"?"] && ![c2 isEqualToString:@"-"] &&
            ![c2.lowercaseString containsString:@"string"]) {
            [out appendFormat:@" (+0x%lx)=%@<%p>", (unsigned long)off, c2, slot];
        }
    }
    return out;
}

// 把一个 object[] 的每个元素按类型尽力转成字符串（只读，全部有 mach_vm 兜底）
static NSString *PlogArgsToStr(void *args) {
    if (!PlogValidPtr(args)) return @"-";
    int32_t len = PlogSafeInt32((const uint8_t *)args + 0x18);
    if (len <= 0 || len > 16) return [NSString stringWithFormat:@"len=%d", len];
    NSMutableString *out = [NSMutableString string];
    for (int i = 0; i < len; i++) {
        void *e = NULL;
        if (!PlogSafeRead((const uint8_t *)args + 0x20 + 8 * i, &e, 8)) break;
        [out appendFormat:@"[%d]=%@ ", i, PlogDeepObj(e, 0)];
    }
    return out;
}

#ifdef PLOG_FLIP17
static void plog_flip17_on_shown(void);
#endif
#ifdef PLOG_FLIP18
static void plog_flip18_scan_expired(void);
#endif
#ifdef PLOG_FLIP19
static void plog_flip19_dump_lua(void);
#endif
#ifdef PLOG_FLIP21
static void plog_flip21_apply_fix(void);
#endif
#ifdef PLOG_FLIP22
static void plog_flip22_dump_and_mute(void);
#endif

static void plog_flip16_watch(void) {
    plog_once(@"v16build", @"### V16 build v2 (pointer-fix)");
    static NSString *lastKey = nil;
    void *(*getWM)(const void *) = (void *(*)(const void *))(PlogBase() + 0x3399AB8);
    void *wm = NULL;
    @try { wm = getWM(NULL); } @catch (NSException *e) { wm = NULL; }
    if (!PlogValidPtr(wm)) return;

    void *dict = NULL;
    if (!PlogSafeRead((const uint8_t *)wm + 0x20, &dict, 8) || !PlogValidPtr(dict)) return;
    void *keys = NULL, *vals = NULL;
    if (!PlogSafeRead((const uint8_t *)dict + 0x20, &keys, 8)) keys = NULL;
    if (!PlogSafeRead((const uint8_t *)dict + 0x28, &vals, 8)) vals = NULL;
    if (!PlogValidPtr(keys) || !PlogValidPtr(vals)) return;
    int32_t klen = PlogSafeInt32((const uint8_t *)keys + 0x18);
    int32_t vlen = PlogSafeInt32((const uint8_t *)vals + 0x18);
    int32_t n = klen < vlen ? klen : vlen;
    if (n <= 0 || n > 512) return;

    NSMutableString *key = [NSMutableString string];
    for (int i = 0; i < n; i++) {
        void *sh = NULL;
        if (!PlogSafeRead((const uint8_t *)vals + 0x20 + 8 * i, &sh, 8) || !PlogValidPtr(sh)) continue;
        // id 必须从 shell 自己读（keySlots 与 valueSlots 在这个构建里不对齐，不能按 keySlots 找）
        int32_t vid = PlogSafeInt32((const uint8_t *)sh + 0x10);
        if (vid != 2304) continue;   // SystemDialog
        uint8_t show = 0;
        PlogSafeRead((const uint8_t *)sh + 0xA0, &show, 1);
        void *view = NULL;
        PlogSafeRead((const uint8_t *)sh + 0x60, &view, 8);
        void *args = NULL;
        PlogSafeRead((const uint8_t *)sh + 0x28, &args, 8);
        void *vo = NULL;
        PlogSafeRead((const uint8_t *)sh + 0x20, &vo, 8);
        NSString *vname = nil;
        if (PlogValidPtr(vo)) {
            void *sp = NULL;
            if (PlogSafeRead((const uint8_t *)vo + 0x18, &sp, 8)) vname = PlogSafeIl2CppStr(sp);
        }
        NSString *vcls = PlogClassNameOf(view);
        NSString *luaPath = nil;
        void *lb = NULL;
        if (PlogValidPtr(view) && PlogSafeRead((const uint8_t *)view + 0x48, &lb, 8) && PlogValidPtr(lb)) {
            void *sp = NULL;
            if (PlogSafeRead((const uint8_t *)lb + 0x18, &sp, 8)) luaPath = PlogSafeIl2CppStr(sp);
        }
        NSString *argstr = PlogArgsToStr(args);
        [key appendFormat:@"%d:%@:%@|%@|%@", vid, show ? @"show" : @"hidden", vcls, luaPath ?: @"-", argstr];
        if ([key isEqualToString:lastKey]) continue;
        lastKey = key;
        plog(@"### V16 dialog id=%d %s shell=%p vo=%p view=%p(%@) lua=%@ args=%@",
             vid, show ? "SHOWN" : "hidden", sh, vo, view, vcls, luaPath ?: @"-", argstr);
#ifdef PLOG_FLIP17
        if (show) { @try { plog_flip17_on_shown(); } @catch (NSException *e) {} }
#endif
#ifdef PLOG_FLIP18
        if (show) { @try { plog_flip18_scan_expired(); } @catch (NSException *e) {} }
#endif
#ifdef PLOG_FLIP19
        if (show) { @try { plog_flip19_dump_lua(); } @catch (NSException *e) {} }
#endif
    }
    if (key.length == 0 && lastKey.length) { lastKey = @""; plog(@"### V16 dialog gone"); }
}
#endif

#ifdef PLOG_FLIP17
#pragma mark - ===== Flip17 弹窗出现时 dump 游戏日志尾部（不看过滤词，全文尾巴） =====

static void plog_flip17_gamelog_tail(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/logs"];
    NSArray *files = [fm contentsOfDirectoryAtPath:dir error:nil];
    NSString *best = nil;
    NSDate *bestDate = nil;
    for (NSString *n in files) {
        NSString *p = [dir stringByAppendingPathComponent:n];
        NSDictionary *attr = [fm attributesOfItemAtPath:p error:nil];
        NSDate *d = attr[NSFileModificationDate];
        if (!d) continue;
        if (!bestDate || [d compare:bestDate] == NSOrderedDescending) { bestDate = d; best = p; }
    }
    if (!best) { plog(@"### LOGTAIL (no log file in %@)", dir); return; }
    NSDictionary *attr = [fm attributesOfItemAtPath:best error:nil];
    unsigned long long size = [attr[NSFileSize] unsignedLongLongValue];
    unsigned long long from = size > 20000 ? size - 20000 : 0;
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:best];
    if (!fh) return;
    NSData *data = nil;
    @try {
        [fh seekToFileOffset:from];
        data = [fh readDataToEndOfFile];
    } @catch (NSException *e) { data = nil; }
    @try { [fh closeFile]; } @catch (NSException *e) {}
    NSString *txt = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!txt) txt = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
    plog(@"### LOGTAIL %@ (size=%llu, from=%llu, %lu bytes)", best.lastPathComponent, size, from,
         (unsigned long)(data ? data.length : 0));
    NSArray *lines = [txt componentsSeparatedByString:@"\n"];
    NSInteger total = (NSInteger)lines.count;
    NSInteger start = total > 60 ? total - 60 : 0;
    for (NSInteger i = start; i < total; i++) {
        NSString *l = [lines[(NSUInteger)i] stringByTrimmingCharactersInSet:
                       [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (l.length < 2) continue;
        plog(@"### LOGTAIL | %@", l.length > 300 ? [l substringToIndex:300] : l);
    }
}

// 弹窗变成 SHOWN 时调用：一次性把游戏日志尾部贴出来（弹窗文案/错误码通常也在这里）
static void plog_flip17_on_shown(void) {
    static BOOL dumped = NO;
    if (dumped) return;
    dumped = YES;
    @try { plog_flip17_gamelog_tail(); } @catch (NSException *e) { plog(@"### LOGTAIL exp %@", [e reason]); }
}
#endif

#ifdef PLOG_FLIP18
#pragma mark - ===== Flip18 弹窗文案内存扫描（只读） =====

// iOS SDK 的 mach/mach_vm.h 会 #error，所以这里手动声明区域枚举 API。
// 只关心首字段 protection（int，偏移 0），所以用一个足够大的 int 数组接住结构体即可，
// 不用复刻 vm_region_submap_info_data_64_t 的完整布局。
extern kern_return_t mach_vm_region_recurse(vm_map_t target_task,
                                            mach_vm_address_t *address,
                                            mach_vm_size_t *size,
                                            natural_t *nesting_depth,
                                            void *info,
                                            mach_msg_type_number_t *infoCnt);

// 扫整个进程的可读内存，找指定的 UTF-8 字节串；找到就把地址 + 前后文打出来。
static void plog_flip18_scan(const char *needle, size_t nlen, const char *label) {
    mach_vm_address_t addr = 0;
    mach_vm_size_t scanned = 0;
    int found = 0;
    unsigned char *buf = (unsigned char *)malloc(1 << 20);
    if (!buf) return;
    mach_vm_address_t limit = (mach_vm_address_t)2 << 30;   // 最多扫 2GB
    while (true) {
        mach_vm_size_t size = 0;
        natural_t depth = 0;
        int info[256];
        memset(info, 0, sizeof(info));
        mach_msg_type_number_t count = 256;
        kern_return_t kr = mach_vm_region_recurse(mach_task_self(), &addr, &size, &depth,
                                                  info, &count);
        if (kr != KERN_SUCCESS) break;
        int prot = info[0];
        if ((prot & 1 /*VM_PROT_READ*/) && size > 0 && size <= (mach_vm_size_t)512 * 1024 * 1024) {
            mach_vm_address_t p = addr;
            mach_vm_address_t end = addr + size;
            while (p < end && found < 24) {
                mach_vm_size_t chunk = (mach_vm_size_t)1 << 20;
                if (end - p < chunk) chunk = end - p;
                mach_vm_size_t out = 0;
                mach_vm_address_t dst = (mach_vm_address_t)(uintptr_t)buf;
                if (mach_vm_read_overwrite(mach_task_self(), p, chunk, dst, &out) == KERN_SUCCESS && out > nlen) {
                    for (mach_vm_size_t i = 0; i + nlen <= out; i++) {
                        if (buf[i] == (unsigned char)needle[0] &&
                            memcmp(buf + i, needle, nlen) == 0) {
                            mach_vm_address_t hit = p + i;
                            plog(@"### MEM %s hit@0x%llx (region 0x%llx+0x%llx)",
                                 label, (unsigned long long)hit,
                                 (unsigned long long)addr, (unsigned long long)size);
                            mach_vm_address_t lo = hit > 0x120 ? hit - 0x120 : hit;
                            unsigned char ctx[0x280];
                            mach_vm_size_t csz = sizeof(ctx), cout = 0;
                            if (mach_vm_read_overwrite(mach_task_self(), lo, csz,
                                                       (mach_vm_address_t)(uintptr_t)ctx, &cout) == KERN_SUCCESS) {
                                NSMutableData *d = [NSMutableData dataWithBytes:ctx length:(NSUInteger)cout];
                                NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
                                if (!s) s = [[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding];
                                if (!s) s = @"(unprintable)";
                                s = [s stringByReplacingOccurrencesOfString:@"\n" withString:@"\\n"];
                                s = [s stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
                                plog(@"### MEM %s ctx: %@", label,
                                     s.length > 900 ? [s substringToIndex:900] : s);
                            }
                            found++;
                        }
                    }
                }
                p += chunk;
                scanned += chunk;
                if (scanned > limit) break;
            }
            scanned += 0;   // 区域大小的计数在 chunk 循环里累加
        }
        if (found >= 24 || scanned > limit) break;
        addr += size;
        if (addr == 0) break;
    }
    free(buf);
    plog(@"### MEM %s done found=%d scanned=%lluMB", label, found,
         (unsigned long long)(scanned >> 20));
}

static void plog_flip18_scan_expired(void) {
    static BOOL done = NO;
    if (done) return;
    done = YES;
    static const char kExpired[] = "\xE7\x99\xBB\xE5\xBD\x95\xE8\xBF\x87\xE6\x9C\x9F";   // 登录过期
    static const char kTimeout[] = "\xE7\x99\xBB\xE5\xBD\x95\xE8\xB6\x85\xE6\x97\xB6";   // 登录超时
    static const char kRelogin[] = "\xE9\x87\x8D\xE6\x96\xB0\xE7\x99\xBB\xE5\xBD\x95";   // 重新登录
    plog(@"### MEM scan start (bg)");
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        @try { plog_flip18_scan(kExpired, sizeof(kExpired) - 1, "guoqi"); } @catch (NSException *e) {
            plog(@"### MEM guoqi exp %@", [e reason]);
        }
        @try { plog_flip18_scan(kTimeout, sizeof(kTimeout) - 1, "chaoshi"); } @catch (NSException *e) {
            plog(@"### MEM chaoshi exp %@", [e reason]);
        }
        @try { plog_flip18_scan(kRelogin, sizeof(kRelogin) - 1, "chongdeng"); } @catch (NSException *e) {
            plog(@"### MEM chongdeng exp %@", [e reason]);
        }
        plog(@"### MEM scan finished");
    });
}
#endif

#ifdef PLOG_FLIP19
#pragma mark - ===== Flip19 导出解密后的 Lua 脚本，搜「过期/重新登录」 =====

// 借 System.String 的 Il2CppClass*：从已经存在的 Il2CppString（PlatformLogin 的字段）读 +0x0。
// LoadLuaFileSync 只用 length/chars，klass 只是给 GC 认得，所以借一个真实的 String klass 最稳。
static void *PlogStringKlass(void) {
    // 从 PlatformLogin.Instance 的 m_LastErrorMsg(0x90) 或 m_Puid(0xA0) 拿一个 string 的 klass
    void *pl = PLInstance();
    if (PlogValidPtr(pl)) {
        for (size_t off = 0x90; off <= 0xA8; off += 8) {
            void *sp = NULL;
            if (!PlogSafeRead((const uint8_t *)pl + off, &sp, 8) || !PlogValidPtr(sp)) continue;
            void *klass = NULL;
            if (!PlogSafeRead(sp, &klass, 8) || !PlogValidPtr(klass)) continue;
            // 确认这个 klass 的 name 是 String
            const char *namep = NULL;
            if (PlogSafeRead((const uint8_t *)klass + 0x10, &namep, 8) && namep) {
                NSString *n = PlogSafeCStr(namep, 32);
                if ([n isEqualToString:@"String"]) return klass;
            }
        }
    }
    return NULL;
}

// 调 LuaLoader.LoadLuaFileSync(string path) -> byte[]（RVA 0x4289934）
// IL2CPP: string = [klass(0x0)][monitor(0x8)][len(0x10)][utf16 chars(0x14)]
//          byte[]  = [klass(0x0)][monitor(0x8)][bounds(0x10)][len(0x18)][data(0x20)]
// 处理 [from, to) 这一段路径；处理完再 dispatch 下一段，避免把主线程卡死几秒。
// 说明：
//  - 调的是静态方法 LoadLuaFileSync(string path)，ABI 是 x0=path（x1 未使用）。
//  - path 会被 LoadLuaFile 当成缓存字典的 key 存起来，所以这里故意不 free 那个
//    手工构造的 Il2CppString，宁可泄露几百字节也不能留悬垂指针。
static void plog_flip19_dump_range(int from, int to, void *strKlass, int *pHits, int *pDumped) {
    unsigned char *(*loadSync)(void *, const void *) =
        (unsigned char *(*)(void *, const void *))(PlogBase() + 0x4289934);
    NSString *outDir = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/luadump"];
    [[NSFileManager defaultManager] createDirectoryAtPath:outDir
                             withIntermediateDirectories:YES attributes:nil error:nil];

    for (int i = from; i < to && i < kLuaPathCount; i++) {
        const char *cpath = kLuaPaths[i];
        if (!cpath) continue;
        NSString *path = [NSString stringWithUTF8String:cpath];
        if (!path.length) continue;

        NSUInteger blen = path.length;
        size_t need = 0x14 + blen * 2 + 2;
        unsigned char *mem = (unsigned char *)calloc(1, need);
        if (!mem) continue;
        *(void **)(mem) = strKlass;
        *(int32_t *)(mem + 0x10) = (int32_t)blen;
        [path getCharacters:(unichar *)(mem + 0x14) range:NSMakeRange(0, blen)];

        unsigned char *arr = NULL;
        @try {
            arr = loadSync(mem, NULL);
        } @catch (NSException *e) { arr = NULL; }
        if (!arr || !PlogValidPtr(arr)) continue;

        int32_t len = PlogSafeInt32((const uint8_t *)arr + 0x18);
        if (len < 8 || len > 8 * 1024 * 1024) continue;
        unsigned char *buf = (unsigned char *)malloc((size_t)len + 1);
        if (!buf) continue;
        if (!PlogSafeRead((const uint8_t *)arr + 0x20, buf, (size_t)len)) { free(buf); continue; }
        buf[len] = 0;

        BOOL interesting = NO;
        static const char kLoginExpired[] = "\xE7\x99\xBB\xE5\xBD\x95\xE8\xBF\x87\xE6\x9C\x9F";  // 登录过期
        static const char kPleaseRelogin[] = "\xE8\xAF\xB7\xE9\x87\x8D\xE6\x96\xB0\xE7\x99\xBB\xE5\xBD\x95";  // 请重新登录
        BOOL strong = memmem(buf, (size_t)len, kLoginExpired, sizeof(kLoginExpired) - 1) != NULL;
        if (memmem(buf, (size_t)len, kPleaseRelogin, sizeof(kPleaseRelogin) - 1)) strong = YES;
        if (strong) interesting = YES;
        if (memmem(buf, (size_t)len, "\xE8\xBF\x87\xE6\x9C\x9F", 6)) interesting = YES;           // 过期
        if (!interesting && memmem(buf, (size_t)len, "\xE9\x87\x8D\xE6\x96\xB0\xE7\x99\xBB\xE5\xBD\x95", 12)) interesting = YES;  // 重新登录
        if (!interesting && memmem(buf, (size_t)len, "\xE8\xB6\x85\xE6\x97\xB6", 6)) interesting = YES;  // 超时
        if (interesting) {
            NSString *safe = [path stringByReplacingOccurrencesOfString:@"/" withString:@"__"];
            NSString *dst = [outDir stringByAppendingPathComponent:safe];
            NSData *d = [NSData dataWithBytes:buf length:(NSUInteger)len];
            if ([d writeToFile:dst atomically:YES]) {
                (*pHits)++;
                plog(@"### LUA HIT%@ %@ len=%d -> %@", strong ? @"(STRONG)" : @"", path, len, dst.lastPathComponent);
                const unsigned char *p = buf;
                const size_t L = (size_t)len;
                const char *n1 = "\xE8\xBF\x87\xE6\x9C\x9F";
                const char *n2 = "\xE8\xB6\x85\xE6\x97\xB6";
                const char *n3 = "\xE9\x87\x8D\xE6\x96\xB0\xE7\x99\xBB\xE5\xBD\x95";
                size_t pos = 0;
                while (pos < L) {
                    unsigned char *q = (unsigned char *)memmem(p + pos, L - pos, n1, 6);
                    if (!q) q = (unsigned char *)memmem(p + pos, L - pos, n2, 6);
                    if (!q) q = (unsigned char *)memmem(p + pos, L - pos, n3, 12);
                    if (!q) break;
                    size_t o = (size_t)(q - p);
                    size_t lo = o > 120 ? o - 120 : 0;
                    size_t hi = o + 200 < L ? o + 200 : L;
                    NSData *dd = [NSData dataWithBytes:p + lo length:hi - lo];
                    NSString *s = [[NSString alloc] initWithData:dd encoding:NSUTF8StringEncoding];
                    if (!s) s = [[NSString alloc] initWithData:dd encoding:NSISOLatin1StringEncoding];
                    s = [s stringByReplacingOccurrencesOfString:@"\n" withString:@" | "];
                    plog(@"### LUA CTX %@ @%zu: %@", path, o, s.length > 500 ? [s substringToIndex:500] : s);
                    pos = o + 1;
                    if (++(*pDumped) > 200) break;
                }
                // 强命中（含「登录过期」/「请重新登录」）：整份脚本按 base64 分块打进日志，
                // 避免 UTF-8 解码失败退化成 latin1 造成的乱码，线下 base64 解码即可无损还原。
                if (strong && len <= 400000) {
                    size_t off = 0;
                    const size_t kChunk = 1800;
                    while (off < L) {
                        size_t n = L - off < kChunk ? L - off : kChunk;
                        NSData *dd = [NSData dataWithBytes:p + off length:n];
                        NSString *b64 = [dd base64EncodedStringWithOptions:0];
                        plog(@"### LUAB64 %@ +%zu: %@", path, off, b64);
                        off += n;
                    }
                    plog(@"### LUAB64 %@ END len=%zu", path, L);
                }
            }
        }
        free(buf);
    }
}

static void plog_flip19_dump_lua(void) {
    static BOOL done = NO;
    if (done) return;
    done = YES;
    plog(@"### LUA v3 (all-paths) dump start");

    dispatch_async(dispatch_get_main_queue(), ^{
        void *strKlass = PlogStringKlass();
        if (!strKlass) { plog(@"### LUA abort: no String klass"); return; }
        plog(@"### LUA strKlass=%p paths=%d", strKlass, kLuaPathCount);
        __block int hits = 0, dumped = 0, from = 0;
        const int kBatch = 12;
        // 自递归 block：每批 12 个路径，跑完就 dispatch 回主线程跑下一批
        __block void (^step)(void);
        step = ^{
            int to = from + kBatch;
            if (to > kLuaPathCount) to = kLuaPathCount;
            @try { plog_flip19_dump_range(from, to, strKlass, &hits, &dumped); }
            @catch (NSException *e) { plog(@"### LUA exp %@", [e reason]); }
            from = to;
            if (from < kLuaPathCount) {
                dispatch_async(dispatch_get_main_queue(), step);
            } else {
                plog(@"### LUA dump done, paths=%d hits=%d", kLuaPathCount, hits);
                step = nil;   // 断开自引用，免得 block 永远留着
            }
        };
        dispatch_async(dispatch_get_main_queue(), step);
    });
}
#endif

#ifdef PLOG_FLIP22
#pragma mark - ===== Flip22 纯数据修复：摘掉 OnMidasServerError(449) 的 Lua 监听 =====
//
// Flip21 改 __TEXT 里的代码指令 → iOS 代码页签名保护 → SIGBUS，游戏进不去。
// 这次只改堆上的数据（可写，不涉及代码签名）：
//   UIEventSystem : GameModule<UIEventSystem>   类槽 0x7DEB9D0
//     +0x18  m_listeners : Dictionary<UIEventType, List<UIEventDelegate>>
//   Dictionary : +0x20 keySlots, +0x28 valueSlots, +0x18 数组长度
//   List<T>    : +0x10 _items, +0x18 _size, +0x1C _version, +0x20 _syncRoot
// 把 key==449 那个 List 的 _size 置 0 —— 等价于 Clear()，它就不再分发 OnMidasServerError。
// 449 = UIEventType.OnMidasServerError（"登录过期，请重新登录" 的 Lua 入口）。
// 先只打印布局，确认 _size 偏移正确后再置 0（见下方 PHASE22 开关）。

static void *plog_flip22_eventsystem(void) {
    static const uintptr_t SLOT_UIEVENTSYSTEM = 0x7DEB9D0;
    void **slot = (void **)(PlogBase() + SLOT_UIEVENTSYSTEM);
    void *klass = *slot;
    if (!PlogValidPtr(klass)) return NULL;
    void *(*fn)(void *, const void *) =
        (void *(*)(void *, const void *))(PlogBase() + RVA_GAMEMODULE_INSTANCE);
    void *inst = NULL;
    @try { inst = fn(klass, NULL); } @catch (NSException *e) { inst = NULL; }
    return PlogValidPtr(inst) ? inst : NULL;
}

static void plog_flip22_dump_and_mute(void) {
    static BOOL done = NO;          // 成功清掉 449 之后才置位
    static int tries = 0;
    if (done) return;
    void *es = plog_flip22_eventsystem();
    if (!PlogValidPtr(es)) return;
    tries++;
    void *dict = NULL;
    if (!PlogSafeRead((const uint8_t *)es + 0x18, &dict, 8) || !PlogValidPtr(dict)) {
        if (tries == 1) plog(@"### FIX22 eventsystem=%p dict=%p (nil)", es, dict);
        return;
    }
    void *keys = NULL, *vals = NULL;
    PlogSafeRead((const uint8_t *)dict + 0x20, &keys, 8);
    PlogSafeRead((const uint8_t *)dict + 0x28, &vals, 8);
    if (!PlogValidPtr(keys) || !PlogValidPtr(vals)) {
        if (tries == 1) plog(@"### FIX22 dict=%p keys=%p vals=%p (nil)", dict, keys, vals);
        return;
    }
    int32_t klen = PlogSafeInt32((const uint8_t *)keys + 0x18);
    int32_t vlen = PlogSafeInt32((const uint8_t *)vals + 0x18);
    int32_t n = klen < vlen ? klen : vlen;
    if (tries == 1) {
        plog(@"### FIX22 es=%p dict=%p keys=%p(%d) vals=%p(%d)",
             es, dict, keys, klen, vals, vlen);
    }
    if (n <= 0 || n > 2048) return;

    // 精确做法：调用 Dictionary<UIEventType, List<UIEventDelegate>>.TryGetValue
    //   RVA 0x4B332EC；ABI: x0=dict, x1=key(枚举按值), x2=out List**, x3=MethodInfo*
    //   MethodInfo 必须是配对的泛型实例 —— 直接借用 UIEventSystem.RegisterEvent 用的那个槽：
    //   0x323F528 处 `adrp x8,#0x7d78000; ldr x3,[x8,#0x658]` → 槽 RVA 0x7D78658
    // 这样不用猜 keySlots/valueSlots 的排布（这个构建里 keySlots 和 valueSlots 可能不对齐）。
    typedef BOOL (*FnTryGet)(void *, int32_t, void **, const void *);
    FnTryGet tryGet = (FnTryGet)(PlogBase() + 0x4B332EC);
    void *mi = NULL;
    if (!PlogSafeRead((const uint8_t *)(PlogBase() + 0x7D78658), &mi, 8) || !PlogValidPtr(mi)) {
        if (tries == 1) plog(@"### FIX22 TryGetValue MethodInfo slot nil");
        return;
    }
    int found = 0;
    for (int k = 0; k < 2; k++) {
        int32_t want = k == 0 ? 449 : 713;
        void *lst = NULL;
        BOOL ok = NO;
        @try { ok = tryGet(dict, want, &lst, mi); } @catch (NSException *e) { ok = NO; }
        if (!ok || !PlogValidPtr(lst)) continue;
        found++;
        int32_t size = PlogSafeInt32((const uint8_t *)lst + 0x18);
        void *items = NULL;
        int32_t ilen = -1;
        if (PlogSafeRead((const uint8_t *)lst + 0x10, &items, 8) && PlogValidPtr(items)) {
            ilen = PlogSafeInt32((const uint8_t *)items + 0x18);
        }
        plog(@"### FIX22 tryGet key=%d -> list=%p items=%p(ilen=%d) size=%d",
             want, lst, items, ilen, size);
        // 只清 449(OnMidasServerError)：这一条对业务只有「弹过期框 + 回登录」的副作用。
        // 713(MidasPayFinish) 不碰，免得影响充值相关逻辑（Lua 侧本来也没注册它）。
        if (want == 449 && size > 0 && size <= 100000) {
            // 直接写堆内存（GC 堆本来就是可写的 RW，不需要 vm_protect）。
            // 只把 _size 置 0，_items 数组原样不动 —— 等价于 List.Clear()。
            *(int32_t *)((uint8_t *)lst + 0x18) = 0;
            plog(@"### FIX22 key=449 MUTED size %d -> 0 (list=%p)", size, lst);
            done = YES;
        }
    }
#ifndef PLOG_QUIET
    if (!found && tries == 1) {
        NSMutableString *ks = [NSMutableString string];
        for (int i = 0; i < n && i < 400; i++) {
            int32_t key = 0;
            if (!PlogSafeRead((const uint8_t *)keys + 0x20 + 4 * i, &key, 4)) continue;
            if (key == 0) continue;
            [ks appendFormat:@"%d ", key];
        }
        plog(@"### FIX22 449 not found; keys: %@",
             ks.length > 900 ? [ks substringToIndex:900] : ks);
    }
#endif
}
#endif

#ifdef PLOG_FLIP21
#pragma mark - ===== Flip21 精准修复：掐掉 MIDAS 的「登录过期」误报 =====
//
// 证据链（全部来自 Flip20 日志 + dump/反汇编）：
//   Lua/Helper/UIErrorCodeHelper.lua : MidasPayErrorCode.LoginExpired == 10  ->  "登录过期，请重新登录"
//   Lua/Tab/UIStringTab.lua          : OnMidasServerError                  ->  "登录过期，请重新登录"
//   Lua/UI/Global.lua                : OnMidasServerError 的处理 = TabHelper.GetUIString + SystemWarning + BackToLogin
//   AccountModule.OnMidasServerAPIError(int ret, string msg) [0x252F764]
//        -> PlatformLogin.OnMidasErrorNeedRelogin() [0x2C197D4]
//        -> UIEventSystem.PushEvent<MIDAS_PAY_ERROR,string>(449, ret, msg)
//   PlatformLogin.OnMidasLoginExpired() [0x2C19690]
//        -> OnMidasErrorNeedRelogin() -> PushEvent(449, 10, ...)
//
// 结论：弹窗不是登录失败、不是掉线，是 MIDAS 支付 SDK 报了个 LoginExpired(10)，
//       业务层照标准流程「警告 + 回登录」。而我们只是拿 iOS 客户端登安卓角色，
//       游戏会话本身是好的（isLogin=1、LM6 lastLoginErr=0，直到用户点掉弹窗）。
//
// 修法：把 AccountModule.OnMidasServerAPIError（S2C 回调）改成空函数 —— 它就是弹窗那次
//       PushEvent(449) 的源头；同时把 OnMidasErrorNeedRelogin 也改成空函数，
//       顺手掐掉另一条会在 OnMidasLoginExpired 里推 MidasPayFinish(713) 的路径。
//       只掐掉这两个误报入口，不影响其它任何逻辑。
//
// 原理：IL2CPP 的方法体在 __TEXT 里，改前 4 条指令为 `ret`（0xD65F03C0）。
//       ARM64 指令缓存需要 __builtin___clear_cache。
//       iOS SDK 的 <mach/mach_vm.h> 会 #error，这里手写声明（和之前 mach_vm_read_overwrite 一样）。

extern kern_return_t vm_protect(vm_map_t target_task, vm_address_t address, vm_size_t size,
                                boolean_t set_maximum, vm_prot_t new_protection);

static BOOL plog_patch_ret(uintptr_t rva, const uint8_t expect[8], const char *what) {
    const uint8_t *probe = (const uint8_t *)(PlogBase() + rva);
    if (expect && memcmp(probe, expect, 8) != 0) {
        plog(@"### FIX21 %s prologue mismatch: %02X %02X %02X %02X %02X %02X %02X %02X",
             what, probe[0], probe[1], probe[2], probe[3], probe[4], probe[5], probe[6], probe[7]);
        return NO;
    }
    uintptr_t addr = PlogBase() + rva;
    uintptr_t page = addr & ~(uintptr_t)0x3FFF;
    vm_size_t psz = (vm_size_t)((addr - page) + 16);
    vm_address_t base = (vm_address_t)page;
    kern_return_t kr = vm_protect(mach_task_self(), base, psz, FALSE,
                                  VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (kr != KERN_SUCCESS) {
        plog(@"### FIX21 %s vm_protect failed kr=%d", what, (int)kr);
        return NO;
    }
    uint32_t *ins = (uint32_t *)addr;
    plog(@"### FIX21 %s before: %08X %08X %08X %08X", what, ins[0], ins[1], ins[2], ins[3]);
    ins[0] = 0xD65F03C0u;   // ret
    ins[1] = 0xD65F03C0u;
    ins[2] = 0xD65F03C0u;
    ins[3] = 0xD65F03C0u;
    // Apple arm64 的指令缓存与数据缓存是硬件一致的，不需要显式 flush。
    // （__builtin___clear_cache 会生成对 ___clear_cache 的调用，iOS 没有这个符号，链接会失败）
    __asm__ volatile("dmb ish" ::: "memory");
    vm_protect(mach_task_self(), base, psz, FALSE, VM_PROT_READ | VM_PROT_EXECUTE);
    plog(@"### FIX21 %s patched to ret @0x%lx", what, (unsigned long)addr);
    return YES;
}

static void plog_flip21_apply_fix(void) {
    static BOOL done = NO;
    if (done) return;
    done = YES;
    // 3.3.0.974785 的序言字节，和 dump.cs 的 RVA 一一对应
    static const uint8_t kExpectS2C[8]     = {0xFF,0x03,0x01,0xD1,0xF6,0x57,0x01,0xA9}; // 0x252F764
    static const uint8_t kExpectRelogin[8] = {0xFF,0x03,0x01,0xD1,0xF6,0x57,0x01,0xA9}; // 0x2C197D4
    static const uint8_t kExpectExpired[8] = {0xF4,0x4F,0xBE,0xA9,0xFD,0x7B,0x01,0xA9}; // 0x2C19690
    plog(@"### FIX21 patching MIDAS login-expired callbacks");
    @try {
        plog_patch_ret(0x252F764, kExpectS2C,     "AccountModule.OnMidasServerAPIError");
        plog_patch_ret(0x2C197D4, kExpectRelogin, "PlatformLogin.OnMidasErrorNeedRelogin");
        plog_patch_ret(0x2C19690, kExpectExpired, "PlatformLogin.OnMidasLoginExpired");
    } @catch (NSException *e) { plog(@"### FIX21 exp %@", [e reason]); }
    plog(@"### FIX21 done");
}
#endif

#pragma mark - ===== 快照 =====

static NSString *plog_mask(NSString *s);   // 定义在后面（网络抓包段），这里先声明

static void plog_snapshot(void) {
    void *inst = PLInstance();
    if (!PlogValidPtr(inst)) {
        plog_once(@"inst-nil", @"PlatformLogin.Instance = nil（还没初始化）");
        return;
    }
    plog_once(@"inst-ok", @"PlatformLogin.Instance = %p", inst);

    int ptype = PLReadInt(inst, PL_OFF_PLATFORM_TYPE);
    int ostype = PLReadInt(inst, PL_OFF_OS_TYPE);
    int regch = PLReadInt(inst, PL_OFF_REG_CHANNEL);
    int logch = PLReadInt(inst, PL_OFF_LOGIN_CHANNEL);
    int env = PLReadInt(inst, PL_OFF_RUN_ENV);
    BOOL isLogin = PLReadBool(inst, PL_OFF_IS_LOGIN);
    NSString *puid = PLReadStr(inst, PL_OFF_PUID);
    NSString *json = PLReadStr(inst, PL_OFF_SERVERLIST_JSON);

    // ServerConfig: PlatformServerAddr / LoginServerAddr
    void *cfg = PLReadPtr(inst, PL_OFF_CONFIG);
    NSString *platAddr = nil, *loginAddr = nil, *cfgName = nil;
    if (cfg) {
        cfgName = PLReadStr(cfg, SC_OFF_NAME);
        platAddr = PLReadStr(cfg, SC_OFF_GENERALADDR);
        loginAddr = PLReadStr(cfg, SC_OFF_LOGIN_SERVER_ADDR);
    }

    // 原始字段 hexdump（前 0xB8 字节），方便只读核对
    NSMutableString *hex = [NSMutableString string];
    for (int i = 0; i < 0x58; i += 4) {
        [hex appendFormat:@"%08X ", *(uint32_t *)((uint8_t *)inst + i)];
    }

    plog(@"snapshot: platformType=%d(%s) osType=%d(%s) regChannel=%d loginChannel=%d "
          @"isLogin=%d runEnv=%d puid=%@",
         ptype, PLEnumName(ptype), ostype, PLOsName(ostype), regch, logch,
         isLogin ? 1 : 0, env, puid ?: @"-");
    // 失败原因：被服务端拒绝时会写这两个字段
    int lastErr = PLReadInt(inst, PL_OFF_LAST_ERROR);
    NSString *lastErrMsg = PLReadStr(inst, PL_OFF_LAST_ERROR_MSG);
    if (lastErr != 0 || lastErrMsg.length) {
        plog(@"  lastError=%d(%s) msg=%@ pending=%d doneAuto=%d",
             lastErr, PLErrorName(lastErr), lastErrMsg ?: @"-",
             PLReadBool(inst, PL_OFF_LOGIN_CB_PENDING) ? 1 : 0,
             PLReadBool(inst, PL_OFF_DONE_TRY_AUTOLOGIN) ? 1 : 0);
    }
    // 登录接口的原始响应（截断），服务端拒绝时能直接看到返回体
    NSString *respText = PLReadStr(inst, PL_OFF_HTTP_RESP_TEXT);
    if (respText.length) {
        NSString *masked = plog_mask(respText);
        NSString *rk = [NSString stringWithFormat:@"resp:%lu:%@", (unsigned long)respText.length,
                        masked.length > 32 ? [masked substringToIndex:32] : masked];
        plog_once(rk, @"  httpResp(len=%lu): %@", (unsigned long)respText.length,
                  masked.length > 700 ? [[masked substringToIndex:700] stringByAppendingString:@"..."] : masked);
    }
    NSString *authRes = PLReadStr(inst, PL_OFF_AUTH_CLIENT_RESULT);
    if (authRes.length) {
        NSString *masked = plog_mask(authRes);
        NSString *ak = [NSString stringWithFormat:@"authres:%lu", (unsigned long)authRes.length];
        plog_once(ak, @"  authClientResult(len=%lu): %@", (unsigned long)authRes.length,
                  masked.length > 400 ? [[masked substringToIndex:400] stringByAppendingString:@"..."] : masked);
    }
    plog(@"  cfg=%@ platAddr=%@ loginAddr=%@ jsonLen=%lu",
         cfgName ?: @"-", platAddr ?: @"-", loginAddr ?: @"-", (unsigned long)(json ? json.length : 0));
    plog(@"  inst+0x00..0x57: %@", hex);

    // 读取 m_loginRet (0x58) 的 pf / pf_key / open_id / user_id —— 平台标识的关键证据
    void *loginRet = PLReadPtr(inst, 0x58);
    if (loginRet) {
        NSString *pf = PLReadStr(loginRet, 0x38);
        NSString *pfKey = PLReadStr(loginRet, 0x40);
        NSString *openId = PLReadStr(loginRet, 0x28);
        NSString *userId = PLReadStr(loginRet, 0x30);
        plog(@"  loginRet: pf=%@ pf_key=%@ open_id=%@ user_id=%@",
             pf ?: @"-", pfKey ?: @"-", openId ?: @"-", userId ?: @"-");
    } else {
        plog(@"  loginRet: nil");
    }

    // m_UParams（0x70）：MakeLoginServerParam 拼出的登录参数 JSON。
    // 含 accesstoken/paytoken/pfkey，落盘前脱敏成 <len:N>。
    NSString *uparams = PLReadStr(inst, 0x70);
    if (uparams.length) {
        NSString *masked = plog_mask(uparams);
        NSString *key = [NSString stringWithFormat:@"uparams:%lu:%@", (unsigned long)uparams.length, masked];
        plog_once(key, @"  m_UParams(len=%lu): %@", (unsigned long)uparams.length,
                  masked.length > 900 ? [[masked substringToIndex:900] stringByAppendingString:@"..."] : masked);
    }
    // m_accesstoken(0x78) 只记长度，避免明文 token 落盘
    NSString *accTok = PLReadStr(inst, 0x78);
    if (accTok.length) plog_once(@"acctok", @"  m_accesstoken len=%lu", (unsigned long)accTok.length);

    // get_Pf() 的 iOS 分支会对 pf 做 Replace(old,new)，两个常量是 IL2CPP 静态槽里的字符串。
    // 从镜像基址 + 偏移直接读出来（只读），看清「iOS pf → ?」的替换规则。
    // 注意：IL2CPP 字符串字面量是惰性初始化的，第一次读可能还是 0，必须轮询到非空为止。
    {
        struct { uintptr_t off; const char *nm; } slots[] = {
            { 0x7E22500, "pfOld" }, { 0x7E22508, "pfNew" },
            { 0x7E22560, "urlA" }, { 0x7E22568, "urlB" },
            { 0x7E22570, "urlC" }, { 0x7E22580, "midasA" },
            { 0x7E22590, "midasB" },
        };
        static NSString *lastVal[7] = { nil, nil, nil, nil, nil, nil, nil };
        for (size_t i = 0; i < sizeof(slots)/sizeof(slots[0]); i++) {
            void *slot = (void *)(PlogBase() + slots[i].off);
            void *obj = *(void **)slot;
            if (!PlogValidPtr(obj)) continue;      // 还没初始化，下次再读
            NSString *s = PlogReadIl2CppStr(obj);
            if (!s.length) continue;
            if (lastVal[i] && [lastVal[i] isEqualToString:s]) continue;
            lastVal[i] = s;
            plog(@"  slot %s (0x%lx) = %@", slots[i].nm,
                 (unsigned long)slots[i].off, s);
        }
    }

    // 只读服务器列表（等它加载完）
    plog_server_list(inst);
}

static BOOL gPlogArmed = NO;

#pragma mark - ===== 网络请求记录（只读） =====

static NSURLSessionDataTask *(*gOrigDataTaskCB)(id, SEL, NSURLRequest *, void (^)(NSData *, NSURLResponse *, NSError *));
static NSURLSessionDataTask *(*gOrigDataTask)(id, SEL, NSURLRequest *);
static id (*gOrigConn)(id, SEL, NSURLRequest *, id);
static NSURLSessionUploadTask *(*gOrigUploadDataCB)(id, SEL, NSURLRequest *, NSData *, void (^)(NSData *, NSURLResponse *, NSError *));
static NSURLSessionUploadTask *(*gOrigUploadData)(id, SEL, NSURLRequest *, NSData *);
static NSURLSessionUploadTask *(*gOrigUploadFileCB)(id, SEL, NSURLRequest *, NSURL *, void (^)(NSData *, NSURLResponse *, NSError *));
static NSURLSessionDownloadTask *(*gOrigDownloadCB)(id, SEL, NSURLRequest *, void (^)(NSURL *, NSURLResponse *, NSError *));

static IMP plog_find_orig(Class cls, SEL sel);

// 脱敏：只保留 accesstoken / paytoken 的长度，避免明文凭据落盘
static NSString *plog_mask(NSString *s) {
    if (!s.length) return s;
    static NSRegularExpression *re = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        re = [NSRegularExpression regularExpressionWithPattern:@"(\"(?:accesstoken|access_token|paytoken|appkey|pfkey|pf_key|openkey|open_key)\"\\s*:\\s*\")([^\"]*)(\")"
                                                       options:NSRegularExpressionCaseInsensitive error:nil];
    });
    if (!re) return s;
    NSMutableString *out = [NSMutableString stringWithString:s];
    NSArray *ms = [re matchesInString:s options:0 range:NSMakeRange(0, s.length)];
    for (NSInteger i = (NSInteger)ms.count - 1; i >= 0; i--) {
        NSTextCheckingResult *m = ms[(NSUInteger)i];
        NSRange v = [m rangeAtIndex:2];
        NSString *rep = [NSString stringWithFormat:@"<len:%lu>", (unsigned long)v.length];
        [out replaceCharactersInRange:v withString:rep];
    }
    return out;
}

static void plog_dump_request_body(NSURLRequest *req, NSData *extraBody) {
    @try {
        NSString *u = req.URL.absoluteString;
        if (!u.length) return;
        NSString *low = u.lowercaseString;
        if (!([low containsString:@"login"] || [low containsString:@"partition"] ||
              [low containsString:@"platid"] || [low containsString:@"acctype"] ||
              [low containsString:@"broker"] || [low containsString:@"msdk"] ||
              [low containsString:@"qqlogin"] || [low containsString:@"server"])) return;
        NSData *body = req.HTTPBody ?: extraBody;
        NSString *bs = @"";
        if (body.length) {
            NSUInteger n = body.length > 2000 ? 2000 : body.length;
            NSData *cut = [body subdataWithRange:NSMakeRange(0, n)];
            bs = [[NSString alloc] initWithData:cut encoding:NSUTF8StringEncoding] ?: @"(binary)";
            bs = plog_mask(bs);
        }
        NSMutableString *hdr = [NSMutableString string];
        [req.allHTTPHeaderFields enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *stop) {
            (void)stop;
            if ([k isEqualToString:@"Cookie"] && [(NSString *)v length] > 40) {
                [hdr appendFormat:@" %@=<len:%lu>", k, (unsigned long)[(NSString *)v length]];
            } else {
                [hdr appendFormat:@" %@=%@", k, v];
            }
        }];
        plog(@"NET %@ %@ body=%@ hdr=%@", req.HTTPMethod ?: @"?", u, bs, hdr);
    } @catch (NSException *e) { (void)e; }
}

static void plog_dump_request(NSURLRequest *req) {
    plog_dump_request_body(req, nil);
}

static NSURLSessionDataTask *plog_dataTaskCB(id self_, SEL cmd, NSURLRequest *req,
                                             void (^completion)(NSData *, NSURLResponse *, NSError *)) {
    plog_dump_request(req);
    IMP o = plog_find_orig(object_getClass(self_), cmd);
    if (o) return ((NSURLSessionDataTask *(*)(id, SEL, NSURLRequest *, void (^)(NSData *, NSURLResponse *, NSError *)))o)(self_, cmd, req, completion);
    plog(@"!! NET wrapper 找不到原实现 %@ 的 %@（返回 nil）", NSStringFromClass(object_getClass(self_)), NSStringFromSelector(cmd));
    return nil;
}

static NSURLSessionDataTask *plog_dataTask(id self_, SEL cmd, NSURLRequest *req) {
    plog_dump_request(req);
    IMP o = plog_find_orig(object_getClass(self_), cmd);
    if (o) return ((NSURLSessionDataTask *(*)(id, SEL, NSURLRequest *))o)(self_, cmd, req);
    plog(@"!! NET wrapper 找不到原实现 %@ 的 %@（返回 nil）", NSStringFromClass(object_getClass(self_)), NSStringFromSelector(cmd));
    return nil;
}

static id plog_conn(id self_, SEL cmd, NSURLRequest *req, id delegate) {
    plog_dump_request(req);
    IMP o = plog_find_orig(object_getClass(self_), cmd);
    if (o) return ((id (*)(id, SEL, NSURLRequest *, id))o)(self_, cmd, req, delegate);
    return nil;
}

static NSURLSessionUploadTask *plog_uploadDataCB(id self_, SEL cmd, NSURLRequest *req, NSData *data,
                                                 void (^completion)(NSData *, NSURLResponse *, NSError *)) {
    plog_dump_request_body(req, data);
    IMP o = plog_find_orig(object_getClass(self_), cmd);
    if (o) return ((NSURLSessionUploadTask *(*)(id, SEL, NSURLRequest *, NSData *, void (^)(NSData *, NSURLResponse *, NSError *)))o)(self_, cmd, req, data, completion);
    return nil;
}

static NSURLSessionUploadTask *plog_uploadData(id self_, SEL cmd, NSURLRequest *req, NSData *data) {
    plog_dump_request_body(req, data);
    IMP o = plog_find_orig(object_getClass(self_), cmd);
    if (o) return ((NSURLSessionUploadTask *(*)(id, SEL, NSURLRequest *, NSData *))o)(self_, cmd, req, data);
    return nil;
}

static NSURLSessionUploadTask *plog_uploadFileCB(id self_, SEL cmd, NSURLRequest *req, NSURL *file,
                                                 void (^completion)(NSData *, NSURLResponse *, NSError *)) {
    plog_dump_request(req);
    IMP o = plog_find_orig(object_getClass(self_), cmd);
    if (o) return ((NSURLSessionUploadTask *(*)(id, SEL, NSURLRequest *, NSURL *, void (^)(NSData *, NSURLResponse *, NSError *)))o)(self_, cmd, req, file, completion);
    return nil;
}

static NSURLSessionDownloadTask *plog_downloadCB(id self_, SEL cmd, NSURLRequest *req,
                                                 void (^completion)(NSURL *, NSURLResponse *, NSError *)) {
    plog_dump_request(req);
    IMP o = plog_find_orig(object_getClass(self_), cmd);
    if (o) return ((NSURLSessionDownloadTask *(*)(id, SEL, NSURLRequest *, void (^)(NSURL *, NSURLResponse *, NSError *)))o)(self_, cmd, req, completion);
    return nil;
}

// NSURLSession 是类簇：真正实现 dataTaskWithRequest: 的是具体子类
// （__NSURLSessionLocal 之类），只改 NSURLSession 本身抓不到。
// 这里枚举所有 NSURLSession 子类，谁自己实现了这个 selector 就改谁；
// 每个 (类, selector) 各记一份原 IMP。**必须带 selector**：
// 只按类查会把 A selector 的原 IMP 当成 B selector 的来调，参数不对直接闪退。
typedef struct { Class cls; SEL sel; IMP orig; } PlogHookSlot;
static PlogHookSlot gHookSlots[1024];
static int gHookSlotCount = 0;

static IMP plog_find_orig(Class cls, SEL sel) {
    Class k = cls;
    while (k) {
        for (int i = 0; i < gHookSlotCount; i++) {
            if (gHookSlots[i].cls == k && sel_isEqual(gHookSlots[i].sel, sel))
                return gHookSlots[i].orig;
        }
        k = class_getSuperclass(k);
    }
    // 找不到就返回 NULL，由调用方直接返回 nil。
    // 绝不能回头取 class_getInstanceMethod 的实现——那已经是我们的 wrapper，
    // 会无限递归。
    return NULL;
}

// 判断 cls 自身的方法列表里是否定义了 sel（不看继承来的）
static BOOL plog_class_defines(Class cls, SEL sel) {
    unsigned int n = 0;
    Method *list = class_copyMethodList(cls, &n);
    BOOL defines = NO;
    for (unsigned int j = 0; j < n; j++) {
        if (sel_isEqual(method_getName(list[j]), sel)) { defines = YES; break; }
    }
    free(list);
    return defines;
}

static void plog_swizzle_one(Class c, SEL sel, IMP imp) {
    if (!c || !sel || !imp) return;
    if (!plog_class_defines(c, sel)) return;
    Method m = class_getInstanceMethod(c, sel);
    if (!m) return;
    IMP orig = method_getImplementation(m);
    if (orig == imp) return;             // 已经是我们的 wrapper，不重复钩
    if (gHookSlotCount < 1024) {
        gHookSlots[gHookSlotCount].cls = c;
        gHookSlots[gHookSlotCount].sel = sel;
        gHookSlots[gHookSlotCount].orig = orig;
        gHookSlotCount++;
    }
    class_replaceMethod(c, sel, imp, method_getTypeEncoding(m));
}

static void plog_swizzle_cluster(Class base, SEL sel, IMP imp) {
    if (!base || !sel || !imp) return;
    plog_swizzle_one(base, sel, imp);    // 基类自己实现了才改
    int count = objc_getClassList(NULL, 0);
    if (count <= 0) return;
    Class *classes = (Class *)malloc(sizeof(Class) * (size_t)count);
    if (!classes) return;
    count = objc_getClassList(classes, count);
    for (int i = 0; i < count; i++) {
        Class c = classes[i];
        if (c == base) continue;
        Class k = class_getSuperclass(c);
        BOOL isSub = NO;
        while (k) { if (k == base) { isSub = YES; break; } k = class_getSuperclass(k); }
        if (!isSub) continue;
        plog_swizzle_one(c, sel, imp);   // 只有自己实现了才改
    }
    free(classes);
}

static void PlogInstallNetHook(void) {
    @try {
        Class s = [NSURLSession class];
        plog_swizzle_cluster(s, NSSelectorFromString(@"dataTaskWithRequest:completionHandler:"),
                             (IMP)plog_dataTaskCB);
        plog_swizzle_cluster(s, NSSelectorFromString(@"dataTaskWithRequest:"),
                             (IMP)plog_dataTask);
        plog_swizzle_cluster(s, NSSelectorFromString(@"uploadTaskWithRequest:fromData:completionHandler:"),
                             (IMP)plog_uploadDataCB);
        plog_swizzle_cluster(s, NSSelectorFromString(@"uploadTaskWithRequest:fromData:"),
                             (IMP)plog_uploadData);
        plog_swizzle_cluster(s, NSSelectorFromString(@"uploadTaskWithRequest:fromFile:completionHandler:"),
                             (IMP)plog_uploadFileCB);
        plog_swizzle_cluster(s, NSSelectorFromString(@"downloadTaskWithRequest:completionHandler:"),
                             (IMP)plog_downloadCB);
        Class c = [NSURLConnection class];
        if (c) plog_swizzle_cluster(c, NSSelectorFromString(@"connectionWithRequest:delegate:"),
                                    (IMP)plog_conn);
        static int lastLogged = -1;
        if (lastLogged != gHookSlotCount) {
            lastLogged = gHookSlotCount;
            plog(@"net hook installed, %d impls hooked", gHookSlotCount);
        }
    } @catch (NSException *e) {
        plog(@"net hook err: %@", [e reason]);
    }
}

// NSURLSession 的类簇子类（__NSURLSessionLocal 等）是懒加载的：constructor 时
// 可能还没注册，等真正发请求前才出现。所以之后定期再扫一遍，只在新钩到类时打日志。
static void plog_net_rescan(void) {
    PlogInstallNetHook();   // 已钩过的会因 orig==imp 被跳过，幂等
}

#pragma mark - ===== 变化检测 =====

static NSString *gLastSnapshotKey = nil;
static NSString *gLastJsonPrefix = nil;

static void plog_snapshot_when_changed(void) {
    void *inst = PLInstance();
    if (!PlogValidPtr(inst)) return;

    int ptype = PLReadInt(inst, PL_OFF_PLATFORM_TYPE);
    int ostype = PLReadInt(inst, PL_OFF_OS_TYPE);
    int regch = PLReadInt(inst, PL_OFF_REG_CHANNEL);
    int logch = PLReadInt(inst, PL_OFF_LOGIN_CHANNEL);
    BOOL isLogin = PLReadBool(inst, PL_OFF_IS_LOGIN);
    int env = PLReadInt(inst, PL_OFF_RUN_ENV);
    NSString *json = PLReadStr(inst, PL_OFF_SERVERLIST_JSON);
    NSString *resp = PLReadStr(inst, PL_OFF_HTTP_RESP_TEXT);
    // Flip3: 把 httpResp 也纳入变化检测 —— 弹「登录过期」时 isLogin 不一定变，
    // 但服务端会回一份新的 pi 响应，只靠前 6 个字段会漏掉。
    NSString *respTag = resp.length ? [NSString stringWithFormat:@"%lu:%@",
        (unsigned long)resp.length, resp.length > 24 ? [resp substringToIndex:24] : resp] : @"-";
    NSString *key = [NSString stringWithFormat:@"%d|%d|%d|%d|%d|%d|%lu|%@",
                     ptype, ostype, regch, logch, isLogin ? 1 : 0, env,
                     (unsigned long)(json ? json.length : 0), respTag];
    if ([key isEqualToString:gLastSnapshotKey]) return;
    gLastSnapshotKey = key;
    plog(@"CHANGE %@", key);
    plog_snapshot();
}

#pragma mark - ===== SSL 明文发送记录（抓 HTTPS 登录请求的明文） =====

static OSStatus (*gOrigSSLWrite)(SSLContextRef, const void *, size_t, size_t *);

static void plog_dump_ssl(const void *data, size_t len) {
    if (!data || len == 0 || len > 65536) return;
    const char *p = (const char *)data;
    size_t probe = len < 4096 ? len : 4096;
    int printable = 0;
    for (size_t i = 0; i < probe; i++) {
        char c = p[i];
        if ((c >= 32 && c < 127) || c == '\r' || c == '\n' || c == '\t') printable++;
    }
    if (printable * 10 < (int)probe * 8) return;
    NSString *s = [[NSString alloc] initWithBytes:p length:probe encoding:NSISOLatin1StringEncoding];
    if (!s) return;
    NSString *low = s.lowercaseString;
    if (!([low containsString:@"openid"] || [low containsString:@"partition"] ||
          [low containsString:@"platid"] || [low containsString:@"acctype"] ||
          [low containsString:@"areaid"] || [low containsString:@"post "])) return;
    plog(@"SSL len=%zu data=%@", len, [s stringByReplacingOccurrencesOfString:@"\r\n" withString:@" | "]);
}

static OSStatus plog_sslwrite(SSLContextRef ctx, const void *data, size_t dataLength, size_t *processed) {
    @try { plog_dump_ssl(data, dataLength); } @catch (NSException *e) { (void)e; }
    return gOrigSSLWrite ? gOrigSSLWrite(ctx, data, dataLength, processed) : errSSLInternal;
}

static void PlogInstallSSLHook(void) {
    static BOOL done = NO;
    if (done) return;
    done = YES;
    @try {
        struct rebinding r[] = {
            { "SSLWrite", (void *)plog_sslwrite, (void **)&gOrigSSLWrite },
        };
        int rv = rebind_symbols(r, sizeof(r) / sizeof(r[0]));
        plog(@"SSL hook installed rv=%d SSLWrite=%p", rv, (void *)gOrigSSLWrite);
    } @catch (NSException *e) {
        plog(@"SSL hook err: %@", [e reason]);
    }
}

#pragma mark - ===== 探测循环 =====

#pragma mark - ===== socket 发送记录（只读，抓明文 HTTP 登录请求） =====

static ssize_t (*gOrigSend)(int, const void *, size_t, int);
static ssize_t (*gOrigSendto)(int, const void *, size_t, int, const struct sockaddr *, socklen_t);
static ssize_t (*gOrigSendmsg)(int, const struct msghdr *, int);
#ifdef PLOG_FLIP3
static ssize_t (*gOrigRecv)(int, void *, size_t, int);
static ssize_t (*gOrigRecvfrom)(int, void *, size_t, int, struct sockaddr *, socklen_t *);
static OSStatus (*gOrigSSLRead)(SSLContextRef, void *, size_t, size_t *);
#endif

static void plog_dump_payload(const void *buf, size_t len) {
    if (!buf || len == 0 || len > 65536) return;
    const char *p = (const char *)buf;
    // 只处理可见的 ASCII 文本（HTTP 请求）
    size_t probe = len < 4096 ? len : 4096;
    int printable = 0;
    for (size_t i = 0; i < probe; i++) {
        char c = p[i];
        if ((c >= 32 && c < 127) || c == '\r' || c == '\n' || c == '\t') printable++;
    }
    if (printable * 10 < (int)probe * 9) return;

    NSString *s = [[NSString alloc] initWithBytes:p length:probe encoding:NSISOLatin1StringEncoding];
    if (!s) return;
    NSString *low = s.lowercaseString;
    if (!([low containsString:@"partition"] || [low containsString:@"platid"] ||
          [low containsString:@"acctype"] || [low containsString:@"openid"] ||
          [low containsString:@"login"] || [low containsString:@"areaid"] ||
          [low containsString:@"areatype"] || [low containsString:@"qqlogin"])) return;
    plog(@"SOCK len=%zu data=%@", len, [s stringByReplacingOccurrencesOfString:@"\r\n" withString:@" | "]);
}

static ssize_t plog_send(int fd, const void *buf, size_t len, int flags) {
    @try { plog_dump_payload(buf, len); } @catch (NSException *e) { (void)e; }
    return gOrigSend ? gOrigSend(fd, buf, len, flags) : (ssize_t)len;
}

static ssize_t plog_sendto(int fd, const void *buf, size_t len, int flags,
                           const struct sockaddr *addr, socklen_t alen) {
    @try { plog_dump_payload(buf, len); } @catch (NSException *e) { (void)e; }
    return gOrigSendto ? gOrigSendto(fd, buf, len, flags, addr, alen) : (ssize_t)len;
}

// UnityWebRequest(Unity 内置 curl) 走 sendmsg：把 msghdr 里各 iovec 拼起来看
static ssize_t plog_sendmsg(int fd, const struct msghdr *msg, int flags) {
    @try {
        if (msg && msg->msg_iov && msg->msg_iovlen > 0 && msg->msg_iovlen <= 16) {
            char buf[4096];
            size_t used = 0;
            for (size_t i = 0; i < msg->msg_iovlen && used < sizeof(buf) - 1; i++) {
                size_t n = msg->msg_iov[i].iov_len;
                if (n > sizeof(buf) - 1 - used) n = sizeof(buf) - 1 - used;
                if (msg->msg_iov[i].iov_base && n > 0) {
                    memcpy(buf + used, msg->msg_iov[i].iov_base, n);
                    used += n;
                }
            }
            if (used) plog_dump_payload(buf, used);
        }
    } @catch (NSException *e) { (void)e; }
    return gOrigSendmsg ? gOrigSendmsg(fd, msg, flags) : (ssize_t)-1;
}

static void PlogInstallSocketHook(void) {
    static BOOL done = NO;
    if (done) return;
    done = YES;
    @try {
        struct rebinding r[] = {
            { "send",     (void *)plog_send,    (void **)&gOrigSend },
            { "sendto",   (void *)plog_sendto,  (void **)&gOrigSendto },
            { "sendmsg",  (void *)plog_sendmsg, (void **)&gOrigSendmsg },
        };
        int rv = rebind_symbols(r, sizeof(r) / sizeof(r[0]));
        plog(@"socket hook installed rv=%d send=%p sendto=%p sendmsg=%p",
             rv, (void *)gOrigSend, (void *)gOrigSendto, (void *)gOrigSendmsg);
    } @catch (NSException *e) {
        plog(@"socket hook err: %@", [e reason]);
    }
}

#ifdef PLOG_FLIP3
#pragma mark - ===== Flip3：入站抓包（看服务端回给游戏什么，找“登录过期”的来源） =====

// 收到的包多为二进制协议（BrokerSocket 的 TProtocol），但关键字仍是明文。
// 只保留「像文本」且含关键字的内容，避免把大块二进制写进日志。
static void plog_dump_inbound(const char *tag, const void *buf, size_t len) {
    if (!buf || len == 0 || len > 65536) return;
    const char *p = (const char *)buf;
    size_t probe = len < 4096 ? len : 4096;
    int printable = 0;
    for (size_t i = 0; i < probe; i++) {
        unsigned char c = (unsigned char)p[i];
        if ((c >= 32 && c < 127) || c == '\r' || c == '\n' || c == '\t') printable++;
    }
    if (printable * 10 < (int)probe * 6) return;   // 允许一定二进制比例

    NSString *s = [[NSString alloc] initWithBytes:p length:probe encoding:NSISOLatin1StringEncoding];
    if (!s) return;
    NSString *low = s.lowercaseString;
    if (!([low containsString:@"kick"] || [low containsString:@"expire"] ||
          [low containsString:@"login"] || [low containsString:@"1004"] ||
          [low containsString:@"platform"] || [low containsString:@"error"] ||
          [low containsString:@"token"] || [low containsString:@"invalid"] ||
          [low containsString:@"relogin"])) return;
    plog(@"%s len=%zu data=%@", tag, len,
         [s stringByReplacingOccurrencesOfString:@"\r\n" withString:@" | "]);
}

static ssize_t plog_recv(int fd, void *buf, size_t len, int flags) {
    ssize_t n = gOrigRecv ? gOrigRecv(fd, buf, len, flags) : (ssize_t)-1;
    @try { if (n > 0) plog_dump_inbound("IN-RECV", buf, (size_t)n); } @catch (NSException *e) { (void)e; }
    return n;
}

static ssize_t plog_recvfrom(int fd, void *buf, size_t len, int flags,
                             struct sockaddr *addr, socklen_t *alen) {
    ssize_t n = gOrigRecvfrom ? gOrigRecvfrom(fd, buf, len, flags, addr, alen) : (ssize_t)-1;
    @try { if (n > 0) plog_dump_inbound("IN-RECVFROM", buf, (size_t)n); } @catch (NSException *e) { (void)e; }
    return n;
}

static OSStatus plog_sslread(SSLContextRef ctx, void *data, size_t dataLength, size_t *processed) {
    OSStatus st = gOrigSSLRead ? gOrigSSLRead(ctx, data, dataLength, processed) : errSSLInternal;
    @try {
        if (st == noErr && processed && *processed > 0) {
            plog_dump_inbound("IN-SSLREAD", data, *processed);
        }
    } @catch (NSException *e) { (void)e; }
    return st;
}

static void PlogInstallInboundHook(void) {
    static BOOL done = NO;
    if (done) return;
    done = YES;
    @try {
        struct rebinding r[] = {
            { "recv",     (void *)plog_recv,     (void **)&gOrigRecv },
            { "recvfrom", (void *)plog_recvfrom, (void **)&gOrigRecvfrom },
            { "SSLRead",  (void *)plog_sslread,  (void **)&gOrigSSLRead },
        };
        int rv = rebind_symbols(r, sizeof(r) / sizeof(r[0]));
        plog(@"inbound hook installed rv=%d recv=%p recvfrom=%p SSLRead=%p",
             rv, (void *)gOrigRecv, (void *)gOrigRecvfrom, (void *)gOrigSSLRead);
    } @catch (NSException *e) {
        plog(@"inbound hook err: %@", [e reason]);
    }
}
#endif

static void plog_loop(void) {
    static int n = 0;
    if (n++ == 0) {
        plog(@"================ PlogProbe start ================");
        plog(@"bundle=%@ home=%@", [[NSBundle mainBundle] bundleIdentifier], NSHomeDirectory());
        plog(@"base=0x%lx", (unsigned long)PlogBase());
    }

    if (!gPlogArmed) {
        static double tStart = 0;
        if (tStart == 0) tStart = CFAbsoluteTimeGetCurrent();
        double elapsed = CFAbsoluteTimeGetCurrent() - tStart;
#ifdef PLOG_FLIP3
        // Flip3：自动登录约在启动后 13 秒完成，原来 5+8=13 秒才 armed 抢不到窗口。
        // 提前到「1.5 秒起轮询 + 满 4 秒」≈ 5.5 秒 armed：早于登录，又留出
        // IL2CPP 初始化余量，避免太早调用 get_Instance 闪退。
        double needSec = 4.0;
#else
        double needSec = 8.0;
#endif
        if (!gPlogAppActive || elapsed < needSec) {
            if (n % 20 == 0) {
                plog(@"waiting runtime... n=%d active=%d elapsed=%.1f", n, gPlogAppActive ? 1 : 0, elapsed);
            }
            if (n < 360) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{ plog_loop(); });
            }
            return;
        }
        // 只校验 get_Instance 一个入口（其余字段用偏移直读，不调用方法）
        if (!PlogVerifyPrologue(RVA_PL_INSTANCE)) {
            plog(@"!!! prologue mismatch, abort (base=0x%lx) — 二进制与 dump 不一致",
                 (unsigned long)PlogBase());
            return;
        }
        gPlogArmed = YES;
        plog(@"runtime ready, armed");
#ifdef PLOG_FLIP21
        // 修复要尽早：MIDAS 回调随时可能来，armed 后立刻打补丁（只改 3 个函数入口）
        @try { plog_flip21_apply_fix(); } @catch (NSException *e) { (void)e; }
#endif
#ifdef PLOG_FLIP22
        // 纯数据修复：清掉 449 的监听（不动代码页）
        @try { plog_flip22_dump_and_mute(); } @catch (NSException *e) { (void)e; }
#endif
#if !defined(PLOG_NO_NET_HOOK) && !defined(PLOG_FLIP23)
        PlogInstallNetHook();
#endif
    }

#ifndef PLOG_FLIP23
    if (n % 2 == 0) {   // 每 1 秒一次，持续 2 分钟
        @try { plog_net_rescan(); } @catch (NSException *e) { (void)e; }
        plog_snapshot_when_changed();
    }
#endif
#ifdef PLOG_FLIP_OS
    // 每 0.5 秒都检查一次：Login.MoveNext 里的 setOsType(platform) 会把值改回 0，
    // 要在它之后、LoginServerCor 读 pf/URL 之前重新压回 1。
    @try { plog_maybe_flip_ostype(PLInstance()); } @catch (NSException *e) { (void)e; }
#endif
#if defined(PLOG_FLIP6) || defined(PLOG_FLIP8) || defined(PLOG_FLIP13)
#ifndef PLOG_FLIP23
    // 双保险：即使定时器出问题，0.5 秒轮询里也要把这些诊断/修正跑起来
    @try { plog_flip6_watch(); } @catch (NSException *e) { (void)e; }
#endif
#endif
#ifndef PLOG_FLIP23
#if defined(PLOG_FLIP7) || defined(PLOG_FLIP8) || defined(PLOG_FLIP11)
    @try { plog_flip7_fix_platform_key(); } @catch (NSException *e) { (void)e; }
#endif
#if defined(PLOG_FLIP11)
    @try { plog_flip11_dump_usersave(); } @catch (NSException *e) { (void)e; }
#endif
#endif
#ifndef PLOG_FLIP23
#ifdef PLOG_FLIP14
    @try { plog_flip14_watch(); } @catch (NSException *e) { (void)e; }
#endif
#ifdef PLOG_FLIP15
    @try { plog_flip15_watch(); } @catch (NSException *e) { (void)e; }
#endif
#ifdef PLOG_FLIP16
    @try { plog_flip16_watch(); } @catch (NSException *e) { (void)e; }
#endif
#endif
#ifdef PLOG_FLIP22
    // 449 的监听可能在进场景后才注册，每轮都试着清（日志只在第一次打印）
    @try { plog_flip22_dump_and_mute(); } @catch (NSException *e) { (void)e; }
#endif
    if (n < 7200) {   // 最多跑 1 小时（每 0.5 秒一轮），避免你回来时探针已经停了
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ plog_loop(); });
    }
}

__attribute__((constructor)) static void plog_init(void) {
#if !defined(PLOG_NO_NET_HOOK) && !defined(PLOG_FLIP23)
    // 抓包钩子尽早装（自动登录的请求可能早于 armed）
    @try { PlogInstallNetHook(); } @catch (NSException *e) { (void)e; }
    // socket/SSL hook 需要 fishhook，尽早装；不依赖 IL2CPP
    @try { PlogInstallSocketHook(); } @catch (NSException *e) { (void)e; }
    @try { PlogInstallSSLHook(); } @catch (NSException *e) { (void)e; }
#ifdef PLOG_FLIP3
    @try { PlogInstallInboundHook(); } @catch (NSException *e) { (void)e; }
#endif
#endif
    @try { PlogWatchActive(); } @catch (NSException *e) { (void)e; }
#ifdef PLOG_FLIP_OS
    // 0.5 秒一轮太慢：Login.MoveNext 里 setOsType(platform) 之后紧接着就要拼
    // 登录 URL、读 m_osType，窗口可能只有几十毫秒。这里另起一个 100ms 的定时器
    // 专门盯 osType，armed 之后才动字段（避免运行时就绪前碰 Instance）。
    dispatch_queue_t q = dispatch_get_main_queue();
    // 注意：必须用 static 持有。ARC 下局部 dispatch_source_t 在构造函数返回时就被释放，
    // 会立刻被取消 —— 这就是 Flip3~Flip8 的 50ms 定时器从未触发的原因。
    static dispatch_source_t gPlogTimer = nil;
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, q);
    if (timer) {
        gPlogTimer = timer;
#ifdef PLOG_FLIP3
        uint64_t iv = (uint64_t)(0.05 * NSEC_PER_SEC);   // 50ms：窗口只有几十毫秒
#else
        uint64_t iv = (uint64_t)(0.1 * NSEC_PER_SEC);
#endif
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 0),
                                  iv, (uint64_t)(0.02 * NSEC_PER_SEC));
        dispatch_source_set_event_handler(timer, ^{
            if (!gPlogArmed) return;
            static BOOL tickLogged = NO;
            if (!tickLogged) { tickLogged = YES; plog(@"### TIMER50 first tick fired"); }
            @try { plog_maybe_flip_ostype(PLInstance()); } @catch (NSException *e) { (void)e; }
#ifdef PLOG_FLIP23
            // 安静版：每 50ms 只做「449 静音」这一件轻活（成功后就空转返回）
            @try { plog_flip22_dump_and_mute(); } @catch (NSException *e) { (void)e; }
#else
#if defined(PLOG_FLIP6) || defined(PLOG_FLIP8) || defined(PLOG_FLIP13)
            @try { plog_flip6_watch(); } @catch (NSException *e) { (void)e; }
#endif
#if defined(PLOG_FLIP7) || defined(PLOG_FLIP8) || defined(PLOG_FLIP11)
            @try { plog_flip7_fix_platform_key(); } @catch (NSException *e) { (void)e; }
#endif
#ifdef PLOG_FLIP11
            @try { plog_flip11_dump_usersave(); } @catch (NSException *e) { (void)e; }
#endif
#ifdef PLOG_FLIP14
            @try { plog_flip14_watch(); } @catch (NSException *e) { (void)e; }
#endif
#ifdef PLOG_FLIP15
            @try { plog_flip15_watch(); } @catch (NSException *e) { (void)e; }
#endif
#ifdef PLOG_FLIP16
            @try { plog_flip16_watch(); } @catch (NSException *e) { (void)e; }
#endif
#endif
        });
        dispatch_resume(timer);
    }
#endif
#ifdef PLOG_FLIP3
    // 更早开始轮询（原来 5 秒）
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
#else
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)),
#endif
                   dispatch_get_main_queue(), ^{
        @try {
            plog_loop();
        } @catch (NSException *e) {
            plog(@"[!] init exception: %@", [e reason]);
        }
    });
}
