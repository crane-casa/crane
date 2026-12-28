//! Whether a JPEG file may go into a document as it is (ISO 32000-2, 7.4.8, "DCTDecode"): a photograph keeps its size so, which as pixels is ten times as large. Every reader has a
//! decoder of its own, which knows nothing of what a browser makes of a file, so one goes in alone where the two show the same.

const std = @import("std");

pub const File = struct {
    /// Grey, or three.
    is_grey: bool,
};

/// Null: its pixels are to go in instead.
pub fn of(bytes: []const u8, width: u32, height: u32) ?File {
    if (bytes.len < 4 or bytes[0] != 0xFF or bytes[1] != 0xD8) return null;
    var out: ?File = null;
    var at: usize = 2;
    while (at + 4 <= bytes.len) {
        if (bytes[at] != 0xFF) return null;
        const marker = bytes[at + 1];
        // (Any number of FF may stand before one.)
        if (marker == 0xFF) {
            at += 1;
            continue;
        }
        const length = std.mem.readInt(u16, bytes[at + 2 ..][0..2], .big);
        if (length < 2 or bytes.len - at - 2 < length) return null;
        const data = bytes[at + 4 ..][0 .. length - 2];
        at += 2 + @as(usize, length);
        switch (marker) {
            // Baseline, extended and progressive, with Huffman's codes: the three that every reader has.
            0xC0, 0xC1, 0xC2 => {
                if (out != null or data.len < 6 or data[0] != 8) return null;
                // A picture that a browser turned, or has another size of, is not this one.
                if (std.mem.readInt(u16, data[1..3], .big) != height or std.mem.readInt(u16, data[3..5], .big) != width) return null;
                out = switch (data[5]) {
                    1 => .{ .is_grey = true },
                    3 => .{ .is_grey = false },
                    // Four: which of them are the wrong way round nobody agrees on.
                    else => return null,
                };
            },
            0xC3, 0xC5...0xC7, 0xC9...0xCB, 0xCD...0xCF => return null,
            // Exif, which may say that it lies on its side.
            0xE1 => if (std.mem.startsWith(u8, data, "Exif\x00")) return null,
            // A profile: the pixels are in sRGB already, and a reader would show the file's numbers as they are.
            0xE2 => if (std.mem.startsWith(u8, data, "ICC_PROFILE\x00")) return null,
            // Adobe's own mark: 1 is YCbCr, 0 of three parts is red, green and blue, which a reader finds by it as a browser does.
            0xEE => {},
            // The data begin, and what the file is is known.
            0xDA => return out,
            0xD8, 0xD9 => return null,
            else => {},
        }
    }
    return null;
}

const testing = std.testing;

/// The markers of a file, as far as its data.
fn head(comptime more: []const u8, comptime frame: []const u8) []const u8 {
    return "\xFF\xD8" ++ more ++ "\xFF" ++ frame ++ "\xFF\xDA\x00\x04ab";
}

const small = "\xC0\x00\x0B\x08\x00\x02\x00\x03\x01abc";

test "a file goes in where a reader sees what a browser does" {
    try testing.expectEqual(File{ .is_grey = true }, of(head("", small), 3, 2));
    try testing.expectEqual(File{ .is_grey = false }, of(head("\xFF\xE0\x00\x04ab\xFF", "\xC2\x00\x11\x08\x00\x02\x00\x03\x03abcdefghi"), 3, 2));
    try testing.expectEqual(null, of(head("", small), 2, 3));
    try testing.expectEqual(null, of(head("\xFF\xE1\x00\x08Exif\x00\x00", small), 3, 2));
    try testing.expectEqual(null, of(head("\xFF\xE2\x00\x0EICC_PROFILE\x00", small), 3, 2));
    try testing.expectEqual(null, of(head("", "\xC0\x00\x14\x08\x00\x02\x00\x03\x04abcdefghijkl"), 3, 2));
    const all = head("\xFF\xE0\x00\x04ab", small);
    for (0..all.len) |len| _ = of(all[0..len], 3, 2);
}
