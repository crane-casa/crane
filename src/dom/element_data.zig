//! DOM § 4.9 an element's attribute list, with its ID, its classes and its
//! qualified name: the part of an element the rest of the tree reads.
//!
//! The selector matcher (type, class, ID and attribute selectors, the
//! of-type pseudo-classes), getElementById, a Window's named properties, the
//! HTML elements' content-attribute reflection and the CSSOM read these on
//! every element they visit. None of them may reach into Element's impl
//! (AGENTS.md "The impls boundary"), and one hook per field would be a
//! second copy of Element's API. So the TYPE lives here and Element keeps
//! the state: Element's InternalState embeds one `ElementData` by value -
//! one block, one lifetime - and installs `of` from its installHooks
//! (lesson architecture-move-the-states-type-out-of-the-impl-not-the-state).
//!
//! The attribute list (lane nd2 batch 2, A1; tmp/redesign/
//! node-memory-plan-v2.md I7): ONE out-of-line block, null for an element
//! with no attributes - an 8-byte header, then 8-byte entries, each a u32
//! NAME ID (dom.attribute_names: static for the known names, else a counted
//! reference to its Browser's interned record; A2) and a u32 VALUE ID
//! (dom.attribute_values: a counted reference to its Browser's interned
//! record of that value; the integrator's decision of 2026-11-10 after
//! value bytes in the block were shown to dangle every view on a growth).
//! No pointer in an entry (a comptime check). A one-attribute element pays
//! one 16-byte block where it paid a 32-byte list and a value malloc (and a
//! 72-byte name record for a name outside the static table). Blink's
//! `Attribute` is a QualifiedName and an AtomicString - two pointers to
//! shared records, 16 B (core/dom/attribute.h) - and WebKit's the same
//! (Source/WebCore/dom/Attribute.h); here the two records are ids.
//!
//! Growth (oss review R16): exact on parse and clone - the parser sets a
//! token's attributes at once (`dom.element_attributes.setParsed`) and a
//! clone shares its source's list - and 1 -> 4 -> x2 for script's appends,
//! so a `setAttribute` loop is not quadratic. Servo pre-sizes the same way
//! (f28a39571849), and so do Gecko and Ladybird.
//!
//! Sharing (lane nd2 batch 4, plan-v2 A3): elements with equal attribute
//! sets share one immutable block - a parser's document's `SharingCache`
//! (dom.attribute_block_cache, batch 5) hands out one per distinct set, and
//! a clone shares its source's - and every writer copies first
//! (`ElementData.writable`). See `AttributeList`.
//!
//! Reads are DOM's own read algorithms, plain functions over a `View` of
//! the data: the data and its element's Browser's tables, which decode the
//! ids. ElementData has no route to its Browser (review C2), so the view is
//! made where the element is known: `of(element)` finds the tables through
//! `runtime.BrowserScope.ofInstance(element)`. Every read hands out an
//! `AttributeEntry` BY VALUE whose slices are the name record's and the
//! value record's bytes - never a pointer into the block, which a growth
//! MOVES. A growth moves ids, never bytes, so a view is unaffected by
//! changes to the other attributes and stays valid until its own attribute
//! next changes or goes (when its records may be released). A reader that
//! only reads within its own step borrows; a holder across a point where
//! script can run takes a count on the records for that span
//! (attribute_values.Hold, attribute_names.retain) - Element's "handle
//! attribute changes" does, for the change steps. Writes - "change",
//! "append", "remove" and "replace" an attribute - stay Element's, where
//! "handle attribute changes" queues the mutation record, enqueues the
//! custom element reaction and runs the attribute change steps: callers
//! write through `dom.element_attributes` (`set`, `remove`, `append`,
//! `change`), never through this data, which `of` hands out read-only. The
//! ID and classes are read from the list through two indices its header
//! keeps (`idValue`, `classValue`; lane nd2 N3), which the list's own append
//! and remove re-derive - no step can forget them.
//!
//! The element's qualified name is ONE pointer to a shared record
//! (`name`, dom.element_name; lane nd2 N2), a counted reference to an
//! interned one (batch 1-fix): `rename` and `deinit` keep the count.
//!
//! Spec: https://dom.spec.whatwg.org/#concept-element-attribute
//!
//! lint-impls: hook for Element
const std = @import("std");
const invariant = @import("invariant");
const hot = invariant.hot;
const builtin = @import("builtin");

const infra = @import("infra");
const runtime = @import("runtime");
const Known = @import("hook.zig").Known;
const element_name = @import("element_name.zig");
const attribute_names = @import("attribute_names.zig");
const attribute_values = @import("attribute_values.zig");

const debug_checks = builtin.mode == .debug;

/// The Attr node made for an attribute, once script asked for one, with the
/// slab generation that tells it from a later object at its address.
pub const AttrNodeLink = struct {
    instance: *runtime.Instance,
    generation: u64,

    pub fn to(instance: *runtime.Instance) AttrNodeLink {
        return .{ .instance = instance, .generation = runtime.SlabAllocator.generationOf(instance) };
    }

    /// Is `instance` still the Attr node this link was taken on?
    pub fn isLive(self: AttrNodeLink) bool {
        return runtime.SlabAllocator.generationOf(self.instance) == self.generation;
    }
};

/// The namespace string every element and attribute in one of the six named
/// namespaces (Infra 8) shares, or null for any other (dom.element_name's).
pub const internNamespace = element_name.internNamespace;

/// An element's qualified name record (lane nd2 N2): `ElementData.name`.
pub const ElementName = element_name.ElementName;

/// An attribute's qualified name record (dom.attribute_names).
pub const QualifiedName = attribute_names.QualifiedName;
pub const NameId = attribute_names.NameId;
pub const ValueId = attribute_values.ValueId;

/// One attribute as the list stores it: its name id and its value id, each
/// a reference the list holds (counted, unless static or empty). 8 bytes,
/// no pointer: under the planned cage (node-memory-plan-v2.md D5(b), H5)
/// the entries are page-influenced bytes beside nothing a stale reader
/// could take for an address.
pub const Entry = extern struct {
    name: NameId,
    value: ValueId,

    comptime {
        std.debug.assert(@sizeOf(Entry) == 8);
        if (holdsPointer(Entry)) @compileError("an attribute entry holds no pointer");
    }
};

/// Whether a value of `T` can hold an address: what an attribute entry
/// must never (architecture 3.2: "a block whose bytes the page controls
/// holds no raw pointer").
pub fn holdsPointer(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .int, .float, .bool, .void, .@"enum" => false,
        .pointer => true,
        .optional => |info| holdsPointer(info.child),
        .array => |info| holdsPointer(info.child),
        .@"struct" => |info| {
            inline for (info.field_names) |name| {
                if (holdsPointer(@FieldType(T, name))) return true;
            }
            return false;
        },
        else => true,
    };
}

/// The tables an attribute's ids decode with: its element's Browser's.
/// Static names and the empty value need none.
pub const Tables = struct {
    names: ?*const attribute_names.Table = null,
    values: ?*const attribute_values.Table = null,

    /// `scope`'s tables, as made so far.
    pub fn of(scope: *runtime.BrowserScope) Tables {
        return .{ .names = attribute_names.tableOf(scope), .values = attribute_values.tableOf(scope) };
    }

    /// The record `id` names.
    pub inline fn name(self: Tables, id: NameId) *const QualifiedName {
        return attribute_names.record(self.names, id);
    }

    /// The bytes `id` names.
    pub inline fn value(self: Tables, id: ValueId) []const u8 {
        return attribute_values.bytesIn(self.values, id);
    }

    /// The view a reader gets of `entry`.
    pub fn view(self: Tables, entry: Entry) AttributeEntry {
        const record = self.name(entry.name);
        return .{
            .namespace_uri = record.namespace_uri,
            .prefix = record.prefix,
            .local_name = record.local_name,
            .value = self.value(entry.value),
        };
    }
};

/// One attribute of the list as a reader sees it: its namespace, namespace
/// prefix, local name and value (DOM 4.9.2), BORROWED from its name and
/// value records - valid until that attribute next changes or goes, and
/// unaffected by changes to the others. A value, never a pointer into the
/// list (see the file's comment).
pub const AttributeEntry = struct {
    namespace_uri: ?[]const u8,
    prefix: ?[]const u8,
    local_name: []const u8,
    value: []const u8,

    /// Whether this attribute's namespace is `namespace_uri` and its local
    /// name is `local_name` (null matches only null).
    pub fn isNamed(self: *const AttributeEntry, namespace_uri: ?[]const u8, local_name: []const u8) bool {
        return attribute_names.optionalEql(self.namespace_uri, namespace_uri) and std.mem.eql(u8, local_name, self.local_name);
    }

    /// Spec: https://dom.spec.whatwg.org/#concept-attribute-qualified-name
    pub fn qualifiedNameIs(self: *const AttributeEntry, qualified_name: []const u8) bool {
        return attribute_names.qualifiedNameMatches(self.prefix, self.local_name, qualified_name);
    }
};

/// The static ids of the two names the header indexes.
const id_name = attribute_names.comptimeLocalId("id");
const class_name = attribute_names.comptimeLocalId("class");

/// Whether `id` names the attribute `local_name` (one of the static names)
/// in no namespace: the static id, or - never made by a DOM API, but a list
/// is compared by namespace and local name, not prefix - a dynamic record
/// with no namespace and that local name.
fn namesLocal(tables: Tables, id: NameId, comptime static: NameId) bool {
    if (id == static) return true;
    if (id.isStatic()) return false;
    return tables.name(id).isNamed(null, attribute_names.staticRecord(static).local_name);
}

/// The out-of-line list: this header, then `capacity()` entries, in ONE
/// block taken through the allocator's raw entry point (its header and
/// entries are written at once; std's `alloc` would fill it with 0xaa first
/// in ReleaseSafe: review zig/report.md Z5).
///
/// The header also keeps the element's ID and classes as the POSITIONS of
/// its id and class attributes in no namespace (lane nd2 N3; the integrator's
/// perf3 D1 condition: indices, never pointers - a pointer into a list that
/// moves would dangle). Blink and WebKit keep the ID and classes in their
/// out-of-line ElementData too, so an element with no attributes pays
/// nothing for them - but as a cached atomized ID and pre-split class
/// tokens (Blink core/dom/element_data.h `id_for_style_resolution_`,
/// `class_names_`, a SpaceSplitString; WebKit Source/WebCore/dom/
/// ElementData.h), not positions: here a class match still splits the
/// value (appendix-nd2.md F6, F12). One byte each: 0..252 is the attribute's
/// position, `no_index` none, and `saturated_index` "at a position past
/// 252: scan from there" - an element has no cap on its attributes, and its
/// length stays 32 bits. The list's own changes keep them (`append`,
/// `take`); a change of value or prefix ("change", "replace") moves no
/// attribute. 8 bytes, as before.
///
/// `animated_index`, of the class alone: the class that selectors match is one
/// that an SVG animation gives, and is no attribute's (`View.classId`; GitHub
/// #140). Blink and WebKit give their `class_names_` the animated value
/// (SVGElement::SvgAttributeChanged, SVGElement::svgAttributeChanged), and
/// Gecko asks for it at each read (Element::DoGetClasses). Here a value past
/// the positions says it, so what reads a class pays nothing for it.
///
/// SHARED blocks (lane nd2 batch 4, plan-v2 A3): elements whose attribute
/// sets are equal - names and values, in order - share ONE block, made by
/// the parser through its document's `SharingCache` or by a clone from its source (Blink
/// core/dom/element_data_cache.cc ElementDataCache::
/// CachedShareableElementDataWithAttributes and Element::CloneAttributesFrom;
/// WebKit Source/WebCore/dom/DocumentSharedObjectPool.cpp and
/// Element::cloneAttributesFromElement). A shared block is immutable: its
/// `holders` byte counts the elements and the cache that hold it, and every
/// writer first makes the list its element's own (`ElementData.writable`:
/// copy on write, Blink's Element::CreateUniqueElementData). 0 holders is an
/// element's own, writable list. The count costs no byte: it is the
/// header's spare one, and a block at `max_holders` takes no more - the next
/// sharer gets a new block, which the cache (`SharingCache.share`) or the
/// clone's source (`ElementData.shareFrom`) holds from then on in its place.
///
/// ONE shared block is no Browser's and counts no holder: `styled`, the list
/// of every element whose only attribute is a style that CSSOM set and nobody
/// has read. It is a constant of the program; nothing may write it.
pub const AttributeList = extern struct {
    len: u32,
    /// The capacity: 1 to 128 is that many entries (exact, as parse and
    /// clone reserve), k > 128 is 128 << (k - 128).
    cap_class: u8,
    /// Where the id attribute in no namespace is (see above).
    id_index: u8 = no_index,
    /// Where the class attribute in no namespace is.
    class_index: u8 = no_index,
    /// 0: one element's own list. 1 to `max_holders`: a shared, immutable
    /// block with that many holders (elements, and a document's cache).
    holders: u8 = 0,

    /// No such attribute.
    pub const no_index: u8 = 0xFF;
    /// `class_index`: selectors match the class that an SVG animation gives
    /// (attribute_values.Table.animated_classes). The attribute, if there is
    /// one, is found by a scan. Never in a shared block.
    pub const animated_index: u8 = 0xFE;
    /// The attribute is at position `saturated_index` or later: found by a
    /// scan from there.
    pub const saturated_index: u8 = 0xFD;
    /// The most holders a shared block counts; it never wraps.
    pub const max_holders: u8 = std.math.maxInt(u8);

    const exact_classes = 128;

    /// The list of an element whose one attribute is a style that CSSOM set
    /// and nobody has read yet (`ValueId.unwritten`): a script that styles the
    /// elements it makes takes no block for that, whose bytes would be the same
    /// for each (GitHub #766). The first reader of the value, and every writer,
    /// gives its element a list of its own (`ElementData.unshare`). Blink and
    /// WebKit put no style attribute in the list until somebody asks, and say
    /// so by a flag (ElementData::style_attribute_is_dirty_); here a reader of
    /// names alone finds it where any attribute is.
    pub const styled: *const AttributeList = &styled_block.list;

    const styled_block: extern struct { list: AttributeList, entry: Entry } align(@alignOf(usize)) = .{
        .list = .{ .len = 1, .cap_class = 1, .holders = max_holders },
        .entry = .{ .name = attribute_names.comptimeLocalId("style"), .value = .unwritten },
    };

    comptime {
        std.debug.assert(@sizeOf(AttributeList) == 8);
        std.debug.assert(@sizeOf(AttributeList) % @alignOf(Entry) == 0);
    }

    fn capacityOf(class: u8) usize {
        return if (class <= exact_classes) class else @as(usize, exact_classes) << @intCast(class - exact_classes);
    }

    /// The smallest class holding `wanted` entries: exact up to 128, then
    /// the next power of two.
    fn classFor(wanted: usize) error{OutOfMemory}!u8 {
        if (wanted <= exact_classes) return @intCast(@max(wanted, 1));
        var class: usize = exact_classes + 1;
        while (capacityOf(@intCast(class)) < wanted) : (class += 1) {
            if (class == std.math.maxInt(u8) or capacityOf(@intCast(class)) >= std.math.maxInt(u32)) return error.OutOfMemory;
        }
        return @intCast(class);
    }

    /// The entries the list holds.
    pub fn capacity(self: *const AttributeList) usize {
        return capacityOf(self.cap_class);
    }

    fn bytesFor(cap: usize) usize {
        return @sizeOf(AttributeList) + cap * @sizeOf(Entry);
    }

    fn block(self: *AttributeList) []u8 {
        const base: [*]u8 = @ptrCast(self);
        return base[0..bytesFor(self.capacity())];
    }

    /// The entries, to write: a list with no holders only.
    fn slots(self: *AttributeList) [*]Entry {
        const base: [*]u8 = @ptrCast(self);
        return @ptrCast(@alignCast(base + @sizeOf(AttributeList)));
    }

    fn mutableItems(self: *AttributeList) []Entry {
        return self.slots()[0..self.len];
    }

    /// The entries, to read.
    fn items(self: *const AttributeList) []const Entry {
        const base: [*]const u8 = @ptrCast(self);
        const entries: [*]const Entry = @ptrCast(@alignCast(base + @sizeOf(AttributeList)));
        return entries[0..self.len];
    }

    /// Whether this is a shared block (see the type's comment).
    pub inline fn isShared(self: *const AttributeList) bool {
        return self.holders != 0;
    }

    /// A new SHARED block holding exactly `entries`, whose references it
    /// takes, with `holders` holders; its ID and class indices are computed
    /// here, once (lane nd2 N3).
    fn createShared(scope: *runtime.BrowserScope, entries: []const Entry, holders: u8) error{OutOfMemory}!*AttributeList {
        invariant.assert(entries.len != 0 and holders != 0, @src());
        if (debug_checks) for (entries) |entry| invariant.assert(entry.value != .unwritten, @src());
        if (entries.len > std.math.maxInt(u32)) return error.OutOfMemory;
        const list = try create(scope, try classFor(entries.len));
        @memcpy(list.slots()[0..entries.len], entries);
        list.len = @intCast(entries.len);
        const tables = Tables.of(scope);
        for (entries, 0..) |entry, position| list.appended(tables, position, entry.name);
        list.holders = holders;
        return list;
    }

    /// One holder more of shared block `list`, or false when it has
    /// `max_holders` (the count never wraps).
    fn hold(list: *const AttributeList) bool {
        invariant.assert(list.isShared(), @src());
        if (list.holders == max_holders) return false;
        // The count is the one field of a shared block that changes, as
        // Blink's ElementData keeps mutable bits in an immutable block.
        @constCast(list).holders += 1;
        return true;
    }

    /// The block that follows full block `list`: the same entries, held by
    /// the holder of `list` that asks - who lets go of `list` here - and by
    /// the sharer `list` had no count for.
    noinline fn followed(list: *const AttributeList, scope: *runtime.BrowserScope) error{OutOfMemory}!*const AttributeList {
        invariant.assert(list.holders == max_holders, @src());
        const next = try create(scope, try classFor(list.len));
        const entries = list.items();
        @memcpy(next.slots()[0..entries.len], entries);
        next.len = list.len;
        next.id_index = list.id_index;
        next.class_index = list.class_index;
        next.holders = 2;
        for (entries) |entry| ElementData.retainEntry(scope, entry);
        list.drop(scope);
        return next;
    }

    /// Let go of one holder's `list` - a shared block's holder, or an
    /// element's own list: the last holder releases the entries' references
    /// and frees the block.
    inline fn drop(list: *const AttributeList, scope: *runtime.BrowserScope) void {
        if (list.holders <= 1) return list.dropLast(scope);
        // Every Browser's, and it counts none of its holders.
        if (list == styled) return;
        @constCast(list).holders -= 1;
    }

    noinline fn dropLast(list: *const AttributeList, scope: *runtime.BrowserScope) void {
        for (list.items()) |entry| ElementData.releaseEntry(scope, entry);
        @constCast(list).destroy(scope);
    }

    /// An empty list of class `class`, its header written. A block of
    /// `scope`'s general allocator, counted in its DOM memory
    /// (runtime.BrowserScope.dom_memory, what V8 schedules its collections
    /// by) from here to `destroy`, at runtime.gc.ExternalMemory.blockBytes of
    /// its size - once, however many elements share it (lane vm1: an
    /// element's attributes were no part of the figure).
    fn create(scope: *runtime.BrowserScope, class: u8) error{OutOfMemory}!*AttributeList {
        const size = bytesFor(capacityOf(class));
        const memory = scope.satelliteAllocator().rawAlloc(size, .of(AttributeList), @returnAddress()) orelse return error.OutOfMemory;
        const list: *AttributeList = @ptrCast(@alignCast(memory));
        list.* = .{ .len = 0, .cap_class = class };
        scope.dom_memory.add(runtime.gc.ExternalMemory.blockBytes(size));
        return list;
    }

    fn destroy(self: *AttributeList, scope: *runtime.BrowserScope) void {
        const memory = self.block();
        scope.dom_memory.sub(runtime.gc.ExternalMemory.blockBytes(memory.len));
        if (debug_checks) @memset(memory, 0xAA);
        scope.satelliteAllocator().rawFree(memory, .of(AttributeList), @returnAddress());
    }

    /// The list in a block of class `class`: header and entries copied,
    /// this one freed (MOVED - nothing holds a pointer into it across this;
    /// a view's bytes are its records', which do not move).
    fn moved(self: *AttributeList, scope: *runtime.BrowserScope, class: u8) error{OutOfMemory}!*AttributeList {
        invariant.assert(!self.isShared(), @src());
        const list = try create(scope, class);
        const header = self.*;
        @memcpy(list.slots()[0..self.len], self.items());
        list.* = header;
        list.cap_class = class;
        self.destroy(scope);
        return list;
    }

    /// The list with room for one more script append: itself, or a larger
    /// copy (1 -> 4 -> x2: oss R16).
    fn withRoom(self: *AttributeList, scope: *runtime.BrowserScope) error{OutOfMemory}!*AttributeList {
        // The length is 32 bits; past it there is no room to make.
        if (self.len == std.math.maxInt(u32)) return error.OutOfMemory;
        if (self.len < self.capacity()) return self;
        const current = self.capacity();
        return self.moved(scope, try classFor(if (current < 4) 4 else current * 2));
    }

    /// The index byte for an attribute at `position`.
    fn indexFor(position: usize) u8 {
        return if (position < saturated_index) @intCast(position) else saturated_index;
    }

    /// The position of the attribute `index` says where to find, named by
    /// `static` (or a record of its namespace and local name), or null.
    fn find(self: *const AttributeList, tables: Tables, index: u8, comptime static: NameId) ?usize {
        if (index == no_index) return null;
        if (index < saturated_index) return index;
        const from = if (index == animated_index) 0 else @min(@as(usize, saturated_index), self.len);
        for (self.items()[from..], from..) |entry, position| {
            if (namesLocal(tables, entry.name, static)) return position;
        }
        return null;
    }

    /// The value of the attribute `index` finds, decoded with `view`'s
    /// tables, or "": the values' table alone, the names' too only past a
    /// saturated index.
    fn valueAt(self: *const AttributeList, view: View, values: ?*const attribute_values.Table, index: u8, comptime static: NameId) []const u8 {
        return attribute_values.bytesIn(values, self.valueIdAt(view, index, static));
    }

    /// The value id of the attribute `index` finds, or .empty: no table read
    /// at all, but past the positions (`valueIdPast`).
    fn valueIdAt(self: *const AttributeList, view: View, index: u8, comptime static: NameId) callconv(hot) ValueId {
        if (index == no_index) return .empty;
        if (index < saturated_index) return self.items()[index].value;
        return self.valueIdPast(view, index, static);
    }

    /// ... the value of an attribute that a scan finds, or the class that an
    /// animation gives.
    noinline fn valueIdPast(self: *const AttributeList, view: View, index: u8, comptime static: NameId) ValueId {
        if (index == animated_index) return view.valuesTable().?.animatedClass(@intFromPtr(view.data));
        const position = self.find(view.tables(), index, static) orelse return .empty;
        return self.items()[position].value;
    }

    /// The attribute just appended at `position` is the id or class
    /// attribute: its index follows it. There is at most one of each (an
    /// attribute is appended only when absent).
    fn appended(self: *AttributeList, tables: Tables, position: usize, name: NameId) void {
        if (self.id_index == no_index and namesLocal(tables, name, id_name)) self.id_index = indexFor(position);
        if (self.class_index == no_index and namesLocal(tables, name, class_name)) self.class_index = indexFor(position);
    }

    /// The attribute at `position`, named `name`, was just taken out: the
    /// indices after it move down one, its own goes, and a saturated one is
    /// found again (it may be exact now).
    fn taken(self: *AttributeList, tables: Tables, position: usize, name: NameId) void {
        self.id_index = self.indexAfterTake(tables, self.id_index, position, name, id_name);
        if (self.class_index != animated_index) self.class_index = self.indexAfterTake(tables, self.class_index, position, name, class_name);
    }

    fn indexAfterTake(self: *AttributeList, tables: Tables, index: u8, position: usize, name: NameId, comptime static: NameId) u8 {
        if (index == no_index) return no_index;
        if (namesLocal(tables, name, static)) return no_index;
        if (index == saturated_index) {
            // It was at `saturated_index` or later, so it is at the position
            // before that, or later, now.
            const from = @min(@as(usize, saturated_index - 1), self.len);
            for (self.items()[from..], from..) |entry, at| {
                if (namesLocal(tables, entry.name, static)) return indexFor(at);
            }
            return no_index;
        }
        return if (position < index) index - 1 else index;
    }
};

/// The Attr nodes made for an element's attributes, each by its attribute's
/// name record (an attribute's identity: one per namespace and local name;
/// the record is static or counted by the attribute's entry, so its address
/// is stable while the attribute lives), made when script asks for the first
/// one. Blink keeps an element's Attr nodes apart from its attributes too
/// (its rare data's kAttrNodeList, looked up by QualifiedName); Crane keeps
/// this list in the element's ElementRareData (dom.node_rare_data, lane
/// perf3 D2).
pub const AttrNodeList = struct {
    entries: std.ArrayList(Item) = .empty,

    pub const Item = struct {
        name: *const QualifiedName,
        node: AttrNodeLink,
    };

    fn indexOf(self: *const AttrNodeList, name: *const QualifiedName) ?usize {
        for (self.entries.items, 0..) |item, i| {
            if (item.name == name) return i;
        }
        return null;
    }

    /// The Attr node kept for the attribute named by `name`, if any.
    pub fn get(self: *const AttrNodeList, name: *const QualifiedName) ?AttrNodeLink {
        const index = self.indexOf(name) orelse return null;
        return self.entries.items[index].node;
    }

    /// Keep `node` as the Attr node of the attribute named by `name`, and
    /// return the one kept before, if any.
    pub fn put(self: *AttrNodeList, allocator: std.mem.Allocator, name: *const QualifiedName, node: AttrNodeLink) !?AttrNodeLink {
        if (self.indexOf(name)) |index| {
            const old = self.entries.items[index].node;
            self.entries.items[index].node = node;
            return old;
        }
        try self.entries.append(allocator, .{ .name = name, .node = node });
        return null;
    }

    /// Stop keeping the Attr node of the attribute named by `name` and hand
    /// it back; the list's storage goes with its last node.
    pub fn take(self: *AttrNodeList, allocator: std.mem.Allocator, name: *const QualifiedName) ?AttrNodeLink {
        const index = self.indexOf(name) orelse return null;
        const node = self.entries.swapRemove(index).node;
        // std.ArrayList.deinit leaves the list `undefined`: empty it again.
        if (self.entries.items.len == 0) self.deinit(allocator);
        return node;
    }

    /// The attribute named by `old` is now named by `new` (the same
    /// namespace and local name: "replace" gave it another prefix); an Attr
    /// node kept for it follows.
    pub fn rename(self: *AttrNodeList, old: *const QualifiedName, new: *const QualifiedName) void {
        const index = self.indexOf(old) orelse return;
        self.entries.items[index].name = new;
    }

    /// Free the list's storage, leaving it empty; the nodes are their
    /// owner's to let go first.
    pub fn deinit(self: *AttrNodeList, allocator: std.mem.Allocator) void {
        self.entries.deinit(allocator);
        self.entries = .empty;
    }
};

/// An element's attribute list, ID, classes and qualified name. The Attr
/// nodes made for its attributes are rare data (dom.node_rare_data, lane
/// perf3 D2): no element of the perf pages had one.
pub const ElementData = struct {
    /// The element's namespace, namespace prefix and local name (DOM 4.9),
    /// fixed by "create an element": ONE pointer to a record every element
    /// of the name shares - static for the HTML, SVG and MathML names
    /// html_core's tag table knows, else its Browser's interned one
    /// (dom.element_name; lane nd2 N2: Blink's `Element::tag_name_`). An
    /// interned record is a COUNTED reference this data holds (batch
    /// 1-fix): written only by Element, through `rename`, and let go by
    /// `deinit`.
    name: *const ElementName = &element_name.unnamed,

    /// The attributes in list order, with the positions of the id and class
    /// attributes in its header; null while there are none. CONST: the
    /// block may be shared (AttributeList's comment), so a write goes
    /// through `writable` - the compiler holds every writer to it.
    attrs: ?*const AttributeList = null,

    pub fn init() ElementData {
        return .{};
    }

    /// Name the element `name`, a reference the caller hands over (counted,
    /// for an interned record: dom.element_name.intern), and let the old
    /// name's go - after, so renaming to the same record keeps it.
    pub fn rename(self: *ElementData, scope: *runtime.BrowserScope, name: *const ElementName) void {
        const old = self.name;
        self.name = name;
        element_name.release(scope, old);
    }

    /// Let the name record go and every attribute's references, and free
    /// the list. `scope` is the element's Browser's: its allocator made the
    /// list, its tables count the names and values. An attribute's Attr
    /// node is its owner's to let go first (AttrNodeList.take).
    pub fn deinit(self: *ElementData, scope: *runtime.BrowserScope) void {
        self.rename(scope, &element_name.unnamed);
        if (self.attrs) |list| {
            if (list.class_index == AttributeList.animated_index) attribute_values.stopAnimatingClass(scope, @intFromPtr(self));
            self.attrs = null;
            list.drop(scope);
        }
    }

    /// `deinit` of an element whose storage goes next, so nobody reads this again (dom.plain_teardown).
    pub inline fn release(self: *const ElementData, scope: *runtime.BrowserScope) void {
        element_name.release(scope, self.name);
        if (self.attrs) |list| list.drop(scope);
    }

    /// Take a reference on each of an entry's records: its name's and its
    /// value's.
    pub fn retainEntry(scope: *runtime.BrowserScope, entry: Entry) void {
        attribute_names.retain(scope, entry.name);
        attribute_values.retain(scope, entry.value);
    }

    /// Drop the references an entry held: its name's and its value's.
    pub fn releaseEntry(scope: *runtime.BrowserScope, entry: Entry) void {
        attribute_names.release(scope, entry.name);
        attribute_values.release(scope, entry.value);
    }

    /// A reader's view of this data, decoding with `scope`'s tables (the
    /// element's Browser's).
    pub fn view(self: *const ElementData, scope: *runtime.BrowserScope) View {
        return .{ .data = self, .name = self.name, .scope = scope };
    }

    /// The number of attributes in the list.
    pub fn getAttributeCount(self: *const ElementData) usize {
        return if (self.attrs) |list| list.len else 0;
    }

    /// The stored entries, for this file's loops and a style walk's paths
    /// (style/match_sharing.zig). Read afresh after anything that can
    /// change the list.
    pub fn stored(self: *const ElementData) []const Entry {
        const list = self.attrs orelse return &.{};
        return list.items();
    }

    /// Write the value of the attribute at `index`, an unwritten one
    /// (`ValueId.unwritten`): the style attribute of the element this data is
    /// of, which CSSOM set to its declaration block's serialization ("update
    /// style attribute for") while nothing was there to see the text
    /// (Element's `styleSetHook`). The first reader has it made, and the entry
    /// has its record from here: no reader can tell that it was not there
    /// before. Blink makes it then too (Element::SynchronizeAttribute, while
    /// ElementData::style_attribute_is_dirty_), WebKit as well
    /// (StyledElement::synchronizeStyleAttributeInternal); Gecko keeps the
    /// declarations as the attribute's value and serializes them at each read
    /// (nsAttrValue::ToString of an eCSSDeclaration).
    ///
    /// The entry changes in place, in a list this element alone has, so a slice
    /// of `stored` a caller holds stays good. The list that all elements with
    /// nothing but such an attribute have (`AttributeList.styled`) stays as it
    /// is, and this one has its own from here: a slice of that list says for
    /// good that the value is not written. Without memory for the text, or for
    /// the list, the reader is given "", and the next one asks again.
    noinline fn writeOut(self: *const ElementData, scope: *runtime.BrowserScope, index: usize) Entry {
        @branchHint(.cold);
        if (self.attrs.? == AttributeList.styled) _ = @constCast(self).unshare(scope, AttributeList.styled, 0) catch return .{ .name = self.stored()[index].name, .value = .empty };
        const entry = &@constCast(self.attrs.?).mutableItems()[index];
        invariant.assert(entry.value == .unwritten and !self.attrs.?.isShared(), @src());
        const value = @import("style/inline_style.zig").serializedValue(self.nodeOf().instance(), scope) catch return .{ .name = entry.name, .value = .empty };
        entry.value = value;
        return entry.*;
    }

    /// The NodeBase of the element this data is in: `View.ofNode`'s distance,
    /// back.
    fn nodeOf(self: *const ElementData) *const NodeBase {
        const layout = &implementation.get().?;
        const node: *const NodeBase = @ptrFromInt(@intFromPtr(self) +% layout.node_state_offset +% instance_bridge.nodeBaseOffset() -% layout.data_offset);
        if (debug_checks) checkOfNode(node.instance(), .{ .data = self, .name = self.name, .scope = runtime.BrowserScope.ofInstance(node.instance()) });
        return node;
    }

    // ------------------------------------------------------------------
    // Element's writes. Each takes the index (or name) afresh: no caller
    // holds a pointer into the list across one.
    // ------------------------------------------------------------------

    /// The attribute at `index` as stored (its ids), or null past the end -
    /// Element's, for its writes.
    pub fn storedAt(self: *const ElementData, index: usize) ?Entry {
        const items = self.stored();
        if (index >= items.len) return null;
        return items[index];
    }

    /// Room for `more` attributes appended next, exactly: "create an
    /// element for a token" and "clone a single node" know how many they
    /// append (oss R16: exact on parse and clone). The list may MOVE.
    pub fn reserve(self: *ElementData, scope: *runtime.BrowserScope, more: usize) error{OutOfMemory}!void {
        if (more == 0) return;
        const len = self.getAttributeCount();
        const wanted = std.math.add(usize, len, more) catch return error.OutOfMemory;
        if (self.attrs != null) {
            const list = try self.writable(scope, more);
            if (wanted <= list.capacity()) return;
            self.attrs = try list.moved(scope, try AttributeList.classFor(wanted));
        } else {
            self.attrs = try AttributeList.create(scope, try AttributeList.classFor(wanted));
        }
    }

    /// The list, made this element's own for a write (copy on write: Blink's
    /// Element::CreateUniqueElementData, WebKit's Element::
    /// ensureUniqueElementData): itself when it has no holders; a shared
    /// block's last holder takes the block over; otherwise a copy, with room
    /// for `room` more entries, taking a reference on each entry's records,
    /// and the shared block loses this holder. The list may MOVE.
    fn writable(self: *ElementData, scope: *runtime.BrowserScope, room: usize) error{OutOfMemory}!*AttributeList {
        const list = self.attrs.?;
        const mutable = @constCast(list);
        if (!list.isShared()) return mutable;
        return self.unshare(scope, list, room);
    }

    noinline fn unshare(self: *ElementData, scope: *runtime.BrowserScope, list: *const AttributeList, room: usize) error{OutOfMemory}!*AttributeList {
        const mutable = @constCast(list);
        if (list.holders == 1) {
            mutable.holders = 0;
            return mutable;
        }
        const wanted = std.math.add(usize, list.len, room) catch return error.OutOfMemory;
        const copy = try AttributeList.create(scope, try AttributeList.classFor(wanted));
        const entries = list.items();
        @memcpy(copy.slots()[0..entries.len], entries);
        copy.len = list.len;
        copy.id_index = list.id_index;
        copy.class_index = list.class_index;
        for (entries) |entry| retainEntry(scope, entry);
        if (list != AttributeList.styled) mutable.holders -= 1;
        self.attrs = copy;
        return copy;
    }

    /// The list of an element that has none yet: `entries`, whose references
    /// it takes on success - from `cache`, its parser's document's (shared
    /// with every element whose set is equal), or with no cache a block of
    /// its own. "Create an element for a token" (HTML 13.2.6.1: "Append each
    /// attribute in the given token to element") through Element: Blink's
    /// Element::ParserSetAttributes, WebKit's Element::parserSetAttributes.
    pub fn adoptEntries(self: *ElementData, scope: *runtime.BrowserScope, entries: []const Entry, cache: ?*SharingCache) error{OutOfMemory}!void {
        invariant.assert(self.attrs == null, @src());
        if (entries.len == 0) return;
        if (cache) |c| {
            self.attrs = try c.share(scope, entries);
            return;
        }
        if (entries.len > std.math.maxInt(u32)) return error.OutOfMemory;
        const list = try AttributeList.create(scope, try AttributeList.classFor(entries.len));
        @memcpy(list.slots()[0..entries.len], entries);
        list.len = @intCast(entries.len);
        const tables = Tables.of(scope);
        for (entries, 0..) |entry, position| list.appended(tables, position, entry.name);
        self.attrs = list;
    }

    /// DOM "clone a single node" step 3's attributes, for an element that has
    /// none yet: `source`'s list, SHARED - a shared block takes one holder
    /// more, and an element's own list becomes a shared block in place
    /// (Blink's Element::CloneAttributesFrom makes the source's
    /// UniqueElementData shareable; WebKit's Element::
    /// cloneAttributesFromElement). Across documents too: both elements are
    /// one Browser's, whose tables the ids are. A block at `max_holders` is
    /// followed by a new shared one, to which `source` moves with its copy:
    /// a source copied again and again while its copies are kept (a
    /// template's row) makes one list for each `max_holders - 1` of them.
    /// It gave every further copy a list of its own before (#759).
    pub fn shareFrom(self: *ElementData, scope: *runtime.BrowserScope, source: *ElementData) error{OutOfMemory}!void {
        invariant.assert(self.attrs == null, @src());
        // The source has its own list, and its value a record, before they share.
        if (source.attrs == AttributeList.styled) _ = try source.view(scope).writtenAt(0);
        const list = source.attrs orelse return;
        if (list.class_index == AttributeList.animated_index) return self.copyFrom(scope, list);
        if (!list.isShared()) {
            // A shared block's values are records: each of its elements reads
            // them, and one's declaration block is not another's.
            for (list.items(), 0..) |entry, index| if (entry.value == .unwritten) {
                _ = try source.view(scope).writtenAt(index);
            };
            @constCast(list).holders = 2;
        } else if (!list.hold()) {
            source.attrs = try list.followed(scope);
        }
        self.attrs = source.attrs;
    }

    /// `shareFrom` for a source whose class is animated: the copy has the
    /// source's attributes, and no animation.
    noinline fn copyFrom(self: *ElementData, scope: *runtime.BrowserScope, list: *const AttributeList) error{OutOfMemory}!void {
        try self.adoptEntries(scope, list.items(), null);
        for (list.items()) |entry| retainEntry(scope, entry);
    }

    /// Selectors match the class `value` from now on, which an SVG animation
    /// gives, whatever the class attribute is; null: the attribute's again
    /// (GitHub #140). `value` is the caller's: a reference is taken.
    pub fn animateClass(self: *ElementData, scope: *runtime.BrowserScope, value: ?ValueId) error{OutOfMemory}!void {
        const address = @intFromPtr(self);
        const animated = value orelse {
            const list = @constCast(self.attrs orelse return);
            if (list.class_index != AttributeList.animated_index) return;
            attribute_values.stopAnimatingClass(scope, address);
            if (list.len == 0) {
                list.destroy(scope);
                self.attrs = null;
                return;
            }
            list.class_index = if (list.find(Tables.of(scope), AttributeList.animated_index, class_name)) |position| AttributeList.indexFor(position) else AttributeList.no_index;
            return;
        };
        const made = self.attrs == null;
        const list = if (made) try AttributeList.create(scope, 1) else try self.writable(scope, 0);
        // The animation's own attributes made the table.
        attribute_values.classTable(scope).?.animateClass(address, animated) catch |err| {
            if (made) list.destroy(scope);
            return err;
        };
        list.class_index = AttributeList.animated_index;
        self.attrs = list;
    }

    /// Append an attribute to the list, which takes the entry's references
    /// - on success only. Element's "append an attribute" step 1. The list
    /// may MOVE (script's appends grow it 1 -> 4 -> x2).
    pub fn appendAttribute(self: *ElementData, scope: *runtime.BrowserScope, entry: Entry) error{OutOfMemory}!void {
        const list = if (self.attrs != null) try (try self.writable(scope, 1)).withRoom(scope) else try AttributeList.create(scope, 1);
        self.attrs = list;
        const position = list.len;
        list.slots()[position] = entry;
        list.len += 1;
        list.appended(Tables.of(scope), position, entry.name);
    }

    /// `appendAttribute` of a style attribute that CSSOM set, whose value waits
    /// for its first reader: an element that had no attribute has the list of
    /// all such elements.
    pub fn appendStyle(self: *ElementData, scope: *runtime.BrowserScope) error{OutOfMemory}!void {
        if (self.attrs == null) {
            self.attrs = AttributeList.styled;
            return;
        }
        return self.appendAttribute(scope, AttributeList.styled_block.entry);
    }

    /// Remove the attribute at `index` and hand its entry - its references
    /// - to the caller (`releaseEntry`). The list keeps its order (attribute
    /// order is observable through `attributes` and `getAttributeNames()`),
    /// and goes with its last attribute. A shared block whose last attribute
    /// goes is let go, no copy made.
    pub fn takeAttributeAt(self: *ElementData, scope: *runtime.BrowserScope, index: usize) error{OutOfMemory}!Entry {
        const current = self.attrs.?;
        if (current.isShared() and current.len == 1) {
            const entry = current.items()[0];
            retainEntry(scope, entry);
            self.attrs = null;
            current.drop(scope);
            return entry;
        }
        const list = try self.writable(scope, 0);
        const items = list.mutableItems();
        const entry = items[index];
        std.mem.copyForwards(Entry, items[index .. items.len - 1], items[index + 1 ..]);
        list.len -= 1;
        if (list.len == 0 and list.class_index != AttributeList.animated_index) {
            list.destroy(scope);
            self.attrs = null;
            return entry;
        }
        list.taken(Tables.of(scope), index, entry.name);
        return entry;
    }

    /// Set the value of the attribute at `index` to `value`, a reference
    /// the list takes, and hand back the old one for the caller to release
    /// once nothing reads it.
    pub fn setValueAt(self: *ElementData, scope: *runtime.BrowserScope, index: usize, value: ValueId) error{OutOfMemory}!ValueId {
        const slot = &(try self.writable(scope, 0)).mutableItems()[index];
        const old = slot.value;
        slot.value = value;
        return old;
    }

    /// Set the name of the attribute at `index` (the same namespace and
    /// local name; "replace" gives it another prefix) to `name`, a reference
    /// the list takes, and hand back the old one for the caller to release -
    /// after moving an Attr node kept for it to the new record
    /// (AttrNodeList.rename).
    pub fn setNameAt(self: *ElementData, scope: *runtime.BrowserScope, index: usize, name: NameId) error{OutOfMemory}!NameId {
        const slot = &(try self.writable(scope, 0)).mutableItems()[index];
        const old = slot.name;
        slot.name = name;
        return old;
    }
};

/// The shared blocks a document's parsers met more than once, by the text they were written in: a list's rows repeat
/// their attributes word for word, and so does the same markup set again. A block found here is an element's whole list:
/// no name and no value is looked up, and no set searched for (GitHub #651).
///
/// The key is a start tag's source from its name's end to its last attribute's, and the tag: a parser makes the same names
/// and values of it each time, and `asks` says the same for each element of the tag. It is compared in full. A set met
/// once - many of a page's have an id or an address in them - is not kept (`SharingCache.found`).
///
/// Blink, WebKit and Gecko find a parsed element's shared data by the hash of its attributes' names and values
/// (ElementDataCache, DocumentSharedObjectPool; Gecko's AttrArray shares by mapped style alone), which are atoms by then:
/// each was looked up for it.
///
/// LIFETIME: its SharingCache's, whose blocks it names and counts no holder of: the cache forgets all of them here before it
/// lets go of one.
pub const SourceMemo = struct {
    entries: [entry_count]Kept,

    /// 16 KiB, of a document whose markup repeats itself, and until its cache goes: a list of a hundred rows set again has
    /// two hundred of its own.
    const entry_count = 256;
    /// The longest source kept: an entry is one cache line.
    const max_source = 52;

    pub const Kept = struct {
        /// Null: nothing is kept here, and the rest says nothing.
        list: ?*const AttributeList,
        tag: u16,
        len: u8,
        /// A name of the list has a step that may act on an element just made, or the tag's elements have one: they are
        /// asked each time.
        asks: bool,
        source: [max_source]u8,

        comptime {
            std.debug.assert(@sizeOf(Kept) == 64);
        }
    };

    /// The list `source` makes on a `tag`, one holder of it taken for the caller; null for one not kept.
    inline fn take(self: *SourceMemo, tag: u16, source: []const u8) ?*const Kept {
        if (source.len > max_source) return null;
        const kept = &self.entries[indexOf(tag, source)];
        const list = kept.list orelse return null;
        if (kept.tag != tag or kept.len != source.len or !std.mem.eql(u8, kept.source[0..source.len], source)) return null;
        return if (list.hold()) kept else null;
    }

    /// `list` is what `source` makes on a `tag`: the next one takes it from here.
    fn keep(self: *SourceMemo, tag: u16, source: []const u8, list: *const AttributeList, asks: bool) void {
        const kept = &self.entries[indexOf(tag, source)];
        kept.list = list;
        kept.tag = tag;
        kept.len = @intCast(source.len);
        kept.asks = asks;
        @memcpy(kept.source[0..source.len], source);
    }

    fn forget(self: *SourceMemo) void {
        for (&self.entries) |*kept| kept.list = null;
    }

    /// The hash picks the entry only.
    inline fn indexOf(tag: u16, source: []const u8) usize {
        const odd = 0x9E3779B97F4A7C15;
        var hash: u64 = (@as(u64, tag) << 8 ^ source.len) *% odd;
        var at: usize = 0;
        while (at + 8 <= source.len) : (at += 8) {
            hash = (hash ^ std.mem.readInt(u64, source[at..][0..8], .little)) *% odd;
            hash ^= hash >> 29;
        }
        if (source.len >= 8) {
            hash = (hash ^ std.mem.readInt(u64, source[source.len - 8 ..][0..8], .little)) *% odd;
        } else for (source) |byte| {
            hash = (hash ^ byte) *% odd;
        }
        return @intCast(hash >> comptime (64 - @as(comptime_int, std.math.log2_int(usize, entry_count))));
    }
};

/// Shared attribute blocks by content: one per distinct attribute set -
/// names and values, in order - that its parsers have made (plan-v2 A3). A
/// parser hands an element's entries to `share` and gets the block every
/// element with an equal set got from this table.
///
/// The key is the CONTENT, compared in full: the entries' bytes, which are
/// the name and value ids - one id per distinct name and value in a Browser,
/// so equal sets are equal bytes. The hash only picks the slot.
///
/// LIFETIME: its owner's. A Document owns the one its parsers share
/// through (when: dom.attribute_block_cache, lane nd2 batch 5). Batch 4 gave every parser run a
/// table of its own, freed with the run; measured over the node-memory
/// walker's 17 pages, that lost 3,136 B (load-news) and 4,128 B (grid)
/// against the Document's - their innerHTML calls after the parse - and
/// cost every run the table's init and deinit. The table holds one holder
/// on each block, so a block lives while an element OR the table holds it;
/// `grow` lets go of the blocks only the table holds.
pub const SharingCache = struct {
    /// The Browser whose tables the blocks' ids are, set by the first share.
    scope: ?*runtime.BrowserScope = null,
    /// How many blocks the table holds.
    count: usize = 0,
    /// Whether the last block given was here already: its set was met before.
    found: bool = false,
    /// The blocks met before, by the text they were written in; made with the first of them.
    texts: ?*SourceMemo = null,
    /// A test's count of the blocks taken by their text.
    texts_taken: if (builtin.is_test) usize else void = if (builtin.is_test) 0 else {},
    /// The table past `inline_len * 3 / 4` distinct sets: open addressing,
    /// linear probing, a power of two long. Empty while the table is the
    /// inline one.
    heap_slots: []?*const AttributeList = &.{},
    heap_hashes: []u32 = &.{},
    /// The table every cache starts with, in the cache itself: a document
    /// with a dozen distinct sets or fewer (DOMParser on a snippet, a small
    /// frame) allocates no table. (Batch 4's cache per parser run needed it
    /// for every fragment: a table from the allocator cost
    /// `el.innerHTML = '<b class=x>..</b>'` two allocations and two frees,
    /// 1.8% of its instructions.)
    inline_slots: [inline_len]?*const AttributeList = @splat(null),
    inline_hashes: [inline_len]u32 = @splat(0),

    const inline_len = 16;

    inline fn slots(self: *SharingCache) []?*const AttributeList {
        return if (self.heap_slots.len != 0) self.heap_slots else &self.inline_slots;
    }

    inline fn hashes(self: *SharingCache) []u32 {
        return if (self.heap_slots.len != 0) self.heap_hashes else &self.inline_hashes;
    }

    /// Let go of the cache's holder on every block (a block no element holds
    /// any more is freed) and free the table.
    pub fn deinit(self: *SharingCache) void {
        const scope = self.scope orelse return;
        const sat = scope.satelliteAllocator();
        if (self.texts) |texts| sat.destroy(texts);
        for (self.slots()) |slot| if (slot) |list| list.drop(scope);
        sat.free(self.heap_slots);
        sat.free(self.heap_hashes);
        self.* = .{};
    }

    /// The slot hash of `entries`: their ids mixed as integers (an entry is
    /// a name id and a value id, 8 bytes). The hash only picks the slot -
    /// equality is the content - so it need not be a byte hash's quality:
    /// a multiply and a fold per entry.
    fn hashOf(entries: []const Entry) u32 {
        var hash: u64 = entries.len;
        for (entries) |entry| {
            const bits: u64 = @bitCast(std.mem.asBytes(&entry).*);
            hash = (hash ^ bits) *% 0x9E3779B97F4A7C15;
            hash ^= hash >> 32;
        }
        return @truncate(hash);
    }

    fn sameEntries(list: *const AttributeList, entries: []const Entry) bool {
        return std.mem.eql(u8, std.mem.sliceAsBytes(list.items()), std.mem.sliceAsBytes(entries));
    }

    /// The shared block holding exactly `entries`, with one holder taken for
    /// the caller. The entries' references are handed over on success: a
    /// block found already holds its own, so they are released; a new block
    /// takes them. A block found with `max_holders` is replaced in the cache
    /// by a new one, and the cache lets go of its holder on the old.
    pub fn share(self: *SharingCache, scope: *runtime.BrowserScope, entries: []const Entry) error{OutOfMemory}!*const AttributeList {
        invariant.assert(entries.len != 0, @src());
        invariant.assert(self.scope == null or self.scope == scope, @src());
        self.scope = scope;
        if ((self.count + 1) * 4 > self.slots().len * 3) try self.grow(scope);
        const table = self.slots();
        const table_hashes = self.hashes();
        const hash = hashOf(entries);
        const mask = table.len - 1;
        var at: usize = hash & mask;
        self.found = false;
        while (table[at]) |list| : (at = (at + 1) & mask) {
            if (table_hashes[at] != hash or !sameEntries(list, entries)) continue;
            self.found = true;
            if (list.hold()) {
                for (entries) |entry| ElementData.releaseEntry(scope, entry);
                return list;
            }
            const fresh = try AttributeList.createShared(scope, entries, 2);
            table[at] = fresh;
            self.forgetTexts();
            list.drop(scope);
            return fresh;
        }
        const fresh = try AttributeList.createShared(scope, entries, 2);
        table[at] = fresh;
        table_hashes[at] = hash;
        self.count += 1;
        return fresh;
    }

    /// The block of a start tag whose attributes are `source` on a `tag`, one holder of it taken for the caller; null for one
    /// that was not kept.
    pub inline fn byText(self: *SharingCache, tag: u16, source: []const u8) ?*const SourceMemo.Kept {
        const kept = (self.texts orelse return null).take(tag, source) orelse return null;
        if (builtin.is_test) self.texts_taken += 1;
        return kept;
    }

    /// Whether the block just given is one to keep by the text it was written in (`keepText`): its set was met before.
    pub inline fn keepsText(self: *const SharingCache, source: []const u8) bool {
        return self.found and source.len <= SourceMemo.max_source;
    }

    /// `list`, the block just given, is what `source` makes on a `tag`. Without memory it is not kept.
    pub noinline fn keepText(self: *SharingCache, tag: u16, source: []const u8, list: *const AttributeList, asks: bool) void {
        const memo = self.texts orelse made: {
            const memo = self.scope.?.satelliteAllocator().create(SourceMemo) catch return;
            memo.forget();
            self.texts = memo;
            break :made memo;
        };
        memo.keep(tag, source, list, asks);
    }

    /// Before the cache lets go of a block: none is found by its text any more.
    fn forgetTexts(self: *SharingCache) void {
        if (self.texts) |texts| texts.forget();
    }

    /// Let go of the blocks no element holds any more, and of the places that they leave empty. Without memory for a shorter table it
    /// stays as it is. How many went.
    pub fn letGoOfUnheld(self: *SharingCache) usize {
        const scope = self.scope orelse return 0;
        const had = self.count;
        for (self.slots()) |slot| {
            if ((slot orelse continue).holders == 1) break;
        } else return 0;
        self.grow(scope) catch return 0;
        return had - self.count;
    }

    /// Room for one more block. FIRST the blocks no element holds any more
    /// go (one holder: the cache alone): they serve nothing, and a cache
    /// that outlives its parser run - a Document's (dom.
    /// attribute_block_cache) - would otherwise keep every set a page
    /// parsed and dropped for as long as it lives.
    /// THEN the table the blocks still held need: at most half full, so a
    /// table that lost nothing is four times as long (16 -> 64 -> 256 ->
    /// 1,024: a run with many distinct sets grows it few times) and one that
    /// lost most of its blocks gets shorter, back to the inline one.
    noinline fn grow(self: *SharingCache, scope: *runtime.BrowserScope) error{OutOfMemory}!void {
        const old_slots = self.slots();
        const old_hashes = self.hashes();
        var held: usize = 0;
        for (old_slots) |slot| {
            const list = slot orelse continue;
            if (list.holders > 1) held += 1;
        }
        if (held != self.count) self.forgetTexts();
        var len: usize = inline_len;
        while ((held + 1) * 2 > len) len *= 4;

        const sat = scope.satelliteAllocator();
        if (len == inline_len) {
            // Into the inline table - from itself (a copy first) or from
            // the heap's, which goes.
            var slots_copy: [inline_len]?*const AttributeList = undefined;
            var hashes_copy: [inline_len]u32 = undefined;
            const from_inline = self.heap_slots.len == 0;
            if (from_inline) {
                slots_copy = self.inline_slots;
                hashes_copy = self.inline_hashes;
            }
            const from_slots: []const ?*const AttributeList = if (from_inline) &slots_copy else old_slots;
            const from_hashes: []const u32 = if (from_inline) &hashes_copy else old_hashes;
            self.inline_slots = @splat(null);
            rehash(scope, from_slots, from_hashes, &self.inline_slots, &self.inline_hashes);
            if (!from_inline) {
                sat.free(self.heap_slots);
                sat.free(self.heap_hashes);
                self.heap_slots = &.{};
                self.heap_hashes = &.{};
            }
        } else {
            const new_slots = try sat.alloc(?*const AttributeList, len);
            errdefer sat.free(new_slots);
            const new_hashes = try sat.alloc(u32, len);
            @memset(new_slots, null);
            rehash(scope, old_slots, old_hashes, new_slots, new_hashes);
            sat.free(self.heap_slots);
            sat.free(self.heap_hashes);
            self.heap_slots = new_slots;
            self.heap_hashes = new_hashes;
        }
        self.count = held;
    }

    /// Move the blocks an element still holds from one table into another,
    /// empty one (a power of two long, with room for them), and let go of
    /// the rest.
    fn rehash(scope: *runtime.BrowserScope, from_slots: []const ?*const AttributeList, from_hashes: []const u32, to_slots: []?*const AttributeList, to_hashes: []u32) void {
        const mask = to_slots.len - 1;
        for (from_slots, from_hashes) |slot, hash| {
            const list = slot orelse continue;
            if (list.holders == 1) {
                list.drop(scope);
                continue;
            }
            var at: usize = hash & mask;
            while (to_slots[at] != null) at = (at + 1) & mask;
            to_slots[at] = list;
            to_hashes[at] = hash;
        }
    }
};

/// The references a holder takes on an attribute's name and value for a
/// span in which script can run - "handle attribute changes" through the
/// change steps, an event dispatch: `const held = Hold.take(scope, entry);
/// defer held.end();`. The bytes of both records stay valid until `end`,
/// whatever the script does to the attribute (changes it, removes it, or
/// grows the list). Blink and WebKit get the same from an AtomString the
/// caller keeps (a refcount on its StringImpl).
pub const Hold = struct {
    scope: *runtime.BrowserScope,
    entry: Entry,

    pub fn take(scope: *runtime.BrowserScope, entry: Entry) Hold {
        attribute_names.retain(scope, entry.name);
        attribute_values.retain(scope, entry.value);
        return .{ .scope = scope, .entry = entry };
    }

    pub fn end(self: Hold) void {
        attribute_names.release(self.scope, self.entry.name);
        attribute_values.release(self.scope, self.entry.value);
    }

    /// The held value's bytes: valid until `end`.
    pub fn value(self: Hold) []const u8 {
        return attribute_values.bytesIn(attribute_values.tableOf(self.scope), self.entry.value);
    }
};

/// A reader's view of an element's data: the data, its element's qualified
/// name (`name`, as `ElementData.name`), and its element's Browser, whose
/// tables its attributes' ids decode with. Made by `of(element)` (or
/// `ElementData.view(scope)`), BY VALUE: it holds no pointer into the
/// attribute list, only to the data, and reads the list - and the tables,
/// which the first attribute's interning may make after the view was taken
/// - afresh on every call.
pub const View = struct {
    data: *const ElementData,
    /// The element's qualified name record (`ElementData.name`).
    name: *const ElementName,
    scope: *runtime.BrowserScope,

    /// The tables, as they are now.
    pub inline fn tables(self: View) Tables {
        return Tables.of(self.scope);
    }

    inline fn namesTable(self: View) ?*const attribute_names.Table {
        return attribute_names.tableOf(self.scope);
    }

    inline fn valuesTable(self: View) ?*const attribute_values.Table {
        return attribute_values.tableOf(self.scope);
    }

    /// The element's namespace, borrowed; null for none.
    pub fn namespaceSlice(self: View) ?[]const u8 {
        return self.name.namespace_uri;
    }

    /// The element's local name, borrowed.
    pub fn localName(self: View) []const u8 {
        return self.name.local_name;
    }

    /// DOM 4.4 "equals" of two elements of one Browser themselves: "its namespace, namespace prefix, local name, and its attribute list's
    /// size", and "each attribute in its attribute list has an attribute that equals an attribute in B's". A name and a value each have
    /// one record in a Browser, so most pairs are compared by their numbers. An attribute's prefix is no part of what it is compared by.
    pub fn equals(self: View, other: View) bool {
        if (self.name != other.name and !(std.mem.eql(u8, self.name.local_name, other.name.local_name) and
            attribute_names.optionalEql(self.name.namespace_uri, other.name.namespace_uri) and attribute_names.optionalEql(self.name.prefix, other.name.prefix))) return false;
        // One list has one set of values, but for the list of the elements whose style nobody has read.
        if (self.data.attrs == other.data.attrs and self.data.attrs != AttributeList.styled) return true;
        const count = self.getAttributeCount();
        if (count != other.getAttributeCount()) return false;
        for (0..count) |at| {
            // `entryAt`: a style attribute that CSSOM set has its text made here. Two that nobody has read have one number,
            // whatever their declarations are.
            const entry = self.entryAt(at);
            const beside = other.entryAt(at);
            // The same markup lists them in the same order.
            if (beside.name == entry.name and beside.value == entry.value) continue;
            const names = self.namesTable();
            const name = attribute_names.record(names, entry.name);
            for (0..count) |place| {
                const found = other.entryAt(place);
                if (found.value != entry.value) continue;
                if (found.name == entry.name or attribute_names.record(names, found.name).isNamed(name.namespace_uri, name.local_name)) break;
            } else return false;
        }
        return true;
    }

    /// The element's ID (DOM 4.9 "set / unset element's ID": its id
    /// attribute's value in no namespace; empty is no ID), or "". Read from
    /// the list through the header's index (lane nd2 N3), BORROWED: the
    /// value record's bytes - valid until that attribute next changes.
    /// Blink's Element::GetIdAttribute reads the attribute the same way.
    pub inline fn idValue(self: View) []const u8 {
        const list = self.data.attrs orelse return "";
        return list.valueAt(self, self.valuesTable(), list.id_index, id_name);
    }

    /// `idValue` and `classAttributeValue` in line, for a direct member (engines/v8 direct_members.zig): the call, with this view handed
    /// over in memory, was a third of `el.id`'s own steps (lane bind621, GitHub #621).
    pub inline fn idValueHere(self: View) []const u8 {
        const list = self.data.attrs orelse return "";
        return @call(.always_inline, AttributeList.valueAt, .{ list, self, self.valuesTable(), list.id_index, id_name });
    }

    pub inline fn classAttributeValueHere(self: View) []const u8 {
        const list = self.data.attrs orelse return "";
        if (list.class_index >= AttributeList.saturated_index) return self.classAttributeValue();
        return @call(.always_inline, AttributeList.valueAt, .{ list, self, self.valuesTable(), list.class_index, class_name });
    }

    /// `idValue`, with the values table a reader of many elements of this
    /// Browser found once (the selector matcher): no table load a visit.
    pub fn idValueIn(self: View, values: ?*const attribute_values.Table) []const u8 {
        const list = self.data.attrs orelse return "";
        return list.valueAt(self, values orelse self.valuesTable(), list.id_index, id_name);
    }

    /// The element's classes as text: what the class selector and
    /// getElementsByClassName read. The class attribute's value in no
    /// namespace, or what an SVG animation of it gives, or "". Borrowed, like
    /// `idValue`.
    pub inline fn classValue(self: View) []const u8 {
        const list = self.data.attrs orelse return "";
        return list.valueAt(self, self.valuesTable(), list.class_index, class_name);
    }

    /// `classValue`, with the values table found once (`idValueIn`).
    pub fn classValueIn(self: View, values: ?*const attribute_values.Table) []const u8 {
        const list = self.data.attrs orelse return "";
        return list.valueAt(self, values orelse self.valuesTable(), list.class_index, class_name);
    }

    /// `idValue` as its record's id, or .empty: the tree scope's key of the
    /// element (dom.tree_ordered_map). No table load.
    pub inline fn idValueId(self: View) ValueId {
        const list = self.data.attrs orelse return .empty;
        return list.valueIdAt(self, list.id_index, id_name);
    }

    /// `classValue` as its record's id, or .empty: what a class read takes the
    /// value's token list from (attribute_values.Table.hasToken / classNames;
    /// lane nd2 batch 3). No table load - the id itself says whether the value
    /// is one token.
    pub fn classId(self: View) callconv(hot) ValueId {
        const list = self.data.attrs orelse return .empty;
        return list.valueIdAt(self, list.class_index, class_name);
    }

    /// Whether an SVG animation gives the element its classes: `classId` is
    /// then no attribute's value.
    pub inline fn hasAnimatedClass(self: View) bool {
        const list = self.data.attrs orelse return false;
        return list.class_index == AttributeList.animated_index;
    }

    /// The class ATTRIBUTE's value in no namespace as its record's id, or
    /// .empty: what classList and className read.
    pub inline fn classAttributeId(self: View) ValueId {
        if (!self.hasAnimatedClass()) return self.classId();
        const index = self.indexOfStatic(class_name) orelse return .empty;
        return self.data.stored()[index].value;
    }

    /// `classAttributeId`'s text, or "". Borrowed, like `idValue`.
    pub inline fn classAttributeValue(self: View) []const u8 {
        return attribute_values.bytesIn(self.valuesTable(), self.classAttributeId());
    }

    /// The value of the attribute whose namespace is `namespace_uri` and
    /// local name is `local_name` as its record's id - .empty for the empty
    /// value - or null when there is no such attribute: a DOMTokenList's
    /// read of its attribute.
    pub fn findValueId(self: View, namespace_uri: ?[]const u8, local_name: []const u8) ?ValueId {
        const index = self.indexOfAttribute(namespace_uri, local_name) orelse return null;
        return self.entryAt(index).value;
    }

    /// The entry at `index`, to read its value: a style attribute CSSOM wrote
    /// and nobody has read has its text written now (`ElementData.writeOut`).
    /// Every read of a value is through here; the loops over `stored` read
    /// names, or say how they meet a value that is not written.
    pub inline fn entryAt(self: View, index: usize) Entry {
        const entry = self.data.stored()[index];
        return if (entry.value == .unwritten) self.data.writeOut(self.scope, index) else entry;
    }

    /// `entryAt` for a caller that can fail, before a write that gives the
    /// attribute's old value to "handle attribute changes".
    pub fn writtenAt(self: View, index: usize) error{OutOfMemory}!Entry {
        const entry = self.entryAt(index);
        return if (self.data.stored()[index].value == .unwritten) error.OutOfMemory else entry;
    }

    /// The number of attributes in the list.
    pub fn getAttributeCount(self: View) usize {
        return self.data.getAttributeCount();
    }

    /// The attributes in list order, each a view by value. The iterator
    /// keeps an index and reads the list afresh at each step.
    ///
    /// `next` reads each one's value, and a style attribute CSSOM set has its
    /// text made for that (`entryAt`). A reader that wants the names, or the
    /// value of an attribute it knows by its name, walks with `nextName` and
    /// asks for that `value` alone: the rule match, which wants the names,
    /// had the text made at each resolution of a style that CSSOM changed
    /// (GitHub #766).
    pub const AttributeIterator = struct {
        view: View,
        index: usize = 0,

        pub fn nextName(self: *AttributeIterator) ?*const QualifiedName {
            const entries = self.view.data.stored();
            if (self.index >= entries.len) return null;
            defer self.index += 1;
            return attribute_names.record(self.view.namesTable(), entries[self.index].name);
        }

        /// The value of the attribute that `nextName` answered last.
        pub fn value(self: *const AttributeIterator) []const u8 {
            return self.view.valueAt(self.index - 1).?;
        }

        pub fn next(self: *AttributeIterator) ?AttributeEntry {
            if (self.index >= self.view.getAttributeCount()) return null;
            const item = self.view.entryAt(self.index);
            self.index += 1;
            return self.view.tables().view(item);
        }
    };

    pub fn attributeIterator(self: View) AttributeIterator {
        return .{ .view = self };
    }

    /// The attribute whose namespace is `namespace_uri` and local name is
    /// `local_name`; there is at most one.
    pub fn findAttribute(self: View, namespace_uri: ?[]const u8, local_name: []const u8) ?AttributeEntry {
        const index = self.indexOfAttribute(namespace_uri, local_name) orelse return null;
        const entry = self.entryAt(index);
        return self.tables().view(entry);
    }

    /// The attribute at `index` in list order, or null past the end.
    pub fn attributeAt(self: View, index: usize) ?AttributeEntry {
        if (index >= self.getAttributeCount()) return null;
        const entry = self.entryAt(index);
        return self.tables().view(entry);
    }

    /// The VALUE of the attribute at `index`, or null past the end: one
    /// table read, no name decoded (getAttribute's step 3).
    ///
    /// Every selector that compares a value, and getAttribute(), read it here.
    /// Whether the value is written is not a question of its own: a value with
    /// no record is empty or waits for its text, and `bytesIn` asks for the
    /// record anyway. The text is made in the last step, so that a read which
    /// makes none keeps nothing for the call: as a call in the middle it was
    /// 15 instructions an element of `[data-x="y"]` (query.qs-attr).
    pub fn valueAt(self: View, index: usize) ?[]const u8 {
        const entries = self.data.stored();
        if (index >= entries.len) return null;
        const id = entries[index].value;
        if (!id.hasRecord()) return if (id == .empty) "" else self.unwrittenAt(index);
        return attribute_values.bytesIn(self.valuesTable(), id);
    }

    noinline fn unwrittenAt(self: View, index: usize) ?[]const u8 {
        @branchHint(.cold);
        // Written first: a Browser's table may be made for its first value.
        const written = self.entryAt(index).value;
        return attribute_values.bytesIn(self.valuesTable(), written);
    }

    /// The value of the attribute whose namespace is `namespace_uri` and
    /// local name is `local_name`, or null: `findAttribute`'s value alone.
    pub fn findValue(self: View, namespace_uri: ?[]const u8, local_name: []const u8) ?[]const u8 {
        const index = self.indexOfAttribute(namespace_uri, local_name) orelse return null;
        const entry = self.entryAt(index);
        return attribute_values.bytesIn(self.valuesTable(), entry.value);
    }

    /// A count on the records of the attribute whose namespace is
    /// `namespace_uri` and local name is `local_name` - for a holder whose
    /// span crosses a point where script can run (`Hold`) - or null when
    /// there is none.
    pub fn holdAttribute(self: View, namespace_uri: ?[]const u8, local_name: []const u8) ?Hold {
        const index = self.indexOfAttribute(namespace_uri, local_name) orelse return null;
        return Hold.take(self.scope, self.entryAt(index));
    }

    /// The name record of the attribute at `index`, or null past the end:
    /// static, or counted by the attribute's entry - stable while it lives.
    pub fn nameAt(self: View, index: usize) ?*const QualifiedName {
        const entry = self.data.storedAt(index) orelse return null;
        return self.tables().name(entry.name);
    }

    /// Index of the attribute whose namespace is `namespace_uri` and local
    /// name is `local_name`. There is at most one.
    pub fn indexOfAttribute(self: View, namespace_uri: ?[]const u8, local_name: []const u8) ?usize {
        const entries = self.data.stored();
        if (entries.len == 0) return null;
        const names = self.namesTable();
        for (entries, 0..) |entry, index| {
            if (attribute_names.record(names, entry.name).isNamed(namespace_uri, local_name)) return index;
        }
        return null;
    }

    /// Index of the attribute whose name is `id` (one id per name in a
    /// Browser: attribute_names.find), or null: one u32 compare per entry
    /// and no name decoded, as `indexOfLocal` compares a static id.
    pub fn indexOfNameId(self: View, id: attribute_names.NameId) ?usize {
        for (self.data.stored(), 0..) |entry, index| {
            if (entry.name == id) return index;
        }
        return null;
    }

    /// Index of the attribute whose name is `name`, a static name in no
    /// namespace: the ID's and the classes' by the header (`AttributeList`).
    pub inline fn indexOfStatic(self: View, name: attribute_names.NameId) ?usize {
        const list = self.data.attrs orelse return null;
        if (name == id_name) return list.find(self.tables(), list.id_index, id_name);
        if (name == class_name) return list.find(self.tables(), list.class_index, class_name);
        const index = self.indexOfNameId(name);
        if (debug_checks) invariant.assert(index == self.indexOfAttribute(null, attribute_names.staticRecord(name).local_name), @src());
        return index;
    }

    /// The value id of the attribute at `index` (one id per value in a
    /// Browser: attribute_values), or null past the end. No bytes read.
    pub fn valueIdAt(self: View, index: usize) ?attribute_values.ValueId {
        if (index >= self.getAttributeCount()) return null;
        return self.entryAt(index).value;
    }

    /// `valueIdAt` for a selector, which knows the attribute's name: any but the
    /// style attribute's, the one whose value may wait for its text (`entryAt`).
    pub inline fn recordedValueIdAt(self: View, index: usize) attribute_values.ValueId {
        const id = self.data.stored()[index].value;
        if (debug_checks) invariant.assert(id != .unwritten, @src());
        return id;
    }

    /// Index of the FIRST attribute whose qualified name is `qualified_name`.
    /// Two attributes in different namespaces can share one.
    pub fn indexOfQualifiedName(self: View, qualified_name: []const u8) ?usize {
        const entries = self.data.stored();
        if (entries.len == 0) return null;
        const names = self.namesTable();
        for (entries, 0..) |entry, index| {
            if (attribute_names.record(names, entry.name).qualifiedNameIs(qualified_name)) return index;
        }
        return null;
    }

    /// Index of the attribute in no namespace whose local name is
    /// `local_name`, one of the static names: an HTML element's "has a
    /// `local_name` attribute". Compared by id, as Blink's
    /// Element::FastHasAttribute compares a QualifiedName: no name is
    /// decoded unless an entry's id is dynamic (`namesLocal`).
    pub fn indexOfLocal(self: View, comptime local_name: []const u8) ?usize {
        const static = comptime attribute_names.comptimeLocalId(local_name);
        const entries = self.data.stored();
        for (entries, 0..) |entry, index| {
            if (entry.name == static) return index;
            if (!entry.name.isStatic() and namesLocal(self.tables(), entry.name, static)) return index;
        }
        return null;
    }
};

/// DOM "get an attribute by namespace and local name": the attribute in the
/// element's attribute list whose namespace is `namespace` and local name is
/// `local_name`, or null. Borrowed.
///
/// Spec: https://dom.spec.whatwg.org/#concept-element-attributes-get-by-namespace
pub fn getAttributeByNamespaceAndLocalName(data: View, namespace: ?[]const u8, local_name: []const u8) ?AttributeEntry {
    // Step 1: "If namespace is the empty string, then set it to null."
    const ns: ?[]const u8 = if (namespace) |n| (if (n.len == 0) null else n) else null;
    // Step 2: "Return the attribute in element's attribute list whose
    // namespace is namespace and local name is localName, if any; otherwise
    // null."
    return data.findAttribute(ns, local_name);
}

/// DOM "get an attribute value": the value of the attribute with this local
/// name and namespace (null for none), or the empty string. Borrowed - valid
/// until the attribute next changes.
///
/// Spec: https://dom.spec.whatwg.org/#concept-element-attributes-get-value
pub fn getAttributeValue(data: View, local_name: []const u8, namespace: ?[]const u8) []const u8 {
    // Step 1: "Let attr be the result of getting an attribute given
    // namespace, localName, and element."
    // (getAttributeByNamespaceAndLocalName's steps, its value alone read.)
    const ns: ?[]const u8 = if (namespace) |n| (if (n.len == 0) null else n) else null;
    const value = data.findValue(ns, local_name) orelse {
        // Step 2: "If attr is null, then return the empty string."
        return "";
    };
    // Step 3: "Return attr's value."
    return value;
}

/// Whether the element has an attribute in no namespace with this local name
/// - a boolean content attribute's state (HTML 2.3.2).
pub fn hasAttribute(data: View, local_name: []const u8) bool {
    return data.indexOfAttribute(null, local_name) != null;
}

/// Whether the element is the source anchor of a hyperlink, which :any-link
/// and :link match (Selectors 4 8.1):
/// - HTML's a and area with an href (HTML 4.16.3 names these two alone);
/// - MathML's a with one (MathML Core 3.6): Firefox 160 and Safari 27.2 match
///   it, and Chrome 157 links no MathML a (wpt.fyi stable 24ddf405a0,
///   2026-11-11: mathml/relations/html5-tree/anchor-visited-privacy.html
///   F 1/1, S 1/1, C 0/1);
/// - SVG's a with an href or, as legacy, an xlink:href (SVG 2 16.2): Blink's
///   SVGAElement::SvgAttributeChanged and WebKit's svgAttributeChanged set the
///   element's link state from either, and Gecko's SVGAElement asks for both
///   (GitHub #403). Elsewhere an xlink:href is an attribute like any other.
pub inline fn isHyperlink(data: View) bool {
    const links = data.name.styling.links;
    return links != .nothing and hasLink(data, links);
}

noinline fn hasLink(data: View, links: @import("element_name.zig").Styling.Links) bool {
    if (hasAttribute(data, "href")) return true;
    return links == .href_or_xlink and data.indexOfAttribute("http://www.w3.org/1999/xlink", "href") != null;
}

/// The classes getElementsByClassName looks for - DOM 4.2.6 "the list of
/// elements with class names classNames": classNames run through the
/// ordered set parser - as ids of one Browser's attribute values, read once
/// per refill of its collection, then compared with each element's class
/// tokens by id (lane nd2 batch 3; Blink's ClassCollection keeps its names
/// as a SpaceSplitString and asks ClassNames().ContainsAll()). In quirks
/// mode both sides are the ASCII lowercase (Blink's ClassCollection
/// constructor folds the names; "the comparisons for the classes must be
/// done in an ASCII case-insensitive manner"). A name kept as bytes (one too
/// long for an id), more names than `inline_count`, or no memory for a token
/// list: the byte compare, for the whole set.
pub const ClassSet = struct {
    const inline_count = 8;

    table: ?*attribute_values.Table = null,
    /// The table's `operand_frees` when the ids were read: they stay
    /// valid while it has not moved.
    frees: u64 = 0,
    ids: [inline_count]ValueId = undefined,
    len: usize = 0,
    /// Compare bytes: `text`'s tokens against each element's class value.
    bytes: bool = false,
    text: []const u8,
    quirks: bool,

    /// The set for `class_names` (borrowed for the set's life) in the
    /// Browser `scope`, for a document in quirks mode or not. The caller
    /// handles the empty set (DOM: an empty collection).
    pub fn init(scope: *runtime.BrowserScope, class_names: []const u8, quirks: bool) ClassSet {
        var set: ClassSet = .{ .text = class_names, .quirks = quirks };
        // No values table: no element of this Browser has a class.
        const table = attribute_values.classTable(scope) orelse return set;
        set.table = table;
        // A later name's release can free an earlier name's record (a ring
        // eviction that cascades through freed token lists), which moves
        // `operand_frees`: ids read across that are not trusted, and the
        // names are read again - their records parked now, so a second
        // pass frees nothing - or compared as bytes.
        for (0..2) |_| {
            const before = table.operand_frees;
            set.len = 0;
            var it = std.mem.tokenizeAny(u8, class_names, ascii_whitespace);
            while (it.next()) |name| {
                if (set.len == inline_count) return set.byBytes();
                const id = (table.operandOf(name, quirks) catch return set.byBytes()) orelse return set.byBytes();
                set.ids[set.len] = id;
                set.len += 1;
            }
            if (table.operand_frees == before) {
                set.frees = before;
                return set;
            }
        }
        return set.byBytes();
    }

    fn byBytes(self: ClassSet) ClassSet {
        var set = self;
        set.bytes = true;
        return set;
    }

    /// Whether every class of the set is one of `data`'s classes.
    pub fn matches(self: *ClassSet, data: View) bool {
        if (self.bytes) return self.matchesBytes(data);
        const id = data.classId();
        if (id == .empty) return false;
        const table = self.table orelse return false;
        if (table.operand_frees != self.frees) {
            self.bytes = true;
            return self.matchesBytes(data);
        }
        for (self.ids[0..self.len]) |wanted| {
            const found = (if (self.quirks) table.hasFoldedToken(id, wanted) else table.hasToken(id, wanted)) catch return self.matchesBytes(data);
            if (!found) return false;
        }
        return true;
    }

    fn matchesBytes(self: *const ClassSet, data: View) bool {
        const classes = data.classValue();
        if (classes.len == 0) return false;
        var names = std.mem.tokenizeAny(u8, self.text, ascii_whitespace);
        while (names.next()) |name| {
            var tokens = std.mem.tokenizeAny(u8, classes, ascii_whitespace);
            const found = while (tokens.next()) |token| {
                if (if (self.quirks) std.ascii.eqlIgnoreCase(token, name) else std.mem.eql(u8, token, name)) break true;
            } else false;
            if (!found) return false;
        }
        return true;
    }
};

/// Infra's ASCII whitespace: TAB, LF, FF, CR, SPACE (not VT).
const ascii_whitespace = "\t\n\x0C\r ";

/// `element`'s view made from its data, with its Browser (`ofInstance`: the
/// slab header its Instance sits in - ElementData itself has no route to it,
/// review C2).
fn viewOfElement(data: *const ElementData, element: *runtime.Instance) View {
    return .{ .data = data, .name = data.name, .scope = runtime.BrowserScope.ofInstance(element) };
}

/// `of`, for a reader that visits many elements of ONE Browser in one step
/// (the selector matcher, lane nd2 batch 2): `scope` is that Browser's,
/// found once, so a visit costs no address lookup.
pub fn ofIn(element: *runtime.Instance, scope: *runtime.BrowserScope) ?View {
    const impl = implementation.get() orelse return null;
    const data = impl.of(element) orelse return null;
    return .{ .data = data, .name = data.name, .scope = scope };
}

/// An element's rare data (dom.node_rare_data), which Element keeps and
/// reaches through this slot too: one hook per owner, not one per field.
const node_rare_data = @import("node_rare_data.zig");

/// What Element supplies.
pub const Implementation = struct {
    /// `element`'s data, or null when `element` has no Element part.
    of: *const fn (element: *runtime.Instance) ?*ElementData,
    /// `element`'s rare data access - the addresses of its holder and of
    /// click()'s flag, good for the element's life - or null when it is no
    /// element. The block moves when it grows, so a writer passes the
    /// holder itself (lane rare1; Blink's RareDataUpdate refreshes
    /// Node::data_).
    rare_holder: *const fn (element: *runtime.Instance) ?node_rare_data.Access,
    /// Where Element keeps what `ofNode` reads, in its OWN generated State
    /// (Element.State), as byte offsets its impl computes at comptime from
    /// its own types (lane sel667, GitHub #672, [ruling sel667-1] B1a): its
    /// ElementData's, and the nested Node.State's (`base`). Every element's
    /// one State block nests Element.State - which nests Node.State as
    /// `base` (runtime.field_merger: only Node omits its base) - so the
    /// ElementData sits at the same distance from the NodeBase in every
    /// element type: `ofNode` composes these with Node's own offset of its
    /// NodeBase (dom.instance_bridge.nodeBaseOffset) and names no type of
    /// either impl.
    data_offset: usize = 0,
    node_state_offset: usize = 0,
};

// process-wide: an immutable function pointer Element installs once at process start (crane.Process); it reads only the element it is given, so one serves every Browser and thread
var implementation: Known(Implementation) = .init(null);

/// Called by Element's installHooks, once, at process start (process_start.zig).
pub fn install(comptime impl: Implementation) void {
    implementation.install(impl);
}

/// `element`'s data, read-only, as a reader's View (its Browser's tables
/// decode the attributes' ids): write through `dom.element_attributes`.
/// Null when `element` is no element (or Element installed nothing).
pub fn of(element: *runtime.Instance) ?View {
    const impl = implementation.get() orelse return null;
    return viewOfElement(impl.of(element) orelse return null, element);
}

/// `of`, for a node a reader REACHED THROUGH THE TREE (lane sel667, GitHub
/// #672, [ruling sel667-1] B1a): the selector matcher's walks, closest()'s
/// ancestors, the style engine's element under resolution - or a node its
/// caller just read through the checked `instance_bridge.getNodeBase`. Its
/// ElementData read by field, at the distance its owners install
/// (`Implementation.data_offset`, `node_state_offset`; Node's
/// `instance_bridge.nodeBaseOffset`), its Browser from its instance's address:
/// no hook call, no slab stamp, no ancestry lookup, no live bit - about 35
/// instructions of every element a match visited (Element.dataOf through
/// runtime.OwnState.get, BrowserScope.ofInstance). Those checks are the net
/// for an Instance pointer held from elsewhere, which may be freed or of
/// another type; a node linked into a tree is registered and live (a
/// teardown releases a tree only once nothing holds a node of it:
/// NodeBase.instance). So: NEVER for a pointer held across script or kept
/// in a table - read those through `of`. Debug builds check the
/// precondition and the answer at every read: the node is registered and
/// the checked hook gives the same data, name record and scope. Blink reads
/// Element::element_data_, WebKit Element::m_elementData and Gecko
/// Element::mAttrs - a field of the element; here not even a load.
/// Null for a node that is no element.
pub inline fn ofNode(node: *const NodeBase) ?View {
    if (node.node_type != NodeBase.ELEMENT_NODE) return null;
    const instance = node.registeredInstance() orelse return null;
    const layout = implementation.get() orelse return null;
    const data: *const ElementData = @ptrFromInt(@intFromPtr(node) + layout.data_offset - layout.node_state_offset - instance_bridge.nodeBaseOffset());
    const view: View = .{ .data = data, .name = data.name, .scope = runtime.BrowserScope.ofInstance(instance) };
    if (debug_checks) checkOfNode(instance, view);
    return view;
}

/// `ofNode` of a node its caller KNOWS is an element: a direct member's receiver, whose interface elements alone
/// implement (engines/v8 direct_members.zig). No type to test again, and no optional to build, which put the view in
/// memory and read it back (`NodeReader.viewOf`): 53 instructions of `el.id` (lane bind621, GitHub #621).
pub fn ofElement(node: *const NodeBase) callconv(hot) View {
    if (debug_checks) invariant.assert(node.node_type == NodeBase.ELEMENT_NODE, @src());
    const instance = node.instance();
    const layout = &implementation.get().?;
    const data: *const ElementData = @ptrFromInt(@intFromPtr(node) +% layout.data_offset -% layout.node_state_offset -% instance_bridge.nodeBaseOffset());
    const view: View = .{ .data = data, .name = data.name, .scope = runtime.BrowserScope.ofInstance(instance) };
    if (debug_checks) checkOfNode(instance, view);
    return view;
}

/// `ofNode` for a reader of many elements of ONE Browser in one step - a
/// DOM query's walk, a style resolution's candidate rules (lane sel667,
/// GitHub #672, [ruling sel667-3] B3a): the installed offsets composed and
/// the Browser scope found once, so an element's view is its node plus a
/// constant - no instance read, no scope found per element, no hook slot
/// loaded. Its precondition is `ofNode`'s, and one more: every element it
/// reads is of `scope`'s Browser (a walk stays in one Browser: an element
/// adopted into another document of the same Browser still is). Debug
/// builds check both at every read against the checked hook.
pub const NodeReader = struct {
    /// From an element's node to its data, in words, wrapping: both lie in
    /// the element's State block.
    delta: usize,
    scope: *runtime.BrowserScope,

    /// The reader for elements of `scope`'s Browser; null when Element or
    /// Node installed nothing.
    pub fn of(scope: *runtime.BrowserScope) ?NodeReader {
        const reader: NodeReader = .in(scope);
        return if (reader.exists()) reader else null;
    }

    /// `of` for a holder that reads it back at each element: two words that
    /// say of themselves whether there is a reader, where an optional has a
    /// third, written as a byte and read as a word (lane sel667).
    pub inline fn in(scope: *runtime.BrowserScope) NodeReader {
        return .{ .delta = installedDelta(), .scope = scope };
    }

    pub inline fn exists(self: NodeReader) bool {
        return self.delta != 0;
    }

    /// `delta` in this process, 0 when Element or Node installed nothing: an
    /// element's data and its node are two fields. One word, for a call that
    /// keeps what it read of its page in registers (dom.selector_matching
    /// DomCall).
    pub inline fn installedDelta() usize {
        const layout = implementation.get() orelse return 0;
        const bytes: isize = @bitCast(layout.data_offset -% layout.node_state_offset -% instance_bridge.nodeBaseOffset());
        const shift = comptime std.math.log2_int(usize, @sizeOf(usize));
        if (debug_checks) invariant.assert(bytes & (@sizeOf(usize) - 1) == 0, @src());
        return @bitCast(bytes >> shift);
    }

    /// The data of the element `node` is. In words, a node's address plus a
    /// number of them is aligned as its type says, and nothing is asked of it:
    /// an address made of a number was tested for null and for its alignment
    /// at each element a walk visits, four instructions of the eight here.
    fn dataAt(self: NodeReader, node: *const NodeBase) callconv(hot) *const ElementData {
        const words: [*]const usize = @ptrCast(node);
        return @ptrCast(words + self.delta);
    }

    /// `node`'s view; null for a node that is no element.
    pub inline fn view(self: NodeReader, node: *const NodeBase) ?View {
        if (node.node_type != NodeBase.ELEMENT_NODE) return null;
        return self.viewOf(node);
    }

    /// `view` of a node the caller knows is an element: no optional to
    /// build. An optional View made on two paths (a null and a value) was
    /// kept in a stack slot by scalar stores and read back with one 16-byte
    /// load, which no store forwards to: every element visited waited for
    /// its stores to reach the cache, and a querySelectorAll spent 45% more
    /// cycles on 6% fewer instructions (lane sel667; the cost pair's
    /// tripwire caught it).
    pub fn viewOf(self: NodeReader, node: *const NodeBase) callconv(hot) View {
        if (debug_checks) invariant.assert(node.node_type == NodeBase.ELEMENT_NODE, @src());
        const data = self.dataAt(node);
        const read: View = .{ .data = data, .name = data.name, .scope = self.scope };
        if (debug_checks) checkOfNode(node.registeredInstance() orelse invariant.fail(@src(), "a NodeReader read a node that is not registered: only a node reached through the tree"), read);
        return read;
    }

    /// `viewOf(node).classId()`, with no view made: a walk that asks each
    /// element for its class value alone (closest()'s, lane sel667 round 6).
    pub inline fn classIdOf(self: NodeReader, node: *const NodeBase) ValueId {
        const list = self.dataAt(node).attrs orelse return .empty;
        const index = list.class_index;
        comptime std.debug.assert(AttributeList.saturated_index < AttributeList.no_index);
        if (index >= AttributeList.saturated_index) return if (index == AttributeList.no_index) .empty else self.viewOf(node).classId();
        // In the list's range: the index is one of its positions (below).
        const id = list.items().ptr[index].value;
        if (debug_checks) invariant.assert(id == self.viewOf(node).classId(), @src());
        return id;
    }
};

/// Debug builds: `ofNode`'s read is the checked hook's.
fn checkOfNode(instance: *runtime.Instance, view: View) void {
    const checked = of(instance) orelse invariant.fail(@src(), "ofNode read an element whose checked data is gone: ofNode is only for a node reached through the tree");
    if (checked.data != view.data or checked.name != view.name)
        invariant.fail(@src(), "ofNode read other element data than the checked hook: an owner's installed offset is wrong");
    if (checked.scope != view.scope)
        invariant.fail(@src(), "a NodeReader read an element of another Browser than its own");
}

/// Whether `node` is an element that may have a content attribute: false only for a node that is
/// no element and for an element with no attribute list - which has none, since the list is where
/// every attribute is (its ID, class and style included, whoever set them) and it is made with the
/// first (lane ins653 D14, [ruling ins653-20]). True for an element whose last attribute went and
/// whose list stayed, and for one whose data cannot be read (no owner installed; a fixture's
/// element with no Instance): the asker's own guard decides. Read as `ofNode` reads, one load at
/// the offset the owners install, and only for a node `ofNode` may read: one reached through the
/// tree. A Debug build checks it against the checked hook.
pub inline fn mayHaveAttributes(node: *const NodeBase) bool {
    return Attributes.of(node) != .none;
}

/// One node's attributes as the steps of an insertion or a removal ask of them, read once for all
/// of them (dom.mutation insertedInto, removedFrom; lane ins653 D23): what `mayHaveAttributes`
/// reads, kept.
pub const Attributes = union(enum) {
    /// A node that is no element, or an element with no list: it has no attribute.
    none,
    list: *const AttributeList,
    /// An element whose data cannot be read: it may have any.
    unknown,

    pub inline fn of(node: *const NodeBase) Attributes {
        if (node.node_type != NodeBase.ELEMENT_NODE) return .none;
        const instance = node.registeredInstance() orelse return .unknown;
        const layout = implementation.get() orelse return .unknown;
        const data: *const ElementData = @ptrFromInt(@intFromPtr(node) + layout.data_offset - layout.node_state_offset - instance_bridge.nodeBaseOffset());
        if (debug_checks) checkOfNode(instance, .{ .data = data, .name = data.name, .scope = runtime.BrowserScope.ofInstance(instance) });
        return if (data.attrs) |list| .{ .list = list } else .none;
    }

    /// Whether there may be an `id` or a `name` attribute in no namespace: false for an element
    /// that is in no ID or named-property map (dom.tree_ordered_map).
    pub inline fn mayHaveKey(self: Attributes) bool {
        const list = switch (self) {
            .none => return false,
            .unknown => return true,
            .list => |list| list,
        };
        if (list.id_index != AttributeList.no_index) return true;
        const name = comptime attribute_names.comptimeLocalId("name");
        for (list.items()) |entry| if (entry.name == name) return true;
        return false;
    }

    /// `mayHaveNamed` for `node`, whose attributes these are.
    pub inline fn mayHaveNamed(self: Attributes, node: *const NodeBase, names: *const attribute_names.NameSet) bool {
        const list = switch (self) {
            .none => return false,
            .unknown => return true,
            .list => |list| list,
        };
        const found = for (list.items()) |entry| {
            if (names.has(entry.name)) break true;
        } else false;
        if (debug_checks) checkNamed(node.registeredInstance().?, names, found);
        return found;
    }
};

/// Whether `node` is an element that may have an attribute in no namespace whose name is one of
/// `names`: `mayHaveAttributes`'s read and its answers for a node whose data cannot be read, then
/// one bit an attribute (attribute_names.NameSet). A Debug build checks the answer against the
/// attributes' own names.
pub fn mayHaveNamed(node: *const NodeBase, names: *const attribute_names.NameSet) bool {
    return Attributes.of(node).mayHaveNamed(node, names);
}

/// Debug builds: `mayHaveNamed`'s answer is what the names spell.
fn checkNamed(instance: *runtime.Instance, names: *const attribute_names.NameSet, found: bool) void {
    const view = of(instance) orelse invariant.fail(@src(), "mayHaveNamed read an element whose checked data is gone: it is only for a node reached through the tree");
    var attributes = view.attributeIterator();
    const spelled = while (attributes.nextName()) |attribute| {
        if (attribute.namespace_uri != null) continue;
        const id = attribute_names.staticLocalId(attribute.local_name) orelse continue;
        if (names.has(id)) break true;
    } else false;
    if (spelled != found) invariant.fail(@src(), "an attribute's name spells a static name and has another id: mayHaveNamed missed it");
}

const NodeBase = @import("node_base.zig").NodeBase;
const instance_bridge = @import("instance_bridge.zig");

/// `element`'s rare data access, or null when it is no element:
/// dom.node_rare_data.access.
pub fn rareHolderOf(element: *runtime.Instance) ?node_rare_data.Access {
    const impl = implementation.get() orelse return null;
    return impl.rare_holder(element);
}

// ============================================================================
// Tests
// ============================================================================

/// Append (`namespace`, `prefix`, `local_name`) = `value` the way Element
/// does: the ids interned in `scope`, the list taking both references.
fn testAppend(scope: *runtime.BrowserScope, data: *ElementData, namespace: ?[]const u8, prefix: ?[]const u8, local_name: []const u8, value: []const u8) !void {
    const name = try attribute_names.intern(scope, namespace, prefix, local_name);
    errdefer attribute_names.release(scope, name);
    const id = try attribute_values.intern(scope, value);
    errdefer attribute_values.release(scope, id);
    try data.appendAttribute(scope, .{ .name = name, .value = id });
}

fn testRemoveAt(scope: *runtime.BrowserScope, data: *ElementData, index: usize) void {
    ElementData.releaseEntry(scope, data.takeAttributeAt(scope, index) catch |err| invariant.unexpected(err, @src()));
}

/// `names[i]` = `values[i]` interned in `scope`: entries whose references
/// the caller owns.
fn testEntries(scope: *runtime.BrowserScope, buffer: []Entry, names: []const []const u8, values: []const []const u8) ![]Entry {
    for (names, values, 0..) |name, value, i| {
        buffer[i] = .{ .name = try attribute_names.intern(scope, null, null, name), .value = try attribute_values.intern(scope, value) };
    }
    return buffer[0..names.len];
}

/// A parsed element's data: `names` = `values` through `cache`.
fn testParsed(scope: *runtime.BrowserScope, cache: ?*SharingCache, names: []const []const u8, values: []const []const u8) !ElementData {
    var buffer: [8]Entry = undefined;
    var data = ElementData.init();
    try data.adoptEntries(scope, try testEntries(scope, &buffer, names, values), cache);
    return data;
}

test "A3: two parsed elements with equal sets hold ONE block, a different set its own; the last holder frees it" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    var cache: SharingCache = .{};
    var a = try testParsed(&scope, &cache, &.{ "class", "id" }, &.{ "x y", "one" });
    var b = try testParsed(&scope, &cache, &.{ "class", "id" }, &.{ "x y", "one" });
    var c = try testParsed(&scope, &cache, &.{ "class", "id" }, &.{ "x y", "two" });
    // Same names, other order: another set.
    var d = try testParsed(&scope, &cache, &.{ "id", "class" }, &.{ "one", "x y" });
    try std.testing.expect(a.attrs.? == b.attrs.?);
    try std.testing.expect(a.attrs.? != c.attrs.? and a.attrs.? != d.attrs.?);
    try std.testing.expectEqual(@as(u8, 3), a.attrs.?.holders); // a, b and the cache
    try std.testing.expectEqual(@as(usize, 3), cache.count);
    // The ID and class indices are the block's, computed once.
    try std.testing.expectEqualStrings("one", b.view(&scope).idValue());
    try std.testing.expectEqualStrings("x y", b.view(&scope).classValue());
    try std.testing.expectEqualStrings("one", d.view(&scope).idValue());
    try std.testing.expectEqualStrings("x y", d.view(&scope).classValue());
    // The cache goes first; the blocks live while an element holds them.
    cache.deinit();
    try std.testing.expectEqual(@as(u8, 2), a.attrs.?.holders);
    a.deinit(&scope);
    try std.testing.expectEqual(@as(u8, 1), b.attrs.?.holders);
    try std.testing.expectEqualStrings("one", b.view(&scope).idValue());
    b.deinit(&scope);
    c.deinit(&scope);
    d.deinit(&scope);
    // std.testing.allocator: every block, record and table freed.
}

test "A3: a block counts at most 255 holders: 300 equal elements are two blocks, a full one's source moves on, counts exact, all freed" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    var cache: SharingCache = .{};
    var elements: [300]ElementData = undefined;
    for (&elements) |*data| data.* = try testParsed(&scope, &cache, &.{ "class", "href" }, &.{ "row", "#" });
    const first = elements[0].attrs.?;
    const second = elements[299].attrs.?;
    try std.testing.expect(first != second);
    // The first block: 255 holders when it filled - 254 elements and the
    // cache - then the cache let go of it for the second.
    try std.testing.expectEqual(@as(u8, 254), first.holders);
    for (elements[0..254]) |data| try std.testing.expect(data.attrs.? == first);
    for (elements[254..]) |data| try std.testing.expect(data.attrs.? == second);
    try std.testing.expectEqual(@as(u8, 300 - 254 + 1), second.holders);
    // The first is not full now: fill it again with a clone. The next clone
    // of the same element makes the block that follows it, which the source
    // moves to with its clone (#759); the clone after it shares that block.
    var clones: [3]ElementData = .{ ElementData.init(), ElementData.init(), ElementData.init() };
    try clones[0].shareFrom(&scope, &elements[0]);
    try std.testing.expectEqual(@as(u8, 255), first.holders);
    try clones[1].shareFrom(&scope, &elements[0]);
    try std.testing.expectEqual(@as(u8, 254), first.holders);
    const third = clones[1].attrs.?;
    try std.testing.expect(third != first and third != second);
    try std.testing.expect(elements[0].attrs.? == third);
    try std.testing.expectEqual(@as(u8, 2), third.holders);
    try clones[2].shareFrom(&scope, &elements[0]);
    try std.testing.expect(clones[2].attrs.? == third);
    try std.testing.expectEqual(@as(u8, 3), third.holders);
    for (&clones) |*data| data.deinit(&scope);
    cache.deinit();
    for (&elements) |*data| data.deinit(&scope);
}

test "A3: every writer copies a shared block and leaves the other holder untouched" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    const Writer = enum { append, take, take_last, set_value, set_name, reserve };
    for (std.enums.values(Writer)) |writer| {
        var cache: SharingCache = .{};
        defer cache.deinit();
        const one = writer == .take_last;
        const names: []const []const u8 = if (one) &.{"id"} else &.{ "id", "class" };
        const values: []const []const u8 = if (one) &.{"a"} else &.{ "a", "b c" };
        var mine = try testParsed(&scope, &cache, names, values);
        defer mine.deinit(&scope);
        var other = try testParsed(&scope, &cache, names, values);
        defer other.deinit(&scope);
        const shared = other.attrs.?;
        try std.testing.expect(mine.attrs.? == shared);
        switch (writer) {
            .append => try testAppend(&scope, &mine, null, null, "title", "t"),
            .take => testRemoveAt(&scope, &mine, 0),
            .take_last => testRemoveAt(&scope, &mine, 0),
            .set_value => attribute_values.release(&scope, try mine.setValueAt(&scope, 0, try attribute_values.intern(&scope, "z"))),
            .set_name => attribute_names.release(&scope, try mine.setNameAt(&scope, 0, try attribute_names.intern(&scope, null, "p", "id"))),
            .reserve => try mine.reserve(&scope, 3),
        }
        // The other holder still reads its set, from the same block.
        try std.testing.expect(other.attrs.? == shared);
        try std.testing.expectEqualStrings("a", other.view(&scope).idValue());
        try std.testing.expectEqual(names.len, other.getAttributeCount());
        // The writer's list is its own now (or gone).
        if (mine.attrs) |list| {
            try std.testing.expect(list != shared and !list.isShared());
        } else try std.testing.expect(writer == .take_last);
        try std.testing.expectEqual(@as(u8, 2), shared.holders); // other + cache
        switch (writer) {
            .append => try std.testing.expectEqualStrings("t", mine.view(&scope).findValue(null, "title").?),
            .take => try std.testing.expectEqualStrings("", mine.view(&scope).idValue()),
            .set_value => try std.testing.expectEqualStrings("z", mine.view(&scope).idValue()),
            .set_name => try std.testing.expectEqualStrings("p", mine.view(&scope).attributeAt(0).?.prefix.?),
            .reserve => try std.testing.expect(mine.attrs.?.capacity() >= 5),
            .take_last => {},
        }
        try std.testing.expectEqualStrings("b c", if (one) "b c" else mine.view(&scope).classValue());
    }
}

test "A3: the last holder of a shared block takes it over for a write - no copy" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    var cache: SharingCache = .{};
    var data = try testParsed(&scope, &cache, &.{"id"}, &.{"a"});
    defer data.deinit(&scope);
    cache.deinit();
    const block = data.attrs.?;
    try std.testing.expectEqual(@as(u8, 1), block.holders);
    attribute_values.release(&scope, try data.setValueAt(&scope, 0, try attribute_values.intern(&scope, "b")));
    try std.testing.expect(data.attrs.? == block and !block.isShared());
    try std.testing.expectEqualStrings("b", data.view(&scope).idValue());
}

test "A3: a clone shares its source's block - an element's own list becomes shared in place - and writes copy" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    var source = ElementData.init();
    defer source.deinit(&scope);
    try testAppend(&scope, &source, null, null, "id", "s");
    try testAppend(&scope, &source, null, null, "class", "k");
    const own = source.attrs.?;
    var copy = ElementData.init();
    defer copy.deinit(&scope);
    try copy.shareFrom(&scope, &source);
    try std.testing.expect(copy.attrs.? == own and own.holders == 2);
    // A source with no attributes: nothing to share.
    var empty = ElementData.init();
    var copy_of_empty = ElementData.init();
    try copy_of_empty.shareFrom(&scope, &empty);
    try std.testing.expect(copy_of_empty.attrs == null);
    // The source writes: it copies, the clone keeps the block.
    try testAppend(&scope, &source, null, null, "title", "t");
    try std.testing.expect(source.attrs.? != own and copy.attrs.? == own and own.holders == 1);
    try std.testing.expectEqualStrings("s", copy.view(&scope).idValue());
    try std.testing.expectEqual(@as(usize, 2), copy.getAttributeCount());
}

/// A parser run and what follows it, on an allocator that fails: 258 parsed
/// elements with one set (the block fills, and the cache replaces it), 50
/// with sets of their own (the cache's table leaves the cache for the
/// allocator at its 13th set and grows again at its 49th), then a clone, a
/// clone of the full block, and two writers' copies. Whatever fails, every
/// reference, block and table is let go.
fn testRunUnderFailure(allocator: std.mem.Allocator) !void {
    var scope = runtime.BrowserScope.init(allocator);
    defer scope.deinit();
    var cache: SharingCache = .{};
    defer cache.deinit();
    var elements: [258 + 50]ElementData = undefined;
    var made: usize = 0;
    defer for (elements[0..made]) |*data| data.deinit(&scope);
    for (&elements, 0..) |*data, i| {
        data.* = ElementData.init();
        made += 1;
        // As Element's setParsedAttributesHook: the entries' references are
        // the caller's until the list takes them.
        var entries: [2]Entry = undefined;
        var interned: usize = 0;
        errdefer for (entries[0..interned]) |entry| ElementData.releaseEntry(&scope, entry);
        var href: [8]u8 = undefined;
        const own = i >= 258;
        for ([_][]const u8{ "class", "href" }, [_][]const u8{ "row", if (own) try std.fmt.bufPrint(&href, "#{d}", .{i}) else "#" }) |name, value| {
            const name_id = try attribute_names.intern(&scope, null, null, name);
            const value_id = attribute_values.intern(&scope, value) catch |err| {
                attribute_names.release(&scope, name_id);
                return err;
            };
            entries[interned] = .{ .name = name_id, .value = value_id };
            interned += 1;
        }
        try data.adoptEntries(&scope, &entries, &cache);
        interned = 0;
    }
    // The first block is full (254 elements; the cache moved on): a clone of
    // one of its holders takes the 255th place, the next gets a copy.
    var clones: [2]ElementData = .{ ElementData.init(), ElementData.init() };
    defer for (&clones) |*data| data.deinit(&scope);
    for (&clones) |*data| try data.shareFrom(&scope, &elements[0]);
    // A writer's copy of a shared block, with the append's own growth.
    try testAppend(&scope, &elements[1], null, null, "title", "t");
    try elements[2].reserve(&scope, 3);
}

test "A3: a run of up to twelve distinct sets allocates no table; the thirteenth moves it to the allocator, and every block is still found" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    var cache: SharingCache = .{};
    defer cache.deinit();
    var elements: [40]ElementData = undefined;
    var made: usize = 0;
    defer for (elements[0..made]) |*data| data.deinit(&scope);
    var value: [8]u8 = undefined;
    for (elements[0..12], 0..) |*data, i| {
        data.* = try testParsed(&scope, &cache, &.{"href"}, &.{try std.fmt.bufPrint(&value, "#{d}", .{i})});
        made += 1;
    }
    // Twelve blocks, in the cache's own table.
    try std.testing.expectEqual(@as(usize, 12), cache.count);
    try std.testing.expectEqual(@as(usize, 0), cache.heap_slots.len);
    for (elements[12..20], 12..) |*data, i| {
        data.* = try testParsed(&scope, &cache, &.{"href"}, &.{try std.fmt.bufPrint(&value, "#{d}", .{i})});
        made += 1;
    }
    try std.testing.expectEqual(@as(usize, 64), cache.heap_slots.len);
    try std.testing.expectEqual(@as(usize, 20), cache.count);
    // Every set made before and after the move is found again: one block each.
    for (elements[20..40], 0..) |*data, i| {
        data.* = try testParsed(&scope, &cache, &.{"href"}, &.{try std.fmt.bufPrint(&value, "#{d}", .{i})});
        made += 1;
        try std.testing.expect(data.attrs.? == elements[i].attrs.?);
        try std.testing.expectEqual(@as(u8, 3), data.attrs.?.holders);
    }
    try std.testing.expectEqual(@as(usize, 20), cache.count);
}

/// How many references `scope`'s value table counts on `bytes`: 0 when no
/// entry of any block names it.
fn testValueReferences(scope: *runtime.BrowserScope, bytes: []const u8) u32 {
    const table = attribute_values.tableOf(scope) orelse return 0;
    const id = table.find(bytes) orelse return 0;
    return table.get(id).count();
}

test "A5: a table that would grow first lets go of the blocks no element holds" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    var cache: SharingCache = .{};
    defer cache.deinit();
    var elements: [12]ElementData = undefined;
    var value: [8]u8 = undefined;
    for (&elements, 0..) |*data, i| data.* = try testParsed(&scope, &cache, &.{"href"}, &.{try std.fmt.bufPrint(&value, "#{d}", .{i})});
    defer for (elements[0..2]) |*data| data.deinit(&scope);
    // Ten of the twelve elements go: their blocks are the table's alone.
    for (elements[2..]) |*data| data.deinit(&scope);
    try std.testing.expectEqual(@as(usize, 12), cache.count);
    try std.testing.expectEqual(@as(u32, 1), testValueReferences(&scope, "#5"));
    // The thirteenth set would grow the table (it is three quarters full):
    // the ten unheld blocks go instead, and it stays the inline one.
    var next = try testParsed(&scope, &cache, &.{"href"}, &.{"#12"});
    defer next.deinit(&scope);
    try std.testing.expectEqual(@as(usize, 3), cache.count);
    try std.testing.expectEqual(@as(usize, 0), cache.heap_slots.len);
    try std.testing.expectEqual(@as(u32, 0), testValueReferences(&scope, "#5"));
    // The held blocks are still found...
    for (elements[0..2], 0..) |*data, i| {
        var again = try testParsed(&scope, &cache, &.{"href"}, &.{try std.fmt.bufPrint(&value, "#{d}", .{i})});
        defer again.deinit(&scope);
        try std.testing.expect(again.attrs.? == data.attrs.?);
    }
    // ...and a set that went is made again.
    var remade = try testParsed(&scope, &cache, &.{"href"}, &.{"#5"});
    defer remade.deinit(&scope);
    try std.testing.expectEqual(@as(u8, 2), remade.attrs.?.holders);
    try std.testing.expectEqual(@as(usize, 4), cache.count);
}

test "A5: a table that lost most of its blocks gets shorter - back to the inline one - and a churn of unheld sets never grows it" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    var cache: SharingCache = .{};
    defer cache.deinit();
    var elements: [49]ElementData = undefined;
    var value: [12]u8 = undefined;
    for (&elements, 0..) |*data, i| data.* = try testParsed(&scope, &cache, &.{"href"}, &.{try std.fmt.bufPrint(&value, "#{d}", .{i})});
    defer for (elements[0..4]) |*data| data.deinit(&scope);
    try std.testing.expectEqual(@as(usize, 256), cache.heap_slots.len);
    for (elements[4..]) |*data| data.deinit(&scope);
    // 5,000 sets, each dropped at once (a page setting innerHTML on a
    // timer): every growth point finds only unheld blocks beside the four
    // held ones, so the table never passes its first heap size, and what it
    // keeps at any moment is under one table's worth.
    var longest: usize = 0;
    for (0..5000) |i| {
        var data = try testParsed(&scope, &cache, &.{"href"}, &.{try std.fmt.bufPrint(&value, "x{d}", .{i})});
        data.deinit(&scope);
        longest = @max(longest, cache.heap_slots.len);
        try std.testing.expect(cache.count <= 192);
    }
    try std.testing.expectEqual(@as(usize, 256), longest);
    // After the first growth point the four held blocks fit the inline
    // table, which the churn then fills and empties.
    try std.testing.expectEqual(@as(usize, 0), cache.heap_slots.len);
    try std.testing.expect(cache.count <= 12);
    for (elements[0..4], 0..) |*data, i| {
        var again = try testParsed(&scope, &cache, &.{"href"}, &.{try std.fmt.bufPrint(&value, "#{d}", .{i})});
        defer again.deinit(&scope);
        try std.testing.expect(again.attrs.? == data.attrs.?);
    }
}

test "A3: an allocation failure in a share, the cache's growth, a copy on write or a clone leaves nothing behind" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, testRunUnderFailure, .{});
}

test "an entry is 8 bytes with no pointer, and a one-attribute element pays one 16-byte block" {
    try std.testing.expectEqual(@as(usize, 8), @sizeOf(Entry));
    try std.testing.expectEqual(@as(usize, 8), @sizeOf(AttributeList));
    try std.testing.expect(!holdsPointer(Entry));
    // The predicate sees a pointer wherever one hides.
    try std.testing.expect(holdsPointer(struct { a: u32, b: ?*u8 }));
    try std.testing.expect(holdsPointer(struct { a: [2][]const u8 }));
    try std.testing.expect(!holdsPointer(struct { a: u32, b: enum(u32) { x, _ } }));

    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    var data = ElementData.init();
    defer data.deinit(&scope);
    try testAppend(&scope, &data, null, null, "title", "x");
    try std.testing.expectEqual(@as(usize, 1), data.attrs.?.capacity());
    try std.testing.expectEqual(@as(usize, 16), AttributeList.bytesFor(data.attrs.?.capacity()));
}

test "script's appends grow the list 1, 4, 8; a reservation is exact; order holds as it shrinks to nothing" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    var data = ElementData.init();
    defer data.deinit(&scope);

    try std.testing.expect(data.attrs == null);
    const names = [_][]const u8{ "a", "b", "c", "d", "e", "f" };
    const capacities = [_]usize{ 1, 4, 4, 4, 8, 8 };
    for (names, capacities) |name, cap| {
        try testAppend(&scope, &data, null, null, name, name);
        try std.testing.expectEqual(cap, data.attrs.?.capacity());
    }
    const view = data.view(&scope);
    try std.testing.expectEqual(@as(usize, 6), view.getAttributeCount());
    for (names, 0..) |name, i| try std.testing.expectEqualStrings(name, view.attributeAt(i).?.local_name);
    try std.testing.expect(view.attributeAt(6) == null);

    // Taking one keeps the others' order.
    testRemoveAt(&scope, &data, 1);
    const rest = [_][]const u8{ "a", "c", "d", "e", "f" };
    var it = data.view(&scope).attributeIterator();
    for (rest) |name| try std.testing.expectEqualStrings(name, it.next().?.value);
    try std.testing.expect(it.next() == null);
    try std.testing.expectEqual(@as(usize, 3), data.view(&scope).indexOfAttribute(null, "e").?);

    // The list goes with its last attribute, and so do the values.
    while (data.getAttributeCount() > 0) testRemoveAt(&scope, &data, 0);
    try std.testing.expect(data.attrs == null);
    try std.testing.expectEqual(@as(usize, 0), attribute_values.tableOf(&scope).?.liveCount());

    // Parse and clone reserve exactly: five attributes, five entries; then
    // a script append doubles.
    try data.reserve(&scope, 5);
    for (names[0..5]) |name| try testAppend(&scope, &data, null, null, name, "v");
    try std.testing.expectEqual(@as(usize, 5), data.attrs.?.capacity());
    try testAppend(&scope, &data, null, null, "f", "v");
    try std.testing.expectEqual(@as(usize, 10), data.attrs.?.capacity());
    // Past 128 entries a class is a power of two.
    try std.testing.expectEqual(@as(usize, 256), AttributeList.capacityOf(try AttributeList.classFor(200)));
    try std.testing.expectEqual(@as(usize, 128), AttributeList.capacityOf(try AttributeList.classFor(128)));
    // One value record serves all six attributes.
    try std.testing.expectEqual(@as(usize, 1), attribute_values.tableOf(&scope).?.liveCount());
}

test "attributes are named by namespace and local name, and found by qualified name" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    var data = ElementData.init();
    defer data.deinit(&scope);

    try testAppend(&scope, &data, "urn:x", "x", "title", "namespaced");
    try testAppend(&scope, &data, null, null, "title", "plain");
    const view = data.view(&scope);

    // By namespace and local name: one each; "" is null for the algorithm.
    try std.testing.expectEqualStrings("plain", getAttributeValue(view, "title", null));
    try std.testing.expectEqualStrings("plain", getAttributeValue(view, "title", ""));
    try std.testing.expectEqualStrings("namespaced", getAttributeValue(view, "title", "urn:x"));
    try std.testing.expectEqualStrings("", getAttributeValue(view, "title", "urn:y"));
    try std.testing.expect(hasAttribute(view, "title"));
    try std.testing.expect(!hasAttribute(view, "lang"));

    // By qualified name: "x:title" is the namespaced one, and "title" the
    // first whose qualified name it is - the plain one, the namespaced one
    // having a prefix.
    try std.testing.expectEqual(@as(usize, 0), view.indexOfQualifiedName("x:title").?);
    try std.testing.expectEqual(@as(usize, 1), view.indexOfQualifiedName("title").?);
    try std.testing.expect(view.indexOfQualifiedName("y:title") == null);
    // The namespaced name is the Browser's record; the plain one static.
    try std.testing.expect(!data.storedAt(0).?.name.isStatic());
    try std.testing.expect(data.storedAt(1).?.name.isStatic());
}

test "views survive the block's growth: a growth moves ids, never bytes" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    var data = ElementData.init();
    defer data.deinit(&scope);

    try testAppend(&scope, &data, null, null, "id", "main");
    try testAppend(&scope, &data, null, null, "data-first", "first value");
    const first = data.view(&scope).attributeAt(1).?;
    const block_before = @intFromPtr(data.attrs.?);
    var i: usize = 0;
    while (i < 20) : (i += 1) {
        var buffer: [16]u8 = undefined;
        const name = try std.fmt.bufPrint(&buffer, "a{d}", .{i});
        try testAppend(&scope, &data, null, null, name, name);
    }
    // The block moved (and was poisoned in Debug); the view taken before it
    // reads its records, which did not.
    try std.testing.expect(@intFromPtr(data.attrs.?) != block_before);
    try std.testing.expectEqualStrings("first value", first.value);
    try std.testing.expectEqualStrings("data-first", first.local_name);
    try std.testing.expectEqualStrings("main", data.view(&scope).idValue());
}

test "the header's indices follow appends and removals, saturate past 252 and stay exact below it" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    var data = ElementData.init();
    defer data.deinit(&scope);

    try std.testing.expectEqualStrings("", data.view(&scope).idValue());
    // A namespaced id is not the element's.
    try testAppend(&scope, &data, "urn:x", "p", "id", "ns");
    try std.testing.expectEqual(AttributeList.no_index, data.attrs.?.id_index);
    var i: usize = 0;
    while (i < 251) : (i += 1) {
        var buffer: [16]u8 = undefined;
        const name = try std.fmt.bufPrint(&buffer, "a{d}", .{i});
        try testAppend(&scope, &data, null, null, name, "");
    }
    // Position 252: the last exact index. Position 253: saturated.
    try testAppend(&scope, &data, null, null, "id", "i");
    try testAppend(&scope, &data, null, null, "class", "c");
    try std.testing.expectEqual(@as(u8, 252), data.attrs.?.id_index);
    try std.testing.expectEqual(AttributeList.saturated_index, data.attrs.?.class_index);
    try std.testing.expectEqualStrings("i", data.view(&scope).idValue());
    try std.testing.expectEqualStrings("c", data.view(&scope).classValue());
    // A removal before both: the class comes down to an exact 252.
    testRemoveAt(&scope, &data, 0);
    try std.testing.expectEqual(@as(u8, 251), data.attrs.?.id_index);
    try std.testing.expectEqual(@as(u8, 252), data.attrs.?.class_index);
    try std.testing.expectEqualStrings("c", data.view(&scope).classValue());
    // The id goes; the class moves down.
    testRemoveAt(&scope, &data, 251);
    try std.testing.expectEqual(AttributeList.no_index, data.attrs.?.id_index);
    try std.testing.expectEqual(@as(u8, 251), data.attrs.?.class_index);
    try std.testing.expectEqualStrings("", data.view(&scope).idValue());
    // Script's growth: 1, 4, 8, ... 256.
    try std.testing.expectEqual(@as(usize, 256), data.attrs.?.capacity());
}

/// What `data`'s element says of its classes: the class that selectors match, and the class attribute's value (null: it has
/// none).
fn expectClasses(scope: *runtime.BrowserScope, data: *const ElementData, animated: bool, matched: []const u8, attribute: ?[]const u8) !void {
    const view = data.view(scope);
    try std.testing.expectEqual(animated, view.hasAnimatedClass());
    try std.testing.expectEqualStrings(matched, view.classValue());
    try std.testing.expectEqualStrings(matched, attribute_values.bytesIn(attribute_values.tableOf(scope), view.classId()));
    try std.testing.expectEqualStrings(attribute orelse "", view.classAttributeValue());
    const found = view.findAttribute(null, "class");
    try std.testing.expectEqual(attribute == null, found == null);
    if (found) |entry| try std.testing.expectEqualStrings(attribute.?, entry.value);
    try std.testing.expectEqual(attribute == null, view.indexOfStatic(class_name) == null);
}

test "an animated class is what the classes read, and the class attribute comes, goes and moves beside it" {
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    const animated = try attribute_values.intern(&scope, "an animated class");
    const other = try attribute_values.intern(&scope, "another");
    var data = ElementData.init();
    defer data.deinit(&scope);

    // An element with no attribute has its class nowhere else.
    try data.animateClass(&scope, null);
    try std.testing.expect(data.attrs == null);
    try data.animateClass(&scope, animated);
    try expectClasses(&scope, &data, true, "an animated class", null);
    try data.animateClass(&scope, .empty);
    try expectClasses(&scope, &data, true, "", null);
    try data.animateClass(&scope, other);
    try data.animateClass(&scope, other);
    try std.testing.expectEqual(@as(u32, 2), testValueReferences(&scope, "another"));
    try std.testing.expectEqual(@as(u32, 1), testValueReferences(&scope, "an animated class"));

    // The attribute comes, among others, and its position is another each time.
    for (0..260) |i| {
        var buffer: [16]u8 = undefined;
        try testAppend(&scope, &data, null, null, try std.fmt.bufPrint(&buffer, "a{d}", .{i}), "");
    }
    try testAppend(&scope, &data, null, null, "class", "own");
    try testAppend(&scope, &data, null, null, "id", "i");
    try expectClasses(&scope, &data, true, "another", "own");
    // A copy has the attributes, and no animation.
    {
        var copy = ElementData.init();
        defer copy.deinit(&scope);
        try copy.shareFrom(&scope, &data);
        try expectClasses(&scope, &copy, false, "own", "own");
        try std.testing.expectEqualStrings("i", copy.view(&scope).idValue());
        try std.testing.expect(!data.attrs.?.isShared());
    }
    for (0..10) |_| testRemoveAt(&scope, &data, 0);
    try expectClasses(&scope, &data, true, "another", "own");
    try std.testing.expectEqualStrings("i", data.view(&scope).idValue());
    // The animation ends: the attribute's position is known again, exact now.
    try data.animateClass(&scope, null);
    try expectClasses(&scope, &data, false, "own", "own");
    try std.testing.expectEqual(@as(u8, 250), data.attrs.?.class_index);
    try std.testing.expectEqual(@as(u32, 1), testValueReferences(&scope, "another"));

    // The list stays while the animation does, and goes with it.
    try data.animateClass(&scope, animated);
    while (data.getAttributeCount() != 0) testRemoveAt(&scope, &data, 0);
    try expectClasses(&scope, &data, true, "an animated class", null);
    try testAppend(&scope, &data, null, null, "class", "again");
    try expectClasses(&scope, &data, true, "an animated class", "again");
    testRemoveAt(&scope, &data, 0);
    try data.animateClass(&scope, null);
    try std.testing.expect(data.attrs == null);

    // An element that shares its list gets one of its own; one that goes takes its class with it.
    var cache: SharingCache = .{};
    defer cache.deinit();
    var first = try testParsed(&scope, &cache, &.{"class"}, &.{"row"});
    var second = try testParsed(&scope, &cache, &.{"class"}, &.{"row"});
    defer second.deinit(&scope);
    try first.animateClass(&scope, animated);
    try expectClasses(&scope, &first, true, "an animated class", "row");
    try expectClasses(&scope, &second, false, "row", "row");
    first.deinit(&scope);
    try std.testing.expectEqual(@as(u32, 1), testValueReferences(&scope, "an animated class"));
    attribute_values.release(&scope, animated);
    attribute_values.release(&scope, other);
}

fn testAnimatedClassUnderFailure(allocator: std.mem.Allocator) !void {
    var scope = runtime.BrowserScope.init(allocator);
    defer scope.deinit();
    const animated = try attribute_values.intern(&scope, "animated");
    defer attribute_values.release(&scope, animated);
    var data = ElementData.init();
    defer data.deinit(&scope);
    try data.animateClass(&scope, animated);
    var copy = ElementData.init();
    defer copy.deinit(&scope);
    try testAppend(&scope, &data, null, null, "class", "own");
    try copy.shareFrom(&scope, &data);
}

test "an animated class that gets no memory leaves nothing behind" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, testAnimatedClassUnderFailure, .{});
}

test "without an installed implementation no node has element data or rare data" {
    const override = implementation.overrideForTest(null);
    defer override.restore();
    // Never dereferenced: with no implementation the calls do not reach it.
    var element: runtime.Instance = undefined;
    try std.testing.expect(of(&element) == null);
    try std.testing.expect(rareHolderOf(&element) == null);
    try std.testing.expect(node_rare_data.access(&element) == null);
    try std.testing.expect(node_rare_data.of(&element).isEmpty());
}
