// Standalone AppKit host. KOffice owns the document and renders every editor
// pixel. The host owns the window, controls, event loop and approval decision.
#import <Cocoa/Cocoa.h>
#include <stdio.h>
#include <string.h>
#include "koffice.h"

enum { Width = 960, Height = 560 };
static const ko_bytes empty = {NULL, 0};

static ko_bytes bytes(const char *s) {
    return (ko_bytes){(uint8_t *)s, (int64_t)strlen(s)};
}

static NSDictionary *readJSON(const uint8_t *buf, int64_t len, size_t capacity) {
    if (len <= 0 || (uint64_t)len > capacity) return nil;
    NSData *data = [NSData dataWithBytes:buf length:(NSUInteger)len];
    id value = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

@interface KOSurface : NSView
@property(nonatomic, strong) NSData *rgba;
@property(nonatomic) NSUInteger draws;
- (BOOL)renderEditor:(int64_t)editor;
@end

@implementation KOSurface
- (BOOL)renderEditor:(int64_t)editor {
    int64_t size = ko_v1_editor_render(editor, empty);
    if (size != Width * Height * 4) return NO;
    NSMutableData *frame = [NSMutableData dataWithLength:(NSUInteger)size];
    ko_bytes out = {frame.mutableBytes, size};
    if (ko_v1_editor_render(editor, out) != size) return NO;
    self.rgba = frame;
    [self setNeedsDisplay:YES];
    return YES;
}

- (void)drawRect:(NSRect)dirtyRect {
    if (!self.rgba) return;
    CGDataProviderRef data = CGDataProviderCreateWithCFData((__bridge CFDataRef)self.rgba);
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGImageRef image = CGImageCreate(Width, Height, 8, 32, Width * 4, rgb,
                                     kCGImageAlphaLast | kCGBitmapByteOrder32Big,
                                     data, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(rgb);
    CGDataProviderRelease(data);
    if (image) {
        CGContextDrawImage(NSGraphicsContext.currentContext.CGContext, self.bounds, image);
        CGImageRelease(image);
        self.draws++;
    }
}
@end

@interface KOHost : NSObject <NSApplicationDelegate, NSWindowDelegate> {
    NSWindow *_window;
    KOSurface *_surface;
    NSTextField *_input, *_status;
    NSButton *_preview, *_approve, *_reject;
    NSString *_clause, *_reviewDigest;
    int64_t _runtime, _session, _editor, _proposal, _revision;
    BOOL _attached;
}
@property(nonatomic) BOOL smoke;
@property(nonatomic) BOOL passed;
- (BOOL)prepare:(const char *)fontPath;
- (BOOL)shutdown;
@end

@implementation KOHost
- (BOOL)prepare:(const char *)fontPath {
    _runtime = ko_v1_runtime_create();
    if (_runtime <= 0 || ko_v1_runtime_fonts(_runtime, bytes(fontPath)) != KO_OK) return NO;
    // Start from an existing clause. Real hosts supply their own file bytes
    // and obtain the tenant, document and reviewer from authenticated state.
    _clause = @"付款期限为签收后 30 日。";
    int64_t seed = ko_v1_session_create(_runtime, bytes("docx"));
    NSData *action = [NSJSONSerialization dataWithJSONObject:@{@"action": @"type_text", @"text": _clause}
                                                     options:0 error:NULL];
    if (seed <= 0 || ko_v1_session_execute(seed, 0, (ko_bytes){(uint8_t *)action.bytes, (int64_t)action.length}) != 1) return NO;
    int64_t length = ko_v1_session_export(seed, 1, empty);
    if (length <= 0) return NO;
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)length];
    ko_bytes input = {data.mutableBytes, length};
    if (ko_v1_session_export(seed, 1, input) != length || ko_v1_session_close(seed, 1) != KO_OK) return NO;
    _session = ko_v1_session_open(_runtime, bytes("docx"), input, 0);
    if (_session <= 0 || ko_v1_session_bind_review(_session, bytes("demo"), bytes("contract-1"), bytes("reviewer")) != KO_OK) return NO;
    _editor = ko_v1_editor_create(_session, 0);
    if (_editor <= 0 || ko_v1_editor_attach(_editor, Width, Height) != KO_OK) return NO;
    _attached = YES;
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, Width, Height + 82)
                                          styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                            backing:NSBackingStoreBuffered defer:NO];
    _window.releasedWhenClosed = NO;
    _window.title = @"KOffice · 合同审阅示例（关闭后丢弃）";
    _window.delegate = self;
    _surface = [[KOSurface alloc] initWithFrame:NSMakeRect(0, 0, Width, Height)];
    _input = [NSTextField textFieldWithString:@"付款期限为签收后 15 日。"];
    _input.frame = NSMakeRect(16, Height + 42, 576, 25);
    _input.target = self;
    _input.action = @selector(propose:);
    _preview = [NSButton buttonWithTitle:@"预览建议" target:self action:@selector(propose:)];
    _approve = [NSButton buttonWithTitle:@"批准并写入" target:self action:@selector(decide:)];
    _reject = [NSButton buttonWithTitle:@"拒绝" target:self action:@selector(decide:)];
    _preview.frame = NSMakeRect(600, Height + 38, 109, 32);
    _approve.frame = NSMakeRect(710, Height + 38, 132, 32);
    _reject.frame = NSMakeRect(842, Height + 38, 102, 32);
    _status = [NSTextField labelWithString:@"修改付款条款，按回车预览。该示例使用本地建议和模拟审批人。"];
    _status.frame = NSMakeRect(16, Height + 10, Width - 32, 22);
    _approve.enabled = _reject.enabled = NO;
    for (NSView *v in @[_surface, _input, _preview, _approve, _reject, _status]) {
        [_window.contentView addSubview:v];
    }
    [_window center];
    return [_surface renderEditor:_editor];
}

- (void)setPending:(int64_t)proposal message:(NSString *)message {
    _proposal = proposal;
    _approve.enabled = _reject.enabled = proposal > 0;
    _preview.enabled = _input.enabled = proposal == 0;
    _status.stringValue = message;
}

- (void)propose:(id)sender {
    if (_proposal) return;
    NSString *text = _input.stringValue;
    if (!text.length || [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 84 ||
        [text rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) {
        _status.stringValue = @"请提交一行非空文字，最多 84 个 UTF-8 字节。";
        return;
    }
    // The demo uses a local suggestion. Its identity is set by the host.
    NSArray *operations = @[@{@"action": @"replace_text", @"find": _clause, @"text": text}];
    NSData *json = [NSJSONSerialization dataWithJSONObject:operations options:0 error:NULL];
    ko_bytes batch = {(uint8_t *)json.bytes, (int64_t)json.length};
    _revision = ko_v1_session_revision(_session);
    int64_t idValue = ko_v1_ai_propose(_session, _revision, bytes("MacHost"), batch, 120000);
    if (idValue <= 0) {
        _status.stringValue = @"未能创建建议，请重新提交。";
        return;
    }
    uint8_t buffer[4096];
    int64_t n = ko_v1_ai_preview(_session, idValue, (ko_bytes){buffer, sizeof buffer});
    NSDictionary *p = readJSON(buffer, n, sizeof buffer);
    if (![p[@"id"] isEqual:@(idValue)] || ![p[@"session"] isEqual:@(_session)] ||
        ![p[@"baseRevision"] isEqual:@(_revision)] || ![p[@"actor"] isEqual:@"MacHost"] ||
        ![p[@"approved"] isEqual:@NO] || ![p[@"operations"] isEqual:operations] ||
        ![p[@"tenant"] isEqual:@"demo"] || ![p[@"document"] isEqual:@"contract-1"] ||
        ![p[@"reviewer"] isEqual:@"reviewer"] || ![p[@"reviewDigest"] isKindOfClass:NSString.class] ||
        [p[@"reviewDigest"] length] != 64 || ![p[@"requiredPermissions"] isEqual:@[@"edit"]]) {
        ko_v1_session_readonly(_session, 1);
        ko_v1_session_readonly(_session, 0);
        _status.stringValue = @"预览与请求不一致，已取消。";
        return;
    }
    _reviewDigest = [p[@"reviewDigest"] copy];
    NSString *description = [NSString stringWithFormat:@"版本 %@ · 审批人 %@ · 将「%@」替换为「%@」",
                             p[@"baseRevision"], p[@"reviewer"], _clause, p[@"operations"][0][@"text"]];
    [self setPending:idValue message:description];
}

- (void)decide:(id)sender {
    if (!_proposal || (sender != _approve && sender != _reject)) return;
    BOOL approve = sender == _approve;
    int64_t status = ko_v1_ai_review_decide(_session, _proposal, bytes("reviewer"),
                                           bytes(_reviewDigest.UTF8String), approve ? 1 : 0);
    if (status != KO_OK) {
        [self setPending:0 message:@"建议已失效，请重新预览。"];
    } else if (!approve) {
        [self setPending:0 message:@"已拒绝，文档保持原样。"];
    } else {
        int64_t version = ko_v1_ai_apply(_session, _proposal);
        if (version == _revision + 1) _clause = [_input.stringValue copy];
        if (version != _revision + 1 || ![_surface renderEditor:_editor]) {
            [self setPending:0 message:@"写入或刷新失败，请检查当前版本。"];
            return;
        }
        [self setPending:0 message:[NSString stringWithFormat:@"已写入版本 %@。", @(version)]];
    }
}

- (BOOL)matches:(NSString *)term count:(int64_t)expected {
    uint8_t buffer[2048];
    int64_t n = ko_v1_session_query(_session, bytes(term.UTF8String), (ko_bytes){buffer, sizeof buffer});
    return [readJSON(buffer, n, sizeof buffer)[@"matches"] isEqual:@(expected)];
}

// Use the host's actual controls without keyboard injection or changing focus.
- (BOOL)runSmoke {
    [_surface display];
    NSData *initial = _surface.rgba;
    NSUInteger draws = _surface.draws;
    if (!initial || !draws || ko_v1_session_revision(_session) != 0) return NO;
    _input.stringValue = @"拒绝此段落";
    [_preview performClick:nil];
    int64_t rejected = _proposal;
    if (!rejected || !_reject.enabled || ko_v1_ai_decide(_session, rejected, 1) != KO_REJECTED ||
        ko_v1_ai_apply(_session, rejected) != KO_NEED_APPROVAL) return NO;
    [_reject performClick:nil];
    if (_proposal || ko_v1_ai_apply(_session, rejected) != KO_STALE ||
        ko_v1_session_revision(_session) != 0 || ![self matches:_input.stringValue count:0]) return NO;
    _input.stringValue = @"批准的段落 <&>";
    [_preview performClick:nil];
    int64_t accepted = _proposal;
    if (!accepted || accepted == rejected || !_approve.enabled || ![self matches:_input.stringValue count:0]) return NO;
    [_approve performClick:nil];
    [_surface display];
    return !_proposal && _surface.draws > draws && ![initial isEqualToData:_surface.rgba] &&
           ko_v1_session_revision(_session) == 1 && [self matches:_input.stringValue count:1] &&
           ko_v1_ai_apply(_session, accepted) == KO_STALE;
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    if (!self.smoke) {
        [_window makeKeyAndOrderFront:nil];
        [NSApp activate];
        return;
    }
    [_window orderWindow:NSWindowBelow relativeTo:0];
    dispatch_async(dispatch_get_main_queue(), ^{
        self.passed = [self runSmoke];
        [NSApp stop:nil];
    });
}

- (void)windowWillClose:(NSNotification *)notification {
    [NSApp stop:nil];
}

// Return through main even when the host is quit from the Dock.
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    [sender stop:nil];
    return NSTerminateCancel;
}

- (BOOL)shutdown {
    _window.delegate = nil;
    [_window close];
    BOOL ok = YES;
    if (_attached && ko_v1_editor_detach(_editor) != KO_OK) ok = NO;
    if (_editor > 0 && ko_v1_editor_destroy(_editor) != KO_OK) ok = NO;
    if (_session > 0 && ko_v1_session_close(_session, 1) != KO_OK) ok = NO;
    if (_runtime > 0 && ko_v1_runtime_destroy(_runtime) != KO_OK) ok = NO;
    return ok;
}
@end

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 2 || argc > 3 || (argc == 3 && strcmp(argv[2], "--smoke"))) {
            fprintf(stderr, "usage: %s FONT_DIR [--smoke]\n", argv[0]);
            return 2;
        }
        [NSApplication sharedApplication];
        KOHost *host = [KOHost new];
        host.smoke = argc == 3;
        NSApp.delegate = host;
        [NSApp setActivationPolicy:host.smoke ? NSApplicationActivationPolicyAccessory
                                             : NSApplicationActivationPolicyRegular];
        k_init(argc, argv);
        BOOL ok = [host prepare:argv[1]];
        if (ok) [NSApp run];
        BOOL clean = [host shutdown];
        k_exit();
        if (!ok || !clean || (host.smoke && !host.passed)) {
            fprintf(stderr, "KOffice host failed during %s\n", !ok ? "initialization" : !clean ? "cleanup" : "smoke");
            return 1;
        }
        if (host.smoke) puts("{\"ok\":true,\"rejected\":true,\"approved\":true,\"frameChanged\":true,\"revision\":1}");
        return 0;
    }
}
