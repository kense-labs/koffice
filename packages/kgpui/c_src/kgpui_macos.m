#include <stdint.h>
#include <string.h>
@import Cocoa;
@import Metal;
@import CoreGraphics;

typedef struct {
    uint8_t *data;
    int64_t len;
} kgpui_bytes;

// Real headless Apple Metal GPU device probe + RGBA8 MTLTexture upload verification.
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

// Read host macOS NSPasteboard UTF-8 clipboard safely into caller buffer.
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

// Open a real native macOS Cocoa NSWindow displaying KOffice's RGBA8 framebuffer.
uint8_t kgpui_host_open_window(kgpui_bytes title, int64_t w, int64_t h, kgpui_bytes rgba, int64_t max_frames) {
    @autoreleasepool {
        if (w < 1 || h < 1 || !rgba.data || rgba.len < w * h * 4) return 0;
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];

        NSString *nsTitle = @"KOffice";
        if (title.data && title.len > 0) {
            nsTitle = [[NSString alloc] initWithBytes:title.data length:(NSUInteger)title.len encoding:NSUTF8StringEncoding];
        }

        NSRect rect = NSMakeRect(120, 120, (CGFloat)w, (CGFloat)h);
        NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                  NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
        NSWindow *win = [[NSWindow alloc] initWithContentRect:rect styleMask:style backing:NSBackingStoreBuffered defer:NO];
        [win setTitle:nsTitle];

        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGDataProviderRef prov = CGDataProviderCreateWithData(NULL, rgba.data, (size_t)(w * h * 4), NULL);
        CGImageRef cgImg = CGImageCreate((size_t)w, (size_t)h, 8, 32, (size_t)(w * 4), cs,
                                         kCGBitmapByteOrderDefault | kCGImageAlphaLast,
                                         prov, NULL, false, kCGRenderingIntentDefault);
        NSImage *img = [[NSImage alloc] initWithCGImage:cgImg size:NSMakeSize((CGFloat)w, (CGFloat)h)];
        NSImageView *view = [[NSImageView alloc] initWithFrame:NSMakeRect(0, 0, (CGFloat)w, (CGFloat)h)];
        [view setImage:img];
        [view setImageScaling:NSImageScaleProportionallyUpOrDown];
        [win setContentView:view];
        [win makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];

        int64_t frames = 0;
        while ([win isVisible]) {
            NSEvent *ev = [NSApp nextEventMatchingMask:NSEventMaskAny
                                             untilDate:[NSDate dateWithTimeIntervalSinceNow:0.016]
                                                inMode:NSDefaultRunLoopMode
                                               dequeue:YES];
            if (ev) {
                if ([ev type] == NSEventTypeKeyDown && [ev keyCode] == 53) { // Escape closes window
                    [win close];
                    break;
                }
                [NSApp sendEvent:ev];
            }
            frames++;
            if (max_frames > 0 && frames >= max_frames) {
                [win close];
                break;
            }
        }
        CGImageRelease(cgImg);
        CGDataProviderRelease(prov);
        CGColorSpaceRelease(cs);
        return 1;
    }
}
