//! Ancestor Bloom Filter for CSS Selector Matching
//!
//! A counting bloom filter optimized for CSS selector matching, modeled after
//! Firefox's Stylo implementation. Used for fast-rejection of selectors before
//! expensive ancestor tree traversal.
//!
//! ## Design (Firefox-inspired)
//!
//! - **4096 entries** (12-bit keys) for excellent false positive rate
//! - **8-bit counters** for counting filter (supports add/remove)
//! - **2 hash functions** extracted from single 24-bit hash
//! - **<1% false positive rate** with typical selector usage
//!
//! ## Usage
//!
//! The filter maintains ancestor element hashes during tree traversal:
//! ```zig
//! var filter = AncestorBloomFilter.init();
//!
//! // Walking down the tree
//! filter.add(hashElement(parent));
//! filter.add(hashElement(grandparent));
//!
//! // Fast rejection check before expensive matching
//! if (!filter.mightContain(selector_hash)) {
//!     return false; // Definitely no match!
//! }
//!
//! // Walking back up (counting filter supports removal)
//! filter.remove(hashElement(parent));
//! ```
//!
//! ## References
//!
//! - Firefox Stylo: servo/components/selectors/bloom.rs
//! - CSS Selectors Level 4: https://drafts.csswg.org/selectors-4/

const std = @import("std");

/// 4096-entry counting bloom filter for ancestor element filtering.
///
/// Uses 12-bit keys (4096 entries) and 8-bit counters to track ancestor
/// element hashes. The counting design allows adding and removing elements
/// as we traverse up and down the DOM tree.
pub const AncestorBloomFilter = struct {
    /// 8-bit counters for each hash bucket. One that reaches 255 stays
    /// there until `clear` (`adjust`).
    counters: [ARRAY_SIZE]u8 = @as([ARRAY_SIZE]u8, @splat(0)),

    const Self = @This();

    /// 12-bit keys = 4096 entries (matching Firefox's design)
    const KEY_SIZE: u5 = 12;
    const ARRAY_SIZE: usize = 1 << KEY_SIZE; // 4096
    const BLOOM_HASH_MASK: u32 = ARRAY_SIZE - 1; // 0xFFF

    /// Create an empty ancestor bloom filter.
    pub fn init() Self {
        return .{};
    }

    /// Add an element hash to the filter.
    ///
    /// Uses two hash functions extracted from the 32-bit input:
    /// - hash1: lower 12 bits
    /// - hash2: bits 12-23
    ///
    /// A counter that reaches its maximum stays there (`adjust`).
    pub fn add(self: *Self, hash: u32) void {
        adjust(&self.counters[hash1(hash)], .up);
        adjust(&self.counters[hash2(hash)], .up);
    }

    /// Remove an element hash from the filter. Only call this for elements
    /// that were previously added. A saturated counter is not decremented
    /// (`adjust`).
    pub fn remove(self: *Self, hash: u32) void {
        adjust(&self.counters[hash1(hash)], .down);
        adjust(&self.counters[hash2(hash)], .down);
    }

    const saturated: u8 = std.math.maxInt(u8);

    /// One counter's step. A counter that reached its maximum stays there
    /// until the filter is cleared. Its count is no longer known, so a
    /// remove could take it to zero while hashes added to it are still in
    /// the filter: a false negative, which a caller reads as "no ancestor
    /// carries this name" (GitHub #119, [ruling load119-40]). Firefox's
    /// Stylo does the same (servo/components/selectors/bloom.rs,
    /// BloomStorageU8::adjust_slot: a full slot is left alone in both
    /// directions; read for the design, MPL 2.0, no code taken). A remove
    /// of a zero counter, which only a caller's unbalanced remove can
    /// reach, leaves it at zero.
    fn adjust(counter: *u8, direction: enum { up, down }) void {
        if (counter.* == saturated) return;
        switch (direction) {
            .up => counter.* += 1,
            .down => counter.* -|= 1,
        }
    }

    /// Check if an element hash might be in the filter.
    ///
    /// Returns:
    /// - `false`: Element is **definitely not** in the ancestors (fast path!)
    /// - `true`: Element **might** be in the ancestors (need to verify)
    ///
    /// False positives are possible, but false negatives are not.
    pub fn mightContain(self: *const Self, hash: u32) bool {
        const h1 = hash1(hash);
        const h2 = hash2(hash);
        return self.counters[h1] != 0 and self.counters[h2] != 0;
    }

    /// Check if the filter is empty (no elements added).
    pub fn isEmpty(self: *const Self) bool {
        for (self.counters) |c| {
            if (c != 0) return false;
        }
        return true;
    }

    /// Clear all entries from the filter.
    pub fn clear(self: *Self) void {
        @memset(&self.counters, 0);
    }

    /// Get the number of non-zero buckets (for debugging).
    pub fn countNonZeroBuckets(self: *const Self) usize {
        var count: usize = 0;
        for (self.counters) |c| {
            if (c != 0) count += 1;
        }
        return count;
    }

    // ========================================================================
    // Hash Functions
    // ========================================================================

    /// Hash function 1: Extract lower 12 bits
    fn hash1(h: u32) u12 {
        return @truncate(h & BLOOM_HASH_MASK);
    }

    /// Hash function 2: Extract bits 12-23
    fn hash2(h: u32) u12 {
        return @truncate((h >> KEY_SIZE) & BLOOM_HASH_MASK);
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
