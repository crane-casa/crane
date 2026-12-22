//! parse2 round 3 (GitHub #651): the input stream's line and column, counted from the input
//! when a script's start position or a parse error asks for them (InputStream.location)
//! instead of at every character consumed. Held here to a count kept at every character, over
//! inputs with every kind of newline, multi-byte characters and bad UTF-8 at every offset of
//! the count's 16-byte step.

const std = @import("std");
const testing = std.testing;
const html = @import("html");
const InputStream = html.parser.InputStream;

/// The line and column HTML's "preprocessing the input stream" (13.2.3.5) gives the next
/// character after each one consumed: a newline starts a line, any other adds a column.
const Counted = struct {
    line: u32 = 1,
    column: u32 = 1,

    fn consume(self: *Counted, stream: *InputStream) bool {
        const cp = stream.consume().getCodepoint() orelse return false;
        if (cp == '\n') {
            self.line += 1;
            self.column = 1;
        } else {
            self.column += 1;
        }
        return true;
    }
};

fn expectLocation(input: []const u8, counted: Counted, stream: *InputStream) !void {
    const place = stream.location();
    if (place.line == counted.line and place.column == counted.column) return;
    std.log.err("\"{f}\" at {d}: counted {d}:{d}, located {d}:{d}", .{ std.zig.fmtString(input), stream.position, counted.line, counted.column, place.line, place.column });
    return error.LocationDiffers;
}

test "parse2: a location counted when asked for is the one counted at every character" {
    const pieces = [_][]const u8{
        "a",        "some plain words, past a block", "\n",                  "\r",               "\r\n",     "\n\r",
        "\t",       "\u{e9}",                         "\u{4e2d}\u{6587}",    "\u{1f600}",        "\x80",     "\xc3",
        "\xf0\x9f", "\xc0\xaf",                       "\x00",                "\xed\xa0\x80",     "\x0c",     "\r\r\n\n",
        " ",        "0123456789abcdef",               "0123456789abcde\r\n", "0123456789abcd\n", "\u{fdd0}", "\x7f",
    };
    var prng = std.Random.DefaultPrng.init(0x5eed_10ca);
    const random = prng.random();
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(testing.allocator);
    for (0..4000) |_| {
        input.clearRetainingCapacity();
        for (0..random.intRangeAtMost(usize, 0, 24)) |_| try input.appendSlice(testing.allocator, pieces[random.intRangeLessThan(usize, 0, pieces.len)]);
        // Asked at every character, at some of them, and once at the end.
        for ([_]u8{ 1, 5, 255 }) |every| {
            var stream: InputStream = .init(input.items);
            var counted: Counted = .{};
            var taken: usize = 0;
            while (counted.consume(&stream)) : (taken += 1) {
                if (taken % every == every - 1) try expectLocation(input.items, counted, &stream);
            }
            try expectLocation(input.items, counted, &stream);
            // A place before the last one asked for: counted again from the start.
            const first = stream.locationAt(0);
            try testing.expectEqual(InputStream.Location{}, first);
            try expectLocation(input.items, counted, &stream);
        }
    }
}

test "parse2: a parse error in the input stream is reported at its character" {
    const Reported = struct {
        text: std.ArrayList(u8) = .empty,

        fn onError(info: html.parser.ParseError, context: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            self.text.print(testing.allocator, "{s}@{d}:{d}:{d} ", .{ @tagName(info.code), info.line, info.column, info.offset }) catch @panic("out of memory");
        }
    };
    var reported: Reported = .{};
    defer reported.text.deinit(testing.allocator);
    var stream: InputStream = .init("ab\r\n\u{e9}\x01c\n\n\u{fdd0}\x7f");
    stream.setErrorCallback(&Reported.onError, &reported);
    while (stream.consume().getCodepoint() != null) {}
    try testing.expectEqualStrings("control_character_in_input_stream@2:2:7 noncharacter_in_input_stream@4:1:13 control_character_in_input_stream@4:2:14 ", reported.text.items);
}
