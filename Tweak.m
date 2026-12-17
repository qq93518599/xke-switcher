//
//  XKEProbe — 指尖江湖 iOS 注入探测 + 悬浮窗骨架（安全版）
//  ============================================================
//  设计原则（重要）：
//   1) 第一版只做【安全探测】：不扫描裸符号表、不猜地址、不写游戏内存。
//      只用 _dyld_image_name / dlsym 这类系统 API，失败也只是拿不到符号，
//      不会把游戏搞崩溃。
//   2) 悬浮窗三个按钮先"点一下写日志"，确认 UI 正常；拿到探测日志后，
//      我再把真正的切换调用补上（或改成 hook 主线程安全点执行）。
//   3) 所有输出写到 /tmp/xke_switcher.log，你把这个文件发我即可。
//
//  注入方式：TrollFools / 你的巨魔注入工具，把编译出的 dylib 注入游戏 IPA。
//

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <stdarg.h>
#import <string.h>

#pragma mark - ===== 配置：三个侠客（先留空） =====
// 取真实 lua_id 的方法见上层 README_方案说明.md 第 4 节。
// 填入形如 "1032453057433848832" 的字符串；留空则该按钮只写日志。
static const char *XKEHeroIDs[3]  = { "", "", "" };
static const char *XKEHeroNames[3] = { "侠客1", "侠客2", "侠客3" };

#pragma mark - ===== 日志 =====
static NSString *XKELogPath(void) { return @"/tmp/xke_switcher.log"; }

static void XKELog(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSString *line = [NSString stringWithFormat:@"%@\n", s];
    FILE *f = fopen([XKELogPath() fileSystemRepresentation], "a");
    if (f) { fputs([line UTF8String], f); fclose(f); }
    NSLog(@"[XKE] %@", s);
}

#pragma mark - ===== 安全探测 =====
static void XKEProbe(void) {
    XKELog(@"========== XKE 探测开始 ==========");
    XKELog(@"iOS=%@ 机型=%@ bundle=%@ 版本=%@",
           [UIDevice currentDevice].systemVersion,
           [UIDevice currentDevice].model,
           [NSBundle mainBundle].bundleIdentifier,
           [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"]);

    // 1) 列出和游戏/Lua/il2cpp 相关的已加载镜像（只用系统 API，安全）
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

    // 2) 逐个试探关键符号能否 dlsym（RTLD_DEFAULT 搜全局，再 dlopen(NOLOAD) 兜底）
    const char *syms[] = {
        // Lua C API
        "lua_gettop", "lua_settop", "luaL_loadstring", "lua_pcallk", "lua_tolstring",
        "lua_pushstring", "lua_pushcclosure", "lua_pushinteger", "lua_call",
        // il2cpp
        "il2cpp_domain_get", "il2cpp_domain_get_assemblies", "il2cpp_assembly_get_image",
        "il2cpp_image_get_class_count", "il2cpp_image_get_class", "il2cpp_class_get_name",
        "il2cpp_class_get_fields", "il2cpp_field_get_name", "il2cpp_field_get_offset",
        "il2cpp_field_get_value_object", "il2cpp_class_get_method_from_name",
        "il2cpp_runtime_invoke", "il2cpp_string_new", "il2cpp_thread_attach",
        "il2cpp_object_get_class", "il2cpp_object_unbox",
        NULL
    };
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
            XKELog(@"SYM OK       %-42s = %p", syms[i], found);
        } else {
            XKELog(@"SYM MISSING  %-42s", syms[i]);
        }
    }
    XKELog(@"========== XKE 探测结束 ==========");
}

#pragma mark - ===== 悬浮窗（点按钮只写日志，暂不切人） =====
@interface XKEButton : UIButton
@property (nonatomic, assign) int slot;
- (void)xkeTap:(id)sender;
@end

@implementation XKEButton
- (void)xkeTap:(id)sender {
    XKELog(@"[点击] %@ slot=%d", [NSString stringWithUTF8String:XKEHeroNames[self.slot]], self.slot + 1);
    const char *hid = XKEHeroIDs[self.slot];
    if (!hid || !*hid) {
        XKELog(@"  -> 该槽位 lua_id 未配置，本次只测试 UI（正式版将在这里调用 ReqChangeCaptain）");
    } else {
        XKELog(@"  -> 已配置 ID=%s（正式版将调用 PlayerData.ReqChangeCaptain(%s)）", hid, hid);
    }
}
@end

@interface XKEPanel : UIView
@end
@implementation XKEPanel
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    UITouch *t = [touches anyObject];
    CGPoint p = [t locationInView:[self superview]];
    CGPoint prev = [t previousLocationInView:[self superview]];
    CGPoint d = CGPointMake(p.x - prev.x, p.y - prev.y);
    self.center = CGPointMake(self.center.x + d.x, self.center.y + d.y);
}
@end

static UIWindow *xkeWindow = nil;

static void XKEBuildFloatingUI(void) {
    if (xkeWindow) return;
    xkeWindow = [[UIWindow alloc] initWithFrame:CGRectMake(12, 100, 160, 200)];
    [xkeWindow setWindowLevel:UIWindowLevelAlert + 100];
    [xkeWindow setBackgroundColor:[UIColor clearColor]];
    [xkeWindow setHidden:NO];
    [xkeWindow setUserInteractionEnabled:YES];

    XKEPanel *panel = [[XKEPanel alloc] initWithFrame:[xkeWindow bounds]];
    [panel setBackgroundColor:[UIColor colorWithWhite:0.0 alpha:0.7]];
    [[panel layer] setCornerRadius:10];
    [[panel layer] setBorderColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1].CGColor];
    [[panel layer] setBorderWidth:1];
    [panel setUserInteractionEnabled:YES];
    [xkeWindow addSubview:panel];

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(0, 5, 160, 20)];
    [title setText:@"侠客一键切换"];
    [title setTextColor:[UIColor colorWithRed:0.95 green:0.78 blue:0.25 alpha:1]];
    [title setFont:[UIFont boldSystemFontOfSize:13]];
    [title setTextAlignment:NSTextAlignmentCenter];
    [panel addSubview:title];

    for (int i = 0; i < 3; i++) {
        XKEButton *b = [XKEButton buttonWithType:UIButtonTypeSystem];
        [b setFrame:CGRectMake(10, 32 + i * 50, 140, 42)];
        [b setSlot:i];
        [b setTitle:[NSString stringWithUTF8String:XKEHeroNames[i]] forState:UIControlStateNormal];
        [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [b setBackgroundColor:[UIColor colorWithRed:0.12 green:0.45 blue:0.78 alpha:1]];
        [[b layer] setCornerRadius:8];
        [b addTarget:b action:@selector(xkeTap:) forControlEvents:UIControlEventTouchUpInside];
        [panel addSubview:b];
    }
    XKELog(@"悬浮窗已创建");
}

#pragma mark - ===== 入口 =====
__attribute__((constructor)) static void XKEInit(void) {
    XKELog(@"========== XKE dylib 注入成功 ==========");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        @try {
            XKEProbe();
            XKEBuildFloatingUI();
        } @catch (NSException *e) {
            XKELog(@"异常: %@", [e reason]);
        }
    });
}
