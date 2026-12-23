//! A tree scope's maps from an element's ID - and a document's, from its
//! named properties' names - to the elements of that tree scope: what
//! getElementById, the Document's named getter and the Window's named
//! properties answer from, instead of walking the tree on every read.
//!
//! Blink's TreeOrderedMap (core/dom/tree_ordered_map.{h,cc}) and WebKit's
//! TreeScopeOrderedMap (Source/WebCore/dom/TreeScopeOrderedMap.cpp), whose
//! design this takes: an entry per key remembers how many elements of the
//! scope have that key and, once a reader asked, which of them is first in
//! tree order. Adding a second element forgets the first (it may precede the
//! old one); removing the first keeps the second when the entry's ordered
//! list is known; a reader that finds no first walks the scope's tree to the
//! first element with the key and remembers it (Blink TreeOrderedMap::Get).
//! The ordered list a collection reads is built the same way, on demand
//! (Blink GetAllElementsById). A key one element has - nearly every ID - is
//! answered without a walk.
//!
//! The kinds of key (`Kind`):
//! - `id` (DOM 4.2.4 getElementById: "the first element, in tree order,
//!   within this's descendants, whose ID is elementId"), for a Document's and
//!   a ShadowRoot's tree (Blink TreeScope::elements_by_id_);
//! - `document_named`, a Document's named elements (HTML 3.1.7, "Document
//!   named properties"; WebKit HTMLDocument::m_documentNamedItem,
//!   DocumentNameCollection::elementMatches);
//! - `window_named`, the elements among a Window's named objects (HTML
//!   7.2.2.3; WebKit m_windowNamedItem, WindowNameCollection::elementMatches).
//!   The document-tree child navigables named by their target name are the
//!   Window's to find, not this map's.
//!
//! The maps are EXACT, by construction: mutation.zig hands them each node of a
//! subtree it links or unlinks (`Subtree.joins`, `Subtree.leaves`, `moved`) -
//! before any insertion, removing or moving step, form owner reset or slot assignment
//! can read them (Blink and WebKit update theirs in InsertedInto/RemovedFrom,
//! before IdTargetObserver notification) - and Element calls `nameChanged`
//! in its id and name attribute change steps.
//! Only the moved node's LIGHT subtree is theirs: a shadow tree inside it keeps
//! its own tree scope. Adoption needs no step of its own (adopt step 2
//! removes the node, the insertion that follows adds it).
//!
//! Such a key is one place of the map, sixteen bytes: its number, half of its text's hash and its element's tree node
//! (`Place`). A key with several elements, or whose element has it as a name, has an entry for each kind beside the map
//! (`Entries`), which holds links (instance and slab generation).
//!
//! The one element of a place is named by its address alone, as the elements of the query index's lists are
//! (query_index.zig): it stands for as long as it is in the scope's tree, and every way out of the tree tells the maps
//! first. A tree whose scope ends with it (a document's, a shadow root's) has its maps ended before the first of its nodes
//! is freed (`scopeEnds`), and no reader asks ended maps. To check a generation for each answer, a look-up read a line of
//! memory of the element's that nothing else of it needs, and waited for it before the node's own: 60 of the 350 cycles of
//! `getElementById('row-' + i)` in a page of 3,500 IDs (GitHub #551). Blink's map entry has the element's address too
//! (Member, core/dom/tree_ordered_map.h), and WebKit's (CheckedPtr, Source/WebCore/dom/TreeScopeOrderedMap.h).
//!
//! A key is the NUMBER of the value's record (dom.attribute_values: one
//! record a distinct value in a Browser, a number a record), never its bytes:
//! an attribute has it at hand, so a changed ID hashes and copies no text
//! (lane sel667 round 7; Blink's and WebKit's maps are keyed by the
//! AtomicString's address). The maps count no reference. An entry some element
//! is under names a live record - that element's attribute holds it, and a
//! change's old value is held until `nameChanged` has read it - and an emptied
//! one says "no elements", which is right of whichever value has the number
//! next. A reader that comes with text finds the place by it: the place is
//! chosen by the text's hash, and the text is compared with the record's
//! there. The look-up of the text's number in the value table, which came
//! first, was as long again (GitHub #551).
//!
//! EXACT OR WALK. An allocation that fails while the maps change (a hash
//! insert) leaves them DEGRADED: emptied, no hook updates them,
//! and every reader first tries to rebuild them from a walk of the scope's
//! tree and, while that fails, walks the tree for its answer. A link that
//! no longer reads its element, or a walk that finds fewer elements than an
//! entry counts, degrades them too (and logs it: it is a bug).
//!
//! The TYPE lives here and the tree scope keeps the state (the element_data
//! pattern): Document's and ShadowRoot's InternalState embed one `Maps` by
//! value, and each installs its accessor from its installHooks.
//!
//! A Document also keeps here the HTMLCollections its and its Window's named
//! getters made for a name with several matches, by link: Blink's
//! EnsureCachedCollection (kDocumentNamedItems, kWindowNamedItems), a weak
//! cache, so `document.a === document.a` while the collection's wrapper
//! lives, and a new collection once it was collected. The wrapper cache owns
//! a collection; the cache holds no reference.
//!
//! lint-impls: hook for Document, ShadowRoot
const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const tombstones = @import("infra").tombstones;
const runtime = @import("runtime");
const NodeBase = @import("node_base.zig").NodeBase;
const element_data = @import("element_data.zig");
const attribute_values = @import("attribute_values.zig");
const map_probe = @import("map_probe.zig");
const PlaceTable = @import("place_table.zig").PlaceTable;
const ValueId = attribute_values.ValueId;
const instance_bridge = @import("instance_bridge.zig");
const live_collections = @import("live_collections.zig");
const query_index = @import("query_index.zig");
const image_maps = @import("image_maps.zig");
const document_state = @import("document_state.zig");
const Hook = @import("hook.zig").Hook;
const engine = @import("engine");

const log = std.log.scoped(.tree_ordered_map);

const html_namespace = "http://www.w3.org/1999/xhtml";

/// What a key names, in a tree scope (the file's comment).
pub const Kind = enum { id, document_named, window_named };

/// The two named-property kinds, as the collections that read them name them.
pub const NamedKind = enum {
    /// A Document's named elements.
    document,
    /// The elements among a Window's named objects.
    window,
    /// HTMLAllCollection's "all"-named element(s) (HTML 2.6.4.1): an
    /// "all"-named element whose name attribute is the name, or any element
    /// whose ID is. WALKED on every read: no map keeps it - it has no `Kind`
    /// and no entry - so the mutation path (`Subtree`, `moved`,
    /// `nameChanged`), which updates only the map kinds of
    /// `kindsOf`, never knows it exists, and a document no script asks
    /// `document.all` by name pays nothing for it.
    all,

    /// The map kind that keeps this kind's names; null for `.all`, which only
    /// a walk answers.
    fn kind(self: NamedKind) ?Kind {
        return switch (self) {
            .document => .document_named,
            .window => .window_named,
            .all => null,
        };
    }
};

/// Which tree scope a `Maps` is: a ShadowRoot keeps IDs only.
pub const Scope = enum { document, shadow_root };

/// An element of the scope, by its instance and slab generation.
pub const Link = live_collections.Link;
const CallText = @import("call_text.zig").CallText;

/// An element's ID, its type for the named-element rules (an HTML element of
/// one of the five types, or `other`), and its name attribute's value when
/// that type reads it - each by its record's number, `.empty` for none.
const Facts = struct {
    named_type: NamedType = .other,
    id: ValueId = .empty,
    name: ValueId = .empty,

    fn hasKeys(self: Facts) bool {
        return self.id != .empty or self.name != .empty;
    }
};

/// The HTML elements a name attribute can make a named element or object. Every element that comes, goes or has its ID
/// changed is asked, and nearly none is one: the name's record says so.
const NamedType = @import("element_name.zig").NamedType;

fn factsOfData(data: element_data.View) Facts {
    const named_type = data.name.named_type;
    return .{ .named_type = named_type, .id = data.idValueId(), .name = if (named_type == .other) .empty else nameValueId(data) };
}

/// The value of the name attribute in no namespace, or `.empty`.
fn nameValueId(data: element_data.View) ValueId {
    return data.valueIdAt(data.indexOfLocal("name") orelse return .empty) orelse .empty;
}

/// A value as a key of the maps: its record's number, and the half of its text's hash that its place is chosen by.
const Key = struct {
    id: ValueId,
    hash: u32,

    /// Of a value that some attribute, or its writer, has now: its text is read from the record.
    inline fn of(values: *const attribute_values.Table, id: ValueId) Key {
        return .{ .id = id, .hash = attribute_values.halfOf(attribute_values.hashOf(values.bytesOf(id))) };
    }
};

/// The key whose text is `name` in `root`'s Browser; null when no attribute has it, and then no
/// element of `root`'s tree has it as its ID or its name.
fn valueOf(root: *NodeBase, name: []const u8) ?Key {
    const found = (valuesOf(root) orelse return null).findHashed(name);
    return if (found.id == ValueId.none) null else .{ .id = found.id, .hash = found.half };
}

fn valuesOf(root: *NodeBase) ?*const attribute_values.Table {
    return attribute_values.tableOf(runtime.BrowserScope.ofInstance(instanceOf(root) orelse return null));
}

fn instanceOf(node: *NodeBase) ?*runtime.Instance {
    return node.registeredInstance();
}

/// The facts of a node reached through its tree (`element_data.ofNode`: the mutation hooks and
/// this file's own walks).
fn factsOf(node: *NodeBase) ?Facts {
    const data = element_data.ofNode(node) orelse return null;
    // No attribute, no key: most nodes an insertion or a removal walks (lane ins653).
    if (data.data.attrs == null) return .{};
    return factsOfData(data);
}

/// HTML 2.6.4.1's "all"-named elements: "a, button, embed, form, frame,
/// frameset, iframe, img, input, map, meta, object, select, and textarea".
fn isAllNamed(data: element_data.View) bool {
    if (!data.name.isHtml()) return false;
    const local = data.localName();
    // Case-sensitive, as element_name.NamedType's.
    inline for (.{ "a", "button", "embed", "form", "frame", "frameset", "iframe", "img", "input", "map", "meta", "object", "select", "textarea" }) |name| {
        if (std.mem.eql(u8, local, name)) return true;
    }
    return false;
}

/// An element's keys as HTMLAllCollection reads them (`NamedKind.all`), ID
/// first: its ID, and its name attribute's value when it is an "all"-named
/// element - `.empty` for none, and for a name equal to the ID (the
/// supported property names' "they differ from each other").
fn allKeysOf(node: *NodeBase) ?[2]ValueId {
    if (node.node_type != NodeBase.ELEMENT_NODE) return null;
    const data = element_data.of(instanceOf(node) orelse return null) orelse return null;
    const id = data.idValueId();
    const name: ValueId = if (isAllNamed(data)) nameValueId(data) else .empty;
    return .{ id, if (name == id) .empty else name };
}

/// The first element of `root`'s light tree with `key` as an "all"-named
/// name or ID; with `start` set, the first one after it.
fn findAllFrom(root: *NodeBase, start: ?*NodeBase, key: ValueId) ?*NodeBase {
    var at = if (start) |node| nextInTree(node, root) else root.firstChild();
    while (at) |node| : (at = nextInTree(node, root)) {
        const keys = allKeysOf(node) orelse continue;
        if (keys[0] == key or keys[1] == key) return node;
    }
    return null;
}

/// The keys an element with `facts` has as a `kind`, ID first (HTML's
/// supported property names list an element's ID before its name): at most
/// two, distinct, `.empty` for none.
///
/// - document_named (HTML 3.1.7 "named element"): an embed, form, iframe,
///   img or object element by its name attribute; an object by its ID; an
///   img by its ID only while it has a non-empty name attribute too.
/// - window_named (HTML 7.2.2.3 "named objects"): an embed, form, img or
///   object element by its name attribute; any element by its ID.
fn keysOf(facts: Facts, kind: Kind) [2]ValueId {
    var by_id: ValueId = .empty;
    var by_name: ValueId = .empty;
    switch (kind) {
        .id => by_id = facts.id,
        .document_named => {
            if (facts.named_type != .other) by_name = facts.name;
            if (facts.named_type == .object or (facts.named_type == .img and facts.name != .empty)) by_id = facts.id;
        },
        .window_named => {
            if (facts.named_type != .other and facts.named_type != .iframe) by_name = facts.name;
            by_id = facts.id;
        },
    }
    if (by_id == by_name) by_name = .empty;
    return .{ by_id, by_name };
}

/// Whether an element with `facts` has `key` (not `.empty`) as a `kind`: the
/// filter the walks and the collections apply, the same rule as `keysOf`.
fn hasKey(facts: Facts, kind: Kind, key: ValueId) bool {
    const keys = keysOf(facts, kind);
    return keys[0] == key or keys[1] == key;
}

fn kindsOf(scope: Scope) []const Kind {
    return switch (scope) {
        .document => &.{ .id, .document_named, .window_named },
        .shadow_root => &.{.id},
    };
}

/// One key's elements of one kind.
const Entry = struct {
    count: u32 = 0,
    /// The first of them in tree order, once a reader found it; null while
    /// unknown.
    first: ?Link = null,
    /// All of them in tree order, once a reader asked; null while unknown.
    ordered: ?[]Link = null,

    inline fn forgetOrder(self: *Entry, allocator: std.mem.Allocator) void {
        const list = self.ordered orelse return;
        allocator.free(list);
        self.ordered = null;
    }
};

/// A key's entries, each kind's.
const Entries = std.EnumArray(Kind, Entry);

/// A key's place in a tree scope's map: the one element that has the key, and has it as its ID in no other kind than any
/// element's ID is a key of (`Maps.kindsOfId`) - nearly every key's - or the key's entries. Sixteen bytes, which a look-up
/// finds in one line of memory; three entries for every ID were 144 (lane sel667, GitHub #551).
const Place = extern struct {
    /// `.empty`: a free place.
    key: ValueId = .empty,
    /// The half of its text's hash (attribute_values.halfOf) that chooses the place: a look-up has a text, and needs no
    /// number to find it by.
    hash: u32 = 0,
    /// The address of the element's tree node, or that of the key's entries with the lowest bit set; 0 when no element has
    /// the key any more (`Maps.remove` says how long such a place is kept).
    holds: usize = 0,

    pub const free: Place = .{};

    comptime {
        std.debug.assert(@sizeOf(Place) == 16);
        std.debug.assert(@alignOf(NodeBase) > 1 and @alignOf(Entries) > 1);
    }

    pub inline fn isFree(self: Place) bool {
        return self.key == .empty;
    }

    pub inline fn home(self: Place) u32 {
        return self.hash;
    }

    inline fn isEmptied(self: Place) bool {
        return self.holds == 0;
    }

    inline fn entries(self: Place) ?*Entries {
        return if (self.holds & 1 == 0) null else @ptrFromInt(self.holds - 1);
    }

    inline fn setEntries(self: *Place, to: *Entries) void {
        self.holds = @intFromPtr(to) | 1;
    }

    inline fn setNode(self: *Place, node: *NodeBase) void {
        self.holds = @intFromPtr(node);
    }

    /// The tree node of the one element, of a place that has one.
    inline fn one(self: Place) *NodeBase {
        return @ptrFromInt(self.holds);
    }

    /// Whether the one element is `node`'s.
    inline fn isOf(self: Place, node: *const NodeBase) bool {
        return self.holds == @intFromPtr(node);
    }
};

/// What a look-up with a value's number asks of a place (place_table.zig). The hash is asked too: an emptied place keeps the
/// number of a value that may be gone, and the next value with that number has a place of its own.
const IsKey = struct {
    key: Key,

    pub inline fn is(self: IsKey, place: *const Place) bool {
        return self.key.id == place.key and self.key.hash == place.hash;
    }
};

/// What a look-up with a text asks of a place: whether an element has a value with that text. `Text` is a call's text or bytes.
fn IsText(comptime Text: type) type {
    return struct {
        values: *const attribute_values.Table,
        hash: u32,
        text: Text,

        pub inline fn is(self: @This(), place: *const Place) bool {
            // The number an emptied place has may be no value's any more.
            if (place.hash != self.hash or place.isEmptied()) return false;
            const bytes = self.values.bytesOf(place.key);
            return if (Text == *const CallText) self.text.is(bytes) else attribute_values.sameText(bytes, self.text);
        }
    };
}

/// The HTMLCollections a document's named getters made for one name.
const Collections = struct {
    document: ?Link = null,
    window: ?Link = null,
    all: ?Link = null,

    fn of(self: *Collections, kind: NamedKind) *?Link {
        return switch (kind) {
            .document => &self.document,
            .window => &self.window,
            .all => &self.all,
        };
    }

    fn live(self: Collections) bool {
        if (self.document) |link| if (link.get() != null) return true;
        if (self.window) |link| if (link.get() != null) return true;
        if (self.all) |link| if (link.get() != null) return true;
        return false;
    }
};

/// One tree scope's maps (the file's comment).
pub const Maps = struct {
    allocator: std.mem.Allocator,
    scope: Scope,
    /// Each key - a value's number, not counted (the file's comment) - and who has it.
    map: PlaceTable(Place) = .{},
    /// How many registrations each kind holds: a kind with none answers
    /// every query without a lookup.
    totals: std.EnumArray(Kind, u32) = .initFill(0),
    /// The maps are not exact (the file's comment): no hook updates them,
    /// and every reader rebuilds them or walks.
    degraded: bool = false,
    /// The scope's teardown has begun: nothing is kept from here on.
    ended: bool = false,
    /// A document's named-property collections, by name (owned).
    collections: std.StringHashMapUnmanaged(Collections) = .empty,
    /// Gives the places of the ones that went back: a page that stays open asks for names without end (GitHub #953).
    collections_guard: tombstones.TombstoneGuard = .{},
    /// The size at which remembering a collection first sweeps out the names
    /// whose collections are all gone.
    sweep_at: u32 = 16,
    /// A document's query caches (`QueryCaches`), made when script first
    /// asks for a list or a selector: one pointer here keeps the Document's
    /// state in its allocation class (tests/html/document_size_class.zig),
    /// and a document that never queries pays nothing - Blink makes its
    /// NodeListsNodeData (node rare data) and its SelectorQueryCache on first
    /// use too. A Document's only; a ShadowRoot's maps keep none.
    query_caches: ?*QueryCaches = null,
    /// How many of `map`'s keys no element has any more (kept for reuse;
    /// `remove` says how long).
    emptied: u32 = 0,
    /// The most keys elements had at once since the last sweep of the
    /// emptied ones: what bounds how many emptied keys are kept.
    live_peak: u32 = 0,
    /// Which answers of `knownElementById` a text keeps are still this
    /// scope's (dom.CallText.found_stamp): a number of the agent's, given
    /// once, taken when the first answer is kept (`keepAnswer`) and let go
    /// of - 0 - when an element comes to have an ID here, or has one no more.
    ids_stamp: u64 = 0,

    pub fn init(allocator: std.mem.Allocator, scope: Scope) Maps {
        return .{ .allocator = allocator, .scope = scope };
    }

    /// With the scope: frees everything, and keeps nothing after.
    pub fn deinit(self: *Maps) void {
        self.clear();
        self.map.deinit(self.allocator);
        var names = self.collections.keyIterator();
        while (names.next()) |name| self.allocator.free(name.*);
        self.collections.deinit(self.allocator);
        self.collections = .empty;
        if (self.query_caches) |caches| {
            caches.deinit(self.allocator);
            self.allocator.destroy(caches);
            self.query_caches = null;
        }
        self.ended = true;
        self.degraded = true;
    }

    /// Every key and entry goes; the maps are empty (and exact for an empty
    /// tree).
    fn clear(self: *Maps) void {
        self.ids_stamp = 0;
        for (self.map.items()) |place| if (place.entries()) |entries| self.free(entries);
        self.map.clear(self.allocator, std.math.maxInt(u32));
        self.totals = .initFill(0);
        self.emptied = 0;
        self.live_peak = 0;
    }

    /// An allocation failed, or the maps were found inexact: empty them and
    /// let every reader walk until a rebuild succeeds.
    fn degrade(self: *Maps) void {
        self.clear();
        self.degraded = true;
    }

    fn free(self: *Maps, entries: *Entries) void {
        for (std.enums.values(Kind)) |kind| entries.getPtr(kind).forgetOrder(self.allocator);
        self.allocator.destroy(entries);
    }

    /// `key`'s place, an emptied key's too.
    inline fn placeOf(self: *const Maps, key: Key) ?*Place {
        return self.map.find(key.hash, IsKey{ .key = key });
    }

    /// The place of the value whose text is `text`, when some element has it: `hash` is the text's (attribute_values.halfOf).
    inline fn placeOfText(self: *const Maps, values: *const attribute_values.Table, hash: u32, text: anytype) ?*Place {
        return self.map.find(hash, IsText(@TypeOf(text)){ .values = values, .hash = hash, .text = text });
    }

    /// `place`'s entries, made if it has none: a second element has its key, or one that has it as more than its ID.
    fn entriesOf(self: *Maps, place: *Place) error{OutOfMemory}!*Entries {
        if (place.entries()) |entries| return entries;
        const entries = try self.allocator.create(Entries);
        entries.* = .initFill(.{});
        if (!place.isEmptied()) {
            const link: Link = .to(place.one().instance());
            var kinds = self.kindsOfId().iterator();
            while (kinds.next()) |kind| entries.set(kind, .{ .count = 1, .first = link });
        }
        place.setEntries(entries);
        return entries;
    }

    inline fn addToTotals(self: *Maps, kinds: std.EnumSet(Kind), comptime way: enum { more, fewer }) void {
        inline for (comptime std.enums.values(Kind)) |kind| if (kinds.contains(kind)) switch (way) {
            .more => self.totals.getPtr(kind).* += 1,
            .fewer => self.totals.getPtr(kind).* -= 1,
        };
    }

    /// The kinds `key` is one of `facts`'s keys of, in this scope.
    fn kindsWithKey(self: *const Maps, facts: Facts, key: ValueId) std.EnumSet(Kind) {
        var kinds: std.EnumSet(Kind) = .empty;
        for (kindsOf(self.scope)) |kind| {
            if (hasKey(facts, kind, key)) kinds.insert(kind);
        }
        return kinds;
    }

    /// Add `node`'s element under `key` for each of `kinds`: one hash lookup. True
    /// when `key` became a document's named-property name (its
    /// `document_named` entry's first element).
    fn add(self: *Maps, kinds: std.EnumSet(Kind), key: Key, node: *NodeBase) error{OutOfMemory}!bool {
        self.ids_stamp = 0;
        const place = try self.map.findOrFree(self.allocator, key.hash, IsKey{ .key = key });
        if (place.isFree()) {
            place.* = .{ .key = key.id, .hash = key.hash };
            self.map.took(place);
        } else if (place.isEmptied()) {
            self.emptied -= 1;
        }
        if (place.isEmptied()) {
            self.live_peak = @max(self.live_peak, self.map.count - self.emptied);
            if (kinds.eql(self.kindsOfId())) {
                place.setNode(node);
                self.addToTotals(kinds, .more);
                return false;
            }
        }
        const entries = try self.entriesOf(place);
        const member: Link = .to(node.instance());
        const became_named = kinds.contains(.document_named) and entries.getPtrConst(.document_named).count == 0;
        // A test a kind, where the set's iterator was a loop: an ID change is two of these and two `remove`s (lane sel667,
        // from ins653's trace).
        inline for (comptime std.enums.values(Kind)) |kind| if (kinds.contains(kind)) {
            const entry = entries.getPtr(kind);
            // Blink TreeOrderedMap::Add: a second element may precede the
            // first.
            if (entry.count == 0) entry.first = member else entry.first = null;
            entry.forgetOrder(self.allocator);
            entry.count += 1;
        };
        self.addToTotals(kinds, .more);
        return became_named;
    }

    /// Take `node`'s element out from under `key` for each of `kinds`: one lookup,
    /// no allocation. True when `key` stopped being a document's
    /// named-property name (its `document_named` entry's last element went).
    fn remove(self: *Maps, kinds: std.EnumSet(Kind), key: Key, node: *NodeBase) bool {
        self.ids_stamp = 0;
        const place = self.placeOf(key) orelse return self.inexact("removed key not kept", key.id);
        var stopped_named = false;
        if (place.entries()) |entries| {
            const member: Link = .to(node.instance());
            stopped_named = kinds.contains(.document_named) and entries.getPtrConst(.document_named).count == 1;
            inline for (comptime std.enums.values(Kind)) |kind| if (kinds.contains(kind)) {
                const entry = entries.getPtr(kind);
                if (entry.count == 0) return self.inexact("removed key not kept", key.id);
                if (entry.count == 1) {
                    entry.first = null;
                } else if (entry.first) |*first| if (sameLink(first.*, member)) {
                    // Blink TreeOrderedMap::Remove: the second of a known order
                    // is the new first.
                    const next = if (entry.ordered) |list| list.len > 1 and sameLink(list[0], member) else false;
                    if (next) entry.first = entry.ordered.?[1] else entry.first = null;
                };
                entry.forgetOrder(self.allocator);
                entry.count -= 1;
            };
            self.addToTotals(kinds, .fewer);
            if (!areEmpty(entries)) return stopped_named;
            self.free(entries);
        } else {
            if (!place.isOf(node) or !kinds.eql(self.kindsOfId())) return self.inexact("removed key not kept", key.id);
            self.addToTotals(kinds, .fewer);
        }
        // Its place stays for the next element that has the key - a churn of the
        // same elements (all removed, then all put back) moves no other key
        // - until the emptied keys outnumber the most the
        // scope had live at once since the last sweep (and 64), when they
        // all go: kept keys are bounded by twice the scope's peak, and each
        // sweep is paid for by at least as many removals as it visits.
        place.holds = 0;
        self.emptied += 1;
        if (self.emptied > @max(64, self.live_peak)) self.sweepEmptied();
        return stopped_named;
    }

    /// `node`'s element has the ID `to` in place of `from`, and each is its alone: `remove` and `add` in one, with the totals as
    /// they are. False where one of them has, or had, more to it than one element, and then nothing is changed.
    fn renameId(self: *Maps, node: *NodeBase, from: Key, to: Key) bool {
        if (self.degraded) return false;
        // Room for a new key may move the places: it comes first. A free place that nothing is put in is none's still.
        const new = self.map.findOrFree(self.allocator, to.hash, IsKey{ .key = to }) catch return false;
        const old = self.placeOf(from) orelse return false;
        if (!old.isOf(node) or !new.isEmptied()) return false;
        self.ids_stamp = 0;
        old.holds = 0;
        if (!new.isFree()) {
            // One emptied place for another.
            new.setNode(node);
            return true;
        }
        new.* = .{ .key = to.id, .hash = to.hash };
        new.setNode(node);
        self.map.took(new);
        self.emptied += 1;
        if (self.emptied > @max(64, self.live_peak)) self.sweepEmptied();
        return true;
    }

    fn sweepEmptied(self: *Maps) void {
        var at: u32 = 0;
        while (at < self.map.len) {
            const place = &self.map.places[at];
            // A place taken out may be another key's now: it is looked at again.
            if (!place.isFree() and place.isEmptied()) self.map.remove(place) else at += 1;
        }
        self.emptied = 0;
        self.live_peak = self.map.count;
    }

    /// The maps are not exact: they are emptied, and readers walk. Always false, `remove`'s answer then.
    fn inexact(self: *Maps, comptime what: []const u8, key: ValueId) bool {
        log.err(what ++ ": the tree scope's maps are not exact (value {x}); readers walk the tree", .{@backingInt(key)});
        self.degrade();
        return false;
    }

    /// The kinds an element's ID is a key of when no kind reads its name - nearly every element
    /// (`keysOf`; lane ins653 D24): an ID of its tree scope, and in a document's one of the
    /// Window's named objects. None of the document's named elements, so no engine is told.
    inline fn kindsOfId(self: *const Maps) std.EnumSet(Kind) {
        const kinds: std.EnumSet(Kind) = switch (self.scope) {
            .document => comptime .initMany(&.{ .id, .window_named }),
            .shadow_root => comptime .initOne(.id),
        };
        if (builtin.mode == .debug) {
            const any: ValueId = @fromBackingInt(1);
            invariant.assert(kinds.eql(self.kindsWithKey(.{ .id = any }, any)), @src());
        }
        return kinds;
    }

    /// An element's distinct keys: its ID and its name (when its type reads
    /// it), each at most once.
    fn distinctKeys(facts: Facts) [2]ValueId {
        return .{ facts.id, if (facts.name == facts.id) .empty else facts.name };
    }

    /// Register an element with `facts` under each of its keys. A failed
    /// allocation degrades the maps: no half-registered element stays.
    /// `root` is the scope's root, told when a name becomes one of its
    /// named-property names (`namedPropertyChanged`); `values`, its Browser's
    /// attribute values.
    fn register(self: *Maps, facts: Facts, node: *NodeBase, root: *NodeBase, values: *const attribute_values.Table) void {
        if (self.degraded) return;
        if (facts.named_type == .other) {
            if (facts.id != .empty) _ = self.add(self.kindsOfId(), .of(values, facts.id), node) catch return self.degrade();
            return;
        }
        for (distinctKeys(facts)) |key| {
            if (key == .empty) continue;
            const kinds = self.kindsWithKey(facts, key);
            if (kinds.count() == 0) continue;
            const became_named = self.add(kinds, .of(values, key), node) catch return self.degrade();
            if (became_named) namedPropertyChanged(root, key);
        }
    }

    fn unregister(self: *Maps, facts: Facts, node: *NodeBase, root: *NodeBase, values: *const attribute_values.Table) void {
        if (self.degraded) return;
        if (facts.named_type == .other) {
            if (facts.id != .empty) _ = self.remove(self.kindsOfId(), .of(values, facts.id), node);
            return;
        }
        for (distinctKeys(facts)) |key| {
            if (key == .empty) continue;
            const kinds = self.kindsWithKey(facts, key);
            if (kinds.count() == 0) continue;
            const stopped_named = self.remove(kinds, .of(values, key), node);
            if (self.degraded) return;
            if (stopped_named) namedPropertyChanged(root, key);
        }
    }

    /// Degraded maps rebuilt from a walk of `root`'s tree; false when that
    /// fails too (they stay degraded).
    fn rebuild(self: *Maps, root: *NodeBase) bool {
        if (!self.degraded) return true;
        if (self.ended) return false;
        self.degraded = false;
        // No attribute of the Browser ever had a value: no key.
        const values = valuesOf(root) orelse return true;
        var at = root.firstChild();
        while (at) |node| : (at = nextInTree(node, root)) {
            const facts = factsOf(node) orelse continue;
            if (!facts.hasKeys()) continue;
            self.register(facts, node, root, values);
            if (self.degraded) return false;
        }
        return true;
    }

    /// Who has `key` as a `kind`.
    const Known = union(enum) {
        nobody,
        /// One element, in the key's own place.
        one: *Place,
        some: *Entry,
    };

    fn known(self: *const Maps, kind: Kind, key: Key) Known {
        if (self.totals.get(kind) == 0) return .nobody;
        return self.knownIn(kind, self.placeOf(key) orelse return .nobody);
    }

    /// `known` for the key whose place is `place`.
    fn knownIn(self: *const Maps, kind: Kind, place: *Place) Known {
        if (place.entries()) |entries| {
            const entry = entries.getPtr(kind);
            return if (entry.count == 0) .nobody else .{ .some = entry };
        }
        return if (place.isEmptied() or !self.kindsOfId().contains(kind)) .nobody else .{ .one = place };
    }
};

inline fn areEmpty(entries: *const Entries) bool {
    var counts: u32 = 0;
    inline for (comptime std.enums.values(Kind)) |kind| counts |= entries.getPtrConst(kind).count;
    return counts == 0;
}

fn sameLink(a: Link, b: Link) bool {
    return a.instance == b.instance and a.generation == b.generation;
}

// =============================================================================
// The owners' accessors
// =============================================================================

pub const Implementation = struct {
    document: ?*const fn (document: *runtime.Instance) ?*Maps = null,
    shadow_root: ?*const fn (shadow_root: *runtime.Instance) ?*Maps = null,
};

// process-wide: two immutable function pointers Document and ShadowRoot install once at process start (crane.Process); each reads only the object it is given, so one serves every Browser and thread
var implementation: Hook(Implementation) = .init(.{});

/// Called by Document's installHooks, once, at process start: `of` is the
/// document's maps, or null for an object that is no Document.
pub fn installDocument(of: *const fn (document: *runtime.Instance) ?*Maps) void {
    implementation.installField("document", of);
}

/// Called by ShadowRoot's installHooks, once, at process start: `of` is the
/// shadow root's maps, or null for a DocumentFragment that is no ShadowRoot.
pub fn installShadowRoot(of: *const fn (shadow_root: *runtime.Instance) ?*Maps) void {
    implementation.installField("shadow_root", of);
}

/// The state of the Document `document` is, where it lies: in its State block, which every interface below Document starts
/// with, and which its instance names. The caller knows it is a Document in a live slot - a call's receiver, a node's
/// document whose generation stands. Null once its own teardown took it. One load and one test, in place of a search of the
/// instance's types (`document_state.Registry`, 21 instructions of every matches(), querySelector() and getElementById(); lane
/// sel667), as refcount.countsOfDocumentNode finds its counts.
inline fn stateOfDocument(document: *const runtime.Instance) ?*document_state.InternalState {
    const refcount = @import("refcount.zig");
    const node = @import("node_base.zig").ofState(document.state);
    const words: [*]usize = @ptrCast(@alignCast(document.state));
    comptime std.debug.assert(state_in_block % @sizeOf(usize) == 0);
    const state: ?*document_state.InternalState = if (node.live & refcount.document_level == 0) null else @ptrCast(words + state_in_block / @sizeOf(usize));
    if (builtin.mode == .debug) invariant.assert(state == document_state.Registry.get(@constCast(document)), @src());
    return state;
}

const state_in_block: usize = @offsetOf(@import("interfaces").Document.State, "_embedded");

/// `documentMaps` for a direct member, by `stateOfDocument`.
inline fn mapsOfDocument(document: *const runtime.Instance) ?*Maps {
    const maps = &(stateOfDocument(document) orelse return null).tree_index;
    return if (maps.ended) null else maps;
}

/// The maps of the tree scope whose root is `root`: a Document's or a
/// ShadowRoot's, else null (a tree rooted at an element or a plain
/// DocumentFragment is no tree scope's).
fn mapsOfRoot(root: *NodeBase) ?*Maps {
    const maps = switch (root.node_type) {
        NodeBase.DOCUMENT_NODE => return mapsOfDocument(instanceOf(root) orelse return null),
        NodeBase.DOCUMENT_FRAGMENT_NODE => (implementation.read().shadow_root orelse return null)(instanceOf(root) orelse return null),
        else => return null,
    } orelse return null;
    return if (maps.ended) null else maps;
}

fn rootOf(node: *NodeBase) *NodeBase {
    var at = node;
    while (at.parent_node) |parent| at = parent;
    return at;
}

/// The node after `node` in `root`'s light tree, in tree order (preorder);
/// null past the end.
fn nextInTree(node: *NodeBase, root: *NodeBase) ?*NodeBase {
    if (node.firstChild()) |child| return child;
    var at = node;
    while (at != root) {
        if (at.next_sibling) |sibling| return sibling;
        at = at.parent_node orelse return null;
    }
    return null;
}

/// The scope of a subtree's new or old parent, found once, and only when the
/// subtree has an element with a key: most inserted nodes have none.
const LazyScope = struct {
    parent: *NodeBase,
    found: bool = false,
    maps: ?*Maps = null,
    /// The scope's root, once `get` found it, and with maps its Browser's
    /// attribute values.
    root: *NodeBase = undefined,
    values: *const attribute_values.Table = undefined,

    fn get(self: *LazyScope) ?*Maps {
        if (!self.found) {
            self.found = true;
            self.root = rootOf(self.parent);
            self.maps = mapsOfRoot(self.root);
            // Without a table no attribute ever had a value, and no element has a key.
            if (self.maps != null) if (valuesOf(self.root)) |values| {
                self.values = values;
            } else {
                self.maps = null;
            };
        }
        const maps = self.maps orelse return null;
        return if (maps.degraded) null else maps;
    }
};

// =============================================================================
// The mutation hooks (src/dom/mutation.zig)
// =============================================================================

/// The light nodes of one subtree that joins a tree scope (DOM insert step 7, at the link) or
/// leaves one (remove step 7, at the unlink), handed over one by one by the walk that connects or
/// disconnects them (dom.mutation insertedSubtree, removedSubtree): the maps take no walk of their
/// own (lane ins653 D18; Blink and WebKit update theirs in the same InsertedInto / RemovedFrom
/// walk that sets the node's connected flag). A node of a shadow tree under the subtree is not
/// one of these: its scope is its shadow root's, which it neither joins nor leaves.
///
/// Nearly every node has no key, and its attributes, which the walk reads once for everything that
/// asks of them, say so: it has none, or none of them is an `id` or a `name`
/// (`element_data.Attributes.mayHaveKey`). So nothing is asked of the tree scope until the first
/// element that has one. The scope is then found once, before its first element's facts where
/// the tree is not connected: a detached tree's root is mostly an element or a plain
/// DocumentFragment, which has no maps, and a connected tree's is a document, which has.
pub const Subtree = struct {
    scope: LazyScope,

    /// The subtree just linked under `parent`, or just unlinked from it.
    pub inline fn of(parent: *NodeBase) Subtree {
        return .{ .scope = .{ .parent = parent } };
    }

    /// `attributes` are `node`'s.
    pub inline fn joins(self: *Subtree, node: *NodeBase, attributes: element_data.Attributes) void {
        if (mayHaveKey(node, attributes)) self.change(node, .joins);
    }

    pub inline fn leaves(self: *Subtree, node: *NodeBase, attributes: element_data.Attributes) void {
        if (mayHaveKey(node, attributes)) self.change(node, .leaves);
    }

    inline fn mayHaveKey(node: *NodeBase, attributes: element_data.Attributes) bool {
        const may = attributes.mayHaveKey();
        if (builtin.mode == .debug and !may) {
            const facts = factsOf(node) orelse return false;
            invariant.assert(!facts.hasKeys(), @src());
        }
        return may;
    }

    fn change(self: *Subtree, node: *NodeBase, comptime way: enum { joins, leaves }) void {
        const parent = self.scope.parent;
        if (!parent.is_connected and parent.node_type != NodeBase.DOCUMENT_NODE and self.scope.get() == null) return;
        const facts = factsOf(node) orelse return;
        if (!facts.hasKeys()) return;
        const maps = self.scope.get() orelse return;
        switch (way) {
            .joins => maps.register(facts, node, self.scope.root, self.scope.values),
            .leaves => maps.unregister(facts, node, self.scope.root, self.scope.values),
        }
    }
};

/// `root`'s tree is about to be freed, node by node: a scope that ends with it has its maps ended first, since they name
/// elements by their addresses (the file's comment). A document's end with its state, before its tree goes.
pub fn scopeEnds(root: *NodeBase) void {
    if (root.node_type != NodeBase.DOCUMENT_FRAGMENT_NODE) return;
    const maps = mapsOfRoot(root) orelse return;
    maps.deinit();
}

/// Whether `node`'s tree is a tree scope with maps of its own: what a caller that joins no scope
/// checks in a Debug build.
pub fn inScope(node: *NodeBase) bool {
    return mapsOfRoot(rootOf(node)) != null;
}

/// DOM move steps 13-20, once `node` is linked under `new_parent`: its light
/// subtree's elements leave `old_parent`'s scope and join `new_parent`'s -
/// the same one, often, and the move still forgets their order. Not yet
/// reached: nothing calls mutation.move (moveBefore removes and inserts, so
/// it reaches a `Subtree`'s `leaves` and `joins`), and mutation.move has never
/// compiled (docs/lessons/testing-a-hook-in-a-function-nothing-calls-has-never-compiled.md).
pub fn moved(node: *NodeBase, old_parent: *NodeBase, new_parent: *NodeBase) void {
    var old_scope: LazyScope = .{ .parent = old_parent };
    var new_scope: LazyScope = .{ .parent = new_parent };
    var at: ?*NodeBase = node;
    while (at) |current| : (at = nextInTree(current, node)) {
        const facts = factsOf(current) orelse continue;
        if (!facts.hasKeys()) continue;
        if (old_scope.get()) |maps| maps.unregister(facts, current, old_scope.root, old_scope.values);
        if (new_scope.get()) |maps| maps.register(facts, current, new_scope.root, new_scope.values);
    }
}

// =============================================================================
// The attribute change hooks (Element's attribute change steps)
// =============================================================================

/// What changed, for `nameChanged`: the element's ID or its name attribute,
/// and the number of the value it had, whose record the caller holds.
pub const OldName = union(enum) {
    /// Its ID changed from this value (`.empty` for none); its name attribute
    /// stands. The ID is read from the attribute list (lane nd2 N3:
    /// ElementData.idValue), which already holds the new value when the
    /// change steps run - so the old one is passed, as the name's is.
    id_was: ValueId,
    /// Its name attribute changed from this value (`.empty` for none).
    was: ValueId,
};

/// `node`'s element's ID or its name attribute changed: it leaves its tree scope's maps as they
/// hold it - its keys with `old` for the one that changed - and is put back as it is now. Nothing
/// when it is in no tree scope, or the attribute was set to the value it had (which keeps a known
/// order). `data` is the element's own (Element passes it: no lookup), and
/// its facts are read once for both (lane ins653 D24).
pub fn nameChanged(node: *NodeBase, data: element_data.View, old: OldName) void {
    // A parentless element is its own tree's root, no tree scope: the
    // parser's and createElement's attributes, set before insertion. First:
    // it costs one load.
    if (node.parent_node == null) return;
    const now = factsOfData(data);
    var were = now;
    switch (old) {
        .id_was => |value| {
            if (value == now.id) return;
            were.id = value;
        },
        // No kind reads the name of an element of no named type.
        .was => |value| {
            if (now.named_type == .other or value == now.name) return;
            were.name = value;
        },
    }
    const root = rootOf(node);
    const maps = mapsOfRoot(root) orelse return;
    const values = valuesOf(root) orelse return;
    // One ID for another, of an element whose name nobody reads: most changes.
    if (now.named_type == .other and were.id != .empty and now.id != .empty) if (maps.renameId(node, .of(values, were.id), .of(values, now.id))) return;
    maps.unregister(were, node, root, values);
    maps.register(now, node, root, values);
}

// =============================================================================
// The engine's view of a document's named properties
// =============================================================================

/// Whether a change of an element's ID or name can make or end a name of its document's (HTML 3.1.7), of which
/// the engine is told (`namedPropertyChanged`): it is an embed, form, iframe, img or object element.
pub inline fn mayNameDocument(data: element_data.View) bool {
    return data.name.named_type != .other;
}

/// `key` became, or stopped being, one of the supported property names of
/// the document whose tree `root` is (HTML 3.1.7): its `document_named`
/// entry gained its first element or lost its last. The engine keeps a named
/// property that shadows one of the document's built-ins as an own property
/// of its wrappers (engine.documentNamedPropertyChanged; lane docfast1,
/// GitHub #559) and is told here, as Blink's HTMLDocument::AddNamedItem and
/// RemoveNamedItem tell LocalWindowProxy and Gecko's Document::AddToNameTable
/// and RemoveFromNameTable bump the generation its ICs guard. A shadow root's
/// scope keeps no named kinds, so only a document's root is ever told.
fn namedPropertyChanged(root: *NodeBase, key: ValueId) void {
    if (root.node_type != NodeBase.DOCUMENT_NODE) return;
    const document = instanceOf(root) orelse return;
    const name = attribute_values.bytesIn(valuesOf(root), key);
    engine.documentNamedPropertyChanged(document, name) catch |err| {
        // Only memory: the shadow of a built-in's name could not be made or
        // taken away on one of the document's wrappers.
        log.warn("the engine could not follow document named property \"{s}\": {s}", .{ name, @errorName(err) });
    };
}

/// Whether `document`'s tree may have a named element (HTML 3.1.7): false
/// only when its maps are exact and hold no `document_named` key - most
/// documents - so a caller that would ask about every name it knows
/// (the engine making a document's wrapper) asks nothing.
pub fn mayHaveNamedElements(document: *runtime.Instance) bool {
    const root = instance_bridge.getNodeBase(document) orelse return false;
    if (root.parent_node != null) return false;
    const maps = mapsOfRoot(root) orelse return true;
    if (maps.degraded) return true;
    return maps.totals.get(.document_named) != 0;
}

// =============================================================================
// The readers
// =============================================================================

/// The maps of `scope_root`'s tree scope - a Document's or a ShadowRoot's -
/// rebuilt first if they were degraded; null when it is no tree scope's root
/// or they are still degraded (the caller walks), with `root` its node.
fn readableMaps(scope_root: *runtime.Instance) ?struct { maps: *Maps, root: *NodeBase } {
    const root = instance_bridge.getNodeBase(scope_root) orelse return null;
    if (root.parent_node != null) return null;
    const maps = mapsOfRoot(root) orelse return null;
    if (!maps.rebuild(root)) return null;
    return .{ .maps = maps, .root = root };
}

/// The first element of `root`'s light tree, in tree order, with `key` as a
/// `kind`; with `after` set, the first one after `after` instead.
fn findFrom(root: *NodeBase, start: ?*NodeBase, kind: Kind, key: ValueId) ?*NodeBase {
    var at = if (start) |node| nextInTree(node, root) else root.firstChild();
    while (at) |node| : (at = nextInTree(node, root)) {
        const facts = factsOf(node) orelse continue;
        if (hasKey(facts, kind, key)) return node;
    }
    return null;
}

/// What a reader is told about one key: how many elements have it (2 meaning
/// "two or more" when the maps could not be read and the tree was walked),
/// and the first of them in tree order - always for getElementById, and for
/// a named reader only when there is exactly one (several make a
/// collection, which finds its own order).
pub const Answer = struct {
    count: u32 = 0,
    first: ?*runtime.Instance = null,
};

/// The answer for (`kind`, `key`) in `root`'s maps: the remembered first, or
/// a walk to it (with `first_of_several` unset, none when there are several).
/// Null when the maps were found inexact (the caller walks).
fn answerFrom(maps: *Maps, root: *NodeBase, kind: Kind, key: Key, first_of_several: bool) ?Answer {
    return answerOf(maps, root, maps.known(kind, key), kind, key, first_of_several);
}

/// `answerFrom` for what the maps know of (`kind`, `key`), found already.
fn answerOf(maps: *Maps, root: *NodeBase, known: Maps.Known, kind: Kind, key: Key, first_of_several: bool) ?Answer {
    const entry = switch (known) {
        .nobody => return .{},
        .one => |place| return .{ .count = 1, .first = place.one().instance() },
        .some => |entry| entry,
    };
    if (entry.count > 1 and !first_of_several) return .{ .count = entry.count };
    if (entry.first) |link| {
        if (link.get()) |element| return .{ .count = entry.count, .first = element };
        _ = maps.inexact("a remembered element is gone", key.id);
        return null;
    }
    const found = findFrom(root, null, kind, key.id) orelse {
        _ = maps.inexact("no element has a kept key", key.id);
        return null;
    };
    const element = found.instance();
    entry.first = Link.to(element);
    return .{ .count = entry.count, .first = element };
}

/// The answer from a walk of `root`'s tree, counting to two.
fn walkAnswer(root: *NodeBase, kind: Kind, key: ValueId) Answer {
    const first = findFrom(root, null, kind, key) orelse return .{};
    const second = findFrom(root, first, kind, key);
    return .{ .count = if (second == null) 1 else 2, .first = instanceOf(first) };
}

/// getElementById's answer for `scope_root`'s tree scope.
pub const ById = union(enum) {
    /// No maps answer for this root - a plain DocumentFragment, or maps that
    /// could not be rebuilt: walk the tree.
    unindexed,
    found: ?*runtime.Instance,
};

/// DOM 4.2.4 getElementById for a Document or a ShadowRoot: "the first
/// element, in tree order, within this's descendants, whose ID is
/// elementId". `id` is not empty.
pub fn elementById(scope_root: *runtime.Instance, id: []const u8) ById {
    const readable = readableMaps(scope_root) orelse return .unindexed;
    if (readable.maps.totals.get(.id) == 0) return .{ .found = null };
    const key = valueOf(readable.root, id) orelse return .{ .found = null };
    const answer = answerFrom(readable.maps, readable.root, .id, key, true) orelse return .{ .found = walkAnswer(readable.root, .id, key.id).first };
    return .{ .found = answer.first };
}

/// `elementById` for a direct member (codegen/direct_members.zig; lane bind621, GitHub #621): the answer the maps have
/// now, read and nothing written. error.AskGeneric when giving it takes more: no maps for this root, maps to rebuild,
/// an ID whose first element is not known yet, a kept link that is gone.
///
/// The answer is kept with the text, for the next call that passes it (`Maps.ids_stamp`): `getElementById('app')` in a loop
/// reads the text, the scope's number and the element.
///
/// In line, as the member is: with what a call, its frame and an answer in memory cost, the look-up took half as long again.
pub inline fn knownElementById(root: *const NodeBase, id: *CallText) error{AskGeneric}!?*const NodeBase {
    const maps = known: {
        // The document's state as src/dom reads it (`queryContext`), at the byte it has in every document's State.
        if (root.node_type == NodeBase.DOCUMENT_NODE) break :known &(document_state.ofBase(root) orelse return error.AskGeneric).tree_index;
        // Of the rest only a shadow root, a tree scope's root, has maps.
        if (root.parent_node != null) return error.AskGeneric;
        break :known mapsOfRoot(@constCast(root)) orelse return error.AskGeneric;
    };
    if (maps.ids_stamp != 0 and id.found_stamp == maps.ids_stamp) {
        const kept: ?*const NodeBase = @ptrFromInt(id.found.place);
        if (builtin.mode == .debug) invariant.assert(kept == (firstWithId(maps, root, id) catch null), @src());
        return kept;
    }
    return keepAnswer(maps, root, id, try firstWithId(maps, root, id));
}

fn keepAnswer(maps: *Maps, root: *const NodeBase, id: *CallText, answer: ?*const NodeBase) ?*const NodeBase {
    if (maps.ids_stamp == 0) {
        const last = @import("agent_hosts.zig").stampsOf(root.instance().ctx) orelse return answer;
        last.* += 1;
        maps.ids_stamp = last.*;
    }
    id.found_stamp = maps.ids_stamp;
    id.found = .{ .place = @intFromPtr(answer) };
    return answer;
}

/// The first element of `root`'s scope with the ID `id`, by its maps alone.
noinline fn firstWithId(maps: *Maps, root: *const NodeBase, id: *CallText) error{AskGeneric}!?*const NodeBase {
    if (maps.degraded or maps.ended) return error.AskGeneric;
    if (maps.totals.get(.id) == 0) return null;
    const values = valuesOf(@constCast(root)) orelse return null;
    const place = maps.placeOfText(values, attribute_values.halfOf(id.hash()), @as(*const CallText, id)) orelse return null;
    // One element has it, as its ID, or `Entries` say who has: a place's one element has it as an ID in either scope.
    const entries = place.entries() orelse {
        const node = place.one();
        if (builtin.mode == .debug) invariant.assert(factsOf(node).?.id == place.key and rootOf(node) == root, @src());
        return node;
    };
    const entry = entries.getPtrConst(.id);
    if (entry.count == 0) return null;
    const element = (entry.first orelse return error.AskGeneric).get() orelse return error.AskGeneric;
    // An element's, so a node's (the maps hold no other): where its state has it, with no hook asked.
    const node = @import("node_base.zig").ofState(element.state);
    if (builtin.mode == .debug) invariant.assert(node == instance_bridge.getNodeBase(element), @src());
    return node;
}

/// What a selector query's ID path (dom.selector_matching `forEachById`, lane
/// perf2) reads of one ID in a tree scope: how many of its elements have the
/// ID, the first in tree order, and - asked for, with several - all of them
/// in tree order (Blink's TreeScope GetAllElementsById), borrowed until the
/// maps next change.
pub const IdElements = struct {
    count: u32 = 0,
    first: ?*runtime.Instance = null,
    ordered: []const Link = &.{},
};

/// `IdElements` for `id` in the tree scope whose root is `root` (a
/// Document's or a ShadowRoot's). Null when `root`
/// is no tree scope's root or its maps cannot answer exactly (degraded, or
/// found inexact on the way): the caller walks the tree, as every reader
/// does.
pub fn idElements(root: *NodeBase, id: []const u8, all: bool) ?IdElements {
    if (root.parent_node != null or id.len == 0) return null;
    const maps = mapsOfRoot(root) orelse return null;
    if (!maps.rebuild(root)) return null;
    if (maps.totals.get(.id) == 0) return .{};
    const hash = attribute_values.halfOf(attribute_values.hashOf(id));
    const place = maps.placeOfText(valuesOf(root) orelse return .{}, hash, id) orelse return .{};
    const key: Key = .{ .id = place.key, .hash = hash };
    const known = maps.knownIn(.id, place);
    if (all) switch (known) {
        .some => |entry| if (entry.count > 1) {
            const list = orderedFrom(maps, root, .id, key) orelse return null;
            return .{ .count = @intCast(list.len), .first = list[0].get(), .ordered = list };
        },
        .nobody, .one => {},
    };
    const answer = answerOf(maps, root, known, .id, key, true) orelse return null;
    return .{ .count = answer.count, .first = answer.first };
}

/// The named elements (`.document`) or named-object elements (`.window`) of
/// `document`'s tree named `name`: how many, and the element when there is
/// exactly one.
pub fn named(document: *runtime.Instance, kind: NamedKind, name: []const u8) Answer {
    if (name.len == 0) return .{};
    const root = instance_bridge.getNodeBase(document) orelse return .{};
    const map_kind = kind.kind() orelse {
        // `.all`: a walk, counting to two.
        const key = (valueOf(root, name) orelse return .{}).id;
        const first = findAllFrom(root, null, key) orelse return .{};
        const second = findAllFrom(root, first, key);
        return .{ .count = if (second == null) 1 else 2, .first = instanceOf(first) };
    };
    const maps = if (readableMaps(document)) |readable| readable.maps else null;
    const key = keyOf(root, maps, map_kind, name) orelse return .{};
    return answerFrom(maps orelse return walkAnswer(root, map_kind, key.id), root, map_kind, key, false) orelse walkAnswer(root, map_kind, key.id);
}

/// `name`'s number for a reader of `kind` in `root`'s tree, whose maps are `maps` when they can be
/// read; null when they say no element has a name of that kind - most documents - or no attribute
/// has these bytes. The first asks nothing of the text.
fn keyOf(root: *NodeBase, maps: ?*Maps, kind: Kind, name: []const u8) ?Key {
    if (maps) |readable| if (readable.totals.get(kind) == 0) return null;
    return valueOf(root, name);
}

/// Whether `name` is one of `document`'s named elements' (or its Window's
/// named-object elements') names: WebIDL's "is P a supported property
/// name?", for one P.
pub fn isNamed(document: *runtime.Instance, kind: NamedKind, name: []const u8) bool {
    if (name.len == 0) return false;
    const root = instance_bridge.getNodeBase(document) orelse return false;
    const map_kind = kind.kind() orelse return findAllFrom(root, null, (valueOf(root, name) orelse return false).id) != null;
    const maps = if (readableMaps(document)) |readable| readable.maps else null;
    const key = keyOf(root, maps, map_kind, name) orelse return false;
    return (maps orelse return findFrom(root, null, map_kind, key.id) != null).known(map_kind, key) != .nobody;
}

/// Add each of `document`'s elements named `name` as a `kind`, in tree
/// order, with `add(context, element)`: a named-property collection's
/// contents. From the maps' ordered list, built once per change of the
/// name's elements; from a walk when the maps cannot be read.
pub fn collectNamed(
    document: *runtime.Instance,
    kind: NamedKind,
    name: []const u8,
    context: anytype,
    comptime add: anytype,
) !void {
    if (name.len == 0) return;
    const root = instance_bridge.getNodeBase(document) orelse return;
    const map_kind = kind.kind() orelse {
        // `.all`: a walk.
        const key = (valueOf(root, name) orelse return).id;
        var at = findAllFrom(root, null, key);
        while (at) |node| : (at = findAllFrom(root, node, key)) try add(context, node.instance());
        return;
    };
    const maps = if (readableMaps(document)) |readable| readable.maps else null;
    const key = keyOf(root, maps, map_kind, name) orelse return;
    if (maps) |readable| if (orderedFrom(readable, root, map_kind, key)) |list| {
        for (list) |link| try add(context, link.get().?);
        return;
    };
    var at = findFrom(root, null, map_kind, key.id);
    while (at) |node| : (at = findFrom(root, node, map_kind, key.id)) try add(context, node.instance());
}

/// The entry's elements in tree order (Blink GetAllElementsById): kept,
/// built by a walk from its first, or null when it cannot be built (no
/// memory, or the maps were found inexact) and the caller walks. Borrowed
/// until the maps next change.
fn orderedFrom(maps: *Maps, root: *NodeBase, kind: Kind, key: Key) ?[]const Link {
    const entry = switch (maps.known(kind, key)) {
        .nobody => return &.{},
        // A list has no room in a place.
        .one => |place| (maps.entriesOf(place) catch return null).getPtr(kind),
        .some => |entry| entry,
    };
    if (entry.ordered) |list| {
        for (list) |link| if (link.get() == null) {
            _ = maps.inexact("a remembered element is gone", key.id);
            return null;
        };
        return list;
    }
    const list = maps.allocator.alloc(Link, entry.count) catch return null;
    // From the first when it is known (Blink starts its walk there too):
    // nothing before it has the key.
    const known_first: ?*NodeBase = if (entry.first) |link| (if (link.get()) |element| instance_bridge.getNodeBase(element) else null) else null;
    var filled: usize = 0;
    var at = known_first orelse findFrom(root, null, kind, key.id);
    while (at) |node| : (at = findFrom(root, node, kind, key.id)) {
        if (filled == list.len) break;
        list[filled] = Link.to(node.instance());
        filled += 1;
    }
    // Fewer elements than the count, or more (the loop stopped on one):
    // the maps are not exact.
    if (filled != list.len or at != null) {
        maps.allocator.free(list);
        _ = maps.inexact("the tree's elements do not match a kept count", key.id);
        return null;
    }
    entry.ordered = list;
    entry.first = list[0];
    return list;
}

/// HTML 3.1.7 a Document's supported property names (`.document`), or the
/// element-contributed part of a Window's (`.window`): for each element of
/// `document`'s tree in tree order, its ID and then its name when they make
/// it a named element, later duplicates ignored. Owned by `allocator`. A
/// walk - only enumeration asks - and none when the maps hold no name.
pub fn supportedNames(document: *runtime.Instance, kind: NamedKind, allocator: std.mem.Allocator) ![]runtime.DOMString {
    const root = instance_bridge.getNodeBase(document) orelse return &.{};
    const map_kind = kind.kind();
    if (map_kind) |k| {
        if (readableMaps(document)) |readable| {
            if (readable.maps.totals.get(k) == 0) return &.{};
        }
    }
    var names: std.ArrayList(runtime.DOMString) = .empty;
    errdefer {
        for (names.items) |*name| name.deinit(allocator);
        names.deinit(allocator);
    }
    // The values' numbers: nothing runs script during the walk, so each names its record to the end.
    var seen: std.AutoHashMapUnmanaged(ValueId, void) = .empty;
    defer seen.deinit(allocator);
    const values = valuesOf(root);
    var at = root.firstChild();
    while (at) |node| : (at = nextInTree(node, root)) {
        const keys = if (map_kind) |k| keysOf(factsOf(node) orelse continue, k) else allKeysOf(node) orelse continue;
        for (keys) |key| {
            if (key == .empty) continue;
            const gop = try seen.getOrPut(allocator, key);
            if (gop.found_existing) continue;
            var copy = try runtime.DOMString.initDupe(allocator, attribute_values.bytesIn(values, key));
            errdefer copy.deinit(allocator);
            try names.append(allocator, copy);
        }
    }
    return names.toOwnedSlice(allocator);
}

// =============================================================================
// The named-property collections a document keeps (weakly)
// =============================================================================

fn documentMaps(document: *runtime.Instance) ?*Maps {
    const maps = (implementation.read().document orelse return null)(document) orelse return null;
    return if (maps.ended) null else maps;
}

/// The collection `document`'s `kind` named getter made for `name` before,
/// while its wrapper lives; null for none (a gone one's link is dropped).
pub fn cachedCollection(document: *runtime.Instance, kind: NamedKind, name: []const u8) ?*runtime.Instance {
    const maps = documentMaps(document) orelse return null;
    const collections = maps.collections.getPtr(name) orelse return null;
    const slot = collections.of(kind);
    if (slot.*) |link| {
        if (link.get()) |collection| return collection;
        slot.* = null;
    }
    if (!collections.live()) {
        const owned = maps.collections.getKey(name).?;
        _ = maps.collections.remove(name);
        maps.collections_guard.noteRemoval(&maps.collections);
        maps.allocator.free(owned);
    }
    return null;
}

/// Remember `collection` as `document`'s `kind` named collection for `name`.
/// When the cache has grown to its sweep size, the names whose collections
/// are all gone go first, and the next sweep waits for twice what stays
/// (never under 16). Out of memory, it is not remembered: the next read
/// makes another.
pub fn rememberCollection(document: *runtime.Instance, kind: NamedKind, name: []const u8, collection: *runtime.Instance) void {
    const maps = documentMaps(document) orelse return;
    if (maps.collections.count() >= maps.sweep_at) sweepCollections(maps);
    maps.collections_guard.beforeInsert(&maps.collections);
    const gop = maps.collections.getOrPut(maps.allocator, name) catch return;
    if (!gop.found_existing) {
        gop.key_ptr.* = maps.allocator.dupe(u8, name) catch {
            maps.collections.removeByPtr(gop.key_ptr);
            maps.collections_guard.noteRemoval(&maps.collections);
            return;
        };
        gop.value_ptr.* = .{};
    }
    gop.value_ptr.of(kind).* = Link.to(collection);
}

fn sweepCollections(maps: *Maps) void {
    var gone: std.ArrayList([]const u8) = .empty;
    defer gone.deinit(maps.allocator);
    var it = maps.collections.iterator();
    while (it.next()) |kv| {
        if (!kv.value_ptr.live()) gone.append(maps.allocator, kv.key_ptr.*) catch break;
    }
    for (gone.items) |name| {
        _ = maps.collections.remove(name);
        maps.collections_guard.noteRemoval(&maps.collections);
        maps.allocator.free(name);
    }
    maps.sweep_at = @max(16, 2 * maps.collections.count());
}

/// HTML 3.1.7 / 7.2.2.3 step 4: the live named-property collection of
/// `document` for `name` - the one made before, while its wrapper lives,
/// else a new one, remembered. The caller hands it to script, whose wrapper
/// then owns it (or, natively, frees it itself).
pub fn namedCollection(document: *runtime.Instance, kind: NamedKind, name: []const u8) !*runtime.Instance {
    if (cachedCollection(document, kind, name)) |collection| return collection;
    const interfaces = @import("interfaces");
    const allocator = if (documentMaps(document)) |maps| maps.allocator else document.ctx.allocator;
    const collection = try interfaces.HTMLCollection.init(allocator, document.ctx);
    errdefer interfaces.HTMLCollection.deinit(collection);
    try live_collections.namedItems(collection, document, kind, name);
    rememberCollection(document, kind, name, collection);
    return collection;
}

/// How many names `document`'s collection cache holds (tests).
pub fn cachedCollectionNames(document: *runtime.Instance) usize {
    const maps = documentMaps(document) orelse return 0;
    return maps.collections.count();
}

// =============================================================================
// The getElementsBy* lists and the parsed selectors a document keeps (lane perf2)
// =============================================================================

/// Which of DOM's and HTML's lists by argument a kept list is: Blink's
/// CollectionType / NodeListType in NodeListsNodeData's key.
///
/// A word of its own: a byte beside `ListKey.has_namespace` was written alone and hashed with it, four bytes at once, which
/// waits for the store (lane sel667).
pub const ListKind = enum(u64) {
    /// getElementsByClassName (Blink kClassCollectionType).
    class_names,
    /// getElementsByTagName (kTagCollectionType).
    qualified_name,
    /// getElementsByTagNameNS (kTagCollectionNSType).
    namespace_local_name,
    /// getElementsByName (kNameNodeListType): a NodeList.
    elements_by_name,
};

/// A kept list's key: its kind, its root (by link: an address reissued to
/// another node is another key) and its argument. Blink's
/// NodeListsNodeData keys (type, name) on the root node itself; a document
/// keeps every root's here, under its current node document (so a root
/// adopted elsewhere starts over there, as DOM's "as long as root's node
/// document's type has not changed" allows).
pub const ListKey = struct {
    kind: ListKind,
    root: *runtime.Instance,
    root_generation: u64,
    /// getElementsByTagNameNS's namespace after DOM 4.2.6 step 1 ("" is
    /// null): `namespace` is meaningful only with `has_namespace`.
    has_namespace: bool = false,
    namespace: []const u8 = "",
    name: []const u8,
};

const ListKeyContext = struct {
    /// The name's hash as a value's is worked out - a multiplication, for a
    /// short one - with the fixed-size fields folded in, and the namespace's
    /// the same way when there is one. Every getElementsBy* call hashes its
    /// key (`cachedList`, `knownList`): the streaming hasher first used here
    /// was about 450 of the 6,200 instructions of a getElementsByName
    /// iteration (Linux, main e23fab0d3; lane gebn1, GitHub #595). Each
    /// string's hash takes its length and each fold multiplies, so ("ab",
    /// "c") and ("a", "bc") stay apart; `eql` decides.
    pub fn hash(_: ListKeyContext, key: ListKey) u64 {
        const of_name = hashOf(key.kind, key.root, key.root_generation, key.has_namespace, attribute_values.hashOf(key.name));
        return if (key.namespace.len == 0) of_name else fold(of_name, attribute_values.hashOf(key.namespace));
    }

    /// The hash of a key with no namespace's text, whose name's hash is `of_name`.
    inline fn hashOf(kind: ListKind, root: *const runtime.Instance, generation: u64, has_namespace: bool, of_name: u64) u64 {
        const fixed: u64 = @intFromPtr(root) ^ (generation *% 0x9E3779B97F4A7C15) ^
            (@as(u64, @backingInt(kind)) << 56) ^ (@as(u64, @intFromBool(has_namespace)) << 48);
        return fold(fixed, of_name);
    }

    /// `a` and `b` in one word, every bit of both in its high and its low
    /// bits: the map reads both ends.
    inline fn fold(a: u64, b: u64) u64 {
        const mixed = (a ^ std.math.rotl(u64, b, 32)) *% 0x9E3779B97F4A7C15;
        return mixed ^ (mixed >> 32);
    }

    pub fn eql(_: ListKeyContext, a: ListKey, b: ListKey) bool {
        return a.kind == b.kind and a.root == b.root and a.root_generation == b.root_generation and
            a.has_namespace == b.has_namespace and attribute_values.sameText(a.name, b.name) and
            attribute_values.sameText(a.namespace, b.namespace);
    }
};

/// A document's query caches (`Maps.query_caches`).
pub const QueryCaches = struct {
    /// The getElementsBy* lists by root and argument, each by link: a WEAK
    /// cache, as WebKit's NodeListsNodeData (m_atomNameCaches, raw pointers
    /// each list's destructor removes: NameNodeList::~NameNodeList ->
    /// removeCacheWithAtomName, Source/WebCore/dom/NodeRareData.h) and
    /// Gecko's nsContentList hashtables (raw pointers removed at the list's
    /// last release: RemoveFromFuncStringHashtable, dom/base/nsContentList.cpp)
    /// are. The wrapper cache owns a list; a link that no longer reads its
    /// list answers nothing and is dropped - its slot freed, its teardown
    /// done, or its wrapper taken by the collector, from that collection's
    /// pause on (live_collections.Link.get; lane nl687, GitHub #687): the next
    /// call makes a new list, never the dropped one wrapped again without
    /// its expandos. Blink's cache is STRONG - NodeListsNodeData's
    /// HeapHashMap<NamedNodeListKey, Member<LiveNodeListBase>>, traced from
    /// the root's rare data (core/dom/node_lists_node_data.h), so a list and
    /// its wrapper live as long as their root - and Oilpan frees root and
    /// lists together. Here the cache is the document's, keyed by root, and
    /// a list holds its root by count: a strong keep would hold a detached
    /// root and its tree for the document's life, a cycle no count sees.
    /// Keys own their strings.
    lists: std.HashMapUnmanaged(ListKey, Link, ListKeyContext, std.hash_map.default_max_load_percentage) = .empty,
    /// The size at which keeping a list first sweeps out the gone ones.
    lists_sweep_at: u32 = 16,
    /// Gives the places of the gone ones back. A sweep makes them empty and not free, and a look-up that finds nothing ends at a
    /// free place: after 800,000 lists had come and gone, one call was 332,500 instructions for 13,000 (GitHub #953).
    lists_guard: tombstones.TombstoneGuard = .{},
    /// The parsed selectors, by their text: Blink's SelectorQueryCache.
    selectors: SelectorQueryCache,
    /// The query index (dom.query_index; lane qperf1): read only while the
    /// document's changes are reported to it.
    index: query_index.Slot = .{},
    /// The image maps (dom.image_maps; GitHub #624).
    image_maps: image_maps.Slot = .{},
    /// The :has() results of the query running now, in a table every query
    /// restarts (selector_matching.HasCache, QueryHas; GitHub #636, [ruling
    /// has2-2]): made by the first query that keeps :has() results, so a
    /// document that never runs one pays this pointer.
    has_results: ?*HasCache = null,
    /// The XPath expressions, compiled, by their text: made by the first that is asked.
    expressions: ?*KeptExpressions = null,
    /// The static lists whose nodes a tree of the document keeps.
    tree_lists: TreeLists,
    /// Debug builds: what the document's DOM queries did (`queryStats`).
    stats: if (builtin.mode == .debug) QueryStats else void = if (builtin.mode == .debug) .{} else {},

    fn deinit(self: *QueryCaches, allocator: std.mem.Allocator) void {
        var keys = self.lists.keyIterator();
        while (keys.next()) |key| freeKeyStrings(allocator, key.*);
        self.lists.deinit(allocator);
        self.selectors.deinit();
        self.index.deinit();
        self.image_maps.deinit();
        self.tree_lists.deinit();
        if (self.has_results) |cache| {
            cache.deinit();
            allocator.destroy(cache);
            self.has_results = null;
        }
        if (self.expressions) |kept| {
            kept.deinit(allocator);
            allocator.destroy(kept);
            self.expressions = null;
        }
    }
};

const HasCache = @import("selector_matching.zig").HasCache;
const KeptExpressions = @import("xpath/kept_expressions.zig").KeptExpressions;
const TreeLists = @import("node_holds.zig").TreeLists;
const SelectorQueryCache = @import("selector").SelectorQueryCache;

fn freeKeyStrings(allocator: std.mem.Allocator, key: ListKey) void {
    allocator.free(key.name);
    if (key.namespace.len != 0) allocator.free(key.namespace);
}

/// `document`'s query caches, made on first use; null for no live document
/// (or one whose teardown began), or out of memory: the caller does without.
fn queryCaches(document: *runtime.Instance) ?*QueryCaches {
    return queryCachesIn(document, documentMaps(document) orelse return null);
}

/// `queryCaches` for a caller that has `document`'s maps.
inline fn queryCachesIn(document: *runtime.Instance, maps: *Maps) ?*QueryCaches {
    return maps.query_caches orelse makeQueryCaches(document, maps);
}

noinline fn makeQueryCaches(document: *runtime.Instance, maps: *Maps) ?*QueryCaches {
    const stamps = @import("agent_hosts.zig").stampsOf(document.ctx);
    const caches = maps.allocator.create(QueryCaches) catch return null;
    caches.* = .{ .selectors = .initStamped(maps.allocator, stamps), .tree_lists = .{ .allocator = maps.allocator } };
    maps.query_caches = caches;
    return caches;
}

/// `document`'s table of :has() results for its queries (QueryCaches.
/// has_results), made on the first ask; null with no live document or no
/// memory (the query walks every argument). Its allocator is the
/// document's, for the heap table it grows into.
pub fn queryHasResults(document: *runtime.Instance) ?*HasCache {
    const maps = documentMaps(document) orelse return null;
    const caches = queryCachesIn(document, maps) orelse return null;
    if (caches.has_results) |cache| return cache;
    const cache = maps.allocator.create(HasCache) catch return null;
    cache.* = .{ .allocator = maps.allocator };
    caches.has_results = cache;
    return cache;
}

/// The static lists that count on a tree of `document` (node_holds.TreeLists), or null where it has none to give.
pub fn treeLists(document: *runtime.Instance) ?*TreeLists {
    return &(queryCaches(document) orelse return null).tree_lists;
}

/// The XPath expressions that `document` keeps compiled, with the allocator they are kept with; null when it has none to give (the caller
/// compiles for the one call).
pub fn keptExpressions(document: *runtime.Instance) ?struct { *KeptExpressions, std.mem.Allocator } {
    const maps = documentMaps(document) orelse return null;
    const caches = queryCachesIn(document, maps) orelse return null;
    if (caches.expressions) |kept| return .{ kept, maps.allocator };
    const kept = maps.allocator.create(KeptExpressions) catch return null;
    kept.* = .{};
    caches.expressions = kept;
    return .{ kept, maps.allocator };
}

/// `document`'s :has() table if a query made one (tests).
pub fn keptQueryHasResults(document: *runtime.Instance) ?*HasCache {
    const maps = documentMaps(document) orelse return null;
    const caches = maps.query_caches orelse return null;
    return caches.has_results;
}

/// The list `document` keeps for `key`, while it lives; null for none (a
/// gone one's entry is dropped). `document` is the root's node document.
pub fn cachedList(document: *runtime.Instance, key: ListKey) ?*runtime.Instance {
    const maps = documentMaps(document) orelse return null;
    const caches = maps.query_caches orelse return null;
    const entry = caches.lists.getEntry(key) orelse return null;
    if (entry.value_ptr.get()) |list| return list;
    const owned = entry.key_ptr.*;
    caches.lists.removeByPtr(entry.key_ptr);
    caches.lists_guard.noteRemoval(&caches.lists);
    freeKeyStrings(maps.allocator, owned);
    return null;
}

/// The list of `kind` that `document` keeps for `root` and `text`, for a direct member (`cachedList`): looked up in line, by
/// the hash of the text's words. A gone list's entry stays for the generic call to drop.
///
/// `document.getElementsByName('row')` in a loop asks for the same few lists with a new String each time. A key of nine words
/// was made for each ask, written and read back, and the map's own look-up was 230 instructions (lane sel667, GitHub #595).
pub fn knownList(document: *runtime.Instance, kind: ListKind, root: *runtime.Instance, text: *const CallText) ?*runtime.Instance {
    const caches = (mapsOfDocument(document) orelse return null).query_caches orelse return null;
    const generation = runtime.SlabAllocator.generationOf(root);
    const hash = ListKeyContext.hashOf(kind, root, generation, false, text.hash());
    const place = map_probe.placeOf(&caches.lists, hash, IsList{ .kind = kind, .root = root, .generation = generation, .text = text }) orelse return null;
    return map_probe.valueAt(&caches.lists, place).get();
}

/// What `knownList` asks of a key in its probe (map_probe.zig).
const IsList = struct {
    kind: ListKind,
    root: *runtime.Instance,
    generation: u64,
    text: *const CallText,

    pub inline fn is(self: IsList, key: *const ListKey) bool {
        return key.root == self.root and key.kind == self.kind and key.root_generation == self.generation and !key.has_namespace and
            self.text.is(key.name);
    }
};

/// Keep `list` as `document`'s list for `key`. When the cache has grown to
/// its sweep size, the gone lists (and those of gone roots) go first, and
/// the next sweep waits for twice what stays (never under 16). Out of
/// memory, it is not kept: the next call makes another.
pub fn rememberList(document: *runtime.Instance, key: ListKey, list: *runtime.Instance) void {
    const caches = queryCaches(document) orelse return;
    const allocator = documentMaps(document).?.allocator;
    if (caches.lists.count() >= caches.lists_sweep_at) sweepLists(caches, allocator);
    caches.lists_guard.beforeInsert(&caches.lists);
    const gop = caches.lists.getOrPut(allocator, key) catch return;
    if (!gop.found_existing) {
        const name = allocator.dupe(u8, key.name) catch {
            caches.lists.removeByPtr(gop.key_ptr);
            caches.lists_guard.noteRemoval(&caches.lists);
            return;
        };
        const namespace: []const u8 = if (key.namespace.len == 0) "" else allocator.dupe(u8, key.namespace) catch {
            allocator.free(name);
            caches.lists.removeByPtr(gop.key_ptr);
            caches.lists_guard.noteRemoval(&caches.lists);
            return;
        };
        gop.key_ptr.* = key;
        gop.key_ptr.name = name;
        gop.key_ptr.namespace = namespace;
    }
    gop.value_ptr.* = Link.to(list);
}

fn sweepLists(caches: *QueryCaches, allocator: std.mem.Allocator) void {
    var gone: std.ArrayList(ListKey) = .empty;
    defer gone.deinit(allocator);
    var it = caches.lists.iterator();
    while (it.next()) |kv| {
        const root_live = runtime.SlabAllocator.generationOf(kv.key_ptr.root) == kv.key_ptr.root_generation;
        if (!root_live or kv.value_ptr.get() == null) gone.append(allocator, kv.key_ptr.*) catch break;
    }
    for (gone.items) |key| {
        _ = caches.lists.remove(key);
        caches.lists_guard.noteRemoval(&caches.lists);
        freeKeyStrings(allocator, key);
    }
    caches.lists_sweep_at = @max(16, 2 * caches.lists.count());
}

/// How many getElementsBy* lists `document` keeps (tests).
pub fn cachedLiveCollections(document: *runtime.Instance) usize {
    const maps = documentMaps(document) orelse return 0;
    const caches = maps.query_caches orelse return 0;
    return caches.lists.count();
}

/// The places of the table of `document`'s getElementsBy* lists (tests).
pub fn listPlaces(document: *runtime.Instance) tombstones.SlotCounts {
    const maps = documentMaps(document) orelse return .{};
    const caches = maps.query_caches orelse return .{};
    return tombstones.slotCounts(&caches.lists);
}

/// The places of the table of `document`'s named collections (tests).
pub fn collectionPlaces(document: *runtime.Instance) tombstones.SlotCounts {
    const maps = documentMaps(document) orelse return .{};
    return tombstones.slotCounts(&maps.collections);
}

/// `document`'s parsed-selector cache, made on first use; null when it has
/// none to give (the caller parses for the one call).
pub fn selectorCache(document: *runtime.Instance) ?*SelectorQueryCache {
    const caches = queryCaches(document) orelse return null;
    return &caches.selectors;
}

/// What one DOM query call reads of its document, in ONE lookup of the
/// document's state (lane match1, GitHub #649, [ruling match1-3]): whether
/// it is an HTML document (HTML 4.16.2), its mode (Selectors 4 6.6/6.7: in
/// quirks mode IDs and classes match ASCII case-insensitively), and its
/// query caches - null when its teardown began or there is no memory for
/// them (the caller parses for the one call). The three were three lookups
/// of the state in the Browser's side table (document_internals'
/// getDocumentType and getMode, and the caches through Document's
/// treeIndexOf hook), 174-243 instructions of every matches() and closest()
/// call. Blink reads the same as fields of its Document (InQuirksMode,
/// GetSelectorQueryCache). All unset for no live Document.
///
/// One word, so that a call has it in a register: two booleans written beside
/// a pointer and read back as 16 bytes made every call wait for its own
/// stores (lane sel667; tests/dom/sel667_one_word_test.zig). The booleans are
/// in the bits an address of the caches has clear.
pub const QueryContext = packed struct(u64) {
    html_document: bool = false,
    quirks: bool = false,
    address_bits: u62 = 0,

    const flag_bits: u64 = 0b11;

    comptime {
        if (@alignOf(QueryCaches) <= flag_bits or @sizeOf(usize) != @sizeOf(u64)) @compileError("the caches' address has no room for the flags");
    }

    inline fn of(html_document: bool, quirks: bool, kept: ?*QueryCaches) QueryContext {
        var context: QueryContext = @bitCast(@as(u64, @intFromPtr(kept)));
        context.html_document = html_document;
        context.quirks = quirks;
        return context;
    }

    pub inline fn caches(self: QueryContext) ?*QueryCaches {
        return @ptrFromInt(@as(u64, @bitCast(self)) & ~flag_bits);
    }
};

pub inline fn queryContext(document: *runtime.Instance) QueryContext {
    // document_state is src/dom's: the state Document's own hooks read
    // (Document.treeIndexOf, document_internals) - no impl is named.
    const internal = stateOfDocument(document) orelse return .{};
    const maps = &internal.tree_index;
    const caches: ?*QueryCaches = if (maps.ended) null else queryCachesIn(document, maps);
    if (builtin.mode == .debug) if (caches) |c| {
        c.stats.context_reads += 1;
    };
    return .of(internal.doc_type == .html, internal.mode == .quirks, caches);
}

/// `document`'s query index (dom.query_index): the lists its queries asked
/// for and paid for, right for the tree as it is - made empty on the first
/// ask, and the document's changes reported to it from here on - or null with
/// no live document or no memory. Borrowed until the tree next changes; the caller runs no script while it
/// reads it.
pub fn queryIndex(document: *runtime.Instance) ?*query_index.Index {
    const caches = queryCaches(document) orelse return null;
    return queryIndexIn(caches, document, instance_bridge.getNodeBase(document) orelse return null);
}

/// `queryIndex` for a query that has the document's caches and its node at
/// hand.
pub inline fn queryIndexIn(caches: *QueryCaches, document: *runtime.Instance, node: *NodeBase) ?*query_index.Index {
    const refcount = @import("refcount.zig");
    const counts = refcount.countsOfDocumentNode(node) orelse return null;
    const watched = refcount.watchQueries(counts);
    if (caches.index.current(watched, counts.referencing_nodes)) |index| return index;
    const maps = documentMaps(document) orelse return null;
    return caches.index.make(maps.allocator, document, counts.referencing_nodes);
}

/// `document`'s query index if it is right as it is (query_index.Slot.standing).
pub fn standingQueryIndex(document: *runtime.Instance, caches: *const QueryCaches) ?*query_index.Index {
    const counts = @import("refcount.zig").documentCounts(document) orelse return null;
    return caches.index.standing(counts.version.query_watch, counts.referencing_nodes);
}

/// refcount's report of `change` in `document`'s tree to the query index: whether the index is right for the tree as it is
/// now (query_index.Slot.follow).
pub fn queryIndexFollows(document: *runtime.Instance, change: query_index.Change) bool {
    const maps = documentMaps(document) orelse return false;
    const caches = maps.query_caches orelse return false;
    return caches.index.follow(change);
}

/// `document`'s image maps at its current tree version (dom.image_maps;
/// GitHub #624), made by one walk on the first question at a version; null
/// with no live document, no version or no memory (the caller walks
/// itself). Borrowed until the tree next changes: the caller runs no script
/// while it reads it.
pub fn imageMaps(document: *runtime.Instance) ?*image_maps.Index {
    const version = live_collections.treeVersion(document) orelse return null;
    const caches = queryCaches(document) orelse return null;
    const maps = documentMaps(document) orelse return null;
    return caches.image_maps.current(maps.allocator, version, document);
}

/// A walk of `document`'s tree for an image-map question (Debug counts:
/// dom.image_maps).
pub fn noteImageMapWalk(document: *runtime.Instance) void {
    if (builtin.mode != .debug) return;
    const caches = queryCaches(document) orelse return;
    caches.image_maps.noteWalk();
}

/// `document`'s image-map counts (Debug; tests).
pub fn imageMapCounts(document: *runtime.Instance) image_maps.Counts {
    const maps = documentMaps(document) orelse return .{};
    const caches = maps.query_caches orelse return .{};
    return caches.image_maps.countsNow();
}

/// Whether `document`'s query index holds a list now, at any version
/// (tests).
pub fn hasQueryIndex(document: *runtime.Instance) bool {
    return queryIndexStats(document).lists > 0;
}

/// What `document`'s query index holds now (tests).
pub fn queryIndexStats(document: *runtime.Instance) query_index.Stats {
    const maps = documentMaps(document) orelse return .{};
    const caches = maps.query_caches orelse return .{};
    const index = caches.index.index orelse return .{};
    return index.stats();
}

/// Frees `document`'s query index: the next query starts over (tests; an idle loop frees every one of its Browser,
/// query_index.releaseAll).
pub fn releaseQueryIndex(document: *runtime.Instance) void {
    const maps = documentMaps(document) orelse return;
    if (maps.query_caches) |caches| caches.index.release();
}

/// Brings every list of `document`'s query index up to the tree and compares it with a new walk (query_index.Index.audit;
/// tests): how many there were, the words they hold and the elements that bounds them by.
pub fn auditQueryIndex(document: *runtime.Instance) struct { lists: usize = 0, held: usize = 0, elements: usize = 0 } {
    const counts = @import("refcount.zig").documentCounts(document) orelse return .{};
    const maps = documentMaps(document) orelse return .{};
    const caches = maps.query_caches orelse return .{};
    const index = caches.index.standing(counts.version.query_watch, counts.referencing_nodes) orelse return .{};
    const held = index.held();
    return .{ .lists = index.audit(), .held = held, .elements = index.elements };
}

/// How many parsed selectors `document` keeps (tests).
pub fn cachedSelectors(document: *runtime.Instance) usize {
    const maps = documentMaps(document) orelse return 0;
    const caches = maps.query_caches orelse return 0;
    return caches.selectors.count();
}

/// Debug builds: what `document`'s DOM queries did (lane match1, GitHub
/// #649; tests).
pub const QueryStats = struct {
    /// Reads of the document's state for a query (one a call).
    context_reads: usize = 0,
    /// Walks from a query's scope to its tree's root to find a shadow root.
    root_walks: usize = 0,
    /// matches() and closest() candidates answered by each fast path, and
    /// by the general matcher.
    fast_tag: usize = 0,
    fast_class: usize = 0,
    fast_id: usize = 0,
    fast_attribute: usize = 0,
    fast_all: usize = 0,
    fast_filtered: usize = 0,
    general: usize = 0,
    /// The matchers made for matches() and closest() (selector_matching.DomCall), and the reads of an attribute selector's
    /// name as an id for them (selector.AttributeOperand).
    matchers: usize = 0,
    name_reads: usize = 0,
    /// The selectors of a list a walk matched at an element, past what its
    /// name, attributes and class said of them (selector_matching.ListFilter).
    list_matches: usize = 0,
    /// The elements a :has() walk matched with the whole of its argument, past
    /// the first simple selector of it (selector_matching.Matcher.
    /// anyBelowMatches).
    has_matches: usize = 0,
    /// The attribute values a walk for one attribute selector compared with
    /// the selector's by their bytes (selector_matching.ValueVerdicts).
    values_compared: usize = 0,
    /// querySelector and querySelectorAll candidates whose combinators the
    /// query's chain walked (selector_matching.QueryChain), and those an
    /// ancestor's remembered answer decided.
    chained: usize = 0,
    remembered: usize = 0,
    /// The siblings a chain asked for a selector whose combinator is a
    /// sibling's.
    siblings: usize = 0,
    /// Candidates tested by their own compound alone, the one element with
    /// the selector's ID having decided its combinators
    /// (selector_matching.forEachBelowId).
    below_id: usize = 0,
    /// The elements their walks visited, and those the making of the query
    /// index's lists did (dom.query_index).
    visited: usize = 0,
    listed: usize = 0,
    /// What the getElementsBy* lists compared by its bytes when they were
    /// made: an element's name with the one a list wants (dom.descendant_
    /// elements.Judged). Not an element's name attribute, nor its class, whose
    /// numbers are compared.
    list_names: usize = 0,
    /// The places those lists looked at for the elements' names: one an
    /// element, when every name is found at its own.
    list_name_looks: usize = 0,
    /// The names a selector list was asked about, once each for a walk when
    /// no two of the page's share a place (selector_matching.ListFilter).
    list_filter_names: usize = 0,
    /// The querySelector calls that walked a few elements before they looked
    /// for a list (selector.cache.QueryPlan.ends_early).
    walked_first: usize = 0,
};

/// Debug builds: a list of `document`'s was made with `judged`, a descendant_elements.Judged (`QueryStats.list_names`).
pub fn noteListNames(document: *runtime.Instance, judged: anytype) void {
    if (builtin.mode != .debug) return;
    const caches = queryCaches(document) orelse return;
    caches.stats.list_names += judged.asked;
    caches.stats.list_name_looks += judged.looks;
}

/// Debug builds: `document`'s query counts so far (zeros otherwise).
pub fn queryStats(document: *runtime.Instance) QueryStats {
    if (builtin.mode != .debug) return .{};
    const maps = documentMaps(document) orelse return .{};
    const caches = maps.query_caches orelse return .{};
    return caches.stats;
}

// =============================================================================
// What tests read
// =============================================================================

/// How `scope_root`'s maps stand, for tests: null when it is no tree scope's
/// root.
pub const Inspection = struct {
    degraded: bool,
    keys: usize,
    count: u32,
    first_known: bool,
};

pub fn inspect(scope_root: *runtime.Instance, kind: Kind, key: []const u8) ?Inspection {
    const root = instance_bridge.getNodeBase(scope_root) orelse return null;
    const maps = mapsOfRoot(root) orelse return null;
    const wanted = if (maps.degraded) null else valueOf(root, key);
    const known: Maps.Known = if (wanted) |one| maps.known(kind, one) else .nobody;
    return .{
        .degraded = maps.degraded,
        .keys = maps.map.count - maps.emptied,
        .count = switch (known) {
            .nobody => 0,
            .one => 1,
            .some => |entry| entry.count,
        },
        .first_known = switch (known) {
            .nobody => false,
            .one => true,
            .some => |entry| entry.first != null,
        },
    };
}

/// How `scope_root`'s key map stands as a hash table, for tests; null when it is no tree scope's root.
pub const TableInspection = struct {
    /// Its places, the used of them - the emptied keys' too - and the free ones.
    slots: tombstones.SlotCounts,
    /// The mean number of places a miss passes before it meets a free one, over every first choice a key can have.
    mean_miss: usize,
    /// The memory that keys with several elements or with a name have beside the map.
    entries: usize,
};

pub fn inspectTable(scope_root: *runtime.Instance) ?TableInspection {
    const root = instance_bridge.getNodeBase(scope_root) orelse return null;
    const maps = mapsOfRoot(root) orelse return null;
    const table = &maps.map;
    var inspection: TableInspection = .{
        .slots = .{ .capacity = table.len, .live = table.count, .free = table.len - table.count },
        .mean_miss = 0,
        .entries = 0,
    };
    for (table.items(), 0..) |place, home| {
        if (place.entries() != null) inspection.entries += 1;
        var at: u32 = @intCast(home);
        while (!table.places[at].isFree()) : (at = (at + 1) & (table.len - 1)) inspection.mean_miss += 1;
    }
    if (table.len != 0) inspection.mean_miss /= table.len;
    return inspection;
}

/// Make `scope_root`'s maps - still empty - allocate from `allocator`, so a
/// test can fail their allocations alone.
pub fn useAllocatorForTest(scope_root: *runtime.Instance, allocator: std.mem.Allocator) void {
    const root = instance_bridge.getNodeBase(scope_root) orelse return;
    const maps = mapsOfRoot(root) orelse return;
    invariant.assert(maps.map.count == 0 and maps.collections.count() == 0 and maps.query_caches == null, @src());
    maps.map.deinit(maps.allocator);
    maps.collections.deinit(maps.allocator);
    maps.collections = .empty;
    maps.allocator = allocator;
}

/// The elements `scope_root`'s tree scope has with `key` as a `kind`, in
/// tree order, as the maps answer (rebuilding or walking as readers do);
/// owned by `allocator`. For tests comparing the maps with a walk.
pub fn elementsFor(scope_root: *runtime.Instance, kind: Kind, key: []const u8, allocator: std.mem.Allocator) ![]*runtime.Instance {
    var list: std.ArrayList(*runtime.Instance) = .empty;
    errdefer list.deinit(allocator);
    const root = instance_bridge.getNodeBase(scope_root) orelse return list.toOwnedSlice(allocator);
    const wanted = valueOf(root, key) orelse return list.toOwnedSlice(allocator);
    if (readableMaps(scope_root)) |readable| {
        if (orderedFrom(readable.maps, readable.root, kind, wanted)) |links| {
            for (links) |link| try list.append(allocator, link.get().?);
            return list.toOwnedSlice(allocator);
        }
    }
    var at = findFrom(root, null, kind, wanted.id);
    while (at) |node| : (at = findFrom(root, node, kind, wanted.id)) try list.append(allocator, node.instance());
    return list.toOwnedSlice(allocator);
}

test "keysOf follows HTML's named element and named object rules" {
    const i: ValueId = @fromBackingInt(1);
    const n: ValueId = @fromBackingInt(2);
    const Keys = [2]ValueId;
    const img: Facts = .{ .named_type = .img, .id = i, .name = n };
    try std.testing.expectEqual(Keys{ i, n }, keysOf(img, .document_named));
    // An img's ID names it only while it has a non-empty name.
    const nameless_img: Facts = .{ .named_type = .img, .id = i };
    try std.testing.expectEqual(ValueId.empty, keysOf(nameless_img, .document_named)[0]);
    try std.testing.expectEqual(i, keysOf(nameless_img, .window_named)[0]);
    // An iframe is a named element by name, but a Window's named object only
    // by ID (its name is its navigable's target name's business).
    const iframe: Facts = .{ .named_type = .iframe, .id = i, .name = n };
    try std.testing.expectEqual(Keys{ .empty, n }, keysOf(iframe, .document_named));
    try std.testing.expectEqual(Keys{ i, .empty }, keysOf(iframe, .window_named));
    // A div is named by nothing in a document, by its ID in a window.
    const div: Facts = .{ .id = i };
    try std.testing.expectEqual(ValueId.empty, keysOf(div, .document_named)[0]);
    try std.testing.expectEqual(i, keysOf(div, .window_named)[0]);
    // An ID equal to the name registers once.
    const object: Facts = .{ .named_type = .object, .id = i, .name = i };
    try std.testing.expectEqual(Keys{ i, .empty }, keysOf(object, .document_named));
}

test "a run of IDs is spread over the map's places by its texts' hashes" {
    // 1,500 IDs in 2,048 places, chosen by the hash's low bits: a random choice leaves about half of the places untaken.
    var taken: [2048]bool = @splat(false);
    var buffer: [16]u8 = undefined;
    var used: usize = 0;
    for (0..1500) |i| {
        const place: u11 = @truncate(attribute_values.halfOf(attribute_values.hashOf(try std.fmt.bufPrint(&buffer, "row-{d}", .{i}))));
        used += @intFromBool(!taken[place]);
        taken[place] = true;
    }
    try std.testing.expect(used > 1000);
}

test "a kept list's key hashes each of its parts: kind, root, generation, namespace and name" {
    const context: ListKeyContext = .{};
    // Two roots by address only: a key's root is never read through.
    const a: *runtime.Instance = @ptrFromInt(0x10000);
    const b: *runtime.Instance = @ptrFromInt(0x20000);
    const base: ListKey = .{ .kind = .elements_by_name, .root = a, .root_generation = 7, .name = "f1" };
    const same: ListKey = .{ .kind = .elements_by_name, .root = a, .root_generation = 7, .name = "f1" };
    try std.testing.expectEqual(context.hash(base), context.hash(same));
    try std.testing.expect(context.eql(base, same));
    const others = [_]ListKey{
        .{ .kind = .class_names, .root = a, .root_generation = 7, .name = "f1" },
        .{ .kind = .elements_by_name, .root = b, .root_generation = 7, .name = "f1" },
        .{ .kind = .elements_by_name, .root = a, .root_generation = 8, .name = "f1" },
        .{ .kind = .elements_by_name, .root = a, .root_generation = 7, .name = "f2" },
        .{ .kind = .elements_by_name, .root = a, .root_generation = 7, .name = "f1", .has_namespace = true },
        .{ .kind = .namespace_local_name, .root = a, .root_generation = 7, .name = "f1", .has_namespace = true, .namespace = "urn:x" },
    };
    for (others) |other| {
        try std.testing.expect(context.hash(other) != context.hash(base));
        try std.testing.expect(!context.eql(other, base));
    }
    // A split moved between the namespace and the name is another key.
    const ab_c: ListKey = .{ .kind = .namespace_local_name, .root = a, .root_generation = 7, .has_namespace = true, .namespace = "ab", .name = "c" };
    const a_bc: ListKey = .{ .kind = .namespace_local_name, .root = a, .root_generation = 7, .has_namespace = true, .namespace = "a", .name = "bc" };
    try std.testing.expect(context.hash(ab_c) != context.hash(a_bc));
    try std.testing.expect(!context.eql(ab_c, a_bc));
}
