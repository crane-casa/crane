//! Lane bind621 (GitHub #1011): the selector of a rule that a script inserts, read where it stands (src/selector/plain.zig).
//!
//! - what it takes is what the parser reads, text and all, and what it takes and then refuses is no selector to the parser either;
//! - it takes the selectors that style libraries write, and leaves the others to the parser;
//! - the list stands whole in the room it is given, of which nothing is left over, and asks for no other memory.
const std = @import("std");
const testing = std.testing;
const selector = @import("selector");
const plain = selector.plain;

const Read = struct {
    room: plain.Room,
    list: selector.SelectorList,

    /// Null for a text that is not plain, or no selector.
    fn of(source: []const u8, nested: bool) !?Read {
        const counts = plain.Counts.of(source, nested) orelse return null;
        const room: plain.Room = .{
            .text = try testing.allocator.alloc(u8, counts.text),
            .complexes = try testing.allocator.alloc(selector.ComplexSelector, counts.complexes),
            .pairs = try testing.allocator.alloc(selector.parser.CombinatorPair, counts.pairs),
            .simples = try testing.allocator.alloc(selector.SimpleSelector, counts.simples),
        };
        errdefer release(room);
        const list = plain.write(source[0..counts.end], nested, room) orelse {
            release(room);
            return error.NoSelector;
        };
        return .{ .room = room, .list = list };
    }

    fn deinit(self: *Read) void {
        // Its owner's block goes: the list has nothing to give back.
        self.list.deinit();
        release(self.room);
    }

    fn release(room: plain.Room) void {
        testing.allocator.free(room.text);
        testing.allocator.free(room.complexes);
        testing.allocator.free(room.pairs);
        testing.allocator.free(room.simples);
    }
};

test "a plain selector's text is CSSOM's, and what is not plain is the parser's" {
    for ([_]struct { []const u8, []const u8, []const u8 }{
        .{ ".a", ".a", "& .a" },
        .{ " a:hover ", "a:hover", "& a:hover" },
        .{ "a>b+c~d  e", "a > b + c ~ d e", "& a > b + c ~ d e" },
        .{ "\ta , b\n,c ", "a, b, c", "& a, & b, & c" },
        .{ "*", "*", "& *" },
        .{ "*.a > *", ".a > *", "& .a > *" },
        .{ "h1#-x.a_b.C:First-Child", "h1#-x.a_b.C:First-Child", "& h1#-x.a_b.C:First-Child" },
        .{ ":root{", ":root", "& :root" },
        .{ ".css-1x2y3z:focus-visible .Button-root { top: 0 }", ".css-1x2y3z:focus-visible .Button-root", "& .css-1x2y3z:focus-visible .Button-root" },
    }) |row| for ([_]bool{ false, true }) |nested| {
        errdefer std.debug.print("{s}, nested {}\n", .{ row[0], nested });
        var read = try Read.of(row[0], nested) orelse return error.NotPlain;
        defer read.deinit();
        try testing.expectEqualStrings(if (nested) row[2] else row[1], read.room.text);
        plain.check(testing.allocator, row[0][0 .. std.mem.indexOfScalar(u8, row[0], '{') orelse row[0].len], nested, &read.list, read.room.text);
    };
    var nested = try Read.of("> .a, + b", true) orelse return error.NotPlain;
    defer nested.deinit();
    try testing.expectEqualStrings("& > .a, & + b", nested.room.text);

    for ([_][]const u8{ "", " ", "{", ".", "a.", ".a,", ",.a", ".a,,b", "> a", "a >", "a > > b", "A", "aB", "a|b", "*|*", "[a]", "a[b]", ":is(a)", "::before", "a b)", ".1", "#1", ".-1", ".--a", "--x:hover", "-", "a*", "**", ".a*", "&", ".a &", ".\\31", ".\u{e9}", "a/**/b", "a;b", "a}", "a\"b\"", "50%", "a -1" }) |text| {
        errdefer std.debug.print("{s}\n", .{text});
        try testing.expect(plain.Counts.of(text, false) == null);
    }
    // Names that are no pseudo-class, or one that is a pseudo-element: they show when it is written.
    for ([_][]const u8{ ":nope", "a:before", ".a:after b", ":-internal-list-box" }) |text| try testing.expectError(error.NoSelector, Read.of(text, false));
}

test "whatever the text, a plain selector is what the parser reads" {
    const pieces = [_][]const u8{ "a", "div", ".a", ".b", "#a", "#b", ":hover", ":active", ":root", ":scope", ":nope", ":first-child", ":", ".", "#", "*", "*", ">", "+", "~", ",", ",", " ", " ", " ", "\n", "\t ", "-a", "-", "--", "1", "x-y", "_", "A", "." };
    var prng = std.Random.DefaultPrng.init(testing.random_seed);
    const random = prng.random();
    var taken: usize = 0;
    var refused: usize = 0;
    for (0..20_000) |_| {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(testing.allocator);
        for (0..random.uintLessThan(usize, 9)) |_| try text.appendSlice(testing.allocator, pieces[random.uintLessThan(usize, pieces.len)]);
        errdefer std.debug.print("`{s}`\n", .{text.items});
        for ([_]bool{ false, true }) |nested| {
            var read = Read.of(text.items, nested) catch |err| switch (err) {
                error.NoSelector => {
                    refused += 1;
                    const copy = try testing.allocator.dupe(u8, text.items);
                    try testing.expectError(error.InvalidSelector, selector.parseCssomOwned(testing.allocator, copy, .{ .nesting = if (nested) .style else null }));
                    continue;
                },
                else => return err,
            } orelse continue;
            defer read.deinit();
            taken += 1;
            plain.check(testing.allocator, text.items, nested, &read.list, read.room.text);
        }
    }
    try testing.expect(taken > 2_000 and refused > 100);
}
