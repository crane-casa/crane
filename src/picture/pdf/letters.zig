//! Texts (ISO 32000-2, 9): which letters of which font stand where, and what they say. A reader copies what the letters say, not how they look, so a letter that shows two characters
//! once ("fi") and one another time is two letters of the document's font, with one outline: each has its own number there, and `ToUnicode` one text for it. No word is said twice for
//! that, and every reader has `ToUnicode`, while few have a text that stands beside the drawing (`ActualText`), which is only for what one number cannot say: several letters that are
//! one character together.

const std = @import("std");
const dropping = @import("dropping");
const invariant = @import("invariant");
const dl = @import("display_list");
const glyphs = @import("glyphs");
const sorting = @import("sorting");
const files = @import("file.zig");
const shapes = @import("shapes.zig");
const truetype = @import("truetype.zig");
const documents = @import("document.zig");
const Content = @import("content.zig").Content;
const Player = @import("player.zig").Player;
const Reach = @import("reach.zig").Reach;
const Allocator = std.mem.Allocator;
const Matrix = shapes.Matrix;
const Box = shapes.Box;
const Text = files.Text;
const Ref = files.Ref;
const Error = files.Error;

/// The fonts of a document, each with the letters that it uses.
pub const Fonts = struct {
    arena: std.heap.ArenaAllocator,
    /// By the file, the face, the axes and how much bolder it is.
    known: std.AutoArrayHashMapUnmanaged(Key, *Font) = .empty,

    const Key = struct { data: usize, len: usize, face: u32, axes: u64, embolden: u32 };

    pub fn init(allocator: Allocator) Fonts {
        return .{ .arena = .init(allocator) };
    }

    pub fn deinit(self: *Fonts) void {
        self.arena.deinit();
        self.* = undefined;
    }

    /// Null for a file that is no font: its letters are not drawn.
    fn of(self: *Fonts, list: *const dl.List, run: *const dl.GlyphRun) Error!?*Font {
        const arena = self.arena.allocator();
        const source = &list.fonts[run.font];
        const axes = dl.some(list.tables.axes, source.axes);
        const embolden = if (run.outline > 0) 0 else run.embolden;
        const entry = try self.known.getOrPut(arena, .{
            .data = @intFromPtr(source.data.ptr),
            .len = source.data.len,
            .face = source.face,
            .axes = std.hash.Wyhash.hash(axes.len, std.mem.sliceAsBytes(axes)),
            .embolden = @bitCast(embolden),
        });
        if (!entry.found_existing) {
            errdefer _ = self.known.pop();
            const font = try arena.create(Font);
            font.* = .{ .arena = arena, .embolden = embolden, .source = glyphs.Font.open(arena, source.data, source.face, axes) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.BadFont => null,
            } };
            if (font.source) |*own| font.units = truetype.unitsFor(own.units_per_em);
            entry.value_ptr.* = font;
        }
        const font = entry.value_ptr.*;
        return if (font.source == null) null else font;
    }

    /// How far the letters of `run` go.
    pub fn reachOf(self: *Fonts, list: *const dl.List, run: *const dl.GlyphRun) Error!Reach {
        const font = try self.of(list, run) orelse return .nowhere;
        var out: Reach = .nowhere;
        for (dl.some(list.tables.glyph_ids, run.glyphs), dl.some(list.tables.glyph_places, run.glyphs)) |id, place| out.take(.around(try font.placeOf(run, id, place), 0));
        return out;
    }

    /// All that the document says of them, once every page is written.
    pub fn write(self: *Fonts, doc: *documents.Document) Error!void {
        for (self.known.values()) |font| if (font.ref != 0) try font.write(doc);
    }
};

const Font = struct {
    arena: Allocator,
    embolden: f32,
    source: ?glyphs.Font,
    units: u16 = 0,
    /// 0: no page has a letter of it yet.
    ref: Ref = 0,
    /// How far the outline of each letter goes, in the document's units.
    // tombstones: it only grows, as long as one document is written.
    extents: std.AutoHashMapUnmanaged(u16, ?dl.Rect) = .empty,
    /// For one outline at a time.
    room: glyphs.Outline = .{},
    /// What the document's numbers are: an outline and a text.
    letters: std.ArrayList(Letter) = .empty,
    numbers: std.HashMapUnmanaged(Letter, u16, Letter.Context, std.hash_map.default_max_load_percentage) = .empty,
    /// The number of a space that is only in the text (`spaceNumber`).
    space: ?u16 = null,
    /// The outlines, each once, and which one a letter of the source has.
    shapes: std.ArrayList(truetype.Letter) = .empty,
    // tombstones: it only grows, as long as one document is written.
    places: std.AutoHashMapUnmanaged(u16, u16) = .empty,

    const Letter = struct {
        shape: u16,
        /// UTF-8. Nothing: nobody finds it.
        says: []const u8,

        const Context = struct {
            pub fn hash(_: Context, self: Letter) u64 {
                return std.hash.Wyhash.hash(self.shape, self.says);
            }

            pub fn eql(_: Context, a: Letter, b: Letter) bool {
                return a.shape == b.shape and std.mem.eql(u8, a.says, b.says);
            }
        };
    };

    /// A page has letters of it.
    fn begin(self: *Font, doc: *documents.Document) Error!void {
        if (self.ref != 0) return;
        // The first one is for what is missing, and is wanted by nobody.
        try self.letters.append(self.arena, .{ .shape = try self.shapeOf(0), .says = "" });
        self.ref = try doc.file.reserve();
    }

    fn extentOf(self: *Font, id: u16) Allocator.Error!?dl.Rect {
        const glyph = if (id < self.source.?.glyph_count) id else 0;
        const entry = try self.extents.getOrPut(self.arena, glyph);
        if (!entry.found_existing) {
            errdefer _ = self.extents.remove(glyph);
            const outline = &self.room;
            dropping.all(&outline.verbs);
            dropping.all(&outline.points);
            try self.source.?.outline(self.arena, glyph, @floatFromInt(self.units), .{ .embolden = self.embolden }, outline);
            entry.value_ptr.* = if (outline.bounds()) |is| .of(is.least.x, is.least.y, is.most.x - is.least.x, is.most.y - is.least.y) else null;
        }
        return entry.value_ptr.*;
    }

    /// Where letter `id` of `run` is seen that stands at `place`. One that has no outline is where its room is: a coloured letter whose picture is drawn over it is found there.
    fn placeOf(self: *Font, run: *const dl.GlyphRun, id: u16, place: dl.Point) Allocator.Error!dl.Rect {
        const is = try self.extentOf(id) orelse {
            const source = &self.source.?;
            return .of(place.x, place.y - source.ascent * run.size, @max(0, source.advanceOf(id)) * run.size, (source.ascent + source.descent) * run.size);
        };
        const by = run.size / @as(f32, @floatFromInt(self.units));
        // A line around them has corners, and what leans goes as far to a side as it is high.
        const more = 2 * run.outline;
        const lean = @abs(run.slant) * @max(@abs(is.y), @abs(is.y + is.height)) * by + more;
        return .of(place.x + is.x * by - lean, place.y + is.y * by - more, is.width * by + 2 * lean, is.height * by + 2 * more);
    }

    fn shapeOf(self: *Font, id: u16) Allocator.Error!u16 {
        // (A letter that the font has not got is the one for those.)
        const glyph = if (id < self.source.?.glyph_count) id else 0;
        const entry = try self.places.getOrPut(self.arena, glyph);
        if (!entry.found_existing) {
            errdefer _ = self.places.remove(glyph);
            const scale: f32 = @floatFromInt(self.units);
            var letter: truetype.Letter = .{ .outline = .{}, .advance = self.source.?.advanceOf(glyph) * scale };
            try self.source.?.outline(self.arena, glyph, scale, .{ .embolden = self.embolden }, &letter.outline);
            // A mark that is drawn over the letter before it has no room of its own, whatever the font says (Thonburi's vowels of Thai are half an em wide). The next letter would go back over that much, and
            // a reader (poppler) takes that for the beginning of another line.
            if (letter.outline.bounds()) |is| {
                if (is.most.x <= 0.05 * scale) letter.advance = 0;
            }
            try self.shapes.append(self.arena, letter);
            entry.value_ptr.* = @intCast(self.shapes.items.len - 1);
        }
        return entry.value_ptr.*;
    }

    /// A letter without an outline, as wide as the font's space: a list has none for what nobody sees, and not every reader takes the distance between two letters for one.
    fn spaceNumber(self: *Font) Allocator.Error!u16 {
        if (self.space) |number| return number;
        if (self.letters.items.len == 0xFFFF) return 0;
        const units: f32 = @floatFromInt(self.units);
        const glyph = self.source.?.glyphOf(' ');
        try self.shapes.append(self.arena, .{ .outline = .{}, .advance = if (glyph != 0) self.source.?.advanceOf(glyph) * units else units / 4 });
        const number: u16 = @intCast(self.letters.items.len);
        try self.letters.append(self.arena, .{ .shape = @intCast(self.shapes.items.len - 1), .says = " " });
        self.space = number;
        return number;
    }

    fn numberOf(self: *Font, glyph: u16, says: []const u8) Allocator.Error!u16 {
        const wanted: Letter = .{ .shape = try self.shapeOf(glyph), .says = says };
        if (self.numbers.get(wanted)) |number| return number;
        // (No font has so many: what is over says what the first one with this outline does.)
        if (self.letters.items.len == 0xFFFF) return 0;
        const own: Letter = .{ .shape = wanted.shape, .says = try self.arena.dupe(u8, says) };
        const number: u16 = @intCast(self.letters.items.len);
        try self.letters.append(self.arena, own);
        try self.numbers.put(self.arena, own, number);
        return number;
    }

    /// In thousandths of an em, as the document says it.
    fn advanceOf(self: *const Font, number: u16) f64 {
        return @round(self.shapes.items[self.letters.items[number].shape].advance) * 1000 / @as(f64, @floatFromInt(self.units));
    }

    /// A name of its own: six letters that are the font's here, and the one that its file has.
    fn nameOf(self: *const Font, out: *Text, sum: u64) Allocator.Error!void {
        var rest = sum;
        for (0..6) |_| {
            try out.add(&.{'A' + @as(u8, @intCast(rest % 26))});
            rest /= 26;
        }
        try out.add("+");
        const start = out.bytes.items.len;
        const table = self.source.?.table("name") catch "";
        if (table.len >= 6) {
            const count = std.mem.readInt(u16, table[2..4], .big);
            const strings = std.mem.readInt(u16, table[4..6], .big);
            for (0..count) |i| {
                const at = 6 + 12 * i;
                if (at + 12 > table.len) break;
                const record = table[at..][0..12];
                // 6: "PostScript name".
                if (std.mem.readInt(u16, record[6..8], .big) != 6) continue;
                const from = @as(usize, strings) + std.mem.readInt(u16, record[10..12], .big);
                const len = std.mem.readInt(u16, record[8..10], .big);
                if (from + len > table.len) continue;
                // (UTF-16 or a table of Apple's: the letters of such a name are ASCII in both.)
                for (table[from..][0..len]) |byte| if (std.ascii.isAlphanumeric(byte) or byte == '-') try out.add(&.{byte});
                if (out.bytes.items.len > start) break;
            }
        }
        if (out.bytes.items.len == start) try out.add("Font");
        out.bytes.items.len = @min(out.bytes.items.len, start + 60);
    }

    fn write(self: *Font, doc: *documents.Document) Error!void {
        const allocator = doc.allocator;
        const source = &self.source.?;
        const made = try truetype.make(allocator, self.shapes.items, self.units, source.ascent, source.descent);
        defer allocator.free(made.bytes);
        var body: Text = .init(allocator);
        defer body.deinit();
        var name: Text = .init(allocator);
        defer name.deinit();
        try self.nameOf(&name, std.hash.Wyhash.hash(self.letters.items.len, made.bytes));

        const file = try doc.file.reserve();
        try body.print("/Length1 {d}", .{made.bytes.len});
        try doc.file.stream(file, body.bytes.items, made.bytes, .text);

        const per = 1000 / @as(f64, @floatFromInt(self.units));
        body.clear();
        try body.print("<</Type/FontDescriptor/FontName/{s}/Flags 4/ItalicAngle 0/StemV 80/FontBBox[", .{name.bytes.items});
        for (made.box) |n| try body.place(@as(f64, @floatFromInt(n)) * per);
        try body.add("]/Ascent ");
        try body.place(source.ascent * 1000);
        try body.add("/Descent ");
        try body.place(-@as(f64, source.descent) * 1000);
        try body.add("/CapHeight ");
        try body.place(source.ascent * 1000);
        try body.print("/FontFile2 {d} 0 R>>", .{file});
        const descriptor = try doc.file.add(body.bytes.items);

        // Which outline each number has: the same, where no outline says two things.
        const is_same = for (self.letters.items, 0..) |letter, i| {
            if (letter.shape != i) break false;
        } else true;
        var map: ?Ref = null;
        if (!is_same) {
            const bytes = try allocator.alloc(u8, 2 * self.letters.items.len);
            defer allocator.free(bytes);
            for (self.letters.items, 0..) |letter, i| std.mem.writeInt(u16, bytes[2 * i ..][0..2], letter.shape, .big);
            map = try doc.file.reserve();
            try doc.file.stream(map.?, "", bytes, .text);
        }
        body.clear();
        try body.print("<</Type/Font/Subtype/CIDFontType2/BaseFont/{s}/CIDSystemInfo<</Registry(Adobe)/Ordering(Identity)/Supplement 0>>/FontDescriptor {d} 0 R/CIDToGIDMap", .{ name.bytes.items, descriptor });
        if (map) |ref| try body.print(" {d} 0 R", .{ref}) else try body.add("/Identity");
        try body.add("/DW 0/W[0[");
        for (0..self.letters.items.len) |i| try body.place(self.advanceOf(@intCast(i)));
        try body.add("]]>>");
        const letters = try doc.file.add(body.bytes.items);

        const texts = try doc.file.reserve();
        body.clear();
        try self.writeTexts(&body);
        try doc.file.stream(texts, "", body.bytes.items, .text);
        body.clear();
        try body.print("<</Type/Font/Subtype/Type0/BaseFont/{s}/Encoding/Identity-H/DescendantFonts[{d} 0 R]/ToUnicode {d} 0 R>>", .{ name.bytes.items, letters, texts });
        try doc.file.object(self.ref, body.bytes.items);
    }

    /// The text of each number (9.10.3).
    fn writeTexts(self: *const Font, out: *Text) Allocator.Error!void {
        try out.add("/CIDInit/ProcSet findresource begin\n12 dict begin\nbegincmap\n/CIDSystemInfo<</Registry(Adobe)/Ordering(UCS)/Supplement 0>>def\n" ++
            "/CMapName/Adobe-Identity-UCS def\n/CMapType 2 def\n1 begincodespacerange\n<0000><FFFF>\nendcodespacerange\n");
        var i: usize = 0;
        while (true) {
            // (A hundred at a time: a reader may have room for no more.)
            const start = out.bytes.items.len;
            var count: usize = 0;
            while (i < self.letters.items.len and count < 100) : (i += 1) {
                const text = self.letters.items[i].says;
                if (text.len == 0) continue;
                try out.print("<{X:0>4}><", .{i});
                try out.utf16(text);
                try out.add(">\n");
                count += 1;
            }
            if (count == 0) break;
            var head: [32]u8 = undefined;
            try out.bytes.insertSlice(out.allocator, start, std.fmt.bufPrint(&head, "{d} beginbfchar\n", .{count}) catch |err| invariant.unexpected(err, @src()));
            try out.add("endbfchar\n");
        }
        try out.add("endcmap\nCMapName currentdict/CMap defineresource pop\nend\nend\n");
    }
};

/// Which bytes of a run's text a letter shows: from its own first one to that of the next letter in the text's order.
const Said = struct {
    /// Where letters begin, in order, each once, and the end of the text.
    starts: []const u32,

    fn of(allocator: Allocator, own: []const u32, len: u32) Allocator.Error!Said {
        const all = try allocator.alloc(u32, own.len + 1);
        @memcpy(all[0..own.len], own);
        all[own.len] = len;
        sorting.unstable(u32, all, {}, std.sort.asc(u32));
        var kept: usize = 0;
        for (all) |start| if (kept == 0 or all[kept - 1] != start) {
            all[kept] = start;
            kept += 1;
        };
        return .{ .starts = all[0..kept] };
    }

    fn at(self: Said, text: []const u8, start: u32) []const u8 {
        const i = std.sort.upperBound(u32, self.starts, start, struct {
            fn order(wanted: u32, own: u32) std.math.Order {
                return std.math.order(wanted, own);
            }
        }.order);
        return if (i == self.starts.len) "" else text[start..self.starts[i]];
    }
};

/// Whether `run` is a text that is read from right to left.
pub fn runGoesLeft(list: *const dl.List, run: *const dl.GlyphRun) bool {
    return goesLeft(dl.some(list.tables.glyph_places, run.glyphs), dl.some(list.tables.glyph_text, run.glyphs));
}

/// Whether the letters of a run stand from right to left, in the order of their text.
fn goesLeft(places: []const dl.Point, starts: []const u32) bool {
    var balance: i64 = 0;
    for (places[1..], places[0 .. places.len - 1], starts[1..], starts[0 .. starts.len - 1]) |place, before, start, was| {
        if (place.x == before.x or start == was) continue;
        balance += if ((place.x < before.x) != (start < was)) -1 else 1;
    }
    return balance < 0;
}

fn reversed(arena: Allocator, table: anytype) Allocator.Error![]const std.meta.Elem(@TypeOf(table)) {
    const out = try arena.dupe(std.meta.Elem(@TypeOf(table)), table);
    std.mem.reverse(std.meta.Elem(@TypeOf(table)), out);
    return out;
}

/// Draws the letters of `run`; or has them there for who looks for them, and shows none (`Player.is_unseen`).
pub fn draw(self: *Player, run: *const dl.GlyphRun) Error!void {
    if (run.size <= 0 or run.glyphs.len == 0) return;
    if (self.now.matrix.inverse() == null) return;
    const doc = self.doc;
    const list = self.list;
    const is_shown = !self.is_unseen and run.paint.color.alpha > 0;
    // (What nobody sees and nobody reads.)
    if (!is_shown and run.text.len == 0) return;
    const font = try doc.fonts.of(list, run) orelse return;
    try font.begin(doc);
    var arena_state: std.heap.ArenaAllocator = .init(doc.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var ids = dl.some(list.tables.glyph_ids, run.glyphs);
    var places = dl.some(list.tables.glyph_places, run.glyphs);
    var starts = dl.some(list.tables.glyph_text, run.glyphs);
    const text = list.textOf(run.text);
    const goes_left = goesLeft(places, starts);
    if (goes_left and places[0].x > places[places.len - 1].x) {
        ids = try reversed(arena, ids);
        places = try reversed(arena, places);
        starts = try reversed(arena, starts);
    }
    const said: Said = try .of(arena, starts, @intCast(text.len));

    const m = self.now.matrix;
    // Where all of the letters are, for what is not drawn letter by letter.
    var is: Box = .{ .left = std.math.inf(f64), .top = std.math.inf(f64), .right = -std.math.inf(f64), .bottom = -std.math.inf(f64) };
    var out: Text = .init(arena);
    var line: Line = .{ .out = &out, .font = font, .run = run, .matrix = m, .grid = doc.grid() };
    // A text that is read from right to left is written from left to right, as most readers take it to be (PDFium, pypdf), and says so (14.8.2.5.3, "reverse-order show strings").
    if (goes_left) try out.add("/ReversedChars BMC\n");
    const first_said = said.starts[0];
    // (What is before the first letter in the text is to the right of it where that goes to the left, and the run's last one there.)
    if (!goes_left) try line.spacesBefore(spacesIn(text[0..first_said]), places[0]);
    var i: usize = 0;
    while (i < ids.len) {
        const start = starts[i];
        // Letters that are one character together.
        var end = i + 1;
        while (end < ids.len and starts[end] == start) end += 1;
        const all = said.at(text, start);
        const only = spacesIn(all);
        // (A font may have a letter for a space, which is its own.)
        const own = if (only == all.len) all else all[0 .. all.len - only];
        const behind = all.len - own.len;
        if (goes_left) try line.spacesBefore(behind, places[i]);
        const is_one = end == i + 1 or own.len == 0;
        if (!is_one) try line.begin(own);
        for (ids[i..end], places[i..end]) |id, place| {
            const number = try font.numberOf(id, if (is_one) own else "");
            try line.put(number, place);
            is.takeBox(.around(m, try font.placeOf(run, id, place)));
        }
        if (!is_one) try line.end();
        if (!goes_left) try line.spaces(behind);
        i = end;
    }
    if (goes_left) try line.spaces(spacesIn(text[0..first_said]));
    try line.close();
    if (goes_left) try out.add("EMC\n");

    // (Letters that nobody can see where they are, cut off or scrolled away, nobody finds there either.)
    if (!is.larger(1 / doc.grid().per).meets(self.now.clip)) return;
    const content = self.content;
    if (!is_shown) {
        // 3: neither filled nor drawn around.
        try content.text.add("BT\n3 Tr\n");
        try writeRun(content, font.ref, run, out.bytes.items);
        try content.text.add("0 Tr\nET\n");
        return;
    }
    if (run.outline > 0) {
        // How wide is said in the numbers of the paper: `Tm` does nothing to it (9.3.6).
        var drawing: Text = .init(arena);
        try drawing.place(run.outline * @sqrt(@abs(m.determinant())));
        try drawing.add("w 4 M BT\n1 Tr\n");
        try fontOf(&drawing, font.ref, run);
        try drawing.add(out.bytes.items);
        try drawing.add("ET\n");
        return self.strokeWith(drawing.bytes.items, font.ref, is, &run.paint);
    }
    if (run.paint.kind == .color) {
        try doc.setState(content, run.paint.color.alpha, .Normal, null);
        try content.fillColor(self.rgbOf(run.paint.color));
        try content.text.add("BT\n");
        try writeRun(content, font.ref, run, out.bytes.items);
        return content.text.add("ET\n");
    }
    // 7: what comes is seen in the letters.
    try content.save();
    try content.text.add("BT\n7 Tr\n");
    try writeRun(content, font.ref, run, out.bytes.items);
    try content.text.add("ET\n");
    try self.paintAll(is.larger(1 / doc.grid().per).with(self.now.clip), &run.paint, null);
    try content.restore();
}

/// The font and its size.
fn fontOf(out: *Text, ref: Ref, run: *const dl.GlyphRun) Allocator.Error!void {
    try out.print("/{c}{d} ", .{ @backingInt(Content.Kind.font), ref });
    try out.factor(run.size);
    try out.add("Tf\n");
}

fn writeRun(content: *Content, ref: Ref, run: *const dl.GlyphRun, letters: []const u8) Allocator.Error!void {
    try content.use(.font, ref);
    try fontOf(&content.text, ref, run);
    try content.text.add(letters);
}

/// How many spaces `text` ends with, behind what else is in it.
fn spacesIn(text: []const u8) usize {
    var count: usize = 0;
    while (count < text.len and text[text.len - 1 - count] == ' ') count += 1;
    return count;
}

/// Letters in the order of a run, as lines of those that stand beside one another.
const Line = struct {
    out: *Text,
    font: *Font,
    run: *const dl.GlyphRun,
    matrix: Matrix,
    grid: shapes.Grid,
    /// Where the next letter stands if nothing is said, in px, and on which baseline.
    x: f64 = 0,
    y: f64 = std.math.nan(f64),
    /// What is open: a list of texts, and in it a text.
    has_list: bool = false,
    has_text: bool = false,

    fn put(self: *Line, number: u16, place: dl.Point) Allocator.Error!void {
        const out = self.out;
        const size: f64 = self.run.size;
        if (place.y != self.y or !self.has_list) {
            try self.close();
            // The letters' own y goes up, and what leans goes right with it.
            const to = self.matrix.multiply(.{ .c = self.run.slant, .d = -1, .e = place.x, .f = place.y });
            var own = to;
            // Lines that are level have their baseline on a whole pixel, as the raster has them.
            if (to.b == 0) own.f = self.grid.near(to.f);
            try own.write(out);
            try out.add("Tm\n[");
            self.has_list = true;
            self.y = place.y;
            self.x = place.x;
        }
        // In thousandths of the size, to the left.
        const by = @round((self.x - place.x) / size * 1000);
        if (by != 0) {
            try self.closeText();
            // (The numbers of a list are no larger than others.)
            try out.print("{d}", .{@as(i64, @intFromFloat(std.math.clamp(by, -1e9, 1e9)))});
            self.x -= by * size / 1000;
        }
        if (!self.has_text) try out.add("<");
        self.has_text = true;
        try out.print("{X:0>4}", .{number});
        self.x += self.font.advanceOf(number) * size / 1000;
    }

    /// So many behind the letter that was put last.
    fn spaces(self: *Line, count: usize) Allocator.Error!void {
        if (count == 0 or std.math.isNan(self.y)) return;
        const number = try self.font.spaceNumber();
        for (0..count) |_| try self.put(number, .{ .x = @floatCast(self.x), .y = @floatCast(self.y) });
    }

    /// So many before the letter that stands at `place`.
    fn spacesBefore(self: *Line, count: usize, place: dl.Point) Allocator.Error!void {
        if (count == 0) return;
        const number = try self.font.spaceNumber();
        const wide = self.font.advanceOf(number) * self.run.size / 1000;
        for (0..count) |n| try self.put(number, .{ .x = @floatCast(place.x - wide * @as(f64, @floatFromInt(count - n))), .y = place.y });
    }

    /// What comes until `end` is `says`, as one.
    fn begin(self: *Line, says: []const u8) Allocator.Error!void {
        try self.close();
        try self.out.add("/Span<</ActualText");
        try self.out.textString(says);
        try self.out.add(">>BDC\n");
    }

    fn end(self: *Line) Allocator.Error!void {
        try self.close();
        try self.out.add("EMC\n");
    }

    fn closeText(self: *Line) Allocator.Error!void {
        if (self.has_text) try self.out.add(">");
        self.has_text = false;
    }

    fn close(self: *Line) Allocator.Error!void {
        try self.closeText();
        if (self.has_list) try self.out.add("]TJ\n");
        self.has_list = false;
    }
};
