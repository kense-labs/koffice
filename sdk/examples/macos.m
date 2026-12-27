// Two live file copies share a KGPUI editor. AppKit supplies temporary field
// editing (including IME composition), file selection and approval controls.
// Only a confirmed input goes through the SDK. The host does not edit OOXML.
#import <Cocoa/Cocoa.h>
#include <stdio.h>
#include <string.h>
#include "koffice.h"

enum { Width = 960, Height = 560 };
typedef NS_ENUM(NSInteger, Target) { Clause, Amount, Formula, CellText };
static const ko_bytes empty = {NULL, 0};

static ko_bytes bytes(const char *s) {
    return (ko_bytes){(uint8_t *)s, (int64_t)strlen(s)};
}

static ko_bytes buffer(NSData *data) {
    return (ko_bytes){(uint8_t *)data.bytes, (int64_t)data.length};
}

static NSDictionary *readJSON(const uint8_t *buf, int64_t len, size_t capacity) {
    if (len <= 0 || (uint64_t)len > capacity) return nil;
    NSData *data = [NSData dataWithBytes:buf length:(NSUInteger)len];
    id value = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

static NSData *exportVersion(int64_t session, int64_t revision) {
    int64_t n = ko_v1_session_export(session, revision, empty);
    if (n <= 0) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)n];
    return ko_v1_session_export(session, revision, (ko_bytes){data.mutableBytes, n}) == n ? data : nil;
}

static int64_t openCopy(int64_t runtime, const char *kind, const char *document, NSData *data) {
    int64_t session = ko_v1_session_open(runtime, bytes(kind), buffer(data), 0);
    if (session <= 0) return 0;
    if (ko_v1_session_bind_review(session, bytes("demo"), bytes(document), bytes("reviewer")) != KO_OK) {
        ko_v1_session_close(session, 1);
        return 0;
    }
    return session;
}

static BOOL cleanSession(int64_t session) {
    uint8_t raw[1024];
    int64_t n = ko_v1_session_snapshot(session, (ko_bytes){raw, sizeof raw});
    return [readJSON(raw, n, sizeof raw)[@"dirty"] isEqual:@NO];
}

static int64_t openTemplate(int64_t runtime, const char *kind, const char *document, NSArray *initial) {
    int64_t seed = ko_v1_session_create(runtime, bytes(kind));
    if (seed <= 0) return 0;
    NSData *batch = [NSJSONSerialization dataWithJSONObject:initial options:0 error:NULL];
    int64_t revision = ko_v1_session_apply_batch(seed, 0, buffer(batch));
    NSData *data = revision == 1 ? exportVersion(seed, revision) : nil;
    if (ko_v1_session_close(seed, 1) != KO_OK || !data) return 0;
    return openCopy(runtime, kind, document, data);
}

// Only bare A1 addresses on the first worksheet. Reject trailing text,
// row zero, ambiguous references and out-of-bounds coordinates.
static BOOL address(NSString *cell, NSInteger *row, NSInteger *col) {
    if (!cell.length || cell.length > 10) return NO;
    NSUInteger i = 0;
    NSInteger r = 0, c = 0;
    for (; i < cell.length; ++i) {
        unichar ch = [cell characterAtIndex:i];
        if (ch >= 'a' && ch <= 'z') ch -= 'a' - 'A';
        if (ch < 'A' || ch > 'Z') break;
        c = c * 26 + ch - 'A' + 1;
        if (c > 16384) return NO;
    }
    if (!c || i == cell.length || [cell characterAtIndex:i] == '0') return NO;
    for (; i < cell.length; ++i) {
        unichar ch = [cell characterAtIndex:i];
        if (ch < '0' || ch > '9') return NO;
        r = r * 10 + ch - '0';
        if (r > 1048576) return NO;
    }
    *row = r - 1;
    *col = c - 1;
    return YES;
}

// KGPUI supplies the spreadsheet layout. AppKit coordinates run bottom-up.
static NSDictionary *selection(int64_t editor) {
    uint8_t raw[1024];
    int64_t n = ko_v1_editor_selection(editor, (ko_bytes){raw, sizeof raw});
    return readJSON(raw, n, sizeof raw);
}

static NSRect sheetRect(NSDictionary *grid, NSInteger row, NSInteger column) {
    CGFloat w = [grid[@"cellWidth"] doubleValue], h = [grid[@"cellHeight"] doubleValue];
    return NSMakeRect([grid[@"gridX"] doubleValue] + column * w,
                      Height - [grid[@"gridY"] doubleValue] - (row + 1) * h, w, h);
}

static NSRect fieldRect(NSDictionary *grid, Target target) {
    // Only the one-line DOCX demo uses a fixed text field.
    if (target == Clause) return NSMakeRect(179, Height - 235 - 25, 602, 25);
    return sheetRect(grid, 1, target);
}

// A standalone executable has no nib. Supply the standard responder-chain
// shortcuts for the current field editor, including the native IME and paste.
static void installMenus(void) {
    NSMenu *bar = [NSMenu new];
    NSMenu *app = [NSMenu new];
    [app addItemWithTitle:@"退出 KOffice" action:@selector(terminate:) keyEquivalent:@"q"];
    [bar addItemWithTitle:@"KOffice" action:NULL keyEquivalent:@""].submenu = app;
    NSMenu *edit = [[NSMenu alloc] initWithTitle:@"编辑"];
    [edit addItemWithTitle:@"撤销输入" action:@selector(undo:) keyEquivalent:@"z"];
    [edit addItemWithTitle:@"重做输入" action:@selector(redo:) keyEquivalent:@"Z"];
    [edit addItem:NSMenuItem.separatorItem];
    [edit addItemWithTitle:@"剪切" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"复制" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"粘贴" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"全选" action:@selector(selectAll:) keyEquivalent:@"a"];
    [bar addItemWithTitle:@"编辑" action:NULL keyEquivalent:@""].submenu = edit;
    NSApp.mainMenu = bar;
}

@interface KOSurface : NSView
@property(nonatomic, strong) NSData *rgba;
@property(nonatomic) NSUInteger draws;
@property(nonatomic) BOOL report;
@property(nonatomic) BOOL external;
@property(nonatomic, copy) void (^beginField)(Target);
@property(nonatomic, copy) void (^pickCell)(NSPoint, BOOL);
@property(nonatomic, copy) NSDictionary *grid;
- (BOOL)renderEditor:(int64_t)editor;
@end

@implementation KOSurface
- (BOOL)renderEditor:(int64_t)editor {
    int64_t size = ko_v1_editor_render(editor, empty);
    if (size != Width * Height * 4) return NO;
    NSMutableData *frame = [NSMutableData dataWithLength:(NSUInteger)size];
    ko_bytes out = {frame.mutableBytes, size};
    if (ko_v1_editor_render(editor, out) != size) return NO;
    self.grid = selection(editor);
    self.rgba = frame;
    [self setNeedsDisplay:YES];
    return YES;
}

- (void)resetCursorRects {
    if (_external) {
        if (_report && _grid) {
            CGFloat left = [_grid[@"gridX"] doubleValue], bottom = [_grid[@"gridBottom"] doubleValue];
            [self addCursorRect:NSMakeRect(left, Height - bottom, Width - left, bottom - [_grid[@"gridY"] doubleValue])
                         cursor:NSCursor.crosshairCursor];
        }
        return;
    }
    if (_report) {
        [self addCursorRect:fieldRect(_grid, Amount) cursor:NSCursor.IBeamCursor];
        [self addCursorRect:fieldRect(_grid, Formula) cursor:NSCursor.IBeamCursor];
    } else {
        [self addCursorRect:fieldRect(_grid, Clause) cursor:NSCursor.IBeamCursor];
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    if (!NSPointInRect(point, self.bounds)) return;
    if (_report) {
        if (_external || NSPointInRect(point, fieldRect(_grid, Amount)) ||
            NSPointInRect(point, fieldRect(_grid, Formula))) {
            self.pickCell(point, _external && (event.modifierFlags & NSEventModifierFlagShift));
        }
    } else if (!_external && NSPointInRect(point, fieldRect(nil, Clause))) {
        self.beginField(Clause);
    }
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

@interface KOHost : NSObject <NSApplicationDelegate, NSWindowDelegate, NSTextFieldDelegate> {
    NSWindow *_window;
    KOSurface *_surface;
    NSSegmentedControl *_tabs, *_cells, *_modes;
    NSTextField *_input, *_status, *_inlineField, *_locator, *_filename;
    NSButton *_open, *_locate;
    NSButton *_preview, *_approve, *_reject, *_edit, *_cancel, *_save;
    NSString *_values[4], *_suggestions[3], *_reviewDigest, *_reviewText;
    NSString *_names[2], *_documents[2], *_positions[2];
    NSData *_reviewPreview;
    NSInteger _row, _col;
    Target _target;
    int64_t _runtime, _contract, _report, _session, _editor, _proposal, _revision, _editSession;
    BOOL _attached;
}
@property(nonatomic) BOOL smoke;
@property(nonatomic) BOOL passed;
@property(nonatomic) BOOL fileSmoke;
@property(nonatomic, strong) NSURL *output;
- (BOOL)prepare:(const char *)fontPath;
- (void)startHost;
- (BOOL)shutdown;
@end

@implementation KOHost

- (NSDictionary *)command:(Target)target value:(NSString *)value {
    if (target == Clause) return @{@"action": @"replace_text", @"find": _values[Clause], @"text": value};
    NSNumber *r = _names[1] ? @(_row) : @1;
    NSNumber *c = _names[1] ? @(_col) : @(target);
    if (target == Amount) return @{@"action": @"set_number", @"row": r, @"col": c, @"number": value};
    if (target == CellText) return @{@"action": @"set_cell", @"row": r, @"col": c, @"text": value};
    return @{@"action": @"set_formula", @"row": r, @"col": c, @"formula": value};
}

- (BOOL)prepare:(const char *)fontPath {
    _runtime = ko_v1_runtime_create();
    if (_runtime <= 0 || ko_v1_runtime_fonts(_runtime, bytes(fontPath)) != KO_OK) return NO;
    _values[Clause] = @"付款期限为签收后 30 日。";
    _values[Amount] = @"100";
    _values[Formula] = @"=B2*2";
    _suggestions[Clause] = @"付款期限为签收后 15 日。";
    _suggestions[Amount] = @"125.5";
    _suggestions[Formula] = @"=B2*3";
    _documents[0] = @"contract-1";
    _documents[1] = @"report-1";
    _contract = openTemplate(_runtime, "docx", _documents[0].UTF8String, @[
        @{@"action": @"type_text", @"text": _values[Clause]}]);
    _report = openTemplate(_runtime, "xlsx", _documents[1].UTF8String, @[
        @{@"action": @"set_cell", @"row": @0, @"col": @0, @"text": @"项目"},
        @{@"action": @"set_cell", @"row": @0, @"col": @1, @"text": @"单价"},
        @{@"action": @"set_cell", @"row": @0, @"col": @2, @"text": @"合计"},
        @{@"action": @"set_cell", @"row": @1, @"col": @0, @"text": @"服务费"},
        [self command:Amount value:_values[Amount]], [self command:Formula value:_values[Formula]]]);
    if (!_contract || !_report) return NO;
    _session = _contract;
    _editor = ko_v1_editor_create(_session, 0);
    if (_editor <= 0 || ko_v1_editor_attach(_editor, Width, Height) != KO_OK) return NO;
    _attached = YES;
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, Width, Height + 152)
                                          styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                            backing:NSBackingStoreBuffered defer:NO];
    _window.releasedWhenClosed = NO;
    _window.title = @"KOffice · 合同与报表（关闭时丢弃未保存的编辑）";
    _window.delegate = self;
    _surface = [[KOSurface alloc] initWithFrame:NSMakeRect(0, 0, Width, Height)];
    __weak KOHost *host = self;
    _surface.beginField = ^(Target t) { [host beginEditing:t]; };
    _surface.pickCell = ^(NSPoint p, BOOL extend) { [host selectPoint:p extend:extend]; };
    _inlineField = [NSTextField textFieldWithString:@""];
    _inlineField.hidden = YES;
    _inlineField.delegate = self;
    [_surface addSubview:_inlineField];
    _open = [NSButton buttonWithTitle:@"打开文件…" target:self action:@selector(openFile:)];
    _open.frame = NSMakeRect(12, Height + 112, 124, 32);
    _open.keyEquivalent = @"o";
    _filename = [NSTextField labelWithString:@""];
    _filename.frame = NSMakeRect(146, Height + 117, 276, 21);
    _filename.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _locator = [NSTextField textFieldWithString:@""];
    _locator.frame = NSMakeRect(427, Height + 116, 414, 25);
    _locator.target = self;
    _locator.action = @selector(locate:);
    _locate = [NSButton buttonWithTitle:@"定位" target:self action:@selector(locate:)];
    _locate.frame = NSMakeRect(842, Height + 112, 102, 32);
    _tabs = [NSSegmentedControl segmentedControlWithLabels:@[@"合同 DOCX", @"报表 XLSX"]
                                            trackingMode:NSSegmentSwitchTrackingSelectOne
                                                  target:self action:@selector(switchDocument:)];
    _tabs.selectedSegment = 0;
    _tabs.frame = NSMakeRect(14, Height + 78, 210, 28);
    _cells = [NSSegmentedControl segmentedControlWithLabels:@[@"B2 数值", @"C2 公式"]
                                             trackingMode:NSSegmentSwitchTrackingSelectOne
                                                   target:self action:@selector(selectCell:)];
    _cells.frame = NSMakeRect(242, Height + 78, 176, 28);
    _cells.selectedSegment = 0;
    _modes = [NSSegmentedControl segmentedControlWithLabels:@[@"数值", @"公式", @"文字"]
                                             trackingMode:NSSegmentSwitchTrackingSelectOne
                                                   target:self action:@selector(selectCell:)];
    _modes.frame = NSMakeRect(233, Height + 78, 213, 28);
    _modes.selectedSegment = 0;
    _edit = [NSButton buttonWithTitle:@"直接编辑" target:self action:@selector(edit:)];
    _edit.frame = NSMakeRect(504, Height + 76, 166, 32);
    _cancel = [NSButton buttonWithTitle:@"取消输入" target:self action:@selector(cancelEdit:)];
    _cancel.frame = NSMakeRect(670, Height + 76, 112, 32);
    _save = [NSButton buttonWithTitle:@"保存副本…" target:self action:@selector(saveCopy:)];
    _save.frame = NSMakeRect(787, Height + 76, 157, 32);
    _save.keyEquivalent = @"s";
    _input = [NSTextField textFieldWithString:_suggestions[Clause]];
    _input.frame = NSMakeRect(16, Height + 42, 576, 25);
    _input.target = self;
    _input.action = @selector(propose:);
    _input.accessibilityLabel = @"模拟 AI 建议";
    _preview = [NSButton buttonWithTitle:@"预览建议" target:self action:@selector(propose:)];
    _approve = [NSButton buttonWithTitle:@"批准并写入" target:self action:@selector(decide:)];
    _reject = [NSButton buttonWithTitle:@"拒绝" target:self action:@selector(decide:)];
    _preview.frame = NSMakeRect(600, Height + 38, 109, 32);
    _approve.frame = NSMakeRect(710, Height + 38, 132, 32);
    _reject.frame = NSMakeRect(842, Height + 38, 102, 32);
    _status = [NSTextField labelWithString:@""];
    _status.frame = NSMakeRect(16, Height + 10, Width - 32, 22);
    for (NSView *v in @[_surface, _open, _filename, _locator, _locate, _tabs, _cells, _modes, _edit,
                        _cancel, _save, _input, _preview, _approve, _reject, _status]) {
        [_window.contentView addSubview:v];
    }
    [self showSession];
    [_window center];
    return [_surface renderEditor:_editor];
}

- (void)updateControls:(NSString *)message {
    BOOL editing = !_inlineField.hidden;
    BOOL idle = !editing && !_proposal;
    _approve.enabled = _reject.enabled = _proposal > 0;
    _preview.enabled = _input.enabled = _tabs.enabled = _cells.enabled = _save.enabled = idle;
    _open.enabled = _locator.enabled = _locate.enabled = _modes.enabled = idle;
    _cancel.enabled = editing;
    _edit.enabled = !_proposal;
    _edit.title = editing ? @"确认输入 ↩" : _surface.external ? @"直接编辑" :
        @[@"直接编辑条款", @"直接编辑 B2", @"直接编辑 C2"][_target];
    _status.stringValue = message;
    _status.toolTip = message;
}

- (void)selectTarget:(Target)target {
    _target = target;
    if (_surface.external) {
        _cells.hidden = YES;
        _modes.hidden = target == Clause;
        [self updateControls:target == Clause ? @"在定位框输入唯一的正文片段，再直接编辑或预览建议。"
                                             : @"点击首张工作表中的单元格或输入 A1 地址，再选择数值、公式或文字。写入会替换原单元格。"];
        return;
    }
    _modes.hidden = YES;
    _cells.hidden = target == Clause;
    if (target != Clause) _cells.selectedSegment = target - 1;
    _input.stringValue = _suggestions[target];
    [self updateControls:target == Clause ? @"点击合同条款直接编辑。上方输入框用于模拟 AI 建议，须由指定审批人批准。"
                                        : @"点击 B2 输入数值或点击 C2 编辑公式。上方输入框用于模拟 AI 建议，须由指定审批人批准。"];
}

- (void)showSession {
    NSInteger index = _session == _report;
    _tabs.selectedSegment = index;
    _surface.report = index == 1;
    _surface.external = _names[index] != nil;
    [_window invalidateCursorRectsForView:_surface];
    _filename.stringValue = _names[index] ?: @"示例模板 · 可打开 DOCX 或 XLSX";
    _filename.toolTip = _filename.stringValue;
    _locator.hidden = _locate.hidden = !_surface.external;
    _locator.placeholderString = index ? @"首张工作表地址，例如 D3" : @"要替换的唯一正文片段";
    _locator.accessibilityLabel = _locator.placeholderString;
    _locator.stringValue = _positions[index] ?: @"";
    _input.stringValue = @"";
    _input.placeholderString = @"模拟 AI 建议，需指定审批人确认";
    NSSegmentedControl *selector = _surface.external ? _modes : _cells;
    [self selectTarget:index ? (Target)(selector.selectedSegment + 1) : Clause];
}

- (BOOL)loadCopy:(NSURL *)url {
    if (!_open.enabled || !url.fileURL) return NO;
    NSString *kind = url.pathExtension.lowercaseString;
    NSInteger index = [kind isEqual:@"xlsx"];
    if (!index && ![kind isEqual:@"docx"]) return NO;
    int64_t previous = index ? _report : _contract;
    if (!cleanSession(previous)) {
        _status.stringValue = @"相同格式的文档有未保存修改，请先切换到该文档并保存副本。";
        return NO;
    }
    NSNumber *regular;
    if (![url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:NULL] || !regular.boolValue) return NO;
    NSFileHandle *file = [NSFileHandle fileHandleForReadingFromURL:url error:NULL];
    const NSUInteger limit = 20 * 1024 * 1024;
    NSData *data = [file readDataUpToLength:limit + 1 error:NULL];
    [file closeAndReturnError:NULL];
    if (!data.length || data.length > limit) return NO;
    // Each open gets a fresh local identity, independent of the base name.
    NSString *document = NSUUID.UUID.UUIDString;
    int64_t copy = openCopy(_runtime, kind.UTF8String, document.UTF8String, data);
    if (!copy) return NO;
    NSData *oldFrame = _surface.rgba;
    NSDictionary *oldGrid = _surface.grid;
    if (ko_v1_editor_set_session(_editor, copy) != KO_OK || ![_surface renderEditor:_editor] ||
        ko_v1_session_close(previous, 0) != KO_OK) {
        ko_v1_editor_set_session(_editor, _session);
        ko_v1_session_close(copy, 1);
        _surface.rgba = oldFrame;
        _surface.grid = oldGrid;
        [_surface setNeedsDisplay:YES];
        return NO;
    }
    if (index) {
        _report = copy;
        _modes.selectedSegment = 0;
    } else {
        _contract = copy;
    }
    _session = copy;
    _documents[index] = document;
    _names[index] = url.lastPathComponent;
    _positions[index] = @"";
    [self showSession];
    [_window makeFirstResponder:_locator];
    return YES;
}

- (void)openFile:(id)sender {
    if (!_open.enabled) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.message = @"选择 DOCX 或 XLSX 文件（最多 20 MiB）。仅在内存副本上编辑。";
    panel.allowsMultipleSelection = NO;
    panel.canChooseDirectories = NO;
    if ([panel runModal] != NSModalResponseOK) return;
    _status.stringValue = @"无法打开。请检查格式、大小和读取权限。";
    [self loadCopy:panel.URL];
}

- (BOOL)resolveLocation {
    if (!_surface.external) return YES;
    NSString *where = _locator.stringValue;
    if (_session == _contract) {
        uint8_t raw[8192];
        NSData *term = [where dataUsingEncoding:NSUTF8StringEncoding];
        int64_t n = ko_v1_session_query(_session, buffer(term), (ko_bytes){raw, sizeof raw});
        NSDictionary *query = readJSON(raw, n, sizeof raw);
        if (![query[@"matches"] isEqual:@1] || [query[@"locations"] count] != 1) {
            _status.stringValue = @"正文中未找到唯一匹配。请输入更完整的原文片段（最多 1024 个 UTF-8 字节）。";
            return NO;
        }
        NSDictionary *loc = query[@"locations"][0];
        _positions[0] = _values[Clause] = [where copy];
        _status.stringValue = [NSString stringWithFormat:@"正文第 %ld 段 · UTF-8 字节偏移 %@ · 已匹配一次。",
                               [loc[@"paragraph"] integerValue] + 1, loc[@"offset"]];
    } else {
        if (!address(where, &_row, &_col)) {
            _status.stringValue = @"请输入首张工作表的 A1 地址，范围 A1 至 XFD1048576。";
            return NO;
        }
        NSString *cell = where.uppercaseString;
        _positions[1] = _locator.stringValue = cell;
        _values[_target] = @"";
        _status.stringValue = [NSString stringWithFormat:@"定位到首张工作表 %@。写入会替换该单元格的全部内容。", cell];
    }
    return YES;
}

- (void)locate:(id)sender {
    if (_locate.enabled) [self resolveLocation];
}

- (void)selectPoint:(NSPoint)point extend:(BOOL)extend {
    NSDictionary *frame = _surface.grid;
    if (!_locate.enabled || !frame || _session != _report || [frame[@"editor"] longLongValue] != _editor) return;
    int64_t rc = ko_v1_editor_pointer(_editor, [frame[@"session"] longLongValue],
                                      [frame[@"revision"] longLongValue], (int64_t)point.x,
                                      Height - 1 - (int64_t)point.y, extend);
    if (rc != KO_OK || ![_surface renderEditor:_editor]) return;
    NSDictionary *grid = _surface.grid;
    if (!_surface.external) {
        [self beginEditing:(Target)[grid[@"col"] integerValue]];
        return;
    }
    _locator.stringValue = grid[@"address"];
    [self resolveLocation];
    if (extend) {
        _status.stringValue = [NSString stringWithFormat:@"已扩展选区。直接编辑和建议仅修改锚点 %@。", grid[@"address"]];
    }
}

- (void)switchDocument:(id)sender {
    if (!_tabs.enabled) return;
    int64_t next = _tabs.selectedSegment == 0 ? _contract : _report;
    if (!_surface.external) _suggestions[_target] = [_input.stringValue copy];
    if (ko_v1_editor_set_session(_editor, next) != KO_OK || ![_surface renderEditor:_editor]) {
        ko_v1_editor_set_session(_editor, _session);
        _tabs.selectedSegment = _session == _report;
        _status.stringValue = @"切换文档失败。";
        return;
    }
    _session = next;
    [self showSession];
}

- (void)selectCell:(id)sender {
    if (!_cells.enabled || _session != _report) return;
    NSSegmentedControl *selector = _surface.external ? _modes : _cells;
    if (_surface.external) _input.stringValue = @"";
    else _suggestions[_target] = [_input.stringValue copy];
    [self selectTarget:(Target)(selector.selectedSegment + 1)];
}

- (void)beginEditing:(Target)target {
    if (_proposal || !_inlineField.hidden || (target == Clause) != (_session == _contract)) return;
    if (_surface.external) {
        if (![self resolveLocation]) return;
    } else {
        _suggestions[_target] = [_input.stringValue copy];
        [self selectTarget:target];
    }
    _editSession = _session;
    _revision = ko_v1_session_revision(_session);
    _inlineField.frame = _surface.external ? NSMakeRect(80, Height - 88, Width - 160, 28) : fieldRect(_surface.grid, target);
    _inlineField.stringValue = _values[target];
    _inlineField.accessibilityLabel = _surface.external ? _locator.stringValue : @[@"合同条款", @"B2 单价", @"C2 合计公式"][target];
    _inlineField.placeholderString = _surface.external && target != Clause ?
        [NSString stringWithFormat:@"替换 %@ 的内容，输入%@", _locator.stringValue, [_modes labelForSegment:_modes.selectedSegment]] : @"";
    _inlineField.hidden = NO;
    [self updateControls:@"在文档内编辑，按回车写入或按 Esc 取消。输入法候选确认前不会修改文件。"];
    [_window makeFirstResponder:_inlineField];
    [_inlineField selectText:nil];
}

- (void)cancelEdit:(id)sender {
    if (_inlineField.hidden) return;
    [_inlineField abortEditing];
    _inlineField.hidden = YES;
    [self updateControls:@"已取消输入，文档保持原样。"];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)selector {
    if (control != _inlineField || textView.hasMarkedText) return NO;
    if (selector == @selector(cancelOperation:)) {
        [self cancelEdit:control];
        return YES;
    }
    if (selector == @selector(insertNewline:)) {
        [self edit:control];
        return YES;
    }
    return NO;
}

- (BOOL)validInput:(NSString *)text {
    return text.length && [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= (_target == Clause ? 1024 : 256) &&
           [text rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound;
}

- (void)rememberValue:(NSString *)value {
    _values[_target] = value;
    if (_surface.external && _target == Clause) {
        _positions[0] = value;
        _locator.stringValue = value;
    }
}

- (void)edit:(id)sender {
    if (_proposal) return;
    if (_inlineField.hidden) {
        [self beginEditing:_target];
        return;
    }
    if ([(NSTextView *)_inlineField.currentEditor hasMarkedText]) return;
    NSString *value = [_inlineField.stringValue copy];
    if ([value isEqual:_values[_target]]) {
        [self cancelEdit:sender];
        return;
    }
    if (![self validInput:value]) {
        _status.stringValue = @"请输入一行非空内容。条款最多 1024 个 UTF-8 字节，单元格最多 256 字节。";
        return;
    }
    NSData *json = [NSJSONSerialization dataWithJSONObject:[self command:_target value:value] options:0 error:NULL];
    int64_t version = ko_v1_editor_dispatch(_editor, _editSession, _revision, buffer(json));
    if (version == KO_STALE) {
        [self cancelEdit:sender];
        _status.stringValue = @"输入对应的文档或版本已过期，请重新编辑。";
        return;
    }
    if (version != _revision + 1) {
        _status.stringValue = @"未写入，请检查条款、数值或公式。公式应以等号开头。";
        return;
    }
    [self rememberValue:value];
    [_inlineField abortEditing];
    _inlineField.hidden = YES;
    [self updateControls:[_surface renderEditor:_editor]
        ? [NSString stringWithFormat:@"已直接写入版本 %@。可另存为新副本。", @(version)]
        : @"内容已写入，刷新画面失败。"];
}

- (void)setPending:(int64_t)proposal message:(NSString *)message {
    _proposal = proposal;
    if (!proposal) {
        _reviewPreview = nil;
        _reviewDigest = nil;
        _reviewText = nil;
        if (![_surface renderEditor:_editor]) {
            _surface.rgba = nil;
            [_surface setNeedsDisplay:YES];
            message = @"无法刷新当前文档，建议重新打开副本检查。";
        }
    }
    [self updateControls:message];
}

// Render the exact staged bytes through an isolated, read-only K editor.
// The writable session remains at the base revision until approval.
- (BOOL)showPreview:(int64_t)proposal {
    int64_t n = ko_v1_ai_preview_bytes(_session, proposal, empty);
    if (n < 1 || n > 20 * 1024 * 1024) return NO;
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)n];
    if (ko_v1_ai_preview_bytes(_session, proposal, (ko_bytes){data.mutableBytes, n}) != n) return NO;
    int64_t copy = ko_v1_session_open(_runtime, bytes(_session == _contract ? "docx" : "xlsx"), buffer(data), 1);
    if (copy <= 0) return NO;
    int64_t viewer = ko_v1_editor_create(copy, 1);
    BOOL attached = viewer > 0 && ko_v1_editor_attach(viewer, Width, Height) == KO_OK;
    BOOL ok = attached && [_surface renderEditor:viewer];
    if (attached && ko_v1_editor_detach(viewer) != KO_OK) ok = NO;
    if (viewer > 0 && ko_v1_editor_destroy(viewer) != KO_OK) ok = NO;
    if (ko_v1_session_close(copy, 0) != KO_OK) ok = NO;
    if (ok) _reviewPreview = data;
    return ok;
}

- (void)propose:(id)sender {
    if (_proposal || !_inlineField.hidden || ![self resolveLocation]) return;
    NSString *text = [_input.stringValue copy];
    if (![self validInput:text]) {
        _status.stringValue = @"请输入一行非空建议。条款最多 1024 个 UTF-8 字节，单元格最多 256 字节。";
        return;
    }
    NSArray *operations = @[[self command:_target value:text]];
    NSData *json = [NSJSONSerialization dataWithJSONObject:operations options:0 error:NULL];
    _revision = ko_v1_session_revision(_session);
    int64_t idValue = ko_v1_ai_propose(_session, _revision, bytes("MacHost"), buffer(json), 120000);
    if (idValue <= 0) {
        _status.stringValue = @"未能创建建议，请重新提交。";
        return;
    }
    uint8_t raw[16384];
    int64_t n = ko_v1_ai_preview(_session, idValue, (ko_bytes){raw, sizeof raw});
    NSDictionary *p = readJSON(raw, n, sizeof raw);
    NSString *document = _documents[_session == _report];
    if (![p[@"id"] isEqual:@(idValue)] || ![p[@"session"] isEqual:@(_session)] ||
        ![p[@"baseRevision"] isEqual:@(_revision)] || ![p[@"actor"] isEqual:@"MacHost"] ||
        ![p[@"approved"] isEqual:@NO] || ![p[@"operations"] isEqual:operations] ||
        ![p[@"tenant"] isEqual:@"demo"] || ![p[@"document"] isEqual:document] ||
        ![p[@"reviewer"] isEqual:@"reviewer"] || ![p[@"reviewDigest"] isKindOfClass:NSString.class] ||
        [p[@"reviewDigest"] length] != 64 || ![p[@"requiredPermissions"] isEqual:@[@"edit"]] ||
        ![self showPreview:idValue]) {
        ko_v1_session_readonly(_session, 1);
        ko_v1_session_readonly(_session, 0);
        [self setPending:0 message:@"无法验证建议或显示预览，已取消。"];
        return;
    }
    _reviewDigest = [p[@"reviewDigest"] copy];
    _reviewText = text;
    NSString *target = _surface.external && _target != Clause ?
        [NSString stringWithFormat:@"%@ %@", _positions[1], [_modes labelForSegment:_modes.selectedSegment]]
        : @[@"条款", @"B2", @"C2"][_target];
    NSString *description = [NSString stringWithFormat:@"建议预览 · 基于版本 %@ · 审批人 %@ · %@ %@→「%@」",
                             p[@"baseRevision"], p[@"reviewer"], target, _values[_target], text];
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
        if (version != _revision + 1 || ![exportVersion(_session, version) isEqualToData:_reviewPreview]) {
            [self setPending:0 message:@"无法确认写入与审批一致，请检查当前版本。"];
            return;
        }
        [self rememberValue:_reviewText];
        [self setPending:0 message:[NSString stringWithFormat:@"已写入版本 %@。", @(version)]];
    }
}

- (BOOL)saveNewFile:(NSURL *)url {
    NSString *kind = _session == _contract ? @"docx" : @"xlsx";
    if (!_save.enabled || ![url.pathExtension.lowercaseString isEqual:kind]) return NO;
    int64_t revision = ko_v1_session_revision(_session);
    NSData *data = exportVersion(_session, revision);
    // A new name is required even if the system save panel offered to replace.
    if (![data writeToURL:url options:NSDataWritingWithoutOverwriting error:NULL]) return NO;
    NSData *disk = [NSData dataWithContentsOfURL:url];
    if (![disk isEqualToData:data]) return NO;
    int64_t copy = ko_v1_session_open(_runtime, bytes(kind.UTF8String), buffer(disk), 1);
    if (copy <= 0) return NO;
    BOOL verified = [exportVersion(copy, 0) isEqualToData:data];
    if (ko_v1_session_close(copy, 0) != KO_OK || !verified) return NO;
    return ko_v1_session_acknowledge_save(_session, revision) == KO_OK;
}

- (void)saveCopy:(id)sender {
    if (!_save.enabled) return;
    NSSavePanel *panel = [NSSavePanel savePanel];
    NSString *name = _names[_session == _report];
    panel.nameFieldStringValue = name ? [NSString stringWithFormat:@"%@-副本.%@", name.stringByDeletingPathExtension, name.pathExtension]
                                      : (_session == _contract ? @"合同副本.docx" : @"报表副本.xlsx");
    panel.message = @"请选择同格式的新文件名。示例不会覆盖已有文件。";
    if ([panel runModal] != NSModalResponseOK) return;
    if (![self saveNewFile:panel.URL]) {
        _status.stringValue = @"未确认保存，请检查文件名、权限和副本完整性。";
        return;
    }
    _status.stringValue = [_surface renderEditor:_editor] ? @"已保存并重开验证副本。" : @"副本已保存，画面刷新失败。";
}

- (BOOL)matches:(NSString *)term count:(int64_t)expected {
    uint8_t raw[2048];
    int64_t n = ko_v1_session_query(_session, bytes(term.UTF8String), (ko_bytes){raw, sizeof raw});
    return [readJSON(raw, n, sizeof raw)[@"matches"] isEqual:@(expected)];
}

// Use the host's actual controls without global keyboard injection or focus changes.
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

- (BOOL)clickField:(Target)target {
    NSRect rect = fieldRect(_surface.grid, target);
    NSPoint point = [_surface convertPoint:NSMakePoint(NSMidX(rect), NSMidY(rect)) toView:nil];
    NSEvent *down = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:point modifierFlags:0
                                     timestamp:0 windowNumber:_window.windowNumber context:nil eventNumber:1
                                    clickCount:1 pressure:1.0];
    [_surface mouseDown:down];
    return _target == target && !_inlineField.hidden && !_tabs.enabled && !_preview.enabled && !_save.enabled;
}

// Check that the K-rendered contents actually changed under the field.
// A change to a dirty-state indicator elsewhere in the frame is insufficient.
- (BOOL)fieldChanged:(Target)target from:(NSData *)before {
    NSData *after = _surface.rgba;
    if (before.length != Width * Height * 4 || after.length != before.length) return NO;
    NSRect r = fieldRect(_surface.grid, target);
    for (int y = Height - NSMaxY(r); y < Height - NSMinY(r); ++y) {
        size_t offset = (y * Width + (int)NSMinX(r)) * 4;
        if (memcmp((const char *)before.bytes + offset, (const char *)after.bytes + offset, NSWidth(r) * 4)) return YES;
    }
    return NO;
}

- (BOOL)runEditSmoke {
    NSURL *contractURL = [self.output URLByAppendingPathComponent:@"contract.docx"];
    NSURL *reportURL = [self.output URLByAppendingPathComponent:@"report.xlsx"];
    NSString *text = @"验收完成后 45 日付款 <甲 & 乙>。";
    NSData *initial = _surface.rgba;
    if (![self clickField:Clause]) return NO;
    _inlineField.stringValue = @"未确认的条款";
    [_cancel performClick:nil];
    if (ko_v1_session_revision(_contract) != 0 || ![self clickField:Clause]) return NO;
    NSTextView *fieldEditor = (NSTextView *)_inlineField.currentEditor;
    if (!fieldEditor) return NO;
    [fieldEditor setMarkedText:@"yan" selectedRange:NSMakeRange(3, 0) replacementRange:NSMakeRange(NSNotFound, 0)];
    if (!fieldEditor.hasMarkedText || ko_v1_session_revision(_contract) != 0) return NO;
    [fieldEditor insertText:text replacementRange:NSMakeRange(NSNotFound, 0)];
    [fieldEditor doCommandBySelector:@selector(insertNewline:)];
    if (ko_v1_session_revision(_contract) != 1 || ![self matches:text count:1] ||
        ![self fieldChanged:Clause from:initial] || !_inlineField.hidden) return NO;
    _tabs.selectedSegment = 1;
    [_tabs sendAction:_tabs.action to:_tabs.target];
    if (_session != _report || ![self matches:@"200" count:1]) return NO;
    NSData *old = [NSJSONSerialization dataWithJSONObject:[self command:Clause value:@"过期输入"] options:0 error:NULL];
    if (ko_v1_editor_dispatch(_editor, _contract, 1, buffer(old)) != KO_STALE ||
        ko_v1_session_revision(_contract) != 1 || ![self clickField:Amount]) return NO;
    NSData *sheet = _surface.rgba;
    _inlineField.stringValue = @"not-a-number";
    [_edit performClick:nil];
    if (_inlineField.hidden || ko_v1_session_revision(_report) != 0) return NO;
    _inlineField.stringValue = @"125.5";
    [_edit performClick:nil];
    if (![self matches:@"251" count:1] || ko_v1_session_revision(_report) != 1 ||
        ![self fieldChanged:Amount from:sheet] || ![self fieldChanged:Formula from:sheet] ||
        ![self clickField:Formula]) return NO;
    _inlineField.stringValue = @"=B2*3";
    [_edit performClick:nil];
    if (![self matches:@"376.5" count:1] || ko_v1_session_revision(_report) != 2) return NO;
    _input.stringValue = @"=B2*4";
    [_preview performClick:nil];
    if (!_proposal || _tabs.enabled || _edit.enabled || ![self matches:@"376.5" count:1]) return NO;
    [_approve performClick:nil];
    if (_proposal || ![self matches:@"502" count:1] || ko_v1_session_revision(_report) != 3 ||
        [self saveNewFile:contractURL] || ![self saveNewFile:reportURL] || [self saveNewFile:reportURL]) return NO;
    _tabs.selectedSegment = 0;
    [_tabs sendAction:_tabs.action to:_tabs.target];
    return _session == _contract && [self matches:text count:1] && [self saveNewFile:contractURL] &&
           ![self saveNewFile:contractURL] && ko_v1_session_revision(_contract) == 1;
}

// Exercise the external-file host path, independent of the demo templates.
// Fixture inputs are provided by the test harness, not created by KOffice.
- (BOOL)runFileSmoke {
    NSURL *word = [self.output URLByAppendingPathComponent:@"采购合同.docx"];
    NSURL *book = [self.output URLByAppendingPathComponent:@"预算明细.xlsx"];
    NSURL *broken = [self.output URLByAppendingPathComponent:@"损坏.docx"];
    NSURL *savedWord = [self.output URLByAppendingPathComponent:@"已审合同.docx"];
    NSURL *savedBook = [self.output URLByAppendingPathComponent:@"已审报表.xlsx"];
    if (![self loadCopy:word] || !_surface.external || _session != _contract) return NO;
    int64_t first = _session;
    if ([self loadCopy:broken] || _session != first || ![self matches:@"付款" count:2]) return NO;
    _locator.stringValue = @"付款";
    [_edit performClick:nil];
    if (!_inlineField.hidden || ko_v1_session_revision(_contract) != 0) return NO;
    _locator.stringValue = @"30日";
    [_edit performClick:nil];
    if (_inlineField.hidden || _open.enabled || ![_inlineField.stringValue isEqual:@"30日"]) return NO;
    _inlineField.stringValue = @"45日";
    [_edit performClick:nil];
    if (![self matches:@"45日" count:1] || [self loadCopy:word] || _session != first ||
        [self saveNewFile:word] || cleanSession(_contract)) return NO;
    _locator.stringValue = @"另议";
    _input.stringValue = @"按补充协议执行 <甲 & 乙>";
    NSData *before = _surface.rgba;
    [_preview performClick:nil];
    if (!_proposal || _open.enabled || _locate.enabled || [before isEqualToData:_surface.rgba] ||
        ko_v1_ai_review_decide(_session, _proposal, bytes("other"), bytes(_reviewDigest.UTF8String), 1) != KO_REJECTED)
        return NO;
    [_reject performClick:nil];
    if (_proposal || ![before isEqualToData:_surface.rgba] || ![self matches:@"另议" count:1]) return NO;
    [_preview performClick:nil];
    NSData *approved = _reviewPreview;
    [_approve performClick:nil];
    if (_proposal || ![approved isEqualToData:exportVersion(_contract, 2)] || ![self loadCopy:book] ||
        _session != _report || !_surface.external) return NO;
    for (NSString *bad in @[@"A0", @"A01", @"A1:B2", @"XFE1", @"A1048577", @"1!B2", @"ß1"]) {
        _locator.stringValue = bad;
        if ([self resolveLocation]) return NO;
    }
    // Click D3 in the actual KGPUI grid, outside the B2/C2 template cells.
    NSRect d3 = sheetRect(_surface.grid, 2, 3);
    NSPoint point = [_surface convertPoint:NSMakePoint(NSMidX(d3), NSMidY(d3)) toView:nil];
    [_surface mouseDown:[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:point modifierFlags:0
                                         timestamp:0 windowNumber:_window.windowNumber context:nil eventNumber:1
                                        clickCount:1 pressure:1.0]];
    if (![_locator.stringValue isEqual:@"D3"] || ![_surface.grid[@"address"] isEqual:@"D3"]) return NO;
    [_edit performClick:nil];
    _inlineField.stringValue = @"88.5";
    [_edit performClick:nil];
    if (ko_v1_session_revision(_report) != 1 || ![self matches:@"88.5" count:1]) return NO;
    _locator.stringValue = @"a3";
    _modes.selectedSegment = 2;
    [_modes sendAction:_modes.action to:_modes.target];
    [_edit performClick:nil];
    _inlineField.stringValue = @"已复核 <&>";
    [_edit performClick:nil];
    if (![self matches:@"已复核" count:1] || ko_v1_session_revision(_report) != 2) return NO;
    _locator.stringValue = @"E3";
    _modes.selectedSegment = 1;
    [_modes sendAction:_modes.action to:_modes.target];
    _input.stringValue = @"=C3*D3";
    [_preview performClick:nil];
    if (!_proposal || _modes.enabled || _locator.enabled || ![self matches:@"265.5" count:0]) return NO;
    [_approve performClick:nil];
    if (![self matches:@"265.5" count:1] || ko_v1_session_revision(_report) != 3 ||
        ![self saveNewFile:savedBook] || [self saveNewFile:savedBook] || !cleanSession(_report)) return NO;
    _tabs.selectedSegment = 0;
    [_tabs sendAction:_tabs.action to:_tabs.target];
    if (_session != first || ![self saveNewFile:savedWord] || !cleanSession(_contract) ||
        ![self loadCopy:savedBook] || ![self matches:@"265.5" count:1]) return NO;
    return [self loadCopy:savedWord] && _session != first && [self matches:@"补充协议" count:1] &&
           ko_v1_session_revision(_session) == 0;
}

- (void)stopHost {
    // AppKit checks the stop flag after dispatching an NSEvent. A main queue
    // callback can finish without any further window or keyboard events.
    [NSApp stop:nil];
    NSEvent *wake = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                      location:NSZeroPoint modifierFlags:0 timestamp:0
                                  windowNumber:0 context:nil subtype:0 data1:0 data2:0];
    [NSApp postEvent:wake atStart:NO];
}

// Ordering a window is asynchronous. Yield to AppKit until drawRect:
// has consumed a real K frame. Never replay a proposal or approval.
- (void)runSmokeWhenDrawnBefore:(NSTimeInterval)deadline {
    [_surface displayIfNeeded];
    if (_surface.draws == 0) {
        if (NSProcessInfo.processInfo.systemUptime >= deadline) {
            fprintf(stderr, "No initial editor frame within two seconds\n");
            [self stopHost];
            return;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 16 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            [self runSmokeWhenDrawnBefore:deadline];
        });
        return;
    }
    self.passed = [self runSmoke];
    [self stopHost];
}

- (void)startHost {
    if (!self.smoke) {
        installMenus();
        [_window makeKeyAndOrderFront:nil];
        [NSApp activate];
        return;
    }
    [_window orderWindow:NSWindowBelow relativeTo:0];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.output && !self.fileSmoke) {
            [self runSmokeWhenDrawnBefore:NSProcessInfo.processInfo.systemUptime + 2.0];
            return;
        }
        self.passed = self.fileSmoke ? [self runFileSmoke] : [self runEditSmoke];
        [self stopHost];
    });
}

- (BOOL)windowShouldClose:(NSWindow *)sender {
    if (self.smoke || (_inlineField.hidden && !_proposal && cleanSession(_contract) && cleanSession(_report))) return YES;
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"丢弃未保存的修改并关闭两个文档？";
    alert.informativeText = @"选择继续编辑可先分别保存副本。";
    [alert addButtonWithTitle:@"继续编辑"];
    [alert addButtonWithTitle:@"丢弃并关闭"];
    return alert.runModal == NSAlertSecondButtonReturn;
}

- (void)windowWillClose:(NSNotification *)notification {
    [self stopHost];
}

// Return through main even when the host is quit from the Dock.
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    if ([self windowShouldClose:_window]) [self stopHost];
    return NSTerminateCancel;
}

- (BOOL)shutdown {
    _window.delegate = nil;
    [_window close];
    BOOL ok = YES;
    if (_attached && ko_v1_editor_detach(_editor) != KO_OK) ok = NO;
    if (_editor > 0 && ko_v1_editor_destroy(_editor) != KO_OK) ok = NO;
    if (_contract > 0 && ko_v1_session_close(_contract, 1) != KO_OK) ok = NO;
    if (_report > 0 && ko_v1_session_close(_report, 1) != KO_OK) ok = NO;
    if (_runtime > 0 && ko_v1_runtime_destroy(_runtime) != KO_OK) ok = NO;
    return ok;
}
@end

int main(int argc, char **argv) {
    @autoreleasepool {
        BOOL edit = argc == 4 && strcmp(argv[2], "--edit-smoke") == 0;
        BOOL files = argc == 4 && strcmp(argv[2], "--files-smoke") == 0;
        BOOL openFiles = (argc == 4 || argc == 5) && strcmp(argv[2], "--open") == 0;
        if (argc != 2 && !(argc == 3 && strcmp(argv[2], "--smoke") == 0) && !edit && !files && !openFiles) {
            fprintf(stderr, "usage: %s FONT_DIR [--open FILE [FILE] | --smoke | --edit-smoke DIR | --files-smoke DIR]\n", argv[0]);
            return 2;
        }
        [NSApplication sharedApplication];
        KOHost *host = [KOHost new];
        host.smoke = argc > 2 && !openFiles;
        host.fileSmoke = files;
        if (edit || files) host.output = [NSURL fileURLWithPath:@(argv[3]) isDirectory:YES];
        NSApp.delegate = host;
        [NSApp setActivationPolicy:host.smoke ? NSApplicationActivationPolicyAccessory
                                             : NSApplicationActivationPolicyRegular];
        k_init(argc, argv);
        BOOL ok = [host prepare:argv[1]];
        if (openFiles) {
            if (argc == 5 && [[@(argv[3]) pathExtension] caseInsensitiveCompare:[@(argv[4]) pathExtension]] == NSOrderedSame)
                ok = NO;
            for (int i = 3; i < argc && ok; i++) ok = [host loadCopy:[NSURL fileURLWithPath:@(argv[i])]];
        }
        if (ok) {
            // A command-line host may enter the run loop without receiving a
            // Launch Services notification. Start once on the first main turn.
            dispatch_async(dispatch_get_main_queue(), ^{ [host startHost]; });
            [NSApp run];
        }
        BOOL clean = [host shutdown];
        k_exit();
        if (!ok || !clean || (host.smoke && !host.passed)) {
            fprintf(stderr, "KOffice host failed during %s\n", !ok ? "initialization" : !clean ? "cleanup" : "smoke");
            return 1;
        }
        if (files) puts("{\"docx\":2,\"xlsx\":3,\"reopened\":true,\"approval\":true,\"dirtyProtected\":true}");
        else if (edit) puts("{\"ok\":true,\"docx\":1,\"xlsx\":3,\"markedText\":true,\"staleRejected\":true,\"reopened\":true}");
        else if (host.smoke) puts("{\"ok\":true,\"rejected\":true,\"approved\":true,\"frameChanged\":true,\"revision\":1}");
        return 0;
    }
}
