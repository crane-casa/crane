//! What a start tag costs the XML parser grows with its length: no attribute, declaration or prefix is looked for among the others one by one.
//! And a declaration in the document type that gives attributes to every element is held to the limit that replacement text has.
const std = @import("std");
const xml = @import("xml");
const instruction_count = @import("instruction_count");
const testing = std.testing;

const Counting = struct {
    attributes: usize = 0,
    elements: usize = 0,

    pub fn startElement(self: *Counting, _: xml.Name, its: []const xml.Attribute) !void {
        self.attributes += its.len;
        self.elements += 1;
    }
};

fn counted(input: []const u8) Counting {
    var parser = xml.Parser.init(testing.allocator, .{});
    defer parser.deinit();
    var sink: Counting = .{};
    const failure = parser.parse(input, &sink) catch @panic("no memory");
    if (failure) |one| std.debug.panic("{s}", .{one.message});
    return sink;
}

/// The instructions for `make`'s document of a size, and for one four times as long.
fn expectInProportion(comptime make: fn (*std.ArrayList(u8), usize) anyerror!void) !void {
    var instructions: [2]u64 = undefined;
    for (&instructions, [_]usize{ 1000, 4000 }) |*of, n| {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(testing.allocator);
        try make(&text, n);
        of.* = try instruction_count.perCall(1, 3, counted, .{text.items});
    }
    // (Four times is what it is, sixteen where each is held against all others.)
    try testing.expect(instructions[1] < 7 * instructions[0]);
}

fn attributes(out: *std.ArrayList(u8), n: usize) !void {
    try out.appendSlice(testing.allocator, "<a");
    for (0..n) |i| try out.print(testing.allocator, " b{d}=\"c\"", .{i});
    try out.appendSlice(testing.allocator, "/>");
}

test "many attributes" {
    try expectInProportion(attributes);
}

fn attributesWithPrefixes(out: *std.ArrayList(u8), n: usize) !void {
    try out.appendSlice(testing.allocator, "<a xmlns:p=\"q\"");
    for (0..n) |i| try out.print(testing.allocator, " p:b{d}=\"c\"", .{i});
    try out.appendSlice(testing.allocator, "/>");
}

test "many attributes with a prefix" {
    try expectInProportion(attributesWithPrefixes);
}

fn prefixes(out: *std.ArrayList(u8), n: usize) !void {
    try out.appendSlice(testing.allocator, "<a xmlns=\"d\"");
    for (0..n) |i| try out.print(testing.allocator, " xmlns:b{d}=\"c\"", .{i});
    try out.append(testing.allocator, '>');
    for (0..n) |_| try out.appendSlice(testing.allocator, "<b0:c/><c/>");
    try out.appendSlice(testing.allocator, "</a>");
}

test "many prefixes, and many elements that use them" {
    try expectInProportion(prefixes);
}

fn declarations(out: *std.ArrayList(u8), n: usize) !void {
    try out.appendSlice(testing.allocator, "<!DOCTYPE a [<!ATTLIST a");
    for (0..n) |i| try out.print(testing.allocator, " b{d} NMTOKEN \"c\"", .{i});
    try out.appendSlice(testing.allocator, ">]><a");
    for (0..n / 2) |i| try out.print(testing.allocator, " b{d}=\" d \"", .{i});
    try out.appendSlice(testing.allocator, "/>");
}

test "many declared attributes" {
    try expectInProportion(declarations);
}

test "attributes that a declaration gives to every element are no more than replacement text may be" {
    const allocator = testing.allocator;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(allocator);
    try text.appendSlice(allocator, "<!DOCTYPE a [<!ATTLIST b");
    for (0..100) |i| try text.print(allocator, " b{d} CDATA \"{s}\"", .{ i, &@as([100]u8, @splat('c')) });
    try text.appendSlice(allocator, ">]><a>");
    for (0..100) |_| try text.appendSlice(allocator, "<b/>");
    try text.appendSlice(allocator, "</a>");
    for ([_]usize{ 2_000_000, 500_000 }, [_]bool{ true, false }) |most, is_read| {
        var parser = xml.Parser.init(allocator, .{ .max_entity_expansion = most });
        defer parser.deinit();
        var sink: Counting = .{};
        const failure = try parser.parse(text.items, &sink);
        try testing.expectEqual(is_read, failure == null);
        if (is_read) try testing.expectEqual(10_000, sink.attributes) else try testing.expect(sink.attributes < 5_000);
    }
}

test "a prefix means what the nearest element says, and behind that what the one around it said" {
    const Said = struct {
        out: std.ArrayList(u8) = .empty,

        pub fn startElement(self: *@This(), name: xml.Name, _: []const xml.Attribute) !void {
            try self.out.print(testing.allocator, "{s}:{s} ", .{ name.namespace orelse "-", name.local });
        }
    };
    var said: Said = .{};
    defer said.out.deinit(testing.allocator);
    var parser = xml.Parser.init(testing.allocator, .{});
    defer parser.deinit();
    const input =
        \\<a xmlns="1" xmlns:p="2"><p:b xmlns:p="3" xmlns=""><p:c xmlns="4"><d/></p:c><e/><p:f xmlns:p="5" xmlns:q="6"><q:g/><p:h/></p:f><p:i/></p:b><p:j/><k/></a>
    ;
    try testing.expectEqual(null, try parser.parse(input, &said));
    try testing.expectEqualStrings("1:a 3:b 3:c 4:d -:e 5:f 6:g 5:h 3:i 2:j 1:k ", said.out.items);
    // (Out of its element, a prefix is none.)
    said.out.clearRetainingCapacity();
    try testing.expect(try parser.parse("<a><b xmlns:p=\"1\"/><p:c/></a>", &said) != null);
}
