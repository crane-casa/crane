//! An element made the way the document's last one of its tag was (GitHub #650, lane node650).
//!
//! DOM "create an element", for a name HTML defines, in an HTML document, with no options, gives the same element each
//! time; so it does for a name of SVG's or MathML's with no prefix, in any document, for what `createElementNS` is asked (lane
//! bind621, GitHub #926). The interface, the name record, the custom element state "uncustomized", where the registry is, the node
//! document: each is the tag's or the document's. Every other word of a new element is what its type's construction
//! writes. Crane looked each of them up again for every element - 1,543 instructions of `document.createElement('div')`,
//! of which the element's storage took 126.
//!
//! So a document keeps the State of the first element of a tag as its steps left it, and the next one is a block and a
//! copy of those bytes. Two things are its own: the word that names its Instance, and its place in three figures - its
//! document's nodes and detached trees, its Browser's nodes and bytes.
//!
//! WHICH elements: two questions, and an element with a "no" to either is made by the steps each time.
//! - THE TYPE, when Crane is compiled (`nullsOf`): every field of every level of its State is plain data - a truth, a
//!   small number, a name of one of a list - or a pointer that is null in a new element. What is neither is named here,
//!   with what a copy of it is (`named`): the owner is written anew, the node document is the one that prepared the State,
//!   the name record is one static record for every element of the name. A field that is none of these - an address kept as
//!   a number, a generation, a list, a slice - makes its type one that is never prepared.
//! - THE ELEMENT, when it is made (plain_teardown.isAsMade): those pointers are null, and nothing of it is anywhere but in
//!   its State. A template has its contents from the start, a control its value.
//!
//! WHERE the next one is written: into the block of a dead one of the same interface, when the document has any that
//! waited long enough (runtime.DeadStorage). The lone elements a collection found dead leave their storage with their
//! document at the safe point that frees them (`openStorage`, plain_teardown.Slice.freeLone, `closeStorage`), up to as many
//! as it made since the one before. A page that draws a list again for every message makes as many as it drops, and the heap
//! is asked for none.
//!
//! A CUSTOM ELEMENT (lane bind621, GitHub #951) of an autonomous definition is made so too, from what the HTML element
//! constructors' step 9 left (`construct`, `learnConstructed`): its State names its definition and the interned record of its
//! name, and each copy counts itself in both. The class that a script wrote runs around that, as it does for the first
//! (html custom_elements/construction.zig), so what is prepared is what super() gives, before the class has seen it.
//!
//! A NAME THAT NOBODY HAS DEFINED (GitHub #1104), the host of a component of a framework that has no use for custom elements (`<app-item>`), or a
//! word of the page's own (`<foo>`), is made so from the second one on that is there at once (`learnNamed`, `makeNamed`): each copy counts in
//! the interned record of its name, which says when a definition has that name (element_name.ElementName.defined). From there on
//! the steps make it.
//!
//! A FRAGMENT (GitHub #963) has no name, and is made so too, from the document's last one that `createDocumentFragment` made by its
//! steps (`makeFragment`, `learnFragment`). A page makes one for each list it puts in. So is a TEXT or a COMMENT (GitHub #1075), with
//! no data, which its maker gives it (`makeLeaf`, `learnLeaf`): most of what a page makes is texts. And so is an ATTRIBUTE (GitHub #1061),
//! whose name each has for itself: a number, which is written into the copy (`makeAttribute`, `learnAttribute`; dom.attr_nodes.make).
//!
//! WHEN it ends: with the document; when the document's custom element registry changes, which moves where a new element's
//! registry is (`forget`); and with every other document's of its Browser when the event loop is idle or the system is
//! short of memory (`forgetAll`; the storage at the first idle turn, `letGoOfStorage`, or when nobody used it for several
//! collections, runtime.DeadStorage.Busy.collectionOver). Nothing else a prepared State says can change while the
//! document stands. A document has one for each name of the three namespaces it made an element of, at most.
//!
//! The browsers run the constructors: Blink's Document::CreateElementForBinding finds the tag's factory by the address of
//! its AtomicString and calls MakeGarbageCollected<HTMLDivElement>, whose constructor chain is inlined (core/dom/
//! document.cc, html_element_factory.cc); WebKit's HTMLElementFactory and Gecko's NS_NewHTMLElement table do the same with
//! allocations of their own. A Crane element's chain has its Zig State levels, a slab slot and a stamp to write beside, and
//! no constructor is inlined into the call: a copy of the result costs less than any of them, and cannot disagree with
//! the steps it is a result of. V8 makes the element's wrapper so too, from its realm's prepared object
//! (engines/v8/plain_node_wrap.zig).
//!
//! A DEBUG BUILD asks of every element made here what the steps would have found (`audit`).

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const hot = invariant.hot;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const character_data = @import("character_data.zig");
const attribute_names = @import("attribute_names.zig");
const custom_elements = @import("custom_elements.zig");
const inspector_probes = @import("inspector_probes.zig");
const instance_bridge = @import("instance_bridge.zig");
const CallText = @import("call_text.zig").CallText;
const ElementData = @import("element_data.zig").ElementData;
const element_name = @import("element_name.zig");
const node_base = @import("node_base.zig");
const plain_teardown = @import("plain_teardown.zig");
const refcount = @import("refcount.zig");
const SlotState = @import("slot_helpers.zig").SlotState;
const NodeBase = node_base.NodeBase;

/// A document's prepared elements: a field of its state (document_state.InternalState), made with the first.
pub const PreparedElements = struct {
    allocator: std.mem.Allocator,
    scope: *runtime.BrowserScope,
    bridge: *instance_bridge.Bridge,
    counts: *refcount.DocumentCounts,
    /// The document's.
    realm: runtime.Context,
    /// By the tag's place among HTML's tag names (html_core.tag_name_intern.html_tag_names): null for one the document
    /// made no element of, or whose elements are more than their State. Empty before the first (`slotOf`).
    of_tag: []?*const Prepared = &.{},
    /// The same by the place among SVG's names and then MathML's (`Place`).
    others: []?*const Prepared = &.{},
    /// Those of custom element definitions, in no order. A definition and a text say which is theirs, with this document's stamp
    /// beside it (Definition.prepared_stamp, CallText.found_stamp): 0 before the first.
    constructed: std.ArrayListUnmanaged(*Constructed) = .empty,
    /// The place of the one that a construct call asked for last by its class (`definitionConstructedBy`).
    constructed_last: usize = 0,
    /// Those of the names that no table has and nobody defined, by the name. A text says which is its own with `names_stamp` beside it
    /// (CallText.found_stamp): 0 before the first.
    own_names: std.StringArrayHashMapUnmanaged(OwnName) = .empty,
    names_stamp: u64 = 0,
    /// What its fragments, its texts and its comments are made from (`makeFragment`, `makeLeaf`); each null before the first.
    fragment: ?*const Prepared = null,
    text: ?*const Prepared = null,
    comment: ?*const Prepared = null,
    /// What its attributes are made from (`makeAttribute`); null before the first.
    attribute: ?*const Prepared = null,
    stamp: u64 = 0,
    /// The storage of dead nodes, one for each interface the document prepared elements of, or made copies of
    /// (`storageForCopies`). OWNED.
    storage: ?*Storage = null,
    /// Those asked for last, by their interface (`recentOf`).
    recent: [recent_storages]?*Storage = @splat(null),
    /// The document's field that names this one, and its place among its Browser's (instance_bridge.Bridge.prepared).
    field: *?*PreparedElements,
    next: ?*PreparedElements = null,
    previous: ?*PreparedElements = null,

    fn create(document: *runtime.Instance, field: *?*PreparedElements) ?*PreparedElements {
        const allocator = document.ctx.allocator;
        const scope = runtime.BrowserScope.ofInstance(document);
        const elements = allocator.create(PreparedElements) catch return null;
        // The document is a node of the Browser, and counted: both are there.
        const bridge = scope.existingTable(.node_bases, instance_bridge.Bridge).?;
        elements.* = .{
            .allocator = allocator,
            .scope = scope,
            .bridge = bridge,
            .counts = refcount.documentCounts(document).?,
            .realm = document.ctx,
            .field = field,
            .next = bridge.prepared,
        };
        if (bridge.prepared) |first| first.previous = elements;
        bridge.prepared = elements;
        field.* = elements;
        return elements;
    }

    pub fn destroy(self: *PreparedElements) void {
        self.field.* = null;
        if (self.next) |next| next.previous = self.previous;
        if (self.previous) |previous| previous.next = self.next else self.bridge.prepared = self.next;
        for ([_][]?*const Prepared{ self.of_tag, self.others }) |list| {
            for (list) |prepared| if (prepared) |one| one.destroy(self.allocator, one);
            self.allocator.free(list);
        }
        for ([_]?*const Prepared{ self.fragment, self.text, self.comment, self.attribute }) |kept| if (kept) |prepared| prepared.destroy(self.allocator, prepared);
        for (self.constructed.items) |one| one.destroy(self);
        self.constructed.deinit(self.allocator);
        self.forgetNames();
        self.own_names.deinit(self.allocator);
        while (self.storage) |storage| {
            self.storage = storage.next;
            storage.dead.letGo();
            self.allocator.destroy(storage);
        }
        self.allocator.destroy(self);
    }

    /// Every name of the page's own: the next element of each is made by the steps.
    fn forgetNames(self: *PreparedElements) void {
        for (self.own_names.values()) |one| one.destroy(self);
        self.own_names.clearRetainingCapacity();
        self.names_stamp = 0;
    }

    /// The storage of the interface whose vtable is `vtable`, or null when the document has none for it. A page's next node
    /// is, as a rule, of one of the few interfaces its last ones were.
    pub fn storageOf(self: *PreparedElements, vtable: *const runtime.VTable) callconv(hot) ?*runtime.DeadStorage {
        // The seventeen interfaces most of a page's nodes are of have a place each.
        const recent = &self.recent[(vtable.interface_key *% 0x51BC758F) >> 16 & (recent_storages - 1)];
        if (recent.*) |storage| if (storage.dead.vtable == vtable) return &storage.dead;
        return self.findStorage(vtable, recent);
    }

    const recent_storages = 64;

    noinline fn findStorage(self: *PreparedElements, vtable: *const runtime.VTable, recent: *?*Storage) ?*runtime.DeadStorage {
        var at = self.storage;
        while (at) |storage| : (at = storage.next) if (storage.dead.vtable == vtable) {
            recent.* = storage;
            return &storage.dead;
        };
        return null;
    }

    fn makeStorage(self: *PreparedElements, vtable: *const runtime.VTable) ?*runtime.DeadStorage {
        if (self.storageOf(vtable)) |dead| return dead;
        const storage = self.allocator.create(Storage) catch return null;
        storage.* = .{ .dead = .init(self.allocator, &self.scope.slab, vtable), .next = self.storage };
        storage.dead.busy = &self.bridge.dead.nodes;
        self.storage = storage;
        return &storage.dead;
    }
};

const Storage = struct {
    dead: runtime.DeadStorage,
    next: ?*Storage,
};

/// What the elements of one tag are made from: a field of a `Like(Interface).Image`, which has the State beside it.
pub const Prepared = struct {
    /// The State of an element as "create an element" left it, naming no Instance: its first byte, and how many there are.
    state: *const anyopaque,
    state_bytes: usize,
    /// `another` for the interface: called for the elements whose State is not as large as most are (`make`).
    copy: *const fn (prepared: *const Prepared, elements: *const PreparedElements, document: *const NodeBase) ?*NodeBase,
    /// An Instance of the interface in storage of the heap's, its State zero; null without memory.
    fresh: *const fn (slab: *runtime.SlabAllocator) ?*runtime.Instance,
    destroy: *const fn (allocator: std.mem.Allocator, prepared: *const Prepared) void,
    /// Where dead ones of its interface leave their storage: the document's (PreparedElements.storage). Null for an inert document's
    /// fragments, texts and comments, which the document that keeps its nodes' has (`keeperOf`, asked each time: it may be gone).
    storage: ?*runtime.DeadStorage,
    vtable: *const runtime.VTable,
    /// What one's block is in its Browser's figure of the DOM's bytes (instance_bridge.registerMade).
    bytes: usize,
};

/// A field a compile-time look at a State would refuse, with what a copy of a new element's is.
const Named = struct {
    Owner: type,
    field: []const u8,
    /// A pointer that is null in a new element; else the same word for every element made from the prepared State, or one
    /// written when it is made.
    null_when_new: bool = false,
};

const named = [_]Named{
    // The element's own: written when it is made.
    .{ .Owner = NodeBase, .field = "owner" },
    // Its node document and that document's generation: the document that keeps the prepared State.
    .{ .Owner = NodeBase, .field = "document_word" },
    .{ .Owner = NodeBase, .field = "document_generation" },
    // An element's first child; a leaf's own word is no element's.
    .{ .Owner = NodeBase, .field = "child_or_leaf", .null_when_new = true },
    // The name's one static record (isAsMade asks that it is static: an interned one counts its elements).
    .{ .Owner = ElementData, .field = "name" },
    // A slot's own state, which is there from the start: its Browser's allocator, its lists, which are empty while they own nothing (isAsMade asks
    // the word that says so), and no slot after it.
    .{ .Owner = SlotState, .field = "satellite" },
    .{ .Owner = SlotState, .field = "assigned_nodes" },
    .{ .Owner = SlotState, .field = "manually_assigned_nodes" },
    .{ .Owner = SlotState, .field = "next_first" },
};

/// Where a State keeps the pointers that are null in a new element, in bytes from its start; null when a field of it is
/// nothing this look knows. `at` is where `State`, a level of the chain, is in the whole (runtime.FlattenedState).
fn nullsOf(comptime State: type, comptime at: usize) ?[]const u16 {
    comptime {
        @setEvalBranchQuota(1_000_000);
        var nulls: []const u16 = &.{};
        for (@typeInfo(State).@"struct".field_names) |name| {
            const Field = @FieldType(State, name);
            if (Field == void) continue;
            const place = at + @offsetOf(State, name);
            // An impl's state that is made on first use: its live bit is clear in a new element (isAsMade), and its bytes
            // are as the heap gave them, zero.
            if (std.mem.eql(u8, name, "_embedded") and madeLater(Field)) continue;
            const found = if (std.mem.eql(u8, name, "base")) nullsOf(Field, place) else nullsIn(State, name, Field, place);
            nulls = nulls ++ (found orelse return null);
        }
        return nulls;
    }
}

/// `nullsOf` for `Owner`'s field `name`, of the type `Field`, `at` bytes into the State.
fn nullsIn(comptime Owner: type, comptime name: []const u8, comptime Field: type, comptime at: usize) ?[]const u16 {
    comptime {
        const none: []const u16 = &.{};
        const here: []const u16 = &.{at};
        for (named) |one| if (one.Owner == Owner and std.mem.eql(u8, one.field, name)) return if (one.null_when_new) here else none;
        return switch (@typeInfo(Field)) {
            .void, .bool, .@"enum" => none,
            // A wider number may be an address, an identity or a generation - and that of an object which the pointer beside it
            // names is 0 until there is one: the object of a [SameObject] attribute, the template whose contents a fragment is.
            .int => |int| if (int.bits <= 32) none else if (isGenerationOfNeighbour(Owner, name)) here else null,
            .optional => |optional| switch (@typeInfo(optional.child)) {
                .pointer => |pointer| if (pointer.size == .slice) null else here,
                else => null,
            },
            .@"struct" => |info| fields: {
                if (info.layout == .@"packed") break :fields if (@bitSizeOf(Field) <= 32) none else null;
                var nulls: []const u16 = &.{};
                for (info.field_names) |inner| {
                    const Inner = @FieldType(Field, inner);
                    if (Inner == void) continue;
                    nulls = nulls ++ (nullsIn(Field, inner, Inner, at + @offsetOf(Field, inner)) orelse break :fields null);
                }
                break :fields nulls;
            },
            else => null,
        };
    }
}

/// Whether `name`, a field of `Owner`'s, is `<field>_generation` beside an optional pointer `<field>`.
fn isGenerationOfNeighbour(comptime Owner: type, comptime name: []const u8) bool {
    comptime {
        const ending = "_generation";
        if (!std.mem.endsWith(u8, name, ending)) return false;
        const neighbour = name[0 .. name.len - ending.len];
        return @hasField(Owner, neighbour) and @typeInfo(@FieldType(Owner, neighbour)) == .optional;
    }
}

/// Whether an impl's state is made on first use only (plain_teardown.Level.nothing_until_made).
fn madeLater(comptime State: type) bool {
    comptime {
        // hasdecl: an impl's state kept in its interface's State (runtime.OwnState); one made on first use declares `plain_teardown` (plain_teardown.Level)
        if (@typeInfo(State) != .@"struct" or !@hasDecl(State, "plain_teardown")) return false;
        return State.plain_teardown.madeLater();
    }
}

/// Whether a document prepares elements of `Interface`: its teardown has nothing of its own to end, and every field of
/// its State is one a copy can be made of. Of four kinds a document has one element, and a frame's first document is made
/// of three of them by the browser: the next is asked for by nobody.
pub fn prepares(comptime Interface: type) bool {
    inline for (.{ interfaces.HTMLHtmlElement, interfaces.HTMLHeadElement, interfaces.HTMLBodyElement, interfaces.HTMLTitleElement }) |One| {
        if (Interface == One) return false;
    }
    return comptime Interface.vtable.plain_teardown != null and nullsOf(Interface.State, 0) != null;
}

fn allNull(state: *const anyopaque, places: []const u16) bool {
    for (places) |at| {
        const word: *const usize = @ptrFromInt(@intFromPtr(state) + at);
        if (word.* != 0) return false;
    }
    return true;
}

fn Like(comptime Interface: type) type {
    const State = Interface.State;
    return struct {
        const Image = struct {
            prepared: Prepared,
            state: State,
        };

        fn keep(elements: *PreparedElements, element: *const runtime.Instance) ?*const Prepared {
            return keepWith(elements, elements.makeStorage(&Interface.vtable) orelse return null, element);
        }

        fn keepWith(elements: *PreparedElements, storage: ?*runtime.DeadStorage, element: *const runtime.Instance) ?*const Prepared {
            const image = elements.allocator.create(Image) catch return null;
            fill(image, storage, element);
            return &image.prepared;
        }

        fn fill(image: *Image, storage: ?*runtime.DeadStorage, element: *const runtime.Instance) void {
            image.* = .{
                .prepared = .{
                    .state = &image.state,
                    .state_bytes = @sizeOf(State),
                    .copy = &copy,
                    .fresh = &fresh,
                    .destroy = &destroy,
                    .storage = storage,
                    .vtable = &Interface.vtable,
                    .bytes = instance_bridge.bytesOfState(@sizeOf(State), @alignOf(State)),
                },
                .state = @as(*const State, @ptrCast(@alignCast(element.state))).*,
            };
            node_base.ofState(&image.state).setOwnerInstance(null);
        }

        fn destroy(allocator: std.mem.Allocator, prepared: *const Prepared) void {
            const image: *const Image = @alignCast(@fieldParentPtr("prepared", prepared));
            allocator.destroy(image);
        }

        fn copy(prepared: *const Prepared, elements: *const PreparedElements, document: *const NodeBase) ?*NodeBase {
            return another(State, prepared, elements, document);
        }

        fn fresh(slab: *runtime.SlabAllocator) ?*runtime.Instance {
            return slab.allocWithState(&Interface.vtable, State) catch null;
        }
    };
}

/// THE COPY ALONE: another element with the State kept, its own word for its Instance, in `document`, the live Document that
/// keeps it. As "create an element" leaves it: the root of a detached tree, held by its creator's reference - and in no
/// figure yet, which is the caller's to do, once for as many as it makes (`make`). Null without memory. `State` is the
/// interface's, or another of its size: it is copied as bytes, and a node's NodeBase is at one place in every State.
inline fn another(comptime State: type, prepared: *const Prepared, elements: *const PreparedElements, document: *const NodeBase) ?*NodeBase {
    return anotherIn(State, prepared, elements, document, null);
}

/// `another` for one who knows whose storage it is written into, `keeper`'s (`keeperOf`).
inline fn anotherIn(comptime State: type, prepared: *const Prepared, elements: *const PreparedElements, document: *const NodeBase, keeper: ?*const NodeBase) ?*NodeBase {
    const storage = prepared.storage orelse storageForCopies(keeper orelse keeperOf(document), prepared.vtable) orelse return null;
    const instance = storage.take(State) orelse prepared.fresh(storage.slab) orelse return null;
    instance.ctx = elements.realm;
    const Bytes = [@sizeOf(State)]u8;
    @as(*Bytes, @ptrCast(instance.state)).* = @as(*const Bytes, @ptrCast(prepared.state)).*;
    const node = node_base.ofState(instance.state);
    node.setOwnerInstance(instance);
    if (comptime builtin.mode == .debug) {
        if (node.node_type == NodeBase.ATTRIBUTE_NODE) auditAttribute(node, document) else if (node.node_type != NodeBase.ELEMENT_NODE) auditNameless(node, document) else if (node.rare.loneDefinition() == null) audit(node, document);
    }
    return node;
}

/// The State of most elements a page makes: a div, a span, a p, an li, a section. Theirs is copied in line.
const MostStates = interfaces.HTMLDivElement.State;

const DocumentState = @FieldType(interfaces.Document.State, "_embedded");

/// The state of `document`, a live Document's node: both are in its State block (as its counts are:
/// refcount.countsOfDocumentNode).
fn stateOf(document: *const NodeBase) callconv(hot) *DocumentState {
    if (comptime builtin.mode == .debug) invariant.assert(document.node_type == NodeBase.DOCUMENT_NODE, @src());
    return @ptrFromInt(@intFromPtr(document) + comptime (@offsetOf(interfaces.Document.State, "_embedded") - node_base.offset_in_state));
}

/// Its prepared elements' field.
fn fieldOf(document: *const NodeBase) callconv(hot) *?*PreparedElements {
    return &stateOf(document).prepared_elements;
}

/// What `document`, a live Document's node, has prepared, or null: it made no element for script since it last let go, or a
/// DevTools agent of its Browser records each new node (inspector_probes.recordsNewNodes).
pub inline fn of(document: *const NodeBase) ?*const PreparedElements {
    const elements = fieldOf(document).* orelse return null;
    // The document's Instance is asked for only where there is an agent to ask.
    return if (inspector_probes.active() and inspector_probes.recordsNewNodes(document.instance())) null else elements;
}

/// The tag `name` is, or null when it is none of HTML's tag names, exactly as written.
pub inline fn tagOf(name: *CallText) ?CallText.HtmlTag {
    return @fromBackingInt(name.tagOf(.html, names.htmlTagPlace) orelse return null);
}

const names = @import("html_core").tag_name_intern;
const namespaces = @import("infra").namespaces;

/// The name of an element that a document prepares: its place in HTML's tag names, or behind them in SVG's, or behind those in
/// MathML's.
pub const Place = CallText.ElementPlace;
const svg_starts: u16 = names.html_tag_names.len;
const mathml_starts: u16 = svg_starts + names.svg_tag_names.len;
const place_count = mathml_starts + names.mathml_tag_names.len;

inline fn placeAmong(comptime namespace: CallText.Tabled, tag: u8) Place {
    return @fromBackingInt(@as(u16, tag) + switch (namespace) {
        .html => 0,
        .svg => svg_starts,
        .mathml => mathml_starts,
    });
}

/// Which of the three namespaces `uri` is, or null.
pub fn namespaceOf(uri: *const CallText) ?CallText.Tabled {
    if (uri.is(namespaces.SVG_NAMESPACE)) return .svg;
    if (uri.is(namespaces.HTML_NAMESPACE)) return .html;
    return if (uri.is(namespaces.MATHML_NAMESPACE)) .mathml else null;
}

fn tableOf(comptime namespace: CallText.Tabled) fn ([]const u8) ?u8 {
    return switch (namespace) {
        .html => names.htmlTagPlace,
        .svg => names.svgTagPlace,
        .mathml => names.mathmlTagPlace,
    };
}

/// The place of the element name `name` of `namespace`, exactly as written; null when it is none of the namespace's names: one with a prefix,
/// one of script's own, one that is not valid.
pub fn placeOf(namespace: CallText.Tabled, name: *CallText) ?Place {
    return switch (namespace) {
        inline else => |which| placeAmong(which, name.tagOf(which, tableOf(which)) orelse return null),
    };
}

/// `placeOf` of a name that is no call's.
pub fn placeIn(namespace: CallText.Tabled, name: []const u8) ?Place {
    return switch (namespace) {
        inline else => |which| placeAmong(which, tableOf(which)(name) orelse return null),
    };
}

/// What an element of the name whose place is `place` is copied from, or null when the document has made none of it, or its
/// elements are more than their State.
pub inline fn forPlace(elements: *const PreparedElements, place: u16) ?*const Prepared {
    if (place < elements.of_tag.len) return elements.of_tag[place];
    // None of HTML's names before the first element of one.
    if (place < svg_starts) return null;
    const other = place - svg_starts;
    return if (other < elements.others.len) elements.others[other] else null;
}

/// Where that is kept, its list made for its first; null without memory.
fn slotOf(elements: *PreparedElements, place: Place) ?*?*const Prepared {
    const at: usize = @backingInt(place);
    const html = at < svg_starts;
    const list = if (html) &elements.of_tag else &elements.others;
    if (list.len == 0) {
        const made = elements.allocator.alloc(?*const Prepared, if (html) svg_starts else place_count - svg_starts) catch return null;
        @memset(made, null);
        list.* = made;
    }
    return &list.*[if (html) at else at - svg_starts];
}

/// Another element of the name whose place is `place` (`Place`; a `HtmlTag` is one), as "create an element" makes it in `document`, a live
/// Document's node: the root of a detached tree, held by its creator's reference, in every figure. Null, with nothing done, when nothing is
/// prepared for it, and without memory: the steps themselves are the caller's then.
pub inline fn make(document: *const NodeBase, place: u16) ?*NodeBase {
    const elements = of(document) orelse return null;
    const prepared = forPlace(elements, place) orelse return null;
    const node = (if (prepared.state_bytes == @sizeOf(MostStates)) another(MostStates, prepared, elements, document) else prepared.copy(prepared, elements, document)) orelse return null;
    instance_bridge.registerMade(elements.bridge, elements.scope, prepared.bytes);
    refcount.detachedNodeMade(elements.counts);
    return node;
}

/// "Create an element" just made `element`, an `Interface`, in `document` for the name whose place is `place`, with no options, and
/// nothing has touched it: the next one is made like it, if its State is all there is of it. Without memory, the one after. (One of HTML's in
/// a document that is not HTML is not learned: `createElement` asks here by the tag alone.)
pub fn learn(document: *runtime.Instance, place: Place, comptime Interface: type, element: *const runtime.Instance) void {
    if (comptime !prepares(Interface)) return;
    invariant.assert(element.vtable == &Interface.vtable and @backingInt(place) < place_count, @src());
    if (!allNull(element.state, comptime nullsOf(Interface.State, 0).?) or !plain_teardown.isAsMade(node_base.ofState(element.state))) return;
    const field = fieldOf(node_base.ofState(document.state));
    const elements = field.* orelse PreparedElements.create(document, field) orelse return;
    const slot = slotOf(elements, place) orelse return;
    if (slot.* == null) slot.* = Like(Interface).keep(elements, element);
}

/// Another fragment, as `createDocumentFragment` makes it in `document`, a live Document's node: the root of a detached tree, held by its
/// creator's reference, in every figure. Null, with nothing done, before the document's first (`learnFragment`), and without memory.
///
/// For who gives it its wrapper before script goes on: it is counted as one that is as young (instance_bridge.registerMade).
pub inline fn makeFragment(document: *const NodeBase) ?*NodeBase {
    const elements = of(document) orelse return null;
    const prepared = elements.fragment orelse return null;
    const node = another(interfaces.DocumentFragment.State, prepared, elements, document) orelse return null;
    instance_bridge.registerMade(elements.bridge, elements.scope, prepared.bytes);
    refcount.detachedNodeMade(elements.counts);
    return node;
}

/// Another Text or Comment, an `Interface`, as `createTextNode` and `createComment` make it in `document`, but with no data yet
/// (dom.character_data setNewLeafData): as `makeFragment` in all else.
pub inline fn makeLeaf(comptime Interface: type, document: *const NodeBase) ?*NodeBase {
    const elements = of(document) orelse return null;
    const prepared = @field(elements, leafField(Interface)) orelse return null;
    const node = another(Interface.State, prepared, elements, document) orelse return null;
    instance_bridge.registerMade(elements.bridge, elements.scope, prepared.bytes);
    refcount.detachedNodeMade(elements.counts);
    return node;
}

/// `makeLeaf` for one that gets its place at once (refcount.linkCopy), and is none of `document`'s detached trees.
pub inline fn makeLeafUnder(comptime Interface: type, document: *const NodeBase) ?*NodeBase {
    const elements = of(document) orelse return null;
    const prepared = @field(elements, leafField(Interface)) orelse return null;
    const node = another(Interface.State, prepared, elements, document) orelse return null;
    node.rc_flags.foreign = false;
    instance_bridge.registerCopies(elements.bridge, elements.scope, 1, prepared.bytes);
    refcount.copiesMade(elements.counts, 1);
    return node;
}

/// The field of `PreparedElements` that is for the leaves of `Interface`.
fn leafField(comptime Interface: type) []const u8 {
    return switch (Interface) {
        interfaces.Text => "text",
        interfaces.Comment => "comment",
        else => @compileError("a document prepares no " ++ @typeName(Interface)),
    };
}

/// `makeFragment` in the inert document of templates' contents that `document`, a live Document's node, has (HTML 4.12.3 "appropriate
/// template contents owner document"), for a template's contents: it gets its place at once (refcount.hostAttached), and is none of that
/// document's detached trees. Null, with nothing done, before the inert document is made and has made its first, and without memory.
pub fn makeContents(document: *const NodeBase) ?*NodeBase {
    const inert = inertOf(document) orelse return null;
    const elements = of(inert) orelse return null;
    const prepared = elements.fragment orelse return null;
    // Its storage is with the document that had the inert one made, a live one: this.
    const node = anotherIn(interfaces.DocumentFragment.State, prepared, elements, inert, if (inert == document) null else document) orelse return null;
    if (comptime builtin.mode == .debug) invariant.assert(inert == document or keeperOf(inert) == document, @src());
    node.rc_flags.foreign = false;
    instance_bridge.registerCopies(elements.bridge, elements.scope, 1, prepared.bytes);
    refcount.copiesMade(elements.counts, 1);
    return node;
}

fn inertOf(document: *const NodeBase) ?*const NodeBase {
    const state = stateOf(document);
    if (state.is_template_owner_document) return document;
    const rare = state.rare orelse return null;
    const inert = rare.template_owner_document orelse return null;
    return if (runtime.SlabAllocator.generationOf(inert) == rare.template_owner_generation) node_base.ofState(inert.state) else null;
}

/// `createDocumentFragment` just made `fragment` in `document`, by its steps, and nothing has touched it: the next one is made like it.
/// Without memory, the one after.
pub fn learnFragment(document: *const NodeBase, fragment: *const NodeBase) void {
    const State = interfaces.DocumentFragment.State;
    const instance = fragment.instance();
    invariant.assert(instance.vtable == &interfaces.DocumentFragment.vtable, @src());
    if (!allNull(instance.state, comptime nullsOf(State, 0).?) or !plain_teardown.isNewFragment(fragment)) return;
    const field = fieldOf(document);
    const elements = field.* orelse PreparedElements.create(document.instance(), field) orelse return;
    if (elements.fragment != null) return;
    const Fragment = Like(interfaces.DocumentFragment);
    elements.fragment = if (keeperOf(document) == document) Fragment.keep(elements, instance) else Fragment.keepWith(elements, null, instance);
}

/// `createTextNode` or `createComment` just made `leaf`, an `Interface`, in `document`, by its steps, and nothing has touched it: the next
/// one is made like it, but for its data. Without memory, the one after.
pub fn learnLeaf(comptime Interface: type, document: *const NodeBase, leaf: *const NodeBase) void {
    const State = Interface.State;
    const instance = leaf.instance();
    invariant.assert(instance.vtable == &Interface.vtable, @src());
    if (!plain_teardown.isNewLeaf(leaf)) return;
    const field = fieldOf(document);
    const elements = field.* orelse PreparedElements.create(document.instance(), field) orelse return;
    const kept = &@field(elements, leafField(Interface));
    if (kept.* != null) return;
    const Leaf = Like(Interface);
    const prepared = (if (keeperOf(document) == document) Leaf.keep(elements, instance) else Leaf.keepWith(elements, null, instance)) orelse return;
    // The first one's data is its own, and so is the block it may have.
    character_data.Data.ofLeaf(node_base.ofState(prepared.state)).reset();
    invariant.assert(allNull(prepared.state, comptime nullsOf(State, 0).?), @src());
    kept.* = prepared;
}

/// `learnLeaf` of one that was made for a place, and is none of the document's detached trees (`makeLeafUnder`).
pub fn learnLeafUnder(comptime Interface: type, document: *const NodeBase, leaf: *NodeBase) void {
    // As it would be alone, which is what the next one is made from.
    leaf.rc_flags.foreign = true;
    defer leaf.rc_flags.foreign = false;
    learnLeaf(Interface, document, leaf);
}

// ============================================================================
// Names that nobody has defined
// ============================================================================

/// What the elements of a name with no static record are made from: an HTMLElement that is "undefined", or an HTMLUnknownElement.
const OwnName = struct {
    prepared: *const Prepared,
    /// The record of the name, in which the State kept counts as each copy does. RETAINED.
    name: *const element_name.ElementName,

    fn destroy(self: OwnName, elements: *PreparedElements) void {
        self.prepared.destroy(elements.allocator, self.prepared);
        element_name.release(elements.scope, self.name);
    }
};

/// The most names a document has one for: 300 bytes each. A page that makes a new name each time begins again there.
const most_names = 256;

/// Another element as `document.createElement(name)` makes it in `document`, a live Document's node, for a name of the page's own that
/// it made one of, and that no custom element definition has: the root of a detached tree, held by its creator's reference, in every
/// figure. Null, with nothing done, for any other name, and without memory: the steps themselves are the caller's then.
pub inline fn makeNamed(document: *const NodeBase, name: *CallText) ?*NodeBase {
    const elements = of(document) orelse return null;
    if (elements.names_stamp == 0) return null;
    if (name.found_stamp != elements.names_stamp and !findNamed(elements, name)) return null;
    return makeNamedAt(elements, document, name.found.place);
}

/// `makeNamed` for a name that is no call's text.
pub fn makeNamedAs(document: *const NodeBase, name: []const u8) ?*NodeBase {
    const elements = of(document) orelse return null;
    return makeNamedAt(elements, document, elements.own_names.getIndex(name) orelse return null);
}

inline fn makeNamedAt(elements: *const PreparedElements, document: *const NodeBase, place: usize) ?*NodeBase {
    const one = elements.own_names.values()[place];
    if (one.name.defined) return null;
    const node = one.prepared.copy(one.prepared, elements, document) orelse return null;
    element_name.retain(one.name);
    instance_bridge.registerMade(elements.bridge, elements.scope, one.prepared.bytes);
    refcount.detachedNodeMade(elements.counts);
    return node;
}

noinline fn findNamed(elements: *const PreparedElements, name: *CallText) bool {
    const place = elements.own_names.getIndex(name.bytes()) orelse return false;
    name.found_stamp = elements.names_stamp;
    name.found = .{ .place = place };
    return true;
}

/// `createElement` just made `element` in `document`, a live one, with no options, and nobody has seen it. Where its name is the page's own and
/// nobody has defined it, and there is another element of it, the next one is made like this one, if its State is all there is of it.
/// Without memory, the one after. (The first of a name leaves nothing: a page may make one of each.)
pub fn learnNamed(document: *runtime.Instance, element: *const runtime.Instance) void {
    inline for (.{ interfaces.HTMLElement, interfaces.HTMLUnknownElement }) |Interface| {
        comptime std.debug.assert(prepares(Interface));
        if (element.vtable == &Interface.vtable) return learnNamedOf(Interface, document, element);
    }
}

fn learnNamedOf(comptime Interface: type, document: *runtime.Instance, element: *const runtime.Instance) void {
    const document_node = node_base.ofState(document.state);
    const node = node_base.ofState(element.state);
    if (stateOf(document_node).doc_type != .html or node.element.registry_place == .rare or !plain_teardown.isAsNamed(node)) return;
    const name = @import("element_data.zig").ofElement(node).name;
    if (!name.isHtml() or name.prefix != null or name.defined or name.references < 2) return;
    if (!allNull(element.state, comptime nullsOf(Interface.State, 0).?)) return;

    const field = fieldOf(document_node);
    const elements = field.* orelse PreparedElements.create(document, field) orelse return;
    if (elements.own_names.contains(name.local_name)) return;
    if (elements.own_names.count() == most_names) elements.forgetNames();
    elements.own_names.ensureUnusedCapacity(elements.allocator, 1) catch return;
    if (elements.names_stamp == 0) {
        const last = @import("agent_hosts.zig").stampsOf(document.ctx) orelse return;
        last.* += 1;
        elements.names_stamp = last.*;
    }
    const prepared = Like(Interface).keep(elements, element) orelse return;
    element_name.retain(name);
    elements.own_names.putAssumeCapacityNoClobber(name.local_name, .{ .prepared = prepared, .name = name });
}

/// Where an Attr's State keeps its name.
inline fn attributeName(node: *const NodeBase) *attribute_names.NameId {
    const plain: *const plain_teardown.Plain = comptime @ptrCast(@alignCast(interfaces.Attr.vtable.plain_teardown.?));
    return (comptime plain.content.attribute).nameOf(node);
}

/// Another attribute, as `createAttribute` makes it in `document`, a live Document's node: the root of a detached tree, held by its creator's
/// reference, in every figure, its value empty and no element's. The caller's reference on `name` is its own from here. Null, with nothing
/// done, before the document's first (`learnAttribute`), and without memory.
///
/// Counted as a fragment is (`makeFragment`).
pub inline fn makeAttribute(document: *const NodeBase, name: attribute_names.NameId) ?*NodeBase {
    const elements = of(document) orelse return null;
    const prepared = elements.attribute orelse return null;
    const node = another(interfaces.Attr.State, prepared, elements, document) orelse return null;
    attributeName(node).* = name;
    instance_bridge.registerCopies(elements.bridge, elements.scope, 1, prepared.bytes);
    refcount.detachedNodeMade(elements.counts);
    return node;
}

/// `createAttribute` just made `attribute` in `document`, by its steps, and nothing has touched it: the next one is made like it, with a name
/// of its own. Without memory, the one after.
pub fn learnAttribute(document: *const NodeBase, attribute: *const NodeBase) void {
    const State = interfaces.Attr.State;
    const instance = attribute.instance();
    invariant.assert(instance.vtable == &interfaces.Attr.vtable, @src());
    if (!allNull(instance.state, comptime nullsOf(State, 0).?) or !plain_teardown.isNewAttribute(attribute)) return;
    const field = fieldOf(document);
    const elements = field.* orelse PreparedElements.create(document.instance(), field) orelse return;
    if (elements.attribute != null) return;
    const prepared = Like(interfaces.Attr).keep(elements, instance) orelse return;
    // The State kept is no attribute: it counts in no name.
    attributeName(node_base.ofState(@constCast(prepared.state))).* = attribute_names.uncounted;
    elements.attribute = prepared;
}

// ============================================================================
// Custom elements
// ============================================================================

/// What the elements of one autonomous custom element definition are made from: an HTMLElement as the HTML element constructors'
/// step 9 made it (HTML 3.2.3), before its class saw it.
const Constructed = struct {
    const Made = Like(interfaces.HTMLElement);

    image: Made.Image,
    /// RETAINED, for the State kept, which counts in it as each copy does.
    definition: *custom_elements.Definition,

    /// The record of its elements' name, in which the State kept counts too.
    inline fn name(self: *const Constructed) *const element_name.ElementName {
        return dataOf(node_base.ofState(&self.image.state)).name;
    }

    fn destroy(self: *Constructed, elements: *PreparedElements) void {
        element_name.release(elements.scope, self.name());
        self.definition.deinit();
        elements.allocator.destroy(self);
    }
};

/// The name and the attributes of `node`, an HTMLElement's, where its type keeps them.
inline fn dataOf(node: *const NodeBase) *const ElementData {
    const plain: *const plain_teardown.Plain = comptime @ptrCast(@alignCast(interfaces.HTMLElement.vtable.plain_teardown.?));
    return @ptrFromInt(@intFromPtr(node) + comptime plain.content.element.data);
}

/// Which of the document's `definition`'s is; null for none.
inline fn placeOfDefinition(elements: *const PreparedElements, definition: *custom_elements.Definition) ?usize {
    if (elements.stamp == 0) return null;
    if (definition.prepared_stamp == elements.stamp) return definition.prepared_place;
    return findDefinition(elements, definition);
}

/// `placeOfDefinition` for one that another document asked for last.
noinline fn findDefinition(elements: *const PreparedElements, definition: *custom_elements.Definition) ?usize {
    for (elements.constructed.items, 0..) |one, place| if (one.definition == definition) {
        definition.prepared_stamp = elements.stamp;
        definition.prepared_place = place;
        return place;
    };
    return null;
}

/// Another element of `definition`, an autonomous custom element's, as the HTML element constructors' step 9 makes it in `document`, a
/// live Document's node: held by its creator's reference, in every figure, its class not run and its wrapper not made. Null, with
/// nothing done, when nothing is prepared for it, and without memory: the steps themselves are the caller's then.
///
/// Counted as one that may live long: V8 keeps an object of a script's class through its young collections, and the element with it.
pub fn construct(document: *const NodeBase, definition: *custom_elements.Definition) ?*NodeBase {
    const elements = of(document) orelse return null;
    const one = elements.constructed.items[placeOfDefinition(elements, definition) orelse return null];
    const node = another(interfaces.HTMLElement.State, &one.image.prepared, elements, document) orelse return null;
    _ = definition.retain();
    element_name.retain(one.name());
    if (comptime builtin.mode == .debug) auditConstructed(node, document, definition);
    instance_bridge.registerCopies(elements.bridge, elements.scope, 1, one.image.prepared.bytes);
    refcount.detachedNodeMade(elements.counts);
    return node;
}

/// The HTML element constructors just made `element` in `document` for `definition`, by its steps, and nobody has seen it: the next one is
/// made like it, when its State is all there is of it. Without memory, the one after. (In a document that is no HTML document
/// `createElement` gives a name no namespace, and it asks here by the name alone.)
pub fn learnConstructed(document: *runtime.Instance, definition: *custom_elements.Definition, element: *const runtime.Instance) void {
    const Interface = interfaces.HTMLElement;
    comptime std.debug.assert(prepares(Interface));
    if (element.vtable != &Interface.vtable or !definition.isAutonomous()) return;
    const document_node = node_base.ofState(document.state);
    if (stateOf(document_node).doc_type != .html) return;
    const node = node_base.ofState(element.state);
    if (node.rare.loneDefinition() != definition or node.element.registry_place != .node_document or !plain_teardown.isAsConstructed(node)) return;
    // Its definition is where a new element of a tag has nothing.
    var state = @as(*const Interface.State, @ptrCast(@alignCast(element.state))).*;
    node_base.ofState(&state).rare = .{};
    if (!allNull(&state, comptime nullsOf(Interface.State, 0).?)) return;

    const field = fieldOf(document_node);
    const elements = field.* orelse PreparedElements.create(document, field) orelse return;
    if (placeOfDefinition(elements, definition) != null) return;
    if (elements.stamp == 0) {
        const last = @import("agent_hosts.zig").stampsOf(document.ctx) orelse return;
        last.* += 1;
        elements.stamp = last.*;
    }
    const storage = elements.makeStorage(&Interface.vtable) orelse return;
    const one = elements.allocator.create(Constructed) catch return;
    elements.constructed.append(elements.allocator, one) catch return elements.allocator.destroy(one);
    Constructed.Made.fill(&one.image, storage, element);
    one.definition = definition.retain();
    element_name.retain(one.name());
    definition.prepared_stamp = elements.stamp;
    definition.prepared_place = elements.constructed.items.len - 1;
}

/// The definition whose class `constructor` is, an object, of those that `document`, a live one, has made an element of before; null for any
/// other object, and for a class that is asked for more than its identity (Definition.constructs_plainly). BORROWED of the document's registry.
pub inline fn definitionConstructedBy(document: *const NodeBase, constructor: runtime.JSValue) ?*custom_elements.Definition {
    const elements = of(document) orelse return null;
    const all = elements.constructed.items;
    if (elements.constructed_last < all.len) {
        const definition = all[elements.constructed_last].definition;
        if (isClassOf(definition, constructor)) return definition;
    }
    return findClass(fieldOf(document).*.?, constructor);
}

noinline fn findClass(elements: *PreparedElements, constructor: runtime.JSValue) ?*custom_elements.Definition {
    for (elements.constructed.items, 0..) |one, place| if (isClassOf(one.definition, constructor)) {
        elements.constructed_last = place;
        return one.definition;
    };
    return null;
}

inline fn isClassOf(definition: *const custom_elements.Definition, constructor: runtime.JSValue) bool {
    return definition.constructs_plainly and engine.sameObject(definition.constructorValue(), constructor);
}

/// The definition of the custom element that `document.createElement(name)` makes, when the document, a live one, has made an element of
/// it before; null for any other name. BORROWED of the document's registry.
pub inline fn definitionNamed(document: *const NodeBase, name: *CallText) ?*custom_elements.Definition {
    const elements = of(document) orelse return null;
    if (elements.stamp == 0) return null;
    if (name.found_stamp != elements.stamp and !findName(elements, name)) return null;
    return elements.constructed.items[name.found.place].definition;
}

noinline fn findName(elements: *const PreparedElements, name: *CallText) bool {
    const bytes = name.bytes();
    for (elements.constructed.items, 0..) |one, place| if (std.mem.eql(u8, one.definition.name, bytes)) {
        name.found_stamp = elements.stamp;
        name.found = .{ .place = place };
        return true;
    };
    return false;
}

/// Whether `element`, which `construct` made in `document` and whose class has run, is still what DOM "create an element" takes from it
/// (steps 5.1.4.4-7): its attribute list is empty, it has no children and no parent, and its node document is `document`. Its local
/// name is the definition's for good (step 5.1.4.8).
pub fn isAsConstructed(element: *const runtime.Instance, document: *const runtime.Instance) bool {
    const node = node_base.ofState(element.state);
    if (comptime builtin.mode == .debug) invariant.assert(element.vtable == &interfaces.HTMLElement.vtable, @src());
    return node.parent_node == null and node.firstChild() == null and node.documentInstance() == document and dataOf(node).getAttributeCount() == 0;
}

/// Debug builds: `node`, made in `document` from what is prepared for `definition`, is what the HTML element constructors' step 9 makes now.
fn auditConstructed(node: *const NodeBase, document: *const NodeBase, definition: *const custom_elements.Definition) void {
    invariant.assert(plain_teardown.isAsConstructed(node) and node.rare.loneDefinition() == definition, @src());
    invariant.assert(node.documentInstance() == document.instance() and node.documentIsLive() and node.instance().ctx == document.instance().ctx, @src());
    // Steps 9.3-9.7: the namespace, no prefix, the local name, the registry, "custom".
    const name = dataOf(node).name;
    invariant.assert(name.is(.html, definition.local_name) and name.prefix == null, @src());
    const registry = interfaces.Document.get_customElementRegistry(document.instance()) catch null;
    invariant.assert(node.element.registry_place == .node_document and custom_elements.RegistryPlace.of(registry, registry) == .node_document, @src());
    invariant.assert(custom_elements.lookup(registry, namespaces.HTML_NAMESPACE, definition.name, null) == definition, @src());
}

/// `document`'s custom element registry is about to change: what it prepared is let go of. (`define()` is no such change: the record of
/// a name says that it is defined.)
pub fn forget(document: *runtime.Instance) void {
    if (fieldOf(node_base.ofState(document.state)).*) |elements| elements.destroy();
}

/// Every document of `scope`'s Browser lets go of what it prepared: the event loop is idle, or the system short of memory.
/// The next element of each name is made by the steps, and prepares the one after. On the window agent's thread.
pub fn forgetAll(scope: *runtime.BrowserScope) void {
    const bridge = scope.existingTable(.node_bases, instance_bridge.Bridge) orelse return;
    while (bridge.prepared) |elements| elements.destroy();
    bridge.dead.letGo();
}

/// A safe point is about to free nodes of `scope`'s Browser that script held, those of `step`, and what hangs from them, up to
/// `most` in all: every document that made nodes since the last one or keeps some storage (DeadStorage.Busy) gives the heap what
/// it did not use, unless they are few beside it, and may be left some of theirs until `closeStorage`. When some of these went
/// in a step before, what these leave joins what those left.
pub fn openStorage(scope: *runtime.BrowserScope, step: *const runtime.lifetime.ReleaseStep, most: usize) void {
    const bridge = scope.existingTable(.node_bases, instance_bridge.Bridge) orelse return;
    // Whose storage it is that the end of each collection is told of from here.
    if (step.queue) |queue| queue.dead_nodes = &bridge.dead;
    if (step.goes_on) return bridge.dead.openMore();
    if (comptime builtin.mode == .debug) {
        var at = bridge.dead.nodes.first;
        while (at) |one| : (at = one.next_busy) bridge.storages_opened += 1;
    }
    bridge.dead.openFor(step.of +| step.still_to_end, most);
}

/// `goes_on`: some of the dead that `openStorage` was told of go in a later step.
pub fn closeStorage(scope: *runtime.BrowserScope, goes_on: bool) void {
    const bridge = scope.existingTable(.node_bases, instance_bridge.Bridge) orelse return;
    if (goes_on) bridge.dead.closeForNow() else bridge.dead.close();
}

/// The first document that begins on the last of what this step left it asks for the next one (runtime.lifetime.LetGo.waits).
pub fn askForTheNextStep(scope: *runtime.BrowserScope) void {
    const bridge = scope.existingTable(.node_bases, instance_bridge.Bridge) orelse return;
    bridge.dead.nodes.wakes = &scope.dom_memory;
}

/// The document in whose storage the copies made in `document`, a live Document's node, are written: itself, but for the inert
/// one of templates' contents (HTML 4.12.3 "appropriate template contents owner document"). A page copies its components' rows
/// from there, `template.content.cloneNode(true)`, and puts them into itself, where they die: those are of the document that
/// made it, while that lives.
pub inline fn keeperOf(document: *const NodeBase) *const NodeBase {
    const state = stateOf(document);
    return if (state.is_template_owner_document) madeBy(state) orelse document else document;
}

fn madeBy(state: *const DocumentState) ?*const NodeBase {
    const maker = (state.rare orelse return null).made_for_templates_of orelse return null;
    if (!maker.isLive()) return null;
    // Its place may stand though its teardown has run.
    const document = node_base.ofLiveNode(maker.instance) orelse return null;
    return if (document.live & refcount.document_level == 0) null else document;
}

/// Where a dead node of `document`, a live Document's node, whose vtable is `vtable` leaves its storage, between `openStorage`
/// and `closeStorage`; null when neither the document nor its keeper makes any like it that asks here for its storage.
pub fn storageIn(document: *const NodeBase, vtable: *const runtime.VTable) ?*runtime.DeadStorage {
    if (fieldOf(document).*) |elements| if (elements.storageOf(vtable)) |storage| return storage;
    const keeper = keeperOf(document);
    if (keeper == document) return null;
    const elements = fieldOf(keeper).* orelse return null;
    return elements.storageOf(vtable);
}

/// The storage of `document`'s dead nodes of the interface whose vtable is `vtable`, for one who makes such nodes in it, or in
/// one whose keeper it is (dom.node_copy), and takes from it for each (`runtime.DeadStorage.take`), which is also how it knows
/// how many the document makes. The first of them makes it; null without memory. Good until script runs, or the event loop turns.
pub fn storageForCopies(document: *const NodeBase, vtable: *const runtime.VTable) callconv(hot) ?*runtime.DeadStorage {
    if (fieldOf(document).*) |elements| if (elements.storageOf(vtable)) |storage| return storage;
    return makeStorageIn(document, vtable);
}

noinline fn makeStorageIn(document: *const NodeBase, vtable: *const runtime.VTable) ?*runtime.DeadStorage {
    const field = fieldOf(document);
    const elements = field.* orelse PreparedElements.create(document.instance(), field) orelse return null;
    return elements.makeStorage(vtable);
}

/// Every document of `scope`'s Browser gives the heap the dead elements' storage it has, and the blocks that their listeners were in
/// go with it: the event loop has nothing to do.
/// What the elements are made from stays: it is a few hundred bytes a name, and goes with a release of memory (`forgetAll`).
pub fn letGoOfStorage(scope: *runtime.BrowserScope) void {
    const bridge = scope.existingTable(.node_bases, instance_bridge.Bridge) orelse return;
    bridge.dead.letGo();
}

/// How many dead elements' storage the documents of `scope`'s Browser keep, for tests and reports.
pub fn resting(scope: *runtime.BrowserScope) usize {
    const bridge = scope.existingTable(.node_bases, instance_bridge.Bridge) orelse return 0;
    var count: usize = 0;
    var at = bridge.prepared;
    while (at) |elements| : (at = elements.next) {
        var storage = elements.storage;
        while (storage) |one| : (storage = one.next) count += one.dead.waiting();
    }
    return count;
}

/// How many storages the safe points of `scope`'s Browser opened so far, for tests: 0 but in a Debug build.
pub fn opened(scope: *runtime.BrowserScope) usize {
    const bridge = scope.existingTable(.node_bases, instance_bridge.Bridge) orelse return 0;
    return if (comptime builtin.mode == .debug) bridge.storages_opened else 0;
}

/// Debug builds: `node`, made in `document` from a prepared State, is what "create an element" makes now.
fn audit(node: *const NodeBase, document: *const NodeBase) void {
    const name = @import("element_data.zig").ofNode(node).?.name;
    invariant.assert(if (name.is_static) plain_teardown.isAsMade(node) else plain_teardown.isAsNamed(node), @src());
    invariant.assert(node.documentInstance() == document.instance() and node.documentIsLive() and !inspector_probes.recordsNewNodes(document.instance()), @src());
    invariant.assert(node.instance().ctx == document.instance().ctx, @src());
    // Step 3 of createElement, "flatten element creation options": the document's registry; and the custom element
    // definition "create an element" looks up in it, for a name that is no custom element's. A registry that is gone reads
    // as none through the document, as from an element that has none.
    const registry = interfaces.Document.get_customElementRegistry(document.instance()) catch null;
    const place = node.element.registry_place;
    invariant.assert(place == custom_elements.RegistryPlace.of(registry, registry) or (registry == null and place == .node_document), @src());
    invariant.assert(custom_elements.lookup(registry, name.namespace_uri, name.local_name, null) == null, @src());
    // Step 6: "undefined" for a valid custom element name.
    const state: custom_elements.State = if (name.isHtml() and !name.is_static and @import("names.zig").isValidCustomElementName(name.local_name)) .undefined else .uncustomized;
    invariant.assert(node.element.customElementState() == state, @src());
}

/// The same of `node`, a fragment, a text or a comment, which `createDocumentFragment` and its likes make.
fn auditNameless(node: *const NodeBase, document: *const NodeBase) void {
    if (node.child_facts.leaf) {
        invariant.assert(plain_teardown.isNewLeaf(node) and character_data.Data.ofLeaf(node).getLength() == 0, @src());
    } else {
        invariant.assert(plain_teardown.isNewFragment(node) and @import("template_contents.zig").host(node.instance()) == null, @src());
    }
    invariant.assert(node.documentInstance() == document.instance() and node.documentIsLive() and node.instance().ctx == document.instance().ctx, @src());
}

/// The same of `node`, an attribute that has no name yet, which `createAttribute` makes.
fn auditAttribute(node: *const NodeBase, document: *const NodeBase) void {
    invariant.assert(plain_teardown.isNewAttribute(node) and attributeName(node).* == attribute_names.uncounted, @src());
    invariant.assert(node.documentInstance() == document.instance() and node.documentIsLive() and node.instance().ctx == document.instance().ctx, @src());
}

// Tests: tests/html/node650_prepared_elements_test.zig, tests/html/ins653_prepared_fragment_test.zig, tests/html/node650_direct_create_test.zig, tests/html/bind621_named_elements_test.zig.
