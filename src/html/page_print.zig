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
    /// The first sheet as one of a page whose sheets are all as wide as that is (`@page :first` with other margins at its sides): there it is alone, where nothing goes on from it to the next.
    cover: ?Cover = null,
    marks: dom.print_marks.Marks,
    /// A sheet of paper, in px; what is free around what is printed on, on the first one, on those with an even number and on the others; and how many px of the list one of it has.
    size: [2]f64,
    margins: [3][4]f64,
    times: f64,
    /// What the page has printed in its margins.
    boxes: print_margins.Boxes,

    const Cover = struct { picture: page_picture.Picture, sheet: platform.PrintSheet, times: f64 };

    pub fn deinit(self: *Printed) void {
        if (self.cover) |*cover| cover.picture.deinit();
        self.picture.deinit();
        self.boxes.deinit();
    }

    /// Where a sheet is in its list, and how large what is printed on is there; and where that is on the paper.
    pub const Place = struct { list: *const platform.display_list.List, y: f64, height: f64, gap: f64, left: f64, top: f64, times: f64 };

    pub fn placeOf(self: *const Printed, n: u32) Place {
        const margins = &self.margins[kindOf(n)];
        if (n == 0) if (self.cover) |*cover| return .{ .list = &cover.picture.list.list, .y = 0, .height = cover.sheet.height, .gap = cover.sheet.gap, .left = margins[3], .top = margins[0], .times = cover.times };
        return .{ .list = &self.picture.list.list, .y = @as(f64, @floatFromInt(n)) * self.sheet.step(), .height = self.sheet.heightOf(n), .gap = self.sheet.gap, .left = margins[3], .top = margins[0], .times = self.times };
    }

    /// The paper as `print_margins` takes it.
    pub fn paper(self: *const Printed) print_margins.Paper {
        return .{ .size = self.size, .margins = self.margins, .count = self.count };
    }
};

/// Which of the three `Printed.margins` are those of sheet `n`, from 0.
pub fn kindOf(n: u32) usize {
    return if (n == 0) 0 else if (n % 2 == 1) 1 else 2;
}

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
    var boxes: print_margins.Boxes = try .of(document, allocator);
    errdefer boxes.deinit();
    const rules = try dom.style.page_rules.papersOf(document, boxes.begins_right, allocator);
    const size_rules = &rules[2];
    const box = size_rules.on(paper.width, paper.height, paper.margins)[0];
    var margins: [3][4]f64 = undefined;
    for (&margins, &rules) |*own, *its| {
        var here = its.*;
        here.size, here.orientation = .{ size_rules.size, size_rules.orientation };
        own.* = here.on(paper.width, paper.height, paper.margins)[1];
    }
    // All sheets behind the first are laid out alike, with as much free around them as the most that one of them has.
    var most: [4]f64 = .{ @max(margins[1][0], margins[2][0]), 0, @max(margins[1][2], margins[2][2]), 0 };
    most[3] = @max(margins[1][1] + margins[1][3], margins[2][1] + margins[2][3]);
    var sheet = areaOf(box[0], box[1], most, paper.scale) orelse return error.NoRoom;
    sheet.most = paper.most;
    const first = areaOf(box[0], box[1], margins[0], paper.scale) orelse as_others: {
        margins[0] = margins[2];
        break :as_others sheet;
    };
    if (@abs(first.height - sheet.height) > 0.01) sheet.first = first.height;
    // (The lengths of the window are of this one; APPROXIMATION: media queries too, which are to be of the paper that there would be without rules, 7.1.)
    context.printing = .{ .width = sheet.width, .height = sheet.height };
    context.layoutInputsMoved();
    var picture, const sheets, const marks = try page_picture.make(document, .{ .paper = .{ .sheet = sheet, .has_backgrounds = paper.has_backgrounds } }, allocator) orelse {
        boxes.deinit();
        return null;
    };
    errdefer picture.deinit();
    // The first sheet is wider than the others, or less wide: it is laid out so once more, with all that is behind it, and is taken from there if nothing goes on from it to the next.
    var cover: ?Printed.Cover = null;
    if (@abs(first.width - sheet.width) > 0.01) {
        if (sheets.count == 1 or sheets.is_first_apart) {
            var its_sheet = first;
            its_sheet.most = paper.most;
            context.printing = .{ .width = first.width, .height = first.height };
            context.layoutInputsMoved();
            if (try page_picture.make(document, .{ .paper = .{ .sheet = its_sheet, .has_backgrounds = paper.has_backgrounds } }, allocator)) |made| {
                var its, const its_sheets, _ = made;
                if (its_sheets.is_first_apart == sheets.is_first_apart and (sheets.count == 1) == (its_sheets.count == 1)) {
                    cover = .{ .picture = its, .sheet = first.larger(its_sheets.times), .times = its_sheets.times };
                } else its.deinit();
            }
        }
        // Else it is as wide as the others, and stands as they do where it has more room.
        if (cover == null and first.width > sheet.width) margins[0][3] = @max(margins[0][3], margins[2][3]);
    }

    var size = box;
    var smaller: f64 = 1;
    if (!paper.is_of_page) {
        // A sheet may lie as the page wants it to.
        size = if (size_rules.orientation != null or size_rules.size != null and (box[0] > box[1]) != (paper.width > paper.height)) .{ paper.height, paper.width } else .{ paper.width, paper.height };
        if (size_rules.size == null) size = box;
        smaller = @max(1, box[0] / size[0], box[1] / size[1]);
        const beside = [2]f64{ (size[0] - box[0] / smaller) / 2, (size[1] - box[1] / smaller) / 2 };
        for (&margins) |*own| own.* = .{ beside[1] + own[0] / smaller, beside[0] + own[1] / smaller, beside[1] + own[2] / smaller, beside[0] + own[3] / smaller };
    }
    if (cover) |*own| own.times *= smaller / paper.scale;
    return .{ .picture = picture, .cover = cover, .boxes = boxes, .count = sheets.count, .sheet = sheet.larger(sheets.times), .marks = marks, .size = size, .margins = margins, .times = sheets.times * smaller / paper.scale };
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
