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
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const custom_elements = @import("custom_elements.zig");
const inspector_probes = @import("inspector_probes.zig");
const instance_bridge = @import("instance_bridge.zig");
const CallText = @import("call_text.zig").CallText;
const ElementData = @import("element_data.zig").ElementData;
const node_base = @import("node_base.zig");
const plain_teardown = @import("plain_teardown.zig");
const refcount = @import("refcount.zig");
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
        while (self.storage) |storage| {
            self.storage = storage.next;
            storage.dead.letGo();
            self.allocator.destroy(storage);
        }
        self.allocator.destroy(self);
    }

    /// The storage of the interface whose vtable is `vtable`, or null when the document has none for it. A page's next node
    /// is, as a rule, of one of the few interfaces its last ones were.
    pub inline fn storageOf(self: *PreparedElements, vtable: *const runtime.VTable) ?*runtime.DeadStorage {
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
        storage.dead.busy = &self.bridge.busy_storages;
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
    /// Where dead ones of its interface leave their storage: the document's (PreparedElements.storage).
    storage: *runtime.DeadStorage,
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
            // A wider number may be an address, an identity or a generation - and that of the object a [SameObject] attribute
            // answers, kept beside it, is 0 until something reads the attribute.
            .int => |int| if (int.bits <= 32) none else if (std.mem.startsWith(u8, name, "cached_") and std.mem.endsWith(u8, name, "_generation")) here else null,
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

/// Whether an impl's state is made on first use only (plain_teardown.Level.nothing_until_made).
fn madeLater(comptime State: type) bool {
    comptime {
        // hasdecl: an impl's state kept in its interface's State (runtime.OwnState); one made on first use declares `plain_teardown` (plain_teardown.Level)
        if (@typeInfo(State) != .@"struct" or !@hasDecl(State, "plain_teardown")) return false;
        return State.plain_teardown == .nothing_until_made;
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
            const storage = elements.makeStorage(&Interface.vtable) orelse return null;
            const image = elements.allocator.create(Image) catch return null;
            image.* = .{
                .prepared = .{
                    .state = &image.state,
                    .state_bytes = @sizeOf(State),
                    .copy = &copy,
                    .fresh = &fresh,
                    .destroy = &destroy,
                    .storage = storage,
                    .bytes = instance_bridge.bytesOfState(@sizeOf(State), @alignOf(State)),
                },
                .state = @as(*const State, @ptrCast(@alignCast(element.state))).*,
            };
            node_base.ofState(&image.state).setOwnerInstance(null);
            return &image.prepared;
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
    const instance = prepared.storage.take(State) orelse prepared.fresh(prepared.storage.slab) orelse return null;
    instance.ctx = elements.realm;
    const Bytes = [@sizeOf(State)]u8;
    @as(*Bytes, @ptrCast(instance.state)).* = @as(*const Bytes, @ptrCast(prepared.state)).*;
    const node = node_base.ofState(instance.state);
    node.setOwnerInstance(instance);
    if (comptime builtin.mode == .debug) audit(node, document);
    return node;
}

/// The State of most elements a page makes: a div, a span, a p, an li, a section. Theirs is copied in line.
const MostStates = interfaces.HTMLDivElement.State;

const DocumentState = @FieldType(interfaces.Document.State, "_embedded");

/// The state of `document`, a live Document's node: both are in its State block (as its counts are:
/// refcount.countsOfDocumentNode).
inline fn stateOf(document: *const NodeBase) *DocumentState {
    if (comptime builtin.mode == .debug) invariant.assert(document.node_type == NodeBase.DOCUMENT_NODE, @src());
    return @ptrFromInt(@intFromPtr(document) + comptime (@offsetOf(interfaces.Document.State, "_embedded") - node_base.offset_in_state));
}

/// Its prepared elements' field.
inline fn fieldOf(document: *const NodeBase) *?*PreparedElements {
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

/// `document`'s custom element registry is about to change: what it prepared is let go of.
pub fn forget(document: *runtime.Instance) void {
    if (fieldOf(node_base.ofState(document.state)).*) |elements| elements.destroy();
}

/// Every document of `scope`'s Browser lets go of what it prepared: the event loop is idle, or the system short of memory.
/// The next element of each name is made by the steps, and prepares the one after. On the window agent's thread.
pub fn forgetAll(scope: *runtime.BrowserScope) void {
    const bridge = scope.existingTable(.node_bases, instance_bridge.Bridge) orelse return;
    while (bridge.prepared) |elements| elements.destroy();
}

/// A safe point is about to free nodes of `scope`'s Browser that script held, those of `step`, and what hangs from them, up to
/// `most` in all: every document that made nodes since the last one or keeps some storage (DeadStorage.Busy) gives the heap what
/// it did not use, unless they are few beside it, and may be left some of theirs until `closeStorage`. When some of these went
/// in a step before, what these leave joins what those left.
pub fn openStorage(scope: *runtime.BrowserScope, step: *const runtime.lifetime.ReleaseStep, most: usize) void {
    const bridge = scope.existingTable(.node_bases, instance_bridge.Bridge) orelse return;
    // Whose storage it is that the end of each collection is told of from here.
    if (step.queue) |queue| queue.dead_nodes = &bridge.busy_storages;
    if (step.goes_on) return bridge.busy_storages.openMore();
    if (comptime builtin.mode == .debug) {
        var at = bridge.busy_storages.first;
        while (at) |one| : (at = one.next_busy) bridge.storages_opened += 1;
    }
    bridge.busy_storages.openFor(step.of, most);
}

/// `goes_on`: some of the dead that `openStorage` was told of go in a later step.
pub fn closeStorage(scope: *runtime.BrowserScope, goes_on: bool) void {
    const bridge = scope.existingTable(.node_bases, instance_bridge.Bridge) orelse return;
    if (goes_on) bridge.busy_storages.closeForNow() else bridge.busy_storages.close();
}

/// The first document that begins on the last of what this step left it asks for the next one (runtime.lifetime.LetGo.waits).
pub fn askForTheNextStep(scope: *runtime.BrowserScope) void {
    const bridge = scope.existingTable(.node_bases, instance_bridge.Bridge) orelse return;
    bridge.busy_storages.wakes = &scope.dom_memory;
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
pub inline fn storageForCopies(document: *const NodeBase, vtable: *const runtime.VTable) ?*runtime.DeadStorage {
    if (fieldOf(document).*) |elements| if (elements.storageOf(vtable)) |storage| return storage;
    return makeStorageIn(document, vtable);
}

noinline fn makeStorageIn(document: *const NodeBase, vtable: *const runtime.VTable) ?*runtime.DeadStorage {
    const field = fieldOf(document);
    const elements = field.* orelse PreparedElements.create(document.instance(), field) orelse return null;
    return elements.makeStorage(vtable);
}

/// Every document of `scope`'s Browser gives the heap the dead elements' storage it has: the event loop has nothing to do.
/// What the elements are made from stays: it is a few hundred bytes a name, and goes with a release of memory (`forgetAll`).
pub fn letGoOfStorage(scope: *runtime.BrowserScope) void {
    const bridge = scope.existingTable(.node_bases, instance_bridge.Bridge) orelse return;
    bridge.busy_storages.letGo();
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
    invariant.assert(plain_teardown.isAsMade(node), @src());
    invariant.assert(node.documentInstance() == document.instance() and node.documentIsLive() and !inspector_probes.recordsNewNodes(document.instance()), @src());
    invariant.assert(node.instance().ctx == document.instance().ctx, @src());
    // Step 3 of createElement, "flatten element creation options": the document's registry; and the custom element
    // definition "create an element" looks up in it, for a name that is no custom element's. A registry that is gone reads
    // as none through the document, as from an element that has none.
    const registry = interfaces.Document.get_customElementRegistry(document.instance()) catch null;
    const place = node.element.registry_place;
    invariant.assert(place == custom_elements.RegistryPlace.of(registry, registry) or (registry == null and place == .node_document), @src());
    const name = @import("element_data.zig").ofNode(node).?.name;
    invariant.assert(name.is_static and custom_elements.lookup(registry, name.namespace_uri, name.local_name, null) == null, @src());
}

// Tests: tests/html/node650_prepared_elements_test.zig, tests/html/node650_direct_create_test.zig, tests/html/bind621_named_elements_test.zig.
