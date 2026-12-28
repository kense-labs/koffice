// Linked only into a disposable copy of the macOS test executable. All input
// enters the application's normal event queue. No AX, global input, responder
// calls, selectors on the editor, or access to the files being edited.
@import Cocoa;

static void click(NSWindow *win, CGFloat x, CGFloat y) {
    NSView *content = win.contentView;
    NSPoint point = [content convertPoint:NSMakePoint(x, NSHeight(content.bounds) - y) toView:nil];
    for (int up = 0; up <= 1; ++up) {
        NSEvent *event = [NSEvent mouseEventWithType:up ? NSEventTypeLeftMouseUp : NSEventTypeLeftMouseDown
            location:point modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
            windowNumber:win.windowNumber context:nil eventNumber:0 clickCount:1 pressure:up ? 0 : 1];
        [NSApp postEvent:event atStart:NO];
    }
}

static void key(NSWindow *win, NSString *text, unsigned short code, NSEventModifierFlags mods) {
    for (int up = 0; up <= 1; ++up) {
        NSEvent *event = [NSEvent keyEventWithType:up ? NSEventTypeKeyUp : NSEventTypeKeyDown
            location:NSZeroPoint modifierFlags:mods timestamp:NSProcessInfo.processInfo.systemUptime
            windowNumber:win.windowNumber context:nil characters:text charactersIgnoringModifiers:text
            isARepeat:NO keyCode:code];
        [NSApp postEvent:event atStart:NO];
    }
}

static void reviewDocument(NSWindow *window) {
    // The independent review run opens only doc_01.docx at the default 90% zoom.
    // Aim at the second paragraph, so a hard-coded first-paragraph anchor fails.
    NSRect bounds = window.contentView.bounds;
    CGFloat right = NSWidth(bounds);
    CGFloat status = NSHeight(bounds) - 28;
    click(window, 430, 255);
    click(window, 316, 18); // Review tab in the Chinese ribbon.
    click(window, right - 220, status - 60);
    key(window, @"n", 45, 0);
    key(window, @"o", 31, 0);
    key(window, @"t", 17, 0);
    key(window, @"e", 14, 0);
    click(window, right - 46, status - 22); // Post.
    click(window, right - 220, 190); // Select the new thread.
    key(window, @"o", 31, 0);
    key(window, @"k", 40, 0);
    key(window, @"\r", 36, 0); // Submit reply with Return.
    click(window, right - 150, status - 22); // Resolve.
    key(window, @"s", 1, NSEventModifierFlagCommand);
    fprintf(stderr, "KOFFICE_APPKIT_REVIEW window=%ld\n", (long)window.windowNumber);
}

static void exercise(NSWindow *window) {
    if (![window.title isEqualToString:@"KOffice"] || !window.isVisible ||
        !window.isKeyWindow || window.firstResponder != window.contentView) return;
    static BOOL submitted = NO;
    if (submitted) return;
    submitted = YES;
    fprintf(stderr, "KOFFICE_APPKIT_READY window=%ld\n", (long)window.windowNumber);
    if ([NSProcessInfo.processInfo.environment[@"KOFFICE_APPKIT_SCENARIO"] isEqualToString:@"docx-review"]) {
        reviewDocument(window);
        return;
    }
    if ([NSProcessInfo.processInfo.environment[@"KOFFICE_APPKIT_SCENARIO"] isEqualToString:@"pptx-notes"]) {
        click(window, 400, 710);
        key(window, @"o", 31, 0);
        key(window, @"k", 40, 0);
        key(window, @"s", 1, NSEventModifierFlagCommand);
        fprintf(stderr, "KOFFICE_APPKIT_NOTES window=%ld\n", (long)window.windowNumber);
        return;
    }
    const NSEventModifierFlags cmd = NSEventModifierFlagCommand;
    NSString *scenario = NSProcessInfo.processInfo.environment[@"KOFFICE_APPKIT_SCENARIO"];
    if ([scenario hasPrefix:@"sheet-format-"]) {
        // Separate run-loop turns let the application present each state.
        BOOL close = ![scenario isEqualToString:@"sheet-format-open"];
        BOOL reopen = [scenario isEqualToString:@"sheet-format-return"];
        click(window, 970, 96);
        fprintf(stderr, "KOFFICE_FORMAT open %ld reduce=%d\n", (long)window.windowNumber,
                (int)NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion);
        if (close) {
            [NSTimer scheduledTimerWithTimeInterval:0.35 repeats:NO block:^(NSTimer *timer) {
                if (!window.isKeyWindow || window.firstResponder != window.contentView) return;
                click(window, 790, 163);
                fprintf(stderr, "KOFFICE_FORMAT close %ld\n", (long)window.windowNumber);
                if (reopen) {
                    [NSTimer scheduledTimerWithTimeInterval:0.35 repeats:NO block:^(NSTimer *next) {
                        if (!window.isKeyWindow || window.firstResponder != window.contentView) return;
                        key(window, @"\r", 36, 0);
                        fprintf(stderr, "KOFFICE_FORMAT return %ld\n", (long)window.windowNumber);
                    }];
                }
            }];
        }
        return;
    }
    if ([scenario isEqualToString:@"word-font"]) {
        click(window, 160, 230);
        key(window, @"\uf72b", 119, 0); // End, select one grapheme backwards.
        key(window, @"\uf702", 123, NSEventModifierFlagShift);
        click(window, 180, 52);
        key(window, @"h", 4, 0);
        key(window, @"a", 0, 0);
        key(window, @"n", 45, 0);
        key(window, @"s", 1, 0);
        key(window, @"\r", 36, 0);
        key(window, @"z", 6, cmd);
        key(window, @"z", 6, cmd | NSEventModifierFlagShift);
        key(window, @"s", 1, cmd);
        fprintf(stderr, "KOFFICE_FONT window=%ld width=%ld\n", (long)window.windowNumber,
                (long)NSWidth(window.contentView.bounds));
        return;
    }
    if ([scenario hasPrefix:@"word-proof-"]) {
        CGFloat width = NSWidth(window.contentView.bounds);
        click(window, 160, 230);
        key(window, @"\uf72b", 119, 0); // End
        key(window, @"\uf702", 123, NSEventModifierFlagShift);
        click(window, 56, 709);
        if (![scenario isEqualToString:@"word-proof-open"]) {
            click(window, width == 420 ? 364 : width - 50, 154);
            if ([scenario isEqualToString:@"word-proof-return"]) key(window, @"\r", 36, 0);
        }
        fprintf(stderr, "KOFFICE_PROOF window=%ld width=%ld\n", (long)window.windowNumber, (long)width);
        return;
    }
    if ([scenario isEqualToString:@"word-view"]) {
        CGFloat width = window.contentView.bounds.size.width;
        int pages = width == 320 ? 3 : width == 375 ? 2 : 0;
        for (int i = 0; i < pages; ++i) click(window, width - 49, 18);
        click(window, width == 320 ? 199 : width == 375 ? 246 : 340, 18);
        click(window, width == 320 ? 157 : width == 375 ? 185 : 204, 72); // Actual size.
        click(window, width == 320 ? 258 : width == 375 ? 304 : 336, 72); // Zoom in.
        fprintf(stderr, "KOFFICE_APPKIT_VIEW window=%ld width=%ld\n",
                (long)window.windowNumber, (long)width);
        return;
    }
    if ([scenario isEqualToString:@"word-find"]) {
        CGFloat width = window.contentView.bounds.size.width;
        // Find belongs to the References ribbon page. At narrow widths the
        // page itself is behind the top-tab next arrow.
        int nextSteps = width == 420 ? 0 : 2;
        CGFloat nextX = width == 420 ? 0 : width - 50;
        for (int i = 0; i < nextSteps; ++i) click(window, nextX, 18);
        click(window, width == 420 ? 245 : 145, 18);
        click(window, width == 320 ? 232 : width == 375 ? 287 : 332, 72);
        fprintf(stderr, "KOFFICE_APPKIT_FIND window=%ld width=%ld\n",
                (long)window.windowNumber, (long)width);
        return;
    }
    if ([scenario isEqualToString:@"word-minus"] || [scenario isEqualToString:@"word-plus"]) {
        NSSize size = window.contentView.bounds.size;
        CGFloat x = size.width - ([scenario isEqualToString:@"word-minus"] ? 148 : 22);
        click(window, x, size.height - 14);
        fprintf(stderr, "KOFFICE_APPKIT_ZOOM window=%ld width=%ld\n",
                (long)window.windowNumber, (long)size.width);
        return;
    }
    if ([scenario isEqualToString:@"pdf-text-edit"]) {
        click(window, 434, 15);
        click(window, 610, 260);
        key(window, @"a", 0, 0);
        key(window, @"b", 11, 0);
        key(window, @"d", 2, 0);
        key(window, @"\uf702", 123, 0);
        key(window, @"\uf702", 123, NSEventModifierFlagShift);
        key(window, @"c", 8, 0);
        key(window, @"z", 6, cmd);
        key(window, @"z", 6, cmd | NSEventModifierFlagShift);
        key(window, @"s", 1, cmd);
        key(window, @"x", 7, 0);
        key(window, @"\x7f", 51, 0);
        key(window, @"b", 11, 0);
        key(window, @"s", 1, cmd);
        fprintf(stderr, "KOFFICE_PDF_TEXT window=%ld\n", (long)window.windowNumber);
        return;
    }
    if ([scenario isEqualToString:@"md-selection"] || [scenario isEqualToString:@"md-cell"]) {
        BOOL table = [scenario isEqualToString:@"md-cell"];
        NSString *letter = table ? @"X" : @"Z";
        // Observe the first typed character at dispatch, after toolbar events.
        // Never redirect the key or give focus to the content view here.
        [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
            if (!(event.modifierFlags & NSEventModifierFlagCommand) && [event.characters isEqual:letter]
                    && event.window == window && NSApp.isActive && NSApp.keyWindow == window
                    && window.isKeyWindow && window.firstResponder == window.contentView) {
                fprintf(stderr, "KOFFICE_MD_FOCUS window=%ld letter=%s\n",
                        (long)window.windowNumber, letter.UTF8String);
            }
            return event;
        }];
        click(window, 1136, 18); // Visual.
        if (table) {
            click(window, 785, 18);
        } else {
            key(window, @"a", 0, cmd);
            click(window, 215, 18);
        }
        click(window, 1190, 18); // Source.
        click(window, 23, 18);   // Undo.
        click(window, 52, 18);   // Redo.
        click(window, 1136, 18); // Visual. No subsequent click in the editor.
        key(window, letter, table ? 7 : 6, NSEventModifierFlagShift);
        key(window, @"z", 6, cmd);
        key(window, @"z", 6, cmd | NSEventModifierFlagShift);
        key(window, @"s", 1, cmd);
        return;
    }
    if ([scenario isEqualToString:@"md-link-edit"]) {
        key(window, @"2", 19, cmd);
        key(window, @"a", 0, cmd);
        click(window, 625, 18);
        key(window, @"x", 7, 0);
        key(window, @"\x1b", 53, 0);
        key(window, @"\r", 36, 0); // Reopen via the link button's restored focus.
        key(window, @"a", 0, 0);
        key(window, @"b", 11, 0);
        key(window, @"\uf702", 123, 0);
        key(window, @"x", 7, 0);
        key(window, @"\uf702", 123, NSEventModifierFlagShift);
        key(window, @"c", 8, 0);
        key(window, @"\r", 36, 0);
        key(window, @"z", 6, cmd);
        key(window, @"z", 6, cmd | NSEventModifierFlagShift);
        key(window, @"s", 1, cmd);
        fprintf(stderr, "KOFFICE_APPKIT_MARKDOWN window=%ld\n", (long)window.windowNumber);
        return;
    }
    if ([scenario isEqualToString:@"md-format"] || [scenario isEqualToString:@"md-modal"]) {
        key(window, @"2", 19, cmd); // Source mode.
        key(window, @"a", 0, cmd);
        click(window, 215, 18); // Bold.
        if ([scenario isEqualToString:@"md-modal"]) {
            key(window, @"k", 40, cmd);
            key(window, @"x", 7, 0); // Draft in the link prompt.
            key(window, @"s", 1, cmd); // Must not save the dirty document.
            key(window, @"\x1b", 53, 0);
        } else {
            key(window, @"z", 6, cmd);
            key(window, @"z", 6, cmd | NSEventModifierFlagShift);
            key(window, @"s", 1, cmd | NSEventModifierFlagShift); // Strikethrough.
            key(window, @"s", 1, cmd);
        }
        fprintf(stderr, "KOFFICE_APPKIT_MARKDOWN window=%ld\n", (long)window.windowNumber);
        return;
    }
    if ([scenario hasPrefix:@"bombadil-"]) {
        // The test process can only select an editor and one of ten inputs.
        // Post local NSEvents, never take over the machine's keyboard.
        NSInteger n = [NSProcessInfo.processInfo.environment[@"KOFFICE_TEST_VALUE"] integerValue];
        if (n < 0 || n > 9) return;
        if ([scenario isEqualToString:@"bombadil-docx"]) {
            click(window, 430, 255);
            key(window, @"\uf702", 123, NSEventModifierFlagShift);
        } else if ([scenario isEqualToString:@"bombadil-xlsx"]) {
            click(window, 90 + (n % 5) * 97, 252 + (n / 5) * 25);
        } else if ([scenario isEqualToString:@"bombadil-pptx"]) {
            click(window, 400, 710);
        } else if (![scenario isEqualToString:@"bombadil-md"] &&
                   ![scenario isEqualToString:@"bombadil-pdf"]) {
            return;
        }
        const unsigned short codes[] = {0, 11, 8, 2, 14, 3, 5, 4, 34, 38};
        key(window, [@"abcdefghij" substringWithRange:NSMakeRange(n, 1)], codes[n], 0);
        key(window, @"z", 6, cmd);
        key(window, @"z", 6, cmd | NSEventModifierFlagShift);
        key(window, @"s", 1, cmd);
        fprintf(stderr, "KOFFICE_BOMBADIL window=%ld value=%ld\n", (long)window.windowNumber, (long)n);
        return;
    }
    if ([scenario isEqualToString:@"docx-format"]) {
        key(window, @"b", 11, cmd);
        click(window, 245, 80);
        key(window, @"u", 32, cmd);
        key(window, @"x", 7, cmd | NSEventModifierFlagShift);
        key(window, @"s", 1, cmd);
        return;
    }
    if ([scenario isEqualToString:@"sheet-fill"]) {
        key(window, @"\uf701", 125, NSEventModifierFlagShift);
        key(window, @"\uf701", 125, NSEventModifierFlagShift);
        key(window, @"d", 2, cmd);
        key(window, @"s", 1, cmd);
        return;
    }
    if ([scenario isEqualToString:@"room-history"]) {
        NSRect bounds = window.contentView.bounds;
        click(window, NSWidth(bounds) / 2, NSHeight(bounds) - 12);
        key(window, @"\uf701", 125, 0);
        key(window, @"\r", 36, 0);
        key(window, @"\r", 36, 0);
        key(window, @"s", 1, cmd);
        return;
    }
    // Two Markdown files, a spreadsheet, then a DOCX. The application starts
    // on the last file. Both save operations and tab changes are user events.
    CGFloat fileBar = NSHeight(window.contentView.bounds) - 16;
    click(window, 60, fileBar);
    key(window, @"a", 0, 0);
    key(window, @"z", 6, cmd);
    key(window, @"z", 6, cmd | NSEventModifierFlagShift);
    key(window, @"s", 1, cmd);
    click(window, 240, fileBar);
    key(window, @"b", 11, 0);
    key(window, @"s", 1, cmd);
    click(window, 420, fileBar);
    click(window, 187, 202); // B2, center of the second visible row and column.
    key(window, @"7", 26, 0);
    key(window, @"s", 1, cmd);
    click(window, 600, fileBar);
    key(window, @"d", 2, 0);
    key(window, @"s", 1, cmd);
    click(window, 60, fileBar);
    fprintf(stderr, "KOFFICE_APPKIT_QUEUE window=%ld\n", (long)window.windowNumber);
}

__attribute__((constructor))
static void registerDriver(void) {
    @autoreleasepool {
        // Becoming key can precede application activation. Observe the same
        // active responder for ten run-loop turns before posting any input.
        __block NSInteger candidate = 0;
        __block NSInteger stableTurns = 0;
        [NSTimer scheduledTimerWithTimeInterval:0.025 repeats:YES block:^(NSTimer *timer) {
            NSWindow *win = NSApp.keyWindow;
            if (!NSApp.isActive || !win.isVisible || !win.isKeyWindow ||
                ![win.title isEqualToString:@"KOffice"] || win.firstResponder != win.contentView) {
                candidate = 0;
                stableTurns = 0;
                return;
            }
            if (candidate > 0 && candidate == win.windowNumber) {
                stableTurns++;
                if (stableTurns < 10) return;
                [timer invalidate];
                exercise(win);
            } else {
                stableTurns = 0;
                candidate = win.windowNumber;
            }
        }];
    }
}
