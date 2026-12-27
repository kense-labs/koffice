// Exercise the actual responder without creating a window or posting global input.
#import "../../packages/kgpui/c_src/kgpui_macos.m"

static BOOL check(KgpuiMetalView *view, unsigned short key, NSEventModifierFlags flags, NSString *chars,
                  const char *expected, int64_t mods) {
    NSEvent *event = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags
        timestamp:1 windowNumber:0 context:nil characters:chars charactersIgnoringModifiers:chars
        isARepeat:NO keyCode:key];
    [view keyDown:event];
    kgpui_queued_event ev = {0};
    return [view dequeueEvent:&ev] && ev.kind == KGPUI_EVT_KEY_DOWN && ev.mods == mods &&
        ev.key_len == strlen(expected) && !memcmp(ev.key,expected,ev.key_len) && ![view dequeueEvent:&ev];
}

int main(void) {
    @autoreleasepool {
        KgpuiMetalView *view = [[KgpuiMetalView alloc] initWithFrame:NSMakeRect(0,0,640,480)];
        NSEventModifierFlags ctrl = NSEventModifierFlagControl;
        NSEventModifierFlags shift = NSEventModifierFlagShift;
        if (!check(view,48,ctrl,@"\t","Tab",2)) return 1;
        if (!check(view,48,ctrl | shift,@"\x19","Tab",6)) return 2;
        if (!check(view,48,0,@"\t","Tab",0)) return 3;
        if (!check(view,48,shift,@"\x19","Tab",4)) return 4;
        if (!check(view,1,ctrl,@"s","s",2)) return 5;
    }
    return 0;
}
