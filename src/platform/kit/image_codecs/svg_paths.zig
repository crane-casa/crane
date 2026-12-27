//! How much of a path's data is drawn: all until the first error (SVG 2, 9.5.4). The
//! library behind an SVG picture leaves out what it does not know and goes on.

const std = @import("std");
const numberLength = @import("svg_styles.zig").numberLength;

/// The length of the part of `text` that is right by the grammar of SVG 2, 9.3.9: until
/// the segment that has the first error, of which a command may have many.
///
/// But for a comma in front of a command, or behind the last one, which the grammar
/// does not have. Chrome 159 and Safari 27.3 take one there, and Firefox 161 ends the
/// path before it. It is what a list of segments has between them that a script made
/// text of, and nothing else can be meant, so it is taken (docs/deviations.md).
pub fn soundLength(text: []const u8) usize {
    var at = behind(text, 0, false);
    // The first command is a move.
    if (at == text.len or text[at] | 0x20 != 'm') return 0;
    var sound: usize = 0;
    var command: u8 = 0;
    while (at != text.len) : (sound = at) {
        if (std.ascii.isAlphabetic(text[at])) {
            command = std.ascii.toLower(text[at]);
            at = behind(text, at + 1, false);
        } else if (command == 'z') return sound;
        const count: usize = switch (command) {
            'z' => 0,
            'h', 'v' => 1,
            'm', 'l', 't' => 2,
            's', 'q' => 4,
            'c' => 6,
            'a' => 7,
            else => return sound,
        };
        for (0..count) |i| {
            const flag = command == 'a' and (i == 3 or i == 4);
            const len = if (flag) flagLength(text[at..]) else numberLength(text[at..]);
            if (len == 0) return sound;
            const number = text[at..][0..len];
            at += len;
            // (A point needs a digit behind it. One behind a flag, or behind a number that has its own, begins the next.)
            if (!flag and at < text.len and text[at] == '.' and std.mem.indexOfScalar(u8, number, '.') == null) return sound;
            at = behind(text, at, true);
        }
    }
    return text.len;
}

/// Whether an arc is the larger one, and in which direction: a 0 or a 1, and what stands
/// behind it may be the next number.
fn flagLength(text: []const u8) usize {
    return @intFromBool(text.len != 0 and (text[0] == '0' or text[0] == '1'));
}

/// Where the white space ends that begins at `from`, and a comma in it.
fn behind(text: []const u8, from: usize, comma: bool) usize {
    var at = from;
    var may = comma;
    while (at < text.len) : (at += 1) switch (text[at]) {
        ' ', '\t', '\r', '\n', '\x0c' => {},
        ',' => if (may) {
            may = false;
        } else break,
        else => break,
    };
    return at;
}
