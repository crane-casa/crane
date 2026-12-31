//! A Document's shared attribute blocks: the cache its parsers share
//! through, and its lifetime (lane nd2 batch 5; plan-v2 A3's follow-up).
//!
//! Elements with equal attribute sets share one immutable block
//! (dom.element_data.AttributeList), which a parser gets from a content-keyed
//! table (dom.element_data.SharingCache). This file says whose table that
//! is and how long it lives. No page sees which elements share, and no
//! specification says it: it is memory against memory. The table finds the
//! block of an element that is like one before it, and it costs its slots
//! and keeps blocks that no element has any more.
//!
//! The cache is the DOCUMENT's (a pointer in its
//! InteractionState), every parser run of the document shares through it -
//! its own parse, document.write, the fragment parsers (innerHTML,
//! insertAdjacentHTML, createContextualFragment, setHTMLUnsafe), an XML
//! parse. A run that is still going when the cache's time is
//! over keeps it until it ends (`Run`).
//!
//! WHEN IT BEGINS AND ENDS (GitHub #2343). It begins with the first element with an attribute that a parser makes for the
//! document, and it ends when the page has come to rest: where the window's event loop has had nothing to run for a while
//! and lets go of all that its documents keep to save work alone (event_loop.zig `releaseMemoryWhenIdle`), or when the
//! system is short of memory (platform_events.zig). So it has no clock and no timer of its own, nothing wakes for it, and its
//! memory goes back to the system with the rest. The next parse makes a new one.
//!
//! Why then, by a count of December 30, 2026: 47 recorded public pages, each loaded and then used as a person begins to (122,000 lists of
//! attributes, made by 4,300 runs of a parser for 2,000 documents). For each rule, the elements that got a block of their own although a run before
//! had made it, and what the caches held for themselves, in KB times seconds, a page left alone for ten seconds at the end:
//!
//! | the cache ends                              | lost  | KB s   |
//! | with its document                           | 0     | 62,000 |
//! | with each run                               | 7,070 | 4,900  |
//! | 50 ms after the last run                    | 1,860 | 5,400  |
//! | 200 ms after it                             | 1,490 | 6,500  |
//! | 1 s after it                                | 700   | 11,100 |
//! | 5 s after it                                | 540   | 29,100 |
//! | at a collection                             | 2,240 | 4,300  |
//! | at a collection, unless used since the last | 1,500 | 12,300 |
//! | when the page rests                         | 750   | 4,400  |
//!
//! With each answer of the network 80 ms late it is the same: 1,030 at 6,800 against 1,160 at 7,600 for 200 ms after the last run. A page
//! that works sets more markup, soon or late, and one that has nothing to do sets none until somebody does something with it: a time since
//! the last run says neither. What is held is the table of the texts most of all (element_data.zig `SourceMemo`, 16 KB).
//!
//! A PAGE THAT NEVER RESTS, which draws something at every frame. If it sets markup again and again, that does not make the table grow: each
//! time that it would, it lets go of every block that no element holds any more (SharingCache.grow). With a hundred rows at each frame, no
//! two of them ever the same, it had 702 blocks at the most in 1,501 frames, and 148,702 were made. But a table that was large once is
//! not filled again soon: 20,000 different rows, shown once, left 20,042 blocks in 65,536 places for as long as such a page ran. So a table
//! of more than `DocumentCache.small` blocks is looked through behind a collection as well, for no block goes out of use but by one: that
//! page had 42 blocks in 256 places after the second look (December 30, 2026).
//!
//! In a realm with no event loop (an engine-less test's) nobody would say that the page rests: there the cache ends with its
//! run.
//!
//! OWNERSHIP. The cache is held by its Document (`owner`, until the document's end or the cache's) and by the parser runs that
//! share through it (`users`), and is freed when the last lets go. The Document's end (document_state.InternalState.deinit)
//! lets go of every block; a run still pinned has the emptied cache until it ends, and shares nothing more. Those that have a
//! Document are in a list of their Browser's (`Kept`), by which `releaseAll` finds them.
const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const runtime = @import("runtime");
const element_data = @import("element_data.zig");
const document_state = @import("document_state.zig");

const SharingCache = element_data.SharingCache;

/// The caches of a Browser's documents (its scope's `.attribute_block_caches`). Each leaves with its document, before the scope
/// ends.
pub const Kept = struct {
    first: ?*DocumentCache = null,

    pub fn init(_: std.mem.Allocator) Kept {
        return .{};
    }

    pub fn deinit(self: *Kept) void {
        if (builtin.mode == .debug) invariant.assert(self.first == null, @src());
    }

    fn add(self: *Kept, cache: *DocumentCache) void {
        cache.after = self.first;
        if (self.first) |first| first.before = cache;
        self.first = cache;
    }

    fn remove(self: *Kept, cache: *DocumentCache) void {
        if (cache.before) |before| before.after = cache.after else self.first = cache.after;
        if (cache.after) |after| after.before = cache.before;
        cache.before = null;
        cache.after = null;
    }
};

/// The caches of `scope`'s Browser go: its window's loop has been idle, or the system is short of memory. One that a run
/// shares through (a parser that waits for a script) goes when that run ends. On the window agent's thread, between tasks.
pub fn releaseAll(scope: *runtime.BrowserScope) void {
    const kept = scope.existingTable(.attribute_block_caches, Kept) orelse return;
    var next = kept.first;
    while (next) |cache| {
        next = cache.after;
        if (cache.users == 0) cache.end() else cache.is_over = true;
    }
}

/// A collection is over, and what one before it found dead is freed: the large tables of `scope`'s Browser let go of the blocks that went out
/// of use with it (`DocumentCache.look`). On the window agent's thread, between tasks.
pub fn collectionOver(scope: *runtime.BrowserScope) void {
    const kept = scope.existingTable(.attribute_block_caches, Kept) orelse return;
    var next = kept.first;
    while (next) |cache| : (next = cache.after) cache.look();
}

/// How many documents of `scope`'s Browser have a cache (tests).
pub fn count(scope: *runtime.BrowserScope) usize {
    const kept = scope.existingTable(.attribute_block_caches, Kept) orelse return 0;
    var caches: usize = 0;
    var next = kept.first;
    while (next) |cache| : (next = cache.after) caches += 1;
    return caches;
}

/// One Document's cache (the file's comment).
pub const DocumentCache = struct {
    /// The blocks, by content.
    blocks: SharingCache = .{},
    /// The Document's Browser's: its allocator made this block.
    scope: *runtime.BrowserScope,
    /// The Document's slot for this cache, while the Document has it; null
    /// once it let go - at its end, or the cache's.
    owner: ?*document_state.InteractionState,
    /// The caches beside it in its Browser's list (`Kept`), while it has a Document.
    before: ?*DocumentCache = null,
    after: ?*DocumentCache = null,
    /// The parser runs sharing through the cache now.
    users: u32 = 0,
    /// Its time was over while a run was using it: it goes with its last run.
    is_over: bool = false,
    /// How many collections go by between two looks at the table (`look`), and how many of them are to go by yet.
    apart: u8 = 0,
    left: u8 = 0,

    /// How many blocks a table may have that nobody looks through (`look`): they and their places are less than the texts beside them. Whether
    /// a page finds fewer blocks again for a look at smaller tables, no count could tell: the saved pages and Speedometer's to-do lists made
    /// 12,790 to 12,797 blocks with any number from 0 to 1,024, and 12,791 with no look.
    pub const small = 256;
    /// The most collections between two looks.
    const most_apart = 32;

    fn create(scope: *runtime.BrowserScope, owner: *document_state.InteractionState) error{OutOfMemory}!*DocumentCache {
        const kept = try scope.table(.attribute_block_caches, Kept);
        const self = try scope.satelliteAllocator().create(DocumentCache);
        self.* = .{ .scope = scope, .owner = owner };
        owner.attribute_blocks = self;
        kept.add(self);
        return self;
    }

    /// A collection is over. A table of more than `small` blocks lets go of those that no element holds any more. A pass over a table whose blocks
    /// are all in use is for nothing, so each one that finds less than half of them out of use is followed by a pause twice as long.
    fn look(self: *DocumentCache) void {
        if (self.blocks.count <= small) return;
        if (self.left > 0) {
            self.left -= 1;
            return;
        }
        const had = self.blocks.count;
        self.apart = if (self.blocks.letGoOfUnheld() * 2 >= had) 0 else @min(most_apart, self.apart * 2 + 1);
        self.left = self.apart;
    }

    /// The Document lets go of the cache - its end, or the cache's: the
    /// table's holds on its blocks end (a block no element holds is freed),
    /// and the cache is freed unless a run still points at it.
    pub fn end(self: *DocumentCache) void {
        if (self.owner) |owner| {
            invariant.assert(owner.attribute_blocks == self, @src());
            owner.attribute_blocks = null;
            self.owner = null;
            if (self.scope.existingTable(.attribute_block_caches, Kept)) |kept| kept.remove(self);
        }
        self.blocks.deinit();
        if (self.users == 0) self.scope.satelliteAllocator().destroy(self);
    }

    /// A run stops sharing through the cache, in a realm that has an event loop or not.
    fn leave(self: *DocumentCache, has_loop: bool) void {
        self.users -= 1;
        if (self.users == 0 and (self.owner == null or self.is_over or !has_loop)) self.end();
    }
};

/// A parser run's share in its document's cache: `begin` when the run
/// starts, `blocks()` for each element it makes ("create an element for a
/// token": dom.element_attributes.setParsed), `end` on every path the run
/// ends by - finished, aborted, replaced, failed. Between the first
/// `blocks()` and `end` the cache stays, though the page rests meanwhile.
pub const Run = struct {
    /// The document whose cache the run shares through, until the run has
    /// looked it up (once: `join`); null for a run with none.
    document: ?*runtime.Instance = null,
    /// `document`'s slab generation at `begin`: a scripted parser can
    /// outlive its document.
    generation: u64 = 0,
    cache: ?*DocumentCache = null,
    /// The document's realm has an event loop, which says when the page rests.
    has_loop: bool = false,

    /// A run for `document` - the parsed document, or a fragment
    /// parse's context element's node document (whose cache a template's
    /// contents and a declarative shadow root, made by the same run, share
    /// through too). Null: the run's elements share nothing.
    pub fn begin(document: ?*runtime.Instance) Run {
        const doc = document orelse return .{};
        return .{ .document = doc, .generation = runtime.SlabAllocator.generationOf(doc) };
    }

    /// The table the run's next element takes its block from, or null: the
    /// element's list is then its own. The same table for the whole run,
    /// unless its document ends first.
    pub inline fn blocks(self: *Run) ?*SharingCache {
        if (self.cache) |cache| return if (cache.owner != null) &cache.blocks else null;
        if (self.document == null) return null;
        return self.join();
    }

    /// The run's first element with attributes: find the document's cache,
    /// or make it. Once a run - a failure leaves the run with none.
    noinline fn join(self: *Run) ?*SharingCache {
        const document = self.document.?;
        self.document = null;
        if (runtime.SlabAllocator.generationOf(document) != self.generation) return null;
        const state = document_state.Registry.get(document) orelse return null;
        const shared = state.ensureInteractionState() catch return null;
        const cache = shared.attribute_blocks orelse DocumentCache.create(.ofInstance(document), shared) catch return null;
        self.has_loop = document.ctx.hasEventLoop();
        cache.users += 1;
        self.cache = cache;
        return &cache.blocks;
    }

    /// The run is over. Safe to call again, and for a run that never
    /// shared.
    pub fn end(self: *Run) void {
        self.document = null;
        const cache = self.cache orelse return;
        self.cache = null;
        cache.leave(self.has_loop);
    }
};
