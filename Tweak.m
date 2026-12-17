//
//  XKEProbe v3 — 指尖江湖 iOS 注入探测 + 悬浮窗
//  ==================================================
//  v3 改动（针对"日志弹窗横竖屏乱跳、截图不全"）：
//   1) 去掉 UIAlertController 日志弹窗
//   2) 加【复制日志】按钮：点一下把全部日志复制到系统剪贴板
//      -> 打开备忘录/微信直接粘贴发我，不用截图
//   3) 日志写多路径（App Documents / tmp），路径在界面显示
//   4) 日志精简：只保留关键行（IMAGE/SYM/摘要），不刷屏
//   5) 保留 v2 的触摸修复（initWithWindowScene）+ 按钮点击反馈
//

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <stdarg.h>
#import <string.h>

#pragma mark - ===== 配置：三个侠客（探测版不切人） =====
static const char *XKEHeroIDs[3]   = { "", "", "" };
static const char *XKEHeroNames[3] = { "侠客1", "侠客2", "侠客3" };

#pragma mark - ===== 日志（精简 + 多路径 + 内存） =====
static NSMutableString *xkeLogBuffer = nil;
static UILabel *xkeStatusLabel = nil;

static NSString *XKEDocLogPath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/xke_switcher.log"];
}

static void XKELog(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (!xkeLogBuffer) xkeLogBuffer = [NSMutableString string];
    // 限制长度，防止剪贴板/文件过大
    if (xkeLogBuffer.length > 60000) return;
    [xkeLogBuffer appendFormat:@"%@\n", s];

    NSArray *paths = @[
        XKEDocLogPath(),
        [NSTemporaryDirectory() stringByAppendingPathComponent:@"xke_switcher.log"],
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

#pragma mark - ===== 安全符号探测（精简输出） =====
static NSString *XKEProbe(void) {
    XKELog(@"=== XKE v3 探测开始 ===");
    XKELog(@"iOS=%@ bundle=%@ ver=%@",
           [UIDevice currentDevice].systemVersion,
           [NSBundle mainBundle].bundleIdentifier,
           [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"]);

    int n = _dyld_image_count();
    int imgHits = 0;
    for (int i = 0; i < n; i++) {
        const char *p = _dyld_get_image_name(i);
        if (!p) continue;
        NSString *ns = [NSString stringWithUTF8String:p];
        BOOL hit = [ns rangeOfString:@"lua" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                   [ns rangeOfString:@"il2cpp" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                   [ns rangeOfString:@"jx3" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                   [ns rangeOfString:@"slua" options:NSCaseInsensitiveSearch].location != NSNotFound;
        if (hit) { XKELog(@"IMAGE %@", [ns lastPathComponent]); imgHits++; }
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
            XKELog(@"SYM OK %s", syms[i]);
            if (strstr(syms[i], "lua")) luaOK = YES;
            if (strstr(syms[i], "il2cpp")) il2cppOK = YES;
        } else {
            XKELog(@"SYM MISS %s", syms[i]);
        }
    }
    XKELog(@"=== 结束 镜像命中=%d 符号命中=%d lua=%@ il2cpp=%@ ===",
           imgHits, okCount, luaOK ? @"OK" : @"无", il2cppOK ? @"OK" : @"无");
    XKELog(@"日志路径: %@", XKEDocLogPath());

    return [NSString stringWithFormat:@"镜像%d 符号%d lua:%@ il2cpp:%@",
            imgHits, okCount, luaOK ? @"OK" : @"无", il2cppOK ? @"OK" : @"无"];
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
    NSString *msg = (!hid || !*hid) ?
        [NSString stringWithFormat:@"侠客%d 未配ID(探测版)", self.slot + 1] :
        [NSString stringWithFormat:@"将切侠客%d", self.slot + 1];
    XKELog(@"[点击] slot=%d", self.slot + 1);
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
- (void)copyLog:(id)sender;
@end
@implementation XKEHelper
- (void)copyLog:(id)sender {
    NSString *txt = xkeLogBuffer ? [NSString stringWithString:xkeLogBuffer] : @"(空)";
    [UIPasteboard generalPasteboard].string = txt;
    UIButton *b = (UIButton *)sender;
    if ([b isKindOfClass:[UIButton class]]) {
        [b setTitle:[NSString stringWithFormat:@"✓已复制 %lu字", (unsigned long)txt.length]
           forState:UIControlStateNormal];
        __weak UIButton *wb = b;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [wb setTitle:@"复制日志(粘贴发我)" forState:UIControlStateNormal];
        });
    }
    XKESetStatus(@"日志已复制→粘贴到微信/备忘录发我");
}
@end

static XKEHelper *xkeHelper = nil;

static void XKEBuildFloatingUI(void) {
    if (xkeWindow) return;
    if (!xkeHelper) xkeHelper = [[XKEHelper alloc] init];

    UIWindowScene *scene = nil;
    if (@available(iOS 13.0, *)) {
        for (UIScene *s in [[UIApplication sharedApplication] connectedScenes]) {
            if ([s isKindOfClass:[UIWindowScene class]]) { scene = (UIWindowScene *)s; break; }
        }
    }
    if (scene) xkeWindow = [[UIWindow alloc] initWithWindowScene:scene];
    else xkeWindow = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 0, 0)];
    [xkeWindow setFrame:CGRectMake(10, 100, 200, 268)];
    [xkeWindow setWindowLevel:UIWindowLevelAlert + 500];
    [xkeWindow setBackgroundColor:[UIColor clearColor]];
    [xkeWindow setHidden:NO];
    [xkeWindow setUserInteractionEnabled:YES];

    UIViewController *vc = [[UIViewController alloc] init];
    [vc.view setBackgroundColor:[UIColor clearColor]];
    [xkeWindow setRootViewController:vc];

    UIView *panel = [[UIView alloc] initWithFrame:[xkeWindow bounds]];
    [panel setBackgroundColor:[UIColor colorWithWhite:0.0 alpha:0.8]];
    [[panel layer] setCornerRadius:10];
    [[panel layer] setBorderColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1].CGColor];
    [[panel layer] setBorderWidth:1.5];
    [panel setUserInteractionEnabled:YES];
    [[vc view] addSubview:panel];

    XKEDragView *drag = [[XKEDragView alloc] initWithFrame:CGRectMake(0, 0, 200, 32)];
    [drag setBackgroundColor:[UIColor colorWithRed:0.15 green:0.16 blue:0.2 alpha:1]];
    [panel addSubview:drag];
    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 200, 32)];
    [title setText:@"XKE v3 侠客切换"];
    [title setTextColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1]];
    [title setFont:[UIFont boldSystemFontOfSize:13]];
    [title setTextAlignment:NSTextAlignmentCenter];
    [drag addSubview:title];

    for (int i = 0; i < 3; i++) {
        XKEButton *b = [XKEButton buttonWithType:UIButtonTypeSystem];
        [b setFrame:CGRectMake(10, 40 + i * 46, 180, 38)];
        [b setSlot:i];
        [b setTitle:[NSString stringWithUTF8String:XKEHeroNames[i]] forState:UIControlStateNormal];
        [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [b setBackgroundColor:[UIColor colorWithRed:0.12 green:0.45 blue:0.78 alpha:1]];
        [[b layer] setCornerRadius:8];
        [b addTarget:b action:@selector(xkeTap:) forControlEvents:UIControlEventTouchUpInside];
        [panel addSubview:b];
    }

    UIButton *copyBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [copyBtn setFrame:CGRectMake(10, 182, 180, 34)];
    [copyBtn setTitle:@"复制日志(粘贴发我)" forState:UIControlStateNormal];
    [copyBtn setTitleColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1] forState:UIControlStateNormal];
    [copyBtn setBackgroundColor:[UIColor colorWithRed:0.2 green:0.2 blue:0.25 alpha:1]];
    [[copyBtn layer] setCornerRadius:8];
    [copyBtn addTarget:xkeHelper action:@selector(copyLog:) forControlEvents:UIControlEventTouchUpInside];
    [panel addSubview:copyBtn];

    xkeStatusLabel = [[UILabel alloc] initWithFrame:CGRectMake(8, 222, 184, 42)];
    [xkeStatusLabel setText:@"初始化中…"];
    [xkeStatusLabel setTextColor:[UIColor colorWithRed:0.5 green:0.95 blue:0.6 alpha:1]];
    [xkeStatusLabel setFont:[UIFont systemFontOfSize:10]];
    [xkeStatusLabel setNumberOfLines:3];
    [xkeStatusLabel setTextAlignment:NSTextAlignmentCenter];
    [panel addSubview:xkeStatusLabel];

    XKELog(@"v3 悬浮窗已创建");
}

#pragma mark - ===== 入口 =====
__attribute__((constructor)) static void XKEInit(void) {
    XKELog(@"=== XKE v3 dylib 注入成功 ===");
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
