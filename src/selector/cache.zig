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
//! - `SelectorQueryCache` - a document's parsed selectors by their text (WebKit's bound, Blink's eviction)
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
const hot = invariant.hot;
const debug_checks = @import("builtin").mode == .debug;
const SelectorList = parser.SelectorList;
const Answer = @import("answer.zig").Answer;
const Shared = @import("answer.zig").Shared;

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
/// - At most `max_entries`.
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
    /// What a caller that keeps an entry beside its text checks before it
    /// reads the entry again (dom.CallText): no other cache of the
    /// Browser ever has this number, and the cache draws a new one when it
    /// frees an entry. `no_stamp`, which no text has, with no `stamps` to draw from:
    /// nobody may keep an entry then.
    stamp: u64 = no_stamp,
    stamps: ?*Stamps = null,
    /// The entries whose answers were asked for again and hold their arrays (`hold`), and the words of these.
    held: std.ArrayListUnmanaged(*Entry) = .empty,
    held_words: usize = 0,
    /// Debug builds: what the lookups did (`stats`); nothing in a release
    /// build.
    counts: if (debug_checks) Stats else void = if (debug_checks) .{} else {},

    /// The selectors a document keeps parsed (GitHub #689). Blink keeps 256
    /// a document (kMaximumSelectorQueryCacheSize), WebKit 512
    /// (SelectorQuery.cpp, SelectorQueryCache::add), and Gecko has no
    /// count: one cache a process, whose entries go after a few seconds
    /// unused (nsINode.cpp, SelectorCache). 512 here: a page that asks 300
    /// texts in turn parsed one ask in six again at 256, and each once at
    /// 512; a count, unlike an age, makes the same page do the same work
    /// every time. It costs memory, and only in a document that asks more
    /// than 256 different selectors.
    pub const max_entries: usize = 512;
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

    /// The last stamp an agent gave (dom.agent_hosts.stampsOf): this module knows no agent.
    pub const Stamps = u64;
    pub const no_stamp: u64 = std.math.maxInt(u64);

    fn draw(stamps: *Stamps) u64 {
        stamps.* += 1;
        return stamps.*;
    }

    pub fn init(allocator: Allocator) SelectorQueryCache {
        return .{ .allocator = allocator };
    }

    /// `init` for a cache whose callers may keep an entry beside its text,
    /// checked by `stamp`. `stamps` outlives the cache's queries.
    pub fn initStamped(allocator: Allocator, stamps: ?*Stamps) SelectorQueryCache {
        return .{ .allocator = allocator, .stamps = stamps, .stamp = if (stamps) |own| draw(own) else no_stamp };
    }

    pub fn deinit(self: *SelectorQueryCache) void {
        for (self.slots) |slot| if (slot.entry) |entry| self.destroyEntry(entry);
        self.allocator.free(self.slots);
        self.slots = &.{};
        self.by_hash.deinit(self.allocator);
        self.by_hash = .empty;
        invariant.assert(self.held.items.len == 0 and self.held_words == 0, @src());
        self.held.clearAndFree(self.allocator);
        self.len = 0;
        self.recent = null;
    }

    /// The answer of `entry` is `answer` from now on, until the array that it may have goes.
    pub fn remember(self: *SelectorQueryCache, entry: *Entry, answer: Answer) void {
        self.forget(entry);
        entry.plan.answer = answer;
        if (answer.isShared()) Shared.answers(answer.found.shared, &entry.plan.answer);
    }

    /// `entry` has no answer from now on.
    fn forget(self: *SelectorQueryCache, entry: *Entry) callconv(hot) void {
        const answer = &entry.plan.answer;
        if (answer.held_at != Answer.not_held) self.letGo(entry);
        if (answer.stamp != 0 and answer.isShared()) Shared.answers(answer.found.shared, null);
        answer.stamp = 0;
    }

    /// The answer of `entry`, which has an array, was given again: it holds that from now on, whatever becomes of the lists. The arrays of
    /// all that do take `most_words` or fewer: none is held before they would take more.
    pub fn hold(self: *SelectorQueryCache, entry: *Entry, most_words: usize) void {
        const answer = &entry.plan.answer;
        invariant.assert(answer.stamp != 0 and answer.isShared() and answer.held_at == Answer.not_held, @src());
        const words = Shared.wordsOf(answer.found.shared);
        if (words > most_words) return;
        if (self.held_words + words > most_words) self.letAllGo();
        self.held.append(self.allocator, entry) catch return;
        Shared.hold(answer.found.shared);
        answer.held_at = @intCast(self.held.items.len - 1);
        self.held_words += words;
    }

    /// The answer of `entry` holds its array no more, which goes with the last list of it: now, where there is none.
    fn letGo(self: *SelectorQueryCache, entry: *Entry) void {
        const answer = &entry.plan.answer;
        const at = answer.held_at;
        invariant.assert(self.held.items[at] == entry, @src());
        _ = self.held.swapRemove(at);
        if (at < self.held.items.len) self.held.items[at].plan.answer.held_at = at;
        answer.held_at = Answer.not_held;
        answer.asked = false;
        self.held_words -= Shared.wordsOf(answer.found.shared);
        Shared.letGo(answer.found.shared, self.allocator);
    }

    /// No answer holds its array: the page rests.
    pub fn letAllGo(self: *SelectorQueryCache) void {
        while (self.held.items.len != 0) self.letGo(self.held.items[self.held.items.len - 1]);
        self.held.clearAndFree(self.allocator);
    }

    /// A collection is over: an answer that nobody has asked for since the last one lets its array go, and so does one that `stands` says
    /// is not of the document as it is.
    pub fn collectionOver(self: *SelectorQueryCache, document: anytype) void {
        var at = self.held.items.len;
        while (at > 0) {
            at -= 1;
            const entry = self.held.items[at];
            const answer = &entry.plan.answer;
            if (answer.asked and document.stands(answer)) answer.asked = false else self.letGo(entry);
        }
    }

    fn destroyEntry(self: *SelectorQueryCache, entry: *Entry) void {
        self.forget(entry);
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
    pub inline fn getOrParseEntry(self: *SelectorQueryCache, source: []const u8) parser.ParserError!*Entry {
        // The text the last call asked: its length, then its bytes - inline
        // in the caller, the rest out of line.
        if (self.recent) |entry| if (entry.source.len == source.len and sameBytes(entry.source, source)) {
            self.tally("recent_hits");
            return entry;
        };
        return self.lookupOrParse(source);
    }

    /// `getOrParseEntry` past the recent entry: the table, or a parse.
    fn lookupOrParse(self: *SelectorQueryCache, source: []const u8) parser.ParserError!*Entry {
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
    /// slot - packed the table: its low end emptied, and its then 256 entries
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
        if (self.stamps) |stamps| self.stamp = draw(stamps);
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

    /// Debug: `entry`, kept by a caller beside `source`, is the one the
    /// table has for it.
    pub fn checkKept(self: *SelectorQueryCache, entry: *const Entry, source: []const u8) void {
        if (self.find(source, hashOf(source)) != entry) invariant.fail(@src(), "a selector's parse kept beside its text is not its document's");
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
    /// What narrows its candidates.
    narrowing: Narrowing,
    /// A querySelector of this text last walked no more than a few elements
    /// (dom.selector_matching `Asked.cheap`): the next one walks as many
    /// before it looks for a list. Never part of an answer. A wrong guess
    /// costs that walk of a few elements, once: it is unset, and set again
    /// only by another such query.
    ends_early: bool = false,
    /// How many more querySelectorAll calls of this text below an element look
    /// for a list at once, since one of them met more than a few elements: none,
    /// and it looks through a few first, which most often are all.
    many_below: u8 = 0,
    /// Whether what the list matches is another only when the tree or an
    /// attribute is: what was found stands as long as the document's version
    /// does (`asksTheTree`).
    lasts: bool,
    /// What was found last for this text (dom.selector_matching `remember`).
    answer: Answer = .{},

    pub fn of(list: *const SelectorList, source: []const u8) QueryPlan {
        const fast = FastPath.of(list);
        return .{
            .fast = fast,
            .keeps_has = list.keepsHasResults(),
            .attribute_operands = std.mem.indexOfScalar(u8, source, '[') != null,
            .narrowing = .of(list, fast),
            .lasts = asksTheTree(list),
        };
    }

    /// Whether every part of `list` asks for names, attributes and places in
    /// the tree. A pseudo-class that is not named here can be true or untrue
    /// of an element with no change of those: checked, focused, the target, a
    /// date that is in range today.
    fn asksTheTree(list: *const SelectorList) bool {
        for (list.selectors) |*complex| {
            if (!compoundAsksTheTree(&complex.compound)) return false;
            for (complex.combinators) |*pair| if (!compoundAsksTheTree(&pair.compound)) return false;
        }
        return true;
    }

    fn compoundAsksTheTree(compound: *const parser.CompoundSelector) bool {
        for (compound.simple_selectors) |*simple| switch (simple.*) {
            .Universal, .Type, .Class, .Id, .Attribute, .NamespaceURI, .NamespacedAttribute => {},
            .Nesting, .PseudoElement => return false,
            .PseudoClass => |*pseudo| switch (pseudo.kind) {
                .FirstChild, .LastChild, .OnlyChild, .FirstOfType, .LastOfType, .OnlyOfType, .Empty, .Root, .Scope => {},
                .NthChild, .NthLastChild, .NthOfType, .NthLastOfType => |nth| if (nth.of) |of_list| if (!asksTheTree(of_list)) return false,
                .Not, .Is, .Where, .Has => |inner| if (!asksTheTree(inner)) return false,
                else => return false,
            },
        };
        return true;
    }
};

/// Where a DOM query of a parsed list can find its candidates without
/// walking its scope (dom.selector_matching: `forEachById`,
/// `forEachByIndex`, `forEachByTagOrRoots`): what its compounds name, read
/// once per parse (lane sel667 round 5, GitHub #743). Read at every call it
/// was about 120 instructions of a querySelector that ends at the first
/// elements it meets.
pub const Narrowing = struct {
    /// The ID of the compound nearest the subject that has one. (A query of a
    /// quirks mode document does not ask: IDs match ASCII case-insensitively
    /// there, and a map finds one as it is written.)
    id: ?[]const u8 = null,
    /// `id` is the subject compound's own.
    id_subject: bool = false,
    /// The combinator right of `id`'s compound is a sibling combinator.
    id_sibling: bool = false,
    /// `id`'s compound is the subject's own neighbour, left of a descendant
    /// or child combinator (`complex.combinators[0]`): where one element has
    /// the ID, that element decides every combinator for every candidate.
    id_above: bool = false,
    /// With `id_above`: the ID selector is all there is left of the
    /// subject, so the element decides them by having the ID.
    id_alone: bool = false,
    /// With `id_above`: how a candidate is tested once its combinators are
    /// decided, by its own compound.
    below_id: FastPath = .none,
    /// The subject compound has a requirement a document's query index lists
    /// (`listed`).
    subject: bool = false,
    /// The subject is a type selector in any namespace, written in
    /// lowercase, and the index lists nothing else of it: its candidates are
    /// the elements of `fast`'s name. With upper case an HTML element
    /// compares another name than the rest.
    tag: bool = false,
    /// The compound nearest the subject, left of a descendant or child
    /// combinator with no sibling combinator between it and the subject,
    /// that has such a requirement: an ancestor of every match has it. A
    /// compound left of a sibling combinator matches an element beside the
    /// match's ancestor, not above it.
    root: ?*const parser.CompoundSelector = null,

    /// The name of the elements that are a query's candidates (`tag`).
    pub inline fn tagOf(self: *const Narrowing, fast: FastPath) ?[]const u8 {
        if (!self.tag) return null;
        return switch (fast) {
            .tag => |tag| tag.name,
            .filtered => |filter| switch (filter) {
                .tag => |tag| tag.name,
                .class, .id => null,
            },
            else => null,
        };
    }

    pub fn of(list: *const SelectorList, fast: FastPath) Narrowing {
        var out: Narrowing = .{};
        if (list.selectors.len != 1) return out;
        const complex = &list.selectors[0];
        if (complex.is_relative) return out;
        out.subject = listed(&complex.compound);
        out.tag = !out.subject and switch (fast) {
            .tag => |tag| tag.name.ptr == tag.lower_name.ptr,
            .filtered => |filter| switch (filter) {
                .tag => |tag| tag.name.ptr == tag.lower_name.ptr,
                .class, .id => false,
            },
            else => false,
        };
        // Each pair's combinator is the one right of its compound.
        for (complex.combinators) |*pair| {
            switch (pair.combinator) {
                .Descendant, .Child => {},
                .NextSibling, .SubsequentSibling => break,
            }
            if (!listed(&pair.compound)) continue;
            out.root = &pair.compound;
            break;
        }
        out.id = idIn(&complex.compound);
        out.id_subject = out.id != null;
        if (!out.id_subject) for (complex.combinators, 0..) |*pair, index| {
            out.id = idIn(&pair.compound) orelse continue;
            out.id_sibling = pair.combinator == .NextSibling or pair.combinator == .SubsequentSibling;
            out.id_above = index == 0 and !out.id_sibling;
            out.id_alone = out.id_above and complex.combinators.len == 1 and pair.compound.simple_selectors.len == 1;
            if (out.id_above) out.below_id = .ofCompound(&complex.compound);
            break;
        };
        return out;
    }

    /// Whether the compound has a requirement a query index lists: a class,
    /// an attribute in no namespace, or one of those in the S of an
    /// `:nth-child(An+B of S)`.
    pub fn listed(compound: *const parser.CompoundSelector) bool {
        for (compound.simple_selectors) |*simple| switch (simple.*) {
            .Class => return true,
            .Attribute => |attribute| if (attribute.namespace == .none) return true,
            .PseudoClass => |*pseudo| if (nthOf(pseudo)) |s| if (listed(s)) return true,
            else => {},
        };
        return false;
    }

    /// The compound S of an `:nth-child(An+B of S)` or its `last` form,
    /// which every element the pseudo-class matches matches too; null for
    /// anything else, and for a list or a selector with a combinator.
    pub fn nthOf(pseudo: *const parser.PseudoClassSelector) ?*const parser.CompoundSelector {
        const s = switch (pseudo.kind) {
            .NthChild, .NthLastChild => |pattern| pattern.of orelse return null,
            else => return null,
        };
        if (s.selectors.len != 1) return null;
        const complex = &s.selectors[0];
        return if (complex.is_relative or complex.combinators.len != 0) null else &complex.compound;
    }

    /// The compound's own ID selector (not one inside a pseudo-class's
    /// argument): every element the compound matches has that ID.
    fn idIn(compound: *const parser.CompoundSelector) ?[]const u8 {
        for (compound.simple_selectors) |*simple| switch (simple.*) {
            .Id => |id| return id.id,
            else => {},
        };
        return null;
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
        if (complex.combinators.len == 0) return ofCompound(&complex.compound);
        return if (SubjectFilter.of(&complex.compound)) |filter| .{ .filtered = filter } else .none;
    }

    /// How an element is tested against `compound` alone.
    pub fn ofCompound(compound: *const parser.CompoundSelector) FastPath {
        if (compound.simple_selectors.len == 1 and !compound.active_hover_quirk) {
            const first = &compound.simple_selectors[0];
            switch (first.*) {
                .Universal => |universal| if (universal.namespace == .any) return .all,
                .Type => |t| if (t.namespace == .any) return .{ .tag = .{ .name = t.tag_name, .lower_name = t.lower_name } },
                .Class => |*c| return .{ .class = c },
                .Id => |id| return .{ .id = id.id },
                .Attribute => |attribute| return .{ .attribute = attribute },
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

test "Narrowing reads what a query's candidates can be found by" {
    // The same in both modes of a document: the index of one in quirks mode
    // lists the lower case of its classes, and its IDs are not asked for.
    const Wanted = struct {
        id: ?[]const u8 = null,
        id_subject: bool = false,
        id_sibling: bool = false,
        subject: bool = false,
        /// The name of `tagOf`.
        tag: ?[]const u8 = null,
        /// The place of `root` among the combinators.
        root: ?usize = null,
    };
    const cases = [_]struct { text: []const u8, wanted: Wanted }{
        .{ .text = "*", .wanted = .{} },
        .{ .text = "li", .wanted = .{ .tag = "li" } },
        .{ .text = "li:first-child", .wanted = .{ .tag = "li" } },
        // An HTML element compares the lowercase name, any other this one.
        .{ .text = "LI", .wanted = .{} },
        .{ .text = "Li:not(.a)", .wanted = .{} },
        // A list's selectors share no candidates.
        .{ .text = "li, .a", .wanted = .{} },
        .{ .text = ".a", .wanted = .{ .subject = true } },
        .{ .text = "li.a", .wanted = .{ .subject = true } },
        .{ .text = "[k]", .wanted = .{ .subject = true } },
        .{ .text = "li[k='v']", .wanted = .{ .subject = true } },
        .{ .text = "li:nth-child(2 of .a)", .wanted = .{ .subject = true } },
        .{ .text = "li:nth-last-child(odd of [k])", .wanted = .{ .subject = true } },
        .{ .text = "li:nth-child(2 of .a, .b)", .wanted = .{ .tag = "li" } },
        .{ .text = "li:nth-child(2 of .a > .b)", .wanted = .{ .tag = "li" } },
        // `:is()` and `:not()` may match by another branch.
        .{ .text = "li:is(.a)", .wanted = .{ .tag = "li" } },
        .{ .text = ".a li", .wanted = .{ .tag = "li", .root = 0 } },
        .{ .text = "[k] > ul li", .wanted = .{ .tag = "li", .root = 1 } },
        .{ .text = ".a .b", .wanted = .{ .subject = true, .root = 0 } },
        .{ .text = ".a > ul > li", .wanted = .{ .tag = "li", .root = 1 } },
        .{ .text = "[k] .a li", .wanted = .{ .tag = "li", .root = 0 } },
        // Left of a sibling combinator: beside an ancestor, not above.
        .{ .text = ".a + li", .wanted = .{ .tag = "li" } },
        .{ .text = ".a ~ ul li", .wanted = .{ .tag = "li" } },
        .{ .text = ".a ul ~ .b li", .wanted = .{ .tag = "li", .root = 0 } },
        .{ .text = "#x", .wanted = .{ .id = "x", .id_subject = true } },
        .{ .text = "li#x.a", .wanted = .{ .id = "x", .id_subject = true, .subject = true } },
        .{ .text = "#x li", .wanted = .{ .id = "x", .tag = "li" } },
        .{ .text = "#y .a + #x ~ li", .wanted = .{ .id = "x", .id_sibling = true, .tag = "li" } },
        .{ .text = "#y #x > li", .wanted = .{ .id = "x", .tag = "li" } },
        .{ .text = "li:not(#x)", .wanted = .{ .tag = "li" } },
    };
    for (cases) |case| {
        errdefer std.log.err("{s}", .{case.text});
        var list = try parser.parseSelectorList(testing.allocator, case.text);
        defer list.deinit();
        const fast = FastPath.of(&list);
        const wanted = case.wanted;
        const got = Narrowing.of(&list, fast);
        try testing.expectEqualDeep(wanted.id, got.id);
        try testing.expectEqual(wanted.id_subject, got.id_subject);
        try testing.expectEqual(wanted.id_sibling, got.id_sibling);
        try testing.expectEqual(wanted.subject, got.subject);
        try testing.expectEqualDeep(wanted.tag, got.tagOf(fast));
        const root: ?*const parser.CompoundSelector = if (wanted.root) |i| &list.selectors[0].combinators[i].compound else null;
        try testing.expectEqual(root, got.root);
    }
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

test "SelectorQueryCache keeps at most 512, one evicted per new text past it" {
    var cache = SelectorQueryCache.init(testing.allocator);
    defer cache.deinit();
    var buffer: [32]u8 = undefined;
    for (0..512) |i| _ = try cache.getOrParse(try std.fmt.bufPrint(&buffer, ".c{d}", .{i}));
    try testing.expectEqual(@as(usize, 512), cache.count());
    try testing.expectEqual(@as(usize, 0), cache.stats().evictions);
    for (512..600) |i| _ = try cache.getOrParse(try std.fmt.bufPrint(&buffer, ".c{d}", .{i}));
    try testing.expectEqual(@as(usize, 512), cache.count());
    try testing.expectEqual(@as(usize, 88), cache.stats().evictions);
    // The newest is always kept.
    try testing.expect(cache.contains(".c599"));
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

test "SelectorQueryCache keeps as many texts as its bound whose hashes share one home slot, finds each, and never probes past its slots" {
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
    // and packed its entries into one run, which every miss then walked
    // to its end. At most half full and hashed evenly, a probe stays a few
    // slots long: 2.6 in the mean here, 38 the longest. In theory the longest
    // run of a half-full table of 1,024 slots is about 36 (its slots'
    // logarithm over a - 1 - ln a, a = 1/2). A packed one is all 512.
    var cache = SelectorQueryCache.init(testing.allocator);
    defer cache.deinit();
    var buffer: [48]u8 = undefined;
    for (0..4000) |i| _ = try cache.getOrParse(try std.fmt.bufPrint(&buffer, "[data-testid=\"card-{d}\"]", .{i}));
    try testing.expectEqual(SelectorQueryCache.max_entries, cache.count());
    try testing.expect(cache.stats().evictions >= 4000 - SelectorQueryCache.max_entries);
    try testing.expect(cache.stats().max_probe <= 64);
}

test "SelectorQueryCache past its bound keeps the texts with the larger hashes: a cycle longer than it still hits" {
    // [ruling match1-16]: the hit counts of the smallest-hash eviction,
    // from lane match1's model of the policy (the kept set alone decides a
    // hit; the table's layout does not), pinned so a policy change shows
    // here (GitHub #689: the same model at 512 kept; at 256 it answers the
    // counts this test pinned then). A cycle of more texts than the cache
    // keeps is the case an eviction policy decides: least recently used
    // hits none of either cycle past the bound.
    const Cycle = struct { distinct: usize, step: usize, hits: usize, misses: usize };
    const cycles = [_]Cycle{
        // A page that makes one selector per item ('[data-testid="card-' +
        // i + '"]') and visits 1,700 items in a stride: 27.6% hits.
        .{ .distinct = 1700, .step = 37, .hits = 5516, .misses = 14484 },
        // 600 selectors asked in turn, over the 512 kept: 82.6% hits.
        .{ .distinct = 600, .step = 1, .hits = 16522, .misses = 3478 },
        // 300 asked in turn, all kept: each parsed once (GitHub #689: at
        // Blink's 256 kept, a page that cycles through 300 parsed one ask
        // in six again).
        .{ .distinct = 300, .step = 1, .hits = 19700, .misses = 300 },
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
        try testing.expectEqual(cycle.misses -| SelectorQueryCache.max_entries, stats.evictions);
        try testing.expect(stats.max_probe <= 64);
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
