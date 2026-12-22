//! A document's query index (lane qperf1, GitHub #553, [rulings qperf1-4,
//! qperf1-10, qperf1-13] design B; tag names: lane sel667, GitHub #565): for
//! a class token, an attribute name or a tag name a query has asked about,
//! the document's elements that have it - and, for a name an exact-value
//! query asks about, those elements by value - so querySelector and
//! querySelectorAll test only the elements that can match instead of
//! walking the document.
//!
//! VALID AT ONE TREE VERSION. Each list is made by a walk of the document's
//! light tree (no shadow tree, no template contents: what the query's walk
//! visits) at the document's DOM tree version (refcount.treeVersion), which
//! every insertion, removal, move, adoption and attribute change moves. A
//! query asks for the index at the version it runs at; a stale one is freed,
//! never read. So no mutation hook keeps it: a page that changes its tree
//! pays nothing for it, and a page that never queries makes no list.
//!
//! ONLY WHAT QUERIES ASK FOR, ONCE THEY PAID FOR IT ([rulings qperf1-13,
//! sel667-33], GitHub #743). What a query visited - walking, or reading another list -
//! counts toward the lists it asked for that are not made: a class token's,
//! an attribute name's, a tag name's. A list is made once the visits counted
//! for it at one version are as many as the document has nodes, no fewer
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
//! WHAT IT DOES NOT COVER YET. A selector whose subject names none of them
//! (`:where(...)`, `*`) walks as before. And a script that changes the tree
//! between queries never reads an index, because a mutation drops it instead
//! of updating it (GitHub #566). Design A of the ruling, per-element bloom
//! filters kept by the insertion and attribute-change steps, covered all but
//! the tag names. But it cost
//! 1.5-8.5% on the DOM mutation rows, four of them over the 3% bar, and it
//! stayed 2.5-13x behind Chrome on the attribute rows this index brings to
//! parity ([ruling qperf1-10]; the three-arm round in
//! wpt-results/lanes/qperf1/evidence/measure/three-arms-noB-B-A.txt).
//!
//! Keys are ids, never bytes: a class token's record id (attribute_values:
//! one record per token, the class matcher's own operand), an attribute
//! name's id (attribute_names: one per name) and a value's id. A record an
//! attribute names cannot be freed, and freeing that attribute moves the
//! version. A tag name has no such id - its record can be freed, and its
//! address used again, with no version moved - so its lists stand apart, few
//! enough to find by comparing the names. A class operand a query
//! made for a token no element has yet is
//! a parked record that can be freed while the tree stands still, and its
//! slot reused for another token: the index is dropped whenever the class
//! table's `operand_frees` moves, as the matcher's cached operands are.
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
const attribute_values = @import("attribute_values.zig");
const attribute_names = @import("attribute_names.zig");
const invariant = @import("invariant");

const debug_checks = @import("builtin").mode == .debug;

/// What an index holds (tests: tree_ordered_map.queryIndexStats): its
/// made lists, the elements they name, and the value entries made for
/// exact-value queries.
pub const Stats = struct {
    lists: usize = 0,
    nodes: usize = 0,
    values: usize = 0,
    /// Debug builds: the queries at this version that a tag name's list
    /// answered, and those an ancestor compound's subtrees did.
    tag_reads: usize = 0,
    root_reads: usize = 0,
};

/// A requirement a list answers: a class token (its record id), or an
/// attribute name in no namespace - one name id, or two whose union is the
/// candidates (an attribute selector's name with upper case in an HTML
/// document: an HTML element compares the lowercase name, any other the
/// name as written). A local name's list is a `TagList`.
pub const Key = struct {
    kind: Kind,
    first: u32,
    second: u32,

    pub const Kind = enum(u8) { class, name };

    pub fn class(token: attribute_values.ValueId) Key {
        return .{ .kind = .class, .first = @backingInt(token), .second = @backingInt(token) };
    }

    pub fn name(first: attribute_names.NameId, second: attribute_names.NameId) Key {
        return .{ .kind = .name, .first = @backingInt(first), .second = @backingInt(second) };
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

/// A key's hash: its ids are small numbers given in order, which the
/// product spreads (std's AutoContext read 130 instructions a look-up, and a
/// query makes several).
const KeyContext = struct {
    pub fn hash(_: KeyContext, key: Key) u64 {
        const ids = @as(u64, key.first) << 32 | key.second;
        const product = (ids ^ @as(u64, @backingInt(key.kind)) << 31) *% 0x9e3779b97f4a7c15;
        return product ^ product >> 32;
    }

    pub fn eql(_: KeyContext, a: Key, b: Key) bool {
        return a.first == b.first and a.second == b.second and a.kind == b.kind;
    }
};

const Entry = struct {
    /// False while queries still pay for the list (`paid`).
    made: bool = false,
    /// The elements visited at this version by queries that asked for it.
    paid: usize = 0,
    /// The elements with it, in tree order; exact-size.
    nodes: []const *NodeBase = &.{},
    /// Every element of `nodes` by its value of the name, sorted by value
    /// then position: made on the first exact-value query of a one-name
    /// list.
    values: ?[]const ValueRef = null,
    /// What the subtrees of `nodes`, or of its run of one value, were last
    /// found to hold (`below`).
    below: ?Below = null,

    fn deinit(self: *Entry, allocator: std.mem.Allocator) void {
        allocator.free(self.nodes);
        if (self.values) |values| allocator.free(values);
    }
};

/// The elements of one local name, in any namespace.
pub const TagList = struct {
    /// The name: a run of `Index.tag_names`.
    name_start: u32,
    name_len: u32,
    /// The elements visited at this version by queries that asked for it.
    paid: usize = 0,
    /// In tree order, exact-size; null while the queries paid for none.
    nodes: ?[]const *NodeBase = null,
};

/// The elements a query tests: a list, or the run of a name's value entries
/// with one value (each names a position in the list).
pub const Candidates = struct {
    nodes: []const *NodeBase = &.{},
    refs: ?[]const ValueRef = null,

    pub fn count(self: Candidates) usize {
        return if (self.refs) |refs| refs.len else self.nodes.len;
    }

    pub fn iterator(self: Candidates) Iterator {
        return .{ .candidates = self };
    }

    pub const Iterator = struct {
        candidates: Candidates,
        at: usize = 0,

        pub fn next(self: *Iterator) ?*NodeBase {
            const c = self.candidates;
            if (self.at >= c.count()) return null;
            defer self.at += 1;
            return if (c.refs) |refs| c.nodes[refs[self.at].position] else c.nodes[self.at];
        }
    };
};

/// The elements in the subtrees of a requirement's elements, each counted
/// once: all of them, or a count that stopped (`all` false) past what its
/// reader asked about.
pub const Below = struct {
    /// Of the elements with this value of the name; null for the whole list.
    value: ?attribute_values.ValueId,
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
    /// The tree version every list was made at.
    version: u64,
    /// The class table's `operand_frees` when the index was made.
    operand_frees: u64,
    /// The nodes of the document at this version: no fewer than the elements
    /// a list's making visits.
    nodes: usize,
    /// The elements queries visited at this version, less `nodes` for each
    /// making.
    credit: usize = 0,
    // tombstones: lives one tree version (emptied when the version moves), and no entry is removed within a version
    entries: std.HashMapUnmanaged(Key, Entry, KeyContext, std.hash_map.default_max_load_percentage) = .empty,
    /// The names queries walked for, at most `max_tags`, and their bytes.
    tags: std.ArrayList(TagList) = .empty,
    tag_names: std.ArrayList(u8) = .empty,
    /// One of `tags` has its list.
    tags_made: bool = false,
    /// Debug builds: `Stats.tag_reads` and `Stats.root_reads`.
    reads: if (debug_checks) struct { tag: usize = 0, root: usize = 0 } else void = if (debug_checks) .{} else {},

    pub fn deinit(self: *Index) void {
        self.freeLists();
        self.entries.deinit(self.allocator);
        self.tags.deinit(self.allocator);
        self.tag_names.deinit(self.allocator);
    }

    fn freeLists(self: *Index) void {
        var it = self.entries.valueIterator();
        while (it.next()) |entry| entry.deinit(self.allocator);
        for (self.tags.items) |tag| if (tag.nodes) |nodes| self.allocator.free(nodes);
    }

    /// Empties the index for `version`: every list freed, the tables' room
    /// kept (a script that changes the tree between queries makes no
    /// allocation here per query).
    fn reset(self: *Index, version: u64, operand_frees: u64, nodes: usize) void {
        self.freeLists();
        self.entries.clearRetainingCapacity();
        self.tags.clearRetainingCapacity();
        self.tag_names.clearRetainingCapacity();
        self.tags_made = false;
        self.version = version;
        self.operand_frees = operand_frees;
        self.nodes = nodes;
        self.credit = 0;
        if (debug_checks) self.reads = .{};
    }

    pub fn stats(self: *const Index) Stats {
        var out: Stats = if (debug_checks) .{ .tag_reads = self.reads.tag, .root_reads = self.reads.root } else .{};
        var it = self.entries.valueIterator();
        while (it.next()) |entry| {
            if (!entry.made) continue;
            out.lists += 1;
            out.nodes += entry.nodes.len;
            if (entry.values) |values| out.values += values.len;
        }
        for (self.tags.items) |tag| if (tag.nodes) |nodes| {
            out.lists += 1;
            out.nodes += nodes.len;
        };
        return out;
    }

    /// How `key` stands at this version: its list, the queries that asked for
    /// it paid for it, or neither.
    pub const Standing = union(enum) { made: []const *NodeBase, paid, unpaid };

    pub fn standing(self: *const Index, key: Key) Standing {
        const entry = self.entries.getPtr(key) orelse return .unpaid;
        if (entry.made) return .{ .made = entry.nodes };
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
    /// its end at this version.
    pub fn tagNamed(self: *const Index, local_name: []const u8) ?usize {
        for (self.tags.items, 0..) |tag, i| {
            if (tag.name_len != local_name.len) continue;
            if (std.mem.eql(u8, self.nameOf(tag), local_name)) return i;
        }
        return null;
    }

    fn nameOf(self: *const Index, tag: TagList) []const u8 {
        return self.tag_names.items[tag.name_start..][0..tag.name_len];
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
    /// them, if it was counted at this version.
    pub fn below(self: *const Index, key: Key, value: ?attribute_values.ValueId) ?Below {
        const known = (self.entries.getPtr(key) orelse return null).below orelse return null;
        return if (known.value == value) known else null;
    }

    pub fn setBelow(self: *Index, key: Key, count: Below) void {
        if (self.entries.getPtr(key)) |entry| entry.below = count;
    }

    /// Makes the lists of `keys` (each paid for, none made, at most
    /// `max_keys`) and of `tags[tag]`, in one walk of `root`'s light tree,
    /// which `credit` pays for (`affords`). On an error none is made and each
    /// stays paid for. Returns the elements visited.
    pub fn make(self: *Index, keys: []const Key, tag: ?usize, root: *NodeBase, scope: *runtime.BrowserScope) error{OutOfMemory}!usize {
        const a = self.allocator;
        // The keys' lists, then the tag's.
        const count = keys.len + @intFromBool(tag != null);
        var lists: [max_keys + 1]std.ArrayList(*NodeBase) = @splat(.empty);
        defer for (lists[0..count]) |*l| l.deinit(a);
        const visited = try self.gather(keys, tag, root, scope, &lists);
        // Exact-size copies: what the index keeps (a list's growth room,
        // which a shrink in place would keep allocated, is freed).
        var made: [max_keys + 1][]*NodeBase = undefined;
        var copied: usize = 0;
        errdefer for (made[0..copied]) |slice| a.free(slice);
        for (lists[0..count]) |*l| {
            made[copied] = try a.dupe(*NodeBase, l.items);
            copied += 1;
        }
        for (keys, made[0..keys.len]) |key, slice| self.entries.getPtr(key).?.* = .{ .made = true, .nodes = slice };
        if (tag) |at| {
            self.tags.items[at].nodes = made[keys.len];
            self.tags_made = true;
        }
        self.credit -= self.nodes;
        return visited;
    }

    /// A list a query of the whole document walks for itself, because it
    /// paid for it (`selector_matching.Asked.collect`).
    pub const Collected = union(enum) { key: Key, tag: usize };

    /// Keeps `nodes`, which such a walk found: every element of `wanted` in
    /// tree order, in memory of `allocator` that is the index's from now on.
    pub fn keep(self: *Index, wanted: Collected, nodes: []*NodeBase, root: *NodeBase, scope: *runtime.BrowserScope) void {
        if (debug_checks) self.checkCollected(wanted, nodes, root, scope);
        switch (wanted) {
            .key => |key| self.entries.getPtr(key).?.* = .{ .made = true, .nodes = nodes },
            .tag => |at| {
                self.tags.items[at].nodes = nodes;
                self.tags_made = true;
            },
        }
    }

    /// Debug: `nodes` is the list `make` would make.
    fn checkCollected(self: *const Index, wanted: Collected, nodes: []const *NodeBase, root: *NodeBase, scope: *runtime.BrowserScope) void {
        var lists: [max_keys + 1]std.ArrayList(*NodeBase) = @splat(.empty);
        defer for (&lists) |*l| l.deinit(self.allocator);
        const keys: []const Key = switch (wanted) {
            .key => |*key| key[0..1],
            .tag => &.{},
        };
        const tag: ?usize = switch (wanted) {
            .key => null,
            .tag => |at| at,
        };
        _ = self.gather(keys, tag, root, scope, &lists) catch return;
        if (!std.mem.eql(*NodeBase, lists[0].items, nodes)) invariant.fail(@src(), "a query's walk collected another list than the index makes");
    }

    /// The elements of `root`'s light tree with each of `keys`, and with the
    /// name of `tags[tag]`, into `lists` in that order. Returns the elements
    /// visited.
    fn gather(self: *const Index, keys: []const Key, tag: ?usize, root: *NodeBase, scope: *runtime.BrowserScope, lists: *[max_keys + 1]std.ArrayList(*NodeBase)) error{OutOfMemory}!usize {
        const a = self.allocator;
        const tag_name: []const u8 = if (tag) |at| self.nameOf(self.tags.items[at]) else &.{};
        const table = attribute_values.classTable(scope);
        // Read by field, as the queries' own walk reads (element_data
        // .NodeReader): through the checked hook this walk cost half as much
        // again as a query's. Null: no element's data exists.
        const reader = element_data.NodeReader.of(scope);
        var visited: usize = 0;
        var node: ?*NodeBase = following(root, root);
        while (node) |current| : (node = following(current, root)) {
            if (current.node_type != NodeBase.ELEMENT_NODE) continue;
            const data = (reader orelse break).viewOf(current);
            visited += 1;
            for (keys, 0..) |key, i| {
                if (try has(key, data, table)) try lists[i].append(a, current);
            }
            if (tag != null) {
                const own = data.localName();
                if (own.len == tag_name.len and std.mem.eql(u8, own, tag_name)) try lists[keys.len].append(a, current);
            }
        }
        return visited;
    }

    /// The elements of `key`'s made one-name list whose attribute `name` has
    /// value `value`: the run of the list's value entries, made on the first
    /// exact-value ask. Null with no memory to make them (the caller reads
    /// the name's list).
    pub fn withValue(self: *Index, key: Key, name: attribute_names.NameId, value: attribute_values.ValueId, scope: *runtime.BrowserScope) ?Candidates {
        const entry = self.entries.getPtr(key) orelse return null;
        if (!entry.made) return null;
        const values = entry.values orelse made: {
            const refs = valuesOf(self.allocator, entry.nodes, name, scope) catch return null;
            entry.values = refs;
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
        return .{ .nodes = entry.nodes, .refs = values[start..end] };
    }
};

/// Whether `data`'s element has `key`'s requirement.
inline fn has(key: Key, data: element_data.View, table: ?*attribute_values.Table) error{OutOfMemory}!bool {
    switch (key.kind) {
        .class => {
            const id = data.classId();
            if (id == .empty) return false;
            // A class value means its Browser made the table.
            return table.?.hasToken(id, @fromBackingInt(key.first));
        },
        .name => {
            if (data.indexOfNameId(@fromBackingInt(key.first)) != null) return true;
            return key.second != key.first and data.indexOfNameId(@fromBackingInt(key.second)) != null;
        },
    }
}

/// `nodes`' value entries for `name`, sorted by value then position; exact
/// size.
fn valuesOf(allocator: std.mem.Allocator, nodes: []const *NodeBase, name: attribute_names.NameId, scope: *runtime.BrowserScope) error{OutOfMemory}![]ValueRef {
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

/// The index's place in a document's query caches (tree_ordered_map
/// QueryCaches): the index of the current tree version.
pub const Slot = struct {
    index: ?*Index = null,

    pub fn deinit(self: *Slot) void {
        self.drop();
    }

    fn drop(self: *Slot) void {
        const index = self.index orelse return;
        const allocator = index.allocator;
        index.deinit();
        allocator.destroy(index);
        self.index = null;
    }

    /// The index at `version` - emptied on the first ask at a version - or
    /// null with no memory. A stale index's lists (another version, or a
    /// class operand freed since they were made) are freed here, never read.
    /// `nodes`: the nodes whose node document this is, its size without a
    /// walk. Those of detached and shadow trees count too, and only make a
    /// list wait longer.
    pub fn current(self: *Slot, allocator: std.mem.Allocator, scope: *runtime.BrowserScope, version: u64, nodes: usize) ?*Index {
        const frees = operandFrees(scope);
        if (self.index) |index| {
            if (index.version != version or index.operand_frees != frees) index.reset(version, frees, nodes);
            return index;
        }
        const index = allocator.create(Index) catch return null;
        index.* = .{ .allocator = allocator, .version = version, .operand_frees = frees, .nodes = nodes };
        self.index = index;
        return index;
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

    /// The index if one stands at `version`: nothing is made and nothing
    /// emptied for a query that has nothing to ask of it.
    pub fn standing(self: *const Slot, scope: *runtime.BrowserScope, version: u64) ?*Index {
        const index = self.index orelse return null;
        return if (index.version == version and index.operand_frees == operandFrees(scope)) index else null;
    }
};

fn operandFrees(scope: *runtime.BrowserScope) u64 {
    const table = attribute_values.tableOf(scope) orelse return 0;
    return table.operand_frees;
}

/// The node after `node` in tree order within `root`'s descendants.
fn following(node: *NodeBase, root: *NodeBase) ?*NodeBase {
    if (node.firstChild()) |child| return child;
    var current = node;
    while (current != root) {
        if (current.next_sibling) |sibling| return sibling;
        current = current.parent_node orelse return null;
    }
    return null;
}
