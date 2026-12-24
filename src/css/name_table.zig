//! ASCII names that are known when Crane is built, found by a name of a page's in either case of its letters (GitHub #1042).
//!
//! Every declaration of a sheet and every write of a style asks for its property. std.StaticStringMap wants the name in lower case, copied for it, and
//! compares it with the names of the same length one after the other: 170 instructions for `color`. Here the name is read eight letters at a time,
//! each eight made lower case in one step, their hash names a place, and nearly always what stands there is the answer.
//!
//! Blink has a perfect hash of its property names, made by gperf (css_property_names.cc, FindCSSPropertyID), and lower-cases the name into a buffer
//! first (UnresolvedCSSPropertyID).

const std = @import("std");
const builtin = @import("builtin");

/// The names of `entries`, a list of `.{ name, value }` in lower case, none longer than `longest`.
pub fn NameTable(comptime Value: type, comptime longest: usize) type {
    return struct {
        const Self = @This();
        const words = (longest + 7) / 8;

        const Entry = struct { name: [words]u64, len: usize, value: Value };

        /// At a name's place, or behind it where another has that: one more than the index of its entry. 0 where none is.
        places: []const u16,
        entries: []const Entry,

        pub fn of(comptime list: anytype) Self {
            comptime {
                @setEvalBranchQuota(4_000_000);
                var entries: [list.len]Entry = undefined;
                // (Four places for a name: hardly two share one.)
                const count = std.math.ceilPowerOfTwoAssert(usize, 4 * list.len);
                var places: [count]u16 = @splat(0);
                for (list, 0..) |pair, i| {
                    const name: []const u8 = pair[0];
                    if (name.len == 0 or name.len > longest) @compileError("a name of no place here: " ++ name);
                    entries[i] = .{ .name = @splat(0), .len = name.len, .value = pair[1] };
                    for (name, 0..) |c, at| {
                        if (std.ascii.isUpper(c) or c >= 0x80) @compileError("a name in another case: " ++ name);
                        entries[i].name[at / 8] |= @as(u64, c) << (at % 8 * 8);
                    }
                    var place = placeOf(entries[i].name[0 .. (name.len + 7) / 8], name.len, count);
                    while (places[place] != 0) place = (place + 1) & (count - 1);
                    places[place] = i + 1;
                }
                const final_entries = entries;
                const final_places = places;
                return .{ .places = &final_places, .entries = &final_entries };
            }
        }

        pub fn get(self: *const Self, name: []const u8) ?Value {
            if (name.len == 0 or name.len > longest) return null;
            var lowered: [words]u64 = undefined;
            const count = (name.len + 7) / 8;
            var at: usize = 0;
            while (at + 8 <= name.len) : (at += 8) lowered[at / 8] = lower(std.mem.readInt(u64, name[at..][0..8], .little));
            if (at != name.len) lowered[at / 8] = lower(rest(name, at));
            const read = lowered[0..count];
            var place = placeOf(read, name.len, self.places.len);
            while (true) : (place = (place + 1) & (self.places.len - 1)) {
                const index = self.places[place];
                if (index == 0) return null;
                const entry = &self.entries[index - 1];
                if (entry.len == name.len and for (read, entry.name[0..count]) |a, b| {
                    if (a != b) break false;
                } else true) return entry.value;
            }
        }

        inline fn placeOf(name: []const u64, len: usize, count: usize) usize {
            var hash: u64 = len;
            for (name) |word| hash = (hash ^ word) *% 0x9e37_79b9_7f4a_7c15 ^ hash >> 29;
            return @intCast((hash ^ hash >> 32) *% 0x9e37_79b9_7f4a_7c15 >> 40 & count - 1);
        }
    };
}

/// The one to seven letters behind `at`, a multiple of eight, as the low bytes of a word whose others are 0.
inline fn rest(name: []const u8, at: usize) u64 {
    const count = name.len - at;
    // The last eight letters of the name, those before `at` pushed out.
    if (at != 0) return std.mem.readInt(u64, name[name.len - 8 ..][0..8], .little) >> @intCast((8 - count) * 8);
    if (count >= 4) return std.mem.readInt(u32, name[0..4], .little) | @as(u64, std.mem.readInt(u32, name[count - 4 ..][0..4], .little)) << @intCast((count - 4) * 8);
    var word: u64 = name[0];
    if (count > 1) word |= @as(u64, name[1]) << 8;
    if (count > 2) word |= @as(u64, name[2]) << 16;
    return word;
}

/// Eight bytes, the letters `A` to `Z` among them made `a` to `z`.
inline fn lower(word: u64) u64 {
    const each: u64 = 0x0101_0101_0101_0101;
    const low = word & each * 0x7f;
    // A byte's high bit is set where it is at least `A`, and where it is more than `Z`; one that is not ASCII is neither.
    const from_a = low + each * (0x80 - 'A');
    const past_z = low + each * (0x7f - 'Z');
    const upper = (from_a ^ past_z) & ~word & each * 0x80;
    return word | upper >> 2;
}
