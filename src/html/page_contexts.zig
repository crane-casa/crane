//! What a page's `@page` rules make of each sheet that it is printed on (CSS Paged Media 3; GitHub #717): how large it is, what is free around what is printed on, the page box with its background and its
//! border, and the boxes in its margins (5).
//!
//! The declarations are given to elements of a document of its own that no window shows, whose root element has what the page's has, so that lengths, variables and what is inherited are a style's as
//! anywhere: a "page context" inherits from the root element, and a page-margin box from that (6). What is seen of them is laid out and painted there too. Nothing in it runs, and it loads nothing but
//! the pictures that it brings in `data:` addresses.
//!
//! Chrome 160 has all of this, and for a border and a background of the page alone. Firefox 161 has the sizes, the margins and the names of pages, and none of the boxes; Safari 27.3 the margins.
//!
//! APPROXIMATIONS: what a rule of a layer says that is important is no stronger than what others say (Cascade 5 6.4.3), counters of the page itself are 0, and a page's background has the origin
//! of its first picture for all of them.

const std = @import("std");
const dropping = @import("dropping");
const css = @import("css");
const dom = @import("dom");
const engine = @import("engine");
const interfaces = @import("interfaces");
const platform = @import("platform");
const runtime = @import("runtime");
const dom_parser = @import("dom_parser.zig");
const page_picture = @import("page_picture.zig");
const platform_state = @import("platform_state.zig");
const print_margins = @import("print_margins.zig");

const Allocator = std.mem.Allocator;
const Failure = Allocator.Error || platform.Error || page_picture.Taker.Failure;
const Instance = runtime.Instance;
const Longhand = css.properties.Longhand;
const NodeBase = dom.NodeBase;
const Place = page_rules.Place;
const page_rules = dom.style.page_rules;

/// From the top one round.
const Sides = [4]f64;

/// What is asked for, in px: the paper, and what is left free of it where the page says nothing.
pub const Asked = struct {
    width: f64,
    height: f64,
    margins: Sides,
    has_backgrounds: bool,

    pub fn of(paper: *const @import("page_print.zig").Paper) Asked {
        return .{ .width = paper.width, .height = paper.height, .margins = paper.margins, .has_backgrounds = paper.has_backgrounds };
    }
};

/// What a sheet looks like.
pub const Look = struct {
    /// The sheet, by what the page says of it.
    size: [2]f64,
    /// Whether it says how large that is, and which way it lies.
    says_size: bool,
    lies: bool,
    margins: Sides,
    borders: Sides,
    paddings: Sides,
    /// What is printed on.
    area: [2]f64,
    /// By how many degrees it is shown turned, clockwise (4.6 `page-orientation`).
    turn: u16,
    /// The declarations of the page, those that are right in the end last.
    text: []const u8,
    /// Whether anything is seen of its own box.
    is_seen: bool,
    /// What is in its margins, and whether that says which sheet it is.
    boxes: []const Box,
    counts: bool,
    steps: [3][]const u8,
    /// What is seen of it below the page and over it, where that is the same on each sheet.
    kept: [2]?*page_picture.Picture = .{ null, null },
    is_kept: [2]bool = .{ false, false },

    const Box = struct { place: Place, text: []const u8, content: []const u8 };

    /// Where what is printed on begins.
    pub fn corner(self: *const Look) [2]f64 {
        return .{ self.margins[3] + self.borders[3] + self.paddings[3], self.margins[0] + self.borders[0] + self.paddings[0] };
    }
};

/// Declarations that neither a page nor a box in its margins has (6.3 and 6.4, which say what they have), written behind their own.
const inert = ";display:block!important;position:absolute!important;float:none!important;transform:none!important;translate:none!important;rotate:none!important;scale:none!important;" ++
    "columns:auto!important;content:normal!important;animation:none!important;transition:none!important;opacity:1!important;filter:none!important;clip-path:none!important;mask:none!important;" ++
    "min-width:0!important;max-width:none!important;min-height:0!important;max-height:none!important;box-sizing:content-box!important;contain:none!important;content-visibility:visible!important;" ++
    "counter-reset:none!important;counter-increment:none!important;counter-set:none!important;margin:0!important;";

pub const Contexts = struct {
    allocator: Allocator,
    arena: std.heap.ArenaAllocator,
    page: *Instance,
    asked: Asked,
    document: dom.node_holds.RefHold = .{},
    /// The element that all of it is in. BORROWED: the tree is as it was made.
    stage: ?*NodeBase = null,
    rules: []const page_rules.Rule = &.{},
    /// Whether the first page is a right one, as it is where the page is read from left to right (4.2.1).
    begins_right: bool = true,
    /// Whether its lines are vertical, as far as the root element says it.
    is_vertical: bool = false,
    /// The names that a rule has, and what a sheet of each looks like, and at the end of one with no name or another: the first, a left one, a right one, and an empty left one and right one.
    names: []const u32 = &.{},
    looks: []const [5]*Look = &.{},
    /// How many sheets there are: known when all are laid out.
    count: u32 = 0,
    /// The counters behind sheet `counted`.
    counters: std.StringArrayHashMapUnmanaged(i64) = .empty,
    counted: u32 = 0,
    /// Those that the last sheet began anew (`counter-reset`): they are its own.
    own: std.StringArrayHashMapUnmanaged(i64) = .empty,
    root_steps: [3][]const u8 = @splat(""),
    /// Those that are the same on every sheet of a look, and those of one sheet (`forget`).
    pictures: std.ArrayList(*page_picture.Picture) = .empty,
    passing: std.ArrayList(*page_picture.Picture) = .empty,
    /// What all lists of this paper may have together, the page's own and what is in the margins of each sheet.
    budget: platform.display_list.Budget,
    /// Who prints says what each sheet is.
    kinds: []const platform.PrintedSheet = &.{},

    /// Those of `page`, which is on paper now. The caller's, who lets go of it behind the last list that is written: the fonts may be its own.
    pub fn make(page: *Instance, asked: Asked, allocator: Allocator) Failure!*Contexts {
        const self = try allocator.create(Contexts);
        self.* = .{ .allocator = allocator, .arena = .init(allocator), .page = page, .asked = asked, .budget = page_picture.budgetFor(page) };
        errdefer self.destroy();
        try self.inRealm(void, {}, begin);
        return self;
    }

    pub fn destroy(self: *Contexts) void {
        self.letGo(&self.passing);
        self.passing.deinit(self.allocator);
        self.letGo(&self.pictures);
        self.pictures.deinit(self.allocator);
        self.counters.deinit(self.allocator);
        self.own.deinit(self.allocator);
        if (platform.capabilities.layout != .unsupported) if (self.document.get()) |document| if (platform_state.of(document.ctx)) |browser| platform.discardLayout(browser, dom.layout_source.nodeId(document));
        self.document.release();
        self.arena.deinit();
        self.allocator.destroy(self);
    }

    /// `call(self, with)`, with the page's realm entered: nodes are made.
    fn inRealm(self: *Contexts, comptime With: type, with: With, comptime call: fn (self: *Contexts, with: With) anyerror!void) Failure!void {
        const Running = struct {
            self: *Contexts,
            with: With,
            failure: Failure!void = {},

            fn run(data: ?*anyopaque) void {
                const own: *@This() = @ptrCast(@alignCast(data.?));
                own.failure = call(own.self, own.with) catch error.OutOfMemory;
            }
        };
        var running: Running = .{ .self = self, .with = with };
        engine.runInRealm(self.page.ctx, Running.run, &running) catch return error.OutOfMemory;
        return running.failure;
    }

    fn begin(self: *Contexts, _: void) !void {
        const page = self.page;
        const keep = self.arena.allocator();
        self.rules = try page_rules.rulesOf(page, keep);
        const inherited, const others = try self.ofRoot(keep);
        const markup = try std.fmt.allocPrint(keep, "<!doctype html><html style=\"{s}\"><style>html,body{{margin:0;padding:0}}.box::before{{content:var(--said)}}</style><body style=\"font:inherit\">" ++
            // (No box of the page's is in one of this, but `inherit` in a rule finds it here.)
            "<div id=stage style=\"{s};display:contents!important\"></div>", .{ inherited, others });
        const document = try dom_parser.parseHTML(page.ctx.allocator, page.ctx, markup, .{ .origin = try dom.document_origin.shareable(page) });
        const root = dom.instance_bridge.getNodeBase(document) orelse return error.OutOfMemory;
        self.document.set(document);
        dom.refcount.takeOverCreatorReference(root);
        // (Lengths of the viewport are of the paper that there is without the rules: 7.1, "relative to the default page size".)
        try dom.style.setPaper(document, .{ .width = self.asked.width, .height = self.asked.height }, page);
        // (It is laid out more than once, and what the layout keeps of its texts hears of each change.)
        _ = dom.refcount.watchLayout(document);
        self.stage = elementNamed(root, "stage") orelse return error.OutOfMemory;

        var names: std.ArrayList(u32) = .empty;
        for (self.rules) |*rule| if (rule.selector.name != 0 and std.mem.findScalar(u32, names.items, rule.selector.name) == null) try names.append(keep, rule.selector.name);
        self.names = names.items;
        const looks = try keep.alloc([5]*Look, names.items.len + 1);
        // (Most kinds have the same rules as another.)
        var made: std.StringHashMapUnmanaged(*Look) = .empty;
        for (looks, 0..) |*all, n| for (all, 0..) |*look, k| {
            const kind: page_rules.Kind = .{ .name = if (n < names.items.len) names.items[n] else 0, .is_first = k == 0, .is_right = if (k == 0) self.begins_right else k % 2 == 0, .is_blank = k >= 3 };
            const which = try keep.alloc(u8, self.rules.len);
            for (which, self.rules) |*is_in, *rule| is_in.* = @intFromBool(rule.selector.has(kind));
            const entry = try made.getOrPut(keep, which);
            if (!entry.found_existing) entry.value_ptr.* = try self.lookBy(which);
            look.* = entry.value_ptr.*;
        };
        self.looks = looks;
    }

    /// What the root element has that the pages inherit, and what they may ask for (`inherit`), as declarations in an attribute's value.
    fn ofRoot(self: *Contexts, keep: Allocator) ![2][]const u8 {
        const nothing: [2][]const u8 = @splat("");
        const root = (try interfaces.Document.get_documentElement(self.page)) orelse return nothing;
        const held = try dom.style.computedStyle(root, null) orelse return nothing;
        defer held.release();
        self.begins_right = held.style.keyword(.direction) != .rtl;
        self.is_vertical = switch (held.style.keyword(.writing_mode)) {
            .horizontal_tb => false,
            else => true,
        };
        // A page that shows nothing has nothing around it either.
        if (held.style.display().box == .none) self.rules = &.{};
        for (&self.root_steps, steps_of) |*own, longhand| own.* = try textOf(held.style, longhand, keep);
        if (self.rules.len == 0) return nothing;
        var texts: [2]std.ArrayList(u8) = @splat(.empty);
        for (std.enums.values(Longhand)) |longhand| {
            const info = longhand.info();
            const text = try textOf(held.style, longhand, keep);
            // (A size that nobody says is `medium`, which is another one in `monospace`.)
            if (longhand == .font_size and std.mem.eql(u8, text, "16px")) continue;
            if (!info.inherited) {
                var initial: std.ArrayList(u8) = .empty;
                try css.properties.serializeValue(longhand, info.initial, &initial, keep);
                if (std.mem.eql(u8, text, initial.items)) continue;
            }
            try texts[@intFromBool(!info.inherited)].print(keep, "{s}:{s};", .{ longhand.name(), text });
        }
        for (try dom.style.engine.customNames(root, held.style)) |name| if (held.style.customValue(name)) |value| try texts[0].print(keep, "{s}:{s};", .{ name, value.bytes });
        var out: [2][]const u8 = undefined;
        for (&out, &texts) |*own, *text| {
            var in_attribute: std.ArrayList(u8) = .empty;
            try attribute(&in_attribute, keep, text.items);
            own.* = in_attribute.items;
        }
        return out;
    }

    /// The look that the rules make for which `which` has a 1.
    fn lookBy(self: *Contexts, which: []const u8) !*Look {
        const keep = self.arena.allocator();
        const asked = &self.asked;
        var text: std.ArrayList(u8) = .empty;
        try text.print(keep, "margin:{d}px {d}px {d}px {d}px;", .{ asked.margins[0], asked.margins[1], asked.margins[2], asked.margins[3] });
        var size: page_rules.Said = .{};
        var orientation: page_rules.Said = .{};
        var boxes: std.EnumArray(Place, struct { text: std.ArrayList(u8) = .empty, content: page_rules.Said = .{} }) = .initFill(.{});
        for (self.rules, which) |*rule, is_in| if (is_in != 0) {
            try text.print(keep, "{s};", .{rule.text});
            size.then(rule.size);
            orientation.then(rule.orientation);
            for (rule.boxes) |*box| {
                const own = boxes.getPtr(box.place);
                try own.text.print(keep, "{s};", .{box.text});
                own.content.then(box.content);
            }
        };
        const said: page_rules.Size = .of(size.text);
        const stage = self.stage.?;
        var markup: std.ArrayList(u8) = .empty;
        try markup.appendSlice(keep, "<div style=\"");
        try attribute(&markup, keep, text.items);
        try markup.appendSlice(keep, "\"><i style=\"");
        if (said.lengths) |lengths| {
            var both: std.ArrayList(u8) = .empty;
            try both.print(keep, "width:{s};height:{s}", .{ lengths[0], lengths[1] });
            try attribute(&markup, keep, both.items);
        }
        try markup.appendSlice(keep, "\"></i></div>");
        try print_margins.replace(stage, markup.items);
        const first = dom.descendant_elements.elementAfter(stage, stage) orelse return error.OutOfMemory;
        const held = try dom.style.computedStyle(first.registeredInstance() orelse return error.OutOfMemory, null) orelse return error.OutOfMemory;
        defer held.release();
        const style = held.style;

        // 7.1.
        var box: [2]f64 = said.box orelse .{ asked.width, asked.height };
        var says_size = said.box != null;
        if (said.lengths != null) {
            const inner = dom.descendant_elements.elementAfter(first, stage) orelse return error.OutOfMemory;
            const its = try dom.style.computedStyle(inner.registeredInstance() orelse return error.OutOfMemory, null) orelse return error.OutOfMemory;
            defer its.release();
            const lengths = [2]f64{ try lengthIn(its.style, .width, 0, keep) orelse 0, try lengthIn(its.style, .height, 0, keep) orelse 0 };
            if (lengths[0] > 0 and lengths[1] > 0) box, says_size = .{ lengths, true };
        }
        if (said.lies) |way| if ((way == .landscape) != (box[0] > box[1])) std.mem.swap(f64, &box[0], &box[1]);

        const look = try keep.create(Look);
        look.* = .{
            .size = box,
            .says_size = says_size,
            .lies = said.lies != null,
            .margins = undefined,
            .borders = undefined,
            .paddings = undefined,
            .area = undefined,
            .turn = if (std.mem.eql(u8, orientation.text, "rotate-left")) 270 else if (std.mem.eql(u8, orientation.text, "rotate-right")) 90 else 0,
            .text = text.items,
            .is_seen = false,
            .boxes = &.{},
            .counts = false,
            .steps = undefined,
        };
        for (&look.steps, steps_of) |*own, longhand| own.* = try textOf(style, longhand, keep);
        look.borders = try bordersOf(style, keep);
        // ("Values in percent of margins and paddings are of the page box": of its height above and below.)
        for (&look.paddings, [_]Longhand{ .padding_top, .padding_right, .padding_bottom, .padding_left }, [4]usize{ 1, 0, 1, 0 }) |*own, longhand, axis| own.* = @max(0, try lengthIn(style, longhand, box[axis], keep) orelse 0);
        const is_border_box = style.keyword(.box_sizing) == .border_box;
        const margins = [4]Longhand{ .margin_top, .margin_right, .margin_bottom, .margin_left };
        for ([2][2]usize{ .{ 3, 1 }, .{ 0, 2 } }, [2]Longhand{ .width, .height }, [2][2]Longhand{ .{ .min_width, .max_width }, .{ .min_height, .max_height } }, 0..) |ends, longhand, limits, axis| {
            const inner = look.borders[ends[0]] + look.borders[ends[1]] + look.paddings[ends[0]] + look.paddings[ends[1]];
            const before = try lengthIn(style, margins[ends[0]], box[axis], keep);
            const after = try lengthIn(style, margins[ends[1]], box[axis], keep);
            const less: f64 = if (is_border_box) inner else 0;
            // 7.4 to 7.6: "width + margin-left + ... = width of containing block", and where that is asked for otherwise the sheet is so large.
            var asks = if (try lengthIn(style, longhand, box[axis], keep)) |its| @max(0, its - less) else null;
            const rest = asks orelse box[axis] - inner - (before orelse 0) - (after orelse 0);
            const most = if (try lengthIn(style, limits[1], box[axis], keep)) |its| @max(0, its - less) else std.math.inf(f64);
            const least = if (try lengthIn(style, limits[0], box[axis], keep)) |its| @max(0, its - less) else 0;
            const limited = @max(least, @min(rest, most));
            if (limited != rest) asks = limited;
            const free = box[axis] - inner - (asks orelse rest);
            look.margins[ends[0]] = before orelse if (asks == null) 0 else if (after) |other| free - other else free / 2;
            look.margins[ends[1]] = after orelse if (asks == null) 0 else free - look.margins[ends[0]];
            // (Something is printed, whatever the page leaves of its sheet.)
            look.area[axis] = std.math.clamp(asks orelse rest, 1, longest);
            if (asks != null and before != null and after != null) {
                look.size[axis] = @max(1, inner + look.area[axis] + before.? + after.?);
                look.says_size = true;
            }
        }
        look.is_seen = isSeen(text.items) and (self.asked.has_backgrounds or style.keyword(.print_color_adjust) == .exact or sum(look.borders) > 0 or std.mem.find(u8, text.items, "outline") != null);
        var with_content: std.ArrayList(Look.Box) = .empty;
        for (std.enums.values(Place)) |place| {
            const own = boxes.getPtr(place);
            // 5.2: one without `content` is not there.
            const content = own.content.text;
            if (content.len == 0 or std.mem.eql(u8, content, "none") or std.mem.eql(u8, content, "normal")) continue;
            look.counts = look.counts or std.mem.find(u8, content, "counter") != null;
            try with_content.append(keep, .{ .place = place, .text = own.text.items, .content = content });
        }
        look.boxes = with_content.items;
        return look;
    }

    /// What sheet `n` looks like, from 0.
    pub fn lookOf(self: *const Contexts, n: u32, sheet: *const platform.PrintedSheet) *Look {
        const of_name = &self.looks[std.mem.findScalar(u32, self.names, sheet.name) orelse self.names.len];
        const is_right = self.isRight(n);
        return of_name[if (sheet.is_blank) (if (is_right) 4 else 3) else if (n == 0) 0 else if (is_right) 2 else 1];
    }

    pub fn isRight(self: *const Contexts, n: u32) bool {
        return (n % 2 == 0) == self.begins_right;
    }

    /// The pictures and the fonts that any of it shows are asked for by the page.
    pub fn ask(self: *Contexts) Failure!void {
        for (self.looks, 0..) |*all, n| for (all, 0..) |look, k| {
            const is_new = for (self.looks[0 .. n + 1], 0..) |*others, m| {
                if (std.mem.findScalar(*Look, if (m == n) others[0..k] else others, look) != null) break false;
            } else true;
            if (is_new and (look.is_seen or look.boxes.len != 0)) try self.inRealm(*const Look, look, askOf);
        };
    }

    fn askOf(self: *Contexts, look: *const Look) !void {
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var out: std.ArrayList(u8) = .empty;
        if (look.is_seen) try framesOf(look, &out, arena);
        for (look.boxes) |*box| {
            try self.putAround(look, &out, arena);
            try put(&out, arena, box, "");
            try out.appendSlice(arena, "</div>");
        }
        const stage = self.stage.?;
        try print_margins.replace(stage, out.items);
        var at = dom.descendant_elements.elementAfter(stage, stage);
        var k: usize = 0;
        while (at) |node| : (at = dom.descendant_elements.elementAfter(node, stage)) {
            const element = node.registeredInstance() orelse continue;
            const is_box = dom.accessibility.attribute(element, "class") != null;
            for ([_]?[]const u8{ null, "before" }) |pseudo| if (is_box or pseudo == null) {
                const held = try dom.style.computedStyle(element, pseudo) orelse continue;
                defer held.release();
                try dom.style.askForPaper(self.page, held.style, if (pseudo != null) look.boxes[k].content else "");
            };
            k += @intFromBool(is_box);
        }
    }

    /// Whether something may be seen of any sheet beside what is printed of the page itself.
    pub fn hasMargins(self: *const Contexts) bool {
        for (self.looks) |*all| for (all) |look| if (look.boxes.len != 0 or look.is_seen) return true;
        return false;
    }

    /// The lists of a sheet are let go of, but for those that are the same on others.
    pub fn forget(self: *Contexts) void {
        self.letGo(&self.passing);
    }

    fn letGo(self: *Contexts, all: *std.ArrayList(*page_picture.Picture)) void {
        for (all.items) |picture| {
            picture.deinit();
            self.allocator.destroy(picture);
        }
        dropping.all(all);
    }

    /// What is seen of the page box and the boxes in the margins of sheet `n` below the page, or over it: a list as large as the sheet. Null: nothing. The sheets are asked for in their order.
    pub fn seen(self: *Contexts, look: *Look, n: u32, comptime where: enum { below, over }) Failure!?*const page_picture.Picture {
        const k = @backingInt(where);
        if (look.boxes.len == 0 and (where == .over or !look.is_seen)) return null;
        if (look.is_kept[k]) return look.kept[k];
        try self.inRealm(Staging, .{ .look = look, .n = n, .is_over = where == .over }, stageOf);
        const document = self.document.get() orelse return null;
        const made = try page_picture.make(document, .{ .paper = .{
            .sheet = .{ .width = look.size[0], .height = look.size[1], .window = .{ .width = look.size[0], .height = look.size[1] }, .step = look.size[1] },
            .has_backgrounds = self.asked.has_backgrounds,
            .budget = &self.budget,
            .is_shown = false,
        } }, self.allocator) orelse return null;
        const picture = try self.allocator.create(page_picture.Picture);
        picture.* = made[0];
        (if (look.counts) &self.passing else &self.pictures).append(self.allocator, picture) catch |err| {
            picture.deinit();
            self.allocator.destroy(picture);
            return err;
        };
        look.is_kept[k], look.kept[k] = .{ !look.counts, picture };
        return picture;
    }

    const Staging = struct { look: *const Look, n: u32, is_over: bool };

    /// It stands on the stage.
    fn stageOf(self: *Contexts, with: Staging) !void {
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const look = with.look;
        var out: std.ArrayList(u8) = .empty;
        if (!with.is_over and look.is_seen) try framesOf(look, &out, arena);
        if (look.boxes.len != 0) try self.boxesOf(look, with, &out, arena);
        try print_margins.replace(self.stage.?, out.items);
    }

    /// The page box: its background is on all of the sheet, and stands where one in the box itself would.
    fn framesOf(look: *const Look, out: *std.ArrayList(u8), arena: Allocator) !void {
        try out.appendSlice(arena, "<div style=\"");
        try attribute(out, arena, look.text);
        const origin = originOf(look.text);
        try out.print(arena, inert ++ "inset:0!important;width:auto!important;height:auto!important;padding:0!important;outline:none!important;box-shadow:none!important;border-radius:0!important;" ++
            "border:0 solid transparent!important;background-clip:border-box!important;background-origin:padding-box!important;border-width:", .{});
        for (0..4) |side| try out.print(arena, "{d}px ", .{@max(0, look.margins[side] + (if (origin != .border) look.borders[side] else 0) + if (origin == .content) look.paddings[side] else 0)});
        try out.appendSlice(arena, "!important\"></div><div style=\"");
        try attribute(out, arena, look.text);
        try out.print(arena, inert ++ "background:none!important;left:{d}px!important;top:{d}px!important;width:{d}px!important;height:{d}px!important;padding:{d}px {d}px {d}px {d}px!important\"></div>", .{
            look.margins[3], look.margins[0], look.area[0], look.area[1], look.paddings[0], look.paddings[1], look.paddings[2], look.paddings[3],
        });
    }

    /// Those that stand below the page say so with a `z-index`.
    fn boxesOf(self: *Contexts, look: *const Look, with: Staging, out: *std.ArrayList(u8), arena: Allocator) !void {
        const counters = try self.countersOf(look, with.n, arena);
        var boxes = try arena.alloc(Margin, look.boxes.len);
        // How large each is comes first: as its style has it, and by what is in it.
        var trial: std.ArrayList(u8) = .empty;
        try self.putAround(look, &trial, arena);
        for (look.boxes) |*box| for ([_][]const u8{ "", "width:min-content!important;height:auto!important", "width:max-content!important;height:auto!important" }) |how| {
            try trial.appendSlice(arena, "<i style=\"counter-reset:");
            try trial.appendSlice(arena, counters);
            try trial.appendSlice(arena, "\"></i>");
            try put(&trial, arena, box, how);
        };
        try trial.appendSlice(arena, "</div>");
        try print_margins.replace(self.stage.?, trial.items);
        const stage = self.stage.?;
        const document = self.document.get() orelse return error.OutOfMemory;
        const browser = platform_state.of(document.ctx) orelse return error.OutOfMemory;
        const id = dom.layout_source.nodeId(document);
        var at = dom.descendant_elements.elementAfter(stage, stage);
        var k: usize = 0;
        while (at) |node| : (at = dom.descendant_elements.elementAfter(node, stage)) {
            const element = node.registeredInstance() orelse continue;
            if (dom.accessibility.attribute(element, "class") == null) continue;
            const own = &boxes[k / 3];
            if (k % 3 == 0) {
                const held = try dom.style.computedStyle(element, null) orelse return error.OutOfMemory;
                defer held.release();
                own.* = try .of(look, look.boxes[k / 3].place, held.style, arena);
            } else if (platform.usedBox(browser, id, dom.layout_source.nodeId(element))) |used| {
                if (k % 3 == 1) own.least = used.content.width else own.most = used.content.width;
                own.wide = used.content.width;
                own.high = used.content.height;
            }
            k += 1;
        }
        // (How high one is depends on how wide it is: those at the sides are asked again with that.)
        var again: std.ArrayList(u8) = .empty;
        try self.putAround(look, &again, arena);
        for (look.boxes, boxes) |*box, *own| {
            if (own.isUpright()) own.across();
            for ([_][]const u8{ "min-content", "max-content" }) |how| {
                try again.appendSlice(arena, "<i style=\"counter-reset:");
                try again.appendSlice(arena, counters);
                try again.appendSlice(arena, "\"></i>");
                try put(&again, arena, box, try std.fmt.allocPrint(arena, "width:{d}px!important;height:{s}!important", .{ if (own.isUpright()) own.size[0] else own.wide, how }));
            }
        }
        try again.appendSlice(arena, "</div>");
        try print_margins.replace(stage, again.items);
        at = dom.descendant_elements.elementAfter(stage, stage);
        k = 0;
        while (at) |node| : (at = dom.descendant_elements.elementAfter(node, stage)) {
            const element = node.registeredInstance() orelse continue;
            if (dom.accessibility.attribute(element, "class") == null) continue;
            if (platform.usedBox(browser, id, dom.layout_source.nodeId(element))) |used| {
                const own = &boxes[k / 2];
                own.high = used.content.height;
                // (Lines that run down are as long as the box is high.)
                if (own.isUpright()) if (k % 2 == 0) {
                    own.least = own.high;
                } else {
                    own.most = own.high;
                };
            }
            k += 1;
        }
        setPlaces(look, boxes);

        try self.putAround(look, out, arena);
        for (look.boxes, boxes) |*box, *own| if (own.is_below != with.is_over) {
            try out.appendSlice(arena, "<i style=\"counter-reset:");
            try out.appendSlice(arena, counters);
            try out.appendSlice(arena, "\"></i>");
            try put(out, arena, box, try std.fmt.allocPrint(arena, "left:{d}px!important;top:{d}px!important;width:{d}px!important;height:{d}px!important;align-content:{s}!important;padding:{d}px {d}px {d}px {d}px!important", .{
                own.corner[0] + own.margins[3], own.corner[1] + own.margins[0], @max(0, own.size[0]), @max(0, own.size[1]), own.stands, own.paddings[0], own.paddings[1], own.paddings[2], own.paddings[3],
            }));
        };
        try out.appendSlice(arena, "</div>");
    }

    /// They inherit what the page says.
    fn putAround(self: *Contexts, look: *const Look, out: *std.ArrayList(u8), arena: Allocator) !void {
        _ = self;
        try out.appendSlice(arena, "<div style=\"");
        try attribute(out, arena, look.text);
        try out.appendSlice(arena, inert ++ "inset:0!important;width:auto!important;height:auto!important;padding:0!important;border:0!important;outline:none!important;background:none!important;box-shadow:none!important\">");
    }

    fn put(out: *std.ArrayList(u8), arena: Allocator, box: *const Look.Box, how: []const u8) !void {
        // 6.2.
        const across: []const u8 = switch (box.place) {
            .top_left, .bottom_left, .top_right_corner, .bottom_right_corner => "left",
            .top_right, .bottom_right, .top_left_corner, .bottom_left_corner => "right",
            else => "center",
        };
        const down = switch (box.place) {
            .left_top, .right_top => "top",
            .left_bottom, .right_bottom => "bottom",
            else => "middle",
        };
        try out.print(arena, "<div class=box style=\"text-align:{s};vertical-align:{s};", .{ across, down });
        try attribute(out, arena, box.text);
        // (As it is said, where nobody says how it is to be.)
        if (how.len != 0) {
            try out.appendSlice(arena, inert_box);
            try out.appendSlice(arena, how);
        } else try out.appendSlice(arena, ";position:absolute!important;display:block!important");
        try out.appendSlice(arena, ";--said:");
        // `pages` in a counter is the printer's (`countersOf`).
        var rest = box.content;
        while (std.mem.find(u8, rest, "(pages")) |at| {
            const end = at + "(pages".len;
            const is_it = end < rest.len and (rest[end] == ')' or rest[end] == ',' or rest[end] == ' ') and (std.mem.endsWith(u8, rest[0..at], "counter") or std.mem.endsWith(u8, rest[0..at], "counters"));
            try attribute(out, arena, rest[0 .. at + 1]);
            try out.appendSlice(arena, if (is_it) all_pages else "pages");
            rest = rest[end..];
        }
        try attribute(out, arena, rest);
        try out.appendSlice(arena, "\"></div>");
    }

    /// The counters as sheet `n` has them, as a `counter-reset`: "page" is one more on each, if nothing else is said of it (6.1.1).
    fn countersOf(self: *Contexts, look: *const Look, n: u32, arena: Allocator) ![]const u8 {
        _ = look;
        const keep = self.arena.allocator();
        if (self.counted > n + 1 or self.counted == 0) {
            dropping.all(&self.counters);
            self.counted = 0;
            try self.step(&self.root_steps, false, keep);
        }
        while (self.counted <= n) : (self.counted += 1) try self.step(&self.sheetLook(self.counted).steps, true, keep);
        // (What the text of a box says of "pages" is said of this one: nobody counts that but the printer, 6.1.1.)
        var out: std.ArrayList(u8) = .empty;
        try out.print(arena, all_pages ++ " {d} ", .{self.count});
        for (self.own.keys(), self.own.values()) |name, value| try out.print(arena, "{s} {d} ", .{ name, std.math.clamp(value, std.math.minInt(i32), std.math.maxInt(i32)) });
        for (self.counters.keys(), self.counters.values()) |name, value| if (!self.own.contains(name)) try out.print(arena, "{s} {d} ", .{ name, std.math.clamp(value, std.math.minInt(i32), std.math.maxInt(i32)) });
        var in_attribute: std.ArrayList(u8) = .empty;
        try attribute(&in_attribute, arena, out.items);
        return in_attribute.items;
    }

    fn sheetLook(self: *const Contexts, n: u32) *Look {
        return self.lookOf(n, if (n < self.kinds.len) &self.kinds[n] else &.{});
    }

    fn step(self: *Contexts, steps: *const [3][]const u8, is_sheet: bool, keep: Allocator) !void {
        var says_page = false;
        dropping.all(&self.own);
        for (steps, 0..) |text, which| {
            var words = std.mem.tokenizeScalar(u8, text, ' ');
            var name = words.next() orelse continue;
            if (std.mem.eql(u8, name, "none")) continue;
            while (true) {
                const next = words.next();
                const value: ?i64 = if (next) |word| std.fmt.parseInt(i64, word, 10) catch null else null;
                const where = if (is_sheet and (which == 0 or self.own.contains(name))) &self.own else &self.counters;
                const entry = try where.getOrPut(self.allocator, name);
                if (!entry.found_existing) entry.key_ptr.*, entry.value_ptr.* = .{ try keep.dupe(u8, name), 0 };
                entry.value_ptr.* = if (which == 1) entry.value_ptr.* +| (value orelse 1) else value orelse 0;
                if (which == 1 and std.mem.eql(u8, name, "page")) says_page = true;
                name = (if (value == null) next else words.next()) orelse break;
            }
        }
        if (is_sheet and !says_page) {
            const entry = try (if (self.own.contains("page")) &self.own else &self.counters).getOrPutValue(self.allocator, "page", 0);
            entry.value_ptr.* += 1;
        }
    }
};

/// The counter of all sheets, by a name that no page has.
const all_pages = "crane-pages-of-all";

const steps_of = [3]Longhand{ .counter_reset, .counter_increment, .counter_set };

const inert_box = inert[0 .. inert.len - "counter-reset:none!important;counter-increment:none!important;counter-set:none!important;margin:0!important;".len] ++ "margin:0!important;white-space-collapse:preserve;";

/// A box in the margins (5.3).
const Margin = struct {
    place: Place,
    /// What is there for it, and those beside it at its side: from the corner of the sheet.
    room: [4]f64,
    margins: Sides,
    is_auto: [4]bool,
    /// Its borders and its paddings, and these alone.
    frames: Sides,
    paddings: Sides = @splat(0),
    /// Of its content: null for `auto`, and less than nothing for what its content has.
    asks: [2]?f64,
    /// Where its content is in it, down.
    stands: []const u8 = "center",
    size: [2]f64 = .{ 0, 0 },
    /// Of the border box and its margins.
    corner: [2]f64 = .{ 0, 0 },
    is_below: bool,
    /// How long its content is along its side, broken wherever it may be and nowhere, and how high it is.
    least: f64 = 0,
    most: f64 = 0,
    wide: f64 = 0,
    high: f64 = 0,

    const by_content = -1;

    fn of(look: *const Look, place: Place, style: *const css.computed_style.ComputedStyle, arena: Allocator) !Margin {
        const top, const right, const bottom, const left = look.margins;
        const wide = look.size[0] - left - right;
        const high = look.size[1] - top - bottom;
        const room: [4]f64 = switch (place) {
            .top_left_corner => .{ 0, 0, left, top },
            .top_left, .top_center, .top_right => .{ left, 0, wide, top },
            .top_right_corner => .{ look.size[0] - right, 0, right, top },
            .right_top, .right_middle, .right_bottom => .{ look.size[0] - right, top, right, high },
            .bottom_right_corner => .{ look.size[0] - right, look.size[1] - bottom, right, bottom },
            .bottom_left, .bottom_center, .bottom_right => .{ left, look.size[1] - bottom, wide, bottom },
            .bottom_left_corner => .{ 0, look.size[1] - bottom, left, bottom },
            .left_top, .left_middle, .left_bottom => .{ 0, top, left, high },
        };
        var out: Margin = .{ .place = place, .room = room, .margins = undefined, .is_auto = undefined, .frames = undefined, .paddings = undefined, .asks = undefined, .is_below = false };
        const borders = try bordersOf(style, arena);
        for (0..4) |side| {
            const whole = room[if (side % 2 == 0) 3 else 2];
            const its = try lengthIn(style, ([4]Longhand{ .margin_top, .margin_right, .margin_bottom, .margin_left })[side], whole, arena);
            out.margins[side], out.is_auto[side] = .{ its orelse 0, its == null };
            out.paddings[side] = @max(0, try lengthIn(style, ([4]Longhand{ .padding_top, .padding_right, .padding_bottom, .padding_left })[side], whole, arena) orelse 0);
            out.frames[side] = borders[side] + out.paddings[side];
        }
        for (&out.asks, [2]Longhand{ .width, .height }, 0..) |*asks, longhand, axis| {
            const text = try textOf(style, longhand, arena);
            asks.* = if (std.mem.eql(u8, text, "auto") or std.mem.eql(u8, text, "stretch")) null else (parsed(text, room[2 + axis]) orelse by_content);
            if (asks.*) |*its| if (its.* >= 0 and style.keyword(.box_sizing) == .border_box) {
                its.* = @max(0, its.* - out.inner(axis));
            };
        }
        const down = try textOf(style, .baseline_shift, arena);
        out.stands = if (std.mem.eql(u8, down, "top")) "start" else if (std.mem.eql(u8, down, "bottom")) "end" else "center";
        const z = try textOf(style, .z_index, arena);
        out.is_below = z.len != 0 and z[0] == '-';
        return out;
    }

    /// Whether those at its side stand one below the other.
    fn isUpright(self: *const Margin) bool {
        return switch (self.place) {
            .left_top, .left_middle, .left_bottom, .right_top, .right_middle, .right_bottom => true,
            else => false,
        };
    }

    fn isCorner(self: *const Margin) bool {
        return switch (self.place) {
            .top_left_corner, .top_right_corner, .bottom_right_corner, .bottom_left_corner => true,
            else => false,
        };
    }

    fn inner(self: *const Margin, axis: usize) f64 {
        return if (axis == 0) self.frames[1] + self.frames[3] else self.frames[0] + self.frames[2];
    }

    /// With its borders, paddings and margins.
    fn outer(self: *const Margin, axis: usize) f64 {
        return self.size[axis] + self.around(axis);
    }

    fn around(self: *const Margin, axis: usize) f64 {
        return self.inner(axis) + if (axis == 0) self.margins[1] + self.margins[3] else self.margins[0] + self.margins[2];
    }

    fn contentOf(self: *const Margin, axis: usize) f64 {
        return if (axis == 0) self.wide else self.high;
    }

    /// 5.3.3, "fixed dimensions": between the page and the edge of the sheet, or both ways in a corner. Where it is not as large as its place the margin at the edge of the sheet is as large as it has to be.
    fn fixed(self: *Margin, axis: usize) void {
        const before: usize, const after: usize = if (axis == 0) .{ 3, 1 } else .{ 0, 2 };
        const whole = self.room[2 + axis];
        const inner_ = self.inner(axis);
        if (self.asks[axis]) |asks| {
            self.size[axis] = if (asks < 0) self.contentOf(axis) else asks;
            const free = whole - inner_ - self.size[axis];
            const both = self.is_auto[before] and self.is_auto[after];
            const rest = free - self.margins[before] - self.margins[after];
            if (both and free > 0) {
                self.margins[before], self.margins[after] = .{ free / 2, free / 2 };
            } else if (self.is_auto[after] and rest > 0) {
                self.margins[after] = rest;
            } else if (self.is_auto[before] and rest > 0) {
                self.margins[before] = rest;
            } else {
                const is_at_start = switch (self.place) {
                    .top_left_corner => true,
                    .top_right_corner => axis == 1,
                    .bottom_left_corner => axis == 0,
                    .bottom_right_corner => false,
                    .top_left, .top_center, .top_right, .left_top, .left_middle, .left_bottom => true,
                    else => false,
                };
                // (An `auto` one that would be less than nothing is nothing, and then it is as if none were `auto`.)
                if (is_at_start) self.margins[before] = free - self.margins[after] else self.margins[after] = free - self.margins[before];
            }
        } else self.size[axis] = whole - self.around(axis);
    }

    fn across(self: *Margin) void {
        if (self.isCorner()) {
            self.fixed(0);
            self.fixed(1);
        } else self.fixed(if (self.isUpright()) 0 else 1);
    }
};

/// Where each of them is.
fn setPlaces(look: *const Look, boxes: []Margin) void {
    for (boxes) |*box| {
        box.across();
        box.corner = .{ box.room[0], box.room[1] };
    }
    for ([4][3]Place{
        .{ .top_left, .top_center, .top_right },
        .{ .left_top, .left_middle, .left_bottom },
        .{ .bottom_left, .bottom_center, .bottom_right },
        .{ .right_top, .right_middle, .right_bottom },
    }, 0..) |side, n| {
        var three: [3]?*Margin = @splat(null);
        for (boxes) |*box| for (&three, side) |*own, its| {
            if (box.place == its) own.* = box;
        };
        const axis = n % 2;
        const whole = (if (axis == 0) look.size[0] - look.margins[1] - look.margins[3] else look.size[1] - look.margins[0] - look.margins[2]);
        share(&three, axis, whole);
        if (three[1]) |box| box.corner[axis] += (whole - box.outer(axis)) / 2;
        if (three[2]) |box| box.corner[axis] += whole - box.outer(axis);
    }
}

/// 5.3.2: how much of the `whole` each has of the three at one side.
fn share(three: *const [3]?*Margin, axis: usize, whole: f64) void {
    for (three) |own| if (own) |box| if (box.asks[axis]) |asks| {
        box.size[axis] = if (asks < 0) box.contentOf(axis) else asks;
    };
    const Range = struct {
        least: f64 = 0,
        most: f64 = 0,
        is_auto: bool = true,

        fn of(box: *const Margin, axis_: usize) @This() {
            if (box.asks[axis_] != null) return .{ .least = box.outer(axis_), .most = box.outer(axis_), .is_auto = false };
            const more = box.around(axis_);
            return .{ .least = more + box.least, .most = more + box.most };
        }

        /// How much the first of two has. ("Flex fit".)
        fn fit(one: @This(), other: @This(), whole_: f64) f64 {
            if (!one.is_auto) return one.most;
            if (!other.is_auto) return whole_ - other.most;
            const by, const from = if (one.most + other.most <= whole_) .{ [2]f64{ one.most, other.most }, [2]f64{ one.most, other.most } } else if (one.least + other.least <= whole_) .{ [2]f64{ one.most - one.least, other.most - other.least }, [2]f64{ one.least, other.least } } else .{ [2]f64{ one.least, other.least }, [2]f64{ one.least, other.least } };
            const all = by[0] + by[1];
            return from[0] + (whole_ - from[0] - from[1]) * if (all > 0) by[0] / all else 0.5;
        }
    };
    const setTo = struct {
        fn of(box: *Margin, axis_: usize, outer: f64) void {
            if (box.asks[axis_] == null) box.size[axis_] = outer - box.around(axis_);
        }
    }.of;
    if (three[1]) |middle| {
        const own: Range = .of(middle, axis);
        // "An imaginary box AC": as large as twice the larger of the two that it is of.
        var beside: ?f64 = null;
        for ([2]?*Margin{ three[0], three[2] }) |side| if (side) |box| {
            const its: Range = .of(box, axis);
            const twice: Range = .{ .least = 2 * its.least, .most = 2 * its.most, .is_auto = its.is_auto };
            beside = @max(beside orelse 0, if (own.is_auto) (if (its.is_auto and own.most + twice.most <= 0) whole * 2 / 3 else twice.fit(own, whole)) else whole - own.most);
        };
        if (own.is_auto) setTo(middle, axis, whole - (beside orelse 0));
        for ([2]?*Margin{ three[0], three[2] }) |side| if (side) |box| setTo(box, axis, (whole - middle.outer(axis)) / 2);
        return;
    }
    const first = three[0] orelse {
        if (three[2]) |last| setTo(last, axis, whole);
        return;
    };
    const last = three[2] orelse return setTo(first, axis, whole);
    const its = Range.of(first, axis).fit(.of(last, axis), whole);
    setTo(first, axis, its);
    setTo(last, axis, whole - its);
}

/// The value of `longhand` as it is written.
fn textOf(style: *const css.computed_style.ComputedStyle, longhand: Longhand, arena: Allocator) Allocator.Error![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    try css.properties.serializeValue(longhand, style.get(longhand), &text, arena);
    return text.items;
}

/// How thick the borders are: one without a style is none.
fn bordersOf(style: *const css.computed_style.ComputedStyle, arena: Allocator) Allocator.Error!Sides {
    var out: Sides = @splat(0);
    for (&out, [_]Longhand{ .border_top_width, .border_right_width, .border_bottom_width, .border_left_width }, [_]Longhand{ .border_top_style, .border_right_style, .border_bottom_style, .border_left_style }) |*own, width, its_style| {
        const keyword = style.keyword(its_style);
        if (keyword != .none and keyword != .hidden) own.* = try lengthIn(style, width, 0, arena) orelse 0;
    }
    return out;
}

/// In px; null for `auto` and any other word.
fn lengthIn(style: *const css.computed_style.ComputedStyle, longhand: Longhand, whole: f64, arena: Allocator) Allocator.Error!?f64 {
    // (As it is, for a text has fewer digits.)
    const value = style.get(longhand);
    if (value == .length and value.length.unit == .px) return closest(value.length.value);
    return closest(parsed(try textOf(style, longhand, arena), whole) orelse return null);
}

/// No sheet is longer, nor anything on it. (That many px are 550 m; printed ten times as small, the least that a client may ask for, it is still a length that a layout has.)
const longest: f64 = 1 << 21;

/// A length that a rule says, as one that there is: "the closest value supported" (CSS Values 4 5).
fn closest(length: f64) f64 {
    return if (std.math.isNan(length)) 0 else std.math.clamp(length, -longest, longest);
}

/// A computed length: px, a percentage of `whole`, or the sum of the two. It may be endless, or no number.
fn parsed(text: []const u8, whole: f64) ?f64 {
    var inner = text;
    if (std.mem.startsWith(u8, inner, "calc(")) inner = inner["calc(".len .. inner.len - 1];
    var out: f64 = 0;
    var way: f64 = 1;
    var words = std.mem.tokenizeScalar(u8, inner, ' ');
    var any = false;
    while (words.next()) |word| {
        if (std.mem.eql(u8, word, "+") or std.mem.eql(u8, word, "-")) {
            way = if (word[0] == '+') 1 else -1;
            continue;
        }
        const is_share = std.mem.endsWith(u8, word, "%");
        const number = std.fmt.parseFloat(f64, if (is_share) word[0 .. word.len - 1] else if (std.mem.endsWith(u8, word, "px")) word[0 .. word.len - 2] else word) catch return null;
        out += way * if (is_share) number / 100 * whole else number;
        any = true;
    }
    return if (any) out else null;
}

fn sum(sides: Sides) f64 {
    return sides[0] + sides[1] + sides[2] + sides[3];
}

/// Whether `text`, declarations of a page, has any by which something of its box is seen.
fn isSeen(text: []const u8) bool {
    for ([_][]const u8{ "background", "border", "outline", "box-shadow" }) |name| if (std.mem.find(u8, text, name) != null) return true;
    return false;
}

fn originOf(text: []const u8) enum { border, padding, content } {
    const name = "background-origin:";
    const at = std.mem.findLast(u8, text, name) orelse return .padding;
    const value = std.mem.trimStart(u8, text[at + name.len ..], " ");
    return if (std.mem.startsWith(u8, value, "border-box")) .border else if (std.mem.startsWith(u8, value, "content-box")) .content else .padding;
}

fn elementNamed(root: *NodeBase, id: []const u8) ?*NodeBase {
    var at = dom.descendant_elements.elementAfter(root, root);
    while (at) |node| : (at = dom.descendant_elements.elementAfter(node, root)) {
        const element = node.registeredInstance() orelse continue;
        if (std.mem.eql(u8, dom.accessibility.attribute(element, "id") orelse continue, id)) return node;
    }
    return null;
}

/// `text` as a part of an attribute's value between double quotes.
fn attribute(out: *std.ArrayList(u8), arena: Allocator, text: []const u8) Allocator.Error!void {
    for (text) |c| switch (c) {
        '&' => try out.appendSlice(arena, "&amp;"),
        '"' => try out.appendSlice(arena, "&quot;"),
        else => try out.append(arena, c),
    };
}

test "a length as a style has it" {
    try std.testing.expectEqual(12, parsed("12px", 100));
    try std.testing.expectEqual(25, parsed("25%", 100));
    try std.testing.expectEqual(20, parsed("calc(25% - 5px)", 100));
    try std.testing.expectEqual(null, parsed("auto", 100));
    try std.testing.expectEqual(null, parsed("min-content", 100));
}

test "three boxes at a side share it (CSS Paged Media 3 5.3.2)" {
    const Trial = struct {
        fn of(place_: Place, least: f64, most: f64, asks: ?f64) Margin {
            return .{ .place = place_, .room = .{ 0, 0, 0, 0 }, .margins = @splat(0), .is_auto = @splat(false), .frames = @splat(0), .asks = .{ asks, null }, .is_below = false, .least = least, .most = most };
        }

        fn expect(wanted: [3]f64, one: ?[3]f64, two: ?[3]f64, three: ?[3]f64, whole: f64) !void {
            var boxes: [3]Margin = undefined;
            var all: [3]?*Margin = @splat(null);
            for (&boxes, &all, [3]?[3]f64{ one, two, three }, [3]Place{ .top_left, .top_center, .top_right }) |*box, *own, given, place_| if (given) |its| {
                box.* = of(place_, its[0], its[1], if (its[2] < 0) null else its[2]);
                own.* = box;
            };
            share(&all, 0, whole);
            for (wanted, all) |size, own| if (own) |box| try std.testing.expectApproxEqAbs(size, box.size[0], 1e-9);
        }
    };
    // Twice the larger one, and the middle one, by how wide they are.
    try Trial.expect(.{ 7.5, 5, 7.5 }, .{ 3, 3, -1 }, .{ 2, 2, -1 }, .{ 2, 2, -1 }, 20);
    // None has room for its longest word.
    try Trial.expect(.{ 7.5, 5, 7.5 }, .{ 18, 26, -1 }, .{ 12, 12, -1 }, .{ 6, 6, -1 }, 20);
    // One says how wide it is: the middle one stays in the middle.
    try Trial.expect(.{ 4, 12, 4 }, .{ 1, 1, -1 }, .{ 5, 5, -1 }, .{ 0, 0, 4 }, 20);
    try Trial.expect(.{ 7.5, 5, 2 }, .{ 6, 6, -1 }, .{ 4, 4, -1 }, .{ 0, 0, 2 }, 20);
    try Trial.expect(.{ 150, 150, 150 }, .{ 0, 0, -1 }, .{ 0, 0, -1 }, .{ 0, 0, -1 }, 450);
    try Trial.expect(.{ 0, 300, 0 }, .{ 0, 0, -1 }, .{ 5, 5, -1 }, .{ 0, 0, -1 }, 300);
    try Trial.expect(.{ 4, 0, 16 }, .{ 3, 3, -1 }, null, .{ 12, 12, -1 }, 20);
    try Trial.expect(.{ 20, 0, 0 }, .{ 3, 3, -1 }, null, null, 20);
}
