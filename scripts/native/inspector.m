// AppKit consumer for the document inspector. Only reads its private workspace.
#import <Cocoa/Cocoa.h>
#define CHECK(x) do { if (!(x)) { fprintf(stderr,"Inspector failed at %d: %s\n",__LINE__,#x); exit(2); } } while (0)

@interface Trigger : NSButton
@end
@implementation Trigger
- (BOOL)acceptsFirstResponder { return self.enabled; }
@end

@interface Inspector : NSObject<NSTextFieldDelegate>
@property NSWindow *window;
@property NSImageView *preview;
@property NSBox *dialog, *menu;
@property NSTextField *name, *query, *output;
@property NSButton *owner, *font, *nested, *origin, *apply, *cancel, *undo;
@property NSMutableDictionary<NSString*,NSButton*> *files;
@property NSArray<NSButton*> *options;
@property NSString *selection;
@property NSView *pressed;
@property BOOL pdf;
@end

@implementation Inspector
- (NSButton*)button:(NSString*)title in:(NSView*)parent x:(int)x y:(int)y {
    NSButton *b=[Trigger buttonWithTitle:title target:self action:@selector(invoke:)];
    b.frame=NSMakeRect(x,y,176,30);
    b.alignment=NSTextAlignmentCenter;
    [parent addSubview:b];
    return b;
}
- (void)open:(NSString*)ext {
    self.pdf=[ext isEqual:@"pdf"];
    self.window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,820,520)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    NSWindow *w=self.window;
    w.appearance=[NSAppearance appearanceNamed:NSAppearanceNameAqua];
    w.title=@"KOffice · Document Inspector";
    NSView *v=w.contentView;
    self.preview=[[NSImageView alloc] initWithFrame:NSMakeRect(0,0,820,464)];
    self.preview.imageScaling=NSImageScaleProportionallyUpOrDown;
    [v addSubview:self.preview];
    self.owner=[self button:self.pdf ? @"Organize PDF pages" : @"Format" in:v x:12 y:477];
    self.dialog=[[NSBox alloc] initWithFrame:NSMakeRect(194,156,432,272)];
    self.dialog.title=self.owner.title;
    self.dialog.accessibilitySubrole=NSAccessibilityDialogSubrole;
    self.dialog.boxType=NSBoxCustom;
    self.dialog.fillColor=NSColor.windowBackgroundColor;
    self.dialog.cornerRadius=10;
    self.dialog.hidden=YES;
    [v addSubview:self.dialog];
    NSView *body=self.dialog.contentView;
    NSTextField *title=[NSTextField labelWithString:self.owner.title];
    title.font=[NSFont boldSystemFontOfSize:15];
    title.frame=NSMakeRect(16,202,360,24);
    [body addSubview:title];
    self.output=[NSTextField labelWithString:@""];
    self.output.frame=NSMakeRect(400,480,390,24);
    [v addSubview:self.output];
    if (self.pdf) {
        self.undo=[self button:@"Undo" in:v x:200 y:477];
        self.undo.enabled=NO;
        self.files=[NSMutableDictionary dictionary];
        NSScrollView *list=[[NSScrollView alloc] initWithFrame:NSMakeRect(12,12,376,185)];
        list.accessibilityLabel=@"Choose a PDF to merge";
        list.hasVerticalScroller=YES;
        NSFileManager *fm=NSFileManager.defaultManager;
        NSArray *names=[[fm contentsOfDirectoryAtPath:@"." error:nil] sortedArrayUsingSelector:@selector(compare:)];
        NSView *rows=[[NSView alloc] initWithFrame:NSMakeRect(0,0,344,MAX(185,34*names.count))];
        for (NSString *file in names) {
            if (![file.pathExtension.lowercaseString isEqual:@"pdf"] || [file isEqual:@"quality.pdf"] ||
                ![[fm attributesOfItemAtPath:file error:nil].fileType isEqual:NSFileTypeRegular]) continue;
            NSButton *item=[self button:file in:rows x:8 y:4+34*self.files.count];
            item.frameSize=NSMakeSize(320,30);
            self.files[file]=item;
        }
        list.documentView=rows;
        [body addSubview:list];
    } else {
        self.font=[self button:@"Font" in:v x:200 y:477];
        self.output.accessibilityLabel=@"Selected font";
        self.name=[[NSTextField alloc] initWithFrame:NSMakeRect(16,152,176,30)];
        self.name.delegate=self;
        self.name.bezelStyle=NSTextFieldRoundedBezel;
        self.name.placeholderString=@"Name";
        self.name.accessibilityLabel=@"Name";
        [body addSubview:self.name];
        self.nested=[self button:@"Font" in:body x:208 y:152];
        for (NSButton *b in @[self.font,self.nested]) {
            b.accessibilityRole=NSAccessibilityComboBoxRole;
            b.bordered=NO;
            b.wantsLayer=YES;
            b.layer.cornerRadius=6;
            b.layer.backgroundColor=NSColor.whiteColor.CGColor;
            b.layer.borderWidth=1;
            b.layer.borderColor=[NSColor colorWithWhite:0.8 alpha:1].CGColor;
        }
        self.apply=[self button:@"Apply" in:body x:208 y:20];
        self.cancel=[self button:@"Cancel" in:body x:16 y:20];
        self.cancel.accessibilityLabel=@"Idle action";
        self.menu=[[NSBox alloc] initWithFrame:NSMakeRect(198,306,210,164)];
        self.menu.title=@"Font";
        self.menu.accessibilityRole=NSAccessibilityListRole;
        self.menu.boxType=NSBoxCustom;
        self.menu.fillColor=NSColor.windowBackgroundColor;
        self.menu.hidden=YES;
        [v addSubview:self.menu];
        self.query=[[NSTextField alloc] initWithFrame:NSMakeRect(4,92,176,26)];
        self.query.delegate=self;
        self.query.placeholderString=@"Search fonts";
        [self.menu.contentView addSubview:self.query];
        self.options=@[[self button:@"Sans serif" in:self.menu.contentView x:4 y:56],
                       [self button:@"Serif" in:self.menu.contentView x:4 y:22]];
    }
    [w center];
    [w makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    NSDate *limit=[NSDate dateWithTimeIntervalSinceNow:6];
    while (!w.isKeyWindow && limit.timeIntervalSinceNow>0) {
        NSEvent *e=[NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:.05]
            inMode:NSDefaultRunLoopMode dequeue:YES];
        if (e) [NSApp sendEvent:e];
    }
    CHECK(w.isKeyWindow);
}
- (void)controlTextDidChange:(NSNotification*)notification {
    if (notification.object==self.query) [self filterOptions];
}
- (void)filterOptions {
    NSString *term=self.query.stringValue;
    for (NSButton *b in self.options) {
        NSString *keywords=[b.title isEqual:@"Sans serif"] ? @"Sans serif 无衬线 中文字体" : @"Serif 衬线";
        b.hidden=term.length && ![keywords localizedCaseInsensitiveContainsString:term];
    }
}
- (void)dismiss {
    if (self.menu && !self.menu.hidden) {
        self.menu.hidden=YES;
        [self.window makeFirstResponder:self.origin];
    } else if (!self.dialog.hidden) {
        self.dialog.hidden=YES;
        self.owner.enabled=self.font.enabled=YES;
        [self.window makeFirstResponder:self.owner];
    }
}
- (void)invoke:(NSButton*)b {
    self.pressed=b;
    if (b==self.owner) {
        self.dialog.hidden=NO;
        self.owner.enabled=self.font.enabled=NO;
        self.apply.enabled=NO;
        self.apply.accessibilityLabel=@"Pending action";
        self.apply.title=@"Loading…";
        [self.window makeFirstResponder:self.nested];
    } else if (b==self.font || b==self.nested) {
        self.origin=b;
        NSRect bounds=[b convertRect:b.bounds toView:self.window.contentView];
        self.menu.frameOrigin=NSMakePoint(bounds.origin.x,bounds.origin.y-164);
        self.menu.hidden=NO;
        self.query.stringValue=@"";
        [self filterOptions];
        [self.window makeFirstResponder:self.query];
    } else if ([self.options containsObject:b]) {
        self.origin.title=b.title;
        self.output.stringValue=[b.title.lowercaseString stringByReplacingOccurrencesOfString:@" " withString:@"-"];
        [self dismiss];
    } else if (b==self.cancel || b==self.apply) {
        if (b==self.apply) self.window.title=self.name.stringValue;
        [self dismiss];
    } else if (b==self.undo) {
        self.selection=nil;
        self.undo.enabled=NO;
    } else if (self.files[b.title]==b) {
        self.selection=b.title;
        self.undo.enabled=YES;
        [self dismiss];
    }
}
- (BOOL)control:(NSControl*)c textView:(NSTextView*)view doCommandBySelector:(SEL)command {
    if (command==@selector(cancelOperation:)) { [self dismiss]; return YES; }
    if (c==self.query && command==@selector(insertNewline:)) {
        for (NSButton *b in self.options) if (!b.hidden) { [self invoke:b]; break; }
        return YES;
    }
    return NO;
}
// Window-local input and measurements for the consumer's integration tests.
static NSPoint center(NSView *v) {
    return [v convertPoint:NSMakePoint(NSMidX(v.bounds),NSMidY(v.bounds)) toView:nil];
}
- (BOOL)reachable:(NSView*)v {
    return v && !v.hiddenOrHasHiddenAncestor && [self.window.contentView hitTest:center(v)]==v;
}
- (void)press:(NSView*)v {
    NSWindow *w=self.window;
    CHECK(v && w.keyWindow);
    [v scrollRectToVisible:v.bounds];
    [w display];
    CHECK([self reachable:v]);
    self.pressed=nil;
    for (int up=0; up<2; up++) {
        NSEvent *e=[NSEvent mouseEventWithType:up ? NSEventTypeLeftMouseUp : NSEventTypeLeftMouseDown
            location:center(v) modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
            windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1 pressure:up ? 0 : 1];
        [NSApp postEvent:e atStart:NO];
    }
    NSDate *end=[NSDate dateWithTimeIntervalSinceNow:3];
    while (v==self.name ? !self.name.currentEditor : self.pressed!=v) {
        NSEvent *e=[NSApp nextEventMatchingMask:NSEventMaskAny untilDate:end inMode:NSDefaultRunLoopMode dequeue:YES];
        CHECK(e && end.timeIntervalSinceNow>0);
        [NSApp sendEvent:e];
    }
}
- (NSDictionary*)handle:(NSDictionary*)r {
    NSString *key=r[@"key"];
    NSWindow *w=self.window;
    if ([key isEqual:@"refresh"]) {
        self.preview.image=[[NSImage alloc] initWithContentsOfFile:@"preview.png"];
        CHECK(self.preview.image && self.preview.image.size.width>0);
        if (!self.dialog.hidden && !self.pdf) {
            self.apply.enabled=YES;
            self.apply.title=@"Apply";
            self.apply.accessibilityLabel=@"Apply";
        }
        if (self.pdf) self.output.stringValue=r[@"widths"];
    } else if ([key isEqual:@"search"]) {
        CHECK(self.query.currentEditor && w.firstResponder==self.query.currentEditor);
        [self.query.currentEditor insertText:r[@"value"]];
    } else if ([key isEqual:@"escape"] || [key isEqual:@"enter"]) {
        BOOL esc=[key isEqual:@"escape"];
        NSString *s=esc ? @"\033" : @"\r";
        [NSApp sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
            timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
            characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:esc ? 53 : 36]];
    } else if ([key isEqual:@"owner"]) [self press:self.owner];
    else if ([key isEqual:@"file"]) [self press:self.files[r[@"name"]]];
    else if ([key isEqual:@"undo"]) [self press:self.undo];
    else if ([key isEqual:@"font"]) [self press:self.font];
    else if ([key isEqual:@"nested"]) [self press:self.nested];
    else if ([key isEqual:@"field"]) [self press:self.name];
    else CHECK(NO);
    [w display];
    CHECK(w.isKeyWindow);
    if ([key isEqual:@"field"]) {
        NSView *v=w.contentView;
        NSBitmapImageRep *rep=[v bitmapImageRepForCachingDisplayInRect:v.bounds];
        [v cacheDisplayInRect:v.bounds toBitmapImageRep:rep];
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext=[NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
        [[NSColor colorWithWhite:0.96 alpha:1] setFill];
        NSRectFillUsingOperation(v.bounds,NSCompositingOperationDestinationOver);
        [NSGraphicsContext restoreGraphicsState];
        CHECK([[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
            writeToFile:@"base-controls.png" atomically:YES]);
    }
    NSMutableArray *matches=[NSMutableArray array];
    for (NSButton *b in self.options) if ([self reachable:b]) [matches addObject:b.title];
    return @{@"window":@(w.windowNumber), @"ready":@(self.owner.enabled && self.preview.image!=nil),
        @"dialog":@(!self.dialog.hidden), @"file":self.selection ?: @"", @"output":self.output.stringValue,
        @"menu":@(self.menu && !self.menu.hidden), @"matches":matches, @"query":self.query.stringValue ?: @"",
        @"ownerFocus":@(w.firstResponder==self.owner), @"triggerFocus":@(w.firstResponder==self.font),
        @"nestedFocus":@(w.firstResponder==self.nested), @"fieldFocus":@(w.firstResponder==self.name.currentEditor),
        @"reachable":@([self reachable:self.name]), @"disabled":@(!self.apply.enabled && !self.apply.hiddenOrHasHiddenAncestor),
        @"idle":@(self.cancel.enabled && [self reachable:self.cancel]),
        @"pendingSize":NSStringFromSize(self.apply.frame.size), @"idleSize":NSStringFromSize(self.cancel.frame.size),
        @"nameHeight":@(self.name.frame.size.height), @"pickerHeight":@(self.nested.frame.size.height)};
}
@end
int main(int argc, char **argv) {
    @autoreleasepool {
        CHECK(argc==2);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];
        Inspector *app=[Inspector new];
        [app open:@(argv[1])];
        [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *e) {
            if (e.window==app.window && e.keyCode==53) { [app dismiss]; return nil; }
            return e;
        }];
        char buf[16384];
        while(fgets(buf,sizeof buf,stdin)) @autoreleasepool {
            NSDictionary *r=[NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:buf length:strlen(buf)] options:0 error:nil];
            CHECK(r);
            NSData *out=[NSJSONSerialization dataWithJSONObject:[app handle:r] options:0 error:nil];
            CHECK(out);
            fwrite(out.bytes,1,out.length,stdout);
            puts("");
            fflush(stdout);
        }
        [app.window orderOut:nil];
    }
    return 0;
}
