// Native consumer for the Studio journeys. Requests and observations travel
// over local pipes. All mouse events stay in this process.
#import <Cocoa/Cocoa.h>
#define CHECK(x) do { if (!(x)) { fprintf(stderr,"Studio failed at %d: %s\n",__LINE__,#x); exit(2); } } while (0)
@interface Studio : NSObject
@property NSWindow *window;
@property NSTextField *field, *status, *warning;
@property NSImageView *preview;
@property NSMutableDictionary<NSString*,NSButton*> *buttons;
@property NSView *line;
@property NSString *last;
@end
@implementation Studio
- (void)invoke:(NSButton*)b { self.last=b.identifier; }
- (NSButton*)add:(NSString*)name title:(NSString*)title x:(int)x {
    NSButton *b=[NSButton buttonWithTitle:title target:self action:@selector(invoke:)];
    b.identifier=name;
    b.frame=NSMakeRect(x,542,104,30);
    self.buttons[name]=b;
    [self.window.contentView addSubview:b];
    return b;
}
- (void)press:(NSButton*)b {
    NSWindow *w=self.window;
    CHECK(w.isKeyWindow && !b.hidden && b.enabled && b.window==w);
    self.last=nil;
    NSPoint center=[b convertPoint:NSMakePoint(NSMidX(b.bounds),NSMidY(b.bounds)) toView:nil];
    for (int up=0; up<2; up++) {
        NSEvent *e=[NSEvent mouseEventWithType:up ? NSEventTypeLeftMouseUp : NSEventTypeLeftMouseDown
            location:center modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
            windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1 pressure:up ? 0 : 1];
        [NSApp postEvent:e atStart:NO];
    }
    NSDate *end=[NSDate dateWithTimeIntervalSinceNow:4];
    while (!self.last && end.timeIntervalSinceNow>0) {
        NSEvent *e=[NSApp nextEventMatchingMask:NSEventMaskAny untilDate:end inMode:NSDefaultRunLoopMode dequeue:YES];
        CHECK(e);
        [NSApp sendEvent:e];
    }
    CHECK([self.last isEqual:b.identifier]);
}
- (void)open:(NSString*)ext {
    self.buttons=[NSMutableDictionary dictionary];
    self.window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,900,580)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    NSWindow *w=self.window;
    w.title=@"KOffice Studio · 测试宿主";
    w.appearance=[NSAppearance appearanceNamed:NSAppearanceNameAqua];
    int rgb=[ext isEqual:@"docx"] ? 0x185abd : [ext isEqual:@"xlsx"] ? 0x107c41 : 0xc43e1c;
    NSColor *accent=[NSColor colorWithSRGBRed:(rgb>>16)/255.0 green:((rgb>>8)&255)/255.0 blue:(rgb&255)/255.0 alpha:1];
    for (NSString *tab in @[@"A",@"B"]) {
        NSButton *b=[self add:tab title:[tab stringByAppendingPathExtension:ext] x:[tab isEqual:@"A"] ? 10 : 116];
        b.contentTintColor=accent;
    }
    self.line=[[NSView alloc] initWithFrame:NSMakeRect(10,539,104,2)];
    self.line.wantsLayer=YES;
    self.line.layer.backgroundColor=accent.CGColor;
    [w.contentView addSubview:self.line];
    [self add:@"undo" title:@"撤销" x:230];
    [self add:@"redo" title:@"重做" x:336];
    [self add:@"save" title:@"保存" x:442].bezelColor=accent;
    [self add:@"open" title:@"重新打开" x:548];
    [[self add:@"reject" title:@"拒绝写入" x:665] setButtonType:NSButtonTypeSwitch];
    self.field=[[NSTextField alloc] initWithFrame:NSMakeRect(12,502,630,26)];
    self.field.textColor=accent;
    self.field.placeholderString=[ext isEqual:@"pptx"] ? @"演讲者备注" : [ext isEqual:@"xlsx"] ? @"A1" : @"文末追加";
    [w.contentView addSubview:self.field];
    self.status=[NSTextField labelWithString:@""];
    self.status.frame=NSMakeRect(785,546,100,22);
    [w.contentView addSubview:self.status];
    self.warning=[NSTextField labelWithString:@""];
    self.warning.frame=NSMakeRect(12,476,855,24);
    [w.contentView addSubview:self.warning];
    self.preview=[[NSImageView alloc] initWithFrame:NSMakeRect(0,0,900,470)];
    self.preview.imageScaling=NSImageScaleProportionallyUpOrDown;
    [w.contentView addSubview:self.preview];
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
static NSString *hex(NSColor *c) {
    c=[c colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    CHECK(c);
    return [NSString stringWithFormat:@"#%02x%02x%02x",(int)round(c.redComponent*255),
        (int)round(c.greenComponent*255),(int)round(c.blueComponent*255)];
}
- (NSDictionary*)handle:(NSDictionary*)r {
    NSWindow *w=self.window;
    NSString *key=r[@"key"];
    if ([key isEqual:@"refresh"]) {
        self.field.stringValue=r[@"value"];
        self.preview.image=[[NSImage alloc] initWithContentsOfFile:@"preview.png"];
        CHECK(self.preview.image && self.preview.image.size.width>0);
        for (NSString *t in @[@"A",@"B"]) self.buttons[t].image=[r[t] boolValue] ?
            [NSImage imageNamed:NSImageNameStatusAvailable] : nil;
        self.line.frameOrigin=NSMakePoint(self.buttons[r[@"active"]].frame.origin.x,539);
        self.status.stringValue=[r[r[@"active"]] boolValue] ? @"未保存" : @"已保存";
        self.warning.stringValue=[r[@"error"] boolValue] ? @"无法保存此文件。修改仍保留在当前标签页，请重试或放弃修改。" : @"";
        CHECK(!self.preview.hidden && self.preview.window==w && !NSIsEmptyRect(self.preview.visibleRect));
        self.buttons[@"undo"].enabled=[r[@"undo"] boolValue];
        self.buttons[@"redo"].enabled=[r[@"redo"] boolValue];
    } else if ([key isEqual:@"type"]) {
        CHECK([w makeFirstResponder:self.field]);
        NSText *editor=self.field.currentEditor;
        CHECK(editor && w.firstResponder==editor);
        [editor selectAll:nil];
        if ([r[@"append"] boolValue]) [editor moveToEndOfDocument:nil];
        [editor insertText:r[@"value"]];
        CHECK([w makeFirstResponder:nil]);
    } else {
        [self press:self.buttons[key]];
    }
    [w display];

    return @{@"window":@(w.windowNumber),@"value":self.field.stringValue,
        @"a":self.buttons[@"A"].title,@"b":self.buttons[@"B"].title,
        @"A":@(self.buttons[@"A"].image!=nil),@"B":@(self.buttons[@"B"].image!=nil),
        @"undo":@(self.buttons[@"undo"].enabled),@"reject":@((BOOL)(self.buttons[@"reject"].state==NSControlStateValueOn)),
        @"warning":self.warning.stringValue,@"status":self.status.stringValue,
        @"light":@([w.effectiveAppearance.name isEqual:NSAppearanceNameAqua]),
        @"colors":@[hex(self.field.textColor),hex(self.buttons[@"save"].bezelColor),
            hex(self.buttons[@"A"].contentTintColor),hex([NSColor colorWithCGColor:self.line.layer.backgroundColor])],
        @"chrome":@(w.toolbar!=nil),@"active":@(self.line.frame.origin.x==10)};
}
@end
int main(int argc, char **argv) {
    @autoreleasepool {
        CHECK(argc==2);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];
        Studio *app=[Studio new];
        [app open:@(argv[1])];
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
