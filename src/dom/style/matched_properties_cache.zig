//! A Document's matched-properties cache: computed styles kept by the
//! declarations that matched their element, so that the next element the
//! same declarations match - under a parent with the same inherited values -
//! takes the kept style instead of running the cascade, and elements the
//! cascade still runs for share the groups of values it wrote. Two things
//! are gained: a hit applies no declaration, and equal styles hold the same
//! groups of values, which saves memory.
//!
//! A hit (lane style1 b2) is of the whole style: `find` answers an entry whose
//! - matched declarations are the element's, block by block, each with the
//!   same cascade Source - but for the tree that a rule is of, unless the
//!   cascade found something by it (Dependencies.tree_scope; "Trees" below) -
//!   (rules are compared by their block's address:
//!   it is stable for the engine generation the cache was filled
//!   under, and every change to sheets, rules, media, environment variables,
//!   registrations or page color schemes moves the generation and clears the
//!   cache). A block of the element's own - its style attribute's, its
//!   presentational hints' (Source.per_element) - is compared by CONTENT
//!   with the entry's snapshot of the one it was made with
//!   (DeclarationBlock.interchangeable): its owner rewrites it in place and
//!   its address passes to the next element (lane style1 b5);
//! - pseudo-element is the element's;
//! - Context scalars (the root's metrics, the viewport, the color schemes,
//!   the registrations) are the element's;
//! - parent corresponds: the same inherited values (the custom property
//!   record by its address), the same of what the adjustments of a computed
//!   value read of a parent (justify-items, the blockifying display, the box
//!   context, the base appearance), and - when the cascade inherited a
//!   non-inherited value explicitly - the same non-inherited values;
//! - cascade read no input of the element's own (css.cascade.Dependencies:
//!   attr(), tree counts, random(), container, system fonts, font metrics).
//! A hit's style is the entry's itself, adjusted already: one more holder of
//! the one object. A copy for each element, and the end of it, were a fifth
//! of what an element that hits costs (GitHub #1086).
//!
//! A miss runs the cascade; `add` then shares every group and custom
//! property record the new style holds alone whose values equal an entry's
//! of the same key (ComputedStyle.adoptEqualGroups and adoptEqualCustom,
//! lanes style1 b1 and b3) and keeps the style while the key has room. So
//! equal elements hold the same objects, as a hit's would.
//!
//! The key (`keyOf`) is only where to look: each matched block - a rule's by
//! address, an element's own by its content hash (DeclarationBlock.
//! contentHash) - with its
//! Source, the pseudo-element, and the parent's custom property record and
//! inherited groups by address. A collision or a reused address costs a
//! compare, never a value.
//!
//! Holds and the steps that end them (lesson architecture-a-browsers-strong-
//! hold-comes-with-the-step-that-ends-it). Each entry is a holder of its
//! style (ComputedStyle.keep) - whoever writes into a style that is held by
//! another too writes into a copy (ComputedStyle.writable), so what an entry
//! has stays as it was made - and, when it can serve a hit, of its parent's
//! style (so a group address it compares cannot be freed and reused); it has
//! a copy of its matched list and a snapshot of each own block in it (each
//! declaration's value retained: the owner's later writes change nothing the
//! entry holds). Released, entry and all:
//! 1. every entry when the engine's generation moves: what it was made of
//!    may say something else then;
//! 2. what was used longest ago, when there are more entries than there is room for (`prune`) or than
//!    a key has places for (`makePlace`);
//! 3. everything, with the Document's style engine (StyleEngine.deinit).
//! The entries hold values, never a node, a realm or a live declaration block.
//!
//! Room (GitHub #1086). Held to one size at every
//! `add`, a page of some hundred elements that goes back and forth between two states -
//! a theme, a menu that opens - had no style of the one left when it came back
//! to it, and ran each cascade again at each change. So `limit` is the room that a
//! cache begins with, and a prune that finds that what the ones before it let go of
//! was asked for again (`gone`) doubles the room instead, up to `most`, and one
//! that finds that nothing was halves it, down to `limit`. A page whose styles
//! are all new at every frame - a custom property of its root's that they read -
//! asks for none again, and stays at `limit`.
//!
//! What was let go of is known by its `traceOf`, not by its key, in which the
//! parent's record and groups are by address: such a page's records end one
//! after another, and the next has the address of one before it. Two elements
//! and a custom property that moved had room for 8,000 styles so, ten megabytes.
//! And where a style is computed again, its groups have other addresses, and what is
//! below it other keys: a trace has the rules, and a number for each group by the
//! rules and the parent that it was made of (`numberOwn`), which are the same then.
//! And the room is for `states` states of what the page asks for at once, not
//! more (`widest`): a page of two elements that goes through 2,000 values again
//! and again has them computed again.
//!
//! The root's own style is kept as any other, and those of its last states (`root_states`)
//! by every prune: whatever is below it is looked for by the addresses of what it inherits, so
//! with a new style of the root's all of it was new. A theme that is a class of the root's, over some hundred
//! styles, had each of them computed at every change, and no more room for it, as none was known
//! again. (A cascade sets nothing but its style, the root's too: a hit leaves nothing undone.)
//!
//! Admission (lane style1 b5; design 3.6 item 9). A rule's block is one
//! object for every element it matches; an own block's content may be held
//! by one element only (a style attribute that positions one row). Kept, such
//! a style costs an entry and its share of a prune, and serves no hit. Every
//! resolution is kept as it comes until a
//! prune shows that the page's own blocks do not repeat: with at least
//! `own_evidence` own-block entries in the cache, fewer than one in
//! `own_served_share` having answered a lookup (`weigh`). From that prune
//! to the next, a resolution with an own block whose content key has no
//! entry gets one on that key's second sighting (`admits`: the
//! cache-on-second-hit rule of a bounded cache; TinyLFU's doorkeeper). The
//! evidence is what the entries did, not how many there are: a rule tied to
//! the entry count either applied to a page whose cache is never full (the
//! AG Grid page: 7,987 of 1,188,349 hits lost) or gave the places each
//! prune freed to the next unique blocks. It decides which
//! entries exist, never what a hit holds.
//!
//! Trees (GitHub #1086). The instances of a component have the same rules, each
//! in a shadow tree of its own, and a Source says which tree. That was in the key,
//! so no two instances shared a style: each element of each was a cascade, one with
//! no rule but the user agent's too. What a cascade makes of a block differs with
//! the tree only where a name is found from it: the key leaves it out, and a style
//! whose cascade found one by its tree is kept, and looked up, under a key with
//! the trees in it (`ofTrees`).
//!
//! One per Document's StyleEngine, used on its Browser's window-agent thread
//! only, as the groups it holds are (css/computed_style.zig, "Storage").

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const css = @import("css");
const hot = @import("invariant").hot;

const ComputedStyle = css.computed_style.ComputedStyle;
const Matched = css.cascade.Matched;
const Longhand = css.properties.Longhand;

/// The pseudo-elements whose styles may serve a hit: none, ::before,
/// ::after, ::marker. Every other one (highlights, arguments) is resolved
/// every time: a highlight's style is made of its element's too, and an
/// argument is no part of the key.
pub const Pseudo = enum(u8) {
    none,
    before,
    after,
    marker,

    pub fn of(pseudo: ?[]const u8) ?Pseudo {
        const name = pseudo orelse return .none;
        inline for (.{ .before, .after, .marker }) |p| if (std.mem.eql(u8, name, @tagName(p))) return p;
        return null;
    }
};

/// The Context scalars a cascade reads that no parent carries.
pub const Inputs = struct {
    root_font_size: f64 = 16,
    root_line_height: ?f64 = null,
    root_vertical: bool = false,
    root_upright: bool = false,
    viewport_width: f64 = 1024,
    viewport_height: f64 = 768,
    page_color_scheme: css.color_scheme.Scheme = .light,
    preferred_color_scheme: css.color_scheme.Scheme = .light,
    forced_colors: bool = false,
    /// What `inherit` takes of a property that is not inherited by itself is not the parent's in one.
    slot: css.cascade.Slot = .none,
    /// An element in the top layer is made another by the same rules (Position 4 §3.1).
    top_layer: bool = false,
    registered: ?*const css.registered_properties.Snapshot = null,

    pub fn of(ctx: css.cascade.Context) Inputs {
        return .{
            .root_font_size = ctx.root_font_size,
            .root_line_height = ctx.root_line_height,
            .root_vertical = ctx.root_vertical,
            .root_upright = ctx.root_upright,
            .viewport_width = ctx.viewport_width,
            .viewport_height = ctx.viewport_height,
            .page_color_scheme = ctx.page_color_scheme,
            .preferred_color_scheme = ctx.preferred_color_scheme,
            .forced_colors = if (ctx.media_values) |mv| mv.forced_colors else false,
            .slot = ctx.slot,
            .top_layer = ctx.top_layer,
            .registered = ctx.registered,
        };
    }

    fn bits(x: f64) u64 {
        return @bitCast(x);
    }

    pub fn eql(a: Inputs, b: Inputs) bool {
        if (bits(a.root_font_size) != bits(b.root_font_size) or bits(a.viewport_width) != bits(b.viewport_width) or
            bits(a.viewport_height) != bits(b.viewport_height)) return false;
        if ((a.root_line_height == null) != (b.root_line_height == null)) return false;
        if (a.root_line_height) |x| if (bits(x) != bits(b.root_line_height.?)) return false;
        return a.root_vertical == b.root_vertical and a.root_upright == b.root_upright and
            a.page_color_scheme == b.page_color_scheme and a.preferred_color_scheme == b.preferred_color_scheme and
            a.forced_colors == b.forced_colors and a.slot == b.slot and a.top_layer == b.top_layer and a.registered == b.registered;
    }
};

/// One resolution, as the cache sees it.
pub const Lookup = struct {
    key: u64,
    /// The key of the declarations alone, by which the lookup is known when its entry is gone
    /// (`traceOf`); 0: `key` is.
    rules: u64 = 0,
    /// For a resolution that matched a block of the element's own: its key
    /// without that block's content (`shapeOf`), where `add` also adopts
    /// and keeps an adoption-only entry, so elements whose own blocks
    /// differ still share equal groups and records (b3's convergence) and
    /// their children still find one key. Set, it also marks the resolution
    /// as one with an own block for admission (`admits`).
    shape: ?u64 = null,
    generation: u64,
    /// The document's tree version, which every change of it moves: the lookups at
    /// one are what the page asks for at once.
    version: u64 = 0,
    matched: []const Matched = &.{},
    pseudo: Pseudo = .none,
    /// The flat-tree parent's style; null for the root.
    parent: ?*const ComputedStyle = null,
    inputs: Inputs = .{},
    /// The style that the element had: what `add` shares first with the new one.
    last: ?*const ComputedStyle = null,
};

pub const MatchedPropertiesCache = struct {
    allocator: Allocator,
    /// An array hash map: buckets come and go with the cache's keys, and an
    /// array map removes without tombstones (tools/lint_tombstones.zig).
    buckets: std.AutoArrayHashMapUnmanaged(u64, Bucket) = .empty,
    /// Entries across every bucket.
    entries: u32 = 0,
    /// Counts the uses of entries (`tick`): it may wrap, which only lets the
    /// wrong entry go, never shares a wrong value.
    clock: u32 = 0,
    /// The engine generation the entries were made under.
    generation: u64 = 0,
    /// Lookups answered and not (counters for tests and measurements).
    hits: u32 = 0,
    misses: u32 = 0,
    /// The styles made of an entry's by computing a style attribute over it
    /// (engine.zig, `styleOver`; a counter for tests).
    over: u32 = 0,
    /// Full correspondences `find` ran (`corresponds`), and values `add`'s
    /// adoption compared (counters for tests and measurements).
    correspondences: u32 = 0,
    adoption_compares: u32 = 0,
    /// Where each group last compared unequal in an adoption scan
    /// (ComputedStyle.DifferenceHints).
    difference_hints: css.computed_style.DifferenceHints = @splat(0),
    /// The last prune found own-block entries serving no hit (`weigh`): an
    /// own block's content is kept from its second sighting (`admits`).
    second_sighting: bool = false,
    /// The content keys of own-block resolutions that were given no entry
    /// (`admits`), one tag per slot; held only while `second_sighting`.
    seen: ?*[seen_slots]u32 = null,
    /// How many entries are kept before a prune.
    room: u32 = limit,
    /// The traces of the entries that prunes released (`traceOf`), one tag per
    /// slot; made by the first prune.
    gone: ?*[gone_slots]u32 = null,
    /// The misses since the last prune whose trace is in `gone`.
    asked_again: u32 = 0,
    /// How many numbers `traceOf` gave out.
    numbers: u32 = 0,
    /// The lookups made while the document stood at `version` (Lookup.version):
    /// what the page asks for at once.
    asked: u32 = 0,
    version: u64 = 0,
    /// The most of them that there were since the last prune, and between the two
    /// before it.
    widest: [2]u32 = .{ 0, 0 },
    /// GH #426: the custom-property records cascades resolved, by what they
    /// read (css/custom_store_cache.zig), handed to every cascade of this
    /// cache's miss path with the generation its lookups carry.
    custom_store: css.custom_store_cache.StoreCache,
    /// GitHub #1043: which custom properties of their parents' the document's
    /// styles read (css/custom_reads.zig), for the same cascades. Not the
    /// cache's to clear: a style keeps its number when a build of the sheets
    /// leaves it as it is and lets the entries go.
    custom_reads: css.custom_reads.Sets,

    // The next three are from a count of December 30, 2026 (GitHub #2343), on 47 recorded public pages, each loaded and then used as a
    // person begins to (2.8 million lookups), on eight saved ones whose root changed its class and whose body was set anew
    // (0.9 million), and on seven of Speedometer's to-do lists (0.06 million). Lookups of 1,000 that found nothing, and the most
    // that the caches held for themselves, in MB for all pages together. A count made twice differs by 2 of 1,000 on the recorded
    // pages, and by less than 1 on the others.
    //
    // | room, entries a key, left by a prune | recorded  | saved    | to-do lists |
    // | 64, eight, half                      | 153, 27.8 | 55, 6.1  | 84, 2.5     |
    // | 128, eight, half                     | 131, 27.0 | 52, 6.5  | 80, 2.7     |
    // | 256, eight, half                     | 130, 27.1 | 51, 6.8  | 79, 3.0     |
    // | 512, eight, half                     | 124, 28.6 | 48, 7.3  | 79, 4.4     |
    // | 1,024, eight, half                   | 122, 31.8 | 38, 7.6  | 78, 4.3     |
    // | 512, eight, a quarter                | 130, 26.8 | 49, 7.3  | 78, 4.3     |
    // | 512, eight, nine tenths              | 124, 32.3 | 45, 7.2  | 79, 4.2     |
    // | 512, one, half                       | 186, 31.8 | 50, 7.2  | 79, 4.2     |
    // | 512, two, half                       | 149, 28.7 | 48, 7.3  | 79, 4.3     |
    // | 512, three, half                     | 141, 30.2 | 48, 7.3  | 79, 4.3     |
    // | 512, four, half                      | 126, 28.8 | 48, 7.3  | 79, 4.3     |
    // | 512, four, three quarters            | 129, 29.6 | 47, 7.2  | 79, 4.3     |
    // | 512, thirty-two, half                | 125, 26.9 | 48, 7.3  | 79, 4.3     |

    /// How many entries a key has at most: the fewest that lose nothing that the count can tell. Each key has the places for all of
    /// them, 24 bytes each, and of a hundred keys 96 have one entry. The one that was used longest ago makes place for one more
    /// (`makePlace`): where the new one is not kept instead, four a key lose 6 more lookups of 1,000, and eight none.
    pub const per_key = 4;
    /// The room that a cache begins with, in entries: with half of it the recorded pages and the saved ones lose more, and with twice as much
    /// the recorded ones gain nothing that the count can tell, for a tenth more memory. A page that goes to and fro between two
    /// states gets more by itself (`fitRoom`).
    pub const limit = 512;
    /// How many of `limit` entries a prune leaves: half of them, for more are worth nothing on the recorded pages, and a prune passes over all
    /// entries some seven times. So it looks at fourteen for each style that was made since the last one, beside that one's cascade.
    pub const prune_target = 256;
    /// The most room that there is ever, in entries.
    pub const most = 8000;
    /// Keys remembered of released entries. One that another key overwrote is
    /// not recognised.
    pub const gone_slots = 8192;
    /// The share of the misses between two prunes that must have been for
    /// released entries (one in this many) for the room to be doubled.
    pub const again_share = 4;
    /// The states of a page that there is room for at most: as many times what it
    /// asks for at once.
    pub const states = 4;
    /// The states of the root whose styles a prune leaves.
    const root_states = 4;
    /// Sightings remembered: about the cache's own size, so a content that
    /// comes again while an entry of it would still be held is recognised.
    pub const seen_slots = 256;
    /// Own-block entries a prune must find before it concludes anything
    /// about them, and the share of them that must have answered a lookup
    /// (one in this many) for first sightings to stay kept.
    pub const own_evidence = limit / 4;
    pub const own_served_share = 8;

    const Entry = struct {
        /// The style, which this entry keeps (ComputedStyle.keep).
        style: *ComputedStyle,
        last_used: u32,
        /// What a hit must correspond to; null for a style that serves none
        /// (its cascade read an input of its element's own, or its
        /// resolution was never cacheable): it is kept for adoption only.
        hit: ?*Correspondence = null,
    };

    /// The first of one piece of memory (`Room`): its lists are after it.
    const Correspondence = struct {
        /// The parent's style when the entry was made, kept; null for the root's own.
        parent: ?*ComputedStyle,
        /// The matched list, copied; an own block's entry points into `own`.
        matched: []Matched,
        /// `Lookup.rules`.
        rules: u64,
        /// A snapshot of each own block of the matched list, in order
        /// (DeclarationBlock.snapshot).
        own: []css.declarations.DeclarationBlock,
        /// The entry answered a lookup (what a prune weighs, `weigh`).
        served: bool = false,
        pseudo: Pseudo,
        inputs: Inputs,
        /// The cascade took a non-inherited value from the parent.
        parent_non_inherited: bool,
        /// The cascade found something by the tree of a rule: the entry is under the
        /// key with the trees (`ofTrees`), and stands for elements of the same.
        of_trees: bool,
        /// What a style attribute computed over this style has to know of it.
        facts: css.cascade.RulesFacts,
        /// The parent value that rejected the last lookup this entry did not
        /// stand for (null: none yet), compared before every other check:
        /// a lookup whose parent holds another value there is rejected in a
        /// few instructions instead of a full correspondence (lane style1
        /// b4: a lookup that missed ran one for each entry of its key, down
        /// to the parent's non-inherited values). The compare is one the
        /// correspondence makes, so it orders the checks and never decides
        /// one: no hit is hidden.
        rejected_at: ?css.computed_style.Place = null,
    };

    /// Where the lists of a Correspondence are in its piece of memory: an
    /// entry asked for three, and gave each back.
    const Room = struct {
        matched: usize,
        own: usize,
        size: usize,

        const alignment: std.mem.Alignment = .fromByteUnits(@max(@alignOf(Correspondence), @alignOf(Matched), @alignOf(css.declarations.DeclarationBlock)));

        fn of(matched: usize, own: usize) Room {
            const rules = std.mem.alignForward(usize, @sizeOf(Correspondence), @alignOf(Matched));
            const blocks = std.mem.alignForward(usize, rules + matched * @sizeOf(Matched), @alignOf(css.declarations.DeclarationBlock));
            return .{ .matched = rules, .own = blocks, .size = blocks + own * @sizeOf(css.declarations.DeclarationBlock) };
        }

        fn list(memory: []align(alignment.toByteUnits()) u8, comptime T: type, at: usize, len: usize) []T {
            return @as([*]T, @ptrCast(@alignCast(memory[at..].ptr)))[0..len];
        }

        fn free(self: *const MatchedPropertiesCache, hit: *Correspondence) void {
            const memory: [*]u8 = @ptrCast(hit);
            css.owned_room.giveBack(self.allocator, memory[0..Room.of(hit.matched.len, hit.own.len).size], alignment);
        }
    };

    const Bucket = struct {
        len: u8 = 0,
        /// The rules of this key make no style that stands for them alone
        /// (`rulesNext`).
        refused: bool = false,
        items: [per_key]Entry = undefined,
    };

    /// What rules alone make of an element (`rulesStyle`), borrowed.
    pub const Rules = struct {
        style: *const ComputedStyle,
        facts: css.cascade.RulesFacts,
        parent_non_inherited: bool,
    };

    pub fn create(allocator: Allocator) Allocator.Error!*MatchedPropertiesCache {
        const self = try allocator.create(MatchedPropertiesCache);
        self.* = .{ .allocator = allocator, .custom_store = .init(allocator), .custom_reads = .init(allocator) };
        return self;
    }

    pub fn destroy(self: *MatchedPropertiesCache) void {
        self.custom_store.deinit();
        self.custom_reads.deinit();
        self.clear();
        self.buckets.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    fn release(self: *MatchedPropertiesCache, entry: Entry) void {
        entry.style.letGo();
        if (entry.hit) |hit| {
            if (hit.parent) |parent| parent.letGo();
            for (hit.own) |*block| block.deinit();
            Room.free(self, hit);
        }
    }

    /// Release every entry, and the sightings kept for admission.
    pub fn clear(self: *MatchedPropertiesCache) void {
        for (self.buckets.values()) |*bucket| for (bucket.items[0..bucket.len]) |entry| self.release(entry);
        self.buckets.clearRetainingCapacity();
        self.entries = 0;
        self.keepFirstSightings();
        if (self.gone) |gone| self.allocator.destroy(gone);
        self.gone = null;
        self.asked_again = 0;
    }

    /// Every resolution is kept as it comes (the state a cache starts in).
    fn keepFirstSightings(self: *MatchedPropertiesCache) void {
        self.second_sighting = false;
        if (self.seen) |seen| self.allocator.destroy(seen);
        self.seen = null;
    }

    /// What a prune found, before it released anything: `own` entries made
    /// for a resolution with an own block, `served` of them having answered
    /// a lookup. Enough of them with almost none serving says the page's
    /// own blocks do not repeat while an entry lasts (2,000 rows each with
    /// a position of its own): until the next prune, such a content is kept
    /// from its second sighting. Anything else - they serve, or they are
    /// too few to tell - keeps every resolution as it comes.
    fn weigh(self: *MatchedPropertiesCache, own: u32, served: u32) void {
        if (own >= own_evidence and served * own_served_share < own) {
            self.second_sighting = true;
        } else {
            self.keepFirstSightings();
        }
    }

    /// Whether a resolution with an own block, whose content key has no
    /// entry, is given one: always, unless the last prune found own-block
    /// entries serving no hit (`weigh`); then at its key's second sighting.
    /// The first leaves the key's tag in `seen` (direct-mapped by the key's
    /// low bits; the tag is its high 32 bits, never 0) and no entry, so a
    /// content one element holds costs a tag, and one that repeats costs
    /// one cascade more. A tag another key overwrote, or one that collides,
    /// delays or admits an entry and nothing else: a hit still compares
    /// content. Out of memory for the table: no entry.
    fn admits(self: *MatchedPropertiesCache, key: u64) bool {
        if (!self.second_sighting) return true;
        const seen = self.seen orelse made: {
            const table = self.allocator.create([seen_slots]u32) catch return false;
            table.* = @splat(0);
            self.seen = table;
            break :made table;
        };
        const slot = &seen[@as(usize, @truncate(key % seen_slots))];
        if (slot.* == tagOf(key)) return true;
        slot.* = tagOf(key);
        return false;
    }

    /// What a table of keys keeps of `key` in the slot that its low bits say.
    fn tagOf(key: u64) u32 {
        return @as(u32, @truncate(key >> 32)) | 1;
    }

    fn tick(self: *MatchedPropertiesCache) u32 {
        self.clock +%= 1;
        return self.clock;
    }

    fn enter(self: *MatchedPropertiesCache, generation: u64) void {
        if (generation != self.generation) {
            self.clear();
            self.generation = generation;
        }
    }

    /// The kept style that stands for the cascade of `lookup` (borrowed: the
    /// caller holds it as well, `retain`), or null. The newest entry is asked
    /// first: what was matched last is matched next, down a list.
    pub fn find(self: *MatchedPropertiesCache, lookup: Lookup) ?*ComputedStyle {
        var ignored = false;
        return self.findReporting(&lookup, &ignored);
    }

    /// `find`, and on a hit `parent_non_inherited` set to the hit entry's
    /// (its cascade took a non-inherited value from the parent), for the
    /// parent's child_explicit_inheritance ([ruling stylerecalc1-24]).
    pub fn findReporting(self: *MatchedPropertiesCache, lookup: *const Lookup, parent_non_inherited: *bool) ?*ComputedStyle {
        const entry = self.findEntry(lookup) orelse return null;
        parent_non_inherited.* = entry.hit.?.parent_non_inherited;
        return entry.style;
    }

    /// The style that the rules of `lookup` make by themselves of any element under
    /// such a parent, for an element that declares something more (engine.zig,
    /// `styleOver`): `find`, with what computing over it asks.
    pub fn rulesStyle(self: *MatchedPropertiesCache, lookup: *const Lookup) ?Rules {
        const entry = self.findEntry(lookup) orelse return null;
        return .{ .style = entry.style, .facts = entry.hit.?.facts, .parent_non_inherited = entry.hit.?.parent_non_inherited };
    }

    /// Whether to make that style, which `rulesStyle` did not find: not for the first
    /// element of its rules, which may be the only one - its own style, added under
    /// this key (`Lookup.shape`), tells the next - nor for rules whose style stands
    /// for no other element's, nor where the key has no place for it.
    pub fn rulesNext(self: *const MatchedPropertiesCache, lookup: Lookup) bool {
        const bucket = self.buckets.getPtr(lookup.key) orelse return false;
        return !bucket.refused and bucket.len < per_key;
    }

    /// The style just made of the rules of `lookup` was not kept to stand for them.
    pub fn refuseRules(self: *MatchedPropertiesCache, lookup: Lookup) void {
        if (self.buckets.getPtr(lookup.key)) |bucket| bucket.refused = true;
    }

    fn findEntry(self: *MatchedPropertiesCache, lookup: *const Lookup) ?*const Entry {
        self.enter(lookup.generation);
        if (lookup.version != self.version) {
            self.widest[0] = @max(self.widest[0], self.asked);
            self.asked = 0;
            self.version = lookup.version;
        }
        self.asked +|= 1;
        if (self.entryUnder(lookup.key, lookup)) |entry| return entry;
        const of_trees = ofTrees(lookup.key, lookup.matched);
        if (of_trees != lookup.key) if (self.entryUnder(of_trees, lookup)) |entry| return entry;
        self.misses +%= 1;
        return null;
    }

    fn entryUnder(self: *MatchedPropertiesCache, key: u64, lookup: *const Lookup) ?*const Entry {
        const bucket = self.buckets.getPtr(key) orelse return null;
        var i = bucket.len;
        while (i > 0) {
            i -= 1;
            const entry = &bucket.items[i];
            const hit = entry.hit orelse continue;
            if (hit.rejected_at) |place| if (hit.parent) |of| if (lookup.parent) |parent| if (!of.identicalAt(parent, place)) continue;
            self.correspondences +%= 1;
            if (!corresponds(hit, lookup)) continue;
            entry.last_used = self.tick();
            hit.served = true;
            self.hits +%= 1;
            return entry;
        }
        return null;
    }

    /// `style` was just computed by the cascade for `lookup`, which recorded
    /// `dependencies` (null: the resolution is not cacheable at all): share
    /// each of its groups an entry of the same key holds with identical
    /// values, and keep it - for hits when its cascade read nothing of its
    /// element's own, else for adoption while it holds a group of its own -
    /// while the key has room. Never fails: running out of memory only
    /// leaves `style` holding its own groups and the cache without it.
    pub fn add(self: *MatchedPropertiesCache, of: Lookup, dependencies: ?css.cascade.Dependencies, style: *ComputedStyle) void {
        var lookup = of;
        if (lookup.last) |last| self.shareWith(last, style);
        // One of its rules' trees is kept under the key with the trees, where no
        // other instance's is: first it takes what the others have the same.
        if (dependencies) |d| if (d.tree_scope) {
            lookup.key = ofTrees(of.key, of.matched);
            if (lookup.key != of.key and of.shape == null) {
                var by_rules = of;
                by_rules.last = null;
                self.add(by_rules, null, style);
            }
        };
        // A resolution with an own block: first adopt among the elements
        // whose own blocks have the same shape, whatever their content (the
        // path every such resolution took before lane style1 b5, when it was
        // never looked up), then key it by content below.
        if (lookup.shape) |shape| if (shape != lookup.key) {
            var by_shape = lookup;
            by_shape.key = shape;
            by_shape.shape = null;
            by_shape.last = null;
            self.add(by_shape, null, style);
        };
        self.enter(lookup.generation);
        const cacheable = if (dependencies) |d| d.cacheable() else false;
        const found = self.buckets.getPtr(lookup.key);
        const trace = if (cacheable) self.traceOf(lookup.key, lookup.rules, lookup.parent) else 0;
        if (cacheable) if (self.gone) |gone| {
            if (gone[@as(usize, @truncate(trace % gone_slots))] == tagOf(trace)) self.asked_again += 1;
        };
        defer if (cacheable) numberOwn(style, trace);
        // Admission: an own block's content that has no entry (so nothing to
        // adopt from under this key either) gets one - on its second
        // sighting when the last prune found such entries serving no hit
        // (`admits`).
        if (found == null and lookup.shape != null and !self.admits(lookup.key)) return;
        const alone = if (found) |bucket| self.adopt(bucket, style) else style.customHeldAlone() or style.adoption().pending.mask != 0;
        // Nothing of its own left to share and no hit to serve: not kept.
        if (!cacheable and !alone) return;
        const bucket = found orelse made: {
            const gop = self.buckets.getOrPut(self.allocator, lookup.key) catch return;
            gop.value_ptr.* = .{};
            break :made gop.value_ptr;
        };
        // The key carries the parent's record and inherited groups, so a key
        // fills only with parents that share those and differ in what explicit
        // inheritance or the adjustments read.
        const entry = self.makeEntry(lookup, if (cacheable) dependencies else null, style) catch {
            if (bucket.len == 0) _ = self.buckets.swapRemove(lookup.key);
            return;
        };
        if (bucket.len == per_key) self.makePlace(lookup.key, bucket);
        bucket.items[bucket.len] = entry;
        bucket.len += 1;
        self.entries += 1;
        if (self.entries > self.room) self.prune();
    }

    /// The groups and records of `style`, just made, that say what the element's
    /// `last` one said are that one's from here on (GitHub #1086). A change of the
    /// page - a class of the root's, a theme - moves a value or two of each style: a
    /// layout finds the rest the same by their addresses
    /// (dom.layout_source.layoutValuesDiffer), which it asks for each element, and
    /// the page's two states have their groups once.
    fn shareWith(self: *MatchedPropertiesCache, last: *const ComputedStyle, style: *ComputedStyle) void {
        var scan = style.adoption();
        if (scan.pending.mask != 0) _ = style.adoptEqualGroupsIn(last, &scan, &self.difference_hints);
        if (style.customHeldAlone()) _ = style.adoptEqualCustom(last);
        self.adoption_compares +%= scan.compared;
    }

    /// Adoption, the most recent entry first: every group and custom property record the cascade
    /// made that holds an entry's values becomes the entry's. The scan
    /// is bounded by what is left to share (lane style1 b4): a group
    /// adopted from one entry is compared with no other, and one that no
    /// entry holds equal is compared first at the value where its group
    /// last differed - one value per entry when elements differ where
    /// they differed before (a sibling-index() width, an inline margin).
    /// Whether `style` still has a group or a record of its own.
    fn adopt(self: *MatchedPropertiesCache, bucket: *Bucket, style: *ComputedStyle) bool {
        var scan = style.adoption();
        var custom_alone = style.customHeldAlone();
        var i = bucket.len;
        while (i > 0 and (scan.pending.mask != 0 or custom_alone)) {
            i -= 1;
            const entry = &bucket.items[i];
            var adopted = style.adoptEqualGroupsIn(entry.style, &scan, &self.difference_hints);
            if (custom_alone) {
                adopted += style.adoptEqualCustom(entry.style);
                custom_alone = style.customHeldAlone();
            }
            if (adopted != 0) entry.last_used = self.tick();
        }
        self.adoption_compares +%= scan.compared;
        return scan.pending.mask != 0 or custom_alone;
    }

    /// The entry of a full key that was used longest ago goes, and those behind it move up: the newest stay last.
    noinline fn makePlace(self: *MatchedPropertiesCache, key: u64, bucket: *Bucket) void {
        var oldest: usize = 0;
        for (bucket.items[0..bucket.len], 0..) |entry, at| {
            if (self.restOf(entry) > self.restOf(bucket.items[oldest])) oldest = at;
        }
        const goes = bucket.items[oldest];
        bucket.len -= 1;
        for (oldest..bucket.len) |at| bucket.items[at] = bucket.items[at + 1];
        self.letGo(key, goes);
    }

    /// `style` was made over the one that the rules of `lookup` make
    /// (`rulesStyle`): it takes the groups of one made so before that has the same
    /// in them, as where a style attribute says the same for many, and the first
    /// ones, up to half of the key, are kept for that.
    pub fn addOver(self: *MatchedPropertiesCache, lookup: Lookup, style: *ComputedStyle) void {
        self.over +%= 1;
        const bucket = self.buckets.getPtr(lookup.key) orelse return;
        if (!self.adopt(bucket, style) or bucket.len > per_key / 2) return;
        bucket.items[bucket.len] = self.makeEntry(lookup, null, style) catch return;
        bucket.len += 1;
        self.entries += 1;
        if (self.entries > self.room) self.prune();
    }

    fn makeEntry(self: *MatchedPropertiesCache, lookup: Lookup, dependencies: ?css.cascade.Dependencies, style: *ComputedStyle) Allocator.Error!Entry {
        const read = dependencies orelse {
            style.keep();
            return .{ .style = style, .last_used = self.tick() };
        };
        var own_count: usize = 0;
        for (lookup.matched) |*m| own_count += @intFromBool(m.source.per_element);
        const room = Room.of(lookup.matched.len, own_count);
        const given = self.allocator.rawAlloc(room.size, Room.alignment, @returnAddress()) orelse return error.OutOfMemory;
        const memory: []align(Room.alignment.toByteUnits()) u8 = @alignCast(given[0..room.size]);
        errdefer css.owned_room.giveBack(self.allocator, memory, Room.alignment);
        const hit: *Correspondence = @ptrCast(memory.ptr);
        const matched = Room.list(memory, Matched, room.matched, lookup.matched.len);
        @memcpy(matched, lookup.matched);
        const own = Room.list(memory, css.declarations.DeclarationBlock, room.own, own_count);
        var made: usize = 0;
        errdefer for (own[0..made]) |*block| block.deinit();
        if (own_count != 0) for (matched) |*m| if (m.source.per_element) {
            own[made] = try m.block.snapshot(self.allocator);
            m.block = &own[made];
            made += 1;
        };
        // A counted object, which a reader is lent as it is (HeldStyle).
        const parent: ?*ComputedStyle = @constCast(lookup.parent);
        hit.* = .{
            .parent = parent,
            .own = own,
            .matched = matched,
            .rules = lookup.rules,
            .pseudo = lookup.pseudo,
            .inputs = lookup.inputs,
            .parent_non_inherited = read.parent_non_inherited,
            .of_trees = read.tree_scope,
            .facts = .of(lookup.matched, read),
        };
        if (parent) |one_of_them| one_of_them.keep();
        style.keep();
        return .{ .style = style, .last_used = self.tick(), .hit = hit };
    }

    /// How many entries a prune leaves in a cache of `room`: the share that
    /// `prune_target` is of `limit`.
    fn targetOf(room: u32) u32 {
        return @intCast(@as(u64, room) * prune_target / limit);
    }

    /// What a miss is known by when its entry is gone: `rules`, and a number of the
    /// parent's record and of each inherited group of its, which the key has by
    /// address.
    fn traceOf(self: *MatchedPropertiesCache, key: u64, rules: u64, of: ?*const ComputedStyle) u64 {
        var h = if (rules != 0) rules else key;
        const parent = of orelse return h;
        if (parent.custom) |record| {
            if (record.number == 0) record.number = self.nextNumber(u32);
            h = mix(h, record.number);
        }
        inline for (0..css.computed_style.groups.count) |g| if (comptime css.computed_style.groups.inherited[g]) if (parent.held.isSet(g)) {
            const group = css.computed_style.Group.of(parent.slots[g]);
            if (group.about.number == 0) group.about.number = self.nextNumber(u24);
            h = mix(h, group.about.number);
        };
        return h;
    }

    /// What `style` alone has, just made, and what is below it will inherit, gets its number
    /// by the `trace` that it was made of: the next time that it is, it has the same.
    fn numberOwn(style: *ComputedStyle, trace: u64) void {
        if (style.custom) |record| if (record.number == 0 and record.refs == 1) {
            record.number = @as(u32, @truncate(trace)) | 1;
        };
        inline for (0..css.computed_style.groups.count) |g| if (comptime css.computed_style.groups.inherited[g]) if (style.held.isSet(g)) {
            const group = css.computed_style.Group.of(style.slots[g]);
            if (group.about.number == 0 and group.refs == 1) group.about.number = @as(u24, @truncate(mix(trace, g))) | 1;
        };
    }

    /// (Sixteen million groups on, one has the number of another: a trace of the one
    /// is then taken for the other's, and no more than that.)
    fn nextNumber(self: *MatchedPropertiesCache, comptime T: type) T {
        while (true) {
            self.numbers +%= 1;
            const number: T = @truncate(self.numbers);
            if (number != 0) return number;
        }
    }

    fn isRoot(entry: Entry) bool {
        return if (entry.hit) |hit| hit.parent == null else false;
    }

    /// When the oldest of the root's last `root_states` styles was used.
    fn oldestRoot(self: *const MatchedPropertiesCache) u32 {
        var latest: [root_states]u32 = @splat(0);
        for (self.buckets.values()) |*bucket| for (bucket.items[0..bucket.len]) |entry| if (isRoot(entry)) {
            const least = std.mem.findMin(u32, &latest);
            latest[least] = @max(latest[least], entry.last_used);
        };
        return @max(1, std.mem.min(u32, &latest));
    }

    /// More room instead of a prune, where what the prunes before let go of was asked
    /// for again (true: nothing is to go); less, where nothing was.
    fn fitRoom(self: *MatchedPropertiesCache) bool {
        const again = self.asked_again;
        self.asked_again = 0;
        const wide = @max(self.widest[0], self.asked);
        const useful = @min(most, @max(limit, @max(wide, self.widest[1]) *| states));
        self.widest = .{ 0, wide };
        if (self.room < useful and again * again_share >= self.room - targetOf(self.room)) {
            self.room = @min(self.room * 2, useful);
            return true;
        }
        if (self.room > limit and (again == 0 or self.room > useful)) self.room = @max(limit, self.room / 2);
        return false;
    }

    /// `weigh` with what the entries made for an own block did.
    fn weighEntries(self: *MatchedPropertiesCache) void {
        var own: u32 = 0;
        var served: u32 = 0;
        for (self.buckets.values()) |*bucket| for (bucket.items[0..bucket.len]) |entry| {
            if (entry.hit) |hit| if (hit.own.len != 0) {
                own += 1;
                served += @intFromBool(hit.served);
            };
        };
        self.weigh(own, served);
    }

    /// The end of one entry of `key`, which is recognised when it is asked for again
    /// (`gone`). The caller takes it out of its bucket, and an empty bucket out of the map.
    fn letGo(self: *MatchedPropertiesCache, key: u64, entry: Entry) void {
        if (self.gone == null) if (self.allocator.create([gone_slots]u32)) |table| {
            table.* = @splat(0);
            self.gone = table;
        } else |_| {};
        if (entry.hit) |hit| if (self.gone) |gone| {
            const trace = self.traceOf(key, hit.rules, hit.parent);
            gone[@as(usize, @truncate(trace % gone_slots))] = tagOf(trace);
        };
        self.release(entry);
        self.entries -= 1;
    }

    /// How many uses of entries ago one was last used (`tick`), right where the count has gone round too.
    fn restOf(self: *const MatchedPropertiesCache, entry: Entry) u32 {
        return self.clock -% entry.last_used;
    }

    /// The rest (`restOf`) that is too long for an entry to be one of the `stay` used last: they have shorter ones, and all others
    /// have this or a longer one. No two entries have the same, so it is found as a number is, a digit of eight bits after the
    /// other: the entries are counted by the digit, the first one whose entries do not all fit any more is the bound's, and
    /// those with that digit are counted by the next. A pass over the entries for each digit that the longest rest has, and no
    /// memory, so that a prune cannot fail.
    fn restTooLong(self: *const MatchedPropertiesCache, stay: u32) u32 {
        var longest: u32 = 0;
        for (self.buckets.values()) |*bucket| for (bucket.items[0..bucket.len]) |entry| {
            longest = @max(longest, self.restOf(entry));
        };
        var bound: u32 = 0;
        var left = stay;
        var digits: u5 = @intCast((32 - @clz(longest | 1) + 7) / 8);
        while (digits > 0) {
            digits -= 1;
            const shift = digits * 8;
            var have: [256]u32 = @splat(0);
            for (self.buckets.values()) |*bucket| for (bucket.items[0..bucket.len]) |entry| {
                const rest = self.restOf(entry);
                if ((rest ^ bound) >> shift < have.len) have[(rest >> shift) & 0xff] += 1;
            };
            var digit: u32 = 0;
            while (digit < have.len - 1 and have[digit] <= left) : (digit += 1) left -= have[digit];
            bound |= digit << shift;
        }
        return bound;
    }

    /// There are more entries than `room`: where what went before was not asked for again (`fitRoom`), those go that have been
    /// used for no lookup, and to share no value, for longest, until `targetOf` the room is left, and the next additions find room.
    /// The last styles of the root stay beside them, however long ago they were used (`root_states`).
    fn prune(self: *MatchedPropertiesCache) void {
        if (self.fitRoom()) return;
        self.weighEntries();
        const root = self.oldestRoot();
        const bound = self.restTooLong(targetOf(self.room));
        // From the last bucket on: one that goes has its place taken by the last, which has been seen.
        var at = self.buckets.count();
        while (at > 0) {
            at -= 1;
            const key = self.buckets.keys()[at];
            const bucket = &self.buckets.values()[at];
            var kept: u8 = 0;
            for (bucket.items[0..bucket.len]) |entry| {
                if (self.restOf(entry) < bound or (isRoot(entry) and entry.last_used >= root)) {
                    bucket.items[kept] = entry;
                    kept += 1;
                } else self.letGo(key, entry);
            }
            bucket.len = kept;
            if (kept == 0) self.buckets.swapRemoveAt(at);
        }
    }
};

fn corresponds(hit: *MatchedPropertiesCache.Correspondence, lookup: *const Lookup) bool {
    if (hit.pseudo != lookup.pseudo or !hit.inputs.eql(lookup.inputs)) return false;
    if (hit.matched.len != lookup.matched.len) return false;
    for (hit.matched, lookup.matched) |*a, *b| {
        if (!a.source.standsFor(&b.source) or (hit.of_trees and a.source.tree_scope.serial != b.source.tree_scope.serial)) return false;
        // An element's own block: by content, against the entry's snapshot.
        if (a.source.per_element) {
            if (!a.block.interchangeable(b.block)) return false;
        } else if (a.block != b.block) return false;
    }
    const parent = lookup.parent orelse return hit.parent == null;
    return hit.parent != null and parentCorresponds(hit, parent);
}

/// Where justify-items lives in a style.
const justify_items: css.computed_style.Place = blk: {
    const location = css.computed_style.groups.location[@backingInt(Longhand.justify_items)];
    break :blk .{ .group = location.group, .index = location.index };
};

/// Whether a style computed under the entry's parent is the one the cascade
/// computes under `parent`: what the cascade reads of a parent. A parent
/// value that differs is kept as the entry's `rejected_at`.
fn parentCorresponds(hit: *MatchedPropertiesCache.Correspondence, parent: *const ComputedStyle) bool {
    const cached = hit.parent.?;
    // CSS Variables 1: var() and inherited registered properties read the
    // parent's record.
    if (cached.custom != parent.custom) return false;
    // What adjust() reads of a parent, and the bits of the base appearance and
    // of forced colors.
    if (cached.flags.in_base_appearance != parent.flags.in_base_appearance or
        cached.flags.zoomed != parent.flags.zoomed or
        cached.font_size_origin != parent.font_size_origin or
        cached.flags.forced_colors_active != parent.flags.forced_colors_active or
        cached.flags.in_forced_colors_mode != parent.flags.in_forced_colors_mode or
        cached.flags.forced_color != parent.flags.forced_color or
        cached.flags.box_context != parent.flags.box_context or
        cached.flags.holds_inline != parent.flags.holds_inline) return false;
    if (css.cascade.blockifiesChildren(cached) != css.cascade.blockifiesChildren(parent)) return false;
    // Align 3 7.1: every element's justify-items `legacy` reads its parent's.
    if (!cached.identicalAt(parent, justify_items)) return rejectedAt(hit, justify_items);
    // What is inherited, then - where the cascade read one by an explicit
    // `inherit` - the values that are not.
    if (cached.firstUnidentical(parent, .inherited)) |place| return rejectedAt(hit, place);
    if (hit.parent_non_inherited) {
        if (cached.custom_own != parent.custom_own) return false;
        if (cached.firstUnidentical(parent, .non_inherited)) |place| return rejectedAt(hit, place);
    }
    return true;
}

fn rejectedAt(hit: *MatchedPropertiesCache.Correspondence, place: css.computed_style.Place) bool {
    hit.rejected_at = place;
    return false;
}

/// What tells a hit's style from the cascade it stood for.
pub const Difference = union(enum) {
    /// The cascade read an input of the element's own.
    uncacheable: css.cascade.Dependencies,
    longhand: Longhand,
    custom: []const u8,
    flags,
};

/// The cascade of `ctx` over `matched`, compared with `style` - a hit's
/// style - as a reader would: every longhand's value, every custom property,
/// the header's flags. Null when they agree. The engine's Debug self-check
/// (the bug-finding runner and the unit tests) runs it on every hit.
pub fn differenceFromCascade(ctx: css.cascade.Context, matched: []const Matched, style: *const ComputedStyle) Allocator.Error!?Difference {
    var dependencies: css.cascade.Dependencies = .{};
    var recording = ctx;
    recording.dependencies = &dependencies;
    const fresh = try css.cascade.cascade(recording, matched);
    defer fresh.destroy();
    if (!dependencies.cacheable()) return .{ .uncacheable = dependencies };
    return differenceBetween(ctx.allocator, style, fresh);
}

/// What a reader tells `style` from `fresh` by, the cascade's for the same element.
pub fn differenceBetween(allocator: Allocator, style: *const ComputedStyle, fresh: *const ComputedStyle) Allocator.Error!?Difference {
    if (style.firstDifference(fresh)) |l| return .{ .longhand = l };
    // An observation independent of the predicate adoption shares on
    // (computed_style.interchangeable): what getComputedStyle serializes and
    // what the fetch layer requests (lane style1 b4).
    if (try style.firstObservableDifference(fresh, allocator)) |l| return .{ .longhand = l };
    if (style.flags.used_color_scheme != fresh.flags.used_color_scheme or style.flags.box_context != fresh.flags.box_context or
        style.flags.holds_items != fresh.flags.holds_items or style.flags.holds_inline != fresh.flags.holds_inline or style.flags.zoomed != fresh.flags.zoomed or style.flags.has_own_look != fresh.flags.has_own_look or style.flags.is_item != fresh.flags.is_item or
        style.flags.subgrid_ineligible != fresh.flags.subgrid_ineligible or style.flags.in_base_appearance != fresh.flags.in_base_appearance or
        style.font_size_origin != fresh.font_size_origin or
        style.flags.forced_colors_active != fresh.flags.forced_colors_active or style.flags.in_forced_colors_mode != fresh.flags.in_forced_colors_mode or
        style.flags.forced_color != fresh.flags.forced_color or
        style.registered != fresh.registered) return .flags;
    const names = try style.customNames(allocator);
    defer allocator.free(names);
    const fresh_names = try fresh.customNames(allocator);
    defer allocator.free(fresh_names);
    if (names.len != fresh_names.len) return .{ .custom = if (names.len > fresh_names.len) names[fresh_names.len] else fresh_names[names.len] };
    for (names, fresh_names) |name, other| {
        if (!std.mem.eql(u8, name, other)) return .{ .custom = name };
        // As getPropertyValue reads it - the text - and the taint a later
        // substitution reads, field by field (not Text.eql, which record
        // adoption compares through).
        const a = style.customValue(name).?;
        const b = fresh.customValue(other).?;
        if (!std.mem.eql(u8, a.bytes, b.bytes) or a.taint.len != b.taint.len) return .{ .custom = name };
        for (a.taint, b.taint) |x, y| if (!std.meta.eql(x, y)) return .{ .custom = name };
    }
    return null;
}

/// The cache key of an element's matched declarations (in cascade order) for
/// `pseudo` under `parent`: each block - a rule's by address, an element's
/// own by its content hash - with its Source but for the tree (`ofTrees`), and the
/// parent's custom property record and inherited groups by address.
/// Equal parents hold the same objects - a hit hands an element the entry's,
/// a miss adopts an entry's equal ones (`add`) - so a key finds the entries
/// made under parents with the same inherited data. A few multiply-rotate
/// steps per block (it runs at every resolution): the key only says where to
/// look, and a collision costs a compare, never a value.
pub fn keyOf(matched: []const Matched, pseudo: ?[]const u8, parent: ?*const ComputedStyle) callconv(hot) u64 {
    return keyUnder(rulesOf(matched, pseudo), parent);
}

/// `Lookup.rules`: of the matched declarations alone.
pub fn rulesOf(matched: []const Matched, pseudo: ?[]const u8) callconv(hot) u64 {
    return keyFor(.content, matched, pseudo, null);
}

/// The key of matched declarations with `rules` below `parent`.
pub fn keyUnder(rules: u64, parent: ?*const ComputedStyle) callconv(hot) u64 {
    const p = parent orelse return rules;
    var h = mix(rules, @intFromPtr(p.custom));
    inline for (0..css.computed_style.groups.count) |g| if (comptime css.computed_style.groups.inherited[g]) {
        h = mix(h, @intFromPtr(p.slots[g]));
    };
    return h;
}

/// keyOf with each element's own block reduced to its shape: a style
/// attribute's by the names it declares, a presentational hint's by address
/// (the key such resolutions had before lane style1 b5). Lookup.shape.
pub noinline fn shapeOf(matched: []const Matched, pseudo: ?[]const u8, parent: ?*const ComputedStyle) u64 {
    return keyFor(.shape, matched, pseudo, parent);
}

fn keyFor(comptime own: enum { content, shape }, matched: []const Matched, pseudo: ?[]const u8, parent: ?*const ComputedStyle) callconv(hot) u64 {
    var h: u64 = 0x5354594c4531;
    if (pseudo) |p| h = mix(h, std.hash.Wyhash.hash(0, p));
    for (matched) |*m| {
        const s = &m.source;
        switch (own) {
            .content => h = mix(h, if (s.per_element) m.block.contentHash() else @intFromPtr(m.block)),
            .shape => if (s.element_attached) {
                for (m.block.entries.items) |*entry| h = mix(h, std.hash.Wyhash.hash(1, entry.name()));
            } else {
                h = mix(h, @intFromPtr(m.block));
            },
        }
        h = mix(h, (@as(u64, @backingInt(s.origin)) << 56) | (@as(u64, s.layer) << 40) | (@as(u64, s.tree_depth) << 24) |
            (@as(u64, s.scope_proximity) << 3) | (@as(u64, @intFromBool(s.per_element)) << 2) | (@as(u64, @intFromBool(s.element_attached)) << 1) | @intFromBool(s.tree_count_allowed));
        h = mix(h, (@as(u64, s.order) << 32) ^ (@as(u64, s.specificity.a) << 20) ^ (@as(u64, s.specificity.b) << 10) ^ s.specificity.c);
    }
    return keyUnder(h, parent);
}

/// `key`, of `matched`, for a style that a name found from the tree of a rule is in:
/// of these trees and no others. The key itself where all are the document's.
fn ofTrees(key: u64, matched: []const Matched) u64 {
    var h = key;
    for (matched) |*m| if (m.source.tree_scope.serial != 0) {
        h = mix(h, m.source.tree_scope.serial);
    };
    return h;
}

fn mix(h: u64, x: u64) u64 {
    return std.math.rotl(u64, (h ^ x) *% 0x9E3779B97F4A7C15, 29);
}

const testing = std.testing;

fn styleOf(allocator: Allocator, parent: ?*const ComputedStyle, text: []const u8) !*ComputedStyle {
    var block = try css.declarations.DeclarationBlock.parse(.{ .allocator = allocator }, text);
    defer block.deinit();
    return css.cascade.cascade(.{ .allocator = allocator, .parent = parent, .is_root = parent == null }, &.{.{ .block = &block, .source = .{ .origin = .author } }});
}

test "the second style of a key shares the first's groups; a new generation forgets them" {
    const allocator = testing.allocator;
    const cache = try MatchedPropertiesCache.create(allocator);
    defer cache.destroy();
    const root = try styleOf(allocator, null, "");
    defer root.release();
    const text = "display: flex; margin-left: 3px; background-color: #fafafa";
    const a = try styleOf(allocator, root, text);
    defer a.release();
    cache.add(.{ .key = 7, .generation = 1 }, null, a);
    try testing.expectEqual(@as(u32, 1), cache.entries);
    const b = try styleOf(allocator, root, text);
    defer b.release();
    cache.add(.{ .key = 7, .generation = 1 }, null, b);
    try testing.expectEqual(@as(usize, 0), b.groupsHeldAlone());
    try testing.expectEqual(@as(u32, 1), cache.entries);
    const g = css.computed_style.groups.location[@backingInt(css.properties.Longhand.margin_left)].group;
    try testing.expect(b.slots[g] == a.slots[g]);
    // Another generation: the entry made under the first is released before
    // anything is looked up, so c keeps its own groups and is the new entry's
    // style (a's are b's as well).
    const c = try styleOf(allocator, root, text);
    defer c.release();
    cache.add(.{ .key = 7, .generation = 2 }, null, c);
    try testing.expect(c.slots[g] != a.slots[g]);
    try testing.expectEqual(@as(u32, 1), css.computed_style.Group.of(c.slots[g]).refs);
    try testing.expectEqual(@as(u32, 2), c.refs);
    try testing.expectEqual(@as(u32, 2), css.computed_style.Group.of(a.slots[g]).refs);
    try testing.expectEqual(@as(u32, 1), a.refs);
    try testing.expectEqual(@as(u32, 1), cache.entries);
}

test "a key keeps at most per_key entries and the cache at most limit" {
    const allocator = testing.allocator;
    const cache = try MatchedPropertiesCache.create(allocator);
    defer cache.destroy();
    const root = try styleOf(allocator, null, "");
    defer root.release();
    var buffer: [64]u8 = undefined;
    for (0..per_key_test_styles) |k| {
        const s = try styleOf(allocator, root, try std.fmt.bufPrint(&buffer, "margin-left: {d}px", .{k + 1}));
        defer s.release();
        cache.add(.{ .key = 1, .generation = 1 }, null, s);
    }
    try testing.expectEqual(@as(u32, MatchedPropertiesCache.per_key), cache.entries);
    for (0..MatchedPropertiesCache.limit + 1) |k| {
        const s = try styleOf(allocator, root, try std.fmt.bufPrint(&buffer, "margin-top: {d}px", .{k + 1}));
        defer s.release();
        cache.add(.{ .key = 100 + k, .generation = 1 }, null, s);
    }
    try testing.expect(cache.entries <= MatchedPropertiesCache.limit);
    try testing.expect(cache.entries >= MatchedPropertiesCache.prune_target);
}

const per_key_test_styles = MatchedPropertiesCache.per_key + 3;

test "a prune lets go of what was used longest ago, and knows it when it is asked for again" {
    const allocator = testing.allocator;
    const root = try styleOf(allocator, null, "");
    defer root.release();
    const style = try styleOf(allocator, root, "margin-left: 3px");
    defer style.release();
    const limit = MatchedPropertiesCache.limit;
    const stay = MatchedPropertiesCache.prune_target;
    // The uses are counted in thirty-two bits: the second time the count goes round in the middle.
    for ([_]u32{ 0, std.math.maxInt(u32) - limit }) |clock| {
        const cache = try MatchedPropertiesCache.create(allocator);
        defer cache.destroy();
        cache.clock = clock;
        // As many as there is room for, and then every fourth one is found, from the last to the first.
        for (0..limit) |kind| cache.add(.{ .key = mix(1 << 32, kind), .generation = 1, .parent = root }, .{}, style);
        try testing.expectEqual(@as(u32, limit), cache.entries);
        var kind: usize = limit;
        while (kind >= 4) {
            kind -= 4;
            try testing.expect(cache.find(.{ .key = mix(1 << 32, kind), .generation = 1, .parent = root }) != null);
        }
        cache.add(.{ .key = mix(1 << 32, limit), .generation = 1, .parent = root }, .{}, style);
        try testing.expectEqual(@as(u32, stay), cache.entries);
        try testing.expectEqual(cache.buckets.count(), cache.entries);
        // Which are there, without a use: the new one, those that were found, and of the others the last ones added.
        var others: usize = stay - 1 - limit / 4;
        kind = limit;
        while (kind > 0) {
            kind -= 1;
            const found = kind % 4 == 0;
            try testing.expectEqual(found or others > 0, cache.buckets.contains(mix(1 << 32, kind)));
            if (!found) others -|= 1;
        }
        try testing.expect(cache.buckets.contains(mix(1 << 32, limit)));
        // Found again: each that went is known when it comes back, and one that was never there is not.
        const before = cache.asked_again;
        cache.add(.{ .key = mix(1 << 32, 1), .generation = 1, .parent = root }, .{}, style);
        try testing.expectEqual(before + 1, cache.asked_again);
        cache.add(.{ .key = mix(2 << 32, 1), .generation = 1, .parent = root }, .{}, style);
        try testing.expectEqual(before + 1, cache.asked_again);
        // The next prune comes after as many additions as the last one made room for.
        for (2..limit - stay) |more| cache.add(.{ .key = mix(3 << 32, more), .generation = 1, .parent = root }, .{}, style);
        try testing.expectEqual(@as(u32, limit), cache.entries);
        cache.add(.{ .key = mix(4 << 32, 0), .generation = 1, .parent = root }, .{}, style);
        try testing.expectEqual(@as(u32, stay), cache.entries);
    }
}

test "the root's last styles stay, however long ago they were used" {
    const allocator = testing.allocator;
    const cache = try MatchedPropertiesCache.create(allocator);
    defer cache.destroy();
    const root = try styleOf(allocator, null, "");
    defer root.release();
    const style = try styleOf(allocator, root, "margin-left: 3px");
    defer style.release();
    // More states of the root than are kept, and then nothing but styles below it.
    const states = MatchedPropertiesCache.root_states + 2;
    for (0..states) |state| cache.add(.{ .key = mix(9 << 32, state), .generation = 1 }, .{}, root);
    for (0..3 * MatchedPropertiesCache.limit) |kind| cache.add(.{ .key = mix(1 << 32, kind), .generation = 1, .parent = root }, .{}, style);
    for (0..states) |state| try testing.expectEqual(state >= 2, cache.find(.{ .key = mix(9 << 32, state), .generation = 1 }) != null);
}

test "a cache that is asked for what it let go of makes room for it; one that is not keeps to its limit" {
    const allocator = testing.allocator;
    const cache = try MatchedPropertiesCache.create(allocator);
    defer cache.destroy();
    const root = try styleOf(allocator, null, "");
    defer root.release();
    const style = try styleOf(allocator, root, "margin-left: 3px");
    defer style.release();
    // A page that goes back and forth between two states: one's kinds of styles fit in the first room, both's do not.
    const kinds = MatchedPropertiesCache.limit * 4 / 5;
    for (0..8) |round| for (0..kinds) |kind| {
        const lookup: Lookup = .{ .key = mix((round & 1) << 32, kind), .generation = 1, .parent = root };
        if (cache.find(lookup) == null) cache.add(lookup, .{}, style);
    };
    const misses = cache.misses;
    for (0..2) |state| for (0..kinds) |kind| try testing.expect(cache.find(.{ .key = mix(state << 32, kind), .generation = 1, .parent = root }) != null);
    try testing.expectEqual(misses, cache.misses);
    try testing.expectEqual(@as(u32, 2 * kinds), cache.entries);
    try testing.expectEqual(@as(u32, 2 * MatchedPropertiesCache.limit), cache.room);
    // One whose styles are new each time: the room goes again.
    for (0..10 * MatchedPropertiesCache.limit) |kind| cache.add(.{ .key = mix(2 << 32, kind), .generation = 1, .parent = root }, .{}, style);
    try testing.expectEqual(@as(u32, MatchedPropertiesCache.limit), cache.room);
    try testing.expect(cache.entries <= MatchedPropertiesCache.limit);
}

test "a key that comes again below other values was not asked for before" {
    const allocator = testing.allocator;
    const cache = try MatchedPropertiesCache.create(allocator);
    defer cache.destroy();
    const root = try styleOf(allocator, null, "");
    defer root.release();
    const style = try styleOf(allocator, root, "margin-left: 3px");
    defer style.release();
    var buffer: [64]u8 = undefined;
    // More elements than there is room for at first, below one whose custom property, and then whose font, is another at every turn. Their keys are the ones of the turn before,
    // as where the page's allocator gives each turn's record the address that the last one's had.
    inline for (.{ "--i: {d}px", "font-size: {d}px" }, 0..) |text, kind| for (1..13) |turn| {
        const parent = try styleOf(allocator, root, try std.fmt.bufPrint(&buffer, text, .{turn}));
        defer parent.release();
        for (0..MatchedPropertiesCache.limit * 6 / 5) |i| {
            const lookup: Lookup = .{ .key = mix(kind, i), .generation = 1, .version = 100 * kind + turn, .parent = parent };
            if (cache.find(lookup) == null) cache.add(lookup, .{}, style);
        }
    };
    try testing.expectEqual(@as(u32, 0), cache.hits);
    try testing.expectEqual(@as(u32, MatchedPropertiesCache.limit), cache.room);
}

test "there is room for a few times what the page asks for at once, and no more" {
    const allocator = testing.allocator;
    const cache = try MatchedPropertiesCache.create(allocator);
    defer cache.destroy();
    const root = try styleOf(allocator, null, "");
    defer root.release();
    const style = try styleOf(allocator, root, "margin-left: 3px");
    defer style.release();
    // Many kinds of style, round after round, some of them at once: so many that a few times as many are more than the first room, and
    // so few that they are not.
    const first = MatchedPropertiesCache.limit;
    const kinds = 4 * first;
    for ([_]struct { usize, u32 }{ .{ first * 4 / 5, MatchedPropertiesCache.states * (first * 4 / 5) }, .{ first / 5, first } }, 1..) |case, generation| {
        for (0..12) |round| for (0..kinds) |kind| {
            const lookup: Lookup = .{ .key = mix(1, kind), .generation = generation, .version = round * kinds + kind / case[0], .parent = root };
            if (cache.find(lookup) == null) cache.add(lookup, .{}, style);
        };
        try testing.expectEqual(case[1], cache.room);
        try testing.expect(cache.entries <= case[1]);
    }
}

test "a style kept only for adoption gives its groups to an equal one, however many its key was asked to keep" {
    const allocator = testing.allocator;
    const cache = try MatchedPropertiesCache.create(allocator);
    defer cache.destroy();
    const root = try styleOf(allocator, null, "");
    defer root.release();
    var buffer: [64]u8 = undefined;
    // More styles than the key has room for, each with a value of its own.
    for (0..per_key_test_styles) |k| {
        const s = try styleOf(allocator, root, try std.fmt.bufPrint(&buffer, "margin-left: {d}px", .{k + 1}));
        defer s.release();
        cache.add(.{ .key = 1, .generation = 1 }, null, s);
    }
    try testing.expectEqual(@as(u32, MatchedPropertiesCache.per_key), cache.entries);
    // The values of one that is kept are there to share.
    const bucket = cache.buckets.getPtr(1).?;
    const held = bucket.items[0].style;
    const again = try styleOf(allocator, root, try std.fmt.bufPrint(&buffer, "margin-left: {d}px", .{held.get(.margin_left).length.value}));
    defer again.release();
    const g = css.computed_style.groups.location[@backingInt(css.properties.Longhand.margin_left)].group;
    const shared = held.slots[g];
    cache.add(.{ .key = 1, .generation = 1 }, null, again);
    try testing.expect(again.slots[g] == shared);
}

test "sharing under allocation failure leaves the style's own groups" {
    const allocator = testing.allocator;
    // The cache itself is the first allocation; its bucket the second.
    var failing = testing.FailingAllocator.init(allocator, .{ .fail_index = 1 });
    const cache = try MatchedPropertiesCache.create(failing.allocator());
    defer cache.destroy();
    const root = try styleOf(allocator, null, "");
    defer root.release();
    const a = try styleOf(allocator, root, "margin-left: 3px");
    defer a.release();
    const alone = a.groupsHeldAlone();
    cache.add(.{ .key = 3, .generation = 1 }, null, a);
    try testing.expectEqual(alone, a.groupsHeldAlone());
    try testing.expectEqual(@as(u32, 0), cache.entries);
}

// ---------------------------------------------------------------------------
// Lane style1 b2 (S2): hits. Each test removes one correspondence rule's
// reason and expects a miss; the batch's mutation run removes each rule's
// check and shows its test fail.
// ---------------------------------------------------------------------------

/// A parent style and a block its child cascades, kept for a test.
const Scene = struct {
    parent: *ComputedStyle,
    parent_block: css.declarations.DeclarationBlock,
    block: css.declarations.DeclarationBlock,
    matched: [1]Matched = undefined,

    fn init(self: *Scene, parent_text: []const u8, text: []const u8) !void {
        self.parent_block = try css.declarations.DeclarationBlock.parse(.{ .allocator = testing.allocator }, parent_text);
        errdefer self.parent_block.deinit();
        self.parent = try css.cascade.cascade(.{ .allocator = testing.allocator, .parent = null, .is_root = true }, &.{.{ .block = &self.parent_block, .source = .{ .origin = .author } }});
        errdefer self.parent.release();
        self.block = try css.declarations.DeclarationBlock.parse(.{ .allocator = testing.allocator }, text);
        self.matched = .{.{ .block = &self.block, .source = .{ .origin = .author, .order = 3 } }};
    }

    fn deinit(self: *Scene) void {
        self.block.deinit();
        self.parent.release();
        self.parent_block.deinit();
    }

    fn lookup(self: *const Scene, parent: *const ComputedStyle) Lookup {
        return .{ .key = keyOf(&self.matched, null, parent), .generation = 1, .matched = &self.matched, .parent = parent };
    }

    /// The child's cascade under `parent`, recorded, then kept by `cache`.
    fn miss(self: *const Scene, cache: *MatchedPropertiesCache, parent: *const ComputedStyle) !*ComputedStyle {
        var deps: css.cascade.Dependencies = .{};
        const style = try css.cascade.cascade(.{ .allocator = testing.allocator, .parent = parent, .dependencies = &deps }, &self.matched);
        cache.add(self.lookup(parent), deps, style);
        return style;
    }
};

fn rootStyle(text: []const u8) !struct { style: *ComputedStyle, block: css.declarations.DeclarationBlock } {
    var block = try css.declarations.DeclarationBlock.parse(.{ .allocator = testing.allocator }, text);
    errdefer block.deinit();
    const style = try css.cascade.cascade(.{ .allocator = testing.allocator, .parent = null, .is_root = true }, &.{.{ .block = &block, .source = .{ .origin = .author } }});
    return .{ .style = style, .block = block };
}

test "a kept style stands for the next cascade of the same declarations under an equal parent" {
    const cache = try MatchedPropertiesCache.create(testing.allocator);
    defer cache.destroy();
    var scene: Scene = undefined;
    try scene.init("font-size: 20px; color: blue", "margin-left: 2em; display: flex; color: currentcolor");
    defer scene.deinit();
    const first = try scene.miss(cache, scene.parent);
    defer first.release();
    const held = cache.find(scene.lookup(scene.parent)) orelse return error.ExpectedHit;
    try testing.expectEqual(@as(u32, 1), cache.hits);
    try testing.expect(held.firstDifference(first) == null);
    // A cousin: another parent object with the same inherited values. Held
    // in groups of its own it has another key (the key carries the parent's
    // groups by address: equal parents converge on one group by adoption
    // and hits, lane style1 b3) ...
    var cousin = try rootStyle("font-size: 20px; color: blue");
    defer cousin.block.deinit();
    defer cousin.style.release();
    try testing.expect(cache.find(scene.lookup(cousin.style)) == null);
    // ... but under the same key it corresponds: the same parent to the cache.
    var same_key = scene.lookup(cousin.style);
    same_key.key = scene.lookup(scene.parent).key;
    try testing.expect(cache.find(same_key) != null);
    // The self-check agrees with the hit.
    try testing.expect(try differenceFromCascade(.{ .allocator = testing.allocator, .parent = cousin.style }, &scene.matched, held) == null);
}

test "an input the cascade read of the element's own makes the style serve no hit" {
    inline for (.{ "attr", "tree_counts", "random", "container", "system_font", "font_metrics" }) |field| {
        const cache = try MatchedPropertiesCache.create(testing.allocator);
        defer cache.destroy();
        var scene: Scene = undefined;
        try scene.init("font-size: 20px", "margin-left: 3px");
        defer scene.deinit();
        const style = try css.cascade.cascade(.{ .allocator = testing.allocator, .parent = scene.parent }, &scene.matched);
        defer style.release();
        var deps: css.cascade.Dependencies = .{};
        @field(deps, field) = true;
        cache.add(scene.lookup(scene.parent), deps, style);
        try testing.expect(cache.find(scene.lookup(scene.parent)) == null);
        // Kept for adoption all the same.
        try testing.expectEqual(@as(u32, 1), cache.entries);
    }
}

test "a parent whose inherited values differ is another parent" {
    const cache = try MatchedPropertiesCache.create(testing.allocator);
    defer cache.destroy();
    var scene: Scene = undefined;
    try scene.init("font-size: 20px", "margin-left: 2em");
    defer scene.deinit();
    const first = try scene.miss(cache, scene.parent);
    defer first.release();
    var other = try rootStyle("font-size: 30px");
    defer other.block.deinit();
    defer other.style.release();
    try testing.expect(cache.find(scene.lookup(other.style)) == null);
    // The self-check names what a wrong hit would get wrong: 2em under 30px.
    const wrong = try differenceFromCascade(.{ .allocator = testing.allocator, .parent = other.style }, &scene.matched, first) orelse return error.SelfCheckMissedAWrongHit;
    try testing.expect(wrong == .longhand);
}

test "a parent with another custom property record is another parent" {
    const cache = try MatchedPropertiesCache.create(testing.allocator);
    defer cache.destroy();
    var scene: Scene = undefined;
    try scene.init("--w: 3px", "margin-left: var(--w)");
    defer scene.deinit();
    const first = try scene.miss(cache, scene.parent);
    defer first.release();
    var other = try rootStyle("--w: 4px");
    defer other.block.deinit();
    defer other.style.release();
    try testing.expect(cache.find(scene.lookup(other.style)) == null);
    try testing.expect(cache.find(scene.lookup(scene.parent)) != null);
}

test "explicit inheritance of a non-inherited value needs the parent's non-inherited values" {
    const cache = try MatchedPropertiesCache.create(testing.allocator);
    defer cache.destroy();
    var scene: Scene = undefined;
    try scene.init("margin-left: 5px", "margin-left: inherit");
    defer scene.deinit();
    const first = try scene.miss(cache, scene.parent);
    defer first.release();
    var other = try rootStyle("margin-left: 6px");
    defer other.block.deinit();
    defer other.style.release();
    try testing.expect(cache.find(scene.lookup(other.style)) == null);
    // Without explicit inheritance the parent's non-inherited values do not matter.
    var plain: Scene = undefined;
    try plain.init("margin-left: 5px", "margin-left: 1px");
    defer plain.deinit();
    const kept = try plain.miss(cache, plain.parent);
    defer kept.release();
    try testing.expect(cache.find(plain.lookup(other.style)) != null);
}

test "the parent inputs of the adjustments must match" {
    inline for (.{
        .{ "display: block", "display: flex" }, // blockification
        .{ "justify-items: legacy center", "justify-items: legacy left" }, // justify-items legacy
        .{ "display: block", "display: none" }, // box context
        .{ "display: inline", "display: ruby" }, // what is in a ruby is inline-level
    }) |pair| {
        const cache = try MatchedPropertiesCache.create(testing.allocator);
        defer cache.destroy();
        var scene: Scene = undefined;
        try scene.init(pair[0], "display: inline; margin-left: 1px");
        defer scene.deinit();
        const first = try scene.miss(cache, scene.parent);
        defer first.release();
        var other = try rootStyle(pair[1]);
        defer other.block.deinit();
        defer other.style.release();
        try testing.expect(cache.find(scene.lookup(other.style)) == null);
    }
}

test "the matched declarations, their sources, the pseudo-element and the context scalars must be the element's" {
    const cache = try MatchedPropertiesCache.create(testing.allocator);
    defer cache.destroy();
    var scene: Scene = undefined;
    try scene.init("font-size: 20px", "margin-left: 1rem");
    defer scene.deinit();
    const first = try scene.miss(cache, scene.parent);
    defer first.release();
    // Another block with the same text: a different block.
    var twin = try css.declarations.DeclarationBlock.parse(.{ .allocator = testing.allocator }, "margin-left: 1rem");
    defer twin.deinit();
    const twin_matched = [_]Matched{.{ .block = &twin, .source = scene.matched[0].source }};
    var lookup = scene.lookup(scene.parent);
    lookup.matched = &twin_matched;
    try testing.expect(cache.find(lookup) == null);
    // The same block from another layer.
    var layered = scene.matched;
    layered[0].source.layer = 2;
    lookup = scene.lookup(scene.parent);
    lookup.matched = &layered;
    try testing.expect(cache.find(lookup) == null);
    // Another pseudo-element.
    lookup = scene.lookup(scene.parent);
    lookup.pseudo = .before;
    try testing.expect(cache.find(lookup) == null);
    // Another root font size (rem).
    lookup = scene.lookup(scene.parent);
    lookup.inputs.root_font_size = 20;
    try testing.expect(cache.find(lookup) == null);
    // Another viewport, another preferred color scheme.
    lookup = scene.lookup(scene.parent);
    lookup.inputs.viewport_width = 800;
    try testing.expect(cache.find(lookup) == null);
    lookup = scene.lookup(scene.parent);
    lookup.inputs.preferred_color_scheme = .dark;
    try testing.expect(cache.find(lookup) == null);
    // In the top layer (Position 4 3.1).
    lookup = scene.lookup(scene.parent);
    lookup.inputs.top_layer = true;
    try testing.expect(cache.find(lookup) == null);
    // And the same lookup hits.
    try testing.expect(cache.find(scene.lookup(scene.parent)) != null);
}

test "a new generation forgets every entry; parents with other inherited groups have keys of their own" {
    const cache = try MatchedPropertiesCache.create(testing.allocator);
    defer cache.destroy();
    var scene: Scene = undefined;
    try scene.init("font-size: 20px", "margin-left: 1em");
    defer scene.deinit();
    const first = try scene.miss(cache, scene.parent);
    defer first.release();
    var lookup = scene.lookup(scene.parent);
    lookup.generation = 2;
    try testing.expect(cache.find(lookup) == null);
    try testing.expectEqual(@as(u32, 0), cache.entries);
    // Parents with font sizes 1..7px: each a miss, each its own key (the
    // parent's inherited groups are in the key; an entry's parent copy holds
    // its group, so no later parent reuses the address).
    for (1..8) |px| {
        var buffer: [32]u8 = undefined;
        var parent = try rootStyle(try std.fmt.bufPrint(&buffer, "font-size: {d}px", .{px}));
        defer parent.block.deinit();
        defer parent.style.release();
        lookup = scene.lookup(parent.style);
        lookup.generation = 2;
        try testing.expect(cache.find(lookup) == null);
        var deps: css.cascade.Dependencies = .{};
        const style = try css.cascade.cascade(.{ .allocator = testing.allocator, .parent = parent.style, .dependencies = &deps }, &scene.matched);
        defer style.release();
        cache.add(lookup, deps, style);
    }
    try testing.expectEqual(@as(u32, 7), cache.entries);
    try testing.expectEqual(@as(usize, 7), cache.buckets.count());
}

test "an entry that serves hits is kept whole under allocation failure, or not at all" {
    // Each allocation of add in turn fails: the cache keeps a whole entry or
    // none, and the testing allocator sees every block released.
    var index: usize = 0;
    while (index < 8) : (index += 1) {
        var failing = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = index });
        const cache = MatchedPropertiesCache.create(failing.allocator()) catch continue;
        defer cache.destroy();
        var scene: Scene = undefined;
        try scene.init("font-size: 20px", "margin-left: 1em");
        defer scene.deinit();
        const style = try scene.miss(cache, scene.parent);
        defer style.release();
        const hit = cache.find(scene.lookup(scene.parent));
        try testing.expect((hit != null) == (cache.entries == 1));
    }
}

// ---------------------------------------------------------------------------
// Lane style1 b3: the parent in the key, what a key keeps, and
// adoption of equal records.
// ---------------------------------------------------------------------------

test "the key carries the parent's custom property record and inherited groups by address" {
    var scene: Scene = undefined;
    try scene.init("font-size: 20px; --w: 3px", "margin-left: 1em");
    defer scene.deinit();
    // A clone holds the same objects: the same key.
    const twin = try scene.parent.clone(testing.allocator);
    defer twin.release();
    try testing.expectEqual(keyOf(&scene.matched, null, scene.parent), keyOf(&scene.matched, null, twin));
    // Another font group, another record: other keys.
    var other = try rootStyle("font-size: 21px; --w: 3px");
    defer other.block.deinit();
    defer other.style.release();
    try testing.expect(keyOf(&scene.matched, null, scene.parent) != keyOf(&scene.matched, null, other.style));
    var record = try rootStyle("font-size: 20px; --w: 4px");
    defer record.block.deinit();
    defer record.style.release();
    // The same groups with another record: another key.
    const swapped = try scene.parent.clone(testing.allocator);
    defer swapped.release();
    swapped.custom.?.release();
    record.style.custom.?.retain();
    swapped.custom = record.style.custom;
    try testing.expect(keyOf(&scene.matched, null, scene.parent) != keyOf(&scene.matched, null, swapped));
}

test "a style stands for the same rules in another tree, unless a name in it is found from the tree" {
    const allocator = testing.allocator;
    const cache = try MatchedPropertiesCache.create(allocator);
    defer cache.destroy();
    const root = try styleOf(allocator, null, "");
    defer root.release();
    const Case = struct { []const u8, bool };
    for ([_]Case{ .{ "margin-left: 3px; font-family: Some, serif", true }, .{ "margin-left: 3px; animation-name: turn", false } }, 1..) |case, generation| {
        var block = try css.declarations.DeclarationBlock.parse(.{ .allocator = allocator }, case[0]);
        defer block.deinit();
        var matched = [1]Matched{.{ .block = &block, .source = .{ .origin = .author, .tree_depth = 1, .tree_scope = .{ .serial = 7 } } }};
        var dependencies: css.cascade.Dependencies = .{};
        const style = try css.cascade.cascade(.{ .allocator = allocator, .parent = root, .dependencies = &dependencies, .families_keep_trees = false }, &matched);
        defer style.release();
        const lookup: Lookup = .{ .key = keyOf(&matched, null, root), .generation = generation, .matched = &matched, .parent = root };
        cache.add(lookup, dependencies, style);
        try testing.expect(cache.find(lookup) == style);
        matched[0].source.tree_scope.serial = 8;
        try testing.expectEqual(lookup.key, keyOf(&matched, null, root));
        try testing.expectEqual(case[1], cache.find(lookup) != null);
    }
}

test "a key with more styles than it has room for answers with the right ones: parents that share the key differ only in what explicit inheritance reads" {
    const cache = try MatchedPropertiesCache.create(testing.allocator);
    defer cache.destroy();
    // Parents that differ only in a non-inherited value, read by explicit
    // inheritance: one key, every lookup a miss on the others' entries.
    var block = try css.declarations.DeclarationBlock.parse(.{ .allocator = testing.allocator }, "margin-left: inherit");
    defer block.deinit();
    const matched = [_]Matched{.{ .block = &block, .source = .{ .origin = .author, .order = 3 } }};
    var parents: [MatchedPropertiesCache.per_key + 1]@TypeOf(try rootStyle("")) = undefined;
    for (&parents, 0..) |*p, k| {
        var buffer: [32]u8 = undefined;
        p.* = try rootStyle(try std.fmt.bufPrint(&buffer, "margin-left: {d}px", .{k + 1}));
    }
    defer for (&parents) |*p| {
        p.style.release();
        p.block.deinit();
    };
    const key = keyOf(&matched, null, parents[0].style);
    for (parents) |p| try testing.expectEqual(key, keyOf(&matched, null, p.style));
    for (parents) |p| {
        const lookup: Lookup = .{ .key = key, .generation = 1, .matched = &matched, .parent = p.style };
        try testing.expect(cache.find(lookup) == null);
        var deps: css.cascade.Dependencies = .{};
        const style = try css.cascade.cascade(.{ .allocator = testing.allocator, .parent = p.style, .dependencies = &deps }, &matched);
        defer style.release();
        try testing.expect(deps.parent_non_inherited);
        cache.add(lookup, deps, style);
    }
    // Whichever of them are kept, each stands for its own parent's children only.
    try testing.expectEqual(@as(u32, MatchedPropertiesCache.per_key), cache.entries);
    var kept: u32 = 0;
    for (parents, 1..) |p, px| {
        const held = cache.find(.{ .key = key, .generation = 1, .matched = &matched, .parent = p.style }) orelse continue;
        kept += 1;
        try testing.expectEqual(@as(f64, @floatFromInt(px)), held.get(.margin_left).length.value);
    }
    try testing.expectEqual(@as(u32, MatchedPropertiesCache.per_key), kept);
}

test "a miss holds the record an entry made when its values are equal, and the groups whose values are equal" {
    const cache = try MatchedPropertiesCache.create(testing.allocator);
    defer cache.destroy();
    var scene: Scene = undefined;
    try scene.init("--ff: Georgia, serif", "--a: 3px; --b: calc(var(--a) * 2); font-family: var(--ff); margin-left: 2px");
    defer scene.deinit();
    const first = try scene.miss(cache, scene.parent);
    defer first.release();
    // An element that is not looked up (a block of its own, say) runs the
    // cascade again: its new record and font group become the entry's.
    const second = try css.cascade.cascade(.{ .allocator = testing.allocator, .parent = scene.parent }, &scene.matched);
    defer second.release();
    try testing.expect(second.custom != first.custom);
    cache.add(scene.lookup(scene.parent), null, second);
    try testing.expect(second.custom == first.custom);
    const font = css.computed_style.groups.location[@backingInt(Longhand.font_family)].group;
    try testing.expect(second.slots[font] == first.slots[font]);
    try testing.expect(second.firstDifference(first) == null);
}

// ---------------------------------------------------------------------------
// Lane style1 b4: the miss path's two costs that bought nothing. A lookup
// that missed ran every entry's full correspondence, down to the
// parent's non-inherited values, every time; an adoption scan compared a
// group no entry holds equal with every entry's from its first value.
// ---------------------------------------------------------------------------

test "a lookup that misses a key runs each entry's full correspondence once, then compares the parent value that rejected it first" {
    const cache = try MatchedPropertiesCache.create(testing.allocator);
    defer cache.destroy();
    // Parents that differ only in margin-left (non-inherited) and a child
    // that inherits it explicitly: one key for every parent.
    var block = try css.declarations.DeclarationBlock.parse(.{ .allocator = testing.allocator }, "margin-left: inherit");
    defer block.deinit();
    const matched = [_]Matched{.{ .block = &block, .source = .{ .origin = .author, .order = 3 } }};
    var parents: [24]@TypeOf(try rootStyle("")) = undefined;
    for (&parents, 0..) |*p, k| {
        var buffer: [32]u8 = undefined;
        p.* = try rootStyle(try std.fmt.bufPrint(&buffer, "margin-left: {d}px", .{k + 1}));
    }
    defer for (&parents) |*p| {
        p.style.release();
        p.block.deinit();
    };
    const key = keyOf(&matched, null, parents[0].style);
    // The first per_key parents' children become the key's entries; every
    // parent after them only looks it up, and misses.
    for (parents, 0..) |p, k| {
        try testing.expectEqual(key, keyOf(&matched, null, p.style));
        const lookup: Lookup = .{ .key = key, .generation = 1, .matched = &matched, .parent = p.style };
        try testing.expect(cache.find(lookup) == null);
        if (k >= MatchedPropertiesCache.per_key) continue;
        var deps: css.cascade.Dependencies = .{};
        const style = try css.cascade.cascade(.{ .allocator = testing.allocator, .parent = p.style, .dependencies = &deps }, &matched);
        defer style.release();
        cache.add(lookup, deps, style);
    }
    try testing.expectEqual(@as(u32, MatchedPropertiesCache.per_key), cache.entries);
    // Each entry ran its full correspondence for the first parent it did not
    // stand for, which named the value that told them apart; every later
    // parent with another value there is rejected on that value alone.
    try testing.expectEqual(@as(u32, MatchedPropertiesCache.per_key), cache.correspondences);
    // A parent with an entry's value there still hits, after one full
    // correspondence: comparing that value first hides no hit.
    var twin = try rootStyle("margin-left: 2px");
    defer twin.block.deinit();
    defer twin.style.release();
    const counted = cache.correspondences;
    const held = cache.find(.{ .key = key, .generation = 1, .matched = &matched, .parent = twin.style }) orelse return error.ExpectedHit;
    try testing.expectEqual(@as(f64, 2), held.get(.margin_left).length.value);
    try testing.expectEqual(counted + 1, cache.correspondences);
}

test "adoption compares a group no entry holds equal once per entry, at the value where it differed before" {
    const allocator = testing.allocator;
    const cache = try MatchedPropertiesCache.create(allocator);
    defer cache.destroy();
    const root = try styleOf(allocator, null, "");
    defer root.release();
    // Styles of one key that differ only in padding-left, the eighth value
    // of its group: the first per_key become the key's entries, each holding
    // a group of its own there and one box group between them.
    var styles: [MatchedPropertiesCache.per_key + 1]*ComputedStyle = undefined;
    for (&styles, 0..) |*s, k| {
        var buffer: [64]u8 = undefined;
        s.* = try styleOf(allocator, root, try std.fmt.bufPrint(&buffer, "display: flex; padding-left: {d}px", .{k + 1}));
    }
    defer for (styles) |s| s.release();
    for (styles[0..MatchedPropertiesCache.per_key]) |s| cache.add(.{ .key = 1, .generation = 1 }, null, s);
    try testing.expectEqual(@as(u32, MatchedPropertiesCache.per_key), cache.entries);
    const box = css.computed_style.groups.location[@backingInt(Longhand.display)].group;
    const surround = css.computed_style.groups.location[@backingInt(Longhand.padding_left)].group;
    try testing.expect(styles[1].slots[box] == styles[0].slots[box]);
    // The next style takes the box group from the most recent entry - every
    // value compared - and compares its own surround group with each entry's
    // once, at padding-left alone.
    const before = cache.adoption_compares;
    cache.add(.{ .key = 1, .generation = 1 }, null, styles[MatchedPropertiesCache.per_key]);
    try testing.expect(styles[MatchedPropertiesCache.per_key].slots[box] == styles[0].slots[box]);
    try testing.expectEqual(@as(u32, css.computed_style.groups.lengths[box] + MatchedPropertiesCache.per_key), cache.adoption_compares - before);
    // A style equal to an entry still shares that entry's group: the value
    // compared first orders the compares, it decides none.
    const again = try styleOf(allocator, root, "display: flex; padding-left: 2px");
    defer again.release();
    cache.add(.{ .key = 1, .generation = 1 }, null, again);
    try testing.expect(again.slots[surround] == styles[1].slots[surround]);
    try testing.expectEqual(@as(usize, 0), again.groupsHeldAlone());
}

// ---------------------------------------------------------------------------
// Lane style1 b5: an element's own blocks, keyed and compared by content.
// ---------------------------------------------------------------------------

const own_source: css.cascade.Source = .{ .origin = .author, .element_attached = true, .per_element = true };

/// A lookup of one own block under `parent`, with `key` (null: its keyOf).
fn ownLookup(matched: *const [1]Matched, parent: *const ComputedStyle, key: ?u64) Lookup {
    return .{ .key = key orelse keyOf(matched, null, parent), .generation = 1, .matched = matched, .parent = parent };
}

fn ownMiss(cache: *MatchedPropertiesCache, matched: *const [1]Matched, parent: *const ComputedStyle, key: ?u64) !*ComputedStyle {
    var deps: css.cascade.Dependencies = .{};
    const style = try css.cascade.cascade(.{ .allocator = testing.allocator, .parent = parent, .dependencies = &deps }, matched);
    cache.add(ownLookup(matched, parent, key), deps, style);
    return style;
}

test "an own block corresponds by content: an equal block another element holds hits, and the owner's rewrite in place changes nothing the entry holds" {
    const cache = try MatchedPropertiesCache.create(testing.allocator);
    defer cache.destroy();
    var root = try rootStyle("font-size: 20px");
    defer root.block.deinit();
    defer root.style.release();
    var a = try css.declarations.DeclarationBlock.parse(.{ .allocator = testing.allocator }, "margin-left: 3px");
    defer a.deinit();
    var b = try css.declarations.DeclarationBlock.parse(.{ .allocator = testing.allocator }, "margin-left:3px");
    defer b.deinit();
    const ma = [1]Matched{.{ .block = &a, .source = own_source }};
    const mb = [1]Matched{.{ .block = &b, .source = own_source }};
    const first = try ownMiss(cache, &ma, root.style, null);
    defer first.release();
    try testing.expectEqual(keyOf(&ma, null, root.style), keyOf(&mb, null, root.style));
    const held = cache.find(ownLookup(&mb, root.style, null)) orelse return error.ExpectedHit;
    try testing.expect(held.firstDifference(first) == null);
    // a's block rewritten in place (CSSOM setProperty): same address, new
    // content, the hash reset.
    const old_key = keyOf(&ma, null, root.style);
    try testing.expect(try a.setProperty(.{ .allocator = testing.allocator }, "margin-left", "9px", ""));
    try testing.expect(keyOf(&ma, null, root.style) != old_key);
    // b still finds the entry a made, with a's old content ...
    try testing.expect(cache.find(ownLookup(&mb, root.style, null)) != null);
    // ... and a, looked up where its old content was, corresponds no more.
    try testing.expect(cache.find(ownLookup(&ma, root.style, old_key)) == null);
    try testing.expectEqual(@as(u32, 2), cache.hits);
}

test "under one key, own blocks that differ in importance, value, a url()'s base or a pending value's base do not correspond" {
    const Resolver = struct {
        prefix: []const u8,
        fn resolve(context: *const anyopaque, allocator: Allocator, raw: []const u8) ?[]u8 {
            const self: *const @This() = @ptrCast(@alignCast(context));
            return std.mem.concat(allocator, u8, &.{ self.prefix, raw }) catch null;
        }
    };
    const Case = struct { a: []const u8, b: []const u8, base_b: []const u8 = "https://one.test/" };
    const cases = [_]Case{
        .{ .a = "margin-left: 3px", .b = "margin-left: 3px !important" },
        .{ .a = "margin-left: 3px", .b = "margin-left: 4px" },
        .{ .a = "--a: 1px", .b = "--a: 2px" },
        .{ .a = "background-image: url(./a.png)", .b = "background-image: url(./a.png)", .base_b = "https://two.test/" },
        .{ .a = "--u: url(./a.png); background-image: var(--u)", .b = "--u: url(./a.png); background-image: var(--u)", .base_b = "https://two.test/" },
    };
    var root = try rootStyle("font-size: 20px");
    defer root.block.deinit();
    defer root.style.release();
    for (cases) |case| {
        const cache = try MatchedPropertiesCache.create(testing.allocator);
        defer cache.destroy();
        var blocks: [2]css.declarations.DeclarationBlock = undefined;
        for (&blocks, [_][]const u8{ case.a, case.b }, [_][]const u8{ "https://one.test/", case.base_b }) |*block, text, base| {
            const resolver: Resolver = .{ .prefix = base };
            const source = try css.style_values.ResourceSource.create(testing.allocator, .{ .base_url = base });
            defer source.unref();
            block.* = try css.declarations.DeclarationBlock.parse(.{ .allocator = testing.allocator, .resource_source = source, .url_resolver = .{ .context = &resolver, .resolve = Resolver.resolve } }, text);
        }
        defer for (&blocks) |*block| block.deinit();
        const ma = [1]Matched{.{ .block = &blocks[0], .source = own_source }};
        const mb = [1]Matched{.{ .block = &blocks[1], .source = own_source }};
        const first = try ownMiss(cache, &ma, root.style, 7);
        defer first.release();
        // The same block content, the same key: a hit (the entry is there).
        try testing.expect(cache.find(ownLookup(&ma, root.style, 7)) != null);
        if (cache.find(ownLookup(&mb, root.style, 7)) != null) {
            std.debug.print("\n'{s}' under {s} corresponded to '{s}'\n", .{ case.b, case.base_b, case.a });
            return error.TestUnexpectedResult;
        }
    }
}

/// ownLookup as the engine makes it for a resolution with an own block: the
/// content key and the shape key (Lookup.shape).
fn ownShaped(matched: *const [1]Matched, parent: *const ComputedStyle) Lookup {
    var lookup = ownLookup(matched, parent, null);
    lookup.shape = shapeOf(matched, null, parent);
    return lookup;
}

fn ownShapedMiss(cache: *MatchedPropertiesCache, matched: *const [1]Matched, parent: *const ComputedStyle) !*ComputedStyle {
    var deps: css.cascade.Dependencies = .{};
    const style = try css.cascade.cascade(.{ .allocator = testing.allocator, .parent = parent, .dependencies = &deps }, matched);
    cache.add(ownShaped(matched, parent), deps, style);
    return style;
}

/// Own blocks no other element holds (`margin-left: <from>px` and up), each
/// resolved and added, until the cache prunes; returns how many it took.
fn uniqueUntilPrune(cache: *MatchedPropertiesCache, parent: *const ComputedStyle, from: usize) !usize {
    var buffer: [64]u8 = undefined;
    var n: usize = 0;
    var last = cache.entries;
    while (n <= 2 * MatchedPropertiesCache.limit) : (n += 1) {
        var block = try css.declarations.DeclarationBlock.parse(.{ .allocator = testing.allocator }, try std.fmt.bufPrint(&buffer, "margin-left: {d}px", .{from + n}));
        defer block.deinit();
        const matched = [1]Matched{.{ .block = &block, .source = own_source }};
        (try ownShapedMiss(cache, &matched, parent)).release();
        if (cache.entries < last) return n + 1;
        last = cache.entries;
    }
    return error.NoPrune;
}

/// Rules' styles (adoption-only, keys of their own from `from` up) until the
/// cache prunes.
fn rulesUntilPrune(cache: *MatchedPropertiesCache, parent: *const ComputedStyle, from: usize) !void {
    var buffer: [64]u8 = undefined;
    var k: usize = 0;
    var last = cache.entries;
    while (k <= 2 * MatchedPropertiesCache.limit) : (k += 1) {
        const s = try styleOf(testing.allocator, parent, try std.fmt.bufPrint(&buffer, "margin-top: {d}px", .{k + 1}));
        defer s.release();
        cache.add(.{ .key = from + k, .generation = 1 }, null, s);
        if (cache.entries < last) return;
        last = cache.entries;
    }
    return error.NoPrune;
}

/// Whether an own block's content, first seen now, is kept: a second block
/// with the same content finds it.
fn firstSightingKept(cache: *MatchedPropertiesCache, parent: *const ComputedStyle, text: []const u8) !bool {
    const parse = css.declarations.DeclarationBlock.parse;
    var a = try parse(.{ .allocator = testing.allocator }, text);
    defer a.deinit();
    var b = try parse(.{ .allocator = testing.allocator }, text);
    defer b.deinit();
    const ma = [1]Matched{.{ .block = &a, .source = own_source }};
    const mb = [1]Matched{.{ .block = &b, .source = own_source }};
    (try ownShapedMiss(cache, &ma, parent)).release();
    return cache.find(ownShaped(&mb, parent)) != null;
}

test "a prune that finds the own-block entries served no hit: from then an own block's content is kept from its second sighting" {
    const allocator = testing.allocator;
    const cache = try MatchedPropertiesCache.create(allocator);
    defer cache.destroy();
    var scene: Scene = undefined;
    try scene.init("font-size: 20px", "display: flex; color: currentcolor");
    defer scene.deinit();
    const root = scene.parent;
    var buffer: [64]u8 = undefined;
    const parse = css.declarations.DeclarationBlock.parse;

    // Before any prune an own block's content is kept at its first sighting.
    try testing.expect(try firstSightingKept(cache, root, "padding-left: 1px"));
    // Own blocks no other element holds, until the cache prunes for one:
    // the prune finds many own-block entries and one that served.
    _ = try uniqueUntilPrune(cache, root, 1);
    const after_prune = cache.entries;
    // From here such a block gets no entry (its shape key keeps its
    // adoption-only entries, as before lane style1 b5): no further prune.
    for (0..2 * MatchedPropertiesCache.limit) |i| {
        var block = try parse(.{ .allocator = allocator }, try std.fmt.bufPrint(&buffer, "margin-left: {d}px", .{100000 + i}));
        defer block.deinit();
        const matched = [1]Matched{.{ .block = &block, .source = own_source }};
        (try ownShapedMiss(cache, &matched, root)).release();
    }
    try testing.expect(cache.entries <= after_prune + MatchedPropertiesCache.per_key);

    // A content that repeats: its first sighting leaves no entry, its
    // second makes one, its third is a hit.
    var blocks: [3]css.declarations.DeclarationBlock = undefined;
    for (&blocks) |*b| b.* = try parse(.{ .allocator = allocator }, "margin-left: 7777777px");
    defer for (&blocks) |*b| b.deinit();
    const m0 = [1]Matched{.{ .block = &blocks[0], .source = own_source }};
    const m1 = [1]Matched{.{ .block = &blocks[1], .source = own_source }};
    const m2 = [1]Matched{.{ .block = &blocks[2], .source = own_source }};
    const before = cache.entries;
    (try ownShapedMiss(cache, &m0, root)).release();
    try testing.expectEqual(before, cache.entries);
    try testing.expect(cache.find(ownShaped(&m1, root)) == null);
    (try ownShapedMiss(cache, &m1, root)).release();
    try testing.expectEqual(before + 1, cache.entries);
    try testing.expect(cache.find(ownShaped(&m2, root)) != null);

    // A rule's style is kept at its first sighting, as before: a rule's
    // block is one object for every element it matches.
    (try scene.miss(cache, root)).release();
    try testing.expect(cache.find(scene.lookup(root)) != null);
}

test "a prune that finds own-block entries serving hits, or too few of them to tell, leaves an own block's content kept at its first sighting" {
    const allocator = testing.allocator;
    var buffer: [64]u8 = undefined;
    {
        // Half the cache's limit in own-block contents, each held by two
        // elements: every entry serves a hit.
        const cache = try MatchedPropertiesCache.create(allocator);
        defer cache.destroy();
        var root = try rootStyle("font-size: 20px");
        defer root.block.deinit();
        defer root.style.release();
        for (0..MatchedPropertiesCache.limit / 2) |i| {
            try testing.expect(try firstSightingKept(cache, root.style, try std.fmt.bufPrint(&buffer, "margin-left: {d}px", .{i + 1})));
        }
        try rulesUntilPrune(cache, root.style, 1000);
        try testing.expect(try firstSightingKept(cache, root.style, "padding-left: 9px"));
    }
    {
        // A dozen own-block entries that served no hit among rules' styles:
        // too few to say what the page's own blocks do.
        const cache = try MatchedPropertiesCache.create(allocator);
        defer cache.destroy();
        var root = try rootStyle("font-size: 20px");
        defer root.block.deinit();
        defer root.style.release();
        for (0..12) |i| {
            var block = try css.declarations.DeclarationBlock.parse(.{ .allocator = allocator }, try std.fmt.bufPrint(&buffer, "margin-left: {d}px", .{i + 1}));
            defer block.deinit();
            const matched = [1]Matched{.{ .block = &block, .source = own_source }};
            (try ownShapedMiss(cache, &matched, root.style)).release();
        }
        try rulesUntilPrune(cache, root.style, 1000);
        try testing.expect(try firstSightingKept(cache, root.style, "padding-left: 9px"));
    }
}

test "the key tells apart matched blocks that differ only in scope proximity" {
    // CSS Cascade 6 3.1: proximity decides between equal specificities, so
    // the same blocks at another proximity can cascade differently. The
    // compare on a hit (`corresponds`, the whole Source) rejects them; the
    // key keeps them under different keys rather than one bucket.
    var block = try css.declarations.DeclarationBlock.parse(.{ .allocator = testing.allocator }, "color: green");
    defer block.deinit();
    const near = [_]Matched{.{ .block = &block, .source = .{ .origin = .author, .order = 1, .scope_proximity = 1 } }};
    const far = [_]Matched{.{ .block = &block, .source = .{ .origin = .author, .order = 1, .scope_proximity = 2 } }};
    const unscoped = [_]Matched{.{ .block = &block, .source = .{ .origin = .author, .order = 1 } }};
    try testing.expect(keyOf(&near, null, null) != keyOf(&far, null, null));
    try testing.expect(keyOf(&near, null, null) != keyOf(&unscoped, null, null));
    try testing.expect(shapeOf(&near, null, null) != shapeOf(&far, null, null));
}
