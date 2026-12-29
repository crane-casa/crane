//! The grammar of a syllable, for who reads letters by it (syllables.zig, mainland.zig): each part of it goes from a set of places in the text on to all where it may end. So the longest syllable that begins
//! somewhere is found without trying one way after another.

/// One bit for each place between two letters, the first one before all of them.
pub const Ends = u64;

/// So many letters are read at the most.
pub const most = 63;

pub const start: Ends = 1;

/// Which of these is the last one; 0 for none but the first.
pub fn last(ends: Ends) usize {
    return 63 -| @as(usize, @clz(ends));
}

/// A text by the kinds of its letters.
pub fn Text(comptime Kind: type) type {
    return struct {
        const Self = @This();

        /// By kind, the places before the letters of it.
        at: [@typeInfo(Kind).@"enum".field_names.len]Ends = @splat(0),

        pub fn of(kinds: []const Kind) Self {
            var self: Self = .{};
            for (kinds[0..@min(kinds.len, most)], 0..) |kind, i| self.at[@backingInt(kind)] |= start << @intCast(i);
            return self;
        }

        /// One letter of these kinds.
        pub fn one(self: *const Self, from: Ends, kinds: []const Kind) Ends {
            var there: Ends = 0;
            for (kinds) |kind| there |= self.at[@backingInt(kind)];
            return (from & there) << 1;
        }

        pub fn maybe(self: *const Self, from: Ends, kinds: []const Kind) Ends {
            return from | self.one(from, kinds);
        }

        /// Any number of them, none too.
        pub fn many(self: *const Self, from: Ends, kinds: []const Kind) Ends {
            var all = from;
            while (true) {
                const more = all | self.one(all, kinds);
                if (more == all) return all;
                all = more;
            }
        }

        /// The same of a part of the grammar.
        pub fn often(self: *const Self, from: Ends, comptime part: fn (*const Self, Ends) Ends) Ends {
            var all = from;
            while (true) {
                const more = all | part(self, all);
                if (more == all) return all;
                all = more;
            }
        }
    };
}
