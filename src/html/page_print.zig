//! A document on sheets of paper (GitHub #717): what `crane --print-to-pdf` and Page.printToPDF make a file of. The media of the page are those of paper while it is laid out for that
//! (protocol 6.9 `printList`), so its styles are; what is on the screen is as it was before.

const std = @import("std");
const dom = @import("dom");
const platform = @import("platform");
const runtime = @import("runtime");
const page_picture = @import("page_picture.zig");
const print_margins = @import("print_margins.zig");
const simple_dialogs = @import("simple_dialogs.zig");

const Allocator = std.mem.Allocator;

/// What somebody asks to print on, in px. The page's own rules have a say in it (dom.style.page_rules): its margins are taken before these, as Chrome 160 and Firefox 161 do.
pub const Paper = struct {
    width: f64,
    height: f64,
    /// What is left free, from the top one round.
    margins: [4]f64,
    /// How large a px of the page is.
    scale: f64 = 1,
    /// How much smaller all is made at the most, for a page that is wider than the paper.
    most: f64 = 1,
    /// Whether the sheets are as large as the page says. Else what it says is in the middle of the ones that there are, made smaller if it is larger than these.
    is_of_page: bool = false,
    has_backgrounds: bool = false,
};

/// All sheets in one list, one below the other as `printList` has them, and how these are on the paper.
pub const Printed = struct {
    picture: page_picture.Picture,
    count: u32,
    /// What is printed on of each, and how far apart that is, in the list.
    sheet: platform.PrintSheet,
    marks: dom.print_marks.Marks,
    /// A sheet of paper, in px; where on it the corner is of what is printed on; and how many px of the list one of it has.
    size: [2]f64,
    corner: [2]f64,
    times: f64,
    /// What the page has printed in its margins.
    boxes: print_margins.Boxes,

    pub fn deinit(self: *Printed) void {
        self.picture.deinit();
        self.boxes.deinit();
    }

    /// The paper as `print_margins` takes it.
    pub fn paper(self: *const Printed) print_margins.Paper {
        const left, const top = self.corner;
        return .{ .size = self.size, .margins = .{ top, self.size[0] - left - self.sheet.width / self.times, self.size[1] - top - self.sheet.height / self.times, left }, .count = self.count };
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

/// What is printed of `document`, the page of a top-level traversable; null where no window shows it, or no renderer lays it out on paper, and error.NoRoom where nothing is left of the paper. The page is
/// told before and after ("printing steps", HTML 8.9.2, steps 3 and 5), and its lists of media queries between that and its layout, as Chrome 160, Firefox 161 and Safari 27.3 do.
pub fn of(document: *runtime.Instance, paper: Paper, allocator: Allocator) (Allocator.Error || platform.Error || error{NoRoom})!?Printed {
    if (platform.capabilities.layout == .unsupported) return null;
    const window = (@import("interfaces").Document.get_defaultView(document) catch null) orelse return null;
    const context = dom.browser_state.browsingContextOf(window) orelse return null;
    if (context.parent != null or context.printing != null) return null;
    const id = context.id;
    const navigables = context.navigables orelse return null;
    const asked = areaOf(paper.width, paper.height, paper.margins, paper.scale) orelse return error.NoRoom;
    simple_dialogs.fireAtTree(document, "beforeprint");
    defer simple_dialogs.fireAtTree(document, "afterprint");
    // (A script may have closed the window by now, or gone elsewhere.)
    if (navigables.byId(id) != context or context.getActiveDocument() != @as(*anyopaque, document)) return null;
    context.printing = .{ .width = asked.width, .height = asked.height };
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

    // CSS Paged Media 3 7: the page box, and where it is on the sheet (7.4, 7.5).
    const rules = try dom.style.page_rules.paperOf(document);
    const box, const margins = rules.on(paper.width, paper.height, paper.margins);
    var sheet = areaOf(box[0], box[1], margins, paper.scale) orelse return error.NoRoom;
    sheet.most = paper.most;
    // (The lengths of the window are of this one; APPROXIMATION: media queries too, which are to be of the paper that there would be without rules, 7.1.)
    context.printing = .{ .width = sheet.width, .height = sheet.height };
    context.layoutInputsMoved();
    var size = box;
    var corner: [2]f64 = .{ margins[3], margins[0] };
    var smaller: f64 = 1;
    if (!paper.is_of_page) {
        // A sheet may lie as the page wants it to.
        size = if (rules.orientation != null or rules.size != null and (box[0] > box[1]) != (paper.width > paper.height)) .{ paper.height, paper.width } else .{ paper.width, paper.height };
        if (rules.size == null) size = box;
        smaller = @max(1, box[0] / size[0], box[1] / size[1]);
        for (&corner, size, box) |*place, whole, own| place.* = (whole - own / smaller) / 2 + place.* / smaller;
    }
    var boxes: print_margins.Boxes = try .of(document, allocator);
    errdefer boxes.deinit();
    const picture, const sheets, const marks = try page_picture.make(document, .{ .paper = .{ .sheet = sheet, .has_backgrounds = paper.has_backgrounds } }, allocator) orelse {
        boxes.deinit();
        return null;
    };
    return .{ .picture = picture, .boxes = boxes, .count = sheets.count, .sheet = sheet.larger(sheets.times), .marks = marks, .size = size, .corner = corner, .times = sheets.times * smaller / paper.scale };
}

/// What is left of a sheet between its margins, in px of the page; null for nothing.
fn areaOf(width: f64, height: f64, margins: [4]f64, scale: f64) ?platform.PrintSheet {
    const out: platform.PrintSheet = .{
        .width = (width - margins[1] - margins[3]) / scale,
        .height = (height - margins[0] - margins[2]) / scale,
        // (Of less than nothing, where a margin is, two sheets would be in one another.)
        .gap = @max(0, margins[0] + margins[2]) / scale,
    };
    return if (out.width >= 1 and out.height >= 1 and out.width <= platform.max_layout_length and out.height <= platform.max_layout_length) out else null;
}
