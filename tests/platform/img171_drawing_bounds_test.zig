//! A drawing of a few hundred bytes may ask for any amount of work and of memory (GitHub #1541). Both have a bound, as a picture's pixels have, and a drawing
//! beyond it is one with nothing in it. What it asks for is counted in steps and bytes, so a machine that is slow or busy draws the same.

const std = @import("std");
const platform = @import("platform");
const instruction_count = @import("instruction_count");
const checks = @import("img171_picture_checks.zig");
const testing = std.testing;

const svg: checks.Format = .{ .mime = "image/svg+xml", .dir = "", .extension = "svg" };
const Text = std.ArrayList(u8);

fn begin(width: u32, height: u32) !Text {
    var text: Text = .empty;
    errdefer text.deinit(testing.allocator);
    try text.print(testing.allocator, "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"{d}\" height=\"{d}\">", .{ width, height });
    return text;
}

fn draw(text: []const u8) !platform.DecodedImage {
    return svg.decode(testing.allocator, text, checks.limits);
}

/// Draws `text` for its work to be counted: in libc's memory, as `readHeader` does (`metadata` names it), and not in the test's, which takes a stack for each
/// block that is asked for or given back.
fn drawAndDrop(text: []const u8) !void {
    const memory = std.heap.c_allocator;
    (try svg.decode(memory, text, checks.limits)).free(memory);
}

fn readHeader(text: []const u8) !void {
    _ = try svg.metadata(text, checks.limits);
}

/// Its size, and nothing in it.
fn expectNothing(text: []const u8, width: u32, height: u32) !void {
    const image = try draw(text);
    defer image.free(testing.allocator);
    try testing.expectEqual([2]u32{ width, height }, [2]u32{ image.width, image.height });
    try testing.expectEqual(platform.ImageDecodeStatus.corrupt, image.status);
    try testing.expect(image.empty and std.mem.allEqual(u8, image.pixels.slice(), 0));
}

fn expectWhole(text: []const u8) !void {
    const image = try draw(text);
    defer image.free(testing.allocator);
    try testing.expectEqual(platform.ImageDecodeStatus.complete, image.status);
    try testing.expect(!std.mem.allEqual(u8, image.pixels.slice(), 0));
}

fn dashes(count: usize) !Text {
    var text = try begin(300, 150);
    errdefer text.deinit(testing.allocator);
    try text.print(testing.allocator, "<path stroke=\"red\" stroke-dasharray=\"1\" d=\"M0 5H{d}\"/></svg>", .{2 * count});
    return text;
}

test "many edges on one line take the work of as many, and not of their square" {
    var some = try dashes(20_000);
    defer some.deinit(testing.allocator);
    var twice = try dashes(40_000);
    defer twice.deinit(testing.allocator);
    try expectWhole(twice.items);
    const one = try instruction_count.of(drawAndDrop, .{some.items});
    const two = try instruction_count.of(drawAndDrop, .{twice.items});
    if (two > one * 28 / 10) {
        std.debug.print("{d} instructions for 20,000 dashes and {d} for 40,000\n", .{ one, two });
        return error.TestUnexpectedResult;
    }
}

/// `count` upright lines side by side.
fn lines(count: usize, height: u32) !Text {
    var text = try begin(10, height);
    errdefer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, "<path fill=\"red\" d=\"");
    for (0..count) |i| try text.print(testing.allocator, "M{d} 0v{d}h1v-{d}z", .{ i % 10, height, height });
    try text.appendSlice(testing.allocator, "\"/></svg>");
    return text;
}

test "a drawing of more steps than it may have has its size and nothing in it, and none of them is taken" {
    var few = try lines(2_000, 200);
    defer few.deinit(testing.allocator);
    try expectWhole(few.items);
    // The same, a hundred times as high: 400 million times an edge crosses a line of the raster.
    var many = try lines(2_000, 20_000);
    defer many.deinit(testing.allocator);
    try expectNothing(many.items, 10, 20_000);
    const read = try instruction_count.of(readHeader, .{many.items});
    const drawn = try instruction_count.of(drawAndDrop, .{many.items});
    if (drawn > 2 * read) {
        std.debug.print("{d} instructions to read it, and {d} to find that it is not drawn\n", .{ read, drawn });
        return error.TestUnexpectedResult;
    }
}

/// Counts what is out at once.
const Peak = struct {
    child: std.mem.Allocator,
    out: usize = 0,
    most: usize = 0,

    fn allocator(self: *Peak) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, return_address: usize) ?[*]u8 {
        const self: *Peak = @ptrCast(@alignCast(context));
        const got = self.child.rawAlloc(len, alignment, return_address) orelse return null;
        self.out += len;
        self.most = @max(self.most, self.out);
        return got;
    }

    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, return_address: usize) void {
        const self: *Peak = @ptrCast(@alignCast(context));
        self.out -= memory.len;
        self.child.rawFree(memory, alignment, return_address);
    }
};

test "a drawing that asks for more memory than it may have has its size and nothing in it" {
    // A round corner of a line so wide has 800 pieces on each side.
    var text = try begin(300, 150);
    defer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, "<path stroke=\"red\" stroke-width=\"260000\" stroke-linejoin=\"round\" fill=\"none\" d=\"M0 0");
    for (0..5_000) |_| try text.appendSlice(testing.allocator, "l1 1l1-1");
    try text.appendSlice(testing.allocator, "\"/></svg>");
    var peak: Peak = .{ .child = testing.allocator };
    const image = try svg.decode(peak.allocator(), text.items, checks.limits);
    defer image.free(testing.allocator);
    try testing.expectEqual([2]u32{ 300, 150 }, [2]u32{ image.width, image.height });
    try testing.expectEqual(platform.ImageDecodeStatus.corrupt, image.status);
    try testing.expect(image.empty and std.mem.allEqual(u8, image.pixels.slice(), 0));
    // Its pixels are the rest.
    try testing.expect(peak.most <= (128 << 20) + 64 * text.items.len + 300 * 150 * 4);
    try testing.expectEqual(@as(usize, 300 * 150 * 4), peak.out);
}

/// Four times as much of a drawing takes no more than four times the work, and what reading it a little unevenly adds.
fn expectNoSquare(make: *const fn (usize) anyerror!Text, count: usize) !void {
    var one = try make(count);
    defer one.deinit(testing.allocator);
    var four = try make(4 * count);
    defer four.deinit(testing.allocator);
    try expectWhole(one.items);
    try expectWhole(four.items);
    const little = try instruction_count.of(drawAndDrop, .{one.items});
    const much = try instruction_count.of(drawAndDrop, .{four.items});
    if (much > little * 5) {
        std.debug.print("{d} instructions for {d}, and {d} for four times as many\n", .{ little, count, much });
        return error.TestUnexpectedResult;
    }
}

const seen = "<path fill=\"red\" d=\"M0 0h9v9z\"/></svg>";

/// Rules of one class, and an element that has it as many times.
fn manyClasses(count: usize) anyerror!Text {
    var text = try begin(10, 10);
    errdefer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, "<style>");
    for (0..count) |_| try text.appendSlice(testing.allocator, ".a{fill:red}");
    try text.appendSlice(testing.allocator, "</style><g class=\"");
    for (0..count) |_| try text.appendSlice(testing.allocator, "a ");
    try text.appendSlice(testing.allocator, "\"/>" ++ seen);
    return text;
}

/// A class with a long style, and as many elements that have it.
fn longStyle(count: usize) anyerror!Text {
    var text = try begin(10, 10);
    errdefer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, "<style>.a{");
    for (0..count) |_| try text.appendSlice(testing.allocator, "fill:red;");
    try text.appendSlice(testing.allocator, "}</style>");
    for (0..count) |_| try text.appendSlice(testing.allocator, "<g class=\"a\"/>");
    try text.appendSlice(testing.allocator, seen);
    return text;
}

/// Transforms that never come to their brackets.
fn openTransforms(count: usize) anyerror!Text {
    var text = try begin(10, 10);
    errdefer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, "<g transform=\"");
    for (0..count) |_| try text.appendSlice(testing.allocator, "scale");
    try text.appendSlice(testing.allocator, "\"/><linearGradient gradientTransform=\"");
    for (0..count) |_| try text.appendSlice(testing.allocator, "scale");
    try text.appendSlice(testing.allocator, "(1 1 1)\"/>" ++ seen);
    return text;
}

/// Symbols, and as many names that the file refers to, half of them none of a symbol's.
fn manyNames(count: usize) anyerror!Text {
    var text = try begin(10, 10);
    errdefer text.deinit(testing.allocator);
    for (0..count) |i| try text.print(testing.allocator, "<symbol id=\"s{d}\"/><use href=\"#s{d}\"/>", .{ i, 2 * i });
    try text.appendSlice(testing.allocator, seen);
    return text;
}

test "what a drawing says is read once, however often its parts name each other" {
    try expectNoSquare(manyClasses, 1_000);
    try expectNoSquare(longStyle, 1_000);
    try expectNoSquare(openTransforms, 3_000);
    try expectNoSquare(manyNames, 2_000);
}

test "gradients that are looked for too often are not drawn, and are looked for no more" {
    // For each shape every gradient, and for each gradient that names another.
    inline for (.{ false, true }) |named| {
        const count = if (named) 3_000 else 8_000;
        var text = try begin(10, 10);
        defer text.deinit(testing.allocator);
        for (0..count) |i| {
            try text.print(testing.allocator, "<linearGradient id=\"g{d}\"", .{i});
            try text.print(testing.allocator, if (named) " href=\"#g{d}\"/>" else "/>", if (named) .{i + 1} else .{});
        }
        for (0..count) |_| try text.appendSlice(testing.allocator, "<rect width=\"9\" height=\"9\" fill=\"url(#g0)\"/>");
        try text.appendSlice(testing.allocator, "</svg>");
        try expectNothing(text.items, 10, 10);
    }
}

fn append(text: *Text, comptime what: []const u8, times: usize) !void {
    for (0..times) |_| try text.appendSlice(testing.allocator, what);
}

/// `count` times `tag` in a mask, where nothing is drawn, and what is `seen`; with a document type, and a namespace for the prefix `n`.
fn unseen(declared: []const u8, namespace: []const u8, tag: []const u8, count: usize) !Text {
    var text: Text = .empty;
    errdefer text.deinit(testing.allocator);
    try text.print(testing.allocator, "<!DOCTYPE svg [{s}]><svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\" xmlns:n=\"{s}\"><mask>", .{ declared, namespace });
    for (0..count) |_| try text.appendSlice(testing.allocator, tag);
    try append(&text, "</mask>" ++ seen, 1);
    return text;
}

test "what the XML parser does for each tag is the drawing's work, whether the tag is shown or not" {
    const long = try testing.allocator.alloc(u8, 40_000);
    defer testing.allocator.free(long);
    @memset(long, 'u');
    // The parser goes along all attributes that the document type declares for an element, for each of its tags; and for each attribute that is a namespace, or in
    // one, it writes the namespace's name anew. None of these files is larger than 300 KB, and each was a picture after some billions of instructions.
    const Kind = struct { count: usize = 0, name: []const u8 = "", value: ?[]const u8 = null, namespace: []const u8 = "u", tag: []const u8 = "<x/>" };
    for ([_]Kind{
        .{ .count = 8_000, .name = "a" },
        .{ .count = 8_000, .name = "a", .value = "" },
        .{ .count = 400, .name = "n:a", .value = "" },
        .{ .count = 400, .name = "xmlns:a", .value = "u" },
        .{ .count = 1, .name = "xmlns:a", .value = long },
        .{ .namespace = long, .tag = "<x n:x=\"\"/>" },
    }) |kind| {
        errdefer std.debug.print("{d} attributes {s}, {s}\n", .{ kind.count, kind.name, kind.tag });
        var declared: Text = .empty;
        defer declared.deinit(testing.allocator);
        try append(&declared, "<!ATTLIST x", 1);
        for (0..kind.count) |i| {
            try declared.print(testing.allocator, " {s}{d} CDATA ", .{ kind.name, i });
            if (kind.value) |value| try declared.print(testing.allocator, "\"{s}\"", .{value}) else try append(&declared, "#IMPLIED", 1);
        }
        try append(&declared, ">", 1);
        // A few tags are nothing.
        var few = try unseen(declared.items, kind.namespace, kind.tag, 20);
        defer few.deinit(testing.allocator);
        try expectWhole(few.items);
        var many = try unseen(declared.items, kind.namespace, kind.tag, 10_000);
        defer many.deinit(testing.allocator);
        try testing.expectError(error.Corrupt, draw(many.items));
        // A file with style sheets is read for them before.
        many.shrinkRetainingCapacity(many.items.len - "</svg>".len);
        try append(&many, "<style/></svg>", 1);
        try testing.expectError(error.Corrupt, svg.metadata(many.items, checks.limits));
    }
}

test "the names in a file are gathered as a part of the drawing's work" {
    // They are gathered for a symbol that has a name itself. The tags of this file take nearly all that it may, 2^28 steps and 64 for each of its bytes, for the
    // document type declares 4,000 attributes for each; a megabyte of names is more than is left.
    var declared: Text = .empty;
    defer declared.deinit(testing.allocator);
    try append(&declared, "<!ATTLIST x", 1);
    for (0..4_000) |i| try declared.print(testing.allocator, " a{d} CDATA #IMPLIED", .{i});
    try append(&declared, ">", 1);
    for ([_][]const u8{ "<symbol/>", "<symbol id=\"a\"/>" }, [_]bool{ true, false }) |symbol, whole| {
        errdefer std.debug.print("{s}\n", .{symbol});
        var text = try unseen(declared.items, "u", "<x/>", 21_000);
        defer text.deinit(testing.allocator);
        text.shrinkRetainingCapacity(text.items.len - "</svg>".len);
        try append(&text, "#b ", 350_000);
        try text.appendSlice(testing.allocator, symbol);
        try append(&text, "</svg>", 1);
        const allowed = (1 << 28) + 64 * text.items.len;
        const tags = 21_000 * (20 + 4 * 4_000);
        try testing.expect(tags < allowed and tags + 16 * text.items.len > allowed);
        if (whole) try expectWhole(text.items) else try testing.expectError(error.Corrupt, draw(text.items));
    }
}

test "what the rules of a sheet ask of each element is the drawing's work, whether it is drawn or not" {
    // Each part of a selector is held against each element: of these files, none larger than 200 KB, that would be hundreds of millions of times.
    for ([_][]const u8{ "*>", "g ", ".a~", "*,", "x:first-child+" }) |part| {
        errdefer std.debug.print("{s}\n", .{part});
        for ([_]usize{ 20, 20_000 }) |count| {
            var text = try begin(10, 10);
            defer text.deinit(testing.allocator);
            try append(&text, "<style>", 1);
            for (0..5_000) |_| try text.appendSlice(testing.allocator, part);
            try append(&text, "x{fill:lime}</style><mask>", 1);
            try append(&text, "<x/>", count);
            try append(&text, "</mask>" ++ seen, 1);
            if (count == 20) try expectWhole(text.items) else try testing.expectError(error.Corrupt, draw(text.items));
        }
    }
    // What stands in itself keeps what is known of each part, and that is the drawing's memory.
    try expectNoSquare(manyParts, 500);
}

/// One selector of so many parts, and a hundred groups in each other.
fn manyParts(count: usize) anyerror!Text {
    var text = try begin(10, 10);
    errdefer text.deinit(testing.allocator);
    try append(&text, "<style>", 1);
    for (0..count) |_| try text.appendSlice(testing.allocator, "g ");
    try append(&text, "{fill:red}</style>", 1);
    try append(&text, "<g>", 100);
    try append(&text, "</g>", 100);
    try append(&text, seen, 1);
    return text;
}

test "the text of an entity is no more than ten times the file, or eight megabytes" {
    // Drawings are made of entities in entities: 10,000 squares of 700 bytes.
    var honest: Text = .empty;
    defer honest.deinit(testing.allocator);
    try append(&honest, "<!DOCTYPE svg [<!ENTITY a \"<rect width='1' height='1'/>\">", 1);
    inline for (.{ "b", "c", "d" }, .{ "&a;", "&b;", "&c;" }) |name, of| {
        try append(&honest, "<!ENTITY " ++ name ++ " \"", 1);
        try append(&honest, of, 10);
        try append(&honest, "\">", 1);
    }
    try append(&honest, "]><svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\">", 1);
    try append(&honest, "&d;", 10);
    try append(&honest, "</svg>", 1);
    try expectWhole(honest.items);
    // A file of 400 KB, most of it a comment, and 25 times as much of an entity.
    var entity: Text = .empty;
    defer entity.deinit(testing.allocator);
    try append(&entity, "<!ENTITY a \"<!--", 1);
    try append(&entity, "x", 290);
    try append(&entity, "-->\">", 1);
    var text = try unseen(entity.items, "u", "&a;", 35_000);
    defer text.deinit(testing.allocator);
    text.shrinkRetainingCapacity(text.items.len - "</svg>".len);
    try append(&text, "<!--", 1);
    try append(&text, "x", 300_000);
    try append(&text, "--></svg>", 1);
    try testing.expectError(error.Corrupt, draw(text.items));
}

/// So many lines in a row, each as far to the right as the text `step` says.
fn steps(comptime step: []const u8) !Text {
    var text = try begin(10, 10);
    errdefer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, "<path stroke=\"red\" d=\"M0 0h");
    for (0..5_000) |_| try text.appendSlice(testing.allocator, step);
    try text.appendSlice(testing.allocator, "\"/>" ++ seen);
    return text;
}

test "a line that goes nowhere takes no more work than one that does" {
    var moves = try steps("1 -1 ");
    defer moves.deinit(testing.allocator);
    const one = try instruction_count.of(drawAndDrop, .{moves.items});
    inline for (.{ "0 0 ", "1e-30 -1e-30 " }) |step| {
        var stands = try steps(step);
        defer stands.deinit(testing.allocator);
        try expectWhole(stands.items);
        const two = try instruction_count.of(drawAndDrop, .{stands.items});
        if (two > 2 * one) {
            std.debug.print("{d} instructions for lines that go somewhere, and {d} for as many of {s}\n", .{ one, two, step });
            return error.TestUnexpectedResult;
        }
    }
}

test "dashes with nothing to be seen of them are work, and are counted before it is done" {
    // One has no length; the other is a line too thin for so far down, whose edges lie in one place.
    inline for (.{ "stroke-dasharray=\"0 .125\"", "stroke-dasharray=\".125\" stroke-width=\".011\" transform=\"translate(0 200000)\"" }) |with| {
        var text = try begin(10, 10);
        defer text.deinit(testing.allocator);
        try text.appendSlice(testing.allocator, "<g fill=\"none\" stroke=\"red\" " ++ with ++ ">");
        const honest = text.items.len;
        try text.appendSlice(testing.allocator, "<path d=\"M0 0h9999\"/></g>" ++ seen);
        try expectWhole(text.items);
        text.shrinkRetainingCapacity(honest);
        for (0..400) |_| try text.appendSlice(testing.allocator, "<path d=\"M0 0h9999\"/>");
        try text.appendSlice(testing.allocator, "</g></svg>");
        try expectNothing(text.items, 10, 10);
        const read = try instruction_count.of(readHeader, .{text.items});
        const drawn = try instruction_count.of(drawAndDrop, .{text.items});
        if (drawn > 2 * read) {
            std.debug.print("{d} instructions to read it, and {d} to find that it is not drawn\n", .{ read, drawn });
            return error.TestUnexpectedResult;
        }
    }
}

/// One of each thing that asks for memory: a style and its class, gradients and one that names another, an outline, dashes, round corners, many edges.
const everything =
    \\<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="40" height="30" viewBox="0 0 80 60">
    \\<style>.a, .b { stroke-width: 2.5; } .c { fill-opacity: 0.5 }</style>
    \\<defs><linearGradient id="l"><stop offset="0" stop-color="red"/><stop offset="1" stop-color="blue"/></linearGradient>
    \\<radialGradient id="r" xlink:href="#l"/></defs>
    \\<g transform="rotate(3)"><rect class="a c" x="3" y="2" width="50" height="40" rx="5" fill="url(#l)" stroke="url(#r)"/>
    \\<circle cx="40" cy="30" r="20" fill="url(#r)"/>
    \\<path fill="none" stroke="green" stroke-width="3" stroke-dasharray="4 2 1" stroke-linecap="round" d="M2 50C20 0 40 60 78 10"/>
    \\<path fill="black" fill-rule="evenodd" stroke="white" stroke-linejoin="round" d="M5 5L75 55L70 5L10 55L40 2z"/></g>
    \\</svg>
;

test "each allocation of a drawing that fails is an OutOfMemory, with nothing left behind" {
    try expectWhole(everything);
    const asked = try checks.sweepAllocations(svg, everything);
    try testing.expect(asked > 60);
    // An empty element ends even where its beginning has stopped the reader.
    _ = try checks.sweepAllocations(svg, "<svg xmlns=\"http://www.w3.org/2000/svg\"/>");
    _ = try checks.sweepAllocations(svg, "<svg xmlns=\"http://www.w3.org/2000/svg\"><symbol id=\"a\"><g/></symbol><foreignObject><svg/></foreignObject><use href=\"#a\"/></svg>");
}

/// A figure of 90 corners that crosses itself, so that the edges change places from line to line.
fn star(rule: []const u8, color: []const u8) !Text {
    var text = try begin(60, 40);
    errdefer text.deinit(testing.allocator);
    try text.print(testing.allocator, "<path fill=\"{s}\" fill-rule=\"{s}\" d=\"M", .{ color, rule });
    for (0..90) |i| try text.print(testing.allocator, "{s}{d} {d}", .{ if (i == 0) "" else "L", i * 37 % 60, i * 23 % 40 });
    try text.appendSlice(testing.allocator, "z\"/></svg>\n");
    return text;
}

/// Forty bars that all begin on one line, of two directions.
fn bars() !Text {
    var text = try begin(60, 40);
    errdefer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, "<path fill=\"#0a0\" d=\"");
    for (1..40) |i| try text.print(testing.allocator, "M{d}.{d} 5v30h{s}1v-30z", .{ i * 3 / 2, i * 3 % 2 * 5, if (i % 2 == 1) "" else "-" });
    try text.appendSlice(testing.allocator, "\"/></svg>\n");
    return text;
}

test "the rows of a drawing are as NanoSVG's own loop draws them, to the pixel" {
    // (What it drew of the same files, before Crane had a loop of its own; as 2,105 drawings of WPT and of real pages, which are not here.)
    inline for (.{
        .{ star, .{ "evenodd", "#f00" }, 0x869806283b3ed3c8 },
        .{ star, .{ "nonzero", "#00f" }, 0xfecdcd93d0d073f4 },
        .{ bars, .{}, 0x3aa9958bba6724e2 },
    }) |case| {
        var text: Text = try @call(.auto, case[0], case[1]);
        defer text.deinit(testing.allocator);
        const image = try draw(text.items);
        defer image.free(testing.allocator);
        try testing.expectEqual(platform.ImageDecodeStatus.complete, image.status);
        try testing.expectEqual(@as(u64, case[2]), std.hash.Wyhash.hash(0, image.pixels.slice()));
    }
}

test "an edge that is almost level breaks no drawing" {
    // Logos have such: ten pixels to the right, and two millionths down.
    var text = try begin(10, 10);
    defer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, "<path fill=\"red\" d=\"M0 5L10 5.000002V10H0z\"/></svg>");
    const image = try draw(text.items);
    defer image.free(testing.allocator);
    try testing.expectEqual(platform.ImageDecodeStatus.complete, image.status);
    for (0..10) |y| for (0..10) |x| {
        const pixel = image.pixels.slice()[(y * 10 + x) * 4 ..][0..4].*;
        // (Beside what is drawn the library leaves its color, with nothing of it to be seen.)
        if (y < 5) try testing.expectEqual(@as(u8, 0), pixel[3]) else try testing.expectEqual([4]u8{ 255, 0, 0, 255 }, pixel);
    };
}
