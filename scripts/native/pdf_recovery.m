// Disposable AppKit storage host. The only document it writes is saved.pdf
// in an empty test directory. Buttons are driven through the local event queue.
#import <Cocoa/Cocoa.h>
#include "koffice.h"
#define CHECK(x) do { if (!(x)) { fprintf(stderr,"PDF host failed at %d: %s\n",__LINE__,#x); exit(2); } } while (0)
static ko_bytes bytes(NSData *b) { return (ko_bytes){(uint8_t *)b.bytes,(int64_t)b.length}; }
static ko_bytes text(NSString *s) { return bytes([s dataUsingEncoding:NSUTF8StringEncoding]); }

@interface StorageHost : NSObject {
    NSWindow *window;
    NSImageView *page;
    NSButton *retry, *organize, *rotate, *accept, *save, *reopen, *undo;
    NSTextField *message;
    int64_t rt, doc, editor, refusal;
    int loads, clicks;
    BOOL failFirst, narrow;
    int width, height;
    NSBox *dialog;
    NSView *commands;
    NSButton *more;
    NSData *source;
    NSMutableDictionary *observed;
}
- (void)run:(NSString *)mode fonts:(NSString *)fonts;
@end

@implementation StorageHost
- (NSButton *)button:(NSString *)title left:(int)x width:(int)w {
    NSButton *b = [NSButton buttonWithTitle:title target:self action:@selector(invoke:)];
    b.frame = NSMakeRect(x, 510, w, 30);
    [window.contentView addSubview:b];
    return b;
}
- (void)render:(NSString *)name {
    NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
        pixelsWide:width pixelsHigh:height bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
        colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:4*width bitsPerPixel:32];
    ko_bytes pixels = {bitmap.bitmapData, 4*width*height};
    CHECK(ko_v1_editor_render(editor,pixels) == pixels.len);
    NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(width,height)];
    [image addRepresentation:bitmap];
    page.image = image;
    [window display];
    if (name) {
        NSData *raw = [NSData dataWithBytes:pixels.data length:pixels.len];
        CHECK([raw writeToFile:name options:NSDataWritingWithoutOverwriting error:nil]);
    }
}
- (void)load:(NSData *)data {
    loads++;
    doc = ko_v1_session_open(rt,text(@"pdf"),bytes(data),0);
    if (doc == KO_INVALID_FILE) {
        message.stringValue = @"Synthetic source failure";
        retry.hidden = NO;
        return;
    }
    CHECK(doc > 0 && ko_v1_storage_bind(doc,text(@"original")) == 0);
    editor = ko_v1_editor_create(doc,0);
    CHECK(editor > 0 && ko_v1_editor_attach(editor,width,height) == 0);
    CHECK(ko_v1_editor_configure(editor,0,1,0) == 0);
    retry.hidden = YES;
    message.stringValue = @"";
    organize.enabled = save.enabled = YES;
    undo.enabled = NO;
    [self render:loads == 2 ? @"recovered.rgba" : nil];
}
- (void)closeSession {
    CHECK(ko_v1_editor_detach(editor) == 0 && ko_v1_editor_destroy(editor) == 0);
    CHECK(ko_v1_session_close(doc,0) == 0);
}
- (void)writeDocument {
    int64_t revision = ko_v1_session_revision(doc);
    int64_t ticket = ko_v1_storage_begin(doc,revision,text(@"original"));
    CHECK(ticket > 0);
    int64_t n = ko_v1_storage_export(doc,ticket,bytes(nil));
    CHECK(n > 0 && n <= 10485760);
    NSMutableData *file = [NSMutableData dataWithLength:n];
    CHECK(ko_v1_storage_export(doc,ticket,bytes(file)) == n);
    if (refusal) {
        CHECK(ko_v1_storage_finish(doc,ticket,refusal,bytes(nil)) == refusal);
        CHECK(ko_v1_editor_detach(editor) == 0 && ko_v1_editor_destroy(editor) == 0);
        // The first phone save runs before any edits. A rejected clean
        // save must not invent an edit. Closing it would destroy the
        // session needed to exercise the following rotation.
        int64_t length = ko_v1_session_snapshot(doc,bytes(nil));
        CHECK(length > 0 && length < 65536);
        NSMutableData *snapshot = [NSMutableData dataWithLength:length];
        CHECK(ko_v1_session_snapshot(doc,bytes(snapshot)) == length);
        NSDictionary *state = [NSJSONSerialization JSONObjectWithData:snapshot options:0 error:nil];
        CHECK([state[@"dirty"] isEqual:@(revision != 0)]);
        if (revision == 0) {
            CHECK(narrow && [source isEqual:file]);
        } else {
            CHECK(ko_v1_session_close(doc,0) == KO_DIRTY);
        }
        editor = ko_v1_editor_create(doc,0);
        CHECK(editor > 0 && ko_v1_editor_attach(editor,width,height) == 0);
        CHECK(ko_v1_editor_configure(editor,0,1,0) == 0);
        message.stringValue = refusal == KO_REJECTED ? @"rejected" : @"refused";
        accept.hidden = NO;
        [self render:@"failure.rgba"];
        return;
    }
    CHECK([file writeToFile:@"saved.pdf" options:NSDataWritingWithoutOverwriting error:nil]);
    CHECK(ko_v1_storage_finish(doc,ticket,0,text(@"updated")) == 0);
    reopen.enabled = YES;
    [self render:@"success.rgba"];
}
- (void)invoke:(NSButton *)button {
    clicks++;
    if (button == more) {
        organize.hidden = NO;
    } else if (button == retry) [self load:source];
    else if (button == organize) {
        dialog.hidden = NO;
        rotate.hidden = NO;
        message.stringValue = @"Organize PDF Pages";
    } else if (button == rotate) {
        CHECK(ko_v1_session_execute(doc,0,text(@"{\"action\":\"rotate_pdf\",\"page\":0,\"delta\":90}")) == 1);
        undo.enabled = YES;
        dialog.hidden = YES;
        rotate.hidden = YES;
        [self writeDocument];
    } else if (button == undo) {
        CHECK(ko_v1_session_undo(doc,ko_v1_session_revision(doc)) >= 0);
        [self render:nil];
    } else if (button == accept) {
        refusal = 0;
        accept.hidden = YES;
        message.stringValue = @"";
    } else if (button == save) [self writeDocument];
    else if (button == reopen) {
        [self closeSession];
        [self load:[NSData dataWithContentsOfFile:@"saved.pdf"]];
    } else CHECK(0);
}
- (void)press:(NSButton *)button {
    CHECK(window.isKeyWindow && !button.hidden && button.enabled && button.window == window);
    [window display];
    NSPoint center = [button convertPoint:NSMakePoint(NSMidX(button.bounds),NSMidY(button.bounds)) toView:nil];
    int before = clicks;
    for (int up=0; up<2; up++) {
        NSEvent *e = [NSEvent mouseEventWithType:up ? NSEventTypeLeftMouseUp : NSEventTypeLeftMouseDown
            location:center modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
            windowNumber:window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:up ? 0 : 1];
        [NSApp postEvent:e atStart:NO];
    }
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:4];
    while (clicks == before) {
        NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:end inMode:NSDefaultRunLoopMode dequeue:YES];
        CHECK(e);
        [NSApp sendEvent:e];
    }
    CHECK(clicks == before+1);
}
- (void)run:(NSString *)mode fonts:(NSString *)fonts {
    source = [NSData dataWithContentsOfFile:@"input.pdf"];
    CHECK(source.length > 16 && ![NSFileManager.defaultManager fileExistsAtPath:@"saved.pdf"]);
    narrow = [mode isEqual:@"phone"];
    width = narrow ? 375 : 1280;
    height = narrow ? 812 : 900;
    failFirst = [mode isEqual:@"retry"];
    refusal = failFirst ? 0 : ([mode isEqual:@"reject"] || narrow) ? KO_REJECTED : KO_CANCELLED;
    rt = ko_v1_runtime_create();
    CHECK(rt > 0 && ko_v1_runtime_fonts(rt,text(fonts)) == 0);
    observed = [NSMutableDictionary dictionary];
    window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,920,550)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    window.title = @"KOffice PDF storage test";
    page = [[NSImageView alloc] initWithFrame:NSMakeRect(5,0,910,470)];
    [window.contentView addSubview:page];
    message = [NSTextField labelWithString:@""];
    message.frame = NSMakeRect(10,478,600,24);
    [window.contentView addSubview:message];
    retry = [self button:@"Retry" left:10 width:70];
    organize = [self button:@"Organize PDF pages" left:82 width:162];
    rotate = [self button:@"Rotate selected pages right" left:246 width:206];
    accept = [self button:@"Accept saves" left:454 width:120];
    save = [self button:@"Save" left:576 width:70];
    reopen = [self button:@"Reopen saved PDF" left:648 width:170];
    undo = [self button:@"Undo" left:820 width:88];
    retry.hidden = rotate.hidden = accept.hidden = YES;
    organize.enabled = save.enabled = reopen.enabled = undo.enabled = NO;
    if (narrow) {
        [window setContentSize:NSMakeSize(width,height)];
        page.frame = NSMakeRect(0,0,width,height);
        message.frame = NSMakeRect(10,685,340,24);
        more = [self button:@"More PDF tools" left:0 width:140];
        more.frame = NSMakeRect(180,740,180,30);
        organize.frame = NSMakeRect(180,709,180,30);
        organize.hidden = YES;
        save.frame = NSMakeRect(10,740,100,30);
        accept.frame = NSMakeRect(10,709,150,30);
        dialog = [[NSBox alloc] initWithFrame:NSMakeRect(24,400,327,180)];
        dialog.title = @"Organize PDF Pages";
        dialog.hidden = YES;
        [window.contentView addSubview:dialog];
        commands = [[NSView alloc] initWithFrame:NSMakeRect(8,58,270,40)];
        [dialog.contentView addSubview:commands];
        [rotate removeFromSuperview];
        rotate.frame = NSMakeRect(4,5,260,30);
        [commands addSubview:rotate];
    }
    [window center];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:6];
    while (!window.isKeyWindow && limit.timeIntervalSinceNow > 0) {
        NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]
            inMode:NSDefaultRunLoopMode dequeue:YES];
        if (e) [NSApp sendEvent:e];
    }
    CHECK(window.isKeyWindow);
    [self load:failFirst ? [source subdataWithRange:NSMakeRange(0,16)] : source];
    if (failFirst) {
        CHECK([message.stringValue isEqual:@"Synthetic source failure"]);
        observed[@"retry-available"] = @((BOOL)(!retry.hidden && retry.enabled));
        [self press:retry];
        CHECK(organize.enabled && retry.hidden);
    } else {
        if (narrow) {
            [self press:save];
            CHECK([message.stringValue isEqual:@"rejected"]);
            CHECK(rename("failure.rgba","manual.rgba") == 0);
            [self press:more];
        }
        [self press:organize];
        CHECK([message.stringValue isEqual:@"Organize PDF Pages"]);
        if (narrow) {
            [window display];
            NSRect area = [commands convertRect:commands.bounds toView:dialog];
            observed[@"inside"] = @((BOOL)(!dialog.hidden && NSContainsRect(dialog.bounds,area)
                && NSContainsRect(commands.bounds,rotate.frame)
                && NSContainsRect(window.contentView.bounds,dialog.frame)));
        }
        [self press:rotate];
        CHECK(!narrow || dialog.hidden);
        CHECK([message.stringValue isEqual:refusal == KO_REJECTED ? @"rejected" : @"refused"]);
        observed[@"last-saved-file-retained"] = @((BOOL)(!reopen.enabled && ![NSFileManager.defaultManager fileExistsAtPath:@"saved.pdf"]));
        observed[@"undo-available"] = @((BOOL)(undo.enabled && !undo.hidden));
        [self press:accept];
    }
    [self press:save];
    if ([mode isEqual:@"reject"]) [self press:reopen];
    observed[@"loads"] = @(loads);
    observed[@"window"] = @(window.windowNumber);
    CHECK([source isEqual:[NSData dataWithContentsOfFile:@"input.pdf"]]);
    [self closeSession];
    CHECK(ko_v1_runtime_destroy(rt) == 0);
    NSData *json = [NSJSONSerialization dataWithJSONObject:observed options:0 error:nil];
    fwrite(json.bytes,1,json.length,stdout);
    [window orderOut:nil];
}
@end

int main(int argc, char **argv) {
    @autoreleasepool {
        CHECK(argc == 3);
        k_init(argc,argv);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];
        [[[StorageHost alloc] init] run:@(argv[1]) fonts:@(argv[2])];
        k_exit();
    }
    return 0;
}
