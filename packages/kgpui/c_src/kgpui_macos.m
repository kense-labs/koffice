#include <stdint.h>
#include <stdlib.h>
#include <string.h>
@import Cocoa;
@import Metal;
@import QuartzCore;
@import CoreGraphics;

typedef struct {
    uint8_t *data;
    int64_t len;
} kgpui_bytes;

typedef struct {
    int64_t *data;
    int64_t len;
} kgpui_i64s;

// Must match packages/kgpui/input.k constants exactly.
enum {
    KGPUI_EVT_MOUSE_MOVE  = 1,
    KGPUI_EVT_MOUSE_DOWN  = 2,
    KGPUI_EVT_MOUSE_UP    = 3,
    KGPUI_EVT_WHEEL       = 4,
    KGPUI_EVT_KEY_DOWN    = 5,
    KGPUI_EVT_TEXT_INPUT  = 6,
    KGPUI_EVT_IME_PREEDIT = 7,
    KGPUI_EVT_IME_COMMIT  = 8,
    KGPUI_EVT_IME_CANCEL  = 9,
    KGPUI_EVT_RESIZE      = 10,
    KGPUI_EVT_COMMAND     = 11,
    KGPUI_EVT_RIGHT_CLICK = 12,
};

enum {
    KGPUI_MOD_CMD   = 1,
    KGPUI_MOD_CTRL  = 2,
    KGPUI_MOD_SHIFT = 4,
    KGPUI_MOD_ALT   = 8,
};

#define KGPUI_EVENT_QUEUE_CAP 256

typedef struct {
    int64_t kind;
    int64_t x;
    int64_t y;
    int64_t delta_y;
    int64_t mods;
    char key[32];
    int64_t key_len;
    char text[256];
    int64_t text_len;
} kgpui_queued_event;

static int64_t kgpui_mods_from_flags(NSEventModifierFlags flags) {
    int64_t m = 0;
    if (flags & NSEventModifierFlagCommand) m |= KGPUI_MOD_CMD;
    if (flags & NSEventModifierFlagControl) m |= KGPUI_MOD_CTRL;
    if (flags & NSEventModifierFlagShift)   m |= KGPUI_MOD_SHIFT;
    if (flags & NSEventModifierFlagOption)  m |= KGPUI_MOD_ALT;
    return m;
}

@interface KgpuiMetalView : NSView <NSTextInputClient, NSWindowDelegate> {
@public
    kgpui_queued_event _queue[KGPUI_EVENT_QUEUE_CAP];
    int _qhead;
    int _qtail;
    int _qcount;
    BOOL _closed;
    BOOL _imeComposing;
    NSMutableString *_markedText;
    NSRange _markedRange;
    NSRange _selectedRange;
    id<MTLDevice> _device;
    id<MTLCommandQueue> _cmdQueue;
    CAMetalLayer *_metalLayer;
    id<MTLTexture> _stagingTex;
    int64_t _texW;
    int64_t _texH;
}
- (void)enqueueEvent:(kgpui_queued_event)ev;
- (BOOL)dequeueEvent:(kgpui_queued_event *)outEv;
- (BOOL)presentRGBA:(const uint8_t *)rgba width:(int64_t)w height:(int64_t)h;
@end

@implementation KgpuiMetalView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _qhead = 0;
        _qtail = 0;
        _qcount = 0;
        _closed = NO;
        _imeComposing = NO;
        _markedText = [[NSMutableString alloc] init];
        _markedRange = NSMakeRange(NSNotFound, 0);
        _selectedRange = NSMakeRange(0, 0);

        self.wantsLayer = YES;
        self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawDuringViewResize;

        _device = MTLCreateSystemDefaultDevice();
        if (_device) {
            _cmdQueue = [_device newCommandQueue];
            _metalLayer = [CAMetalLayer layer];
            _metalLayer.device = _device;
            _metalLayer.pixelFormat = MTLPixelFormatBGRA8Unorm;
            _metalLayer.framebufferOnly = NO;
            _metalLayer.drawableSize = CGSizeMake(frameRect.size.width, frameRect.size.height);
            self.layer = _metalLayer;
        }
    }
    return self;
}

- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)canBecomeKeyView { return YES; }

// NSAccessibility exposure for VoiceOver and native accessibility trees.
- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityTextAreaRole; }
- (NSString *)accessibilityLabel {
    NSString *title = self.window.title;
    return (title && title.length > 0) ? title : @"KOffice Workspace";
}
- (id)accessibilityValue { return _markedText.length > 0 ? [_markedText copy] : @""; }
- (BOOL)isAccessibilityEnabled { return YES; }
- (BOOL)isAccessibilityFocused { return self.window != nil && self.window.firstResponder == self; }

- (void)enqueueEvent:(kgpui_queued_event)ev {
    if (_qcount >= KGPUI_EVENT_QUEUE_CAP) {
        _qhead = (_qhead + 1) % KGPUI_EVENT_QUEUE_CAP;
        _qcount--;
    }
    _queue[_qtail] = ev;
    _qtail = (_qtail + 1) % KGPUI_EVENT_QUEUE_CAP;
    _qcount++;
}

- (BOOL)dequeueEvent:(kgpui_queued_event *)outEv {
    if (_qcount <= 0) return NO;
    *outEv = _queue[_qhead];
    _qhead = (_qhead + 1) % KGPUI_EVENT_QUEUE_CAP;
    _qcount--;
    return YES;
}

- (NSPoint)topLeftPointForEvent:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    CGFloat h = self.bounds.size.height;
    return NSMakePoint(p.x, h - p.y);
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self topLeftPointForEvent:event];
    kgpui_queued_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.kind = KGPUI_EVT_MOUSE_DOWN;
    ev.x = (int64_t)p.x;
    ev.y = (int64_t)p.y;
    ev.mods = kgpui_mods_from_flags([event modifierFlags]);
    [self enqueueEvent:ev];
}

- (void)rightMouseDown:(NSEvent *)event {
    NSPoint p = [self topLeftPointForEvent:event];
    kgpui_queued_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.kind = KGPUI_EVT_RIGHT_CLICK;
    ev.x = (int64_t)p.x;
    ev.y = (int64_t)p.y;
    ev.mods = kgpui_mods_from_flags([event modifierFlags]);
    [self enqueueEvent:ev];
}

- (void)mouseUp:(NSEvent *)event {
    NSPoint p = [self topLeftPointForEvent:event];
    kgpui_queued_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.kind = KGPUI_EVT_MOUSE_UP;
    ev.x = (int64_t)p.x;
    ev.y = (int64_t)p.y;
    ev.mods = kgpui_mods_from_flags([event modifierFlags]);
    [self enqueueEvent:ev];
}

- (void)mouseMoved:(NSEvent *)event {
    NSPoint p = [self topLeftPointForEvent:event];
    kgpui_queued_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.kind = KGPUI_EVT_MOUSE_MOVE;
    ev.x = (int64_t)p.x;
    ev.y = (int64_t)p.y;
    ev.mods = kgpui_mods_from_flags([event modifierFlags]);
    [self enqueueEvent:ev];
}

- (void)mouseDragged:(NSEvent *)event {
    [self mouseMoved:event];
}

- (void)scrollWheel:(NSEvent *)event {
    NSPoint p = [self topLeftPointForEvent:event];
    kgpui_queued_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.kind = KGPUI_EVT_WHEEL;
    ev.x = (int64_t)p.x;
    ev.y = (int64_t)p.y;
    ev.delta_y = (int64_t)([event scrollingDeltaY]);
    ev.mods = kgpui_mods_from_flags([event modifierFlags]);
    [self enqueueEvent:ev];
}

- (void)enqueueKeyName:(const char *)kname mods:(int64_t)mods {
    kgpui_queued_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.kind = KGPUI_EVT_KEY_DOWN;
    ev.mods = mods;
    size_t n = strlen(kname);
    if (n > sizeof(ev.key)) n = sizeof(ev.key);
    memcpy(ev.key, kname, n);
    ev.key_len = (int64_t)n;
    [self enqueueEvent:ev];
}

- (void)keyDown:(NSEvent *)event {
    int64_t mods = kgpui_mods_from_flags([event modifierFlags]);
    unsigned short kc = [event keyCode];

    if (kc == 53) { // Escape
        if (_imeComposing) {
            [self unmarkText];
            kgpui_queued_event ce;
            memset(&ce, 0, sizeof(ce));
            ce.kind = KGPUI_EVT_IME_CANCEL;
            [self enqueueEvent:ce];
        } else {
            [self enqueueKeyName:"Escape" mods:mods];
        }
        return;
    }

    // charactersIgnoringModifiers reports control codes for Ctrl+Tab and Ctrl+Shift+Tab.
    if (kc == 48 && !_imeComposing) { [self enqueueKeyName:"Tab" mods:mods]; return; }

    if ((mods & (KGPUI_MOD_CMD | KGPUI_MOD_CTRL)) != 0) {
        NSString *chars = [[event charactersIgnoringModifiers] lowercaseString];
        if (chars.length > 0) {
            const char *u = [chars UTF8String];
            if (u && u[0] != '\0') {
                [self enqueueKeyName:u mods:mods];
                return;
            }
        }
    }

    // A composed native text event can contain more than one UTF-16 unit,
    // including a non-BMP grapheme such as an emoji. AppKit may otherwise
    // leave that event in marked-text mode and split one user insertion into
    // surrogate fragments. Forward the complete UTF-8 payload as one text
    // event so undo, save and the document model retain the user operation.
    if (!_imeComposing && (mods & (KGPUI_MOD_CMD | KGPUI_MOD_CTRL)) == 0) {
        NSString *chars = [event characters];
        BOOL composed = chars.length > 1;
        for (NSUInteger i = 0; i < chars.length && !composed; ++i) {
            unichar unit = [chars characterAtIndex:i];
            // AppKit represents arrows, Home, End and other function keys in
            // the private-use range. They are keyboard commands, never text
            // input, even though their code points are non-ASCII.
            BOOL special = unit >= 0xF700 && unit <= 0xF8FF;
            composed = !special && unit > 0x7f;
        }
        if (composed) {
            const char *utf8 = [chars UTF8String];
            if (utf8) {
                size_t n = strlen(utf8);
                if (n > 256) n = 256;
                kgpui_queued_event ev;
                memset(&ev, 0, sizeof(ev));
                ev.kind = KGPUI_EVT_TEXT_INPUT;
                memcpy(ev.text, utf8, n);
                ev.text_len = (int64_t)n;
                [self enqueueEvent:ev];
                return;
            }
        }
    }

    if (!_imeComposing) {
        if (kc == 36 || kc == 76) { [self enqueueKeyName:"Enter" mods:mods]; return; }
        if (kc == 51) { [self enqueueKeyName:"Backspace" mods:mods]; return; }
        if (kc == 115) { [self enqueueKeyName:"Home" mods:mods]; return; }
        if (kc == 119) { [self enqueueKeyName:"End" mods:mods]; return; }
        if (kc == 117) { [self enqueueKeyName:"Delete" mods:mods]; return; }
        if (kc == 123) { [self enqueueKeyName:"ArrowLeft" mods:mods]; return; }
        if (kc == 124) { [self enqueueKeyName:"ArrowRight" mods:mods]; return; }
        if (kc == 125) { [self enqueueKeyName:"ArrowDown" mods:mods]; return; }
        if (kc == 126) { [self enqueueKeyName:"ArrowUp" mods:mods]; return; }
    }

    [self interpretKeyEvents:@[event]];
}

// --- NSTextInputClient (Native macOS CJK IME Support) ---

- (void)insertText:(id)string replacementRange:(NSRange)replacementRange {
    (void)replacementRange;
    NSString *str = [string isKindOfClass:[NSAttributedString class]]
        ? [(NSAttributedString *)string string]
        : (NSString *)string;
    if (!str || str.length == 0) return;

    const char *utf8 = [str UTF8String];
    if (!utf8) return;
    size_t n = strlen(utf8);
    if (n > 256) n = 256;

    kgpui_queued_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.kind = _imeComposing ? KGPUI_EVT_IME_COMMIT : KGPUI_EVT_TEXT_INPUT;
    memcpy(ev.text, utf8, n);
    ev.text_len = (int64_t)n;
    [self enqueueEvent:ev];

    [_markedText setString:@""];
    _markedRange = NSMakeRange(NSNotFound, 0);
    _imeComposing = NO;
}

- (void)setMarkedText:(id)string selectedRange:(NSRange)selectedRange replacementRange:(NSRange)replacementRange {
    (void)replacementRange;
    NSString *str = [string isKindOfClass:[NSAttributedString class]]
        ? [(NSAttributedString *)string string]
        : (NSString *)string;
    [_markedText setString:(str ? str : @"")];
    _selectedRange = selectedRange;

    kgpui_queued_event ev;
    memset(&ev, 0, sizeof(ev));
    if (_markedText.length == 0) {
        _markedRange = NSMakeRange(NSNotFound, 0);
        _imeComposing = NO;
        ev.kind = KGPUI_EVT_IME_CANCEL;
    } else {
        _markedRange = NSMakeRange(0, _markedText.length);
        _imeComposing = YES;
        ev.kind = KGPUI_EVT_IME_PREEDIT;
        const char *utf8 = [_markedText UTF8String];
        if (utf8) {
            size_t n = strlen(utf8);
            if (n > 256) n = 256;
            memcpy(ev.text, utf8, n);
            ev.text_len = (int64_t)n;
        }
    }
    [self enqueueEvent:ev];
}

- (void)unmarkText {
    [_markedText setString:@""];
    _markedRange = NSMakeRange(NSNotFound, 0);
    _imeComposing = NO;
}

- (NSRange)selectedRange { return _selectedRange; }
- (NSRange)markedRange { return _markedRange; }
- (BOOL)hasMarkedText { return _markedRange.location != NSNotFound && _markedRange.length > 0; }
- (NSArray<NSAttributedStringKey> *)validAttributesForMarkedText { return @[]; }

- (NSAttributedString *)attributedSubstringForProposedRange:(NSRange)range actualRange:(NSRangePointer)actualRange {
    (void)range; (void)actualRange;
    return nil;
}

- (NSUInteger)characterIndexForPoint:(NSPoint)point { (void)point; return 0; }

- (NSRect)firstRectForCharacterRange:(NSRange)range actualRange:(NSRangePointer)actualRange {
    (void)range; (void)actualRange;
    if (!self.window) return NSMakeRect(200, 200, 1, 20);
    NSRect local = NSMakeRect(120, self.bounds.size.height - 160, 1, 20);
    return [self.window convertRectToScreen:[self convertRect:local toView:nil]];
}

- (void)doCommandBySelector:(SEL)selector { (void)selector; }

// --- NSWindowDelegate ---

- (void)windowDidResize:(NSNotification *)notification {
    (void)notification;
    NSRect b = self.bounds;
    int64_t nw = (int64_t)b.size.width;
    int64_t nh = (int64_t)b.size.height;
    if (nw < 320) nw = 320;
    if (nh < 240) nh = 240;
    if (_metalLayer) {
        _metalLayer.drawableSize = CGSizeMake((CGFloat)nw, (CGFloat)nh);
    }
    kgpui_queued_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.kind = KGPUI_EVT_RESIZE;
    ev.x = nw;
    ev.y = nh;
    [self enqueueEvent:ev];
}

- (void)windowWillClose:(NSNotification *)notification {
    (void)notification;
    _closed = YES;
}

- (BOOL)presentRGBA:(const uint8_t *)rgba width:(int64_t)w height:(int64_t)h {
    if (_closed || !rgba || w < 1 || h < 1 || w > 4096 || h > 4096) return NO;

    // Fast Metal GPU presentation via CAMetalLayer + MTLBlitCommandEncoder
    if (_device && _cmdQueue && _metalLayer) {
        if ((int64_t)_metalLayer.drawableSize.width != w || (int64_t)_metalLayer.drawableSize.height != h) {
            _metalLayer.drawableSize = CGSizeMake((CGFloat)w, (CGFloat)h);
        }
        if (!_stagingTex || _texW != w || _texH != h) {
            MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                            width:(NSUInteger)w
                                                                                           height:(NSUInteger)h
                                                                                        mipmapped:NO];
            desc.usage = MTLTextureUsageShaderRead;
            _stagingTex = [_device newTextureWithDescriptor:desc];
            _texW = w;
            _texH = h;
        }
        id<CAMetalDrawable> drawable = [_metalLayer nextDrawable];
        if (drawable && _stagingTex) {
            size_t npx = (size_t)(w * h);
            uint8_t *bgra = (uint8_t *)malloc(npx * 4);
            if (!bgra) return NO;
            for (size_t i = 0; i < npx; i++) {
                size_t o = i * 4;
                bgra[o + 0] = rgba[o + 2];
                bgra[o + 1] = rgba[o + 1];
                bgra[o + 2] = rgba[o + 0];
                bgra[o + 3] = rgba[o + 3];
            }
            [_stagingTex replaceRegion:MTLRegionMake2D(0, 0, (NSUInteger)w, (NSUInteger)h)
                           mipmapLevel:0
                             withBytes:bgra
                           bytesPerRow:(NSUInteger)(w * 4)];
            free(bgra);

            id<MTLCommandBuffer> cb = [_cmdQueue commandBuffer];
            id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
            NSUInteger cw = (NSUInteger)w < drawable.texture.width ? (NSUInteger)w : drawable.texture.width;
            NSUInteger ch = (NSUInteger)h < drawable.texture.height ? (NSUInteger)h : drawable.texture.height;
            [blit copyFromTexture:_stagingTex
                      sourceSlice:0
                      sourceLevel:0
                     sourceOrigin:MTLOriginMake(0, 0, 0)
                       sourceSize:MTLSizeMake(cw, ch, 1)
                        toTexture:drawable.texture
                 destinationSlice:0
                 destinationLevel:0
                destinationOrigin:MTLOriginMake(0, 0, 0)];
            [blit endEncoding];
            [cb presentDrawable:drawable];
            [cb commit];
            return YES;
        }
    }

    // Fallback: CoreGraphics layer contents upload
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGDataProviderRef prov = CGDataProviderCreateWithData(NULL, rgba, (size_t)(w * h * 4), NULL);
    CGImageRef cgImg = CGImageCreate((size_t)w, (size_t)h, 8, 32, (size_t)(w * 4), cs,
                                     kCGBitmapByteOrderDefault | kCGImageAlphaLast,
                                     prov, NULL, false, kCGRenderingIntentDefault);
    self.layer.contents = (__bridge id)cgImg;
    CGImageRelease(cgImg);
    CGDataProviderRelease(prov);
    CGColorSpaceRelease(cs);
    return YES;
}

@end

typedef struct {
    NSWindow *window;
    KgpuiMetalView *view;
} kgpui_host_win_box;

// --- Exported C FFI Symbols ---

int64_t kgpui_host_probe_gpu(int64_t w, int64_t h, kgpui_bytes out_name) {
    @autoreleasepool {
        if (w < 1 || h < 1 || w > 4096 || h > 4096) return 0;
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!dev) return 0;

        MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                        width:(NSUInteger)w
                                                                                       height:(NSUInteger)h
                                                                                    mipmapped:NO];
        desc.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> tex = [dev newTextureWithDescriptor:desc];
        if (!tex) return 0;

        size_t nbytes = (size_t)(w * h * 4);
        uint8_t *buf = (uint8_t *)calloc(1, nbytes);
        if (!buf) return 0;
        [tex replaceRegion:MTLRegionMake2D(0, 0, (NSUInteger)w, (NSUInteger)h)
               mipmapLevel:0
                 withBytes:buf
               bytesPerRow:(NSUInteger)(w * 4)];
        free(buf);

        const char *name = [[dev name] UTF8String];
        if (!name) name = "metal";
        int64_t nlen = (int64_t)strlen(name);
        if (out_name.data && out_name.len > 0) {
            int64_t copy_n = nlen < out_name.len ? nlen : out_name.len;
            memcpy(out_name.data, name, (size_t)copy_n);
            return copy_n;
        }
        return nlen;
    }
}

int64_t kgpui_host_read_clipboard(kgpui_bytes out_buf) {
    @autoreleasepool {
        NSPasteboard *pb = [NSPasteboard generalPasteboard];
        NSString *str = [pb stringForType:NSPasteboardTypeString];
        if (!str) return 0;
        const char *utf8 = [str UTF8String];
        if (!utf8) return 0;
        int64_t nlen = (int64_t)strlen(utf8);
        if (out_buf.data && out_buf.len > 0) {
            int64_t copy_n = nlen < out_buf.len ? nlen : out_buf.len;
            memcpy(out_buf.data, utf8, (size_t)copy_n);
            return copy_n;
        }
        return 0;
    }
}

uint8_t kgpui_host_write_clipboard(kgpui_bytes data) {
    @autoreleasepool {
        if (!data.data || data.len < 0) return 0;
        NSString *str = [[NSString alloc] initWithBytes:data.data
                                                 length:(NSUInteger)data.len
                                               encoding:NSUTF8StringEncoding];
        if (!str) return 0;
        NSPasteboard *pb = [NSPasteboard generalPasteboard];
        [pb clearContents];
        return [pb setString:str forType:NSPasteboardTypeString] ? 1 : 0;
    }
}

int64_t kgpui_host_window_create(kgpui_bytes title, int64_t w, int64_t h) {
    @autoreleasepool {
        if (w < 320 || h < 240 || w > 4096 || h > 4096) return 0;
        if (![NSThread isMainThread]) return 0;
        // Our manual event pump skips -run. Finish launching only when we
        // create the application, leaving an embedding host in charge of its own.
        if (NSApp == nil) {
            [NSApplication sharedApplication];
            [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
            [NSApp finishLaunching];
        }

        NSString *nsTitle = @"KOffice";
        if (title.data && title.len > 0) {
            nsTitle = [[NSString alloc] initWithBytes:title.data
                                               length:(NSUInteger)title.len
                                             encoding:NSUTF8StringEncoding];
        }

        NSRect rect = NSMakeRect(120, 120, (CGFloat)w, (CGFloat)h);
        NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                  NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
        NSWindow *win = [[NSWindow alloc] initWithContentRect:rect
                                                    styleMask:style
                                                      backing:NSBackingStoreBuffered
                                                        defer:NO];
        // kgpui_host_win_box owns the window through ARC. AppKit's default
        // release on close would release it again when the box is torn down.
        [win setReleasedWhenClosed:NO];
        [win setTitle:nsTitle];
        [win setAcceptsMouseMovedEvents:YES];

        KgpuiMetalView *view = [[KgpuiMetalView alloc] initWithFrame:NSMakeRect(0, 0, (CGFloat)w, (CGFloat)h)];
        [win setContentView:view];
        [win setDelegate:view];
        [win makeFirstResponder:view];
        [win makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];

        kgpui_host_win_box *box = (kgpui_host_win_box *)calloc(1, sizeof(kgpui_host_win_box));
        if (!box) return 0;
        box->window = win;
        box->view = view;
        return (int64_t)(uintptr_t)box;
    }
}

uint8_t kgpui_host_window_is_open(int64_t handle) {
    @autoreleasepool {
        if (handle == 0) return 0;
        kgpui_host_win_box *box = (kgpui_host_win_box *)(uintptr_t)handle;
        if (!box->view || !box->window) return 0;
        return (!box->view->_closed && [box->window isVisible]) ? 1 : 0;
    }
}

uint8_t kgpui_host_window_present(int64_t handle, int64_t w, int64_t h, kgpui_bytes rgba) {
    @autoreleasepool {
        if (handle == 0 || !rgba.data || rgba.len < w * h * 4) return 0;
        kgpui_host_win_box *box = (kgpui_host_win_box *)(uintptr_t)handle;
        if (!box->view || box->view->_closed) return 0;
        return [box->view presentRGBA:rgba.data width:w height:h] ? 1 : 0;
    }
}

int64_t kgpui_host_window_poll_event(int64_t handle, kgpui_i64s out_meta, kgpui_bytes out_key, kgpui_bytes out_text) {
    @autoreleasepool {
        if (handle == 0 || !out_meta.data || out_meta.len < 7) return -1;
        kgpui_host_win_box *box = (kgpui_host_win_box *)(uintptr_t)handle;
        if (!box->view || !box->window || box->view->_closed || ![box->window isVisible]) return -1;

        // Pump pending AppKit events (wait up to 8ms when queue is empty so CPU stays cool)
        NSDate *until = (box->view->_qcount > 0)
            ? [NSDate distantPast]
            : [NSDate dateWithTimeIntervalSinceNow:0.008];
        for (int i = 0; i < 16; i++) {
            NSEvent *ev = [NSApp nextEventMatchingMask:NSEventMaskAny
                                             untilDate:(i == 0 ? until : [NSDate distantPast])
                                                inMode:NSDefaultRunLoopMode
                                               dequeue:YES];
            if (!ev) break;
            [NSApp sendEvent:ev];
        }
        [NSApp updateWindows];

        if (box->view->_closed || ![box->window isVisible]) return -1;

        // Optional metadata also reaches idle polls, including a preference
        // change while an animation is in flight. Older callers pass 7 slots.
        if (out_meta.len >= 8) {
            out_meta.data[7] = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion ? 1 : 0;
        }
        kgpui_queued_event qev;
        if (![box->view dequeueEvent:&qev]) return 0;

        out_meta.data[0] = qev.kind;
        out_meta.data[1] = qev.x;
        out_meta.data[2] = qev.y;
        out_meta.data[3] = qev.delta_y;
        out_meta.data[4] = qev.mods;

        int64_t klen = qev.key_len;
        if (out_key.data && out_key.len > 0 && klen > 0) {
            if (klen > out_key.len) klen = out_key.len;
            memcpy(out_key.data, qev.key, (size_t)klen);
        } else {
            klen = 0;
        }
        out_meta.data[5] = klen;

        int64_t tlen = qev.text_len;
        if (out_text.data && out_text.len > 0 && tlen > 0) {
            if (tlen > out_text.len) tlen = out_text.len;
            memcpy(out_text.data, qev.text, (size_t)tlen);
        } else {
            tlen = 0;
        }
        out_meta.data[6] = tlen;
        return 1;
    }
}

uint8_t kgpui_host_window_close(int64_t handle) {
    @autoreleasepool {
        if (handle == 0) return 0;
        kgpui_host_win_box *box = (kgpui_host_win_box *)(uintptr_t)handle;
        if (box->view) box->view->_closed = YES;
        if (box->window) {
            [box->window setDelegate:nil];
            [box->window close];
            box->window = nil;
        }
        box->view = nil;
        free(box);
        return 1;
    }
}

int64_t kgpui_host_open_file_dialog(kgpui_bytes out_path) {
    @autoreleasepool {
        if (!out_path.data || out_path.len <= 0) return 0;
        if (!NSApp) return 0;
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        [panel setCanChooseFiles:YES];
        [panel setCanChooseDirectories:NO];
        [panel setAllowsMultipleSelection:NO];
        if ([panel runModal] != NSModalResponseOK) return 0;
        NSURL *url = [[panel URLs] firstObject];
        if (!url) return 0;
        const char *u = [[url path] UTF8String];
        if (!u) return 0;
        int64_t n = (int64_t)strlen(u);
        if (n > out_path.len) n = out_path.len;
        memcpy(out_path.data, u, (size_t)n);
        return n;
    }
}

int64_t kgpui_host_save_file_dialog(kgpui_bytes suggested, kgpui_bytes out_path) {
    @autoreleasepool {
        if (!out_path.data || out_path.len <= 0) return 0;
        if (!NSApp) return 0;
        NSSavePanel *panel = [NSSavePanel savePanel];
        if (suggested.data && suggested.len > 0) {
            NSString *name = [[NSString alloc] initWithBytes:suggested.data length:(NSUInteger)suggested.len encoding:NSUTF8StringEncoding];
            if (name) [panel setNameFieldStringValue:name];
        }
        if ([panel runModal] != NSModalResponseOK) return 0;
        NSURL *url = [panel URL];
        if (!url) return 0;
        const char *u = [[url path] UTF8String];
        if (!u) return 0;
        int64_t n = (int64_t)strlen(u);
        if (n > out_path.len) n = out_path.len;
        memcpy(out_path.data, u, (size_t)n);
        return n;
    }
}

// Legacy single-frame convenience API (kept for backward compatibility)
uint8_t kgpui_host_open_window(kgpui_bytes title, int64_t w, int64_t h, kgpui_bytes rgba, int64_t max_frames) {
    int64_t hwin = kgpui_host_window_create(title, w, h);
    if (hwin == 0) return 0;
    kgpui_host_window_present(hwin, w, h, rgba);
    int64_t meta[7] = {0};
    uint8_t key_buf[32] = {0};
    uint8_t text_buf[256] = {0};
    kgpui_i64s ms = { meta, 7 };
    kgpui_bytes ks = { key_buf, 32 };
    kgpui_bytes ts = { text_buf, 256 };
    int64_t frames = 0;
    while (kgpui_host_window_is_open(hwin)) {
        int64_t rc = kgpui_host_window_poll_event(hwin, ms, ks, ts);
        if (rc < 0) break;
        if (rc > 0 && meta[0] == KGPUI_EVT_KEY_DOWN && meta[5] == 6 && memcmp(key_buf, "Escape", 6) == 0) {
            break;
        }
        frames++;
        if (max_frames > 0 && frames >= max_frames) break;
    }
    kgpui_host_window_close(hwin);
    return 1;
}
