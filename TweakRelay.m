//
//  TweakRelay.m — 多开 QQ 登录回调自动中转
//
//  背景（来自 qlog.log 实测）：
//    - 出站登录请求是 Universal Link：
//        https://qm.qq.com/opensdkul/mqqOpensdkSSoLogin/SSoLogin/tencent1105129213?...
//      没有任何"自定义回调 Scheme"参数。
//    - QQ 回传固定走 Scheme：tencent1105129213://qzapp/mqzone/0?...
//      该 Scheme 由 QQ AppID 派生，多实例都注册它时 iOS 只挑一个 App 投递。
//    结论：副本无法只靠改 Info.plist 拿到回调 → 需要中转。
//
//  本 dylib 做什么：
//    1. 监听本实例发出的 QQ 登录请求（URL 含 SSoLogin），记下"我正在等回调"
//       （写 Documents/qrelay.pending，冷启动也能判断）。
//    2. 收到登录回调时：
//         - 如果是我自己在等 → 正常交给 SDK 处理；
//         - 如果不是我在等 → 吞掉，构造中转 URL 发给对端实例
//           peerScheme://relay?u=<base64url(原始回调URL)>。
//    3. 收到自己的中转 Scheme 时，解码出原始回调 URL，还原后交给 SDK 正常处理。
//
//  配置：Documents/qrelay.conf
//      self_scheme=xjxr1      # 本实例在 Info.plist 里新增的唯一 Scheme
//      peer_scheme=xjxr2      # 另一个实例的唯一 Scheme
//      timeout=180            # 等待回调的有效秒数
//
//  日志：Documents/qrelay.log
//
//  注意：本 dylib 只处理登录回调路由，不改写 QQ 下发的授权数据。
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <Security/Security.h>
#import <stdarg.h>
#import <string.h>
#import <stdlib.h>
#import <ctype.h>

#pragma mark - ===== 日志 =====

static NSArray *xrl_log_paths(void) {
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier] ?: @"unknown";
    return @[
        [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/qrelay.log"],
        [NSHomeDirectory() stringByAppendingPathComponent:
            [NSString stringWithFormat:@"Documents/qrelay-%@.log", bid]]
    ];
}

static void xrl_write(NSString *s) {
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *p in xrl_log_paths()) {
        if (![fm fileExistsAtPath:p]) {
            [fm createFileAtPath:p contents:nil attributes:nil];
        }
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:p];
        if (!fh) continue;
        @try {
            [fh seekToEndOfFile];
            [fh writeData:[s dataUsingEncoding:NSUTF8StringEncoding]];
        } @catch (NSException *e) {
            (void)e;
        }
        [fh closeFile];
    }
}

static void xrl_log(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSString *line = [NSString stringWithFormat:@"[%12.3f] %@\n",
                      CFAbsoluteTimeGetCurrent(), msg];
    xrl_write(line);
    NSLog(@"[QRelay] %@", msg);
}

#pragma mark - ===== 配置 =====

static NSString *xrl_container_id(void) {
    NSString *p = [NSHomeDirectory()
        stringByAppendingPathComponent:@".com.apple.mobile_container_manager.metadata.plist"];
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:p];
    id v = d[@"MCMMetadataIdentifier"];
    return [v isKindOfClass:[NSString class]] ? v : nil;
}

static NSString *gSelfScheme = nil;
static NSArray *gPeerSchemes = nil;   // 对端全部自定义 Scheme（多开时可能有多个）
static NSArray *gLoginSchemes = nil;  // 小写
static double gTimeout = 180.0;
static NSString *gSharedGroup = nil;   // 三个实例共用的钥匙串组，用于共享“谁在等登录”

static void xrl_load_config(void) {
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/qrelay.conf"];
    NSString *txt = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    NSMutableDictionary *kv = [NSMutableDictionary dictionary];
    if (txt) {
        NSCharacterSet *nl = [NSCharacterSet newlineCharacterSet];
        NSCharacterSet *ws = [NSCharacterSet whitespaceCharacterSet];
        for (NSString *line in [txt componentsSeparatedByCharactersInSet:nl]) {
            NSString *l = [line stringByTrimmingCharactersInSet:ws];
            if (!l.length || [l hasPrefix:@"#"]) continue;
            NSRange eq = [l rangeOfString:@"="];
            if (eq.location == NSNotFound) continue;
            NSString *k = [[l substringToIndex:eq.location] stringByTrimmingCharactersInSet:ws];
            NSString *v = [[l substringFromIndex:eq.location + 1] stringByTrimmingCharactersInSet:ws];
            if (k.length) kv[k.lowercaseString] = v;
        }
    }

    gSelfScheme = [kv[@"self_scheme"] lowercaseString];
    NSString *sg = kv[@"shared_group"];
    gSharedGroup = [sg isKindOfClass:[NSString class]] && sg.length ? sg : nil;

    // peers / peer_scheme 都支持，逗号分隔写多个；不写 conf 时默认九宫格 xjxr1..xjxr3
    NSString *peers = kv[@"peers"];
    if (!peers.length) peers = kv[@"peer_scheme"];
    if (!peers.length) peers = @"xjxr1,xjxr2,xjxr3";
    NSMutableArray *ps = [NSMutableArray array];
    if (peers.length) {
        NSCharacterSet *ws = [NSCharacterSet whitespaceCharacterSet];
        for (NSString *s in [peers componentsSeparatedByString:@","]) {
            NSString *low = [[s stringByTrimmingCharactersInSet:ws] lowercaseString];
            if (low.length && ![low isEqualToString:gSelfScheme] && ![ps containsObject:low]) [ps addObject:low];
        }
    }
    gPeerSchemes = ps;

    NSString *ts = kv[@"timeout"];
    if (ts.length) {
        double d = ts.doubleValue;
        if (d >= 5) gTimeout = d;
    }
    NSMutableArray *all = [NSMutableArray array];
    NSArray *types = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleURLTypes"];
    if ([types isKindOfClass:[NSArray class]]) {
        for (id t in (NSArray *)types) {
            if (![t isKindOfClass:[NSDictionary class]]) continue;
            id schemes = [(NSDictionary *)t objectForKey:@"CFBundleURLSchemes"];
            if (![schemes isKindOfClass:[NSArray class]]) continue;
            for (id s in (NSArray *)schemes) {
                if (![s isKindOfClass:[NSString class]]) continue;
                NSString *low = [(NSString *)s lowercaseString];
                if (![all containsObject:low]) [all addObject:low];
            }
        }
    }

    // 没写 conf 时自动识别：本 App 里唯一的自定义 Scheme（排除腾讯/QQ/微信/启动用的）
    if (!gSelfScheme.length) {
        for (NSString *s in all) {
            if ([s hasPrefix:@"tencent"] || [s hasPrefix:@"qq"] || [s hasPrefix:@"wx"]) continue;
            if ([s containsString:@"launch"]) continue;
            if ([s containsString:@"weixin"] || [s containsString:@"wechat"]) continue;
            if ([s isEqualToString:@"tim"] || [s isEqualToString:@"mqq"]) continue;
            gSelfScheme = s;
            break;
        }
    }

    if (!gSelfScheme.length) {
        xrl_log(@"[conf] !!! self_scheme 未配置且未能自动识别，中转不可用");
    } else if (![all containsObject:gSelfScheme]) {
        xrl_log(@"[conf] !!! self_scheme=%@ 没有出现在本 App 的 CFBundleURLTypes 中，"
                    @"收不到中转回调", gSelfScheme);
    }

    NSMutableArray *ls = [NSMutableArray array];
    NSString *custom = kv[@"login_schemes"];
    if (custom.length) {
        for (NSString *s in [custom componentsSeparatedByString:@","]) {
            NSString *low = [[s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] lowercaseString];
            if (low.length && ![ls containsObject:low]) [ls addObject:low];
        }
    } else {
        for (NSString *low in all) {
            if (gSelfScheme.length && [low isEqualToString:gSelfScheme]) continue;
            if ([low containsString:@"launch"]) continue;   // 避免把 QQ 启动游戏误判成登录回调
            if ([low hasPrefix:@"wx"] || [low containsString:@"weixin"] || [low containsString:@"wechat"]) continue;
            if (![ls containsObject:low]) [ls addObject:low];
        }
    }
    gLoginSchemes = ls;

    xrl_log(@"[conf] bundle=%@ self=%@ peers=%@ timeout=%.0f declared=%@ loginSchemes=%@",
            [[NSBundle mainBundle] bundleIdentifier] ?: @"(nil)",
            gSelfScheme ?: @"(nil)", gPeerSchemes, gTimeout, all, gLoginSchemes);
}

#pragma mark - ===== 钥匙串隔离（防止多实例互相覆盖登录态） =====

#import "fishhook.h"

static NSString *xrl_shared_group(void);

static OSStatus (*orig_SecItemAdd)(CFDictionaryRef, CFTypeRef *);
static OSStatus (*orig_SecItemCopyMatching)(CFDictionaryRef, CFTypeRef *);
static OSStatus (*orig_SecItemUpdate)(CFDictionaryRef, CFDictionaryRef);
static OSStatus (*orig_SecItemDelete)(CFDictionaryRef);

static NSString *xrl_kc_suffix(void) {
    static NSString *s = nil;
    if (s) return s;
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier] ?: @"unknown";
    s = [NSString stringWithFormat:@"@%@", bid];
    return s;
}

// 共享钥匙串里所有 com.xjxr.relay.* 条目都不做隔离后缀
static BOOL xrl_kc_is_shared(NSDictionary *q) {
    id svc = q[(__bridge id)kSecAttrService];
    return [svc isKindOfClass:[NSString class]] &&
           [(NSString *)svc hasPrefix:@"com.xjxr.relay."];
}

static CFDictionaryRef xrl_kc_rewrite_query(CFDictionaryRef q) {
    // 返回 +1 的字典（调用方需 CFRelease）；无需改写时返回原 query（+0，不释放）
    if (!q) return q;
    NSDictionary *d = (__bridge NSDictionary *)q;
    if (![d isKindOfClass:[NSDictionary class]]) return q;
    id cls = d[(__bridge id)kSecClass];
    if (![cls isKindOfClass:[NSString class]] ||
        ![(NSString *)cls isEqualToString:(__bridge NSString *)kSecClassGenericPassword]) return q;
    if (xrl_kc_is_shared(d)) return q;

    id svc = d[(__bridge id)kSecAttrService];
    id acc = d[(__bridge id)kSecAttrAccount];
    if (![svc isKindOfClass:[NSString class]] && ![acc isKindOfClass:[NSString class]]) return q;

    NSMutableDictionary *m = [d mutableCopy];
    if ([svc isKindOfClass:[NSString class]]) {
        m[(__bridge id)kSecAttrService] = [(NSString *)svc stringByAppendingString:xrl_kc_suffix()];
    }
    if ([acc isKindOfClass:[NSString class]]) {
        m[(__bridge id)kSecAttrAccount] = [(NSString *)acc stringByAppendingString:xrl_kc_suffix()];
    }
    return (__bridge_retained CFDictionaryRef)m;
}

static void xrl_kc_release_if_needed(CFDictionaryRef orig, CFDictionaryRef rewritten) {
    if (rewritten && rewritten != orig) CFRelease(rewritten);
}

static OSStatus xrl_hook_SecItemAdd(CFDictionaryRef attributes, CFTypeRef *result) {
    CFDictionaryRef q = xrl_kc_rewrite_query(attributes);
    OSStatus rc = orig_SecItemAdd ? orig_SecItemAdd(q, result) : errSecParam;
    xrl_kc_release_if_needed(attributes, q);
    return rc;
}

static OSStatus xrl_hook_SecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    CFDictionaryRef q = xrl_kc_rewrite_query(query);
    OSStatus rc = orig_SecItemCopyMatching ? orig_SecItemCopyMatching(q, result) : errSecParam;
    xrl_kc_release_if_needed(query, q);
    return rc;
}

static OSStatus xrl_hook_SecItemUpdate(CFDictionaryRef query, CFDictionaryRef attributesToUpdate) {
    CFDictionaryRef q = xrl_kc_rewrite_query(query);
    OSStatus rc = orig_SecItemUpdate ? orig_SecItemUpdate(q, attributesToUpdate) : errSecParam;
    xrl_kc_release_if_needed(query, q);
    return rc;
}

static OSStatus xrl_hook_SecItemDelete(CFDictionaryRef query) {
    CFDictionaryRef q = xrl_kc_rewrite_query(query);
    OSStatus rc = orig_SecItemDelete ? orig_SecItemDelete(q) : errSecParam;
    xrl_kc_release_if_needed(query, q);
    return rc;
}

static void xrl_install_keychain_hooks(void) {
    static BOOL done = NO;
    if (done) return;
    done = YES;

    struct rebinding r[] = {
        {"SecItemAdd", (void *)xrl_hook_SecItemAdd, (void **)&orig_SecItemAdd},
        {"SecItemCopyMatching", (void *)xrl_hook_SecItemCopyMatching, (void **)&orig_SecItemCopyMatching},
        {"SecItemUpdate", (void *)xrl_hook_SecItemUpdate, (void **)&orig_SecItemUpdate},
        {"SecItemDelete", (void *)xrl_hook_SecItemDelete, (void **)&orig_SecItemDelete},
    };
    int rc = rebind_symbols(r, sizeof(r) / sizeof(r[0]));
    xrl_log(@"[kc] rebind_symbols rc=%d group=%s suffix=%@",
            rc, xrl_shared_group().UTF8String ?: "?", xrl_kc_suffix());
}

#pragma mark - ===== 共享发起者标记（用三个实例共用的钥匙串组） =====

static NSString *xrl_shared_group(void) {
    if (gSharedGroup.length) return gSharedGroup;
    // 与 Info.plist / 注入器里三个实例共有的组，默认用观察到的那一个
    return @"9TV4ZYSS4J.com.tencent.wsj.keystoregroup";
}

static NSString *xrl_self_key(void) {
    if (gSelfScheme.length) return gSelfScheme;
    return [[NSBundle mainBundle] bundleIdentifier] ?: @"unknown";
}

static NSMutableDictionary *xrl_shared_query_for(NSString *account) {
    NSMutableDictionary *q = [@{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: @"com.xjxr.relay.pending",
        (__bridge id)kSecAttrAccount: account ?: @"pending"
    } mutableCopy];
    NSString *g = xrl_shared_group();
    if (g.length) q[(__bridge id)kSecAttrAccessGroup] = g;
    return q;
}

// 清理旧版本留下的单一槽位记录（account=pending）
static void xrl_shared_clear_legacy(void) {
    NSMutableDictionary *q = xrl_shared_query_for(@"pending");
    SecItemDelete((__bridge CFDictionaryRef)q);
}

static void xrl_shared_set(NSString *value) {
    if (!value.length || !gSelfScheme.length) return;
    NSMutableDictionary *q = xrl_shared_query_for(xrl_self_key());
    SecItemDelete((__bridge CFDictionaryRef)q);
    q[(__bridge id)kSecValueData] = [value dataUsingEncoding:NSUTF8StringEncoding];
    q[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
    SecItemAdd((__bridge CFDictionaryRef)q, NULL);
}

static NSString *xrl_shared_get(void) {
    NSMutableDictionary *q = xrl_shared_query_for(xrl_self_key());
    q[(__bridge id)kSecReturnData] = @YES;
    q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef r = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &r) != errSecSuccess) return nil;
    NSData *d = (__bridge_transfer NSData *)r;
    if (!d.length) return nil;
    return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
}

// 只清本实例自己的记录，不动别的实例
static void xrl_shared_clear(void) {
    if (!gSelfScheme.length) return;
    NSMutableDictionary *q = xrl_shared_query_for(xrl_self_key());
    SecItemDelete((__bridge CFDictionaryRef)q);
}

// 列出所有「仍在等待」的实例：返回 @[ @{@"scheme":..., @"ts":...}, ... ]，按 ts 从新到旧
static NSArray *xrl_shared_active_owners(void) {
    NSMutableDictionary *q = [@{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: @"com.xjxr.relay.pending"
    } mutableCopy];
    NSString *g = xrl_shared_group();
    if (g.length) q[(__bridge id)kSecAttrAccessGroup] = g;
    q[(__bridge id)kSecReturnAttributes] = @YES;
    q[(__bridge id)kSecReturnData] = @YES;
    q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitAll;
    CFTypeRef r = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &r) != errSecSuccess || !r) return @[];
    NSArray *items = (__bridge_transfer NSArray *)r;
    if (![items isKindOfClass:[NSArray class]]) return @[];

    double now = [[NSDate date] timeIntervalSince1970];
    NSMutableArray *out = [NSMutableArray array];
    for (id it in items) {
        if (![it isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *d = (NSDictionary *)it;
        id acc = d[(__bridge id)kSecAttrAccount];
        id vd = d[(__bridge id)kSecValueData];
        if (![acc isKindOfClass:[NSString class]] || ![vd isKindOfClass:[NSData class]]) continue;
        NSString *accStr = [(NSString *)acc lowercaseString];
        if (!accStr.length || [accStr isEqualToString:@"pending"]) continue;
        NSString *s = [[NSString alloc] initWithData:(NSData *)vd encoding:NSUTF8StringEncoding];
        if (!s.length) continue;
        NSRange bar = [s rangeOfString:@"|"];
        double ts = bar.location != NSNotFound ? [[s substringFromIndex:bar.location + 1] doubleValue] : s.doubleValue;
        if (ts <= 0 || now - ts < 0 || now - ts > gTimeout) continue;
        [out addObject:@{ @"scheme": accStr, @"ts": @(ts) }];
    }
    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [b[@"ts"] compare:a[@"ts"]];   // 新的在前
    }];
    return out;
}

static void xrl_shared_clear_all(void) {
    NSArray *act = xrl_shared_active_owners();
    (void)act;
    // 逐条删除不安全（不知道全部 account），改为对已知 peers 逐个清
    for (NSString *s in gPeerSchemes) {
        NSMutableDictionary *q = xrl_shared_query_for(s);
        SecItemDelete((__bridge CFDictionaryRef)q);
    }
    NSMutableDictionary *q = xrl_shared_query_for(xrl_self_key());
    SecItemDelete((__bridge CFDictionaryRef)q);
}

#pragma mark - ===== pending 状态（跨冷启动持久化） =====

static NSString *xrl_pending_path(void) {
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier] ?: @"unknown";
    return [NSHomeDirectory() stringByAppendingPathComponent:
            [NSString stringWithFormat:@"Documents/qrelay-%@.pending", bid]];
}

// 发起登录：清掉其它实例遗留的 pending，再写自己这一条。
// 这样任何时刻只有「最近点登录」的那个实例会认领 QQ 回调，
// 旧版本单槽位被覆盖 / 旧 pending 抢占的串台问题就没了。
static void xrl_clear_peer_pendings(void) {
    xrl_shared_clear_legacy();
    for (NSString *s in gPeerSchemes) {
        NSMutableDictionary *q = xrl_shared_query_for(s);
        SecItemDelete((__bridge CFDictionaryRef)q);
    }
}

static void xrl_set_pending(void) {
    NSString *t = [NSString stringWithFormat:@"%.0f", [[NSDate date] timeIntervalSince1970]];
    [t writeToFile:xrl_pending_path() atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    if (gSelfScheme.length) {
        xrl_clear_peer_pendings();
        xrl_shared_set([NSString stringWithFormat:@"%@|%@", gSelfScheme, t]);
        xrl_log(@"[OUT] 已认领共享 pending，清掉其它实例的旧记录");
    }
}

static BOOL xrl_pending_active(void) {
    NSString *t = [NSString stringWithContentsOfFile:xrl_pending_path()
                                            encoding:NSUTF8StringEncoding error:NULL];
    if (!t.length) return NO;
    double ts = t.doubleValue;
    double now = [[NSDate date] timeIntervalSince1970];
    double d = now - ts;
    return (d >= 0 && d <= gTimeout);
}

static void xrl_clear_pending(void) {
    [[NSFileManager defaultManager] removeItemAtPath:xrl_pending_path() error:NULL];
    xrl_shared_clear();
}

// 本实例是不是「当前最新的认领者」。
// 光看本地 pending 文件不够：别的实例后来发起登录会清掉我的共享记录，
// 但我本地的文件还在，仍会误认领那个回调。
static BOOL xrl_self_is_latest_owner(void) {
    if (!gSelfScheme.length) return NO;
    NSArray *owners = xrl_shared_active_owners();
    // 共享记录读不到（钥匙串组不可用等）时退回本地 pending 判断，保持旧行为
    if (!owners.count) return YES;
    NSString *top = owners[0][@"scheme"];
    return top.length && [top isEqualToString:gSelfScheme];
}

#pragma mark - ===== base64url =====

static NSString *xrl_b64url_encode(NSString *s) {
    NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
    NSString *b = [d base64EncodedStringWithOptions:0];
    b = [b stringByReplacingOccurrencesOfString:@"+" withString:@"-"];
    b = [b stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    b = [b stringByReplacingOccurrencesOfString:@"=" withString:@""];
    return b;
}

static NSString *xrl_b64url_decode(NSString *s) {
    if (!s.length) return nil;
    NSString *b = [s stringByReplacingOccurrencesOfString:@"-" withString:@"+"];
    b = [b stringByReplacingOccurrencesOfString:@"_" withString:@"/"];
    while (b.length % 4 != 0) b = [b stringByAppendingString:@"="];
    NSData *d = [[NSData alloc] initWithBase64EncodedString:b options:0];
    if (!d) return nil;
    return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
}

#pragma mark - ===== URL / 路由 =====

static NSString *xrl_urlstr(id u) {
    if (!u || u == (id)[NSNull null]) return nil;
    if ([u isKindOfClass:[NSURL class]]) return [(NSURL *)u absoluteString];
    if ([u isKindOfClass:[NSString class]]) return (NSString *)u;
    return [u description];
}

static NSString *xrl_parse_inner(NSURL *u) {
    NSString *q = u.query;
    if (!q.length) return nil;
    for (NSString *pair in [q componentsSeparatedByString:@"&"]) {
        if ([pair hasPrefix:@"u="]) {
            return xrl_b64url_decode([pair substringFromIndex:2]);
        }
    }
    return nil;
}

static BOOL xrl_login_scheme(NSString *scheme) {
    if (!scheme.length || !gLoginSchemes) return NO;
    for (NSString *s in gLoginSchemes) {
        if ([s isEqualToString:scheme]) return YES;
    }
    return NO;
}

static NSString *xrl_forward_url(NSString *original, NSString *peer) {
    if (!peer.length) return nil;
    return [NSString stringWithFormat:@"%@://relay?u=%@", peer, xrl_b64url_encode(original)];
}

// 返回 YES 表示已吞掉（转发），NO 表示交给原实现
static BOOL xrl_route(NSString *urlString, NSString **passString) {
    if (passString) *passString = urlString;
    if (!urlString.length) return NO;

    NSURL *u = [NSURL URLWithString:urlString];
    NSString *scheme = u.scheme.lowercaseString;
    if (!scheme.length) return NO;

    // 1) 收到对端转发来的回调
    if (gSelfScheme.length && [scheme isEqualToString:gSelfScheme]) {
        NSString *inner = xrl_parse_inner(u);
        if (inner.length) {
            xrl_log(@"[RELAY-IN] inner=%@", [inner substringToIndex:MIN(inner.length, (NSUInteger)160)]);
            if (!xrl_pending_active() || !xrl_self_is_latest_owner()) {
                xrl_log(@"[RELAY-IN] 本实例不是当前认领者 -> 丢弃");
                return YES;
            }
            xrl_clear_pending();   // 本实例的等待已结束
            if (passString) *passString = inner;
        } else {
            xrl_log(@"[RELAY-IN] 中转 URL 解码失败：%@", urlString);
        }
        return NO;
    }

    // 2) 不是登录回调的其它 URL
    if (!xrl_login_scheme(scheme)) {
        xrl_log(@"[IN-other] scheme=%@", scheme);
        return NO;
    }

    // 3) 是我自己在等登录结果（且我仍是共享记录里最新的认领者）
    if (xrl_pending_active() && xrl_self_is_latest_owner()) {
        xrl_log(@"[IN] 登录回调 pending=YES -> 本地处理 scheme=%@", scheme);
        xrl_clear_pending();
        return NO;
    }
    if (xrl_pending_active()) {
        xrl_log(@"[IN] 本地有 pending 但已不是最新认领者 -> 按最新认领者转发");
    }

    // 4) 不是我在等 -> 转发给「最近发起且还没处理」的那一个实例
    NSArray *owners = xrl_shared_active_owners();
    NSMutableArray *targets = [NSMutableArray array];
    for (NSDictionary *o in owners) {
        NSString *s = o[@"scheme"];
        if (!s.length) continue;
        if (gSelfScheme.length && [s isEqualToString:gSelfScheme]) continue;
        if (![targets containsObject:s]) [targets addObject:s];
        break;   // 只取最新的一条，避免多个实例同时认领同一个回调
    }
    if (targets.count) {
        xrl_log(@"[IN] 登录回调 pending=NO -> 转发给最近发起者 %@ (scheme=%@)", targets.firstObject, scheme);
        dispatch_async(dispatch_get_main_queue(), ^{
            for (NSString *peer in targets) {
                NSString *fwd = xrl_forward_url(urlString, peer);
                if (!fwd.length) continue;
                NSURL *fu = [NSURL URLWithString:fwd];
                if (!fu) continue;
                [[UIApplication sharedApplication] openURL:fu options:@{}
                                         completionHandler:^(BOOL success) {
                    xrl_log(@"[RELAY] 转发到 %@ success=%d", peer, success);
                }];
            }
        });
        return YES;
    }

    // 没有有效发起者时退回广播（旧行为）
    if (gPeerSchemes.count) {
        xrl_log(@"[IN] 登录回调 pending=NO，无共享发起者 -> 广播到 %@ (scheme=%@)", gPeerSchemes, scheme);
        dispatch_async(dispatch_get_main_queue(), ^{
            for (NSString *peer in gPeerSchemes) {
                NSString *fwd = xrl_forward_url(urlString, peer);
                if (!fwd.length) continue;
                NSURL *fu = [NSURL URLWithString:fwd];
                if (!fu) continue;
                [[UIApplication sharedApplication] openURL:fu options:@{}
                                         completionHandler:^(BOOL success) {
                    xrl_log(@"[RELAY] 转发到 %@ success=%d", peer, success);
                }];
            }
        });
        return YES;
    }

    xrl_log(@"[IN] 登录回调 pending=NO 且未配置 peer -> 本地处理 scheme=%@", scheme);
    return NO;
}

#pragma mark - ===== 方法挂接基础设施 =====

typedef struct {
    Class cls;
    SEL   sel;
    IMP   orig;
} XRLSwap;

static XRLSwap gXRLSwaps[2048];
static int gXRLSwapCount = 0;
static NSMutableSet *gXRLDone = nil;

static BOOL xrl_install(Class target, SEL sel, IMP newImp, int expectedArgs, char expectedRet) {
    if (!target || !sel || !newImp) return NO;
    if (!gXRLDone) gXRLDone = [NSMutableSet set];
    NSString *key = [NSString stringWithFormat:@"%p|%s", (void *)target, sel_getName(sel)];
    if ([gXRLDone containsObject:key]) return NO;

    Method m = class_getInstanceMethod(target, sel);
    if (!m) return NO;

    const char *enc = method_getTypeEncoding(m);
    unsigned int argc = method_getNumberOfArguments(m);
    if ((int)argc != expectedArgs) {
        xrl_log(@"[skip] %s[%s %s] argc=%u != %d",
                class_isMetaClass(target) ? "+" : "-", class_getName(target),
                sel_getName(sel), argc, expectedArgs);
        [gXRLDone addObject:key];
        return NO;
    }
    char rt = enc ? enc[0] : 0;
    if (expectedRet == 'B') {
        if (!(rt == 'B' || rt == 'c' || rt == 'C' || rt == 'b')) {
            xrl_log(@"[skip] %s[%s %s] ret=%c not BOOL",
                    class_isMetaClass(target) ? "+" : "-", class_getName(target),
                    sel_getName(sel), rt);
            [gXRLDone addObject:key];
            return NO;
        }
    } else if (expectedRet == 'v') {
        if (rt != 'v') {
            xrl_log(@"[skip] %s[%s %s] ret=%c not void",
                    class_isMetaClass(target) ? "+" : "-", class_getName(target),
                    sel_getName(sel), rt);
            [gXRLDone addObject:key];
            return NO;
        }
    }

    if (gXRLSwapCount >= (int)(sizeof(gXRLSwaps) / sizeof(gXRLSwaps[0]))) {
        xrl_log(@"[skip] swap table full, not hooking [%s]", sel_getName(sel));
        return NO;
    }

    IMP orig = method_getImplementation(m);
    gXRLSwaps[gXRLSwapCount].cls = target;
    gXRLSwaps[gXRLSwapCount].sel = sel;
    gXRLSwaps[gXRLSwapCount].orig = orig;
    gXRLSwapCount++;
    class_replaceMethod(target, sel, newImp, enc);
    [gXRLDone addObject:key];
    xrl_log(@"[hook] %s[%s %s]",
            class_isMetaClass(target) ? "+" : "-", class_getName(target), sel_getName(sel));
    return YES;
}

static IMP xrl_find_orig(Class cls, SEL sel) {
    for (int i = gXRLSwapCount - 1; i >= 0; i--) {
        if (gXRLSwaps[i].cls == cls && sel_isEqual(gXRLSwaps[i].sel, sel)) {
            return gXRLSwaps[i].orig;
        }
    }
    Class c = class_getSuperclass(cls);
    while (c) {
        for (int i = gXRLSwapCount - 1; i >= 0; i--) {
            if (gXRLSwaps[i].cls == c && sel_isEqual(gXRLSwaps[i].sel, sel)) {
                return gXRLSwaps[i].orig;
            }
        }
        c = class_getSuperclass(c);
    }
    return NULL;
}

#pragma mark - ===== 出站：捕获登录请求 =====

static void xrl_outbound(id url) {
    NSString *s = xrl_urlstr(url);
    if (!s.length) return;
    NSString *low = s.lowercaseString;
    NSURL *u = [NSURL URLWithString:s];
    NSString *scheme = u.scheme.lowercaseString;
    if (scheme.length && gSelfScheme.length && [scheme isEqualToString:gSelfScheme]) return;
    if (scheme.length && [gPeerSchemes containsObject:scheme]) return;
    BOOL webOrQQ = [scheme isEqualToString:@"https"] || [scheme isEqualToString:@"http"] ||
                   [scheme hasPrefix:@"mqq"] || [scheme hasPrefix:@"tencent"];
    if (webOrQQ && [low containsString:@"ssologin"]) {
        xrl_set_pending();
        xrl_log(@"[OUT] pending set url=%@",
                s.length > 180 ? [[s substringToIndex:180] stringByAppendingString:@"..."] : s);
    }
}

static void xrl_wrap_app_openurl_options_out(id self, SEL _cmd, id url, id options, id completion) {
    xrl_outbound(url);
    IMP imp = xrl_find_orig(object_getClass(self), _cmd);
    if (imp) ((void (*)(id, SEL, id, id, id))imp)(self, _cmd, url, options, completion);
}

static BOOL xrl_wrap_app_openurl_out(id self, SEL _cmd, id url) {
    xrl_outbound(url);
    IMP imp = xrl_find_orig(object_getClass(self), _cmd);
    if (!imp) return NO;
    return ((BOOL (*)(id, SEL, id))imp)(self, _cmd, url);
}

#pragma mark - ===== 入站：AppDelegate / SceneDelegate =====

static BOOL xrl_wrap_app_openurl_options(id self, SEL _cmd, id app, id url, id options) {
    NSString *s = xrl_urlstr(url);
    xrl_log(@"[IN] application:openURL:options: %@",
            s.length > 200 ? [[s substringToIndex:200] stringByAppendingString:@"..."] : s);
    NSString *pass = nil;
    BOOL swallow = xrl_route(s, &pass);
    IMP imp = xrl_find_orig(object_getClass(self), _cmd);
    if (swallow) return YES;
    if (!imp) return NO;
    NSURL *pu = [NSURL URLWithString:pass ?: s ?: @""];
    return ((BOOL (*)(id, SEL, id, id, id))imp)(self, _cmd, app, pu, options);
}

static BOOL xrl_wrap_app_openurl_source(id self, SEL _cmd, id app, id url, id source, id annotation) {
    NSString *s = xrl_urlstr(url);
    xrl_log(@"[IN] application:openURL:sourceApplication:annotation: %@",
            s.length > 200 ? [[s substringToIndex:200] stringByAppendingString:@"..."] : s);
    NSString *pass = nil;
    BOOL swallow = xrl_route(s, &pass);
    IMP imp = xrl_find_orig(object_getClass(self), _cmd);
    if (swallow) return YES;
    if (!imp) return NO;
    NSURL *pu = [NSURL URLWithString:pass ?: s ?: @""];
    return ((BOOL (*)(id, SEL, id, id, id, id))imp)(self, _cmd, app, pu, source, annotation);
}

static BOOL xrl_wrap_app_handle_openurl(id self, SEL _cmd, id url) {
    NSString *s = xrl_urlstr(url);
    xrl_log(@"[IN] application:handleOpenURL: %@",
            s.length > 200 ? [[s substringToIndex:200] stringByAppendingString:@"..."] : s);
    NSString *pass = nil;
    BOOL swallow = xrl_route(s, &pass);
    IMP imp = xrl_find_orig(object_getClass(self), _cmd);
    if (swallow) return YES;
    if (!imp) return NO;
    NSURL *pu = [NSURL URLWithString:pass ?: s ?: @""];
    return ((BOOL (*)(id, SEL, id))imp)(self, _cmd, pu);
}

static BOOL xrl_wrap_didfinish(id self, SEL _cmd, id app, id options) {
    id newOpts = options;
    NSString *s = nil;
    if ([options isKindOfClass:[NSDictionary class]]) {
        id v = [(NSDictionary *)options objectForKey:UIApplicationLaunchOptionsURLKey];
        s = xrl_urlstr(v);
    }
    if (s.length) {
        xrl_log(@"[IN] didFinishLaunching launchURL=%@",
                s.length > 200 ? [[s substringToIndex:200] stringByAppendingString:@"..."] : s);
        NSString *pass = nil;
        BOOL swallow = xrl_route(s, &pass);
        if ([options isKindOfClass:[NSDictionary class]]) {
            NSMutableDictionary *m = [(NSDictionary *)options mutableCopy];
            if (swallow) {
                [m removeObjectForKey:UIApplicationLaunchOptionsURLKey];
                [m removeObjectForKey:UIApplicationLaunchOptionsSourceApplicationKey];
            } else if (pass.length && ![pass isEqualToString:s]) {
                [m setObject:[NSURL URLWithString:pass] forKey:UIApplicationLaunchOptionsURLKey];
            }
            newOpts = m;
        }
    }
    IMP imp = xrl_find_orig(object_getClass(self), _cmd);
    if (!imp) return NO;
    return ((BOOL (*)(id, SEL, id, id))imp)(self, _cmd, app, newOpts);
}

#pragma mark - ===== 场景回调（冷启动兜底） =====

static BOOL xrl_url_from_context(id ctx, NSString **outUrl) {
    if (outUrl) *outUrl = nil;
    if (!ctx) return NO;
    id u = nil;
    @try { u = [ctx valueForKey:@"URL"]; } @catch (NSException *e) { (void)e; }
    NSString *s = xrl_urlstr(u);
    if (!s.length) return NO;
    if (outUrl) *outUrl = s;
    return YES;
}

static void xrl_handle_inner_url(NSString *inner) {
    if (!inner.length) return;
    xrl_clear_pending();
    xrl_log(@"[RELAY-IN] 直接交给 SDK: %@",
            inner.length > 200 ? [[inner substringToIndex:200] stringByAppendingString:@"..."] : inner);
    Class wg = objc_getClass("WGInterface");
    NSURL *iu = [NSURL URLWithString:inner];
    if (wg) {
        SEL sel = NSSelectorFromString(@"HandleOpenURL:");
        Method m = class_getClassMethod(wg, sel);
        if (m) {
            IMP imp = method_getImplementation(m);
            ((BOOL (*)(id, SEL, id))imp)((id)wg, sel, iu);
            return;
        }
    }
    Class to = objc_getClass("TencentOAuth");
    if (to) {
        SEL sel = NSSelectorFromString(@"HandleOpenURL:");
        Method m = class_getClassMethod(to, sel);
        if (m) {
            IMP imp = method_getImplementation(m);
            ((BOOL (*)(id, SEL, id))imp)((id)to, sel, iu);
        }
    }
}

static void xrl_wrap_scene_openurl_contexts(id self, SEL _cmd, id scene, id contexts) {
    NSMutableSet *kept = [NSMutableSet set];
    NSString *inner = nil;
    if ([contexts isKindOfClass:[NSSet class]]) {
        for (id ctx in (NSSet *)contexts) {
            NSString *us = nil;
            if (xrl_url_from_context(ctx, &us)) {
                NSURL *u = [NSURL URLWithString:us];
                NSString *scheme = u.scheme.lowercaseString;
                if (gSelfScheme.length && [scheme isEqualToString:gSelfScheme]) {
                    NSString *in = xrl_parse_inner(u);
                    if (in.length) { inner = in; }
                    else { [kept addObject:ctx]; }
                    continue;
                }
            }
            if (ctx) [kept addObject:ctx];
        }
    }
    xrl_log(@"[IN] scene:openURLContexts: kept=%lu inner=%d",
            (unsigned long)kept.count, inner != nil);
    IMP imp = xrl_find_orig(object_getClass(self), _cmd);
    if (imp) ((void (*)(id, SEL, id, id))imp)(self, _cmd, scene, kept);
    if (inner.length) {
        dispatch_async(dispatch_get_main_queue(), ^{ xrl_handle_inner_url(inner); });
    }
}

static void xrl_wrap_scene_willconnect(id self, SEL _cmd, id scene, id session, id options) {
    id newOpts = options;
    NSString *inner = nil;
    if ([options isKindOfClass:[NSDictionary class]]) {
        NSDictionary *o = (NSDictionary *)options;
        id ctxs = o[@"UISceneOpenURLContextsKey"];
        if (!ctxs) ctxs = o[@"UIApplicationSceneOpenURLContextsKey"];
        if ([ctxs isKindOfClass:[NSSet class]]) {
            NSMutableSet *kept = [NSMutableSet set];
            for (id ctx in (NSSet *)ctxs) {
                NSString *us = nil;
                if (xrl_url_from_context(ctx, &us)) {
                    NSURL *u = [NSURL URLWithString:us];
                    NSString *scheme = u.scheme.lowercaseString;
                    if (gSelfScheme.length && [scheme isEqualToString:gSelfScheme]) {
                        NSString *in = xrl_parse_inner(u);
                        if (in.length) { inner = in; continue; }
                    }
                }
                if (ctx) [kept addObject:ctx];
            }
            if (inner.length) {
                NSMutableDictionary *m = [o mutableCopy];
                NSString *key = o[@"UISceneOpenURLContextsKey"] ? @"UISceneOpenURLContextsKey"
                                                                : @"UIApplicationSceneOpenURLContextsKey";
                [m setObject:kept forKey:key];
                newOpts = m;
            }
        }
    }
    xrl_log(@"[IN] scene:willConnectToSession:options: inner=%d", inner != nil);
    IMP imp = xrl_find_orig(object_getClass(self), _cmd);
    if (imp) ((void (*)(id, SEL, id, id, id))imp)(self, _cmd, scene, session, newOpts);
    if (inner.length) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ xrl_handle_inner_url(inner); });
    }
}

#pragma mark - ===== 代理类发现与挂接 =====

static void xrl_hook_delegate_class(Class cls) {
    if (!cls) return;
    xrl_install(cls, NSSelectorFromString(@"application:openURL:options:"),
                (IMP)xrl_wrap_app_openurl_options, 5, 'B');
    xrl_install(cls, NSSelectorFromString(@"application:openURL:sourceApplication:annotation:"),
                (IMP)xrl_wrap_app_openurl_source, 6, 'B');
    xrl_install(cls, NSSelectorFromString(@"application:handleOpenURL:"),
                (IMP)xrl_wrap_app_handle_openurl, 3, 'B');
    xrl_install(cls, NSSelectorFromString(@"application:didFinishLaunchingWithOptions:"),
                (IMP)xrl_wrap_didfinish, 4, 'B');
    xrl_install(cls, NSSelectorFromString(@"scene:openURLContexts:"),
                (IMP)xrl_wrap_scene_openurl_contexts, 4, 'v');
    xrl_install(cls, NSSelectorFromString(@"scene:willConnectToSession:options:"),
                (IMP)xrl_wrap_scene_willconnect, 5, 'v');
}

static void xrl_wrap_set_delegate(id self, SEL _cmd, id delegate) {
    if (delegate) xrl_hook_delegate_class(object_getClass(delegate));
    IMP imp = xrl_find_orig(object_getClass(self), _cmd);
    if (imp) ((void (*)(id, SEL, id))imp)(self, _cmd, delegate);
}

static void xrl_rescan(void) {
    UIApplication *app = [UIApplication sharedApplication];
    if (!app) return;
    if (app.delegate) xrl_hook_delegate_class(object_getClass(app.delegate));
    for (UIScene *scene in app.connectedScenes) {
        if (scene.delegate) xrl_hook_delegate_class(object_getClass(scene.delegate));
    }
}

#pragma mark - ===== 启动 =====

static void xrl_ready(void) {
    if (!gXRLDone) gXRLDone = [NSMutableSet set];

    xrl_log(@"================ QRelay start ================");
    NSString *cid = xrl_container_id();
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
    xrl_log(@"[conf] bundle=%@ containerId=%@", bid ?: @"(nil)", cid ?: @"(nil)");
    if (cid.length && bid.length && ![cid isEqualToString:bid]) {
        xrl_log(@"[conf] !!! 数据容器(%@) 与 bundleId(%@) 不一致：本实例与其它实例共用沙盒，"
                    @"多开会互相抢登录态", cid, bid);
    }
    xrl_load_config();
    xrl_install_keychain_hooks();

    Class appCls = objc_getClass("UIApplication");
    if (!appCls) {
        xrl_log(@"[!] UIApplication class not found");
        return;
    }
    xrl_install(appCls, NSSelectorFromString(@"setDelegate:"),
                (IMP)xrl_wrap_set_delegate, 3, 'v');
    xrl_install(appCls, NSSelectorFromString(@"openURL:options:completionHandler:"),
                (IMP)xrl_wrap_app_openurl_options_out, 5, 'v');
    xrl_install(appCls, NSSelectorFromString(@"openURL:"),
                (IMP)xrl_wrap_app_openurl_out, 3, 'B');
    xrl_install(appCls, NSSelectorFromString(@"_openURL:"),
                (IMP)xrl_wrap_app_openurl_out, 3, 'B');

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserverForName:UIApplicationDidFinishLaunchingNotification
                    object:nil queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        (void)note;
        xrl_log(@"[note] did finish launching");
        xrl_rescan();
    }];
    [nc addObserverForName:UIApplicationDidBecomeActiveNotification
                    object:nil queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        (void)note;
        xrl_log(@"[note] did become active");
        xrl_load_config();
        xrl_rescan();
    }];
    [nc addObserverForName:UIApplicationWillEnterForegroundNotification
                    object:nil queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        (void)note;
        xrl_log(@"[note] will enter foreground");
        xrl_rescan();
    }];
    [nc addObserverForName:UISceneDidActivateNotification
                    object:nil queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        (void)note;
        xrl_log(@"[note] scene did activate");
        xrl_rescan();
    }];

    double delays[] = {0.3, 1.0, 2.0, 3.0, 5.0, 8.0, 12.0, 20.0, 30.0};
    for (size_t i = 0; i < sizeof(delays) / sizeof(delays[0]); i++) {
        double d = delays[i];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            xrl_rescan();
        });
    }
    for (int i = 1; i <= 12; i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(i * 5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            xrl_rescan();
        });
    }
}

__attribute__((constructor)) static void xrl_init(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            xrl_ready();
        } @catch (NSException *e) {
            xrl_log(@"[!] init exception: %@", [e reason]);
        }
    });
}
