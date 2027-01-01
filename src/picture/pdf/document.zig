//! The document around its pages (ISO 32000-2, 7.7): what pages share - states, pictures, fonts -, links and the places that they lead to, headings, title and language.

const std = @import("std");
const dropping = @import("dropping");
const dl = @import("display_list");
const sorting = @import("sorting");
const root = @import("root.zig");
const files = @import("file.zig");
const shapes = @import("shapes.zig");
const Content = @import("content.zig").Content;
const Fonts = @import("letters.zig").Fonts;
const Pictures = @import("pictures.zig").Pictures;
const Player = @import("player.zig").Player;
const Reaches = @import("reach.zig").Reaches;
const sheets = @import("sheets.zig");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;
const Text = files.Text;
const Ref = files.Ref;
const Error = files.Error;

/// PDF's points in a CSS pixel.
pub const points_per_pixel = 0.75;

/// PDF's blend modes (11.3.5), which are Compositing 1's.
pub const Blend = enum(u8) {
    Normal,
    Multiply,
    Screen,
    Overlay,
    Darken,
    Lighten,
    ColorDodge,
    ColorBurn,
    HardLight,
    SoftLight,
    Difference,
    Exclusion,
    Hue,
    Saturation,
    Color,
    Luminosity,
};

/// What lets through some of what is drawn (11.6.5.2): a form, by how much of it is there or by how light it is (`Document.lightMask`, `Document.sheetMask`).
///
/// Its own numbers begin at 0, and what is drawn is moved for the moment in which it is set: Apple's reader puts a mask elsewhere whose box begins at another place under a matrix that
/// makes it larger or smaller.
pub const Mask = struct {
    form: Ref,
    by: By,
    /// Where its 0, 0 is on the paper: whole numbers.
    x: f64,
    y: f64,

    pub const By = enum(u8) {
        alpha,
        /// Where nothing of the form is, all comes through.
        not_alpha,
        /// Beside the form it is black: nothing comes through.
        light,
    };
};

pub const Document = struct {
    allocator: Allocator,
    options: *const root.Options,
    file: files.File,
    fonts: Fonts,
    pictures: Pictures,
    // tombstones: it only grows, as long as one document is written.
    states: std.AutoHashMapUnmanaged(StateKey, Ref) = .empty,
    /// Objects that are the same each time that they are wanted, by what they say.
    known: std.StringHashMapUnmanaged(Ref) = .empty,
    /// And streams.
    streams: Streams,
    blocks: Blocks,
    /// How far the commands go of each list that is in the document.
    reaches: std.AutoHashMapUnmanaged(*const dl.List, Reaches) = .empty,
    lists: std.heap.ArenaAllocator,
    /// For one object at a time.
    body: Text,
    /// The page that is being written, in CSS pixels.
    paper: shapes.Box = .nothing,
    /// Of `Options.pixels`.
    pixels_left: f64,

    const StateKey = struct { alpha: u16, blend: Blend, mask: Ref, by: Mask.By };

    fn init(allocator: Allocator, out: *std.Io.Writer, options: *const root.Options) Error!Document {
        return .{
            .allocator = allocator,
            .options = options,
            .pixels_left = options.pixels,
            .file = try .init(allocator, out, options.most_bytes),
            .fonts = .init(allocator),
            .pictures = .init(allocator),
            .streams = .init(allocator),
            .blocks = .init(allocator),
            .lists = .init(allocator),
            .body = .init(allocator),
        };
    }

    fn deinit(self: *Document) void {
        self.file.deinit();
        self.fonts.deinit();
        self.pictures.deinit();
        self.states.deinit(self.allocator);
        var keys = self.known.keyIterator();
        while (keys.next()) |own| self.allocator.free(own.*);
        self.known.deinit(self.allocator);
        self.streams.deinit();
        self.blocks.deinit();
        self.lists.deinit();
        self.body.deinit();
        self.* = undefined;
    }

    pub fn grid(self: *const Document) shapes.Grid {
        return .{ .per = if (self.options.grid > 0) self.options.grid else 1 };
    }

    /// The lists that were drawn so far are let go of: what stood at their place is known no longer.
    fn forgetLists(self: *Document) void {
        self.reaches = .empty;
        _ = self.lists.reset(.{ .retain_with_limit = 1 << 20 });
        self.pictures.forget();
    }

    /// Of `list`, which stays where it is until all lists are let go of.
    pub fn reachesOf(self: *Document, list: *const dl.List) Error!Reaches {
        if (self.reaches.get(list)) |known| return known;
        const allocator = self.lists.allocator();
        const own: Reaches = try .of(allocator, self, list);
        try self.reaches.put(allocator, list, own);
        return own;
    }

    /// Sets how what comes is put on what is there: how see-through it is, by which mode, and through which mask.
    pub fn setState(self: *Document, content: *Content, alpha: f64, blend: Blend, mask: ?Mask) Error!void {
        const key: StateKey = .{ .alpha = @intFromFloat(@round(std.math.clamp(alpha, 0, 1) * 10_000)), .blend = blend, .mask = if (mask) |its| its.form else 0, .by = if (mask) |its| its.by else .alpha };
        // (A stream begins so.)
        if (content.now.state == 0 and key.alpha == 10_000 and blend == .Normal and mask == null) return;
        const entry = try self.states.getOrPut(self.allocator, key);
        if (!entry.found_existing) {
            errdefer _ = self.states.remove(key);
            const body = &self.body;
            body.clear();
            const part = @as(f64, @floatFromInt(key.alpha)) / 10_000;
            try body.add("<</ca ");
            try body.factor(part);
            try body.add("/CA ");
            try body.factor(part);
            try body.print("/BM/{t}/SMask", .{blend});
            if (mask) |its| {
                try body.print("<</S/{s}/G {d} 0 R{s}>>", .{ if (its.by == .alpha or its.by == .not_alpha) "Alpha" else "Luminosity", its.form, switch (its.by) {
                    .alpha, .light => "",
                    .not_alpha => "/TR<</FunctionType 2/Domain[0 1]/C0[1]/C1[0]/N 1>>",
                } });
            } else try body.add("/None");
            try body.add(">>");
            entry.value_ptr.* = try self.file.add(body.bytes.items);
        }
        const state = entry.value_ptr.*;
        const own = mask orelse return content.setState(state);
        content.has_mask = true;
        if (content.now.state == state) return;
        try content.text.print("1 0 0 1 {d} {d} cm\n", .{ own.x, own.y });
        try content.setState(state);
        try content.text.print("1 0 0 1 {d} {d} cm\n", .{ 0 - own.x, 0 - own.y });
    }

    /// The object that says `body`: one, however often it is wanted.
    pub fn shared(self: *Document, body: []const u8) Error!Ref {
        if (self.known.get(body)) |ref| return ref;
        try self.known.ensureUnusedCapacity(self.allocator, 1);
        const own = try self.allocator.dupe(u8, body);
        errdefer self.allocator.free(own);
        const ref = try self.file.add(body);
        self.known.putAssumeCapacity(own, ref);
        return ref;
    }

    /// The stream of drawing with `data` and `entries`: one, however often it is wanted, as far as `Streams` remembers. So what is on every sheet names the same ones on each, and is the same itself.
    pub fn sharedStream(self: *Document, entries: []const u8, data: []const u8) Error!Ref {
        if (self.streams.find(entries, data)) |ref| return ref;
        const ref = try self.file.reserve();
        try self.file.stream(ref, entries, data, .text);
        try self.streams.keep(entries, data, ref);
        return ref;
    }

    /// A mask of what `content` has within `box`, in grey: as much comes through as it is light, and nothing beside it.
    pub fn lightMask(self: *Document, content: *const Content, box: shapes.Box) Error!Mask {
        return self.maskOf(content, box, .light);
    }

    /// A mask of `sheet`, a form that is within `box`: as much comes through as is there of it, or as is not.
    pub fn sheetMask(self: *Document, sheet: Ref, box: shapes.Box, by: Mask.By) Error!Mask {
        var content: Content = .init(self.allocator);
        defer content.deinit();
        try content.name(.object, sheet);
        try content.text.add("Do\n");
        return self.maskOf(&content, box, by);
    }

    fn maskOf(self: *Document, content: *const Content, box: shapes.Box, by: Mask.By) Error!Mask {
        const x = @floor(box.left);
        const y = @floor(box.top);
        const body = &self.body;
        body.clear();
        try body.add("/Type/XObject/Subtype/Form/BBox");
        // (A little more than it has: some reader leaves out the last pixel.)
        try (shapes.Box{ .left = 0, .top = 0, .right = @ceil(box.right) - x + 1, .bottom = @ceil(box.bottom) - y + 1 }).array(body);
        try body.print("/Group<</S/Transparency/CS/Device{s}/I true>>", .{if (by == .light) "Gray" else "RGB"});
        const ref = try self.drawing(content, .{ 0 - x, 0 - y });
        return .{ .form = ref, .by = by, .x = x, .y = y };
    }

    /// What `own` has comes next in `content`, each of which began as a stream does. True: it is a form, which was there before; false: nothing was written, for it comes the first time, or is not to be one.
    pub fn putAgain(self: *Document, content: *Content, own: *const Content) Error!bool {
        if (own.text.bytes.items.len < Blocks.least_bytes or own.has_mask) return false;
        for (own.uses.keys()) |use| if (use.kind == .pattern) return false;
        const block = try self.blocks.find(own.text.bytes.items, self.paper) orelse return false;
        if (block.ref == 0) block.ref = try self.form(own, self.paper, .none);
        try self.beginAnew(content);
        try content.name(.object, block.ref);
        try content.text.add("Do\n");
        try content.restore();
        return true;
    }

    /// The same in its own bytes.
    pub fn put(self: *Document, content: *Content, own: *const Content) Error!void {
        if (own.isEmpty()) return;
        try self.beginAnew(content);
        try content.take(own);
        try content.restore();
    }

    /// What comes finds `content` as a stream begins.
    fn beginAnew(self: *Document, content: *Content) Error!void {
        try content.save();
        try content.fillColor(@splat(0));
        try content.strokeColor(@splat(0));
        if (content.now.state != 0) try self.setState(content, 1, .Normal, null);
    }

    pub const Group = enum {
        /// Drawn as if its commands stood where it is used.
        none,
        /// A sheet of its own (11.4.5): it begins empty.
        sheet,
    };

    /// What `content` has as a form (8.10), in the numbers of the paper. Nothing of it is seen outside of `box`.
    pub fn form(self: *Document, content: *const Content, box: shapes.Box, group: Group) Error!Ref {
        const body = &self.body;
        body.clear();
        try body.add("/Type/XObject/Subtype/Form/BBox");
        try box.array(body);
        switch (group) {
            .none => {},
            .sheet => try body.add("/Group<</S/Transparency/CS/DeviceRGB/I true>>"),
        }
        return self.drawing(content, .{ 0, 0 });
    }

    /// The stream of `content`, which is drawn from another one, moved by `by`; `body` has its entries so far.
    ///
    /// A form begins with the colours that hold where it is drawn (8.10), and a pattern with those that its parent's stream begins with (8.7.3), and the content takes black for what is there first. So that
    /// is said.
    pub fn drawing(self: *Document, content: *const Content, by: [2]f64) Error!Ref {
        try content.resources(&self.body);
        var text: Text = .init(self.allocator);
        defer text.deinit();
        try text.add("0 g\n0 G\n");
        if (by[0] != 0 or by[1] != 0) try text.print("1 0 0 1 {d} {d} cm\n", .{ by[0], by[1] });
        try text.add(content.text.bytes.items);
        return self.sharedStream(self.body.bytes.items, text.bytes.items);
    }
};

/// Where a link of the document may lead to.
pub const Place = struct {
    name: []const u8,
    page: usize,
    at: shapes.Point,

    fn before(_: void, a: Place, b: Place) bool {
        return switch (std.mem.order(u8, a.name, b.name)) {
            .lt => true,
            .gt => false,
            .eq => a.page < b.page,
        };
    }
};

pub fn write(allocator: Allocator, out: *std.Io.Writer, pages: []const root.Page, options: root.Options) Error!void {
    const maker: *Maker = try .begin(allocator, out, options);
    defer maker.end();
    for (pages) |*page| _ = try maker.addSheet(page.width, page.height, page.turn);
    for (pages, 0..) |*page, n| try maker.draw(@intCast(n), .page, page.parts);
    try maker.finish(options.headings);
}

/// A document whose sheets are drawn as they come, in any order, and whose lists are let go of before the last one is there (`forget`): what stays is some hundred bytes for a sheet, its links and its places.
pub const Maker = struct {
    allocator: Allocator,
    options: root.Options,
    doc: Document,
    /// What is kept until the end.
    kept: std.heap.ArenaAllocator,
    sheets: std.ArrayList(Sheet) = .empty,
    places: std.ArrayList(Place) = .empty,
    title: []const u8 = "",
    language: []const u8 = "",

    /// What is over what on a sheet. Each is drawn once at the most.
    pub const Level = enum { below, page, above };

    const Sheet = struct {
        ref: Ref,
        width: f64,
        height: f64,
        turn: u16,
        /// 0: nothing is there.
        streams: [@typeInfo(Level).@"enum".field_names.len]Ref = @splat(0),
        uses: std.ArrayList(Content.Use) = .empty,
        links: std.ArrayList(Link) = .empty,
    };

    /// An annotation, without its last bytes. `name`: of the place in the document that it leads to, which is known at the end.
    pub const Link = struct { text: []const u8, name: ?[]const u8 };

    /// The links of a sheet, which are written at the end.
    pub const Links = struct {
        allocator: Allocator,
        all: *std.ArrayList(Link),

        pub fn add(self: *const Links, text: []const u8, name: ?[]const u8) Allocator.Error!void {
            try self.all.append(self.allocator, .{ .text = try self.allocator.dupe(u8, text), .name = if (name) |own| try self.allocator.dupe(u8, own) else null });
        }
    };

    /// `out` is the caller's, who flushes it. `options.headings` is for `write` alone.
    pub fn begin(allocator: Allocator, out: *std.Io.Writer, options: root.Options) Error!*Maker {
        const self = try allocator.create(Maker);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .options = options, .doc = undefined, .kept = .init(allocator) };
        self.doc = try .init(allocator, out, &self.options);
        self.doc.file.given_up = self.options.given_up;
        return self;
    }

    pub fn end(self: *Maker) void {
        self.doc.deinit();
        self.kept.deinit();
        self.allocator.destroy(self);
    }

    /// One more, which has nothing on it yet: its number, from 0.
    pub fn addSheet(self: *Maker, width: f64, height: f64, turn: u16) Error!u32 {
        try self.sheets.append(self.kept.allocator(), .{
            .ref = try self.doc.file.reserve(),
            .width = std.math.clamp(width, 1, root.Page.max_size),
            .height = std.math.clamp(height, 1, root.Page.max_size),
            .turn = turn,
        });
        return @intCast(self.sheets.items.len - 1);
    }

    /// What is on sheet `n` at `level`. With more than one level `Options.has_levels` has to say so.
    pub fn draw(self: *Maker, n: u32, level: Level, parts: []const root.Part) Error!void {
        invariant.assert(self.options.has_levels or level == .page, @src());
        const sheet = &self.sheets.items[n];
        const kept = self.kept.allocator();
        const allocator = self.allocator;
        const doc = &self.doc;
        for (parts) |*part| {
            try placesOf(kept, part, n, &self.places);
            if (self.title.len == 0) self.title = try kept.dupe(u8, part.list.textOf(part.list.title));
            if (self.language.len == 0) self.language = try kept.dupe(u8, part.list.textOf(part.list.language));
        }
        const paper: shapes.Box = .{ .left = 0, .top = 0, .right = sheet.width, .bottom = sheet.height };
        doc.paper = paper;
        // PDF's y goes up from the lower edge.
        const base: shapes.Matrix = .{ .a = points_per_pixel, .d = -points_per_pixel, .f = sheet.height * points_per_pixel };
        var content: Content = .init(allocator);
        defer content.deinit();
        content.outer = base;
        // Where what is on the paper already is taken as one, it has to be a form, whose numbers are the paper's. (That is what is on this level.)
        for (parts) |*part| if (Player.takesSoFar(part.list, part.list.main)) {
            content.outer = .identity;
        };
        const links: Links = .{ .allocator = kept, .all = &sheet.links };
        for (parts) |*part| {
            const area = part.area orelse dl.Rect.of(0, 0, part.list.size.x, part.list.size.y);
            const matrix: shapes.Matrix = .{ .a = part.scale, .d = part.scale, .e = part.x - @as(f64, area.x) * part.scale, .f = part.y - @as(f64, area.y) * part.scale };
            const seen: shapes.Box = .around(matrix, area);
            if (!seen.meets(paper)) continue;
            var player: Player = .init(doc, part.list, &content, matrix, paper.with(seen));
            defer player.deinit();
            player.links = &links;
            // (The paper's own edge needs no clip.)
            const is_cut = !seen.has(paper);
            if (is_cut) {
                var edge: Text = .init(allocator);
                defer edge.deinit();
                try seen.write(&edge);
                try content.clip(edge.bytes.items, .nonzero);
            }
            if (!try sheets.asOne(&player, part.list.main)) try player.playBlocks(part.list.main);
            if (is_cut) try content.unclip();
        }
        if (content.isEmpty()) return;
        var text: Text = .init(allocator);
        defer text.deinit();
        if (self.options.has_levels) try text.add("q\n");
        try base.write(&text);
        try text.add("cm\n");
        if (std.meta.eql(content.outer, base)) {
            try text.add(content.text.bytes.items);
            for (content.uses.keys()) |own| try self.take(sheet, own);
        } else {
            // (As a group, which the page is itself: Apple's reader shows no masks in a form that is none.)
            const whole = try doc.form(&content, paper, .sheet);
            try text.print("/X{d} Do\n", .{whole});
            try self.take(sheet, .{ .kind = .object, .ref = whole });
        }
        if (self.options.has_levels) try text.add("Q\n");
        const stream = &sheet.streams[@backingInt(level)];
        invariant.assert(stream.* == 0, @src());
        stream.* = try doc.file.reserve();
        try doc.file.stream(stream.*, "", text.bytes.items, .text);
    }

    fn take(self: *Maker, sheet: *Sheet, use: Content.Use) Allocator.Error!void {
        for (sheet.uses.items) |own| if (std.meta.eql(own, use)) return;
        try sheet.uses.append(self.kept.allocator(), use);
    }

    /// The lists that were drawn so far may go.
    pub fn forget(self: *Maker) void {
        self.doc.forgetLists();
    }

    /// All sheets are drawn.
    pub fn finish(self: *Maker, headings: []const root.Heading) Error!void {
        const doc = &self.doc;
        const allocator = self.allocator;
        const catalog = try doc.file.reserve();
        const tree = try doc.file.reserve();
        sorting.stable(Place, self.places.items, {}, Place.before);
        // (The first one of a name is meant.)
        var count: usize = 0;
        for (self.places.items) |place| if (count == 0 or !std.mem.eql(u8, self.places.items[count - 1].name, place.name)) {
            self.places.items[count] = place;
            count += 1;
        };
        dropping.from(&self.places, count);
        for (self.sheets.items) |*sheet| try self.writeSheet(sheet, tree);
        try doc.fonts.write(doc);

        var body: Text = .init(allocator);
        defer body.deinit();
        try body.add("<</Type/Pages/Count ");
        try body.print("{d}/Kids[", .{self.sheets.items.len});
        for (self.sheets.items) |*sheet| try body.print("{d} 0 R ", .{sheet.ref});
        try body.add("]>>");
        try doc.file.object(tree, body.bytes.items);
        const outline = try self.writeHeadings(headings);
        const names = try self.writePlaces();
        // (An empty one is none: a page without a title. Poppler 26.04 ends at an empty one.)
        const title = self.options.title orelse self.title;
        const language = self.options.language orelse self.language;
        const about = try writeAbout(doc, if (title.len != 0) title else null, language, self.options.created);
        body.clear();
        try body.print("<</Type/Catalog/Pages {d} 0 R/Metadata {d} 0 R", .{ tree, about.metadata });
        if (names) |ref| try body.print("/Names<</Dests {d} 0 R>>", .{ref});
        if (outline) |ref| try body.print("/Outlines {d} 0 R/PageMode/UseOutlines", .{ref});
        if (language.len != 0) {
            try body.add("/Lang");
            try body.textString(language);
        }
        // (Who has a title shows that, and not the file's name.)
        if (title.len != 0) try body.add("/ViewerPreferences<</DisplayDocTitle true>>");
        try body.add(">>");
        try doc.file.object(catalog, body.bytes.items);
        try doc.file.finish(catalog, about.info);
    }

    fn writeSheet(self: *Maker, sheet: *const Sheet, tree: Ref) Error!void {
        var body: Text = .init(self.allocator);
        defer body.deinit();
        try body.print("<</Type/Page/Parent {d} 0 R/MediaBox [0 0 ", .{tree});
        try body.place(sheet.width * points_per_pixel);
        try body.place(sheet.height * points_per_pixel);
        // (Programs look for this one as text, with the spaces that Chrome's files have: GitHub #2585.)
        _ = body.bytes.pop();
        try body.add("]");
        if (sheet.turn != 0) try body.print("/Rotate {d}", .{sheet.turn});
        // (Colours are mixed as the page's are.)
        try body.add("/Group<</S/Transparency/CS/DeviceRGB/I true>>");
        var has_links = false;
        for (sheet.links.items) |*link| {
            // HTML 7.4.6.4, "find a potential indicated element": no name is the top of the document, and "top" is, where nothing has that name.
            const has_place = if (link.name) |name| self.hasPlace(name) else false;
            if (link.name) |name| if (!has_place and name.len != 0 and !std.ascii.eqlIgnoreCase(name, "top")) continue;
            if (!has_links) try body.add("/Annots[");
            has_links = true;
            try body.add(link.text);
            if (link.name) |name| {
                try body.add("/Dest");
                if (has_place) try body.string(name) else try self.destination(&body, 0, 0, 0);
            }
            try body.add(">>");
        }
        if (has_links) try body.add("]");
        try Content.resourcesOf(sheet.uses.items, &body);
        var count: usize = 0;
        for (sheet.streams) |ref| count += @intFromBool(ref != 0);
        if (count != 0) try body.add(if (count == 1) "/Contents " else "/Contents[");
        for (sheet.streams) |ref| if (ref != 0) try body.print("{d} 0 R{s}", .{ ref, if (count == 1) "" else " " });
        if (count > 1) try body.add("]");
        try body.add(">>");
        try self.doc.file.object(sheet.ref, body.bytes.items);
    }

    fn hasPlace(self: *const Maker, name: []const u8) bool {
        return std.sort.binarySearch(Place, self.places.items, name, struct {
            fn order(wanted: []const u8, place: Place) std.math.Order {
                return std.mem.order(u8, wanted, place.name);
            }
        }.order) != null;
    }

    /// `[page /XYZ x y null]` (12.3.2.2): that corner of the window there, and as large as it was.
    fn destination(self: *const Maker, out: *Text, n: usize, x: f64, y: f64) Allocator.Error!void {
        const sheet = &self.sheets.items[n];
        try out.print("[{d} 0 R/XYZ ", .{sheet.ref});
        try out.point(@max(0, x) * points_per_pixel, (sheet.height - @max(0, y)) * points_per_pixel);
        try out.add("null]");
    }

    /// The places by their names, in the order of those (7.9.6).
    fn writePlaces(self: *Maker) Error!?Ref {
        const places = self.places.items;
        const doc = &self.doc;
        if (places.len == 0) return null;
        // A node has so many, and one node over all of them has the others.
        const most = 64;
        const allocator = doc.allocator;
        var body: Text = .init(allocator);
        defer body.deinit();
        var leaves: std.ArrayList(Ref) = .empty;
        defer leaves.deinit(allocator);
        var first: usize = 0;
        while (first < places.len) : (first += most) {
            const some = places[first..@min(first + most, places.len)];
            body.clear();
            try body.add("<<");
            if (places.len > most) {
                try body.add("/Limits[");
                try body.string(some[0].name);
                try body.string(some[some.len - 1].name);
                try body.add("]");
            }
            try body.add("/Names[");
            for (some) |place| {
                try body.string(place.name);
                try self.destination(&body, place.page, place.at.x, place.at.y);
            }
            try body.add("]>>");
            try leaves.append(allocator, try doc.file.add(body.bytes.items));
        }
        if (leaves.items.len == 1) return leaves.items[0];
        body.clear();
        try body.add("<</Kids[");
        for (leaves.items) |leaf| try body.print("{d} 0 R ", .{leaf});
        try body.add("]>>");
        return try doc.file.add(body.bytes.items);
    }

    /// The table of contents beside the document (12.3.3), each heading under the last one that is higher.
    fn writeHeadings(self: *Maker, headings: []const root.Heading) Error!?Ref {
        const doc = &self.doc;
        if (headings.len == 0) return null;
        const allocator = doc.allocator;
        const Node = struct { ref: Ref, parent: usize, previous: ?usize = null, next: ?usize = null, first: ?usize = null, last: ?usize = null, count: usize = 0 };
        // The first one is the outline itself, over them all.
        const nodes = try allocator.alloc(Node, headings.len + 1);
        defer allocator.free(nodes);
        for (nodes) |*node| node.* = .{ .ref = try doc.file.reserve(), .parent = 0 };
        for (headings, 1..) |*heading, i| {
            var above = i - 1;
            while (above != 0 and headings[above - 1].level >= heading.level) above = nodes[above].parent;
            nodes[i].parent = above;
            nodes[i].previous = nodes[above].last;
            if (nodes[above].last) |last| nodes[last].next = i else nodes[above].first = i;
            nodes[above].last = i;
            var up = above;
            while (true) : (up = nodes[up].parent) {
                nodes[up].count += 1;
                if (up == 0) break;
            }
        }
        var body: Text = .init(allocator);
        defer body.deinit();
        for (nodes, 0..) |*node, i| {
            body.clear();
            try body.add("<<");
            if (i == 0) try body.add("/Type/Outlines") else {
                const heading = &headings[i - 1];
                try body.add("/Title");
                try body.textString(heading.text);
                try body.print("/Parent {d} 0 R", .{nodes[node.parent].ref});
                if (node.previous) |other| try body.print("/Prev {d} 0 R", .{nodes[other].ref});
                if (node.next) |other| try body.print("/Next {d} 0 R", .{nodes[other].ref});
                try body.add("/Dest");
                try self.destination(&body, @min(heading.page, self.sheets.items.len - 1), 0, heading.y);
            }
            if (node.first) |first| try body.print("/First {d} 0 R/Last {d} 0 R/Count {d}", .{ nodes[first].ref, nodes[node.last.?].ref, node.count });
            try body.add(">>");
            try doc.file.object(node.ref, body.bytes.items);
        }
        return nodes[0].ref;
    }
};

/// The streams that were written, by all that they say: a hash finds them, and their bytes decide.
const Streams = struct {
    allocator: Allocator,
    // tombstones: nothing is taken out but all at once.
    all: std.AutoHashMapUnmanaged(u64, One) = .empty,
    bytes: usize = 0,

    /// When there are more, all are forgotten: what comes again after that is written once more.
    const most_bytes = 32 << 20;

    const One = struct { text: []u8, entries: usize, ref: Ref };

    fn init(allocator: Allocator) Streams {
        return .{ .allocator = allocator };
    }

    fn deinit(self: *Streams) void {
        self.forget();
        self.all.deinit(self.allocator);
    }

    fn forget(self: *Streams) void {
        var it = self.all.valueIterator();
        while (it.next()) |own| self.allocator.free(own.text);
        dropping.all(&self.all);
        self.bytes = 0;
    }

    fn sumOf(entries: []const u8, data: []const u8) u64 {
        return std.hash.Wyhash.hash(std.hash.Wyhash.hash(0, entries), data);
    }

    fn find(self: *const Streams, entries: []const u8, data: []const u8) ?Ref {
        const own = self.all.getPtr(sumOf(entries, data)) orelse return null;
        return if (own.entries == entries.len and std.mem.eql(u8, own.text[0..own.entries], entries) and std.mem.eql(u8, own.text[own.entries..], data)) own.ref else null;
    }

    fn keep(self: *Streams, entries: []const u8, data: []const u8, ref: Ref) Allocator.Error!void {
        const len = entries.len + data.len;
        if (len > most_bytes / 8) return;
        if (self.bytes + len > most_bytes) self.forget();
        const entry = try self.all.getOrPut(self.allocator, sumOf(entries, data));
        // (Two with one hash: the first one is remembered.)
        if (entry.found_existing) return;
        errdefer self.all.removeByPtr(entry.key_ptr);
        const text = try self.allocator.alloc(u8, len);
        @memcpy(text[0..entries.len], entries);
        @memcpy(text[entries.len..], data);
        entry.value_ptr.* = .{ .text = text, .entries = entries.len, .ref = ref };
        self.bytes += len;
    }
};

/// Drawing that comes again on another sheet in the same bytes, a header that is on each: from the second time on it is one form, which the sheets name. So much of what was drawn last is remembered for
/// that, and compared byte for byte: a sum says only where to look.
const Blocks = struct {
    allocator: Allocator,
    all: std.ArrayList(Block) = .empty,
    bytes: usize = 0,
    clock: u64 = 0,

    const most_bytes = 32 << 20;
    const most = 256;
    /// A form costs its sheet and the file some hundred bytes itself.
    const least_bytes = 512;

    const Block = struct { sum: u64, text: []u8, paper: shapes.Box, ref: Ref, used: u64 };

    fn init(allocator: Allocator) Blocks {
        return .{ .allocator = allocator };
    }

    fn deinit(self: *Blocks) void {
        for (self.all.items) |own| self.allocator.free(own.text);
        self.all.deinit(self.allocator);
    }

    /// The one that says `text` and was drawn before; else it is from now on, and null is the answer.
    fn find(self: *Blocks, text: []const u8, paper: shapes.Box) Allocator.Error!?*Block {
        self.clock += 1;
        const sum = std.hash.Wyhash.hash(0, text);
        for (self.all.items) |*own| if (own.sum == sum and std.meta.eql(own.paper, paper) and std.mem.eql(u8, own.text, text)) {
            own.used = self.clock;
            return own;
        };
        if (text.len > most_bytes) return null;
        while (self.all.items.len == most or self.bytes + text.len > most_bytes) {
            var oldest: usize = 0;
            for (self.all.items, 0..) |*own, i| if (own.used < self.all.items[oldest].used) {
                oldest = i;
            };
            const gone = self.all.swapRemove(oldest);
            self.bytes -= gone.text.len;
            self.allocator.free(gone.text);
        }
        try self.all.ensureUnusedCapacity(self.allocator, 1);
        self.all.appendAssumeCapacity(.{ .sum = sum, .text = try self.allocator.dupe(u8, text), .paper = paper, .ref = 0, .used = self.clock });
        self.bytes += text.len;
        return null;
    }
};

/// (`allocator` keeps them.)
fn placesOf(allocator: Allocator, part: *const root.Part, page: usize, out: *std.ArrayList(Place)) Allocator.Error!void {
    const list = part.list;
    const area = part.area orelse dl.Rect.of(0, 0, list.size.x, list.size.y);
    for (list.tables.places) |place| {
        // (What is beside the list is at its edge.)
        const x = std.math.clamp(place.at.x, 0, list.size.x);
        const y = std.math.clamp(place.at.y, 0, list.size.y);
        const is_last = area.y + area.height >= list.size.y;
        if (y < area.y or (y >= area.y + area.height and !is_last)) continue;
        try out.append(allocator, .{ .name = try allocator.dupe(u8, list.textOf(place.name)), .page = page, .at = .{ .x = part.x + (x - area.x) * part.scale, .y = part.y + (y - area.y) * part.scale } });
    }
}

/// What the document says of itself: twice, for readers of both kinds (14.3).
fn writeAbout(doc: *Document, title: ?[]const u8, language: ?[]const u8, created: ?i64) Error!struct { info: Ref, metadata: Ref } {
    var body: Text = .init(doc.allocator);
    defer body.deinit();
    const maker = "Crane";
    const date: ?struct { year: u16, month: u4, day: u6, seconds: std.time.epoch.DaySeconds } = if (created) |seconds| made: {
        const epoch: std.time.epoch.EpochSeconds = .{ .secs = @intCast(std.math.clamp(seconds, 0, 250_000_000_000)) };
        const year = epoch.getEpochDay().calculateYearDay();
        const month = year.calculateMonthDay();
        break :made .{ .year = year.year, .month = month.month.numeric(), .day = month.day_index + 1, .seconds = epoch.getDaySeconds() };
    } else null;
    try body.add("<</Producer(" ++ maker ++ ")/Creator(" ++ maker ++ ")");
    if (title) |its| {
        try body.add("/Title");
        try body.textString(its);
    }
    if (date) |d| for ([_][]const u8{ "CreationDate", "ModDate" }) |name| try body.print("/{s}(D:{d:0>4}{d:0>2}{d:0>2}{d:0>2}{d:0>2}{d:0>2}Z)", .{ name, d.year, d.month, d.day, d.seconds.getHoursIntoDay(), d.seconds.getMinutesIntoHour(), d.seconds.getSecondsIntoMinute() });
    try body.add(">>");
    const info = try doc.file.add(body.bytes.items);
    body.clear();
    try body.add("<?xpacket begin=\"\u{FEFF}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">" ++
        "<rdf:Description rdf:about=\"\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\" xmlns:pdf=\"http://ns.adobe.com/pdf/1.3/\">" ++
        "<dc:format>application/pdf</dc:format><pdf:Producer>" ++ maker ++ "</pdf:Producer><xmp:CreatorTool>" ++ maker ++ "</xmp:CreatorTool>");
    if (title) |its| {
        try body.add("<dc:title><rdf:Alt><rdf:li xml:lang=\"x-default\">");
        try xml(&body, its);
        try body.add("</rdf:li></rdf:Alt></dc:title>");
    }
    if (language) |its| if (its.len != 0) {
        try body.add("<dc:language><rdf:Bag><rdf:li>");
        try xml(&body, its);
        try body.add("</rdf:li></rdf:Bag></dc:language>");
    };
    if (date) |d| for ([_][]const u8{ "CreateDate", "ModifyDate" }) |name| try body.print("<xmp:{s}>{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z</xmp:{s}>", .{ name, d.year, d.month, d.day, d.seconds.getHoursIntoDay(), d.seconds.getMinutesIntoHour(), d.seconds.getSecondsIntoMinute(), name });
    try body.add("</rdf:Description></rdf:RDF></x:xmpmeta>\n<?xpacket end=\"w\"?>");
    const metadata = try doc.file.reserve();
    // (Not packed, so that a program that knows no PDF finds it: 14.3.2.)
    try doc.file.stream(metadata, "/Type/Metadata/Subtype/XML", body.bytes.items, .none);
    return .{ .info = info, .metadata = metadata };
}

fn xml(out: *Text, text: []const u8) Allocator.Error!void {
    for (text) |byte| switch (byte) {
        '&' => try out.add("&amp;"),
        '<' => try out.add("&lt;"),
        '>' => try out.add("&gt;"),
        // (XML has no such character.)
        0...8, 11, 12, 14...31 => try out.add(" "),
        else => try out.add(&.{byte}),
    };
}
