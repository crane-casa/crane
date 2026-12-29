//! A counting filter over the names of an element's ancestors: which selector cannot match is known without a walk up the tree.
//!
//! The method is Bloom's ("Space/Time Trade-offs in Hash Coding with Allowable Errors", 1970), with counters for bits so that a name can be taken away
//! again (Fan, Cao, Almeida and Broder, "Summary Cache", 2000). How large it is comes from 42 recorded pages (December 29, 2026): an element has 24
//! different names above it, 55 on one of ten, 167 at the most, and one of them 46 times at the most. Asked for the names of the page's own sheets that
//! are not above an element, a filter of 2,048 counters with two for each name says yes to 12 in 10,000, and on the worst page to 88; with one for each
//! name it is 121. Twice as many counters would be 2 in 10,000, and twice the memory to clear and to go through for it.

const std = @import("std");

pub const AncestorBloomFilter = struct {
    /// How many names above have this place. At `lost` nobody knows any more, and it stays so until `clear`.
    counters: [size]u8,

    const size = 2048;
    const lost = std.math.maxInt(u8);
    const Place = std.math.IntFittingRange(0, size - 1);

    /// The two places of a name: from the two halves of its hash, so that two names that share one of them seldom share the other.
    fn placesOf(hash: u32) [2]Place {
        return .{ @truncate(hash), @truncate(hash >> 16) };
    }

    /// An empty filter.
    pub fn init() AncestorBloomFilter {
        return .{ .counters = @splat(0) };
    }

    /// The names whose hash is `hash` have one ancestor more.
    pub fn add(self: *AncestorBloomFilter, hash: u32) void {
        for (placesOf(hash)) |place| self.counters[place] +|= 1;
    }

    /// And one less: only for a hash that was added. A count that is no longer known must never read as none.
    pub fn remove(self: *AncestorBloomFilter, hash: u32) void {
        for (placesOf(hash)) |place| {
            const count = self.counters[place];
            // Neither `lost` nor, for a caller that is wrong, 0.
            if (count -% 1 < lost - 1) self.counters[place] = count - 1;
        }
    }

    /// False: no ancestor has it, for certain.
    pub fn mightContain(self: *const AncestorBloomFilter, hash: u32) bool {
        const places = placesOf(hash);
        return self.counters[places[0]] != 0 and self.counters[places[1]] != 0;
    }

    pub fn isEmpty(self: *const AncestorBloomFilter) bool {
        return std.mem.allEqual(u8, &self.counters, 0);
    }

    pub fn clear(self: *AncestorBloomFilter) void {
        self.* = .init();
    }

    /// For tests: how many counters are not zero.
    pub fn countNonZeroBuckets(self: *const AncestorBloomFilter) usize {
        return size - std.mem.countScalar(u8, &self.counters, 0);
    }
};

/// Hash a string for use with AncestorBloomFilter.
///
/// Uses FNV-1a hash which provides good distribution for short strings
/// like element tag names, IDs, and class names.
pub fn hashString(s: []const u8) u32 {
    var h: u32 = 2166136261; // FNV offset basis
    for (s) |byte| {
        h ^= byte;
        h *%= 16777619; // FNV prime
    }
    return h;
}

/// Hash a string (lowercase version) for case-insensitive matching.
///
/// Used for HTML tag names which are case-insensitive.
pub fn hashStringLower(s: []const u8) u32 {
    var h: u32 = 2166136261; // FNV offset basis
    for (s) |byte| {
        const lower = std.ascii.toLower(byte);
        h ^= lower;
        h *%= 16777619; // FNV prime
    }
    return h;
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

test "AncestorBloomFilter - basic add and check" {
    var filter = AncestorBloomFilter.init();

    const hash1 = hashString("div");
    const hash2 = hashString("span");

    // Initially empty
    try testing.expect(filter.isEmpty());
    try testing.expect(!filter.mightContain(hash1));
    try testing.expect(!filter.mightContain(hash2));

    // Add div
    filter.add(hash1);
    try testing.expect(!filter.isEmpty());
    try testing.expect(filter.mightContain(hash1));
    try testing.expect(!filter.mightContain(hash2));

    // Add span
    filter.add(hash2);
    try testing.expect(filter.mightContain(hash1));
    try testing.expect(filter.mightContain(hash2));
}

test "AncestorBloomFilter - counting (add/remove)" {
    var filter = AncestorBloomFilter.init();

    const hash = hashString("article");

    // Add twice
    filter.add(hash);
    filter.add(hash);
    try testing.expect(filter.mightContain(hash));

    // Remove once - should still be present
    filter.remove(hash);
    try testing.expect(filter.mightContain(hash));

    // Remove again - should be gone
    filter.remove(hash);
    try testing.expect(!filter.mightContain(hash));
}

test "AncestorBloomFilter - clear" {
    var filter = AncestorBloomFilter.init();

    filter.add(hashString("div"));
    filter.add(hashString("span"));
    filter.add(hashString("article"));
    try testing.expect(!filter.isEmpty());

    filter.clear();
    try testing.expect(filter.isEmpty());
}

test "AncestorBloomFilter - no false negatives" {
    var filter = AncestorBloomFilter.init();

    // Add many elements
    const elements = [_][]const u8{ "html", "body", "div", "main", "article", "section", "header", "nav" };
    for (elements) |elem| {
        filter.add(hashString(elem));
    }

    // All should return true (no false negatives)
    for (elements) |elem| {
        try testing.expect(filter.mightContain(hashString(elem)));
    }
}

test "a count that has run over never reads as none, and the other names keep theirs" {
    var filter = AncestorBloomFilter.init();
    const deep = hashString("div");
    const other = hashString("article");
    filter.add(other);
    for (0..1000) |_| filter.add(deep);
    for (0..999) |_| filter.remove(deep);
    try testing.expect(filter.mightContain(deep));
    filter.remove(deep);
    // Nobody knows: it may say yes, and may not say no while one is left. The other one is counted as before.
    try testing.expect(filter.mightContain(other));
    filter.remove(other);
    try testing.expect(!filter.mightContain(other));
    filter.clear();
    try testing.expect(filter.isEmpty() and !filter.mightContain(deep));
    // One too many taken away does not wrap round.
    filter.remove(other);
    try testing.expect(filter.isEmpty());
}

test "of thirty names above, a thousand others are told apart but for a few" {
    var filter = AncestorBloomFilter.init();
    var name: [16]u8 = undefined;
    for (0..30) |i| filter.add(hashString(try std.fmt.bufPrint(&name, "above-{d}", .{i})));
    try testing.expect(filter.countNonZeroBuckets() <= 60);
    var wrong: usize = 0;
    for (0..1000) |i| wrong += @intFromBool(filter.mightContain(hashString(try std.fmt.bufPrint(&name, "other-{d}", .{i}))));
    try testing.expect(wrong < 10);
}

test "hashString - consistency" {
    const h1 = hashString("test");
    const h2 = hashString("test");
    const h3 = hashString("other");

    try testing.expectEqual(h1, h2);
    try testing.expect(h1 != h3);
}

test "hashStringLower - case insensitivity" {
    const h1 = hashStringLower("DIV");
    const h2 = hashStringLower("div");
    const h3 = hashStringLower("Div");

    try testing.expectEqual(h1, h2);
    try testing.expectEqual(h2, h3);
}
