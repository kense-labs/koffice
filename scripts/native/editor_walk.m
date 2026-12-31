// Persistent AppKit SDK host for Bombadil's external protocol. Mouse events
// are delivered only to this window. The host never activates another app.
#import <Cocoa/Cocoa.h>
#import <CommonCrypto/CommonDigest.h>
#import "koffice.h"
#define REQUIRE(x) do { if (!(x)) { fprintf(stderr,"line %d: %s\n",__LINE__,#x); exit(2); } } while(0)
static ko_bytes buffer(NSData *data) { return (ko_bytes){(uint8_t*)data.bytes, data.length}; }
static ko_bytes utf(NSString *s) { return buffer([s dataUsingEncoding:NSUTF8StringEncoding]); }
static NSString *digest(NSData *data) {
    unsigned char bytes[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes,(CC_LONG)data.length,bytes);
    char out[65];
    for (int i=0;i<32;i++) snprintf(out+2*i,3,"%02x",bytes[i]);
    return @(out);
}
static void emit(NSDictionary *row) {
    NSData *raw=[NSJSONSerialization dataWithJSONObject:row options:0 error:nil];
    REQUIRE(raw);
    fwrite(raw.bytes,1,raw.length,stdout);
    puts("");
    fflush(stdout);
}

// Dispatch on mouse-down, avoiding the blocking AppKit tracking loop.
@interface ToolbarButton : NSButton
@end
@implementation ToolbarButton
- (BOOL)acceptsFirstMouse:(NSEvent*)e { return YES; }
- (void)mouseDown:(NSEvent*)event {
    if (self.enabled) [self sendAction:self.action to:self.target];
}
@end

@interface WalkView : NSView
@property int64_t session, editor, revision;
@property NSInteger events;
@property NSString *kind, *command;
@property int value, dark;
@property NSImageView *frameView;
@property NSTextField *status;
@property NSArray<NSButton*> *buttons;

@end
@implementation WalkView
- (void)paint {
    NSBitmapImageRep *rep=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:640 pixelsHigh:400
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace
        bitmapFormat:NSBitmapFormatAlphaNonpremultiplied bytesPerRow:2560 bitsPerPixel:32];
    ko_bytes out={rep.bitmapData,640*400*4};
    REQUIRE(ko_v1_editor_render(self.editor,out)==out.len);
    NSImage *image=[[NSImage alloc] initWithSize:NSMakeSize(640,400)];
    [image addRepresentation:rep];
    self.frameView.image=image;
    self.status.stringValue=[NSString stringWithFormat:@"%@  ·  %lld",self.kind,self.revision];
    [self.window display];
}
- (void)apply:(NSButton*)button {
    self.command=button.title;
    int64_t idn=self.session, rev=self.revision;
    REQUIRE(ko_v1_editor_configure(self.editor,self.dark,0,0)==KO_OK);
    if ([button.title isEqual:@"Undo"]) self.revision=ko_v1_session_undo(idn,rev);
    else if ([button.title isEqual:@"Redo"]) self.revision=ko_v1_session_redo(idn,rev);
    else {
        NSString *label=[NSString stringWithFormat:@"编辑 %d",self.value];
        NSDictionary *op;
        if ([self.kind isEqual:@"xlsx"])
            op=@{@"action":@"set_cell",@"sheet":@0,@"row":@(self.value%8+8),@"col":@1,@"text":label};
        else if ([self.kind isEqual:@"pdf"])
            op=@{@"action":@"rotate_pdf",@"delta":@(90*(1+self.value%3))};
        else op=@{@"action":[self.kind isEqual:@"pptx"] ? @"add_slide" : @"type_text",@"text":label};
        NSData *json=[NSJSONSerialization dataWithJSONObject:op options:0 error:nil];
        self.revision=ko_v1_editor_dispatch(self.editor,idn,rev,buffer(json));
    }
    REQUIRE(self.revision==rev+1 && self.revision==ko_v1_session_revision(idn));
    self.events++;
}
- (void)click:(NSDictionary*)request {
    NSString *name=request[@"command"];
    self.value=[request[@"value"] intValue];
    self.dark=[request[@"dark"] intValue];
    self.command=nil;
    NSUInteger index=[@[@"Edit",@"Undo",@"Redo"] indexOfObject:name];
    REQUIRE(index<3 && self.window.visible);
    NSButton *target=self.buttons[index];
    NSPoint location=[target convertPoint:NSMakePoint(NSMidX(target.bounds),NSMidY(target.bounds)) toView:nil];
    REQUIRE([self hitTest:location]==target);
    NSInteger before=self.events;
    for (int up=0;up<2;up++) {
        NSEvent *e=[NSEvent mouseEventWithType:up?NSEventTypeLeftMouseUp:NSEventTypeLeftMouseDown
            location:location modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
            windowNumber:self.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:up?0:1];
        [self.window sendEvent:e];
    }
    REQUIRE(self.events==before+1 && [self.command isEqual:name]);
}
- (NSString*)snapshot {
    int64_t len=ko_v1_session_export(self.session,self.revision,(ko_bytes){NULL,0});
    REQUIRE(len>0 && len<64*1024*1024);
    NSMutableData *data=[NSMutableData dataWithLength:len];
    REQUIRE(ko_v1_session_export(self.session,self.revision,(ko_bytes){data.mutableBytes,len})==len);
    return digest(data);
}
@end

int main(int argc,char **argv) {
    @autoreleasepool {
        REQUIRE(argc==6);
        int limit=atoi(argv[4]);
        BOOL negative=atoi(argv[5])!=0;
        emit(@{@"type":@"initialized",@"protocol":@0,@"name":@"koffice-appkit",@"stall_timeout_ms":@60000});
        k_init(argc,argv);
        int64_t rt=ko_v1_runtime_create();
        REQUIRE(rt>0 && ko_v1_runtime_fonts(rt,utf(@(argv[1])))==0);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];
        NSPanel *w=[[NSPanel alloc] initWithContentRect:NSMakeRect(0,0,640,444)
            styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
        w.hidesOnDeactivate=NO;
        w.floatingPanel=NO;
        WalkView *v=[[WalkView alloc] initWithFrame:NSMakeRect(0,0,640,444)];
        v.kind=@(argv[2]);
        NSData *seed=[NSData dataWithContentsOfFile:@(argv[3])];
        v.session=ko_v1_session_open(rt,utf(v.kind),buffer(seed),0);
        v.editor=ko_v1_editor_create(v.session,0);
        REQUIRE(v.session>0 && v.editor>0 && ko_v1_editor_attach(v.editor,640,400)==0);
        w.title=[@"KOffice · Bombadil · " stringByAppendingString:v.kind];
        w.contentView=v;
        v.frameView=[[NSImageView alloc] initWithFrame:NSMakeRect(0,0,640,400)];
        [v addSubview:v.frameView];
        NSMutableArray *buttons=[NSMutableArray array];
        for (NSString *title in @[@"Edit",@"Undo",@"Redo"]) {
            NSButton *b=[ToolbarButton buttonWithTitle:title target:v action:@selector(apply:)];
            b.frame=NSMakeRect(10+100*buttons.count,407,96,30);
            [v addSubview:b];
            [buttons addObject:b];
        }
        v.buttons=buttons;
        v.status=[NSTextField labelWithString:@""];
        v.status.frame=NSMakeRect(330,410,286,20);
        [v addSubview:v.status];
        [w center];
        [w orderFront:nil];
        [v paint];
        REQUIRE(w.isVisible && w.windowNumber>0 && [digest(seed) isEqual:[v snapshot]]);
        NSString *original=digest(seed), *edited=nil;
        char line[4096];
        for(int i=0;i<=limit;i++) @autoreleasepool {
            if (i) {
                REQUIRE(fgets(line,sizeof line,stdin));
                NSDictionary *m=[NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:line length:strlen(line)] options:0 error:nil];
                REQUIRE([m[@"type"] isEqual:@"apply_action"]);
                [v click:m[@"action"][@"Click"]];
            }
            NSString *hash=[v snapshot];
            if (i%4==1) edited=hash;
            if (i%4==3) REQUIRE([hash isEqual:edited]);
            if (i==1 || i%257==0 || i==limit) {
                [v paint];
                [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
            }
            emit(@{@"type":@"state",@"state":@{@"step":@(i),@"limit":@(limit),@"revision":@(v.revision),
                @"kind":v.kind,@"visible":@(w.isVisible && w.windowNumber>0),@"baseline":@([hash isEqual:original]),
                @"command":v.command ?: @"",@"value":@(v.value),@"dark":@(v.dark),@"digest":hash,
                @"failure":(negative && i==1) ? @"negative" : NSNull.null}});
            if (negative && i==1) break;
        }
        REQUIRE(fgets(line,sizeof line,stdin) && strstr(line,"terminate"));
        REQUIRE(ko_v1_editor_detach(v.editor)==0 && ko_v1_editor_destroy(v.editor)==0);
        REQUIRE(ko_v1_session_close(v.session,1)==0 && ko_v1_runtime_destroy(rt)==0);
        [w orderOut:nil];
        k_exit();
    }
}
