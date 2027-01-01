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
    /// Objects that are the same each time that they are wanted, by the sum of what they say.
    known: std.AutoHashMapUnmanaged(u128, Ref) = .empty,
    /// How far the commands go of each list that is in the document.
    reaches: std.AutoHashMapUnmanaged(*const dl.List, Reaches) = .empty,
    lists: std.heap.ArenaAllocator,
    /// For one object at a time.
    body: Text,
    /// The page that is being written, in CSS pixels.
    paper: shapes.Box = .nothing,
    /// Of `Options.pixels`.
    pixels_left: f64,
    /// Where the first page begins, as a link says it.
    top: []const u8 = "",

    const StateKey = struct { alpha: u16, blend: Blend, mask: Ref, by: Mask.By };

    fn init(allocator: Allocator, out: *std.Io.Writer, options: *const root.Options) Error!Document {
        return .{
            .allocator = allocator,
            .options = options,
            .pixels_left = options.pixels,
            .file = try .init(allocator, out, options.most_bytes),
            .fonts = .init(allocator),
            .pictures = .init(allocator),
            .lists = .init(allocator),
            .body = .init(allocator),
        };
    }

    fn deinit(self: *Document) void {
        self.file.deinit();
        self.fonts.deinit();
        self.pictures.deinit();
        self.states.deinit(self.allocator);
        self.known.deinit(self.allocator);
        self.lists.deinit();
        self.body.deinit();
        self.* = undefined;
    }

    pub fn grid(self: *const Document) shapes.Grid {
        return .{ .per = if (self.options.grid > 0) self.options.grid else 1 };
    }

    /// Of `list`, which stays where it is as long as the document is written.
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
        if (content.now.state == state) return;
        try content.text.print("1 0 0 1 {d} {d} cm\n", .{ own.x, own.y });
        try content.setState(state);
        try content.text.print("1 0 0 1 {d} {d} cm\n", .{ 0 - own.x, 0 - own.y });
    }

    /// The object that says `body`: one, however often it is wanted.
    pub fn shared(self: *Document, body: []const u8) Error!Ref {
        const key = @as(u128, std.hash.Wyhash.hash(0, body)) << 64 | std.hash.Wyhash.hash(1, body);
        try self.known.ensureUnusedCapacity(self.allocator, 1);
        if (self.known.get(key)) |ref| return ref;
        const ref = try self.file.add(body);
        self.known.putAssumeCapacity(key, ref);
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
        const ref = try self.file.reserve();
        try self.file.stream(ref, self.body.bytes.items, text.bytes.items, .text);
        return ref;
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
    var doc: Document = try .init(allocator, out, &options);
    defer doc.deinit();
    const refs = try allocator.alloc(Ref, pages.len);
    defer allocator.free(refs);
    for (refs) |*ref| ref.* = try doc.file.reserve();
    const catalog = try doc.file.reserve();
    const tree = try doc.file.reserve();

    var places: std.ArrayList(Place) = .empty;
    defer places.deinit(allocator);
    for (pages, 0..) |*page, i| for (page.parts) |*part| try placesOf(allocator, part, i, &places);
    sorting.stable(Place, places.items, {}, Place.before);
    // (The first one of a name is meant.)
    var kept: usize = 0;
    for (places.items) |place| if (kept == 0 or !std.mem.eql(u8, places.items[kept - 1].name, place.name)) {
        places.items[kept] = place;
        kept += 1;
    };
    dropping.from(&places, kept);

    var top: Text = .init(allocator);
    defer top.deinit();
    if (pages.len != 0) try destination(&top, pages, refs, 0, 0, 0);
    doc.top = top.bytes.items;

    for (pages, refs) |*page, ref| try writePage(&doc, page, ref, tree, places.items);
    try doc.fonts.write(&doc);

    var body: Text = .init(allocator);
    defer body.deinit();
    try body.add("<</Type/Pages/Count ");
    try body.print("{d}/Kids[", .{pages.len});
    for (refs) |ref| try body.print("{d} 0 R ", .{ref});
    try body.add("]>>");
    try doc.file.object(tree, body.bytes.items);
    const headings = try writeHeadings(&doc, pages, refs, options.headings);
    const names = try writePlaces(&doc, pages, refs, places.items);
    // (An empty one is none: a page without a title. Poppler 26.04 ends at an empty one.)
    const title = if (options.title orelse said(pages, .title)) |its| if (its.len != 0) its else null else null;
    const language = options.language orelse said(pages, .language);
    const about = try writeAbout(&doc, title, language, options.created);
    body.clear();
    try body.print("<</Type/Catalog/Pages {d} 0 R/Metadata {d} 0 R", .{ tree, about.metadata });
    if (names) |ref| try body.print("/Names<</Dests {d} 0 R>>", .{ref});
    if (headings) |ref| try body.print("/Outlines {d} 0 R/PageMode/UseOutlines", .{ref});
    if (language) |its| if (its.len != 0) {
        try body.add("/Lang");
        try body.textString(its);
    };
    // (Who has a title shows that, and not the file's name.)
    if (title != null) try body.add("/ViewerPreferences<</DisplayDocTitle true>>");
    try body.add(">>");
    try doc.file.object(catalog, body.bytes.items);
    try doc.file.finish(catalog, about.info);
}

fn said(pages: []const root.Page, comptime what: enum { title, language }) ?[]const u8 {
    for (pages) |page| for (page.parts) |part| {
        const its = part.list.textOf(@field(part.list, @tagName(what)));
        if (its.len != 0) return its;
    };
    return null;
}

fn writePage(doc: *Document, page: *const root.Page, ref: Ref, tree: Ref, places: []const Place) Error!void {
    const allocator = doc.allocator;
    const width = std.math.clamp(@as(f64, page.width), 1, root.Page.max_size);
    const height = std.math.clamp(@as(f64, page.height), 1, root.Page.max_size);
    const paper: shapes.Box = .{ .left = 0, .top = 0, .right = width, .bottom = height };
    doc.paper = paper;
    // PDF's y goes up from the lower edge.
    const base: shapes.Matrix = .{ .a = points_per_pixel, .d = -points_per_pixel, .f = height * points_per_pixel };
    var content: Content = .init(allocator);
    defer content.deinit();
    content.outer = base;
    // Where what is on the paper already is taken as one, it has to be a form, whose numbers are the paper's.
    for (page.parts) |*part| if (Player.takesSoFar(part.list, part.list.main)) {
        content.outer = .identity;
    };
    var links: Text = .init(allocator);
    defer links.deinit();
    for (page.parts) |*part| {
        const area = part.area orelse dl.Rect.of(0, 0, part.list.size.x, part.list.size.y);
        const matrix: shapes.Matrix = .{ .a = part.scale, .d = part.scale, .e = part.x - @as(f64, area.x) * part.scale, .f = part.y - @as(f64, area.y) * part.scale };
        const seen: shapes.Box = .around(matrix, area);
        if (!seen.meets(paper)) continue;
        var player: Player = .init(doc, part.list, &content, matrix, paper.with(seen));
        defer player.deinit();
        player.links = &links;
        player.places = places;
        // (The paper's own edge needs no clip.)
        const is_cut = !seen.has(paper);
        if (is_cut) {
            var edge: Text = .init(allocator);
            defer edge.deinit();
            try seen.write(&edge);
            try content.clip(edge.bytes.items, .nonzero);
        }
        if (!try sheets.asOne(&player, part.list.main)) try player.play(part.list.main);
        if (is_cut) try content.unclip();
    }
    var text: Text = .init(allocator);
    defer text.deinit();
    var body: Text = .init(allocator);
    defer body.deinit();
    try body.print("<</Type/Page/Parent {d} 0 R/MediaBox [0 0 ", .{tree});
    try body.place(width * points_per_pixel);
    try body.place(height * points_per_pixel);
    // (Programs look for this one as text, with the spaces that Chrome's files have: GitHub #2585.)
    _ = body.bytes.pop();
    try body.add("]");
    if (page.turn != 0) try body.print("/Rotate {d}", .{page.turn});
    // (Colours are mixed as the page's are.)
    try body.add("/Group<</S/Transparency/CS/DeviceRGB/I true>>");
    if (links.bytes.items.len != 0) try body.print("/Annots[{s}]", .{links.bytes.items});
    if (!content.isEmpty()) {
        try base.write(&text);
        try text.add("cm\n");
        if (std.meta.eql(content.outer, base)) {
            try text.add(content.text.bytes.items);
            try content.resources(&body);
        } else {
            // (As a group, which the page is itself: Apple's reader shows no masks in a form that is none.)
            const whole = try doc.form(&content, paper, .sheet);
            try text.print("/X{d} Do\n", .{whole});
            try body.print("/Resources<</XObject<</X{d} {d} 0 R>>>>", .{ whole, whole });
        }
        const stream = try doc.file.reserve();
        try doc.file.stream(stream, "", text.bytes.items, .text);
        try body.print("/Contents {d} 0 R", .{stream});
    } else try body.add("/Resources<<>>");
    try body.add(">>");
    try doc.file.object(ref, body.bytes.items);
}

pub fn hasPlace(places: []const Place, name: []const u8) bool {
    return std.sort.binarySearch(Place, places, name, struct {
        fn order(wanted: []const u8, place: Place) std.math.Order {
            return std.mem.order(u8, wanted, place.name);
        }
    }.order) != null;
}

fn placesOf(allocator: Allocator, part: *const root.Part, page: usize, out: *std.ArrayList(Place)) Allocator.Error!void {
    const list = part.list;
    const area = part.area orelse dl.Rect.of(0, 0, list.size.x, list.size.y);
    for (list.tables.places) |place| {
        // (What is beside the list is at its edge.)
        const x = std.math.clamp(place.at.x, 0, list.size.x);
        const y = std.math.clamp(place.at.y, 0, list.size.y);
        const is_last = area.y + area.height >= list.size.y;
        if (y < area.y or (y >= area.y + area.height and !is_last)) continue;
        try out.append(allocator, .{ .name = list.textOf(place.name), .page = page, .at = .{ .x = part.x + (x - area.x) * part.scale, .y = part.y + (y - area.y) * part.scale } });
    }
}

/// `[page /XYZ x y null]` (12.3.2.2): that corner of the window there, and as large as it was.
fn destination(out: *Text, pages: []const root.Page, refs: []const Ref, page: usize, x: f64, y: f64) Allocator.Error!void {
    try out.print("[{d} 0 R/XYZ ", .{refs[page]});
    try out.point(@max(0, x) * points_per_pixel, (pages[page].height - @max(0, y)) * points_per_pixel);
    try out.add("null]");
}

/// The places by their names, in the order of those (7.9.6).
fn writePlaces(doc: *Document, pages: []const root.Page, refs: []const Ref, places: []const Place) Error!?Ref {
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
            try destination(&body, pages, refs, place.page, place.at.x, place.at.y);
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
fn writeHeadings(doc: *Document, pages: []const root.Page, refs: []const Ref, headings: []const root.Heading) Error!?Ref {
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
            try destination(&body, pages, refs, @min(heading.page, pages.len - 1), 0, heading.y);
        }
        if (node.first) |first| try body.print("/First {d} 0 R/Last {d} 0 R/Count {d}", .{ nodes[first].ref, nodes[node.last.?].ref, node.count });
        try body.add(">>");
        try doc.file.object(node.ref, body.bytes.items);
    }
    return nodes[0].ref;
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
