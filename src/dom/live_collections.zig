//! HTMLCollection's live filters, as the seam other impls create them through.
//!
//! `children` is ParentNode's attribute, but what it returns - "an
//! HTMLCollection collection rooted at this matching only element children" -
//! is a collection HTMLCollection maintains: it re-reads the tree whenever the
//! tree has changed since its last read. ParentNode may not reach into
//! HTMLCollection's impl to set that up, so HTMLCollection installs its filters
//! here when it creates a collection - necessarily before anyone holds one to
//! make live - and ParentNode asks for the one it needs. The same shape as
//! `abort_algorithms.zig`.
//!
//! lint-impls: hook for HTMLCollection
const process_start = @import("process_start.zig");
const Hook = @import("hook.zig").Hook;
const tree_ordered_map = @import("tree_ordered_map.zig");

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const runtime = @import("runtime");
const NodeBase = @import("node_base.zig").NodeBase;
const kept_lists = @import("kept_lists.zig");
const NameAnswers = @import("name_answers.zig").NameAnswers;

/// A document version covers tree, attribute and character data mutations,
/// adoption included, and the form association changes that are not
/// mutations (refcount.formAssociationChanged), and nothing else (a free is
/// not a mutation). The
/// refcount owner updates it at those mutation boundaries. Null means no live
/// document version is available - none, or a document whose teardown has
/// begun: always recompute.
pub fn treeVersion(document: *runtime.Instance) ?u64 {
    return @import("refcount.zig").treeVersion(document);
}

/// The document's number of what its forms hold (refcount.DocumentCounts.forms), and the same for something found now, of the
/// form or the fieldset `of`, and kept, by a walk that passed controls that name their forms by `ids` (dom.form_watch.idBit).
pub fn formsVersion(document: *runtime.Instance) ?u64 {
    return @import("refcount.zig").formsVersion(document) orelse return null;
}
pub fn watchForms(document: *runtime.Instance, of: ?*const NodeBase, ids: u32) ?u64 {
    return @import("refcount.zig").watchForms(document, of, ids) orelse return null;
}

/// The document's number of the elements that it has, and of what lists ask them for, while a list stands by it (dom.list_watch), and the
/// same for a list that is found now, below `root`.
const list_watch = @import("list_watch.zig");
fn listVersion(document: *runtime.Instance, by_attributes: bool) ?u64 {
    return @import("refcount.zig").listVersion(document, by_attributes);
}
fn watchList(document: *runtime.Instance, root: *const NodeBase, asks: list_watch.Asks) ?u64 {
    return @import("refcount.zig").watchList(document, root, asks);
}

/// The traced slot a live collection's wrapper keeps its root's opaque root
/// in (dom.node_holds.MemberHold; refcount design 5h). One slot for every kind
/// of collection, HTMLCollection's and NodeList's.
pub const root_slot: @import("engine").TracedSlot = .{ .name = "live-collection:root" };

/// A teardown check, not a hold: a cached entry, or a root a collection
/// reads. A mutation invalidates the cache before a removed node can be
/// reused. The collection's hold on its root is a node_holds.MemberHold.
pub const Link = extern struct {
    instance: *runtime.Instance,
    generation: u64,

    pub fn to(instance: *runtime.Instance) Link {
        return .{ .instance = instance, .generation = runtime.SlabAllocator.generationOf(instance) };
    }

    /// The instance while its slot holds it, its teardown has not finished
    /// and - an object script reached - the collector has not taken its
    /// wrapper. The generation and the lifecycle bits are both in the slot's
    /// stamp (runtime.SlabAllocator, runtime.instance_lifecycle): no
    /// registry read. Every read of a cached entry or cursor makes this
    /// check, because the tree version does not move on frees
    /// (refcount.nodeFreed).
    ///
    /// A cached collection whose wrapper the collector took waits for its
    /// finalizer at the agent's next safe point, its slot still its own: it
    /// reads as gone from the collection's pause on
    /// (instance_lifecycle.isCleanedUpOrCollected), so the document's caches
    /// (kept_lists.Table, tree_ordered_map `cachedCollection`) make a new one
    /// instead of handing script the dropped one with a new wrapper and
    /// none of what its old wrapper carried (lane nl687, GitHub #687). A
    /// node is never marked so (its wrapper's end is `wrapper_gone`'s).
    pub fn get(self: Link) ?*runtime.Instance {
        return if (runtime.instance_lifecycle.isStillOffered(self.instance, self.generation)) self.instance else null;
    }

    /// `get` for a registry's weak link that hands its node out (refcount
    /// step 5i: a form's named-element cache and past names never count):
    /// once weak references see garbage, a node of a garbage tree reads as
    /// gone too (dom.refcount.weakLinkLive).
    pub fn getWeak(self: Link) ?*runtime.Instance {
        const instance = self.get() orelse return null;
        if (!@import("refcount.zig").weakLinkLive(instance, self.generation)) return null;
        return instance;
    }
};

/// The nodes of `links` from `from` on, in order: as many as `nodes` has room for, and how many there were before a link whose node is
/// gone (`Link.get`).
pub fn runOf(links: []const Link, from: usize, nodes: []*const NodeBase) u32 {
    const rest = links[@min(from, links.len)..];
    const count = @min(rest.len, nodes.len);
    for (rest[0..count], nodes[0..count], 0..) |link, *node, at| node.* = @import("node_base.zig").ofState((link.get() orelse return @intCast(at)).state);
    return @intCast(count);
}

/// The first place from `from` on whose link is to `node`.
pub fn placeOf(links: []const Link, node: *const NodeBase, from: usize) ?u32 {
    const wanted = node.registeredInstance() orelse return null;
    const start = @min(from, links.len);
    for (links[start..], start..) |link, at| {
        if (link.instance == wanted and link.get() != null) return @intCast(at);
    }
    return null;
}

/// The elements that a collection was filled with, in its own State: the first two in the list itself, and more of them in an array, which
/// stays from one filling to the next. What a page asks of one row of a table finds an element or two (`row.getElementsByClassName('cell')`).
pub const LinkList = struct {
    kept: extern union { few: [most_few]Link, many: [*]Link } = undefined,
    len: u32 = 0,
    /// How many there is room for.
    room: u32 = most_few,

    pub const most_few = 2;
    const least_many = 8;

    pub inline fn slice(self: *const LinkList) []const Link {
        return if (self.room == most_few) self.kept.few[0..self.len] else self.kept.many[0..self.len];
    }

    pub fn append(self: *LinkList, allocator: std.mem.Allocator, links: []const Link) error{OutOfMemory}!void {
        const len = self.len + links.len;
        if (len > self.room) try self.grow(allocator, len);
        const all: [*]Link = if (self.room == most_few) &self.kept.few else self.kept.many;
        @memcpy(all[self.len..len], links);
        self.len = @intCast(len);
    }

    fn grow(self: *LinkList, allocator: std.mem.Allocator, len: usize) error{OutOfMemory}!void {
        const room = @max(least_many, 2 * @as(usize, self.room), len);
        const many = try allocator.alloc(Link, room);
        @memcpy(many[0..self.len], self.slice());
        const count = self.len;
        self.deinit(allocator);
        self.* = .{ .kept = .{ .many = many.ptr }, .len = count, .room = @intCast(room) };
    }

    /// The last one first.
    pub fn reverse(self: *LinkList) void {
        std.mem.reverse(Link, if (self.room == most_few) self.kept.few[0..self.len] else self.kept.many[0..self.len]);
    }

    /// No element: the array stays.
    pub fn clear(self: *LinkList) void {
        self.len = 0;
    }

    pub fn deinit(self: *LinkList, allocator: std.mem.Allocator) void {
        if (self.room != most_few) allocator.free(self.kept.many[0..self.room]);
        self.* = .{};
    }

    /// The bytes of the array.
    pub fn outsideBytes(self: *const LinkList) usize {
        return if (self.room == most_few) 0 else self.room * @sizeOf(Link);
    }
};

/// What a node's tree node names as its node document - a document names
/// itself - as a key `IndexCache.fresh` compares (NodeBase.documentKey).
fn documentKey(root_base: *const NodeBase) usize {
    if (root_base.node_type == NodeBase.DOCUMENT_NODE) return root_base.keyAsDocument();
    return root_base.documentKey();
}

/// The root's CURRENT node document, so adoption cannot reuse the old
/// document's version even if both documents happen to have the same number.
///
/// Read from the root's own node word (NodeBase.documentInstance, with its net documentIsLive) -
/// what Node's nodeType and ownerDocument getters answer, without a call through the generated
/// interface for each: every read after a mutation asks (lane ins653, GitHub #653).
pub fn nodeDocument(root: *runtime.Instance) ?*runtime.Instance {
    const base = @import("instance_bridge.zig").getNodeBase(root) orelse return null;
    if (base.node_type == NodeBase.DOCUMENT_NODE) return root;
    const document = base.documentInstance() orelse return null;
    // A document freed under a node that names it reads as none, as ownerDocument's
    // InvalidStateError did through `catch null`.
    if (!base.documentIsLive()) return null;
    return document;
}

/// The state of its root's document that something was found in below the root: what was found stands while the document's number of that
/// has not moved. For a collection that keeps no cursor (`IndexCache` is this and one), and for the reasons that `IndexCache.fresh` gives.
pub const Seen = struct {
    /// What the root named as its document then (`documentKey`). 0: nothing is known.
    key: usize = 0,
    version: u64 = 0,
    /// Set with `key`.
    document: Link = undefined,

    /// Which of a document's numbers: that of its tree, attributes and data (`treeVersion`), that of what its forms hold
    /// (`formsVersion`), or those that move with an element that comes or goes, and with a change of an attribute that a list is of
    /// (dom.list_watch).
    pub const Number = enum { tree, forms, elements, attributes };

    /// What is found below `root` from here on is known by the document's `number` as it is now. `asks`: what the elements are asked for,
    /// for the last two numbers; who takes one of those says when it ends (`end`). False: there is no document to ask.
    pub fn begin(self: *Seen, number: Number, root: *const NodeBase, asks: list_watch.Asks) bool {
        self.* = .{};
        const document = nodeDocument(root.instance()) orelse return false;
        const key = documentKey(root);
        if (key == 0) return false;
        const version = switch (number) {
            .tree => treeVersion(document),
            .forms => watchForms(document, root, 0),
            .elements, .attributes => watchList(document, root, asks),
        } orelse return false;
        self.* = .{ .key = key, .version = version, .document = .to(document) };
        return true;
    }

    /// What was found by `number` is found again, or nobody asks for it any more: its document has one list less to watch for.
    pub fn end(self: *Seen, number: Number) void {
        if (self.key == 0) return;
        const seen = self.*;
        self.* = .{};
        if (number != .elements and number != .attributes) return;
        if (runtime.SlabAllocator.generationOf(seen.document.instance) != seen.document.generation) return;
        @import("refcount.zig").unwatchList(seen.document.instance, number == .attributes, seen.version);
    }

    /// Whether it is as it was.
    pub inline fn isStill(self: *const Seen, number: Number, root: *const NodeBase) bool {
        const is_document = root.node_type == NodeBase.DOCUMENT_NODE;
        const key = if (is_document) root.keyAsDocument() else root.documentKey();
        if (self.key == 0 or key != self.key) return false;
        // The key is an address: a root that is its own document is the one
        // `begin` read, and another's may have another document there now.
        const document = if (is_document) @constCast(root) else named: {
            if (runtime.SlabAllocator.generationOf(self.document.instance) != self.document.generation) return false;
            break :named root.documentBase() orelse return self.isStillByRegistry(number);
        };
        const counts = @import("refcount.zig").countsOfDocumentNode(document) orelse return false;
        const now: u64 = switch (number) {
            .tree => counts.version.tree,
            .forms => counts.forms,
            .elements, .attributes => counts.lists.version(number == .attributes),
        };
        if (builtin.mode == .debug) invariant.assert((now == self.version) == self.isStillByRegistry(number), @src());
        return now == self.version;
    }

    /// `isStill` for a document that has no node of its own, once the keys
    /// agree.
    noinline fn isStillByRegistry(self: *const Seen, number: Number) bool {
        if (runtime.SlabAllocator.generationOf(self.document.instance) != self.document.generation) return false;
        return switch (number) {
            .tree => treeVersion(self.document.instance),
            .forms => formsVersion(self.document.instance),
            .elements, .attributes => listVersion(self.document.instance, number == .attributes),
        } == self.version;
    }
};

/// What a list found of its elements, and for which state of its root's tree. It is in the collection's own State; and of a list that has no
/// instance (codegen's held_results.zig, "Kept objects") in the rare data of the element that the list is of (node_rare_data's `found_list`).
pub const Found = struct {
    /// The state of the root's document that `elements` were found in.
    seen: Seen = .{},
    /// By link: what was found stands across reads (`Link.get`). All of them, or the first ones, up to the one that script asked for last.
    elements: LinkList = .{},
    /// Where script's names were found among `elements`.
    answers: NameAnswers = .{},
    /// Which of the document's numbers they stand by, and that script asks for them by their names, so that they stand no longer than those
    /// do.
    by: Seen.Number = .tree,
    by_name: bool = false,
    complete: bool = true,
    /// Debug: the tree version that `elements` were last compared with a walk at.
    checked_at: if (builtin.mode == .debug) ?u64 else void = if (builtin.mode == .debug) null else {},
    /// Debug: how many reads what was found has answered, of which some look again (`isChecked`).
    reads: if (builtin.mode == .debug) u32 else void = if (builtin.mode == .debug) 0 else {},

    /// Debug: whether the read that `elements` answers now is one that looks for them again, to see that they stand: the first, the
    /// second, the fourth and so on. A look allocates, and that is dear in a test (the allocator keeps where each block was asked for).
    pub fn isChecked(self: *Found) bool {
        self.reads +%= 1;
        return std.math.isPowerOfTwo(self.reads);
    }

    /// What is found below `root` from here on stands by the document's number `by`, for a list that asks its elements for `asks`. False:
    /// there is no document to ask.
    pub fn begin(self: *Found, by: Seen.Number, root: *const NodeBase, asks: list_watch.Asks) bool {
        self.endStanding();
        self.by = by;
        return self.seen.begin(by, root, asks);
    }

    /// Its document has one list less to watch for. Before the end of what may be the document's last hold, too.
    pub fn endStanding(self: *Found) void {
        self.seen.end(self.by);
    }

    /// Whether what was found is what the list has now.
    pub inline fn stands(self: *const Found, root: *const NodeBase) bool {
        return self.seen.isStill(self.by, root);
    }

    pub fn deinit(self: *Found, allocator: std.mem.Allocator) void {
        self.endStanding();
        self.elements.deinit(allocator);
        self.answers.deinit(allocator);
    }

    /// What was found stands no longer. The memory of it stays.
    pub fn clear(self: *Found) void {
        self.endStanding();
        self.elements.clear();
        self.answers.end();
        self.complete = true;
        if (builtin.mode == .debug) self.reads = 0;
    }

    /// The bytes of the array that more than a few elements are in.
    pub fn outsideBytes(self: *const Found) usize {
        return self.elements.outsideBytes();
    }

    /// Whether nothing of it is in a block of its own.
    pub fn isInPlace(self: *const Found) bool {
        return self.outsideBytes() == 0 and self.answers.table == null;
    }
};

/// DOM's live view, amortized across unchanged reads. As in Blink's
/// core/dom/collection_index_cache.h (NodeCount/NodeAt), remember a cursor
/// and the length independently. The walk supplies first() and next(node).
/// No engine, allocation, mutation observer, or process-global cache state.
pub const IndexCache = struct {
    version: ?u64 = null,
    document: ?Link = null,
    /// `documentKey` of the root when `document` was read (`keyDocument`);
    /// 0 until then. The cheap half of `fresh`.
    document_key: usize = 0,
    length: ?u32 = null,
    last: ?Link = null,
    last_index: u32 = 0,

    /// Call before EACH read, with the producer's saved root generation.
    /// Returns true only when all cached information is still usable.
    pub fn begin(self: *IndexCache, root: Link, document: ?*runtime.Instance, version: ?u64) bool {
        const root_live = root.get() != null;
        // Drop invalidated state before inspecting old links. In particular,
        // adoption must not dereference the previous document just to discard it.
        if (root_live and version != null and version == self.version and document != null) {
            if (self.document) |link| {
                if (link.instance == document.? and link.get() != null) {
                    const last_live = if (self.last) |last| last.get() != null else true;
                    if (last_live) return true;
                }
            }
        }
        self.* = .{};
        if (root_live and document != null and version != null) {
            self.document = Link.to(document.?);
            self.version = version;
        }
        return false;
    }

    /// Whether everything cached is still usable, checked cheaply enough for
    /// every indexed read: the root - alive, its collection holds it
    /// (node_holds.MemberHold), and `root_base` is its tree node - still
    /// names the document `begin` read, that document is the same slab slot,
    /// and its tree version has not moved. No registry read against `begin`'s
    /// six: the version is read from the document's own node; false sends the
    /// caller to `begin`.
    ///
    /// Every mutation and adoption of a node of the document moves the
    /// version, so a true answer says the walk the cache remembers is still
    /// the tree's: no node entered or left the root's subtree. Frees do not
    /// move it (refcount.nodeFreed), and need not: a node the cache
    /// remembers is in the root's subtree, and the collection being read
    /// keeps its root (node_holds.MemberHold: an edge from its wrapper), so
    /// the root's tree is not garbage and no teardown of it has begun. A node
    /// leaves a tree that is not garbage only by removal, which moves the
    /// version before the node can be freed. A document's own teardown
    /// takes its counts first (Document's deinitOwn runs before Node's
    /// deinit tears its tree down), so its version reads null from then
    /// on. Each cached entry is still read through `Link.get`, which sees
    /// a teardown that has finished.
    pub inline fn fresh(self: *const IndexCache, root_base: *const NodeBase) bool {
        return self.freshBy(.tree, root_base);
    }

    /// `fresh` for what was found of a form, by its controls, which a mutation that can touch no form leaves as it is: the
    /// cache's version is the document's number of that (`watchForms`). The same words hold of it: a control or an image
    /// enters or leaves the tree only by a mutation that moves the number.
    pub inline fn freshForms(self: *const IndexCache, root_base: *const NodeBase) bool {
        return self.freshBy(.forms, root_base);
    }

    /// `fresh` for a list of what has an attribute (`beginList`).
    pub inline fn freshList(self: *const IndexCache, root_base: *const NodeBase) bool {
        return self.freshBy(.attributes, root_base);
    }

    inline fn freshBy(self: *const IndexCache, comptime number: Seen.Number, root_base: *const NodeBase) bool {
        return (self.seen() orelse return false).isStill(number, root_base);
    }

    inline fn seen(self: *const IndexCache) ?Seen {
        if (self.document_key == 0) return null;
        return .{ .key = self.document_key, .version = self.version orelse return null, .document = self.document orelse return null };
    }

    /// `begin` and `keyDocument` for a list that asks its elements for `asks`, an attribute at least, found from here on again below
    /// `root_base`: it stands until an element comes or goes, or has another answer (`freshList`). Who has it says when it ends.
    pub fn beginList(self: *IndexCache, root_base: *const NodeBase, asks: list_watch.Asks) void {
        self.endList();
        var now: Seen = .{};
        if (now.begin(.attributes, root_base, asks)) self.* = .{ .version = now.version, .document = now.document, .document_key = now.key };
    }

    pub fn endList(self: *IndexCache) void {
        if (self.seen()) |known| {
            var ended = known;
            ended.end(.attributes);
        }
        self.* = .{};
    }

    /// After `begin`: remember the document key of the root whose document
    /// `begin` read, for `fresh`.
    pub fn keyDocument(self: *IndexCache, root_base: *const NodeBase) void {
        self.document_key = if (self.document != null) documentKey(root_base) else 0;
    }

    pub fn remember(self: *IndexCache, index: u32, node: *runtime.Instance) void {
        self.last = Link.to(node);
        self.last_index = index;
    }

    pub fn item(self: *IndexCache, walk: anytype, index: u32) ?*runtime.Instance {
        if (self.length) |length| if (index >= length) return null;
        var offset: u32 = 0;
        var node: ?*runtime.Instance = null;
        if (self.last) |link| {
            if (index >= self.last_index) {
                // `begin` or `fresh` validated the cache against an unmoved
                // tree version for this read, or it would hold no cursor.
                node = link.get();
                if (node != null) offset = self.last_index;
            }
        }
        if (node == null) node = walk.first();
        var previous: ?*runtime.Instance = null;
        while (node) |current| : (offset += 1) {
            if (offset == index) {
                self.remember(offset, current);
                return current;
            }
            previous = current;
            node = walk.next(current);
        }
        if (previous) |last| self.remember(offset - 1, last);
        self.length = offset;
        return null;
    }

    pub fn count(self: *IndexCache, walk: anytype) u32 {
        if (self.length) |length| return length;
        _ = self.item(walk, std.math.maxInt(u32));
        return self.length.?;
    }
};

/// The items a collection's count walked, kept beside its `IndexCache`, so
/// an indexed read after a count costs one load in whatever order script
/// reads: Blink's CollectionItemsCache (core/html/collection_items_cache.h:
/// NodeCount fills `cached_list_`, NodeAt reads it while `list_valid_`),
/// WebKit's CollectionIndexCache (Source/WebCore/dom/CollectionIndexCache.h:
/// computeNodeCountUpdatingListCache fills `m_cachedList`), Gecko's
/// nsContentList (`mElements`, filled by PopulateSelf). A cursor alone walks
/// again from the first item whenever the index goes down: `l[i % 20]` of
/// getElementsByName walked a fifth of the document per read (GitHub #552).
///
/// The list belongs with the index cache it was counted under: its owner
/// drops it (`drop`) whenever that cache begins again (a moved tree version,
/// an adopted root) or is reset, so it is never read across a change - the
/// same validity `fresh` gives the cursor. Its entries are links (a teardown
/// check, not a hold), as the cursor is. The buffer is kept across drops, so
/// a list counted after every change reuses it. Kept out of the index cache
/// itself: a collection that never counts this way (every childNodes list)
/// pays nothing for it - 32 bytes more in each NodeList's state read 57
/// bytes more per childNodes list on 53,000 elements (the Mac memory pass of
/// a1bf44dbc).
pub const ItemList = struct {
    items: std.ArrayList(Link) = .empty,
    /// `items` holds every item in tree order: `count` walked them all since
    /// the index cache last began.
    complete: bool = false,

    /// Forget the items (the owner's index cache began again or was reset).
    pub fn drop(self: *ItemList) void {
        self.items.clearRetainingCapacity();
        self.complete = false;
    }

    /// The bytes this list keeps outside itself: its buffer, which `drop`
    /// keeps.
    pub fn outsideBytes(self: *const ItemList) usize {
        return self.items.capacity * @sizeOf(Link);
    }

    /// The number of items, keeping each one walked; `cache` is the index
    /// cache it was counted under. Out of memory, the count is the index
    /// cache's alone, as before.
    pub fn count(self: *ItemList, cache: *IndexCache, allocator: std.mem.Allocator, walk: anytype) u32 {
        if (self.complete) return @intCast(self.items.items.len);
        // A list kept for a cache with no document version to check it
        // against would be read across changes: none is kept.
        if (cache.version == null) return cache.count(walk);
        self.items.clearRetainingCapacity();
        var node = walk.first();
        while (node) |current| : (node = walk.next(current)) {
            self.items.append(allocator, Link.to(current)) catch {
                self.items.clearRetainingCapacity();
                return cache.count(walk);
            };
        }
        const length: u32 = @intCast(self.items.items.len);
        // The cursor agrees with the list: its length, and its last item.
        cache.length = length;
        if (length > 0) cache.remember(length - 1, self.items.items[length - 1].instance);
        self.complete = true;
        return length;
    }

    /// The item at `index`, from the list when it is complete, else the
    /// index cache's walk.
    pub fn item(self: *ItemList, cache: *IndexCache, walk: anytype, index: u32) ?*runtime.Instance {
        if (self.complete) {
            if (index >= self.items.items.len) return null;
            if (self.items.items[index].get()) |node| return node;
            // A kept item gone under an unmoved version is a bug: walk.
            cache.* = .{};
            self.drop();
        }
        return cache.item(walk, index);
    }

    pub fn deinit(self: *ItemList, allocator: std.mem.Allocator) void {
        self.items.deinit(allocator);
        self.* = .{};
    }
};

/// HTML document collections, restricted to HTML-namespace descendants.
pub const DocumentFilter = enum { images, embeds, links, forms, scripts, anchors };

/// HTML 4.9 table collections, each rooted in its owning table/section/row.
pub const TableFilter = enum { bodies, table_rows, section_rows, row_cells };

/// What the HTMLCollection impl supplies.
pub const Implementation = struct {
    /// Make `collection` live over `root`'s element children, in tree order.
    element_children: *const fn (collection: *runtime.Instance, root: *runtime.Instance) void,
    /// Make `collection` the one of DOM 4.2.6's lists by argument that is asked for.
    by_argument: *const fn (collection: *runtime.Instance, asked: *const kept_lists.Asked) error{OutOfMemory}!void,
    /// Whether `collection` is that one.
    is_of: kept_lists.IsOf,
    document_elements: *const fn (collection: *runtime.Instance, document: *runtime.Instance, filter: DocumentFilter) void,
    form_controls: *const fn (*runtime.Instance, *runtime.Instance, bool) void,
    select_options: *const fn (*runtime.Instance, *runtime.Instance, bool) void,
    table: *const fn (*runtime.Instance, *runtime.Instance, TableFilter) void,
    root: *const fn (*runtime.Instance) ?*runtime.Instance,
    /// Make `collection` the named-property collection of `document` for
    /// `name` (domindex1): a Document's named elements, or the elements
    /// among its Window's named objects, read from the document's maps
    /// (dom.tree_ordered_map). Null while HTMLCollection installs none.
    named_items: ?*const fn (collection: *runtime.Instance, document: *runtime.Instance, kind: NamedKind, name: []const u8) error{OutOfMemory}!void = null,
};

/// Which named-property collection (dom.tree_ordered_map.NamedKind).
pub const NamedKind = tree_ordered_map.NamedKind;

/// Process-wide, written once at start-up (process_start.zig).
var implementation: Hook(?Implementation) = .init(null);

/// Called by HTMLCollection's installHooks, once, at process start (process_start.zig).
pub fn install(impl: Implementation) void {
    implementation.install(impl);
}

/// Make `collection` - just created, empty - the live collection of `root`'s
/// element children.
pub fn elementChildren(collection: *runtime.Instance, root: *runtime.Instance) !void {
    const impl = implementation.get() orelse return error.NotSupported;
    impl.element_children(collection, root);
}

/// The live document collection for HTML's corresponding tree accessor.
pub fn documentElements(collection: *runtime.Instance, document: *runtime.Instance, filter: DocumentFilter) !void {
    (implementation.get() orelse return error.NotSupported).document_elements(collection, document, filter);
}

pub fn formControls(collection: *runtime.Instance, root: *runtime.Instance, fieldset: bool) !void {
    (implementation.get() orelse return error.NotSupported).form_controls(collection, root, fieldset);
}

/// HTML 4.10.7: the select's live options, optionally only selected options.
pub fn selectOptions(collection: *runtime.Instance, select: *runtime.Instance, selected_only: bool) !void {
    (implementation.get() orelse return error.NotSupported).select_options(collection, select, selected_only);
}

pub fn table(collection: *runtime.Instance, root: *runtime.Instance, filter: TableFilter) !void {
    (implementation.get() orelse return error.NotSupported).table(collection, root, filter);
}

/// HTML 3.1.7 named getter step 4 ("an HTMLCollection rooted at the
/// Document node, whose filter matches only named elements with the name
/// name") and 7.2.2.3 step 4 (the same, for a Window's named objects):
/// make `collection` - just created, empty - that live collection.
pub fn namedItems(collection: *runtime.Instance, document: *runtime.Instance, kind: NamedKind, name: []const u8) !void {
    const step = (implementation.get() orelse return error.NotSupported).named_items orelse return error.NotSupported;
    try step(collection, document, kind, name);
}

/// The owner-checked live root, or null after its native lifetime ends.
pub fn rootOf(collection: *runtime.Instance) ?*runtime.Instance {
    return (implementation.get() orelse return null).root(collection);
}

/// One of DOM's element lists by argument (4.2.6): what getElementsByClassName,
/// getElementsByTagName and getElementsByTagNameNS return for a root.
pub const Query = union(enum) {
    /// "the list of elements with class names `classNames`" (a non-empty
    /// set of classes: the empty set's list is no live list).
    class_names: []const u8,
    /// "the list of elements with qualified name `qualifiedName`".
    qualified_name: []const u8,
    /// "the list of elements with namespace `namespace` and local name
    /// `localName`", whose step 1, "If namespace is the empty string, then set
    /// it to null", is `askedOf`'s: ("", x) and (null, x) are one list.
    namespace_local_name: struct { namespace: ?[]const u8, local_name: []const u8 },
};

fn askedOf(root: *const NodeBase, query: Query) kept_lists.Asked {
    return switch (query) {
        .class_names => |names| .{ .kind = .class_names, .root = root, .instance = root.instance(), .name = .of(names) },
        .qualified_name => |name| .{ .kind = .qualified_name, .root = root, .instance = root.instance(), .name = .of(name) },
        .namespace_local_name => |q| .{
            .kind = .namespace_local_name,
            .root = root,
            .instance = root.instance(),
            .name = .of(q.local_name),
            .namespace = if (q.namespace) |namespace| (if (namespace.len == 0) null else namespace) else null,
        },
    };
}

/// What getElementsByClassName, getElementsByTagName and
/// getElementsByTagNameNS return for `root` (lane perf2): the live
/// collection made for this root and argument before, while it lives, else
/// a new one, kept (dom.kept_lists). DOM 4.2.6: "When invoked with the same
/// argument[s], the same HTMLCollection object may be returned as returned by
/// an earlier call" (for the qualified-name list, "as long as root's node
/// document's type has not changed": the list is kept under the root's
/// CURRENT node document, so an adopted root gets one of its new document's).
///
/// So the caller hands it to script and NEVER frees it: another caller may
/// hold the same object. A native step that reads a list and lets it go
/// makes its own with `newCollection`.
pub fn collectionFor(root: *runtime.Instance, query: Query) !*runtime.Instance {
    const base = @import("instance_bridge.zig").getNodeBase(root) orelse return error.NotSupported;
    return keptOrNew(&askedOf(base, query));
}

/// `collectionFor` the class names or the qualified name `text`, as `kind` says, for a direct member: nothing of V8's is reached. Null: with
/// no memory for one.
pub inline fn collectionBy(root: *const NodeBase, kind: kept_lists.Kind, text: *const @import("call_text.zig").CallText) ?*runtime.Instance {
    return keptOrNew(&.{ .kind = kind, .root = root, .instance = root.instance(), .name = .ofText(text) }) catch null;
}

/// Whether `names` has a class: something besides ASCII whitespace (DOM 4.2.6 "the list of elements with class names", steps 1 and 2).
pub inline fn namesClass(names: *const @import("call_text.zig").CallText) bool {
    for (names.bytes()) |byte| switch (byte) {
        '\t', '\n', 0x0c, '\r', ' ' => {},
        else => return true,
    };
    return false;
}

inline fn keptOrNew(asked: *const kept_lists.Asked) !*runtime.Instance {
    const document = documentOf(asked.root) orelse return newOf(asked);
    return keptBy(document, asked) orelse newKept(document, asked);
}

/// The collection that `document`, the root's node document, remembers for what is asked, while it stands.
pub inline fn keptBy(document: *runtime.Instance, asked: *const kept_lists.Asked) ?*runtime.Instance {
    const lists = tree_ordered_map.keptLists(document) orelse return null;
    return lists.find(asked, (implementation.get() orelse return null).is_of);
}

noinline fn newKept(document: *runtime.Instance, asked: *const kept_lists.Asked) !*runtime.Instance {
    const collection = try newOf(asked);
    tree_ordered_map.keepList(document, asked, collection);
    return collection;
}

/// `nodeDocument` of a node that the caller has.
inline fn documentOf(root: *const NodeBase) ?*runtime.Instance {
    if (root.node_type == NodeBase.DOCUMENT_NODE) return root.instance();
    const document = root.documentInstance() orelse return null;
    return if (root.documentIsLive()) document else null;
}

/// A NEW live collection for `query` over `root`, the caller's own: no one
/// else is handed it, and the caller frees it (a native step that reads a
/// list and lets it go, or a [SameObject] attribute whose collection HTML
/// defines with a filter of its own - Blink's HTMLDataListOptionsCollection,
/// its kMapAreas collection). Script's getElementsBy* calls get the kept one
/// instead (`collectionFor`).
pub fn newCollection(root: *runtime.Instance, query: Query) !*runtime.Instance {
    const base = @import("instance_bridge.zig").getNodeBase(root) orelse return error.NotSupported;
    return newOf(&askedOf(base, query));
}

fn newOf(asked: *const kept_lists.Asked) !*runtime.Instance {
    const interfaces = @import("interfaces");
    const impl = implementation.get() orelse return error.NotSupported;
    const root = asked.instance;
    const collection = try interfaces.HTMLCollection.init(root.ctx.getAllocator(), root.ctx);
    errdefer runtime.gc.releaseOwned(collection);
    try impl.by_argument(collection, asked);
    return collection;
}

test "elementChildren without an installed implementation reports NotSupported" {
    const override = implementation.overrideForTest(null);
    defer override.restore();
    // Never dereferenced: with no implementation the call does not reach it.
    var object: runtime.Instance = undefined;
    try std.testing.expectError(error.NotSupported, elementChildren(&object, &object));
    try std.testing.expectError(error.NotSupported, documentElements(&object, &object, .images));
    try std.testing.expectError(error.NotSupported, selectOptions(&object, &object, false));
    try std.testing.expectEqual(null, rootOf(&object));
}
