//! A document's query index (lane qperf1, GitHub #553, [rulings qperf1-4,
//! qperf1-10, qperf1-13] design B; tag names: lane sel667, GitHub #565): for
//! a class token, an attribute name or a tag name a query has asked about,
//! the document's elements that have it - and, for a name an exact-value
//! query asks about, those elements by value - so querySelector and
//! querySelectorAll test only the elements that can match instead of
//! walking the document.
//!
//! RIGHT WHILE IT IS WATCHED (GitHub #566, #743; [ruling sel667-49]). Each list
//! is made by a walk of the document's light tree (no shadow tree, no
//! template contents: what a query's walk visits). While the document's
//! counts have their query watch (refcount), every change of its tree is
//! reported here as it is made (`Index.follow`), and an element that comes to
//! have what a list is of, or goes, is NOTED on that list and on no other. A
//! change of an attribute that no list is of is not even reported: the word
//! it moves has a bit for the names of those (refcount.DocumentCounts.Version).
//! The next query that reads the list brings it up to its notes
//! (`Index.settle`): a noted element that went is taken out by its address,
//! never read again, and one that came is put next to the nearest of the list's
//! before or after it in the tree. So a page that changes one row between two
//! queries reads its lists again, where every change used to drop them all.
//! A list with more notes than it is worth is let go, and made again when its
//! queries pay for it again. And a page that stops asking stops paying: past a
//! bound of changes since the last query (`Index.mayLook`) the watch ends and
//! the lists are the next query's to free.
//!
//! BOUNDED BY THE DOCUMENT. When a query asks, the lists, their values and
//! their notes hold at most `most_held` words for each element of the document
//! (`Index.trim`), the list read longest ago let go first; what the query then
//! makes and later changes note may pass that until the next one asks. And all
//! of them go when their Browser's loop has been idle and when the system is
//! short of memory (`releaseAll`), and with them the room for static lists
//! that have ended (node_holds.TreeLists; GitHub #2424) and what the
//! document's searches hold (selector.answer).
//!
//! ONLY WHAT QUERIES ASK FOR, ONCE THEY PAID FOR IT ([rulings qperf1-13,
//! sel667-33], GitHub #743). What a query visited - walking, or reading another list -
//! counts toward the lists it asked for that are not made: a class token's,
//! an attribute name's, a tag name's. A list is made once the visits counted
//! for it are as many as the document has nodes, no fewer
//! than the elements its making visits. And each visit pays for one making
//! (`Index.credit`): a walk for `.a.b` pays for one walk that makes both
//! lists, not for two that make one each. So queries never visit more than
//! twice what they would without the index.
//! A walk of the whole document pays at once: the second such query makes
//! the list. A query that ends at the first element it meets, or walks one
//! row of a table, pays for the few it visited: a script that changes the
//! tree and then asks `querySelector('.card')` twice never pays for a list
//! it will not read (until sel667 round 5 the second ask made it whatever
//! the first had cost: 3 M instructions a query on a 54,000-element page,
//! where the query visits a dozen elements). A compound's paid
//! requirements are made together, in one walk; and a querySelectorAll that
//! would walk the whole document itself collects a list it paid for as it
//! goes (`Index.keep`), so there the list costs no walk at all.
//! Each list is exact-size, in tree order, of the elements themselves (no
//! array of every element), and a name's values are one array of (value,
//! position) pairs sorted by value, made on the first exact-value query of
//! that name - no list per value.
//! The whole-document index this replaced (an entry per class token and per
//! attribute of every element, a 16-slot list per distinct value) held about
//! 39 bytes per element on a 53,000-element page and 8.6 MB more on the
//! agent queries' page (the Mac memory pass of a195d76f7); this one holds 8
//! bytes per element a queried requirement names, and 8 more per element of
//! a name an exact value asks about.
//!
//! TAG NAMES LAST, AND ONLY WHERE A WALK WAS PAID ([ruling sel667-31]). A
//! selector whose subject has none of those but a type selector
//! (`li:first-child`, `article:has(...)`) reads the list of its name. Such a
//! list is the longest kind, and a query for a name often ends at the first
//! element it meets (`querySelector('main')`), so a name is asked for by
//! walks that came to their end, never by a query's start, and its list is
//! made once those walks visited as many elements as making it will: one
//! walk of the whole document, or several of the subtrees an ancestor
//! compound named (`.menu a`). So a name's queries never cost more than
//! twice what they would without its list.
//!
//! IN QUIRKS MODE a class matches whatever the case of its letters
//! (Selectors 4 6.6), and a list is of a class in lower case: of the elements
//! whose classes in lower case have it (`Index.folded`; GitHub #1113). IDs do
//! too, and are no list's.
//!
//! WHAT IT DOES NOT COVER. A selector whose subject names none of them
//! (`:where(...)`, `*`) walks as before. The other design, per-element bloom
//! filters kept by the insertion and attribute-change steps (Blink's), cost
//! 1.5-8.5% on the DOM mutation rows when it was tried and stayed 2.5-13x behind Chrome on the attribute rows these lists
//! bring to parity ([ruling qperf1-10]; wpt-results/lanes/qperf1/evidence/
//! measure/three-arms-noB-B-A.txt). Beside lists that follow the page it wins
//! nothing: it leaves half the elements to visit for a common tag, costs a
//! word on every element and work at every change ([ruling sel667-49]).
//!
//! Keys are ids, never bytes: a class token's record id (attribute_values:
//! one record per token, the class matcher's own operand), an attribute
//! name's id (attribute_names: one per name) and a value's id. An id whose
//! record is freed is no element's, so its list is empty, and right for
//! whatever takes the id next, whose elements are noted as they come. A class
//! operand is told apart: a query makes one for a token no element has, and
//! that parked record can be freed with no element's change, so the index is
//! dropped whenever the class table's `operand_frees` moves, as the matcher's
//! cached operands are. A tag name has no such id - its record's address is
//! all there is, and is used again - so its lists stand apart, few enough to
//! find by comparing the names.
//!
//! The engines: Blink and Gecko keep no such index - they skip subtrees with
//! a per-element bloom filter of the subtree's class and attribute names
//! (selector_query.cc ExecuteSearchSingleCompound, CouldMatchFilter;
//! dom_apis.rs query_selector_fast, subtree_may_have_hashes), design A of
//! the ruling. WebKit starts an attribute-equals walk at the document's
//! cached first element with that attribute
//! (SelectorQuery.cpp executeSingleAttributeExactSelectorData,
//! Document::cachedFirstElementWithAttribute), a one-entry form of these
//! lists. Crane's ids make a list cheap to make and exact to read.
const std = @import("std");
const sorting = @import("sorting");
const runtime = @import("runtime");
const NodeBase = @import("node_base.zig").NodeBase;
const element_data = @import("element_data.zig");
const descendant_elements = @import("descendant_elements.zig");
const following = descendant_elements.following;
const attribute_values = @import("attribute_values.zig");
const attribute_names = @import("attribute_names.zig");
const work_counts = @import("work_counts.zig");
const invariant = @import("invariant");
const NameId = attribute_names.NameId;
const ValueId = attribute_values.ValueId;

const debug_checks = @import("builtin").mode == .debug;

/// What an index holds (tests: tree_ordered_map.queryIndexStats): its
/// lists, the elements they name, and the value entries made for
/// exact-value queries.
pub const Stats = struct {
    lists: usize = 0,
    nodes: usize = 0,
    values: usize = 0,
    /// The changes noted on the lists and not yet read (`Index.settle`).
    notes: usize = 0,
    /// Debug builds: the queries a tag name's list answered, and those an
    /// ancestor compound's subtrees did.
    tag_reads: usize = 0,
    root_reads: usize = 0,
};

/// A requirement a list answers: a class token (its record id), or an
/// attribute name in no namespace - one name id, or two whose union is the
/// candidates (an attribute selector's name with upper case in an HTML
/// document: an HTML element compares the lowercase name, any other the
/// name as written). A local name's list is a `TagList`.
///
/// One word: made on several paths and read back in others, a struct of three
/// fields made a query wait for its own stores (lane sel667;
/// tests/dom/sel667_one_word_test.zig).
pub const Key = packed struct(u64) {
    first: u32,
    /// The other name, `first` for one name; `of_class` for a class.
    second: u32,

    /// No name's id (selector.AttributeName.none).
    const of_class = std.math.maxInt(u32);

    pub const Kind = enum { class, name };

    pub fn class(token: ValueId) Key {
        return .{ .first = @backingInt(token), .second = of_class };
    }

    pub fn name(first: NameId, second: NameId) Key {
        invariant.assert(@backingInt(second) != of_class, @src());
        return .{ .first = @backingInt(first), .second = @backingInt(second) };
    }

    pub inline fn kind(self: Key) Kind {
        return if (self.second == of_class) .class else .name;
    }
};

/// A name's value entry: an element's value id and its position in the
/// name's list.
pub const ValueRef = struct {
    value: u32,
    position: u32,

    fn lessThan(_: void, a: ValueRef, b: ValueRef) bool {
        return a.value < b.value or (a.value == b.value and a.position < b.position);
    }
};

/// What moved the document's tree version, as far as the lists care
/// (refcount.bumpTreeVersion).
pub const Change = union(enum) {
    /// No element is in the tree that was not, no class, attribute or name is
    /// another: a text's data, a form's owner, a node of no tree.
    none,
    /// `node` was linked under `parent`, which is connected (`came`), or has
    /// just been unlinked from it.
    child: Child,
    /// An attribute of an element was set, changed or removed: the element is
    /// what it is now.
    attribute: Attribute,
    /// Anything else: a move, whose elements keep all but their order.
    all,

    pub const Child = struct { parent: *NodeBase, node: *NodeBase, came: bool };
    /// `old`: the value it had, held for the change's steps; null when it had
    /// none.
    pub const Attribute = struct { element: *NodeBase, name: NameId, old: ?ValueId };
};

/// A key's hash: its ids are small numbers given in order, which the
/// product spreads (std's AutoContext read 130 instructions a look-up, and a
/// query makes several).
const KeyContext = struct {
    pub fn hash(_: KeyContext, key: Key) u64 {
        const product = @as(u64, @bitCast(key)) *% 0x9e3779b97f4a7c15;
        return product ^ product >> 32;
    }

    pub fn eql(_: KeyContext, a: Key, b: Key) bool {
        return a == b;
    }
};

/// What a list is of.
const Wanted = union(enum) {
    key: Key,
    /// A local name.
    tag: []const u8,

    inline fn isOne(self: Wanted, data: element_data.View, table: ?*attribute_values.Table, folded: bool) error{OutOfMemory}!bool {
        return switch (self) {
            .key => |key| has(key, data, table, folded),
            .tag => |name| sameBytes(data.localName(), name),
        };
    }
};

inline fn sameBytes(a: []const u8, b: []const u8) bool {
    return a.len == b.len and std.mem.eql(u8, a, b);
}

/// An element that came to have what a list is of, or went, since the list
/// was last read: its address, and which. The address of one that went names
/// nothing - it may be freed, and another made there.
const Note = enum(usize) {
    _,

    fn of(node: *const NodeBase, is_in: bool) Note {
        comptime std.debug.assert(@alignOf(NodeBase) > 1);
        return @fromBackingInt(@intFromPtr(node) | @intFromBool(is_in));
    }
    fn address(self: Note) usize {
        return @backingInt(self) & ~@as(usize, 1);
    }
    fn came(self: Note) bool {
        return @backingInt(self) & 1 != 0;
    }
};

/// The elements of the document's tree with one requirement, in tree order,
/// as they were when it was last read, and what has come and gone since.
const List = struct {
    nodes: std.ArrayList(*NodeBase),
    notes: std.ArrayList(Note) = .empty,
    /// The index's `asks` when a query last read it.
    read_at: u32,

    /// The most notes a list has: each is looked for among its elements and
    /// among the other notes.
    const most_notes = 64;

    /// `nodes`: exact-size, the list's from now on.
    fn of(nodes: []*NodeBase, asks: u32) List {
        return .{ .nodes = .fromOwnedSlice(nodes), .read_at = asks };
    }

    fn deinit(self: *List, allocator: std.mem.Allocator) void {
        self.nodes.deinit(allocator);
        self.notes.deinit(allocator);
    }

    /// The words of memory it holds.
    fn held(self: *const List) usize {
        return self.nodes.capacity + self.notes.capacity;
    }

    fn find(self: *const List, address: usize) ?usize {
        const addresses: []const usize = @ptrCast(self.nodes.items);
        return std.mem.indexOfScalar(usize, addresses, address);
    }
};

const Entry = struct {
    /// Null while queries still pay for the list (`paid`).
    list: ?List = null,
    /// The elements visited, since there was no list, by queries that asked
    /// for it.
    paid: usize = 0,
    /// Every element of the list by its value of the name, sorted by value
    /// then position: made on the first exact-value query of a one-name
    /// list.
    values: ?[]const ValueRef = null,
    /// What the subtrees of the list's elements, or of its run of one value,
    /// were last found to hold (`below`).
    below: ?Below = null,

    fn deinit(self: *Entry, allocator: std.mem.Allocator) void {
        if (self.list) |*list| list.deinit(allocator);
        if (self.values) |values| allocator.free(values);
    }

    /// The words of memory its list and values hold.
    fn held(self: *const Entry) usize {
        const values = if (self.values) |values| values.len else 0;
        return values + if (self.list) |*list| list.held() else 0;
    }
};

/// The elements of one local name, in any namespace.
const TagList = struct {
    /// The name: a run of `Index.tag_names`.
    name_start: u32,
    name_len: u32,
    /// As an `Entry`'s.
    paid: usize = 0,
    list: ?List = null,
};

/// The elements a query tests: a list, or the run of a name's value entries
/// with one value (each names a position in the list).
pub const Candidates = struct {
    nodes: []const *NodeBase = &.{},
    refs: ?[]const ValueRef = null,

    pub fn count(self: Candidates) usize {
        return if (self.refs) |refs| refs.len else self.nodes.len;
    }

    /// All of them, in their order, to `to`, which has room for `count`.
    pub fn copyTo(self: Candidates, to: []*NodeBase) void {
        const refs = self.refs orelse return @memcpy(to, self.nodes);
        for (to, refs) |*slot, ref| slot.* = self.nodes[ref.position];
    }

    /// Those from `from` on, up to but not `to`.
    pub fn part(self: Candidates, from: usize, to: usize) Candidates {
        return if (self.refs) |refs| .{ .nodes = self.nodes, .refs = refs[from..to] } else .{ .nodes = self.nodes[from..to] };
    }

    pub fn nodeAt(self: Candidates, index: usize) *NodeBase {
        return if (self.refs) |refs| self.nodes[refs[index].position] else self.nodes[index];
    }

    pub fn iterator(self: Candidates) Iterator {
        return .{ .nodes = self.nodes, .refs = if (self.refs) |refs| refs.ptr else null, .len = self.count() };
    }

    pub const Iterator = struct {
        nodes: []const *NodeBase,
        refs: ?[*]const ValueRef,
        /// How many there are, and which is next.
        len: usize,
        at: usize = 0,

        pub inline fn next(self: *Iterator) ?*NodeBase {
            const at = self.at;
            if (at == self.len) return null;
            self.at = at + 1;
            return if (self.refs) |refs| self.nodes[refs[at].position] else self.nodes.ptr[at];
        }
    };
};

/// The elements in the subtrees of a requirement's elements, each counted
/// once: all of them, or a count that stopped (`all` false) past what its
/// reader asked about.
pub const Below = struct {
    /// Of the elements with this value of the name; null for the whole list.
    value: ?ValueId,
    elements: usize,
    all: bool,
};

/// The most requirements one walk makes (one compound's; a tag's list may
/// come with them).
pub const max_keys = 8;

/// The most tag names an index lists: past them a query for another name
/// walks, as it does without the index.
pub const max_tags = 64;

pub const Index = struct {
    allocator: std.mem.Allocator,
    scope: *runtime.BrowserScope,
    /// The document's node. The index is one of the document's caches, and
    /// goes with it.
    root: *NodeBase,
    /// The class table's `operand_frees` when the index was made.
    operand_frees: u64,
    /// The document is in quirks mode: a class's key is its name in lower
    /// case. One whose mode changes drops its index
    /// (document_internals.setMode).
    folded: bool,
    /// The nodes of the document when a query last asked: no fewer than the
    /// elements a list's making visits.
    nodes: usize,
    /// The elements of its light tree, counted by the last making and with each
    /// change since (no number before the first), and the words the lists, their
    /// values and their notes hold (`held`): the one bounds the other (`trim`).
    elements: usize = 0,
    words: usize = 0,
    /// The elements queries visited, less `nodes` for each making.
    credit: usize = 0,
    // tombstones: no entry is removed alone; past `most_keys` of them, or a freed class operand, all go (`reset`)
    entries: std.HashMapUnmanaged(Key, Entry, KeyContext, std.hash_map.default_max_load_percentage) = .empty,
    /// The names queries walked for, at most `max_tags`, and their bytes.
    tags: std.ArrayList(TagList) = .empty,
    tag_names: std.ArrayList(u8) = .empty,
    /// One of `tags` has its list.
    tags_made: bool = false,
    /// How many lists there are, of keys and of tags.
    made: usize = 0,
    /// How many times a query asked for the index: what says which list was
    /// read last, and which the query running now borrows.
    asks: u32 = 0,
    /// The changes and the changed elements looked at since a query last
    /// asked for the index (`follow`).
    looks: usize = 0,
    /// Among its Browser's indexes (`Kept`): the place in its document's
    /// caches that holds it, and the indexes beside it.
    slot: *Slot,
    before: ?*Index = null,
    after: ?*Index = null,
    /// Debug builds: `Stats.tag_reads` and `Stats.root_reads`.
    reads: if (debug_checks) struct { tag: usize = 0, root: usize = 0 } else void = if (debug_checks) .{} else {},

    /// The words all the lists hold at most, for each element of the
    /// document: four lists as long as the document, and in practice every
    /// list a page's queries read.
    pub const most_held = 4;

    /// The most keys an index has: queries that never come again leave
    /// theirs, and an index lives as long as its document while every change
    /// is followed.
    const most_keys = 256;

    pub fn deinit(self: *Index) void {
        self.freeLists();
        self.entries.deinit(self.allocator);
        self.tags.deinit(self.allocator);
        self.tag_names.deinit(self.allocator);
    }

    fn freeLists(self: *Index) void {
        var it = self.entries.valueIterator();
        while (it.next()) |entry| entry.deinit(self.allocator);
        for (self.tags.items) |*tag| if (tag.list) |*list| list.deinit(self.allocator);
    }

    /// Empties the index: every list freed, the tables' room
    /// kept (a script that changes the tree between queries makes no
    /// allocation here per query).
    fn reset(self: *Index, operand_frees: u64, nodes: usize) void {
        self.freeLists();
        self.entries.clearRetainingCapacity();
        self.tags.clearRetainingCapacity();
        self.tag_names.clearRetainingCapacity();
        self.tags_made = false;
        self.made = 0;
        self.operand_frees = operand_frees;
        self.nodes = nodes;
        self.words = 0;
        self.credit = 0;
        self.looks = 0;
        if (debug_checks) self.reads = .{};
    }

    // ------------------------------------------------------------------
    // The changes of the tree
    // ------------------------------------------------------------------

    /// Whether looking at one more change that may be a list's, or at one
    /// more element of it, costs the page less than making its lists again
    /// would: a look is a few times an element's part of a making, and more
    /// with many keys. A page that stopped querying pays for one making at
    /// most.
    inline fn mayLook(self: *Index) bool {
        work_counts.add(.query_looks);
        self.looks += 1 + self.entries.capacity() / 32;
        return self.looks <= @max(256, self.nodes / 8);
    }

    /// `change`, in the document's tree: what it brings to a list or takes
    /// from it is noted there, and the others are right as they are. False
    /// when none can be left.
    ///
    /// A list is the document's elements with one id - a class token's, a
    /// name's - or one local name. So it stays right while no element with
    /// that id enters or leaves the document's tree and none in it gains or
    /// loses the id; what other elements do moves none of its elements past
    /// another.
    ///
    /// With no list there is nothing to look at, and the watch ends: what queries have paid so far no change takes away
    /// (`Slot.current`). A page whose queries end at the first element they meet, and which makes its rows anew at each step,
    /// had each of them looked at for nothing (GitHub #2251).
    fn follow(self: *Index, change: Change) bool {
        if (self.entries.count() > most_keys) return false;
        if (self.made == 0) {
            if (debug_checks) invariant.assert(self.held() == 0, @src());
            return false;
        }
        if (!self.mayLook()) return false;
        switch (change) {
            .none => return true,
            .all => return false,
            .child => |child| return !self.isInTree(child.parent) or self.noteSubtree(child.node, child.came),
            .attribute => |attribute| return self.noteAttribute(attribute),
        }
    }

    /// Whether `node`, which is connected, is in the document's own tree, and
    /// not in a shadow tree of one of its elements, whose own no list has.
    fn isInTree(self: *const Index, node: *NodeBase) bool {
        if (!self.root.documentBits().shadow_trees_seen) return true;
        var at = node;
        while (at.parent_node) |parent| at = parent;
        return at == self.root;
    }

    /// An entry that has a list, for one walk.
    const Listed = struct { key: Key, entry: *Entry };
    const most_listed = 16;

    /// Notes each element of `top`'s light subtree on the lists of what it
    /// has.
    fn noteSubtree(self: *Index, top: *NodeBase, came: bool) bool {
        if (top.node_type != NodeBase.ELEMENT_NODE) return true;
        const reader = element_data.NodeReader.of(self.scope) orelse return false;
        const table = attribute_values.classTable(self.scope);
        // The lists there are, found once for all the elements, where each went over the whole map for them (GitHub #2251). Nothing here
        // moves an entry.
        var listed: [most_listed]Listed = undefined;
        var count: usize = 0;
        var entries = self.entries.iterator();
        while (entries.next()) |entry| {
            // The subtrees' sizes are no longer what they were.
            entry.value_ptr.below = null;
            if (entry.value_ptr.list == null) continue;
            if (count < most_listed) listed[count] = .{ .key = entry.key_ptr.*, .entry = entry.value_ptr };
            count += 1;
        }
        var node: ?*NodeBase = top;
        while (node) |current| : (node = following(current, top)) {
            if (current.node_type != NodeBase.ELEMENT_NODE) continue;
            if (!self.mayLook()) return false;
            if (came) self.elements +%= 1 else self.elements -%= 1;
            const data = reader.viewOf(current);
            // One with no attribute is on none of them.
            if (data.data.attrs != null) if (count <= most_listed) {
                for (listed[0..count]) |one| {
                    // (`noteOn` may have let go of it.)
                    if (one.entry.list != null and (has(one.key, data, table, self.folded) catch return false)) self.noteOn(one.entry, current, came);
                }
            } else {
                var it = self.entries.iterator();
                while (it.next()) |entry| {
                    if (entry.value_ptr.list != null and (has(entry.key_ptr.*, data, table, self.folded) catch return false)) self.noteOn(entry.value_ptr, current, came);
                }
            };
            if (self.tags_made) for (self.tags.items) |*tag| {
                const list = if (tag.list) |*made| made else continue;
                if (sameBytes(self.nameOf(tag.*), data.localName()) and !self.note(list, current, came)) self.letTagGo(tag);
            };
        }
        return true;
    }

    /// Notes an element that gained or lost an attribute on the lists of its
    /// name, one that gained or lost a class token on that token's, and lets
    /// go of a name's values when one of them is another.
    fn noteAttribute(self: *Index, attribute: Change.Attribute) bool {
        const reader = element_data.NodeReader.of(self.scope) orelse return false;
        const data = reader.viewOf(attribute.element);
        const name = @backingInt(attribute.name);
        // As the list has it: of a style attribute that nobody has read, only whether it is there is asked, and no text
        // is made for that (ValueId.unwritten).
        const new: ?ValueId = if (data.data.storedAt(data.indexOfNameId(attribute.name) orelse data.getAttributeCount())) |entry| entry.value else null;
        const is_class = attribute.name == comptime attribute_names.comptimeLocalId("class");
        const table = attribute_values.classTable(self.scope);
        if (!self.isInTree(attribute.element)) return true;
        var it = self.entries.iterator();
        while (it.next()) |found| {
            const key = found.key_ptr.*;
            const entry = found.value_ptr;
            switch (key.kind()) {
                .name => {
                    if (key.first != name and key.second != name) continue;
                    entry.below = null;
                    if (entry.list == null) continue;
                    // The key's other name, which the element may have too.
                    const other = if (key.first == name) key.second else key.first;
                    const beside = other != name and data.indexOfNameId(@fromBackingInt(other)) != null;
                    const had = beside or attribute.old != null;
                    const now = beside or new != null;
                    if (had != now) self.noteOn(entry, attribute.element, now) else self.dropValues(entry);
                },
                .class => {
                    if (!is_class or entry.list == null) continue;
                    const token: ValueId = @fromBackingInt(key.first);
                    const had = hasToken(table, attribute.old, token, self.folded) catch return false;
                    const now = hasToken(table, new, token, self.folded) catch return false;
                    if (had != now) self.noteOn(entry, attribute.element, now);
                },
            }
        }
        return true;
    }

    fn hasToken(table: ?*attribute_values.Table, value: ?ValueId, token: ValueId, folded: bool) error{OutOfMemory}!bool {
        const id = value orelse return false;
        // A value means its Browser made the table.
        return id != .empty and try table.?.hasClass(id, token, folded);
    }

    fn noteOn(self: *Index, entry: *Entry, element: *NodeBase, came: bool) void {
        self.dropValues(entry);
        entry.below = null;
        if (!self.note(&entry.list.?, element, came)) self.letGo(entry);
    }

    fn dropValues(self: *Index, entry: *Entry) void {
        const values = entry.values orelse return;
        self.words -= values.len;
        self.allocator.free(values);
        entry.values = null;
    }

    /// Notes `element` on `list`. False when bringing the list up to its
    /// notes would cost more than they are worth, or there is no memory for
    /// one more.
    fn note(self: *Index, list: *List, element: *NodeBase, came: bool) bool {
        const notes = &list.notes;
        // What was last noted of an element is what it is.
        if (notes.items.len > 0 and notes.items[notes.items.len - 1].address() == @intFromPtr(element)) {
            notes.items[notes.items.len - 1] = .of(element, came);
            return true;
        }
        if (notes.items.len == List.most_notes or notes.items.len * list.nodes.items.len > 4 * self.nodes + 2048) return false;
        // Most lists have a note or two between their queries: room for four first, where an ArrayList takes 16.
        if (notes.capacity == notes.items.len) {
            const room = notes.capacity;
            notes.ensureTotalCapacityPrecise(self.allocator, @max(4, 2 * room)) catch return false;
            self.words += notes.capacity - room;
        }
        notes.appendAssumeCapacity(.of(element, came));
        return true;
    }

    fn letGo(self: *Index, entry: *Entry) void {
        self.words -= entry.held();
        entry.deinit(self.allocator);
        entry.* = .{};
        self.made -= 1;
    }

    fn letTagGo(self: *Index, tag: *TagList) void {
        self.words -= tag.list.?.held();
        tag.list.?.deinit(self.allocator);
        tag.list = null;
        tag.paid = 0;
        self.made -= 1;
    }

    /// Brings `list`, of `wanted`, up to its notes. False when that costs
    /// too much, or there is no memory: the caller lets it go.
    ///
    /// Every noted element leaves the list. One whose last note says it came
    /// is in the document's tree now - had it left, that would be the last
    /// note - and goes in again, where the tree has it now.
    noinline fn settle(self: *Index, list: *List, wanted: Wanted) bool {
        const notes = list.notes.items;
        var came: usize = 0;
        for (notes, 1..) |noted, next| {
            const last = for (notes[next..]) |later| {
                if (later.address() == noted.address()) break false;
            } else true;
            if (!last) continue;
            if (list.find(noted.address())) |at| _ = list.nodes.orderedRemove(at);
            if (!noted.came()) continue;
            notes[came] = noted;
            came += 1;
        }
        var steps = self.nodes / 8 + 64;
        for (notes[0..came], 1..) |noted, next| {
            const element: *NodeBase = @ptrFromInt(noted.address());
            const at = self.placeOf(list, wanted, element, notes[next..came], &steps) orelse return false;
            // Room for some more: a page that adds one adds another.
            const len = list.nodes.items.len;
            if (list.nodes.capacity == len) {
                list.nodes.ensureTotalCapacityPrecise(self.allocator, len + len / 8 + 4) catch return false;
                self.words += list.nodes.capacity - len;
            }
            list.nodes.insertAssumeCapacity(at, element);
        }
        list.notes.clearRetainingCapacity();
        if (debug_checks and self.nodes <= most_checked) self.checkList(wanted, list.nodes.items);
        return true;
    }

    /// Where `element` goes in `list`: after the nearest element before it in
    /// the tree that is one of the list's and before the nearest after it, which
    /// are neighbours there - whichever is met first, looking both ways: a page
    /// appends its rows at an end. Those still to be put in, `unplaced`, are
    /// passed over: each of them will find this one. Null when both are further
    /// than `steps` nodes.
    fn placeOf(self: *Index, list: *const List, wanted: Wanted, element: *NodeBase, unplaced: []const Note, steps: *usize) ?usize {
        var before = element;
        var after = element;
        while (steps.* >= 2) : (steps.* -= 2) {
            before = preceding(before, self.root) orelse return 0;
            switch (self.placeIn(list, wanted, before, unplaced)) {
                .at => |at| return at + 1,
                .none => {},
                .unknown => return null,
            }
            after = following(after, self.root) orelse return list.nodes.items.len;
            switch (self.placeIn(list, wanted, after, unplaced)) {
                .at => |at| return at,
                .none => {},
                .unknown => return null,
            }
        }
        return null;
    }

    /// The place of `node` in `list`: none when it is no element the list is of,
    /// or one of those still to be put in. Unknown: no memory to tell.
    fn placeIn(self: *Index, list: *const List, wanted: Wanted, node: *NodeBase, unplaced: []const Note) union(enum) { at: usize, none, unknown } {
        if (node.node_type != NodeBase.ELEMENT_NODE) return .none;
        const reader = element_data.NodeReader.of(self.scope) orelse return .unknown;
        if (!(wanted.isOne(reader.viewOf(node), attribute_values.classTable(self.scope), self.folded) catch return .unknown)) return .none;
        for (unplaced) |other| if (other.address() == @intFromPtr(node)) return .none;
        // Not one of them, the list would not be exact.
        return .{ .at = list.find(@intFromPtr(node)) orelse {
            if (debug_checks) invariant.fail(@src(), "an element of the document is not in the list of what it has");
            return .unknown;
        } };
    }

    // ------------------------------------------------------------------
    // The queries
    // ------------------------------------------------------------------

    /// A query asks for the index, right for the tree as it is. It has borrowed
    /// no list yet, and the last one's are its own no more: here the lists come
    /// down to their bound, whatever grew since - they, or a tree that lost
    /// elements shrank.
    inline fn ask(self: *Index, nodes: usize) void {
        self.asks +%= 1;
        self.looks = 0;
        self.nodes = nodes;
        if (self.words > most_held *| self.elements) self.trim();
    }

    /// `list` for the query running now, brought up to date; null when it
    /// cannot be.
    inline fn read(self: *Index, list: *List, wanted: Wanted) ?[]const *NodeBase {
        list.read_at = self.asks;
        if (list.notes.items.len != 0 and !self.settle(list, wanted)) return null;
        return list.nodes.items;
    }

    pub fn stats(self: *const Index) Stats {
        var out: Stats = if (debug_checks) .{ .tag_reads = self.reads.tag, .root_reads = self.reads.root } else .{};
        var it = self.entries.valueIterator();
        while (it.next()) |entry| {
            const list = entry.list orelse continue;
            out.lists += 1;
            out.nodes += list.nodes.items.len;
            out.notes += list.notes.items.len;
            if (entry.values) |values| out.values += values.len;
        }
        for (self.tags.items) |tag| if (tag.list) |list| {
            out.lists += 1;
            out.nodes += list.nodes.items.len;
            out.notes += list.notes.items.len;
        };
        return out;
    }

    /// The words of memory the lists, their values and their notes hold: what
    /// `words` keeps count of (Debug builds compare the two).
    pub fn held(self: *const Index) usize {
        var words: usize = 0;
        var it = self.entries.valueIterator();
        while (it.next()) |entry| words += entry.held();
        for (self.tags.items) |*tag| if (tag.list) |*list| {
            words += list.held();
        };
        return words;
    }

    /// Lets go of the lists read longest ago until the rest hold at most
    /// `most_held` words an element of the document. No query is running that
    /// borrowed one (`ask`).
    noinline fn trim(self: *Index) void {
        while (self.words > most_held *| self.elements) {
            if (debug_checks) invariant.assert(self.words == self.held(), @src());
            var oldest: ?union(enum) { entry: *Entry, tag: *TagList } = null;
            var age: u32 = 0;
            var it = self.entries.valueIterator();
            while (it.next()) |entry| {
                const list = if (entry.list) |*made| made else continue;
                // At least 1: `ask` counted, and no list was read since.
                if (self.asks -% list.read_at <= age) continue;
                age = self.asks -% list.read_at;
                oldest = .{ .entry = entry };
            }
            for (self.tags.items) |*tag| {
                const list = if (tag.list) |*made| made else continue;
                if (self.asks -% list.read_at <= age) continue;
                age = self.asks -% list.read_at;
                oldest = .{ .tag = tag };
            }
            switch (oldest orelse return) {
                .entry => |entry| self.letGo(entry),
                .tag => |tag| self.letTagGo(tag),
            }
        }
    }

    /// How `key` stands: its list, the queries that asked for it paid for it,
    /// or neither. The list by its address: a slice in the answer was two
    /// stores that the query read back in one load, and such a load waits
    /// until both are in the cache.
    pub const Standing = union(enum) { made: *const std.ArrayList(*NodeBase), paid, unpaid };

    pub fn standing(self: *Index, key: Key) Standing {
        const entry = self.entries.getPtr(key) orelse return .unpaid;
        if (entry.list) |*list| {
            if (self.read(list, .{ .key = key }) != null) return .{ .made = &list.nodes };
            self.letGo(entry);
        }
        return if (entry.paid >= self.nodes) .paid else .unpaid;
    }

    /// Whether the visits not spent yet are a making's.
    pub fn affords(self: *const Index) bool {
        return self.credit >= self.nodes;
    }

    /// The whole document, as `pay` counts it.
    pub const whole_document = std.math.maxInt(usize);

    /// Notes what a query that asked for a list visited: once, beside the
    /// `pay` or `payTag` of each list.
    pub fn earn(self: *Index, visited: usize) void {
        self.credit +|= @min(visited, self.nodes);
    }

    /// Counts the `visited` elements of a query that asked for `key`, which
    /// has no list. With no memory for it its queries go on walking.
    pub fn pay(self: *Index, key: Key, visited: usize) void {
        const gop = self.entries.getOrPut(self.allocator, key) catch return;
        if (!gop.found_existing) gop.value_ptr.* = .{};
        gop.value_ptr.paid +|= visited;
    }

    /// The place of `local_name` in `tags`, or null: no query for it came to
    /// its end.
    pub fn tagNamed(self: *const Index, local_name: []const u8) ?usize {
        for (self.tags.items, 0..) |tag, i| if (sameBytes(self.nameOf(tag), local_name)) return i;
        return null;
    }

    fn nameOf(self: *const Index, tag: TagList) []const u8 {
        return self.tag_names.items[tag.name_start..][0..tag.name_len];
    }

    /// `tags[at]`'s list, or null while queries still pay for it.
    pub fn tagNodes(self: *Index, at: usize) ?[]const *NodeBase {
        const tag = &self.tags.items[at];
        const list = if (tag.list) |*made| made else return null;
        if (self.read(list, .{ .tag = self.nameOf(tag.*) })) |nodes| return nodes;
        self.letTagGo(tag);
        return null;
    }

    /// `pay` for a tag name's list.
    pub fn payTag(self: *Index, local_name: []const u8, visited: usize) void {
        const at = self.tagNamed(local_name) orelse new: {
            if (self.tags.items.len == max_tags) return;
            const start: u32 = std.math.cast(u32, self.tag_names.items.len) orelse return;
            const len: u32 = std.math.cast(u32, local_name.len) orelse return;
            self.tags.ensureUnusedCapacity(self.allocator, 1) catch return;
            self.tag_names.appendSlice(self.allocator, local_name) catch return;
            self.tags.appendAssumeCapacity(.{ .name_start = start, .name_len = len });
            break :new self.tags.items.len - 1;
        };
        self.tags.items[at].paid +|= visited;
    }

    /// Whether the queries that asked for `tags[at]` paid for its list.
    pub fn tagPaid(self: *const Index, at: usize) bool {
        return self.tags.items[at].paid >= self.nodes;
    }

    /// What `key`'s elements with `value` (null: all of them) hold below
    /// them, if it was counted since the tree or they last changed.
    pub fn below(self: *const Index, key: Key, value: ?ValueId) ?Below {
        const known = (self.entries.getPtr(key) orelse return null).below orelse return null;
        return if (known.value == value) known else null;
    }

    pub fn setBelow(self: *Index, key: Key, count: Below) void {
        if (self.entries.getPtr(key)) |entry| entry.below = count;
    }

    /// Makes the lists of `keys` (each paid for, none made, at most
    /// `max_keys`) and of `tags[tag]`, in one walk of the document's light
    /// tree, which `credit` pays for (`affords`). On an error none is made and
    /// each stays paid for. Returns the elements visited.
    pub fn make(self: *Index, keys: []const Key, tag: ?usize) error{OutOfMemory}!usize {
        const a = self.allocator;
        var wanted: [max_keys + 1]Wanted = undefined;
        for (keys, wanted[0..keys.len]) |key, *of| of.* = .{ .key = key };
        if (tag) |at| wanted[keys.len] = .{ .tag = self.nameOf(self.tags.items[at]) };
        const count = keys.len + @intFromBool(tag != null);
        var lists: [max_keys + 1]std.ArrayList(*NodeBase) = @splat(.empty);
        defer for (lists[0..count]) |*l| l.deinit(a);
        const visited = try self.gather(wanted[0..count], &lists);
        // Exact-size copies: what the index keeps (a list's growth room,
        // which a shrink in place would keep allocated, is freed).
        var made: [max_keys + 1][]*NodeBase = undefined;
        var copied: usize = 0;
        errdefer for (made[0..copied]) |slice| a.free(slice);
        for (lists[0..count]) |*l| {
            made[copied] = try a.dupe(*NodeBase, l.items);
            copied += 1;
        }
        self.elements = visited;
        for (keys, made[0..keys.len]) |key, slice| self.keepKey(key, slice);
        if (tag) |at| self.keepTag(at, made[keys.len]);
        self.credit -= self.nodes;
        return visited;
    }

    /// `nodes` is the list of `key`, which had none.
    fn keepKey(self: *Index, key: Key, nodes: []*NodeBase) void {
        const entry = self.entries.getPtr(key).?;
        if (debug_checks) invariant.assert(entry.held() == 0, @src());
        entry.* = .{ .list = .of(nodes, self.asks) };
        self.made += 1;
        self.words += nodes.len;
        self.hear(key);
    }

    fn keepTag(self: *Index, at: usize, nodes: []*NodeBase) void {
        const tag = &self.tags.items[at];
        if (debug_checks) invariant.assert(tag.list == null, @src());
        tag.list = .of(nodes, self.asks);
        self.made += 1;
        self.words += nodes.len;
        self.tags_made = true;
    }

    /// There is a list of `key`: the changes of its attribute are reported from here on, which no other's are
    /// (refcount.DocumentCounts.Version.query_names). With no counts the document is on its way out, and changes no more.
    fn hear(self: *const Index, key: Key) void {
        const counts = @import("refcount.zig").countsOfDocumentNode(self.root) orelse return;
        switch (key.kind()) {
            .class => counts.listsName(comptime attribute_names.comptimeLocalId("class")),
            .name => for ([_]u32{ key.first, key.second }) |name| counts.listsName(@fromBackingInt(name)),
        }
    }

    /// A list a query of the whole document walks for itself, because it
    /// paid for it (`selector_matching.Asked.collect`).
    pub const Collected = union(enum) { key: Key, tag: usize };

    /// Keeps `nodes`, which such a walk of `visited` elements found: every
    /// element of `collected` in tree order, in memory of `allocator` that is
    /// the index's from now on.
    pub fn keep(self: *Index, collected: Collected, nodes: []*NodeBase, visited: usize) void {
        self.elements = visited;
        switch (collected) {
            .key => |key| {
                if (debug_checks) self.checkList(.{ .key = key }, nodes);
                self.keepKey(key, nodes);
            },
            .tag => |at| {
                if (debug_checks) self.checkList(.{ .tag = self.nameOf(self.tags.items[at]) }, nodes);
                self.keepTag(at, nodes);
            },
        }
    }

    /// The elements of the document's light tree that each of `wanted` is of,
    /// into `lists` in that order. Returns the elements visited.
    fn gather(self: *const Index, wanted: []const Wanted, lists: *[max_keys + 1]std.ArrayList(*NodeBase)) error{OutOfMemory}!usize {
        const a = self.allocator;
        const table = attribute_values.classTable(self.scope);
        // Read by field, as the queries' own walk reads (element_data
        // .NodeReader): through the checked hook this walk cost half as much
        // again as a query's. Null: no element's data exists.
        const reader = element_data.NodeReader.of(self.scope);
        var visited: usize = 0;
        var node = descendant_elements.elementAfter(self.root, self.root);
        while (node) |current| : (node = descendant_elements.elementAfter(current, self.root)) {
            const data = (reader orelse break).viewOf(current);
            visited += 1;
            for (wanted, 0..) |of, i| {
                if (try of.isOne(data, table, self.folded)) try lists[i].append(a, current);
            }
        }
        return visited;
    }

    /// The elements of `key`'s one-name list whose attribute `name` has
    /// value `value`: the run of the list's value entries, made on the first
    /// exact-value ask. `standing` just gave the list to the query. Null with
    /// no memory to make them (the caller reads the name's list).
    pub fn withValue(self: *Index, key: Key, name: NameId, value: ValueId) ?Candidates {
        const entry = self.entries.getPtr(key) orelse return null;
        const list = entry.list orelse return null;
        const nodes = list.nodes.items;
        const values = entry.values orelse made: {
            const refs = valuesOf(self.allocator, nodes, name, self.scope) catch return null;
            entry.values = refs;
            self.words += refs.len;
            break :made refs;
        };
        const wanted = @backingInt(value);
        // Both ends searched for: a query asks each of its values for the
        // number of its elements, and reads the shortest run.
        const start, const end = std.sort.equalRange(ValueRef, values, wanted, struct {
            fn order(v: u32, ref: ValueRef) std.math.Order {
                return std.math.order(v, ref.value);
            }
        }.order);
        return .{ .nodes = nodes, .refs = values[start..end] };
    }

    // ------------------------------------------------------------------
    // Debug builds: every list is what a walk finds
    // ------------------------------------------------------------------

    /// The documents whose lists are compared with a walk each time they are
    /// brought up to date.
    const most_checked = 4096;

    /// `nodes` is what a walk finds of `wanted` now.
    fn checkList(self: *const Index, wanted: Wanted, nodes: []const *NodeBase) void {
        var lists: [max_keys + 1]std.ArrayList(*NodeBase) = @splat(.empty);
        defer lists[0].deinit(self.allocator);
        const elements = self.gather(&.{wanted}, &lists) catch return;
        if (elements != self.elements) invariant.fail(@src(), "the index has miscounted the document's elements");
        if (!std.mem.eql(*NodeBase, lists[0].items, nodes)) invariant.fail(@src(), "a query's list is not what a walk of the document finds");
    }

    /// Brings every list up to date and compares it with a new walk (tests).
    /// How many there were.
    pub fn audit(self: *Index) usize {
        var checked: usize = 0;
        var it = self.entries.iterator();
        while (it.next()) |found| {
            const entry = found.value_ptr;
            const list = if (entry.list) |*made| made else continue;
            const wanted: Wanted = .{ .key = found.key_ptr.* };
            if (list.notes.items.len != 0 and !self.settle(list, wanted)) {
                self.letGo(entry);
                continue;
            }
            self.checkList(wanted, list.nodes.items);
            checked += 1;
        }
        for (self.tags.items) |*tag| {
            const list = if (tag.list) |*made| made else continue;
            const wanted: Wanted = .{ .tag = self.nameOf(tag.*) };
            if (list.notes.items.len != 0 and !self.settle(list, wanted)) {
                self.letTagGo(tag);
                continue;
            }
            self.checkList(wanted, list.nodes.items);
            checked += 1;
        }
        invariant.assert(self.words == self.held(), @src());
        return checked;
    }
};

/// Whether `data`'s element has `key`'s requirement. `folded`: `Index.folded`.
inline fn has(key: Key, data: element_data.View, table: ?*attribute_values.Table, folded: bool) error{OutOfMemory}!bool {
    switch (key.kind()) {
        .class => {
            const id = data.classId();
            if (id == .empty) return false;
            // A class value means its Browser made the table.
            return table.?.hasClass(id, @fromBackingInt(key.first), folded);
        },
        .name => {
            if (data.indexOfNameId(@fromBackingInt(key.first)) != null) return true;
            return key.second != key.first and data.indexOfNameId(@fromBackingInt(key.second)) != null;
        },
    }
}

/// `nodes`' value entries for `name`, sorted by value then position; exact
/// size.
fn valuesOf(allocator: std.mem.Allocator, nodes: []const *NodeBase, name: NameId, scope: *runtime.BrowserScope) error{OutOfMemory}![]ValueRef {
    var refs: std.ArrayList(ValueRef) = try .initCapacity(allocator, nodes.len);
    errdefer refs.deinit(allocator);
    const reader = element_data.NodeReader.of(scope) orelse return refs.toOwnedSlice(allocator);
    for (nodes, 0..) |node, position| {
        const data = reader.viewOf(node);
        const index = data.indexOfNameId(name) orelse continue;
        const value = data.valueIdAt(index) orelse continue;
        refs.appendAssumeCapacity(.{ .value = @backingInt(value), .position = @intCast(position) });
    }
    sorting.unstable(ValueRef, refs.items, {}, ValueRef.lessThan);
    return refs.toOwnedSlice(allocator);
}

/// A Browser's indexes (its scope's `.query_indexes` table): how an idle
/// loop, and a system short of memory, find them (`releaseAll`). Each index
/// leaves with its document, before the scope ends.
pub const Kept = struct {
    first: ?*Index = null,

    pub fn init(_: std.mem.Allocator) Kept {
        return .{};
    }

    pub fn deinit(self: *Kept) void {
        if (debug_checks) invariant.assert(self.first == null, @src());
    }

    fn add(self: *Kept, index: *Index) void {
        index.after = self.first;
        if (self.first) |first| first.before = index;
        self.first = index;
    }

    fn remove(self: *Kept, index: *Index) void {
        if (index.before) |before| before.after = index.after else self.first = index.after;
        if (index.after) |after| after.before = index.before;
    }
};

/// Frees every index of `scope`'s Browser: its window loop has been idle (a
/// page that stopped asking keeps nothing), or the system is short of memory.
/// The next query of each document starts over. On the window agent's thread,
/// between tasks.
pub fn releaseAll(scope: *runtime.BrowserScope) void {
    const kept = scope.existingTable(.query_indexes, Kept) orelse return;
    while (kept.first) |index| index.slot.release();
}

/// A collection is over, and what one before it found dead is freed: the documents that made many static lists let go of the room for those
/// that have ended (node_holds.TreeLists), and of what nobody has asked again (selector.answer). On the window agent's thread, between tasks.
pub fn collectionOver(scope: *runtime.BrowserScope) void {
    const kept = scope.existingTable(.query_indexes, Kept) orelse return;
    var next = kept.first;
    while (next) |index| : (next = index.after) @import("tree_ordered_map.zig").collectionOver(index);
}

/// The index's place in a document's query caches (tree_ordered_map
/// QueryCaches), where it stays for the document's life.
pub const Slot = struct {
    index: ?*Index = null,

    pub fn deinit(self: *Slot) void {
        self.release();
    }

    /// Frees the index: its document's end, or `releaseAll`.
    pub fn release(self: *Slot) void {
        const index = self.index orelse return;
        @import("tree_ordered_map.zig").rest(self);
        const allocator = index.allocator;
        if (index.scope.existingTable(.query_indexes, Kept)) |kept| kept.remove(index);
        index.deinit();
        allocator.destroy(index);
        self.index = null;
    }

    /// The index, right for the tree as it is, or null when there is none yet
    /// (`make`). `watched`: every change since it was last asked for was reported to it
    /// (`follow`; refcount's query watch). If not, or a class operand was
    /// freed since its lists were made, they are freed here, never read. An
    /// index with no list was not watched, and has what queries paid.
    /// `nodes`: the nodes whose node document this is, its size without a
    /// walk. Those of detached and shadow trees count too, and only make a
    /// list wait longer.
    pub inline fn current(self: *Slot, watched: bool, nodes: usize) ?*Index {
        const index = self.index orelse return null;
        const frees = operandFrees(index.scope);
        if ((!watched and index.made != 0) or index.operand_frees != frees) index.reset(frees, nodes);
        index.ask(nodes);
        return index;
    }

    /// An empty index for `document`, whose place this is, or null with no
    /// memory.
    pub noinline fn make(self: *Slot, allocator: std.mem.Allocator, document: *runtime.Instance, nodes: usize) ?*Index {
        const root = @import("instance_bridge.zig").getNodeBase(document) orelse return null;
        const scope = runtime.BrowserScope.ofInstance(document);
        const kept = scope.table(.query_indexes, Kept) catch return null;
        const index = allocator.create(Index) catch return null;
        const folded = @import("document_internals.zig").getMode(document) == .quirks;
        index.* = .{ .allocator = allocator, .scope = scope, .root = root, .operand_frees = operandFrees(scope), .folded = folded, .nodes = nodes, .slot = self };
        kept.add(index);
        self.index = index;
        return index;
    }

    /// `change`, in the document's tree (Index.follow). False: there is no
    /// index, or nothing of it is left - its lists are the next query's to
    /// free.
    pub fn follow(self: *Slot, change: Change) bool {
        const index = self.index orelse return false;
        return index.operand_frees == operandFrees(index.scope) and index.follow(change);
    }

    /// Whether an index, stale or not, has a tag name's walk noted, or a
    /// name's list made: what a query with a tag name alone asks before
    /// anything else.
    pub fn hasTags(self: *const Slot, what: enum { noted, made }) bool {
        const index = self.index orelse return false;
        return switch (what) {
            .noted => index.tags.items.len != 0,
            .made => index.tags_made,
        };
    }

    /// Whether there is an index that has no list, which the document's changes were not reported to: right as it is, once they are again.
    pub fn hasNoList(self: *const Slot) bool {
        const index = self.index orelse return false;
        return index.made == 0;
    }

    /// The index if it is right as it is (`watched`, `nodes`: `current`):
    /// nothing is made and nothing emptied for a query that has nothing to
    /// ask of it.
    pub fn standing(self: *const Slot, watched: bool, nodes: usize) ?*Index {
        const index = self.index orelse return null;
        if (!watched or index.operand_frees != operandFrees(index.scope)) return null;
        index.ask(nodes);
        return index;
    }
};

fn operandFrees(scope: *runtime.BrowserScope) u64 {
    const table = attribute_values.tableOf(scope) orelse return 0;
    return table.operand_frees;
}

/// The node before `node` in tree order among `root`'s descendants.
fn preceding(node: *NodeBase, root: *NodeBase) ?*NodeBase {
    var at = node.previousSibling() orelse {
        const parent = node.parent_node orelse return null;
        return if (parent == root) null else parent;
    };
    while (at.lastChild()) |last| at = last;
    return at;
}
