//! Documents read back as far as a reader has to know a PDF to find its way: every object where the table says it is, every stream unpacked, every name of a stream in its resources, and
//! what is opened closed again. Whether other people's readers show them as the plain drawer does is asked by `picture_judge pdf` and them (src/picture/AGENTS.md).

const std = @import("std");
const dl = @import("display_list");
const raster = @import("raster");
const root = @import("root.zig");
const truetype = @import("truetype.zig");
const glyphs = @import("glyphs");
const flate = std.compress.flate;
const testing = std.testing;
const Allocator = std.mem.Allocator;

/// `raster.draw` as the writer asks for it.
pub fn draw(allocator: Allocator, list: *const dl.List, of: root.Drawing) Allocator.Error![]u8 {
    return raster.draw(allocator, list, .{ .x = of.x, .y = of.y, .width = of.width, .height = of.height, .scale = of.scale, .background = null });
}

/// A document that was read.
const Read = struct {
    arena: std.heap.ArenaAllocator,
    objects: []const Object,

    const Object = struct {
        /// Without its stream.
        body: []const u8,
        /// Unpacked, where it is packed with deflate.
        stream: ?[]const u8 = null,

        fn has(self: *const Object, what: []const u8) bool {
            return std.mem.find(u8, self.body, what) != null;
        }
    };

    fn deinit(self: *Read) void {
        self.arena.deinit();
    }

    fn of(allocator: Allocator, bytes: []const u8) !Read {
        var self: Read = .{ .arena = .init(allocator), .objects = &.{} };
        errdefer self.arena.deinit();
        const arena = self.arena.allocator();
        try testing.expect(std.mem.startsWith(u8, bytes, "%PDF-1.7\n"));
        try testing.expect(std.mem.endsWith(u8, bytes, "\n%%EOF\n"));
        const last = std.mem.findLast(u8, bytes, "startxref\n").? + "startxref\n".len;
        const table = try std.fmt.parseInt(usize, bytes[last..std.mem.findScalarPos(u8, bytes, last, '\n').?], 10);
        var lines = std.mem.splitScalar(u8, bytes[table..], '\n');
        try testing.expectEqualStrings("xref", lines.next().?);
        const range = lines.next().?;
        try testing.expect(std.mem.startsWith(u8, range, "0 "));
        const count = try std.fmt.parseInt(usize, range[2..], 10) - 1;
        const objects = try arena.alloc(Object, count);
        _ = lines.next();
        for (objects, 1..) |*object, number| {
            const line = lines.next().?;
            // Twenty bytes with the end of the line: any reader may count on that.
            try testing.expectEqual(19, line.len);
            var rest = bytes[try std.fmt.parseInt(usize, line[0..10], 10)..];
            const head = try std.fmt.allocPrint(arena, "{d} 0 obj\n", .{number});
            try testing.expect(std.mem.startsWith(u8, rest, head));
            rest = rest[head.len..];
            const end = std.mem.find(u8, rest, "\nendobj\n").?;
            const stream = std.mem.find(u8, rest, "\nstream\n");
            if (stream == null or stream.? > end) {
                object.* = .{ .body = rest[0..end] };
                continue;
            }
            const body = rest[0..stream.?];
            const length = try std.fmt.parseInt(usize, numberAfter(body, "/Length "), 10);
            const data = rest[stream.? + "\nstream\n".len ..][0..length];
            try testing.expect(std.mem.startsWith(u8, rest[stream.? + "\nstream\n".len + length ..], "\nendstream\nendobj\n"));
            object.* = .{ .body = body, .stream = if (std.mem.find(u8, body, "/FlateDecode") != null) try unpacked(arena, data) else data };
        }
        self.objects = objects;
        try self.check(bytes[table..]);
        return self;
    }

    fn numberAfter(body: []const u8, what: []const u8) []const u8 {
        const start = std.mem.find(u8, body, what).? + what.len;
        var end = start;
        while (end < body.len and std.ascii.isDigit(body[end])) end += 1;
        return body[start..end];
    }

    fn unpacked(arena: Allocator, data: []const u8) ![]const u8 {
        var in: std.Io.Reader = .fixed(data);
        const window = try arena.create([flate.max_window_len]u8);
        var inflate: flate.Decompress = .init(&in, .zlib, window);
        return inflate.reader.allocRemaining(arena, .unlimited);
    }

    fn check(self: *const Read, trailer: []const u8) !void {
        for (self.objects) |*object| {
            // Whatever an object names is there. (No text of the tests has " 0 R" in it.)
            var rest = object.body;
            while (std.mem.find(u8, rest, " 0 R")) |at| : (rest = rest[at + 4 ..]) {
                var start = at;
                while (start > 0 and std.ascii.isDigit(rest[start - 1])) start -= 1;
                const number = try std.fmt.parseInt(usize, rest[start..at], 10);
                try testing.expect(number >= 1 and number <= self.objects.len);
            }
            var depth: isize = 0;
            var i: usize = 0;
            while (i + 1 < object.body.len) : (i += 1) {
                const two = object.body[i..][0..2];
                if (std.mem.eql(u8, two, "<<")) depth += 1 else if (std.mem.eql(u8, two, ">>")) depth -= 1 else continue;
                i += 1;
            }
            try testing.expectEqual(0, depth);
        }
        const catalog = self.objects[try std.fmt.parseInt(usize, numberAfter(trailer, "/Root "), 10) - 1];
        try testing.expect(catalog.has("/Type/Catalog"));
        const pages = self.objects[try std.fmt.parseInt(usize, numberAfter(catalog.body, "/Pages "), 10) - 1];
        const count = try std.fmt.parseInt(usize, numberAfter(pages.body, "/Count "), 10);
        var found: usize = 0;
        for (self.objects) |*object| {
            if (object.has("/Type/Page/")) {
                found += 1;
                // (A page's own stream is another object, and its resources are here.)
                if (std.mem.find(u8, object.body, "/Contents ") != null) try balanced(object, self.objects[try std.fmt.parseInt(usize, numberAfter(object.body, "/Contents "), 10) - 1].stream.?);
            }
            if (object.has("/Subtype/Form") or object.has("/PatternType 1/")) try balanced(object, object.stream.?);
        }
        try testing.expectEqual(count, found);
    }

    /// What a stream opens it closes, and what it names its resources have.
    fn balanced(of_: *const Object, text: []const u8) !void {
        var depth: usize = 0;
        var marks: usize = 0;
        var in_text = false;
        var words = std.mem.tokenizeAny(u8, text, " \n[]");
        while (words.next()) |word| {
            if (std.mem.eql(u8, word, "q")) depth += 1;
            if (std.mem.eql(u8, word, "Q")) depth = try std.math.sub(usize, depth, 1);
            if (std.mem.eql(u8, word, "BT")) {
                try testing.expect(!in_text);
                in_text = true;
            }
            if (std.mem.eql(u8, word, "ET")) {
                try testing.expect(in_text);
                in_text = false;
            }
            if (std.mem.endsWith(u8, word, "BDC") or std.mem.eql(u8, word, "BMC")) marks += 1;
            if (std.mem.eql(u8, word, "EMC")) marks = try std.math.sub(usize, marks, 1);
            // (`nan`, `inf`, an exponent: no number of a PDF.)
            if (std.ascii.isDigit(word[0]) or word[0] == '-') for (word) |c| try testing.expect(std.ascii.isDigit(c) or c == '.' or c == '-');
            if (word[0] == '/' and word.len > 2 and std.mem.findScalar(u8, "GXFPS", word[1]) != null and std.ascii.isDigit(word[2])) {
                var name: [32]u8 = undefined;
                try testing.expect(of_.has(try std.fmt.bufPrint(&name, "{s} {s} 0 R", .{ word, word[2..] })));
            }
        }
        try testing.expectEqual(0, depth);
        try testing.expectEqual(0, marks);
        try testing.expect(!in_text);
    }

    fn countOf(self: *const Read, what: []const u8) usize {
        var sum: usize = 0;
        for (self.objects) |*object| sum += @intFromBool(object.has(what));
        return sum;
    }
};

fn written(allocator: Allocator, lists: []const dl.List, options: root.Options) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    root.writeLists(allocator, &out.writer, lists, options) catch |err| switch (err) {
        // (What it writes to is memory.)
        error.WriteFailed, error.OutOfMemory => return error.OutOfMemory,
        error.TooLarge, error.GivenUp => return error.TooLarge,
    };
    return out.toOwnedSlice();
}

test "the lists made by hand are a document of ten pages, the same each time" {
    const allocator = testing.allocator;
    var owned: [dl.samples.all.len]dl.Owned = undefined;
    var lists: [dl.samples.all.len]dl.List = undefined;
    var n: usize = 0;
    defer for (owned[0..n]) |*own| own.deinit();
    for (dl.samples.all, &owned, &lists) |sample, *own, *list| {
        own.* = try sample.make(allocator);
        n += 1;
        list.* = own.list;
    }
    const bytes = try written(allocator, &lists, .{ .draw = draw, .created = 1_800_000_000 });
    defer allocator.free(bytes);
    var read: Read = try .of(allocator, bytes);
    defer read.deinit();
    try testing.expectEqual(dl.samples.all.len, read.countOf("/Type/Page/"));
    // The two that bring their own title and language say it, and what a link names is there.
    try testing.expectEqual(1, read.countOf("/Lang(en)"));
    try testing.expectEqual(1, read.countOf("/Subtype/Link"));
    const again = try written(allocator, &lists, .{ .draw = draw, .created = 1_800_000_000 });
    defer allocator.free(again);
    try testing.expectEqualSlices(u8, bytes, again);
}

/// A run of `text` in font `font`, all of whose letters stand side by side.
fn run(b: *dl.Builder, font: u32, text: []const u8, x: f32, y: f32, starts: []const u32) !void {
    var letters: [32]dl.Builder.Glyph = undefined;
    for (starts, 0..) |start, i| letters[i] = .{ .id = @intCast(1 + i % 3), .x = x + 20 * @as(f32, @floatFromInt(i)), .y = y, .text = start };
    try b.add(.glyphs, .{ .font = font, .size = 20, .glyphs = try b.glyphsOf(letters[0..starts.len]), .text = try b.textOf(text), .paint = .of(.black) });
}

test "a text is there as it is read: one letter for two characters, two letters for one, and one letter that says two things" {
    const allocator = testing.allocator;
    var b: dl.Builder = .init(allocator);
    defer b.deinit();
    const font = try b.font(.{ .data = glyphs.sample }, &.{});
    // The first letter shows "fi" and the second "x"; then the first one shows "é" alone.
    try run(&b, font, "fix", 10, 30, &.{ 0, 2 });
    try run(&b, font, "\u{E9}", 10, 60, &.{0});
    // Two letters for one character.
    try run(&b, font, "\u{1F600}!", 10, 90, &.{ 0, 0, 4 });
    var owned = try b.finish(.{ .x = 200, .y = 100 });
    defer owned.deinit();
    const bytes = try written(allocator, &.{owned.list}, .{});
    defer allocator.free(bytes);
    var read: Read = try .of(allocator, bytes);
    defer read.deinit();
    var has_texts = false;
    for (read.objects) |*object| {
        const stream = object.stream orelse continue;
        if (std.mem.find(u8, stream, "begincmap") == null) continue;
        has_texts = true;
        // Number 1 is the first letter as "fi", 2 the second as "x", 3 the first again as "é"; and the two that are one say nothing by themselves, but the last one does.
        for ([_][]const u8{ "<0001><00660069>", "<0002><0078>", "<0003><00E9>", "<0006><0021>" }) |line| try testing.expect(std.mem.find(u8, stream, line) != null);
        try testing.expect(std.mem.find(u8, stream, "4 beginbfchar") != null);
    }
    try testing.expect(has_texts);
    // One outline each: which numbers have which is said beside them.
    for (read.objects) |*object| if (object.has("/CIDToGIDMap")) {
        const map = read.objects[try std.fmt.parseInt(usize, Read.numberAfter(object.body, "/CIDToGIDMap "), 10) - 1].stream.?;
        try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 1, 0, 2, 0, 1, 0, 1, 0, 2, 0, 3 }, map);
    };
    for (read.objects) |*object| if (object.stream) |stream| if (std.mem.find(u8, stream, "BDC") != null) {
        try testing.expect(std.mem.find(u8, stream, "/Span<</ActualText<FEFFD83DDE00>>>BDC\n") != null);
    };
    // The font has four outlines: the first is for what is missing.
    for (read.objects) |*object| if (object.has("/Length1")) {
        var made: glyphs.Font = try .open(allocator, object.stream.?, 0, &.{});
        defer made.deinit(allocator);
        try testing.expectEqual(4, made.glyph_count);
    };
}

test "a text that goes to the left is written from its left end, and says so" {
    const allocator = testing.allocator;
    for ([_]bool{ false, true }) |is_visual| {
        var b: dl.Builder = .init(allocator);
        defer b.deinit();
        const font = try b.font(.{ .data = glyphs.sample }, &.{});
        // Alef and bet, the second to the left of the first: in the order of the text, or as they stand.
        var letters = [_]dl.Builder.Glyph{ .{ .id = 1, .x = 40, .y = 30, .text = 0 }, .{ .id = 2, .x = 20, .y = 30, .text = 2 } };
        if (is_visual) std.mem.reverse(dl.Builder.Glyph, &letters);
        try b.add(.glyphs, .{ .font = font, .size = 20, .paint = .of(.black), .glyphs = try b.glyphsOf(&letters), .text = try b.textOf("\u{5D0}\u{5D1}") });
        var owned = try b.finish(.{ .x = 100, .y = 100 });
        defer owned.deinit();
        const bytes = try written(allocator, &.{owned.list}, .{});
        defer allocator.free(bytes);
        var read: Read = try .of(allocator, bytes);
        defer read.deinit();
        const said = for (read.objects) |*object| {
            const stream = object.stream orelse continue;
            if (std.mem.find(u8, stream, "/ReversedChars BMC\n1 0 0 -1 20 30 Tm\n[<0001") != null) break true;
        } else false;
        try testing.expect(said);
        // The left one is bet.
        for (read.objects) |*object| if (object.stream) |stream| if (std.mem.find(u8, stream, "begincmap") != null) try testing.expect(std.mem.find(u8, stream, "<0001><05D1>") != null);
    }
}

/// The streams of a document's pages and forms, one after the other.
fn drawingsOf(allocator: Allocator, read: *const Read) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    for (read.objects) |*object| if (object.stream) |stream| if (std.mem.find(u8, stream, "TJ") != null or std.mem.find(u8, stream, "re\n") != null) try out.appendSlice(allocator, stream);
    return out.toOwnedSlice(allocator);
}

test "the texts of a line that is read from right to left are written from its left end, with what is under them before and what is over them behind" {
    const allocator = testing.allocator;
    var b: dl.Builder = .init(allocator);
    defer b.deinit();
    const font = try b.font(.{ .data = glyphs.sample }, &.{});
    // As the page has them: the first word at the right, struck through; a link with a line below it; a number; and the last word at the left. Then the next line.
    const alef = "\u{5D0}\u{5D1}";
    const Word = struct { x: f32, y: f32 = 30, text: []const u8 };
    const words = [_]Word{ .{ .x = 160, .text = alef }, .{ .x = 110, .text = alef }, .{ .x = 60, .text = "12" }, .{ .x = 10, .text = alef }, .{ .x = 160, .y = 60, .text = alef } };
    for (words, 0..) |word, i| {
        const goes_left = word.text.len == 4;
        if (i == 1) {
            try b.add(.link, .{ .rect = .of(110, 15, 40, 20), .target = try b.textOf("https://example.com/") });
            try b.add(.fill_rect, .{ .rect = .of(110, 33, 40, 1), .paint = .of(.black), .edges = .exact });
        }
        var letters = [_]dl.Builder.Glyph{ .{ .id = 1, .x = word.x + @as(f32, if (goes_left) 20 else 0), .y = word.y, .text = 0 }, .{ .id = 2, .x = word.x + @as(f32, if (goes_left) 0 else 20), .y = word.y, .text = if (goes_left) 2 else 1 } };
        try b.add(.glyphs, .{ .font = font, .size = 20, .paint = .of(.black), .glyphs = try b.glyphsOf(&letters), .text = try b.textOf(word.text) });
        if (i == 0) try b.add(.fill_rect, .{ .rect = .of(160, 24, 40, 1), .paint = .of(.black), .edges = .exact });
    }
    var owned = try b.finish(.{ .x = 220, .y = 100 });
    defer owned.deinit();
    const bytes = try written(allocator, &.{owned.list}, .{});
    defer allocator.free(bytes);
    var read: Read = try .of(allocator, bytes);
    defer read.deinit();
    const drawing = try drawingsOf(allocator, &read);
    defer allocator.free(drawing);
    var at: usize = 0;
    for ([_][]const u8{ "110 33 40 1 re", "1 0 0 -1 10 30 Tm", "1 0 0 -1 60 30 Tm", "1 0 0 -1 110 30 Tm", "1 0 0 -1 160 30 Tm", "160 24 40 1 re", "1 0 0 -1 160 60 Tm" }) |wanted| {
        at = std.mem.findPos(u8, drawing, at, wanted) orelse {
            std.debug.print("not there: {s}\n{s}\n", .{ wanted, drawing });
            return error.TestExpectedEqual;
        };
    }
}

test "a letter that its font has no outline for is found where it stands: a coloured one that is a picture" {
    const allocator = testing.allocator;
    var b: dl.Builder = .init(allocator);
    defer b.deinit();
    const data = try glyphs.builtin.data(allocator, .sans);
    defer allocator.free(data);
    var source: glyphs.Font = try .open(allocator, data, 0, &.{});
    defer source.deinit(allocator);
    // (The font's space stands for one: it has no outline either.)
    const at = [_]dl.Builder.Glyph{.{ .id = source.glyphOf(' '), .x = 10, .y = 30, .text = 0 }};
    try b.add(.glyphs, .{ .font = try b.font(.{ .data = data }, &.{}), .size = 20, .glyphs = try b.glyphsOf(&at), .text = try b.textOf("\u{1F600}"), .paint = .of(dl.Color.black.withAlpha(0)) });
    var owned = try b.finish(.{ .x = 100, .y = 100 });
    defer owned.deinit();
    const bytes = try written(allocator, &.{owned.list}, .{});
    defer allocator.free(bytes);
    var read: Read = try .of(allocator, bytes);
    defer read.deinit();
    const drawing = try drawingsOf(allocator, &read);
    defer allocator.free(drawing);
    try testing.expect(std.mem.find(u8, drawing, "BT\n3 Tr\n") != null);
    const is_said = for (read.objects) |*object| {
        if (std.mem.find(u8, object.stream orelse continue, "<0001><D83DDE00>") != null) break true;
    } else false;
    try testing.expect(is_said);
}

test "a mark that stands on the letter before it has no room of its own, whatever its font says: what comes next does not go back" {
    const allocator = testing.allocator;
    var source: glyphs.Font = try .open(allocator, glyphs.sample, 0, &.{});
    defer source.deinit(allocator);
    // A font with a letter and a mark, both half an em wide: all that is seen of the mark is before where it stands.
    var letters: [3]truetype.Letter = @splat(.{ .outline = .{}, .advance = 500 });
    defer for (&letters) |*letter| letter.outline.deinit(allocator);
    for (letters[1..]) |*letter| try source.outline(allocator, 1, 400, .{}, &letter.outline);
    for (letters[2].outline.points.items) |*p| p.x -= 1000;
    const made = try truetype.make(allocator, &letters, 1000, 0.8, 0.2);
    defer allocator.free(made.bytes);
    var b: dl.Builder = .init(allocator);
    defer b.deinit();
    // The letter, the mark on it, and the letter again, all where the page has them.
    const at = [_]dl.Builder.Glyph{ .{ .id = 1, .x = 10, .y = 30, .text = 0 }, .{ .id = 2, .x = 20, .y = 30, .text = 3 }, .{ .id = 1, .x = 20, .y = 30, .text = 6 } };
    try b.add(.glyphs, .{ .font = try b.font(.{ .data = made.bytes }, &.{}), .size = 20, .glyphs = try b.glyphsOf(&at), .text = try b.textOf("\u{E1B}\u{E47}\u{E1B}"), .paint = .of(.black) });
    var owned = try b.finish(.{ .x = 100, .y = 100 });
    defer owned.deinit();
    const bytes = try written(allocator, &.{owned.list}, .{});
    defer allocator.free(bytes);
    var read: Read = try .of(allocator, bytes);
    defer read.deinit();
    const drawing = try drawingsOf(allocator, &read);
    defer allocator.free(drawing);
    try testing.expect(std.mem.find(u8, drawing, "[<000100020001>]TJ") != null);
    for (read.objects) |*object| if (object.has("/CIDFontType2")) try testing.expect(object.has("/W[0[500 500 0 ]]"));
}

test "the spaces of a text are in it, which a list has no letters for" {
    const allocator = testing.allocator;
    // (The font of the test has no space: a quarter of an em stands for one, 5 of 20 px here.)
    const Case = struct { text: []const u8, starts: []const u32, lines: []const u8 };
    for ([_]Case{
        // Two letters 20 apart with a space between them, and one behind them.
        .{ .text = "a b ", .starts = &.{ 0, 2 }, .lines = "<00010002" },
        .{ .text = "  a", .starts = &.{2}, .lines = "<000100010002>" },
    }) |case| {
        var b: dl.Builder = .init(allocator);
        defer b.deinit();
        try run(&b, try b.font(.{ .data = glyphs.sample }, &.{}), case.text, 30, 30, case.starts);
        var owned = try b.finish(.{ .x = 200, .y = 100 });
        defer owned.deinit();
        const bytes = try written(allocator, &.{owned.list}, .{});
        defer allocator.free(bytes);
        var read: Read = try .of(allocator, bytes);
        defer read.deinit();
        var is_said = false;
        for (read.objects) |*object| if (object.stream) |stream| {
            if (std.mem.find(u8, stream, "begincmap") != null) is_said = std.mem.count(u8, stream, "><0020>") == 1;
            if (std.mem.find(u8, stream, "]TJ") != null) testing.expect(std.mem.find(u8, stream, case.lines) != null) catch |err| {
                std.debug.print("{s}\n", .{stream});
                return err;
            };
        };
        try testing.expect(is_said);
    }
}

test "a font that is damaged, or none, leaves a document without its letters" {
    const allocator = testing.allocator;
    for ([_][]const u8{ "no font", glyphs.sample[0 .. glyphs.sample.len / 2] }) |data| {
        var b: dl.Builder = .init(allocator);
        defer b.deinit();
        try run(&b, try b.font(.{ .data = data }, &.{}), "ab", 10, 30, &.{ 0, 1 });
        try b.add(.fill_rect, .{ .rect = .of(0, 0, 5, 5), .paint = .of(.black) });
        var owned = try b.finish(.{ .x = 100, .y = 100 });
        defer owned.deinit();
        const bytes = try written(allocator, &.{owned.list}, .{});
        defer allocator.free(bytes);
        var read: Read = try .of(allocator, bytes);
        defer read.deinit();
    }
}

test "pages cut from one list: what is on two of them is on both, and a link goes to the page that has its place" {
    const allocator = testing.allocator;
    var b: dl.Builder = .init(allocator);
    defer b.deinit();
    try b.add(.link, .{ .rect = .of(0, 0, 50, 10), .target = try b.textOf("#there") });
    // The top of the page has no name (HTML 7.4.6.4), and what leads nowhere is no link.
    for ([_][]const u8{ "#", "#Top", "#nowhere" }) |target| try b.add(.link, .{ .rect = .of(0, 120, 50, 10), .target = try b.textOf(target) });
    try b.add(.fill_rect, .{ .rect = .of(0, 90, 50, 20), .paint = .of(.black) });
    try b.place("there", .{ .x = 0, .y = 150 });
    var owned = try b.finish(.{ .x = 100, .y = 200 });
    defer owned.deinit();
    var parts: [2]root.Part = undefined;
    var pages: [2]root.Page = undefined;
    for (&parts, &pages, 0..) |*part, *page, i| {
        part.* = .{ .list = &owned.list, .area = .of(0, 100 * @as(f32, @floatFromInt(i)), 100, 100), .x = 20, .y = 20 };
        page.* = .{ .width = 140, .height = 140, .parts = part[0..1] };
    }
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    try root.write(allocator, &out.writer, &pages, .{ .headings = &.{ .{ .text = "One", .level = 1, .page = 0, .y = 0 }, .{ .text = "Two", .level = 2, .page = 1, .y = 5 } } });
    var read: Read = try .of(allocator, out.written());
    defer read.deinit();
    // The second page's place: 50 down in its part and 20 on the paper, 70 of 140; in points from below 52.5.
    var is_found = false;
    for (read.objects) |*object| if (object.has("/Names[(there)[")) {
        is_found = true;
        try testing.expect(object.has("/XYZ 15 52.5 null]"));
    };
    try testing.expect(is_found);
    try testing.expectEqual(1, read.countOf("/Type/Outlines"));
    // (105 points from below, where the first page's paper begins.)
    var tops: usize = 0;
    var links: usize = 0;
    for (read.objects) |*object| {
        tops += std.mem.count(u8, object.body, "/Dest[");
        tops += std.mem.count(u8, object.body, "/XYZ 0 105 null]");
        links += std.mem.count(u8, object.body, "/Subtype/Link");
    }
    // (Two headings have places of their own, the first of them the same one.)
    try testing.expectEqual(2 + 2 + 2 + 1, tops);
    try testing.expectEqual(3, links);
    var black: usize = 0;
    for (read.objects) |*object| if (object.stream) |stream| {
        if (std.mem.find(u8, stream, " re\nf\n") != null) black += 1;
    };
    try testing.expectEqual(2, black);
}

test "a page has what is on it of a long list, and no letters of the others" {
    const allocator = testing.allocator;
    var b: dl.Builder = .init(allocator);
    defer b.deinit();
    const font = try b.font(.{ .data = glyphs.sample }, &.{});
    // 300 rows of a rectangle and a letter, ten to a page, each letter another one to who reads it.
    for (0..300) |i| {
        const y: f32 = @floatFromInt(10 * i);
        try b.add(.fill_rect, .{ .rect = .of(@floatFromInt(i), y + 2, 5, 5), .paint = .of(.black) });
        var text: [8]u8 = undefined;
        try run(&b, font, try std.fmt.bufPrint(&text, "{d}", .{i}), 50, y + 8, &.{0});
    }
    var owned = try b.finish(.{ .x = 400, .y = 3000 });
    defer owned.deinit();
    for ([_]usize{ 0, 17, 29 }) |n| {
        const part: root.Part = .{ .list = &owned.list, .area = .of(0, 100 * @as(f32, @floatFromInt(n)), 400, 100) };
        var out: std.Io.Writer.Allocating = .init(allocator);
        defer out.deinit();
        try root.write(allocator, &out.writer, &.{.{ .width = 400, .height = 100, .parts = &.{part} }}, .{});
        var read: Read = try .of(allocator, out.written());
        defer read.deinit();
        var line: [32]u8 = undefined;
        for (read.objects) |*object| if (object.stream) |stream| {
            if (std.mem.find(u8, stream, " re\n") != null) {
                try testing.expectEqual(10, std.mem.count(u8, stream, " re\nf\n"));
                try testing.expect(std.mem.find(u8, stream, try std.fmt.bufPrint(&line, "{d} 2 5 5 re\n", .{10 * n})) != null);
                try testing.expect(std.mem.find(u8, stream, try std.fmt.bufPrint(&line, "{d} 92 5 5 re\n", .{10 * n + 9})) != null);
            }
            // (The letters go 14 up from their line, and some down.)
            if (std.mem.find(u8, stream, "beginbfchar")) |at| {
                const from = if (std.mem.findScalarLast(u8, stream[0..at], '\n')) |end| end + 1 else 0;
                try testing.expect(try std.fmt.parseInt(usize, stream[from .. at - 1], 10) <= 12);
            }
        };
    }
}

test "what is made a picture and stands on each page is in the document once" {
    const allocator = testing.allocator;
    var b: dl.Builder = .init(allocator);
    defer b.deinit();
    const blur = try b.filtersOf(&.{.{ .kind = .blur, .numbers = @as([2]f32, .{ 3, 3 }) ++ @as([18]f32, @splat(0)) }});
    for (0..4) |n| {
        const place: dl.Rect = .of(20, 100 * @as(f32, @floatFromInt(n)) + 40, 30, 10);
        try b.add(.layer, .{ .bounds = place, .filters = blur });
        // (The last is another one.)
        try b.add(.fill_rect, .{ .rect = place, .paint = .of(if (n == 3) .hex(0x336699) else .black) });
        try b.pop();
    }
    var owned = try b.finish(.{ .x = 100, .y = 400 });
    defer owned.deinit();
    var parts: [4]root.Part = undefined;
    var pages: [4]root.Page = undefined;
    for (&parts, &pages, 0..) |*part, *page, n| {
        part.* = .{ .list = &owned.list, .area = .of(0, 100 * @as(f32, @floatFromInt(n)), 100, 100) };
        page.* = .{ .width = 100, .height = 100, .parts = part[0..1] };
    }
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    try root.write(allocator, &out.writer, &pages, .{ .draw = draw });
    var read: Read = try .of(allocator, out.written());
    defer read.deinit();
    // Two pictures, each as its colours and as how much of them is seen.
    try testing.expectEqual(4, read.countOf("/Subtype/Image"));
}

/// A document that `make` draws sheet by sheet.
fn madeBy(allocator: Allocator, options: root.Options, make: *const fn (maker: *root.Maker, allocator: Allocator) anyerror!void) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    const maker: *root.Maker = try .begin(allocator, &out.writer, options);
    defer maker.end();
    try make(maker, allocator);
    return out.toOwnedSlice();
}

test "the sheets of a document come in any order, each from a list of its own that is let go of, and a link finds the place on one that came later" {
    const allocator = testing.allocator;
    const bytes = try madeBy(allocator, .{ .has_levels = true }, struct {
        fn make(maker: *root.Maker, its: Allocator) !void {
            for (0..3) |_| _ = try maker.addSheet(100, 100, 0);
            // (The list of each is where that of the one before was.)
            for ([_]u32{ 0, 2, 1 }) |n| {
                var b: dl.Builder = .init(its);
                defer b.deinit();
                var name: [1]u8 = .{'a' + @as(u8, @intCast(n))};
                try b.place(&name, .{ .x = 0, .y = 10 });
                if (n == 0) for ([_][]const u8{ "#c", "#nowhere", "#top" }) |target| try b.add(.link, .{ .rect = .of(0, 0, 50, 10), .target = try b.textOf(target) });
                try b.add(.fill_rect, .{ .rect = .of(@floatFromInt(n), 1, 5, 5), .paint = .of(.black) });
                if (n == 1) b.title = try b.textOf("Its name");
                var owned = try b.finish(.{ .x = 100, .y = 100 });
                defer owned.deinit();
                const parts = [_]root.Part{.{ .list = &owned.list }};
                try maker.draw(n, .page, &parts);
                if (n == 2) for ([_]root.Maker.Level{ .above, .below }) |level| try maker.draw(n, level, &parts);
                maker.forget();
            }
            try maker.finish(&.{.{ .text = "Three", .level = 1, .page = 2, .y = 5 }});
        }
    }.make);
    defer allocator.free(bytes);
    var read: Read = try .of(allocator, bytes);
    defer read.deinit();
    try testing.expectEqual(3, read.countOf("/Type/Page/"));
    try testing.expectEqual(1, read.countOf("/Title(Its name)"));
    // One that leads to a place, and the top of the document; the other leads nowhere.
    try testing.expectEqual(1, read.countOf("/Dest(c)"));
    var links: usize = 0;
    for (read.objects) |*object| links += std.mem.count(u8, object.body, "/Subtype/Link");
    try testing.expectEqual(2, links);
    var places: usize = 0;
    for (read.objects) |*object| places += std.mem.count(u8, object.body, "/XYZ 0 67.5 null]");
    try testing.expectEqual(3, places);
    // What is below the page comes first, and each begins as a page does.
    for (read.objects) |*object| if (object.has("/Contents[")) {
        try testing.expectEqual(3, std.mem.count(u8, object.body[std.mem.find(u8, object.body, "/Contents[").?..], " 0 R"));
    };
    try testing.expectEqual(1, read.countOf("/Contents["));
    for (read.objects) |*object| if (object.stream) |stream| if (std.mem.find(u8, stream, " re\nf\n") != null) {
        try testing.expect(std.mem.startsWith(u8, stream, "q\n.75 0 0 -.75 0 75 cm\n") or std.mem.startsWith(u8, stream, "q\n0.75 0 0 -0.75 0 75 cm\n"));
        try testing.expect(std.mem.endsWith(u8, stream, "Q\n"));
    };
}

/// `count` sheets, each with text of its own colour and then a header of forty boxes, which is another one on each if it is `different`.
fn withHeaders(allocator: Allocator, count: u32, different: bool, blurs: bool) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    const maker: *root.Maker = try .begin(allocator, &out.writer, .{ .draw = draw });
    defer maker.end();
    for (0..count) |_| _ = try maker.addSheet(400, 400, 0);
    for (0..count) |n| {
        var b: dl.Builder = .init(allocator);
        defer b.deinit();
        const y: f32 = @floatFromInt(400 * n);
        try b.add(.fill_rect, .{ .rect = .of(0, y + 200, 50, 50), .paint = .of(.hex(@intCast(0x100000 + 0x1000 * n))) });
        try b.add(.clip_rect, .{ .shape = .{ .rect = .of(0, y, 400, 400) } });
        try b.add(.transform, .{ .e = 0, .f = y });
        if (blurs) try b.add(.layer, .{ .bounds = .of(0, 0, 400, 20), .filters = try b.filtersOf(&.{.{ .kind = .blur, .numbers = @as([2]f32, .{ 3, 3 }) ++ @as([18]f32, @splat(0)) }}) });
        for (0..40) |i| try b.add(.fill_rect, .{ .rect = .of(@floatFromInt(9 * i), if (different) @floatFromInt(n) else 1, 5, 5), .paint = .of(.black) });
        if (blurs) try b.pop();
        try b.pop();
        try b.pop();
        var owned = try b.finish(.{ .x = 400, .y = @floatFromInt(400 * count) });
        defer owned.deinit();
        try maker.draw(@intCast(n), .page, &.{.{ .list = &owned.list, .area = .of(0, y, 400, 400) }});
        maker.forget();
    }
    try maker.finish(&.{});
    return out.toOwnedSlice();
}

test "a header that is the same on every sheet is drawn twice in the document, however many there are: once where it is first, and once for all others (GitHub #2487)" {
    const allocator = testing.allocator;
    var long: [2]usize = undefined;
    for ([_]u32{ 3, 30 }, &long) |count, *bytes| {
        const file = try withHeaders(allocator, count, false, false);
        defer allocator.free(file);
        bytes.* = file.len;
        var read: Read = try .of(allocator, file);
        defer read.deinit();
        var drawn: usize = 0;
        for (read.objects) |*object| if (object.stream) |stream| if (std.mem.count(u8, stream, " re\nf\n") >= 40) {
            drawn += 1;
        };
        try testing.expectEqual(2, drawn);
        try testing.expectEqual(1, read.countOf("/Subtype/Form"));
        // Each sheet but the first names it, and draws it in black, whatever colour came before.
        var named: usize = 0;
        for (read.objects) |*object| if (object.stream) |stream| if (std.mem.find(u8, stream, " Do\n")) |at| {
            named += 1;
            try testing.expect(std.mem.find(u8, stream[0..at], "q\n0 g\n") != null);
        };
        try testing.expectEqual(count - 1, named);
    }
    // Some hundred bytes for a sheet.
    try testing.expect(long[1] - long[0] < 27 * 700);
    const file = try withHeaders(allocator, 4, true, false);
    defer allocator.free(file);
    var read: Read = try .of(allocator, file);
    defer read.deinit();
    try testing.expectEqual(0, read.countOf("/Subtype/Form"));
}

test "a blurred header that is the same on every sheet is one picture (GitHub #2487)" {
    const allocator = testing.allocator;
    const file = try withHeaders(allocator, 5, false, true);
    defer allocator.free(file);
    var read: Read = try .of(allocator, file);
    defer read.deinit();
    // (Its colours and how much of them is seen.)
    try testing.expectEqual(2, read.countOf("/Subtype/Image"));
}

test "the pictures of a very long document have no more pixels together than it is given" {
    const allocator = testing.allocator;
    var b: dl.Builder = .init(allocator);
    defer b.deinit();
    const blur = try b.filtersOf(&.{.{ .kind = .blur, .numbers = @as([2]f32, .{ 3, 3 }) ++ @as([18]f32, @splat(0)) }});
    const sheets = 60;
    for (0..sheets) |n| {
        // (Each is another one.)
        const place: dl.Rect = .of(@floatFromInt(n % 10), 100 * @as(f32, @floatFromInt(n)), 90, 10 + @as(f32, @floatFromInt(n)));
        try b.add(.layer, .{ .bounds = place, .filters = blur });
        try b.add(.fill_rect, .{ .rect = place, .paint = .of(.black) });
        try b.pop();
    }
    var owned = try b.finish(.{ .x = 100, .y = 100 * sheets });
    defer owned.deinit();
    var parts: [sheets]root.Part = undefined;
    var pages: [sheets]root.Page = undefined;
    for (&parts, &pages, 0..) |*part, *page, n| {
        part.* = .{ .list = &owned.list, .area = .of(0, 100 * @as(f32, @floatFromInt(n)), 100, 100) };
        page.* = .{ .width = 100, .height = 100, .parts = part[0..1] };
    }
    for ([_]f64{ 1 << 30, 200_000 }) |given| {
        var out: std.Io.Writer.Allocating = .init(allocator);
        defer out.deinit();
        try root.write(allocator, &out.writer, &pages, .{ .draw = draw, .pixels = given });
        var read: Read = try .of(allocator, out.written());
        defer read.deinit();
        var pixels: f64 = 0;
        var largest: f64 = 0;
        for (read.objects) |*object| if (object.has("/Subtype/Image") and object.has("/SMask")) {
            const own = try numberIn(object.body, "/Width ") * try numberIn(object.body, "/Height ");
            pixels += own;
            largest = @max(largest, own);
        };
        // Each picture is there, and is as fine as the document has room for.
        try testing.expect(read.countOf("/Subtype/Image") >= 2 * sheets);
        // (A thousand is what the last of very many have each.)
        try testing.expect(pixels <= given + 1024 * 2 * sheets);
        try testing.expect(if (given > 1e6) largest > 15_000 else largest <= 200_000 / 32 + 200);
    }
}

test "a file has no more bytes than it may have, and none that has just as many is refused" {
    const allocator = testing.allocator;
    var b: dl.Builder = .init(allocator);
    defer b.deinit();
    for (0..100) |n| try b.add(.fill_rect, .{ .rect = .of(@floatFromInt(n * n % 97), @floatFromInt(n), 3, 1), .paint = .of(.black) });
    var owned = try b.finish(.{ .x = 100, .y = 100 });
    defer owned.deinit();
    const whole = try written(allocator, &.{owned.list}, .{});
    defer allocator.free(whole);
    const same = try written(allocator, &.{owned.list}, .{ .most_bytes = whole.len });
    defer allocator.free(same);
    try testing.expectEqualSlices(u8, whole, same);
    for ([_]usize{ 0, 100, whole.len / 2, whole.len - 1 }) |most| try testing.expectError(error.TooLarge, written(allocator, &.{owned.list}, .{ .most_bytes = most }));
}

fn numberIn(body: []const u8, what: []const u8) !f64 {
    const from = std.mem.find(u8, body, what).? + what.len;
    var end = from;
    while (end < body.len and std.ascii.isDigit(body[end])) end += 1;
    return std.fmt.parseFloat(f64, body[from..end]);
}

/// `draw` for pictures that have something on them: another one is work for nobody.
fn drawSeen(allocator: Allocator, list: *const dl.List, of: root.Drawing) Allocator.Error![]u8 {
    const out = try draw(allocator, list, of);
    if (!std.mem.allEqual(u8, out, 0)) return out;
    allocator.free(out);
    return error.OutOfMemory;
}

test "of a box that is broken over the sheets only the piece on a sheet is drawn there, whatever groups are around each" {
    const allocator = testing.allocator;
    var b: dl.Builder = .init(allocator);
    defer b.deinit();
    const everywhere: dl.Rect = .of(-1e6, -1e6, 2e6, 2e6);
    const blur = try b.filtersOf(&.{.{ .kind = .blur, .numbers = @as([2]f32, .{ 3, 3 }) ++ @as([18]f32, @splat(0)) }});
    const cast = try b.filtersOf(&.{ .{ .kind = .drop_shadow, .numbers = [8]f32{ 0, 20, 1, 0, 1, 0, 0, 1 } ++ @as([12]f32, @splat(0)) }, .{ .kind = .blur, .numbers = @as([2]f32, .{ 1, 1 }) ++ @as([18]f32, @splat(0)) } });
    const sheets = 6;
    for (0..sheets) |n| {
        const top: f32 = 100 * @as(f32, @floatFromInt(n));
        try b.add(.layer, .{ .bounds = everywhere, .filters = blur });
        try b.add(.clip_rect, .{ .shape = .{ .rect = .of(-1e6, top, 2e6, 80) } });
        try b.add(.fill_rect, .{ .rect = .of(10, 5, 30, 100 * sheets), .paint = .of(.black) });
        for (0..2) |_| try b.pop();
        // A shadow that falls from the fifth part of one sheet on the next one's top is on both.
        try b.add(.layer, .{ .bounds = everywhere, .filters = cast });
        try b.add(.transform, .translation(50, top));
        try b.add(.layer, .{ .bounds = everywhere, .opacity = 0.5 });
        try b.add(.fill_rect, .{ .rect = .of(0, 80, 10, 10), .paint = .of(.black) });
        for (0..3) |_| try b.pop();
    }
    var owned = try b.finish(.{ .x = 100, .y = 100 * sheets });
    defer owned.deinit();
    var parts: [sheets]root.Part = undefined;
    var pages: [sheets]root.Page = undefined;
    for (&parts, &pages, 0..) |*part, *page, n| {
        part.* = .{ .list = &owned.list, .area = .of(0, 100 * @as(f32, @floatFromInt(n)), 100, 100) };
        page.* = .{ .width = 100, .height = 100, .parts = part[0..1] };
    }
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    try root.write(allocator, &out.writer, &pages, .{ .draw = drawSeen });
    var read: Read = try .of(allocator, out.written());
    defer read.deinit();
    // Each picture as its colours and as how much of them is seen: the bar of all sheets, the box with its shadow, and that of the sheet before on all but the first.
    try testing.expect(read.countOf("/Subtype/Image") >= 2 * 3);
}

/// The document of `b`'s list on one page. OWNED.
fn onePage(b: *dl.Builder, width: f32, height: f32) ![]u8 {
    var owned = try b.finish(.{ .x = width, .y = height });
    defer owned.deinit();
    return written(testing.allocator, &.{owned.list}, .{ .draw = draw });
}

test "a turned clip and a turned box that go over far more than the sheet go no farther in the file than about the sheet: some readers put a line that begins a million pixels away beside its place (GitHub #2647)" {
    const allocator = testing.allocator;
    var b: dl.Builder = .init(allocator);
    defer b.deinit();
    try b.add(.transform, .{ .a = 0.995, .b = 0.0998, .c = -0.0998, .d = 0.995, .e = 40, .f = 20 });
    // Its upper side goes over the sheet; of the next one the sheet has nothing.
    try b.add(.clip_rect, .{ .shape = .{ .rect = .of(-1e6, 50, 2e6, 2e6) } });
    try b.add(.fill_rect, .{ .rect = .of(-5e5, 0, 1e6, 1e6), .paint = .of(.hex(0xff0000)) });
    try b.pop();
    try b.add(.clip_rect, .{ .shape = .{ .rect = .of(-1e6, 5000, 2e6, 2e6) } });
    try b.add(.fill_rect, .{ .rect = .of(-5e5, 0, 1e6, 1e6), .paint = .of(.hex(0x00ff00)) });
    for (0..2) |_| try b.pop();
    const file = try onePage(&b, 400, 300);
    defer allocator.free(file);
    var read: Read = try .of(allocator, file);
    defer read.deinit();
    // Of each of the two how far down its upper side is in the turned plane, by its highest corner there.
    var upper: [2]f64 = @splat(std.math.inf(f64));
    var shapes: usize = 0;
    for (read.objects) |*object| {
        const stream = object.stream orelse continue;
        errdefer std.debug.print("{s}\n", .{stream});
        try testing.expect(std.mem.find(u8, stream, "0 1 0 rg") == null);
        var each = std.mem.splitScalar(u8, stream, '\n');
        while (each.next()) |line| {
            const begins = std.mem.endsWith(u8, line, " m");
            if (!begins and !std.mem.endsWith(u8, line, " l")) continue;
            shapes += @intFromBool(begins);
            var numbers = std.mem.tokenizeScalar(u8, line[0 .. line.len - 2], ' ');
            const x = try std.fmt.parseFloat(f64, numbers.next().?);
            const y = try std.fmt.parseFloat(f64, numbers.next().?);
            try testing.expect(@abs(x) < 3000 and @abs(y) < 3000);
            upper[shapes - 1] = @min(upper[shapes - 1], (0.995 * (y - 20) - 0.0998 * (x - 40)) / (0.995 * 0.995 + 0.0998 * 0.0998));
        }
    }
    try testing.expectEqual(2, shapes);
    try testing.expectApproxEqAbs(50, upper[0], 0.01);
    try testing.expectApproxEqAbs(0, upper[1], 0.01);
}

test "what is in a group that nobody sees is not in the file: no text that a search would find, and no link (GitHub #2698)" {
    const allocator = testing.allocator;
    for ([_]f32{ 0, 0.5 }) |opacity| {
        var b: dl.Builder = .init(allocator);
        defer b.deinit();
        const font = try b.font(.{ .data = glyphs.sample }, &.{});
        try run(&b, font, "seen", 10, 20, &.{ 0, 1, 2, 3 });
        try b.add(.layer, .{ .bounds = .of(0, 0, 100, 100), .opacity = opacity });
        try b.add(.clip_rect, .{ .shape = .{ .rect = .of(0, 0, 100, 100) } });
        try run(&b, font, "not", 10, 50, &.{ 0, 1, 2 });
        try b.add(.link, .{ .rect = .of(10, 40, 30, 10), .target = try b.textOf("https://example.com/") });
        for (0..2) |_| try b.pop();
        try run(&b, font, "on", 10, 80, &.{ 0, 1 });
        const file = try onePage(&b, 100, 100);
        defer allocator.free(file);
        var read: Read = try .of(allocator, file);
        defer read.deinit();
        var texts: usize = 0;
        for (read.objects) |*object| if (object.stream) |stream| {
            texts += std.mem.count(u8, stream, "]TJ");
        };
        errdefer std.debug.print("opacity {d}\n", .{opacity});
        try testing.expectEqual(@as(usize, if (opacity == 0) 2 else 3), texts);
        try testing.expectEqual(opacity != 0, read.countOf("/URI(https://example.com/)") != 0);
    }
}

test "a filter of colours alone, and the shadow of one, leave what they are of as it is, in other colours" {
    const allocator = testing.allocator;
    var b: dl.Builder = .init(allocator);
    defer b.deinit();
    const font = try b.font(.{ .data = glyphs.sample }, &.{});
    const grey: [20]f32 = .{ 0.2126, 0.7152, 0.0722, 0, 0, 0.2126, 0.7152, 0.0722, 0, 0, 0.2126, 0.7152, 0.0722, 0, 0, 0, 0, 0, 1, 0 };
    const other: [20]f32 = .{ -1, 0, 0, 0, 1, 0, -1, 0, 0, 1, 0, 0, -1, 0, 1, 0, 0, 0, 0.5, 0 };
    const cast: [20]f32 = [8]f32{ 5, 5, 2, 0, 1, 0, 0, 1 } ++ @as([12]f32, @splat(0));
    // Green, seen grey and then the other way round, half as much of it.
    try b.add(.layer, .{ .bounds = .of(0, 0, 100, 40), .filters = try b.filtersOf(&.{ .{ .kind = .color_matrix, .numbers = grey }, .{ .kind = .color_matrix, .numbers = other } }) });
    try b.add(.fill_rect, .{ .rect = .of(0, 0, 100, 40), .paint = .of(.hex(0x00ff00)) });
    try b.pop();
    // Its shadow is the one picture that there is.
    try b.add(.layer, .{ .bounds = .of(0, 50, 100, 40), .filters = try b.filtersOf(&.{ .{ .kind = .color_matrix, .numbers = grey }, .{ .kind = .drop_shadow, .numbers = cast } }) });
    try run(&b, font, "abc", 10, 80, &.{ 0, 1, 2 });
    try b.pop();
    const bytes = try onePage(&b, 100, 100);
    defer allocator.free(bytes);
    var read: Read = try .of(allocator, bytes);
    defer read.deinit();
    const page = for (read.objects) |*object| {
        if (object.has("/Type/Page/")) break object;
    } else unreachable;
    const text = read.objects[try std.fmt.parseInt(usize, Read.numberAfter(page.body, "/Contents "), 10) - 1].stream.?;
    // (The first is a sheet, for it is seen through; 1 less 0.7152.)
    var found = false;
    for (read.objects) |*object| if (object.has("/Subtype/Form")) {
        found = found or std.mem.find(u8, object.stream.?, ".285 g\n") != null;
    };
    try testing.expect(found);
    try testing.expectEqual(1, std.mem.count(u8, text, "TJ"));
    try testing.expectEqual(0, std.mem.count(u8, text, "3 Tr"));
    try testing.expectEqual(2, read.countOf("/Subtype/Image"));
}

test "what is black in a group, or on a tile, says so: where it is drawn another colour may hold" {
    const allocator = testing.allocator;
    var b: dl.Builder = .init(allocator);
    defer b.deinit();
    try b.add(.fill_rect, .{ .rect = .of(0, 0, 10, 10), .paint = .of(.hex(0xcc0000)) });
    try b.add(.layer, .{ .bounds = .of(0, 0, 100, 40), .opacity = 0.5 });
    try b.add(.fill_rect, .{ .rect = .of(0, 0, 100, 40), .paint = .of(.black) });
    try b.pop();
    const bytes = try onePage(&b, 100, 100);
    defer allocator.free(bytes);
    var read: Read = try .of(allocator, bytes);
    defer read.deinit();
    var forms: usize = 0;
    for (read.objects) |*object| if (object.has("/Subtype/Form")) {
        forms += 1;
        const stream = object.stream.?;
        try testing.expect(std.mem.find(u8, stream[0..std.mem.find(u8, stream, "f\n").?], "0 g\n") != null);
    };
    try testing.expectEqual(1, forms);
}

test "what is behind a pane of glass is a picture as large as that, and what is on it is not" {
    const allocator = testing.allocator;
    var b: dl.Builder = .init(allocator);
    defer b.deinit();
    const font = try b.font(.{ .data = glyphs.sample }, &.{});
    try run(&b, font, "abc", 10, 40, &.{ 0, 1, 2 });
    const pane: dl.Rect = .of(20, 20, 40, 30);
    try b.add(.layer, .{ .bounds = .of(0, 0, 200, 200), .backdrop_filters = try b.filtersOf(&.{.{ .kind = .blur, .numbers = @as([2]f32, .{ 2, 2 }) ++ @as([18]f32, @splat(0)) }}), .behind = .{ .rect = pane } });
    try run(&b, font, "abc", 25, 45, &.{ 0, 1, 2 });
    try b.pop();
    const bytes = try onePage(&b, 200, 200);
    defer allocator.free(bytes);
    var read: Read = try .of(allocator, bytes);
    defer read.deinit();
    const page = for (read.objects) |*object| {
        if (object.has("/Type/Page/")) break object;
    } else unreachable;
    const text = read.objects[try std.fmt.parseInt(usize, Read.numberAfter(page.body, "/Contents "), 10) - 1].stream.?;
    try testing.expectEqual(2, std.mem.count(u8, text, "TJ"));
    try testing.expectEqual(0, std.mem.count(u8, text, "3 Tr"));
    var found: usize = 0;
    for (read.objects) |*object| if (object.has("/Subtype/Image")) {
        found += 1;
        // Twice as many pixels as the pane has.
        try testing.expect(try std.fmt.parseInt(usize, Read.numberAfter(object.body, "/Width "), 10) <= 80);
    };
    try testing.expect(found > 0);
}

test "very many panes of glass one on the other are one picture, under which the texts are found" {
    const allocator = testing.allocator;
    for ([_]usize{ 3, 40 }) |count| {
        var b: dl.Builder = .init(allocator);
        defer b.deinit();
        const font = try b.font(.{ .data = glyphs.sample }, &.{});
        const blur = try b.filtersOf(&.{.{ .kind = .blur, .numbers = @as([2]f32, .{ 1, 1 }) ++ @as([18]f32, @splat(0)) }});
        try run(&b, font, "abc", 10, 20, &.{ 0, 1, 2 });
        for (0..count) |_| {
            try b.add(.layer, .{ .bounds = .of(0, 0, 60, 60), .backdrop_filters = blur, .behind = .{ .rect = .of(0, 0, 60, 60) } });
            try run(&b, font, "abc", 10, 45, &.{ 0, 1, 2 });
            try b.pop();
        }
        const bytes = try onePage(&b, 60, 60);
        defer allocator.free(bytes);
        var read: Read = try .of(allocator, bytes);
        defer read.deinit();
        const page = for (read.objects) |*object| {
            if (object.has("/Type/Page/")) break object;
        } else unreachable;
        const text = read.objects[try std.fmt.parseInt(usize, Read.numberAfter(page.body, "/Contents "), 10) - 1].stream.?;
        try testing.expectEqual(count + 1, std.mem.count(u8, text, "TJ"));
        // (A picture is its colours, and how much of them is seen where that is not all of them.)
        const found = read.countOf("/Subtype/Image");
        try testing.expect(if (count == 3) found >= count else found == 1 or found == 2);
        try testing.expectEqual(count == 40, std.mem.find(u8, text, "3 Tr") != null);
    }
}

test "a filter that mixes colours in another way than a sheet does is a picture" {
    const allocator = testing.allocator;
    const half: [20]f32 = .{ 0.5, 0, 0, 0, 0, 0, 0.5, 0, 0, 0, 0, 0, 0.5, 0, 0, 0, 0, 0, 1, 0 };
    var by_colour = half;
    by_colour[15] = 1;
    for ([_][20]f32{ half, by_colour }, [_]dl.Mode{ .multiply, .normal }) |numbers, mode| {
        var b: dl.Builder = .init(allocator);
        defer b.deinit();
        try b.add(.layer, .{ .bounds = .of(0, 0, 50, 50), .filters = try b.filtersOf(&.{.{ .kind = .color_matrix, .numbers = numbers }}) });
        try b.add(.layer, .{ .bounds = .of(0, 0, 50, 50), .mode = mode });
        try b.add(.fill_rect, .{ .rect = .of(0, 0, 50, 50), .paint = .of(.hex(0x336699)) });
        try b.pop();
        try b.pop();
        const bytes = try onePage(&b, 50, 50);
        defer allocator.free(bytes);
        var read: Read = try .of(allocator, bytes);
        defer read.deinit();
        try testing.expect(read.countOf("/Subtype/Image") > 0);
    }
}

test "colours that all change at one place are on both sides of it" {
    const allocator = testing.allocator;
    var b: dl.Builder = .init(allocator);
    defer b.deinit();
    // At its beginning, and at its end.
    for ([_]f32{ 0, 1 }, 0..) |at, i| {
        const paint = try b.gradient(.{ .kind = .linear, .from = .{ .x = 40 }, .to = .{ .x = 60 } }, &.{ .{ .offset = at, .color = .{ .red = 1 } }, .{ .offset = at, .color = .{ .blue = 1 } } }, 1);
        try b.add(.fill_rect, .{ .rect = .of(0, 50 * @as(f32, @floatFromInt(i)), 100, 50), .paint = paint });
    }
    var owned = try b.finish(.{ .x = 100, .y = 100 });
    defer owned.deinit();
    const bytes = try written(allocator, &.{owned.list}, .{});
    defer allocator.free(bytes);
    var read: Read = try .of(allocator, bytes);
    defer read.deinit();
    // Red up to 40 and up to 60, blue from there, and each goes on.
    for ([_][]const u8{ "/Coords[20 0 40 0 ]/Extend[true true]", "/Coords[40 0 60 0 ]/Extend[false true]", "/Coords[40 0 60 0 ]/Extend[true true]", "/Coords[60 0 80 0 ]/Extend[false true]" }) |piece| {
        errdefer std.debug.print("{s}\n", .{piece});
        try testing.expectEqual(1, read.countOf(piece));
    }
}

test "random lists are documents, and with no memory at any moment nothing is left of them" {
    const allocator = testing.allocator;
    const count: u64 = if (testing.environ.getPosix("CRANE_LISTS")) |text| try std.fmt.parseInt(u64, text, 10) else 40;
    var seeds: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = seeds.random();
    for (0..count) |_| {
        const seed = random.int(u64);
        errdefer std.debug.print("list {d}\n", .{seed});
        var owned = try raster.random_lists.make(allocator, seed);
        defer owned.deinit();
        const bytes = try written(allocator, &.{owned.list}, .{ .draw = draw, .density = 0.5 });
        defer allocator.free(bytes);
        var read: Read = try .of(allocator, bytes);
        defer read.deinit();
        for (0..2) |_| {
            var failing: testing.FailingAllocator = .init(allocator, .{ .fail_index = random.uintLessThan(usize, 200) });
            if (written(failing.allocator(), &.{owned.list}, .{ .draw = draw, .density = 0.5 })) |whole| {
                failing.allocator().free(whole);
            } else |err| {
                try testing.expectEqual(error.OutOfMemory, err);
                try testing.expectEqual(failing.allocated_bytes, failing.freed_bytes);
            }
        }
    }
}
