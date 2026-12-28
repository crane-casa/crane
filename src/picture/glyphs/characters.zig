//! Which letter a font has for a character: `cmap` (OpenType 1.9.1).

const std = @import("std");
const bytes = @import("bytes.zig");
const Error = bytes.Error;
const u16At = bytes.u16At;
const u32At = bytes.u32At;

pub const Map = struct {
    data: []const u8 = &.{},
    format: u16 = 0,
    /// A font of signs has them from U+F000 on, and a page writes them with the first 256 characters.
    is_symbol: bool = false,

    /// The best one of `cmap`: all of Unicode before its first plane, and that before a font of signs and before an old Mac's.
    pub fn of(cmap: []const u8) Map {
        var best: Map = .{};
        var rank: u8 = 0;
        for (0..u16At(cmap, 2) catch 0) |i| {
            const record = bytes.some(cmap, 4 + 8 * i, 8) catch break;
            const platform = u16At(record, 0) catch break;
            const encoding = u16At(record, 2) catch break;
            const data = bytes.from(cmap, u32At(record, 4) catch break) catch continue;
            const format = u16At(data, 0) catch continue;
            const own: u8 = switch (format) {
                0, 4, 6, 10, 12, 13 => if (platform == 3 and encoding == 10) 6 else if (platform == 0 and (encoding == 4 or encoding == 6)) 5 else if (platform == 3 and encoding == 1) 4 else if (platform == 0 and encoding < 4) 3 else if (platform == 3 and encoding == 0) 2 else if (platform == 1 and encoding == 0) 1 else 0,
                // (Of variation sequences, and of scripts by their own codes.)
                else => 0,
            };
            if (own <= rank) continue;
            rank = own;
            best = .{ .data = data, .format = format, .is_symbol = platform == 3 and encoding == 0 };
        }
        return best;
    }

    /// 0 for a character that the font has not got.
    pub fn glyphOf(self: *const Map, character: u21) u16 {
        const own = self.find(character) catch 0;
        if (own != 0 or !self.is_symbol or character > 0xFF) return own;
        return self.find(0xF000 + character) catch 0;
    }

    fn find(self: *const Map, character: u32) Error!u16 {
        const data = self.data;
        switch (self.format) {
            0 => return if (character < 256) try bytes.u8At(data, 6 + character) else 0,
            4 => {
                if (character > 0xFFFF) return 0;
                const segments: usize = try u16At(data, 6) & 0xFFFE;
                const ends = 14;
                const starts = ends + segments + 2;
                const deltas = starts + segments;
                const ranges = deltas + segments;
                var least: usize = 0;
                var most = segments / 2;
                while (least < most) {
                    const middle = (least + most) / 2;
                    if (try u16At(data, ends + 2 * middle) < character) least = middle + 1 else most = middle;
                }
                if (2 * least >= segments) return 0;
                const start = try u16At(data, starts + 2 * least);
                if (start > character) return 0;
                const delta = try u16At(data, deltas + 2 * least);
                const range = try u16At(data, ranges + 2 * least);
                if (range == 0) return @as(u16, @intCast(character)) +% delta;
                const glyph = try u16At(data, ranges + 2 * least + range + 2 * (character - start));
                return if (glyph == 0) 0 else glyph +% delta;
            },
            6 => {
                const first = try u16At(data, 6);
                return if (character < first or character - first >= try u16At(data, 8)) 0 else try u16At(data, 10 + 2 * (character - first));
            },
            10 => {
                const first = try u32At(data, 12);
                return if (character < first or character - first >= try u32At(data, 16)) 0 else try u16At(data, 20 + 2 * @as(usize, character - first));
            },
            12, 13 => {
                var least: usize = 0;
                var most: usize = try u32At(data, 12);
                while (least < most) {
                    const middle = (least + most) / 2;
                    if (try u32At(data, 16 + 12 * middle + 4) < character) least = middle + 1 else most = middle;
                }
                const group = bytes.some(data, 16 + 12 * least, 12) catch return 0;
                const start = try u32At(group, 0);
                // (Past the last one another table may begin.)
                if (least >= try u32At(data, 12) or start > character) return 0;
                const glyph = try u32At(group, 8);
                return std.math.cast(u16, if (self.format == 12) glyph +| (character - start) else glyph) orelse 0;
            },
            else => return 0,
        }
    }
};
