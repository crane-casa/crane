//! CSS Selector Caching
//!
//! Provides caching infrastructure for parsed CSS selectors, inspired by
//! browser implementations (Blink keeps 256 per document, WebKit 512).
//!
//! ## Why Cache?
//!
//! Parsing CSS selectors is expensive. Applications often use the same
//! selectors repeatedly (e.g., in loops, event handlers, or component code).
//! Caching parsed selectors avoids redundant parsing.
//!
//! ## Cache Types
//!
//! - `SelectorQueryCache` - a document's parsed selectors by their text (Blink's bound and eviction)
//! - `NthIndexCache` - Cache for :nth-child() index calculations per element
//! - `HasSelectorCache` - Cache for :has() match results per element+selector
//!
//! ## References
//!
//! - WebKit SelectorQueryCache: Source/WebCore/dom/SelectorQuery.cpp
//! - Firefox NthIndexCache: servo/components/selectors/nth_index_cache.rs

const std = @import("std");
const Allocator = std.mem.Allocator;
const parser = @import("parser.zig");
const invariant = @import("invariant");
const debug_checks = @import("builtin").mode == .debug;
const SelectorList = parser.SelectorList;

// ============================================================================
// Selector Query Cache
// ============================================================================

/// A document's parsed selectors, by their text (lane perf2): Blink's
/// SelectorQueryCache (third_party/blink/renderer/core/css/
/// selector_query.cc, SelectorQueryCache::Add), which querySelector,
/// querySelectorAll, matches() and closest() parse through, so a selector a
/// page queries in a loop is parsed once.
///
/// - Keyed by the selector's text alone, as Blink's is: parsing a
///   querySelector argument reads nothing of the document (no namespace
///   prefixes, no nesting), and what matching needs of it - the document
///   being an HTML document, its mode - is read at match time.
/// - Only a valid selector is kept: an invalid one throws each time it is
///   asked for (Blink parses again and throws again).
/// - At most `max_entries` (Blink's kMaximumSelectorQueryCacheSize, 256).
///   Full, it removes the entry whose hash is smallest before adding, not
///   the least recently used one, as Blink does (`entries_.erase(
///   entries_.begin())`, its HashMap's first bucket - the smallest hash
///   modulo its size): `evictSmallest`, through a min-heap of the entries
///   by hash (lane match1, [ruling match1-16]). Evicting the lowest full
///   slot instead packed the table into one run that every miss walked
///   (average probe 44 to 57 slots); a cursor over the slots did not pack
///   it but hit far less on a cycle of texts longer than the cache (the
///   tests below).
/// - Each entry OWNS the text its list was parsed from: a SelectorList's
///   names are slices of its source (docs/lessons/
///   debugging-a-parsed-selector-borrows-its-source-text.md), so the entry
///   parses its own copy, never the caller's string.
/// - Found with one cheap hash of the text, or none when it is the text the
///   last call asked (lane match1, GitHub #649, [rulings match1-4, -5]).
///   Blink hashes nothing here: its argument is an AtomicString whose V8
///   string it externalized on the first call (platform/bindings/
///   to_blink_string.cc), so its HashMap compares pointers. A std
///   StringHashMap's wyhash, probe and key compare were 300-410
///   instructions of each matches() call, more for a longer text.
/// - Entries are heap blocks: a `*const SelectorList` from `getOrParse` is
///   valid until the next `getOrParse` of a text not kept (which may evict
///   it) or `deinit`. Matching runs no script, so no query starts another
///   while it holds one.
pub const SelectorQueryCache = struct {
    allocator: Allocator,
    /// The entries by their text: open-addressed slots probed in order
    /// (linear probing), a power of two from `min_slots` to `max_slots`, at
    /// most half full - so a probe always meets an empty slot - and empty
    /// until the first insert. A slot keeps its entry's hash and length, so
    /// a probe compares the bytes of an entry only when both agree.
    slots: []Slot = &.{},
    /// The entries kept.
    len: usize = 0,
    /// The entry the last lookup answered: a call that asks the same text
    /// again compares it alone and hashes nothing (lane match1, [ruling
    /// match1-4]; a loop calling one selector - el.closest(sel) in an event
    /// handler, the perf suite's closest rows - is the common case). Never
    /// an entry the table no longer keeps: `removeAt` clears it.
    recent: ?*Entry = null,
    /// The entries as a min-heap by hash, the next to evict at the root
    /// (`evictSmallest`).
    by_hash: std.ArrayListUnmanaged(*Entry) = .empty,
    /// Debug builds: what the lookups did (`stats`); nothing in a release
    /// build.
    counts: if (debug_checks) Stats else void = if (debug_checks) .{} else {},

    /// Blink's kMaximumSelectorQueryCacheSize.
    pub const max_entries: usize = 256;
    /// The most slots the table grows to: twice `max_entries`, so it is at
    /// most half full (lane match1, [ruling match1-5]). A crafted set of
    /// texts whose hashes share a slot costs at most one probe sequence
    /// over these.
    pub const max_slots: usize = 2 * max_entries;
    /// The slots of a table's first insert.
    const min_slots: usize = 16;

    pub const Entry = struct {
        /// The selector's text, owned: the key, and what `list` borrows.
        source: []u8,
        list: SelectorList,
        /// `hashOf(source)`: the table's key, kept so that a growth
        /// re-places the entries without hashing their texts again.
        hash: u32,
        /// How a DOM query uses `list`, decided when it was kept.
        plan: QueryPlan,
    };

    const Slot = struct {
        entry: ?*Entry = null,
        hash: u32 = 0,
        len: u32 = 0,
    };

    /// Debug builds: what the lookups did (tests).
    pub const Stats = struct {
        /// Answered by the entry the cache last answered, with no hash.
        recent_hits: usize = 0,
        /// Answered by the table.
        hits: usize = 0,
        /// Not kept: parsed now (kept when valid).
        misses: usize = 0,
        /// Entries removed to make room.
        evictions: usize = 0,
        /// Texts hashed.
        hashes: usize = 0,
        /// The longest probe sequence a lookup or insert walked, in slots.
        max_probe: usize = 0,
    };

    pub fn init(allocator: Allocator) SelectorQueryCache {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *SelectorQueryCache) void {
        for (self.slots) |slot| if (slot.entry) |entry| self.destroyEntry(entry);
        self.allocator.free(self.slots);
        self.slots = &.{};
        self.by_hash.deinit(self.allocator);
        self.by_hash = .empty;
        self.len = 0;
        self.recent = null;
    }

    fn destroyEntry(self: *SelectorQueryCache, entry: *Entry) void {
        entry.list.deinit();
        self.allocator.free(entry.source);
        self.allocator.destroy(entry);
    }

    /// The kept parse of `source`, or `source` parsed now and kept. A parse
    /// error is returned and nothing is kept.
    pub fn getOrParse(self: *SelectorQueryCache, source: []const u8) parser.ParserError!*const SelectorList {
        return &(try self.getOrParseEntry(source)).list;
    }

    /// `getOrParse`, with the entry's plan: borrowed as long as its list.
    pub inline fn getOrParseEntry(self: *SelectorQueryCache, source: []const u8) parser.ParserError!*const Entry {
        // The text the last call asked: its length, then its bytes - inline
        // in the caller, the rest out of line.
        if (self.recent) |entry| if (entry.source.len == source.len and sameBytes(entry.source, source)) {
            self.tally("recent_hits");
            return entry;
        };
        return self.lookupOrParse(source);
    }

    /// `getOrParseEntry` past the recent entry: the table, or a parse.
    fn lookupOrParse(self: *SelectorQueryCache, source: []const u8) parser.ParserError!*const Entry {
        // One hash, which a miss's insert reuses.
        const hash = hashOf(source);
        self.tally("hashes");
        if (self.find(source, hash)) |entry| {
            self.tally("hits");
            self.recent = entry;
            return entry;
        }
        self.tally("misses");
        const entry = try self.allocator.create(Entry);
        errdefer self.allocator.destroy(entry);
        const owned = try self.allocator.dupe(u8, source);
        errdefer self.allocator.free(owned);
        entry.* = .{ .source = owned, .list = try parser.parseSelectorList(self.allocator, owned), .hash = hash, .plan = undefined };
        errdefer entry.list.deinit();
        // The plan's pointers are into the list where it now lives.
        entry.plan = QueryPlan.of(&entry.list, owned);
        if (self.len >= max_entries) self.evictSmallest();
        try self.insert(entry);
        self.recent = entry;
        return entry;
    }

    /// The entry whose text is `source` (hashed `hash`), or null.
    fn find(self: *SelectorQueryCache, source: []const u8, hash: u32) ?*Entry {
        if (self.slots.len == 0) return null;
        const mask = self.slots.len - 1;
        var i: usize = hash & mask;
        var probes: usize = 1;
        while (true) : ({
            i = (i + 1) & mask;
            probes += 1;
        }) {
            const slot = self.slots[i];
            const entry = slot.entry orelse {
                self.noteProbe(probes);
                return null;
            };
            if (slot.hash == hash and slot.len == source.len and sameBytes(entry.source, source)) {
                self.noteProbe(probes);
                return entry;
            }
        }
    }

    /// Keep `entry`, whose text no entry has, growing the table first when
    /// it would be more than half full.
    fn insert(self: *SelectorQueryCache, entry: *Entry) error{OutOfMemory}!void {
        invariant.assert(self.len < max_entries, @src());
        if ((self.len + 1) * 2 > self.slots.len) try self.grow();
        try self.by_hash.ensureUnusedCapacity(self.allocator, 1);
        self.place(entry);
        self.len += 1;
        // Into the heap: at the end, then up while smaller than its parent.
        self.by_hash.appendAssumeCapacity(entry);
        const heap = self.by_hash.items;
        var i = heap.len - 1;
        while (i > 0) {
            const parent = (i - 1) / 2;
            if (heap[parent].hash <= heap[i].hash) break;
            std.mem.swap(*Entry, &heap[parent], &heap[i]);
            i = parent;
        }
    }

    /// Put `entry` in the first empty slot from its home.
    fn place(self: *SelectorQueryCache, entry: *Entry) void {
        const mask = self.slots.len - 1;
        var i: usize = entry.hash & mask;
        var probes: usize = 1;
        while (self.slots[i].entry != null) : ({
            i = (i + 1) & mask;
            probes += 1;
        }) {}
        self.slots[i] = .{ .entry = entry, .hash = entry.hash, .len = @intCast(entry.source.len) };
        self.noteProbe(probes);
    }

    /// Twice the slots (`min_slots` the first time), the entries re-placed
    /// by the hashes they keep.
    fn grow(self: *SelectorQueryCache) error{OutOfMemory}!void {
        const old = self.slots;
        const len = if (old.len == 0) min_slots else old.len * 2;
        invariant.assert(len <= max_slots, @src());
        const slots = try self.allocator.alloc(Slot, len);
        @memset(slots, .{});
        self.slots = slots;
        for (old) |slot| if (slot.entry) |entry| self.place(entry);
        self.allocator.free(old);
    }

    /// Blink's eviction - an arbitrary entry, not the least recently used
    /// one: Blink erases its HashMap's begin(), the first bucket, whose
    /// entry has the smallest hash modulo the table's size of those kept.
    /// Here, the entry with the smallest hash: the heap's root, then its
    /// slot found by its hash (lane match1, [ruling match1-14]). Kept
    /// entries ranked by a fixed key keep the hit rate Blink's rule has
    /// for a page that cycles through more texts than the cache holds (the
    /// ones ranked high stay; Crane's std.HashMap did the same): 84% of
    /// 300 texts asked in turn, where evicting the next slot from a cursor
    /// round the table kept 69% (and dom.query-selector read 17%
    /// more). Taking the LOWEST FULL SLOT instead - the same rank by home
    /// slot - packed the table: its low end emptied, and its 256 entries
    /// formed one run every miss walked (an average probe of 45 slots for
    /// 1,700 texts asked in turn; query.agent-by-test-id-large about 4%
    /// more). Blink's table probes by double hashing, which does not
    /// cluster so; this one probes in order, and the heap takes the rank
    /// off the table's layout.
    fn evictSmallest(self: *SelectorQueryCache) void {
        const heap = self.by_hash.items;
        if (heap.len == 0) return;
        const victim = heap[0];
        // The last to the root, then down while larger than a child.
        heap[0] = heap[heap.len - 1];
        self.by_hash.items.len -= 1;
        const left = self.by_hash.items;
        var i: usize = 0;
        while (true) {
            const l = 2 * i + 1;
            if (l >= left.len) break;
            const r = l + 1;
            const c = if (r < left.len and left[r].hash < left[l].hash) r else l;
            if (left[i].hash <= left[c].hash) break;
            std.mem.swap(*Entry, &left[i], &left[c]);
            i = c;
        }
        // The victim's slot: from its home, by identity.
        const mask = self.slots.len - 1;
        var slot: usize = victim.hash & mask;
        while (self.slots[slot].entry != victim) slot = (slot + 1) & mask;
        self.removeAt(slot);
        self.tally("evictions");
    }

    /// Remove and free the entry in slot `i`, closing the gap behind it
    /// (backward-shift deletion: each entry after it, up to the next empty
    /// slot, moves into the gap unless its home lies between the gap and
    /// itself), so the table needs no tombstones.
    fn removeAt(self: *SelectorQueryCache, i: usize) void {
        const entry = self.slots[i].entry.?;
        if (self.recent == entry) self.recent = null;
        const mask = self.slots.len - 1;
        self.slots[i] = .{};
        var gap = i;
        var j = i;
        while (true) {
            j = (j + 1) & mask;
            const slot = self.slots[j];
            if (slot.entry == null) break;
            const home = slot.hash & mask;
            const stays = if (gap <= j) home > gap and home <= j else home > gap or home <= j;
            if (stays) continue;
            self.slots[gap] = slot;
            self.slots[j] = .{};
            gap = j;
        }
        self.len -= 1;
        self.destroyEntry(entry);
    }

    /// Whether `source` is kept.
    pub fn contains(self: *SelectorQueryCache, source: []const u8) bool {
        return self.find(source, hashOf(source)) != null;
    }

    /// The number of kept selectors.
    pub fn count(self: *const SelectorQueryCache) usize {
        return self.len;
    }

    /// Debug builds: the lookups' counts so far (zeros in release builds).
    pub fn stats(self: *const SelectorQueryCache) Stats {
        return if (debug_checks) self.counts else .{};
    }

    /// The table's slots now (tests).
    pub fn slotCount(self: *const SelectorQueryCache) usize {
        return self.slots.len;
    }

    /// The text of the entry the cache last answered, if any (tests).
    pub fn recentText(self: *const SelectorQueryCache) ?[]const u8 {
        const entry = self.recent orelse return null;
        return entry.source;
    }

    inline fn tally(self: *SelectorQueryCache, comptime field: []const u8) void {
        if (debug_checks) @field(self.counts, field) += 1;
    }

    inline fn noteProbe(self: *SelectorQueryCache, probes: usize) void {
        if (debug_checks) self.counts.max_probe = @max(self.counts.max_probe, probes);
    }

    /// A selector text's hash, as the table keys it: its length, then each
    /// 8-byte word, multiplied in (a multiply-xorshift mix; the last word
    /// read overlapping, a short text's bytes gathered without reading past
    /// it), and the product's high half. About 10 instructions for a short
    /// selector and 2 a word after it, where wyhash took 52 for 'div' and
    /// 147 for a 90-byte compound (lane match1's branch stacks). Not seeded:
    /// the table is bounded (`max_slots`), so texts made to collide cost at
    /// most one probe sequence over it (tests craft them with this).
    pub fn hashOf(text: []const u8) u32 {
        const k: u64 = 0x9e3779b97f4a7c15;
        const n = text.len;
        const p = text.ptr;
        var h: u64 = (@as(u64, n) +% 1) *% k;
        // Each word through the many-item pointer (`sameBytes`): `i + 8`
        // stays below `n`.
        var i: usize = 0;
        while (i + 8 < n) : (i += 8) {
            h = (h ^ word64(p, i)) *% k;
            h ^= h >> 32;
        }
        const last: u64 = if (n >= 8)
            word64(p, n - 8)
        else if (n >= 4)
            (@as(u64, word32(p, 0)) << 32) | word32(p, n - 4)
        else if (n > 0)
            (@as(u64, p[0]) << 16) | (@as(u64, p[n >> 1]) << 8) | p[n - 1]
        else
            0;
        h = (h ^ last) *% k;
        h ^= h >> 29;
        h *%= k;
        return @truncate(h >> 32);
    }
};

/// Whether two texts of one length are the same bytes: a word at a time,
/// the last word read overlapping, and a short text in at most two loads -
/// where std.mem.eql's generic path cost about 27 instructions for 'div'
/// (lane match1's branch stacks). The words are read through the texts'
/// many-item pointers, whose slices carry no bounds check: every offset is
/// below `n - 8` or `n - 4` here, so in range by construction, where a
/// checked slice of each word cost about 130 instructions a compare of a
/// 90-byte selector.
inline fn sameBytes(a: []const u8, b: []const u8) bool {
    const n = a.len;
    const p = a.ptr;
    const q = b.ptr;
    if (n < 8) {
        if (n >= 4) return word32(p, 0) == word32(q, 0) and word32(p, n - 4) == word32(q, n - 4);
        for (a, b) |x, y| {
            if (x != y) return false;
        }
        return true;
    }
    var i: usize = 0;
    while (i + 8 < n) : (i += 8) {
        if (word64(p, i) != word64(q, i)) return false;
    }
    return word64(p, n - 8) == word64(q, n - 8);
}

/// The 8 bytes at `p[i..]`, little-endian; the caller keeps `i + 8` within
/// the text.
inline fn word64(p: [*]const u8, i: usize) u64 {
    return std.mem.readInt(u64, p[i..][0..8], .little);
}

/// The 4 bytes at `p[i..]`, little-endian; the caller keeps `i + 4` within
/// the text.
inline fn word32(p: [*]const u8, i: usize) u32 {
    return std.mem.readInt(u32, p[i..][0..4], .little);
}

test "sameBytes compares every length a word at a time" {
    const text = "abcdefghijklmnopqrstuvwxyz0123456789";
    for (0..text.len + 1) |n| {
        const a = text[0..n];
        var b: [64]u8 = undefined;
        @memcpy(b[0..n], a);
        try testing.expect(sameBytes(a, b[0..n]));
        for (0..n) |i| {
            b[i] ^= 1;
            try testing.expect(!sameBytes(a, b[0..n]));
            b[i] ^= 1;
        }
    }
}

// ============================================================================
// Query plan
// ============================================================================

/// What a DOM query needs to know of a parsed list before it tests any
/// element, decided ONCE per parse and kept with it (lane match1, GitHub
/// #649, M3): Blink's SelectorQuery makes the same in its constructor
/// (core/css/selector_query.cc: selector_start_offsets_, use_slow_scan_,
/// selector_id_), WebKit's SelectorDataList its m_matchType
/// (dom/SelectorQuery.cpp). Each was worked out again on every call.
pub const QueryPlan = struct {
    /// How each candidate is tested.
    fast: FastPath,
    /// Whether the query keeps the :has() results it computes
    /// (SelectorList.keepsHasResults).
    keeps_has: bool,
    /// Whether the list can hold an attribute selector, whose operands a
    /// query looks up once (dom.selector_matching's AttributeOperands): any
    /// attribute selector is written with a `[` (Selectors 4 6.1), so a text
    /// without one has none, and a query skips them.
    attribute_operands: bool,

    pub fn of(list: *const SelectorList, source: []const u8) QueryPlan {
        return .{
            .fast = FastPath.of(list),
            .keeps_has = list.keepsHasResults(),
            .attribute_operands = std.mem.indexOfScalar(u8, source, '[') != null,
        };
    }
};

/// How a DOM query - querySelector, querySelectorAll, and since lane match1
/// matches() and closest() - tests each candidate: a selector of exactly
/// one simple selector directly (a type selector in any namespace, a class,
/// an ID, an attribute selector, or `*`); a one-selector list through a
/// filter on its subject's first simple selector, then the full matcher;
/// anything else through the full matcher.
pub const FastPath = union(enum) {
    none,
    filtered: SubjectFilter,
    all,
    tag: SubjectFilter.Tag,
    class: *const parser.ClassSelector,
    id: []const u8,
    attribute: *const parser.AttributeSelector,

    pub fn of(list: *const SelectorList) FastPath {
        if (list.selectors.len != 1) return .none;
        const complex = &list.selectors[0];
        if (complex.is_relative) return .none;
        const compound = &complex.compound;
        if (complex.combinators.len == 0 and compound.simple_selectors.len == 1 and !compound.active_hover_quirk) {
            const first = &compound.simple_selectors[0];
            switch (first.*) {
                .Universal => |universal| if (universal.namespace == .any) return .all,
                .Type => |t| if (t.namespace == .any) return .{ .tag = .{ .name = t.tag_name, .lower_name = t.lower_name } },
                .Class => |*c| return .{ .class = c },
                .Id => |id| return .{ .id = id.id },
                .Attribute => |*attribute| return .{ .attribute = attribute },
                else => {},
            }
        }
        return if (SubjectFilter.of(compound)) |filter| .{ .filtered = filter } else .none;
    }
};

/// The first simple selector of a subject compound, when it is one an
/// element can be rejected by cheaply.
pub const SubjectFilter = union(enum) {
    tag: Tag,
    class: *const parser.ClassSelector,
    id: []const u8,

    pub const Tag = struct { name: []const u8, lower_name: []const u8 };

    pub fn of(compound: *const parser.CompoundSelector) ?SubjectFilter {
        if (compound.simple_selectors.len == 0) return null;
        const first = &compound.simple_selectors[0];
        return switch (first.*) {
            .Type => |t| if (t.namespace == .any) .{ .tag = .{ .name = t.tag_name, .lower_name = t.lower_name } } else null,
            .Class => |*c| .{ .class = c },
            .Id => |id| .{ .id = id.id },
            else => null,
        };
    }
};

// ============================================================================
// Nth-Index Cache
// ============================================================================

/// Cache for :nth-child() index calculations.
///
/// Computing sibling indices is O(siblings) and happens frequently when
/// matching multiple elements against :nth-child selectors. This cache
/// stores computed indices per element to avoid redundant traversal.
///
/// ## Usage
///
/// ```zig
/// var cache = NthIndexCache.init(allocator);
/// defer cache.deinit();
///
/// // Check cache first
/// if (cache.getNthChild(element_ptr)) |cached_index| {
///     return matchesNthPattern(cached_index, pattern);
/// }
///
/// // Compute and cache
/// const index = computeNthChild(element);
/// cache.putNthChild(element_ptr, index);
/// ```
pub const NthIndexCache = struct {
    allocator: Allocator,
    nth_child: std.AutoHashMap(usize, i32),
    nth_last_child: std.AutoHashMap(usize, i32),
    nth_of_type: std.AutoHashMap(NthOfTypeKey, i32),
    nth_last_of_type: std.AutoHashMap(NthOfTypeKey, i32),

    const Self = @This();

    /// Key for nth-of-type caches (element pointer + tag name hash).
    pub const NthOfTypeKey = struct {
        element_ptr: usize,
        tag_name_hash: u64,
    };

    /// Create a new nth-index cache.
    pub fn init(allocator: Allocator) Self {
        return .{
            .allocator = allocator,
            .nth_child = std.AutoHashMap(usize, i32).init(allocator),
            .nth_last_child = std.AutoHashMap(usize, i32).init(allocator),
            .nth_of_type = std.AutoHashMap(NthOfTypeKey, i32).init(allocator),
            .nth_last_of_type = std.AutoHashMap(NthOfTypeKey, i32).init(allocator),
        };
    }

    /// Clean up the cache.
    pub fn deinit(self: *Self) void {
        self.nth_child.deinit();
        self.nth_last_child.deinit();
        self.nth_of_type.deinit();
        self.nth_last_of_type.deinit();
    }

    // ========================================================================
    // nth-child cache
    // ========================================================================

    /// Get cached nth-child index for an element.
    pub fn getNthChild(self: *const Self, element_ptr: usize) ?i32 {
        return self.nth_child.get(element_ptr);
    }

    /// Cache an nth-child index for an element.
    pub fn putNthChild(self: *Self, element_ptr: usize, index: i32) void {
        self.nth_child.put(element_ptr, index) catch {};
    }

    // ========================================================================
    // nth-last-child cache
    // ========================================================================

    /// Get cached nth-last-child index for an element.
    pub fn getNthLastChild(self: *const Self, element_ptr: usize) ?i32 {
        return self.nth_last_child.get(element_ptr);
    }

    /// Cache an nth-last-child index for an element.
    pub fn putNthLastChild(self: *Self, element_ptr: usize, index: i32) void {
        self.nth_last_child.put(element_ptr, index) catch {};
    }

    // ========================================================================
    // nth-of-type cache
    // ========================================================================

    /// Get cached nth-of-type index for an element.
    pub fn getNthOfType(self: *const Self, element_ptr: usize, tag_name_hash: u64) ?i32 {
        return self.nth_of_type.get(.{ .element_ptr = element_ptr, .tag_name_hash = tag_name_hash });
    }

    /// Cache an nth-of-type index for an element.
    pub fn putNthOfType(self: *Self, element_ptr: usize, tag_name_hash: u64, index: i32) void {
        self.nth_of_type.put(.{ .element_ptr = element_ptr, .tag_name_hash = tag_name_hash }, index) catch {};
    }

    // ========================================================================
    // nth-last-of-type cache
    // ========================================================================

    /// Get cached nth-last-of-type index for an element.
    pub fn getNthLastOfType(self: *const Self, element_ptr: usize, tag_name_hash: u64) ?i32 {
        return self.nth_last_of_type.get(.{ .element_ptr = element_ptr, .tag_name_hash = tag_name_hash });
    }

    /// Cache an nth-last-of-type index for an element.
    pub fn putNthLastOfType(self: *Self, element_ptr: usize, tag_name_hash: u64, index: i32) void {
        self.nth_last_of_type.put(.{ .element_ptr = element_ptr, .tag_name_hash = tag_name_hash }, index) catch {};
    }

    // ========================================================================
    // Utility
    // ========================================================================

    /// Clear all cached indices.
    pub fn clear(self: *Self) void {
        self.nth_child.clearRetainingCapacity();
        self.nth_last_child.clearRetainingCapacity();
        self.nth_of_type.clearRetainingCapacity();
        self.nth_last_of_type.clearRetainingCapacity();
    }

    /// Get total number of cached entries.
    pub fn count(self: *const Self) usize {
        return self.nth_child.count() +
            self.nth_last_child.count() +
            self.nth_of_type.count() +
            self.nth_last_of_type.count();
    }
};

// ============================================================================
// Has Selector Cache
// ============================================================================

/// Cache for :has() pseudo-class match results.
///
/// The :has() pseudo-class requires descendant/sibling traversal which is
/// expensive. Caching results per element+selector avoids redundant work.
pub const HasSelectorCache = struct {
    allocator: Allocator,
    results: std.AutoHashMap(HasCacheKey, HasResult),

    const Self = @This();

    /// Key for has-selector cache (element pointer + selector hash).
    pub const HasCacheKey = struct {
        element_ptr: usize,
        selector_hash: u64,
    };

    /// Cached result for :has() matching.
    pub const HasResult = enum {
        /// Element matches the :has() selector.
        matches,
        /// Element does not match the :has() selector.
        fails,
        /// Entire subtree does not match (can skip children).
        fails_subtree,
    };

    /// Create a new has-selector cache.
    pub fn init(allocator: Allocator) Self {
        return .{
            .allocator = allocator,
            .results = std.AutoHashMap(HasCacheKey, HasResult).init(allocator),
        };
    }

    /// Clean up the cache.
    pub fn deinit(self: *Self) void {
        self.results.deinit();
    }

    /// Get cached :has() result.
    pub fn get(self: *const Self, element_ptr: usize, selector_hash: u64) ?HasResult {
        const key = HasCacheKey{
            .element_ptr = element_ptr,
            .selector_hash = selector_hash,
        };
        return self.results.get(key);
    }

    /// Cache a :has() result.
    pub fn put(self: *Self, element_ptr: usize, selector_hash: u64, result: HasResult) void {
        const key = HasCacheKey{
            .element_ptr = element_ptr,
            .selector_hash = selector_hash,
        };
        self.results.put(key, result) catch {};
    }

    /// Clear all cached results.
    pub fn clear(self: *Self) void {
        self.results.clearRetainingCapacity();
    }

    /// Get the number of cached results.
    pub fn count(self: *const Self) usize {
        return self.results.count();
    }
};

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

test "SelectorQueryCache parses a text once and keeps only valid selectors" {
    var cache = SelectorQueryCache.init(testing.allocator);
    defer cache.deinit();
    try testing.expectEqual(@as(usize, 0), cache.count());
    const first = try cache.getOrParse("div > .a");
    try testing.expectEqual(first, try cache.getOrParse("div > .a"));
    try testing.expectEqual(@as(usize, 1), cache.count());
    try testing.expectEqual(@as(usize, 1), first.selectors.len);
    // Invalid: an error each time, nothing kept.
    for (0..2) |_| {
        if (cache.getOrParse("a[")) |_| return error.TestUnexpectedResult else |_| {}
    }
    try testing.expectEqual(@as(usize, 1), cache.count());
}

test "SelectorQueryCache keeps its own copy of the text it parsed" {
    var cache = SelectorQueryCache.init(testing.allocator);
    defer cache.deinit();
    const text = try testing.allocator.dupe(u8, "#main .item");
    const list = try cache.getOrParse(text);
    // The caller's string goes (the test allocator overwrites it): the kept
    // list still names #main and .item.
    testing.allocator.free(text);
    const compound = list.selectors[0].compound;
    try testing.expectEqualStrings("item", compound.simple_selectors[0].Class.class_name);
    try testing.expect(cache.contains("#main .item"));
}

test "SelectorQueryCache keeps at most Blink's 256, one evicted per new text past it" {
    var cache = SelectorQueryCache.init(testing.allocator);
    defer cache.deinit();
    var buffer: [32]u8 = undefined;
    for (0..300) |i| _ = try cache.getOrParse(try std.fmt.bufPrint(&buffer, ".c{d}", .{i}));
    try testing.expectEqual(SelectorQueryCache.max_entries, cache.count());
    // The newest is always kept.
    try testing.expect(cache.contains(".c299"));
}

test "SelectorQueryCache answers a text asked again from the entry it last answered, hashing nothing" {
    var cache = SelectorQueryCache.init(testing.allocator);
    defer cache.deinit();
    const first = try cache.getOrParse("div > .a");
    try testing.expectEqual(first, try cache.getOrParse("div > .a"));
    try testing.expectEqual(first, try cache.getOrParse("div > .a"));
    var stats = cache.stats();
    try testing.expectEqual(@as(usize, 2), stats.recent_hits);
    try testing.expectEqual(@as(usize, 1), stats.misses);
    // One hash: the miss's lookup, whose insert reuses it.
    try testing.expectEqual(@as(usize, 1), stats.hashes);
    // Another text, then the first again: the table answers it.
    _ = try cache.getOrParse(".b");
    try testing.expectEqual(first, try cache.getOrParse("div > .a"));
    stats = cache.stats();
    try testing.expectEqual(@as(usize, 2), stats.misses);
    try testing.expectEqual(@as(usize, 1), stats.hits);
    try testing.expectEqual(@as(usize, 3), stats.hashes);
    try testing.expectEqualStrings("div > .a", cache.recentText().?);
    // Same length, other bytes: no recent hit.
    _ = try cache.getOrParse("div > .b");
    try testing.expectEqual(@as(usize, 2), cache.stats().recent_hits);
    // An invalid text is never the recent entry, nor kept.
    if (cache.getOrParse("a[")) |_| return error.TestUnexpectedResult else |_| {}
    try testing.expectEqualStrings("div > .b", cache.recentText().?);
    try testing.expectEqual(@as(usize, 3), cache.count());
}

test "SelectorQueryCache keeps 256 texts whose hashes share one home slot, finds each, and never probes past its 512 slots" {
    // [ruling match1-5]: a crafted set of colliding selectors costs at most
    // one probe sequence over the table.
    var cache = SelectorQueryCache.init(testing.allocator);
    defer cache.deinit();
    var texts: std.ArrayList([]u8) = .empty;
    defer {
        for (texts.items) |text| testing.allocator.free(text);
        texts.deinit(testing.allocator);
    }
    const mask: u32 = SelectorQueryCache.max_slots - 1;
    var home: ?u32 = null;
    var buffer: [32]u8 = undefined;
    var i: usize = 0;
    while (texts.items.len < SelectorQueryCache.max_entries) : (i += 1) {
        const text = try std.fmt.bufPrint(&buffer, ".k{d}", .{i});
        const slot = SelectorQueryCache.hashOf(text) & mask;
        if (home == null) home = slot;
        if (slot != home.?) continue;
        try texts.append(testing.allocator, try testing.allocator.dupe(u8, text));
    }
    for (texts.items) |text| _ = try cache.getOrParse(text);
    try testing.expectEqual(SelectorQueryCache.max_entries, cache.count());
    const before = cache.stats();
    // Each found again, from the table (the last one in is the recent entry).
    var k = texts.items.len;
    while (k > 0) {
        k -= 1;
        const list = try cache.getOrParse(texts.items[k]);
        try testing.expectEqualStrings(texts.items[k][1..], list.selectors[0].compound.simple_selectors[0].Class.class_name);
    }
    const after = cache.stats();
    try testing.expectEqual(before.misses, after.misses);
    try testing.expectEqual(before.hits + texts.items.len - 1, after.hits);
    try testing.expectEqual(before.recent_hits + 1, after.recent_hits);
    try testing.expect(cache.slotCount() <= SelectorQueryCache.max_slots);
    // They did collide: the last one in walked past all the others.
    try testing.expect(after.max_probe >= SelectorQueryCache.max_entries - 1);
    try testing.expect(after.max_probe <= SelectorQueryCache.max_slots);
}

test "SelectorQueryCache's evictions never pack the table: past its bound, a lookup still probes a short run" {
    // A page that asks thousands of texts once each (a selector made per
    // call: '[data-testid="card-' + i + '"]') evicts one entry per text.
    // Evicting the lowest full slot each time emptied the table's low end
    // and packed its 256 entries into one run, which every miss then walked
    // to its end. At most half full and hashed evenly, a probe stays a few
    // slots long.
    var cache = SelectorQueryCache.init(testing.allocator);
    defer cache.deinit();
    var buffer: [48]u8 = undefined;
    for (0..4000) |i| _ = try cache.getOrParse(try std.fmt.bufPrint(&buffer, "[data-testid=\"card-{d}\"]", .{i}));
    try testing.expectEqual(SelectorQueryCache.max_entries, cache.count());
    try testing.expect(cache.stats().evictions >= 4000 - SelectorQueryCache.max_entries);
    try testing.expect(cache.stats().max_probe <= 32);
}

test "SelectorQueryCache past its bound keeps the texts with the larger hashes: a cycle longer than it still hits" {
    // [ruling match1-16]: the hit counts of the smallest-hash eviction,
    // from lane match1's model of the policy (the kept set alone decides a
    // hit; the table's layout does not), pinned so a policy change shows
    // here. A cycle of more texts than the cache keeps is the case an
    // eviction policy decides: least recently used hits none of either
    // cycle, and evicting from a cursor that walks the slots hit none of
    // the 1,700 and 69% of the 300.
    const Cycle = struct { distinct: usize, step: usize, hits: usize, misses: usize };
    const cycles = [_]Cycle{
        // A page that makes one selector per item ('[data-testid="card-' +
        // i + '"]') and visits 1,700 items in a stride: 13.8% hits.
        .{ .distinct = 1700, .step = 37, .hits = 2760, .misses = 17240 },
        // 300 selectors asked in turn, over the 256 kept: 83.7% hits.
        .{ .distinct = 300, .step = 1, .hits = 16746, .misses = 3254 },
    };
    for (cycles) |cycle| {
        var cache = SelectorQueryCache.init(testing.allocator);
        defer cache.deinit();
        var buffer: [48]u8 = undefined;
        for (0..20000) |i| {
            const n = (i * cycle.step) % cycle.distinct;
            const text = if (cycle.distinct == 1700)
                try std.fmt.bufPrint(&buffer, "[data-testid=\"card-{d}\"]", .{n})
            else
                try std.fmt.bufPrint(&buffer, "#n-{d} .leaf", .{n});
            _ = try cache.getOrParse(text);
        }
        const stats = cache.stats();
        try testing.expectEqual(cycle.hits, stats.hits);
        try testing.expectEqual(cycle.misses, stats.misses);
        try testing.expectEqual(@as(usize, 0), stats.recent_hits);
        try testing.expectEqual(cycle.misses - SelectorQueryCache.max_entries, stats.evictions);
        try testing.expect(stats.max_probe <= 32);
    }
}

test "SelectorQueryCache never answers from an entry it evicted" {
    var cache = SelectorQueryCache.init(testing.allocator);
    defer cache.deinit();
    var buffer: [32]u8 = undefined;
    for (0..SelectorQueryCache.max_entries) |i| _ = try cache.getOrParse(try std.fmt.bufPrint(&buffer, ".c{d}", .{i}));
    for (0..SelectorQueryCache.max_entries) |i| {
        // The recent entry is one the cache keeps, whatever went.
        const recent = try std.fmt.bufPrint(&buffer, ".c{d}", .{i});
        _ = try cache.getOrParse(recent);
        var other: [32]u8 = undefined;
        _ = try cache.getOrParse(try std.fmt.bufPrint(&other, ".n{d}", .{i}));
        if (cache.recentText()) |text| try testing.expect(cache.contains(text));
        const list = try cache.getOrParse(recent);
        try testing.expectEqualStrings(recent[1..], list.selectors[0].compound.simple_selectors[0].Class.class_name);
    }
    try testing.expectEqual(SelectorQueryCache.max_entries, cache.count());
    try testing.expect(cache.stats().evictions >= SelectorQueryCache.max_entries);
}

test "NthIndexCache - basic operations" {
    const allocator = testing.allocator;
    var cache = NthIndexCache.init(allocator);
    defer cache.deinit();

    // Verify empty cache
    try testing.expect(cache.nth_child.count() == 0);
}

test "HasSelectorCache - basic operations" {
    const allocator = testing.allocator;
    var cache = HasSelectorCache.init(allocator);
    defer cache.deinit();

    try testing.expectEqual(@as(usize, 0), cache.count());
    try testing.expect(cache.get(0x12345678, 0xABCD) == null);

    cache.put(0x12345678, 0xABCD, .matches);
    try testing.expectEqual(@as(usize, 1), cache.count());
    try testing.expectEqual(HasSelectorCache.HasResult.matches, cache.get(0x12345678, 0xABCD).?);

    cache.put(0x12345678, 0xABCD, .fails);
    try testing.expectEqual(HasSelectorCache.HasResult.fails, cache.get(0x12345678, 0xABCD).?);

    cache.clear();
    try testing.expectEqual(@as(usize, 0), cache.count());
}
