//! A document on sheets of paper (GitHub #717): what `crane --print-to-pdf` and Page.printToPDF make a file of. The media of the page are those of paper while it is laid out for that
//! (protocol 6.9 `printList`), so its styles are; what is on the screen is as it was before.

const std = @import("std");
const dom = @import("dom");
const platform = @import("platform");
const runtime = @import("runtime");
const page_picture = @import("page_picture.zig");
const simple_dialogs = @import("simple_dialogs.zig");

const Allocator = std.mem.Allocator;

/// All sheets in one list, one below the other as `printList` has them.
pub const Printed = struct {
    picture: page_picture.Picture,
    /// And as large as this, with what is between them.
    sheets: platform.PrintedSheets,
    sheet: platform.PrintSheet,
    marks: dom.print_marks.Marks,

    pub fn deinit(self: *Printed) void {
        self.picture.deinit();
    }
};

/// What is in `document` and its frames that waits until it comes near the window begins to load: whether there is something.
pub fn loadAll(document: *runtime.Instance) bool {
    const allocator = document.ctx.allocator;
    var documents = dom.navigables.inclusiveDescendantDocuments(document, allocator);
    defer documents.deinit(allocator);
    var any = false;
    for (documents.items) |entry| if (runtime.SlabAllocator.generationOf(entry.document) == entry.generation) {
        if (dom.lazy_load_observer.loadAll(entry.document)) any = true;
    };
    return any;
}

/// What is printed of `document`, the page of a top-level traversable; null where no window shows it, or no renderer lays it out on paper. The page is told before and after ("printing steps", HTML
/// 8.9.2, steps 3 and 5), and its lists of media queries between that and its layout, as Chrome 160, Firefox 162 and Safari 27.3 do.
pub fn of(document: *runtime.Instance, sheet: platform.PrintSheet, has_backgrounds: bool, allocator: Allocator) (Allocator.Error || platform.Error)!?Printed {
    if (platform.capabilities.layout == .unsupported) return null;
    const window = (@import("interfaces").Document.get_defaultView(document) catch null) orelse return null;
    const context = dom.browser_state.browsingContextOf(window) orelse return null;
    if (context.parent != null or context.printing != null) return null;
    const id = context.id;
    const navigables = context.navigables orelse return null;
    simple_dialogs.fireAtTree(document, "beforeprint");
    defer simple_dialogs.fireAtTree(document, "afterprint");
    // (A script may have closed the window by now, or gone elsewhere.)
    if (navigables.byId(id) != context or context.getActiveDocument() != @as(*anyopaque, document)) return null;
    context.printing = .{ .width = sheet.width, .height = sheet.height };
    context.layoutInputsMoved();
    defer if (navigables.byId(id) == context) {
        context.printing = null;
        context.layoutInputsMoved();
        dom.update_the_rendering.requestFrame(document);
    };
    var documents = dom.navigables.inclusiveDescendantDocuments(document, allocator);
    defer documents.deinit(allocator);
    for (documents.items) |entry| if (runtime.SlabAllocator.generationOf(entry.document) == entry.generation) dom.style.reportMediaQueryChanges(entry.document);
    if (navigables.byId(id) != context or context.getActiveDocument() != @as(*anyopaque, document)) return null;
    const picture, const sheets, const marks = try page_picture.make(document, .{ .paper = .{ .sheet = sheet, .has_backgrounds = has_backgrounds } }, allocator) orelse return null;
    return .{ .picture = picture, .sheets = sheets, .sheet = sheet.larger(sheets.times), .marks = marks };
}
