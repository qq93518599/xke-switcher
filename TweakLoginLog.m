//
//  TweakLoginLog.m — 多开 QQ 登录回调探针（只读日志，不改变登录行为）
//  日志路径：App 沙盒 Documents/qlog.log
//
//  目的：
//   1. 抓取副本 App 拉起 QQ 时发出的完整 URL（看是否带可自定义的回调参数）
//   2. 抓取回调进入本 App 时的完整 URL、来源 Bundle ID
//   3. 抓取 QQ SDK / MSDK 内部的 handleOpenURL 入口
//   4. 启动时输出自身 URL Schemes / 钥匙串组，便于核对隔离情况
//
//  本文件不修改任何登录逻辑，不拦截、不改写 URL，只记录后调用原实现。
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <ctype.h>

#pragma mark - ===== 日志输出 =====

static NSString *xql_log_path(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/qlog.log"];
}

static void xql_write(NSString *s) {
    NSString *p = xql_log_path();
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:p]) {
        [fm createFileAtPath:p contents:nil attributes:nil];
    }
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:p];
    if (!fh) return;
    @try {
        [fh seekToEndOfFile];
        [fh writeData:[s dataUsingEncoding:NSUTF8StringEncoding]];
    } @catch (NSException *e) {
        (void)e;
    }
    [fh closeFile];
}

static void xql_log(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSString *line = [NSString stringWithFormat:@"[%12.3f] %@\n",
                      CFAbsoluteTimeGetCurrent(), msg];
    xql_write(line);
    NSLog(@"[QLog] %@", msg);
}

static void xql_stack(int maxFrames) {
    NSArray *syms = [NSThread callStackSymbols];
    NSUInteger n = MIN((NSUInteger)maxFrames + 2, syms.count);
    for (NSUInteger i = 2; i < n; i++) {
        xql_log(@"    at %@", syms[i]);
    }
}

static const char *xql_classname(id obj) {
    if (object_isClass(obj)) return class_getName((Class)obj);
    Class c = object_getClass(obj);
    return c ? class_getName(c) : "?";
}

static NSString *xql_urlstr(id u) {
    if (u == nil || u == (id)[NSNull null]) return @"(nil)";
    if ([u isKindOfClass:[NSURL class]]) return [(NSURL *)u absoluteString];
    if ([u isKindOfClass:[NSString class]]) return (NSString *)u;
    return [u description];
}

#pragma mark - ===== 方法交换记录 =====

typedef struct {
    Class  cls;
    SEL    sel;
    IMP    orig;
} XQLSwap;

static XQLSwap gXQLSwaps[2048];
static int gXQLSwapCount = 0;
static NSMutableSet *gXQLDone = nil;

static BOOL xql_install(Class target, SEL sel, IMP newImp, int expectedArgs, char expectedRet) {
    if (!target || !sel || !newImp) return NO;
    if (!gXQLDone) gXQLDone = [NSMutableSet set];
    NSString *key = [NSString stringWithFormat:@"%p|%s", (void *)target, sel_getName(sel)];
    if ([gXQLDone containsObject:key]) return NO;

    Method m = class_getInstanceMethod(target, sel);
    if (!m) return NO;

    if (gXQLSwapCount >= (int)(sizeof(gXQLSwaps) / sizeof(gXQLSwaps[0]))) {
        xql_log(@"[skip] swap table full, not hooking [%s]", sel_getName(sel));
        return NO;
    }

    // 检查已知选择器的参数个数/返回类型，避免误伤无关类
    const char *enc = method_getTypeEncoding(m);
    unsigned int argc = method_getNumberOfArguments(m);
    if ((int)argc != expectedArgs) {
        xql_log(@"[skip] %s[%s %s] argc=%u != %d",
                class_isMetaClass(target) ? "+" : "-", class_getName(target),
                sel_getName(sel), argc, expectedArgs);
        [gXQLDone addObject:key];
        return NO;
    }
    char rt = enc ? enc[0] : 0;
    if (expectedRet == 'B') {
        if (!(rt == 'B' || rt == 'c' || rt == 'C' || rt == 'b')) {
            xql_log(@"[skip] %s[%s %s] ret=%c not BOOL",
                    class_isMetaClass(target) ? "+" : "-", class_getName(target),
                    sel_getName(sel), rt);
            [gXQLDone addObject:key];
            return NO;
        }
    } else if (expectedRet == 'v') {
        if (rt != 'v') {
            xql_log(@"[skip] %s[%s %s] ret=%c not void",
                    class_isMetaClass(target) ? "+" : "-", class_getName(target),
                    sel_getName(sel), rt);
            [gXQLDone addObject:key];
            return NO;
        }
    }

    IMP orig = method_getImplementation(m);
    gXQLSwaps[gXQLSwapCount].cls = target;
    gXQLSwaps[gXQLSwapCount].sel = sel;
    gXQLSwaps[gXQLSwapCount].orig = orig;
    gXQLSwapCount++;
    class_replaceMethod(target, sel, newImp, enc);
    [gXQLDone addObject:key];
    xql_log(@"[hook] %s[%s %s]",
            class_isMetaClass(target) ? "+" : "-", class_getName(target), sel_getName(sel));
    return YES;
}

static IMP xql_find_orig(Class cls, SEL sel) {
    for (int i = gXQLSwapCount - 1; i >= 0; i--) {
        if (gXQLSwaps[i].cls == cls && sel_isEqual(gXQLSwaps[i].sel, sel)) {
            return gXQLSwaps[i].orig;
        }
    }
    Class c = class_getSuperclass(cls);
    while (c) {
        for (int i = gXQLSwapCount - 1; i >= 0; i--) {
            if (gXQLSwaps[i].cls == c && sel_isEqual(gXQLSwaps[i].sel, sel)) {
                return gXQLSwaps[i].orig;
            }
        }
        c = class_getSuperclass(c);
    }
    return NULL;
}

#pragma mark - ===== 出站：拉起 QQ =====

static void xql_wrap_openurl_options(id self, SEL _cmd, id url, id options, id completion) {
    xql_log(@"[OUT] openURL:options: url=%@ options=%@", xql_urlstr(url), options);
    xql_stack(8);
    IMP imp = xql_find_orig(object_getClass(self), _cmd);
    if (imp) {
        ((void (*)(id, SEL, id, id, id))imp)(self, _cmd, url, options, completion);
    }
}

static BOOL xql_wrap_openurl(id self, SEL _cmd, id url) {
    xql_log(@"[OUT] openURL: url=%@", xql_urlstr(url));
    xql_stack(8);
    IMP imp = xql_find_orig(object_getClass(self), _cmd);
    if (!imp) return NO;
    return ((BOOL (*)(id, SEL, id))imp)(self, _cmd, url);
}

#pragma mark - ===== 入站：回调进入本 App =====

static BOOL xql_wrap_app_openurl_options(id self, SEL _cmd, id app, id url, id options) {
    id src = nil;
    if ([options isKindOfClass:[NSDictionary class]]) {
        src = [(NSDictionary *)options objectForKey:@"UIApplicationOpenURLOptionsSourceApplicationKey"];
    }
    xql_log(@"[IN] application:openURL:options: url=%@ source=%@ options=%@",
            xql_urlstr(url), src, options);
    xql_stack(8);
    IMP imp = xql_find_orig(object_getClass(self), _cmd);
    if (!imp) return NO;
    return ((BOOL (*)(id, SEL, id, id, id))imp)(self, _cmd, app, url, options);
}

static BOOL xql_wrap_app_openurl_source(id self, SEL _cmd, id app, id url, id source, id annotation) {
    xql_log(@"[IN] application:openURL:sourceApplication:annotation: url=%@ source=%@ annotation=%@",
            xql_urlstr(url), source, annotation);
    xql_stack(8);
    IMP imp = xql_find_orig(object_getClass(self), _cmd);
    if (!imp) return NO;
    return ((BOOL (*)(id, SEL, id, id, id, id))imp)(self, _cmd, app, url, source, annotation);
}

static BOOL xql_wrap_app_handle_openurl(id self, SEL _cmd, id url) {
    xql_log(@"[IN] application:handleOpenURL: url=%@", xql_urlstr(url));
    xql_stack(8);
    IMP imp = xql_find_orig(object_getClass(self), _cmd);
    if (!imp) return NO;
    return ((BOOL (*)(id, SEL, id))imp)(self, _cmd, url);
}

static BOOL xql_wrap_didfinish(id self, SEL _cmd, id app, id options) {
    id launchURL = nil;
    if ([options isKindOfClass:[NSDictionary class]]) {
        launchURL = [(NSDictionary *)options objectForKey:@"UIApplicationLaunchOptionsURLKey"];
    }
    xql_log(@"[IN] didFinishLaunchingWithOptions: launchURL=%@ options=%@", xql_urlstr(launchURL), options);
    IMP imp = xql_find_orig(object_getClass(self), _cmd);
    if (!imp) return NO;
    return ((BOOL (*)(id, SEL, id, id))imp)(self, _cmd, app, options);
}

static void xql_log_contexts(id contexts) {
    if (![contexts isKindOfClass:[NSSet class]]) {
        xql_log(@"    contexts(not set)=%@", contexts);
        return;
    }
    for (id ctx in (NSSet *)contexts) {
        id url = nil, opts = nil, src = nil, ann = nil;
        @try {
            url = [ctx valueForKey:@"URL"];
            opts = [ctx valueForKey:@"options"];
            src = [opts valueForKey:@"sourceApplication"];
            ann = [opts valueForKey:@"annotation"];
        } @catch (NSException *e) {
            (void)e;
        }
        xql_log(@"    context url=%@ source=%@ annotation=%@ options=%@",
                xql_urlstr(url), src, ann, opts);
    }
}

static void xql_wrap_scene_openurl_contexts(id self, SEL _cmd, id scene, id contexts) {
    xql_log(@"[IN] scene:openURLContexts:");
    xql_log_contexts(contexts);
    xql_stack(8);
    IMP imp = xql_find_orig(object_getClass(self), _cmd);
    if (imp) {
        ((void (*)(id, SEL, id, id))imp)(self, _cmd, scene, contexts);
    }
}

static void xql_wrap_scene_willconnect(id self, SEL _cmd, id scene, id session, id options) {
    xql_log(@"[IN] scene:willConnectToSession:options:");
    if ([options isKindOfClass:[NSDictionary class]]) {
        NSDictionary *o = (NSDictionary *)options;
        xql_log(@"    options keys=%@", [o allKeys]);
        id ctxs = o[@"UISceneOpenURLContextsKey"];
        if (!ctxs) ctxs = o[@"UIApplicationSceneOpenURLContextsKey"];
        if (ctxs) xql_log_contexts(ctxs);
    }
    IMP imp = xql_find_orig(object_getClass(self), _cmd);
    if (imp) {
        ((void (*)(id, SEL, id, id, id))imp)(self, _cmd, scene, session, options);
    }
}

#pragma mark - ===== SDK 内部 handleOpenURL =====

static BOOL xql_wrap_handle(id self, SEL _cmd, id arg) {
    xql_log(@"[SDK] %s[%s %s] arg=%@",
            object_isClass(self) ? "+" : "-", xql_classname(self), sel_getName(_cmd),
            xql_urlstr(arg));
    xql_stack(6);
    IMP imp = xql_find_orig(object_getClass(self), _cmd);
    if (!imp) return NO;
    return ((BOOL (*)(id, SEL, id))imp)(self, _cmd, arg);
}

static BOOL xql_sel_is_handle(SEL sel) {
    const char *n = sel ? sel_getName(sel) : NULL;
    if (!n) return NO;
    char lower[256];
    size_t len = strlen(n);
    if (len >= sizeof(lower)) len = sizeof(lower) - 1;
    for (size_t i = 0; i < len; i++) lower[i] = (char)tolower((unsigned char)n[i]);
    lower[len] = 0;
    return strstr(lower, "handleopenurl") != NULL;
}

static void xql_scan_classes(void) {
    int n = objc_getClassList(NULL, 0);
    if (n <= 0) return;
    Class *classes = (Class *)malloc(sizeof(Class) * (size_t)n);
    if (!classes) return;
    int m = objc_getClassList(classes, n);
    for (int i = 0; i < m; i++) {
        Class cls = classes[i];
        if (!cls) continue;

        unsigned int cnt = 0;
        Method *ms = class_copyMethodList(cls, &cnt);
        if (ms) {
            for (unsigned int j = 0; j < cnt; j++) {
                SEL sel = method_getName(ms[j]);
                if (xql_sel_is_handle(sel)) {
                    xql_install(cls, sel, (IMP)xql_wrap_handle, 3, 'B');
                }
            }
            free(ms);
        }

        Class meta = object_getClass((id)cls);
        if (meta) {
            cnt = 0;
            ms = class_copyMethodList(meta, &cnt);
            if (ms) {
                for (unsigned int j = 0; j < cnt; j++) {
                    SEL sel = method_getName(ms[j]);
                    if (xql_sel_is_handle(sel)) {
                        xql_install(meta, sel, (IMP)xql_wrap_handle, 3, 'B');
                    }
                }
                free(ms);
            }
        }
    }
    free(classes);
    xql_log(@"[scan] classes done, swaps=%d", gXQLSwapCount);
}

#pragma mark - ===== 代理类挂载 =====

static void xql_hook_delegate_class(Class cls) {
    if (!cls) return;
    xql_install(cls, NSSelectorFromString(@"application:openURL:options:"),
                (IMP)xql_wrap_app_openurl_options, 5, 'B');
    xql_install(cls, NSSelectorFromString(@"application:openURL:sourceApplication:annotation:"),
                (IMP)xql_wrap_app_openurl_source, 6, 'B');
    xql_install(cls, NSSelectorFromString(@"application:handleOpenURL:"),
                (IMP)xql_wrap_app_handle_openurl, 3, 'B');
    xql_install(cls, NSSelectorFromString(@"application:didFinishLaunchingWithOptions:"),
                (IMP)xql_wrap_didfinish, 4, 'B');
    xql_install(cls, NSSelectorFromString(@"scene:openURLContexts:"),
                (IMP)xql_wrap_scene_openurl_contexts, 4, 'v');
    xql_install(cls, NSSelectorFromString(@"scene:willConnectToSession:options:"),
                (IMP)xql_wrap_scene_willconnect, 5, 'v');
}

static void xql_wrap_set_delegate(id self, SEL _cmd, id delegate) {
    if (delegate) {
        Class dcls = object_getClass(delegate);
        xql_hook_delegate_class(dcls);
    }
    IMP imp = xql_find_orig(object_getClass(self), _cmd);
    if (imp) {
        ((void (*)(id, SEL, id))imp)(self, _cmd, delegate);
    }
}

static void xql_rescan(void) {
    UIApplication *app = [UIApplication sharedApplication];
    if (!app) return;
    id del = app.delegate;
    if (del) xql_hook_delegate_class(object_getClass(del));
    for (UIScene *scene in app.connectedScenes) {
        id sdel = scene.delegate;
        if (sdel) xql_hook_delegate_class(object_getClass(sdel));
    }
}

#pragma mark - ===== 启动 =====

static void xql_print_bundle(void) {
    NSBundle *b = [NSBundle mainBundle];
    NSDictionary *info = [b infoDictionary];
    xql_log(@"================ QLogProbe start ================");
    xql_log(@"bundleId = %@", [b bundleIdentifier]);
    xql_log(@"bundlePath = %@", [b bundlePath]);
    xql_log(@"home = %@", NSHomeDirectory());
    xql_log(@"CFBundleURLTypes = %@", info[@"CFBundleURLTypes"]);
    xql_log(@"LSApplicationQueriesSchemes = %@", info[@"LSApplicationQueriesSchemes"]);
    xql_log(@"keychain-access-groups (entitlements, if readable) = (see system)");
}

static void xql_install_application_hooks(void) {
    Class appCls = objc_getClass("UIApplication");
    if (!appCls) {
        xql_log(@"[!] UIApplication class not found");
        return;
    }
    xql_install(appCls, NSSelectorFromString(@"setDelegate:"),
                (IMP)xql_wrap_set_delegate, 3, 'v');
    xql_install(appCls, NSSelectorFromString(@"openURL:options:completionHandler:"),
                (IMP)xql_wrap_openurl_options, 5, 'v');
    xql_install(appCls, NSSelectorFromString(@"openURL:"),
                (IMP)xql_wrap_openurl, 3, 'B');
    xql_install(appCls, NSSelectorFromString(@"_openURL:"),
                (IMP)xql_wrap_openurl, 3, 'B');
}

static void xql_ready(void) {
    if (!gXQLDone) gXQLDone = [NSMutableSet set];
    xql_print_bundle();
    xql_install_application_hooks();

    [[NSNotificationCenter defaultCenter]
        addObserverForName:UIApplicationDidBecomeActiveNotification
                    object:nil queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
                    (void)note;
                    xql_log(@"[note] app did become active");
                    xql_rescan();
                }];
    [[NSNotificationCenter defaultCenter]
        addObserverForName:UIApplicationWillEnterForegroundNotification
                    object:nil queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
                    (void)note;
                    xql_log(@"[note] app will enter foreground");
                    xql_rescan();
                }];
    [[NSNotificationCenter defaultCenter]
        addObserverForName:UISceneDidActivateNotification
                    object:nil queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
                    (void)note;
                    xql_log(@"[note] scene did activate");
                    xql_rescan();
                }];

    double delays[] = {0.3, 1.0, 2.0, 3.0, 5.0, 8.0, 12.0, 20.0, 30.0};
    for (size_t i = 0; i < sizeof(delays) / sizeof(delays[0]); i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delays[i] * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            xql_rescan();
            if (delays[i] == 1.0 || delays[i] == 5.0 || delays[i] == 12.0) {
                xql_scan_classes();
            }
        });
    }

    for (int i = 1; i <= 12; i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(i * 5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            xql_rescan();
        });
    }
}

__attribute__((constructor)) static void xql_init(void) {
    // 先挂 didFinishLaunching 通知，尽量赶上 delegate 初始化
    @try {
        [[NSNotificationCenter defaultCenter]
            addObserverForName:UIApplicationDidFinishLaunchingNotification
                        object:nil queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) {
                        (void)note;
                        xql_log(@"[note] did finish launching");
                        xql_rescan();
                        xql_scan_classes();
                    }];
    } @catch (NSException *e) {
        (void)e;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            xql_ready();
        } @catch (NSException *e) {
            xql_log(@"[!] init exception: %@", [e reason]);
        }
    });
}
