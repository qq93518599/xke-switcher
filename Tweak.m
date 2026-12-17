//
//  XKEProbe v2 — 指尖江湖 iOS 注入探测 + 悬浮窗（修复交互 + 日志 + 屏显结果）
//  ============================================================================
//  v2 修复：
//   1) 日志不再写死 /tmp（沙盒写不进去）：改 NSTemporaryDirectory() + Documents + /tmp 三路径兜底
//   2) UIWindow 用 [initWithWindowScene:]（iOS 13+），修复"悬浮窗显示但按不动"
//   3) 探测结果直接显示在悬浮窗状态栏 + 「日志」按钮弹窗查看，不再依赖找文件
//   4) 点按钮有即时视觉反馈（按钮变✓），确认触摸已送达
//
//  注入方式：TrollFools / 巨魔 dylib 注入工具，注入到「指尖江湖」。
//

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <stdarg.h>
#import <string.h>

#pragma mark - ===== 配置：三个侠客（先留空，探测版不切人） =====
static const char *XKEHeroIDs[3]   = { "", "", "" };
static const char *XKEHeroNames[3] = { "侠客1", "侠客2", "侠客3" };

#pragma mark - ===== 日志（多路径兜底 + 内存缓冲） =====
static NSMutableString *xkeLogBuffer = nil;
static UILabel *xkeStatusLabel = nil;

static void XKELog(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (!xkeLogBuffer) xkeLogBuffer = [NSMutableString string];
    [xkeLogBuffer appendFormat:@"%@\n", s];

    NSArray *paths = @[
        [NSTemporaryDirectory() stringByAppendingPathComponent:@"xke_switcher.log"],
        [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/xke_switcher.log"],
        @"/tmp/xke_switcher.log"
    ];
    for (NSString *p in paths) {
        FILE *f = fopen([p fileSystemRepresentation], "a");
        if (f) { fprintf(f, "%s\n", [s UTF8String]); fclose(f); }
    }
    NSLog(@"[XKE] %@", s);
}

static void XKESetStatus(NSString *s) {
    if (xkeStatusLabel) xkeStatusLabel.text = s;
}

#pragma mark - ===== 安全符号探测 =====
static NSString *XKEProbe(void) {
    XKELog(@"========== XKE v2 探测开始 ==========");
    XKELog(@"iOS=%@ 机型=%@ bundle=%@ 版本=%@",
           [UIDevice currentDevice].systemVersion,
           [UIDevice currentDevice].model,
           [NSBundle mainBundle].bundleIdentifier,
           [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"]);

    int n = _dyld_image_count();
    XKELog(@"已加载镜像总数=%d", n);
    for (int i = 0; i < n; i++) {
        const char *p = _dyld_get_image_name(i);
        if (!p) continue;
        NSString *ns = [NSString stringWithUTF8String:p];
        if ([ns rangeOfString:@"lua" options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [ns rangeOfString:@"il2cpp" options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [ns rangeOfString:@"jx3" options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [ns rangeOfString:@"slua" options:NSCaseInsensitiveSearch].location != NSNotFound ||
            i == 0) {
            XKELog(@"IMAGE[%d] %@ slide=0x%lx", i, [ns lastPathComponent],
                   (unsigned long)_dyld_get_image_vmaddr_slide(i));
        }
    }

    const char *syms[] = {
        "lua_gettop", "lua_settop", "luaL_loadstring", "lua_pcallk", "lua_tolstring",
        "lua_pushstring", "lua_pushcclosure", "lua_pushinteger", "lua_call",
        "il2cpp_domain_get", "il2cpp_domain_get_assemblies", "il2cpp_assembly_get_image",
        "il2cpp_image_get_class_count", "il2cpp_image_get_class", "il2cpp_class_get_name",
        "il2cpp_class_get_fields", "il2cpp_field_get_name", "il2cpp_field_get_offset",
        "il2cpp_field_get_value_object", "il2cpp_class_get_method_from_name",
        "il2cpp_runtime_invoke", "il2cpp_string_new", "il2cpp_thread_attach",
        "il2cpp_object_get_class", "il2cpp_object_unbox",
        NULL
    };
    int okCount = 0;
    BOOL luaOK = NO, il2cppOK = NO;
    for (int i = 0; syms[i] != NULL; i++) {
        void *p = dlsym(RTLD_DEFAULT, syms[i]);
        void *found = p;
        if (!found) {
            for (int j = 0; j < n && !found; j++) {
                const char *path = _dyld_get_image_name(j);
                if (!path) continue;
                void *h = dlopen(path, RTLD_LAZY | RTLD_NOLOAD);
                if (!h) continue;
                found = dlsym(h, syms[i]);
                dlclose(h);
            }
        }
        if (found) {
            okCount++;
            XKELog(@"SYM OK       %-42s = %p", syms[i], found);
            if (strstr(syms[i], "lua")) luaOK = YES;
            if (strstr(syms[i], "il2cpp")) il2cppOK = YES;
        } else {
            XKELog(@"SYM MISSING  %-42s", syms[i]);
        }
    }
    XKELog(@"========== XKE 探测结束 命中=%d ==========", okCount);

    NSString *summary = [NSString stringWithFormat:@"镜像%d 符号%d\nlua:%@ il2cpp:%@\n点按钮看反馈·日志按钮看详情",
                         n, okCount, luaOK ? @"OK" : @"无", il2cppOK ? @"OK" : @"无"];
    XKELog(@"屏显摘要: %@", summary);
    return summary;
}

#pragma mark - ===== UI =====
static UIWindow *xkeWindow = nil;

@interface XKEDragView : UIView
@end
@implementation XKEDragView
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    UITouch *t = [touches anyObject];
    CGPoint p = [t locationInView:[self superview]];
    CGPoint prev = [t previousLocationInView:[self superview]];
    CGPoint d = CGPointMake(p.x - prev.x, p.y - prev.y);
    [xkeWindow setCenter:CGPointMake(xkeWindow.center.x + d.x, xkeWindow.center.y + d.y)];
}
@end

@interface XKEButton : UIButton
@property (nonatomic, assign) int slot;
- (void)xkeTap:(id)sender;
@end
@implementation XKEButton
- (void)xkeTap:(id)sender {
    const char *hid = XKEHeroIDs[self.slot];
    NSString *msg;
    if (!hid || !*hid) {
        msg = [NSString stringWithFormat:@"侠客%d 未配ID(探测版只测UI)", self.slot + 1];
    } else {
        msg = [NSString stringWithFormat:@"将切侠客%d ID=%s", self.slot + 1, hid];
    }
    XKELog(@"[点击] slot=%d %@", self.slot + 1, msg);
    [self setTitle:@"✓ 已点到" forState:UIControlStateNormal];
    XKESetStatus(msg);
    __weak XKEButton *w = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [w setTitle:[NSString stringWithUTF8String:XKEHeroNames[w.slot]] forState:UIControlStateNormal];
    });
}
@end

@interface XKEHelper : NSObject
- (void)showLog;
@end
@implementation XKEHelper
- (void)showLog {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"XKE 探测日志"
                                                               message:(xkeLogBuffer ?: @"(空)")
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleDefault handler:nil]];
    UIViewController *top = [xkeWindow rootViewController];
    while ([top presentedViewController]) top = [top presentedViewController];
    if (top) [top presentViewController:ac animated:YES completion:nil];
}
@end

static XKEHelper *xkeHelper = nil;

static void XKEBuildFloatingUI(void) {
    if (xkeWindow) return;
    if (!xkeHelper) xkeHelper = [[XKEHelper alloc] init];

    // ★ iOS 13+ 必须关联 UIWindowScene，否则"显示但按不动"
    UIWindowScene *scene = nil;
    if (@available(iOS 13.0, *)) {
        NSSet *scenes = [[UIApplication sharedApplication] connectedScenes];
        for (UIScene *s in scenes) {
            if ([s isKindOfClass:[UIWindowScene class]]) { scene = (UIWindowScene *)s; break; }
        }
    }
    if (scene) {
        xkeWindow = [[UIWindow alloc] initWithWindowScene:scene];
    } else {
        xkeWindow = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 0, 0)];
    }
    [xkeWindow setFrame:CGRectMake(10, 100, 190, 250)];
    [xkeWindow setWindowLevel:UIWindowLevelAlert + 500];
    [xkeWindow setBackgroundColor:[UIColor clearColor]];
    [xkeWindow setHidden:NO];
    [xkeWindow setUserInteractionEnabled:YES];

    UIViewController *vc = [[UIViewController alloc] init];
    [vc.view setBackgroundColor:[UIColor clearColor]];
    [xkeWindow setRootViewController:vc];

    UIView *panel = [[UIView alloc] initWithFrame:[xkeWindow bounds]];
    [panel setBackgroundColor:[UIColor colorWithWhite:0.0 alpha:0.78]];
    [[panel layer] setCornerRadius:10];
    [[panel layer] setBorderColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1].CGColor];
    [[panel layer] setBorderWidth:1.5];
    [panel setUserInteractionEnabled:YES];
    [[vc view] addSubview:panel];

    XKEDragView *drag = [[XKEDragView alloc] initWithFrame:CGRectMake(0, 0, 190, 34)];
    [drag setBackgroundColor:[UIColor colorWithRed:0.15 green:0.16 blue:0.2 alpha:1]];
    [panel addSubview:drag];
    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 190, 34)];
    [title setText:@"XKE v2 侠客切换"];
    [title setTextColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1]];
    [title setFont:[UIFont boldSystemFontOfSize:13]];
    [title setTextAlignment:NSTextAlignmentCenter];
    [drag addSubview:title];

    for (int i = 0; i < 3; i++) {
        XKEButton *b = [XKEButton buttonWithType:UIButtonTypeSystem];
        [b setFrame:CGRectMake(10, 42 + i * 48, 170, 40)];
        [b setSlot:i];
        [b setTitle:[NSString stringWithUTF8String:XKEHeroNames[i]] forState:UIControlStateNormal];
        [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [b setBackgroundColor:[UIColor colorWithRed:0.12 green:0.45 blue:0.78 alpha:1]];
        [[b layer] setCornerRadius:8];
        [b addTarget:b action:@selector(xkeTap:) forControlEvents:UIControlEventTouchUpInside];
        [panel addSubview:b];
    }

    UIButton *logBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [logBtn setFrame:CGRectMake(10, 190, 170, 28)];
    [logBtn setTitle:@"查看探测日志" forState:UIControlStateNormal];
    [logBtn setTitleColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1] forState:UIControlStateNormal];
    [logBtn setBackgroundColor:[UIColor colorWithWhite:0.2 alpha:1]];
    [[logBtn layer] setCornerRadius:6];
    [logBtn addTarget:xkeHelper action:@selector(showLog) forControlEvents:UIControlEventTouchUpInside];
    [panel addSubview:logBtn];

    xkeStatusLabel = [[UILabel alloc] initWithFrame:CGRectMake(8, 220, 174, 26)];
    [xkeStatusLabel setText:@"初始化中…"];
    [xkeStatusLabel setTextColor:[UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1]];
    [xkeStatusLabel setFont:[UIFont systemFontOfSize:10]];
    [xkeStatusLabel setNumberOfLines:2];
    [xkeStatusLabel setTextAlignment:NSTextAlignmentCenter];
    [panel addSubview:xkeStatusLabel];

    XKELog(@"v2 悬浮窗已创建（scene=%@）", scene ? @"有" : @"无");
}

#pragma mark - ===== 入口 =====
__attribute__((constructor)) static void XKEInit(void) {
    XKELog(@"========== XKE v2 dylib 注入成功 ==========");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        @try {
            NSString *summary = XKEProbe();
            XKEBuildFloatingUI();
            XKESetStatus(summary);
        } @catch (NSException *e) {
            XKELog(@"异常: %@", [e reason]);
        }
    });
}
