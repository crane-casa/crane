//! What "clone a node" gives a copy that is made from its source, and what a clone reads once for
//! all of them (GitHub #758; lane ins653 round 4, [ruling ins653-35]).
//!
//! DOM "clone a single node" makes an element's copy with "create an element" given the source's
//! names, and then appends a clone of each attribute. For most copies every answer that algorithm
//! looks up is the source's own: the interface the name selects, the name record, the custom
//! element state, the registry, the node document. So a copy is born with them (`Birth`, the
//! construction argument `copied`): the source's vtable says its interface (`Interfaces`), Node
//! copies the document's two words, Element the name's one word and a share of the attribute list,
//! CharacterData the data's two. Blink's Element::CloneWithoutAttributesAndChildren, WebKit's
//! Element::cloneElementWithoutAttributesAndChildren and Gecko's virtual Clone(NodeInfo*) each make
//! the copy from the source's own name object; Gecko's also skips the name's lookup of the class,
//! since the source's class makes it, as here.
//!
//! WHICH copies (`Destination.kindOf`): the source is a Text, a Comment or a DocumentFragment, or an
//! element that is "uncustomized" - so no definition matched when it was made, and none can: DOM
//! "create an element" step 6 gives an HTML element with a valid custom element name or an is value
//! the state "undefined" - whose registry is its document's or none, and whose kind has no cloning
//! steps. One that is "undefined" is copied so too where its name is one that no registry of the Browser
//! has a definition of (`staysUndefined`; GitHub #1104). Every other copy (a scoped registry, a custom element
//! that is defined, one with an is value, a template, an input) goes through "create an element" as before.
//!
//! The copies may be for another document than the sources' (`Destination.forClone`): the contents of
//! a template are in an inert document of their own, and importNode is how a page puts a copy of them
//! into its own - what a library that keeps its markup in templates does for each use. Such a copy
//! differs from its source in two things: its node document, and where it keeps its registry (DOM
//! "clone a single node" steps 2.1 to 2.3). Everything else of the source is its Browser's, or its
//! own, and says nothing of a document: the name record, the attribute list, the data. Blink's, WebKit's
//! and Gecko's importNode run their cloneNode with another Document, too.
//!
//! A PARSER'S LIST is the second user (GitHub #651, lane parse2). The fast fragment parser's scan
//! lists the nodes of simple markup before any of them is made (html_core.parser.fast_fragment):
//! elements HTML names, with no `is`, and Texts. The answers "create an element for the token" would
//! look up for each are the list's document's, the same for all of them, and the tag's own. So the
//! construction chain takes a second argument, `scanned` (`ScannedBirth`), and a clone's append links
//! the nodes (mutation.DetachedCopies). Blink's fast path makes its elements by the tag's constructor
//! too (HTMLDocumentParserFastPath's `Create(Document&)` of each tag it takes), and each links itself
//! with ParserAppendChildInDocumentFragment.
const std = @import("std");
const builtin = @import("builtin");
const runtime = @import("runtime");
const invariant = @import("invariant");
const attribute_change_steps = @import("attribute_change_steps.zig");
const character_data = @import("character_data.zig");
const custom_elements = @import("custom_elements.zig");
const document_internals = @import("document_internals.zig");
const element_data = @import("element_data.zig");
const element_name = @import("element_name.zig");
const heading_offsets = @import("heading_offsets.zig");
const inspector_probes = @import("inspector_probes.zig");
const instance_bridge = @import("instance_bridge.zig");
const interfaces = @import("interfaces");
const mutation = @import("mutation.zig");
const node_base = @import("node_base.zig");
const node_rare_data = @import("node_rare_data.zig");
const node_steps = @import("node_steps.zig");
const prepared_elements = @import("prepared_elements.zig");
const refcount = @import("refcount.zig");
const work_counts = @import("work_counts.zig");
const NodeBase = node_base.NodeBase;
const RegistryPlace = custom_elements.RegistryPlace;

/// Makes `source`'s copy: its interface's construction chain, given a `Birth`. Null when it failed,
/// with the error in `destination.failure`: a pointer and no error union, which a call through a
/// pointer would return in memory.
pub const Maker = *const fn (destination: *Destination, source: *NodeBase) ?*NodeBase;

/// What a copy is born with: its source, and what its clone read once.
pub const Birth = struct {
    destination: *Destination,
    /// The source's NodeBase: a live node the clone reached through its tree.
    source: *NodeBase,

    /// The copy's NodeBase, as Node's own construction step writes it: a new node's, with its
    /// destination's node document, the custom element state its source has and the registry's place
    /// `kindOf` found. `live` is its chain's live bits so far.
    pub inline fn nodeBase(self: Birth, node_type: u16, live: u8) NodeBase {
        return self.destination.newNode(node_type, live, if (node_type != NodeBase.ELEMENT_NODE) .{} else .{
            .custom_element_state = self.source.element.custom_element_state,
            .registry_place = self.destination.registry_place,
        });
    }

    /// The source element's own data: its name record and its attribute list.
    pub inline fn sourceData(self: Birth) *element_data.ElementData {
        return self.destination.dataOf(self.source);
    }

    /// Where the copy is written: into the storage of a dead node of the document's, of the interface whose vtable is `vtable`
    /// and whose State is a `State`; null for the heap's (runtime.Instance.initFor).
    pub inline fn deadStorage(self: Birth, vtable: *const runtime.VTable, comptime State: type) ?*runtime.Instance {
        return self.destination.takeDead(vtable, State);
    }
};

/// What a node of a parser's list is born with (html.parser_construction.Births): an element HTML
/// names, which is no custom element, or a Text.
pub const ScannedBirth = struct {
    destination: *Destination,
    /// The element's name record: a static one, which counts nothing.
    name: *const element_name.ElementName = &element_name.unnamed,
    /// Where "create an element" given the list's registry keeps it.
    registry_place: custom_elements.RegistryPlace = .none,

    /// The node's NodeBase, as Node's own construction step writes it. DOM "create an element" step 6:
    /// an HTML element with no valid custom element name and no is value is "uncustomized".
    pub inline fn nodeBase(self: ScannedBirth, node_type: u16, live: u8) NodeBase {
        return self.destination.newNode(node_type, live, if (node_type != NodeBase.ELEMENT_NODE) .{} else .{
            .custom_element_state = @backingInt(custom_elements.State.uncustomized),
            .registry_place = self.registry_place,
        });
    }
};

/// What a Text, a Comment, a fragment or a shadow root is born with that script asks for: its document, as the document's nodes
/// name it, the storage of a dead node of its kind there (dom.prepared_elements.keeperOf), and what counts the document's nodes and
/// its Browser's.
/// One made by itself asks the heap for its storage, finds its Browser's tables, and then its document, each through a type
/// check and a look-up.
pub const NewNode = struct {
    scope: *runtime.BrowserScope,
    bridge: *instance_bridge.Bridge,
    counts: *refcount.DocumentCounts,
    word: usize,
    generation: u64,
    dead: ?*runtime.DeadStorage,

    /// Of a node of the interface whose vtable is `vtable` in `document`, a live Document's node whose counts are `counts`.
    /// Null where a DOM agent records something of each new node.
    inline fn in(document: *const NodeBase, counts: *refcount.DocumentCounts, vtable: *const runtime.VTable) ?NewNode {
        const instance = document.instance();
        if (inspector_probes.recordsNewNodes(instance)) return null;
        const scope = runtime.BrowserScope.ofInstance(instance);
        return .{
            .scope = scope,
            .bridge = scope.existingTable(.node_bases, instance_bridge.Bridge) orelse return null,
            .counts = counts,
            .word = @intFromPtr(instance),
            .generation = runtime.SlabAllocator.generationOf(instance),
            .dead = prepared_elements.storageForCopies(prepared_elements.keeperOf(document), vtable),
        };
    }

    /// Its interface's construction argument `scanned`.
    inline fn birth(self: *NewNode) NodeBirth {
        return .{ .destination = self };
    }

    const NodeBirth = struct {
        destination: *NewNode,

        pub inline fn nodeBase(self: NodeBirth, node_type: u16, live: u8) NodeBase {
            return .{
                .node_type = @intCast(node_type),
                .live = live,
                .document_word = self.destination.word,
                .document_generation = self.destination.generation,
            };
        }

        /// Where it is written, as `Birth.deadStorage` says it of a copy.
        pub inline fn deadStorage(self: NodeBirth, vtable: *const runtime.VTable, comptime State: type) ?*runtime.Instance {
            const dead = self.destination.dead orelse return null;
            if (builtin.mode == .debug) invariant.assert(dead.vtable == vtable, @src());
            return dead.take(State);
        }
    };

    /// The node is made and holds `bytes`. Its teardown gives both figures back, that of a birth whose data failed too.
    pub inline fn count(self: *NewNode, bytes: usize) void {
        instance_bridge.registerCopies(self.bridge, self.scope, 1, bytes);
        refcount.copiesMade(self.counts, 1);
    }
};

/// A new node of `Interface` - a Text or a Comment, whose data is `given.data`, a DocumentFragment, or an Attr, whose name is
/// `given.named` with the caller's reference on it - in `document`, a live Document's node, and nobody's child: what
/// `createTextNode`, `createComment`, `createDocumentFragment` and `createAttribute` answer. Null, and nothing made, where the caller
/// has to take its steps one by one.
pub fn newIn(comptime Interface: type, document: *NodeBase, given: anytype) ?*NodeBase {
    work_counts.add(.built_by_steps);
    const node = newUnplaced(Interface, document, document.instance().ctx, given) orelse return null;
    refcount.copyStandsAlone(node, refcount.countsOfDocumentNode(document).?);
    return node;
}

/// `newIn` of a node made in the realm `ctx` that gets a place at once - a shadow root its host's (refcount.hostAttached): it
/// is none of its document's detached trees.
pub fn newUnplaced(comptime Interface: type, document: *NodeBase, ctx: runtime.Context, given: anytype) ?*NodeBase {
    const counts = refcount.countsOfDocumentNode(document) orelse return null;
    var in = NewNode.in(document, counts, &Interface.vtable) orelse return null;
    const made = (if (comptime @hasField(@TypeOf(given), "data"))
        Interface.initWith(ctx.allocator, ctx, .{ .scanned = in.birth(), .data = given.data })
    else if (comptime @hasField(@TypeOf(given), "named"))
        Interface.initWith(ctx.allocator, ctx, .{ .scanned = in.birth(), .named = given.named })
    else
        Interface.initWith(ctx.allocator, ctx, .{ .scanned = in.birth() })) catch return null;
    return node_base.ofState(made.state);
}

/// A new Text node with `string` in `document`, `parent`'s, whose counts are `counts`, for a place within `parent`. `string`: its bytes,
/// or the text of the String that they are (`*CallText`), whose block it then has (dom.character_data setLeafData).
pub fn newTextUnder(parent: *const NodeBase, document: *const NodeBase, counts: *refcount.DocumentCounts, string: anytype) !*NodeBase {
    if (prepared_elements.makeLeafUnder(interfaces.Text, document)) |text| {
        errdefer interfaces.Text.deinit(text.instance());
        try character_data.setLeafData(text, string);
        if (builtin.mode == .debug) invariant.assert(text.documentWordEquals(parent) and refcount.countsOfDocumentNode(@constCast(document)) == counts, @src());
        return text;
    }
    const ctx = parent.instance().ctx;
    if (NewNode.in(document, counts, &interfaces.Text.vtable)) |found| {
        var in = found;
        const text = node_base.ofState((try interfaces.Text.initWith(ctx.allocator, ctx, .{ .scanned = in.birth(), .data = string })).state);
        if (builtin.mode == .debug) invariant.assert(text.documentWordEquals(parent), @src());
        prepared_elements.learnLeafUnder(interfaces.Text, document, text);
        return text;
    }
    const text = node_base.ofState((try interfaces.Text.initWith(ctx.allocator, ctx, .{ .data = string })).state);
    text.nameDocumentOf(parent);
    refcount.copiesMade(counts, 1);
    return text;
}

/// Makes the element of a parser's list: its interface's construction chain, given a `ScannedBirth`.
/// Null when it failed, with the error in `Destination.failure` (`Maker` says why).
pub const ScannedMaker = *const fn (birth: *const ScannedBirth) ?*NodeBase;

/// The document a clone's copies are made in, or a parser's list, with what every node made asks of
/// it and of its Browser. None of that can change while a clone runs, or a list is built: no script
/// does (mutation.appendClonedChild).
///
/// What each copy adds to the Browser's and the document's figures - a node of the document, an
/// entry of the bridge, its bytes of DOM memory - is added here first and given to them together
/// (`settle`): before anything that could read them or free a copy, and at the clone's end.
pub const Destination = struct {
    ctx: runtime.Context,
    scope: *runtime.BrowserScope,
    bridge: *instance_bridge.Bridge,
    counts: *refcount.DocumentCounts,
    /// The document as a node names it (NodeBase.document_word, `document_generation`).
    word: usize,
    generation: u64,
    /// The sources' document, named the same way.
    source_word: usize,
    source_generation: u64,
    /// Where an element's data is from its NodeBase.
    reader: element_data.NodeReader,
    interfaces: *const Interfaces,
    /// Whether the document's registry is a global one, its effective one: an element with it keeps it
    /// as its document's (`own_place`).
    has_registry: bool,
    /// Whether the sources' document has one.
    sources_have_registry: bool,
    /// Where the copy of an element with no registry keeps the clone's fallback one (DOM "clone a
    /// single node" steps 2.2 and 2.3); null where that is a scoped one, which "create an element" gives it.
    fallback_place: ?RegistryPlace = .none,
    /// Where the copy made next keeps its registry: `kindOf`'s, read by its `Birth`.
    registry_place: RegistryPlace = .none,
    /// Whether some cloning step is for a source with no rare data.
    plain_cloning_steps: bool,
    /// What the attribute change steps of the copies ask of the document.
    copies: attribute_change_steps.Copies,
    /// The document whose dead nodes' storage the copies are written into (dom.prepared_elements.keeperOf), and that storage of
    /// the interface a copy was made of last, for the clone under way.
    keeper: *const NodeBase,
    dead_of: ?*const runtime.VTable = null,
    dead: ?*runtime.DeadStorage = null,
    /// Why the last maker failed.
    failure: anyerror = error.OutOfMemory,
    /// The copies made and their bytes, not settled yet.
    made: usize = 0,
    made_bytes: usize = 0,

    /// The destination for copies made in `document`, or null when they are created there one by
    /// one: a DOM agent records something of each new node (inspector_probes.recordsNewNodes), or
    /// the document is no whole one (a test's).
    pub fn of(document: *runtime.Instance) ?Destination {
        const base = node_base.ofLiveNode(document) orelse return null;
        if (base.node_type != NodeBase.DOCUMENT_NODE or inspector_probes.recordsNewNodes(document)) return null;
        const ctx = document.ctx;
        // Node's own construction step asserts this of each node it makes: once for all, here.
        if (!runtime.isScopeAllocator(document, ctx.allocator)) return null;
        const scope = runtime.BrowserScope.ofInstance(document);
        const has_registry = hasGlobalRegistry(document);
        const generation = runtime.SlabAllocator.generationOf(document);
        return .{
            .ctx = ctx,
            .scope = scope,
            .bridge = scope.existingTable(.node_bases, instance_bridge.Bridge) orelse return null,
            .counts = refcount.documentCounts(document) orelse return null,
            .word = @intFromPtr(document),
            .generation = generation,
            .source_word = @intFromPtr(document),
            .source_generation = generation,
            .reader = element_data.NodeReader.of(scope) orelse return null,
            .interfaces = custom_elements.copyMakers() orelse return null,
            .has_registry = has_registry,
            .sources_have_registry = has_registry,
            .plain_cloning_steps = node_steps.cloningMayActOnPlain(base),
            .copies = .{ .document = document },
            .keeper = prepared_elements.keeperOf(base),
        };
    }

    /// `Birth.deadStorage`.
    inline fn takeDead(self: *Destination, vtable: *const runtime.VTable, comptime State: type) ?*runtime.Instance {
        if (self.dead_of != vtable) {
            self.dead = prepared_elements.storageForCopies(self.keeper, vtable);
            self.dead_of = vtable;
        }
        const dead = self.dead orelse return null;
        return dead.take(State);
    }

    /// `of` for the copies that "clone a node" makes in `document` of `source` and of the nodes under
    /// it, which are in one document, this one or another. `fallback_registry` is the clone's.
    pub fn forClone(document: *runtime.Instance, source: *const NodeBase, fallback_registry: ?*runtime.Instance) ?Destination {
        if (source.node_type == NodeBase.DOCUMENT_NODE) return null;
        var destination = of(document) orelse return null;
        if (fallback_registry) |registry| destination.fallback_place = if (custom_elements.isScoped(registry)) null else destination.ownPlace();
        if (source.document_word != destination.word or source.document_generation != destination.generation) destination.takeFrom(source);
        return destination;
    }

    /// `source`, and every node under it, is in another document.
    noinline fn takeFrom(self: *Destination, source: *const NodeBase) void {
        self.source_word = source.document_word;
        self.source_generation = source.document_generation;
        self.plain_cloning_steps = node_steps.cloningMayActOnPlain(source);
        const from = if (source.documentIsLive()) source.documentInstance() else null;
        self.sources_have_registry = if (from) |document| hasGlobalRegistry(document) else false;
        // The one fact of a document about its elements that their copies bring along: a headingoffset or
        // headingreset attribute is in the list they share (dom.heading_offsets). One whose document is
        // gone may have either.
        const document = node_base.ofLiveNode(self.copies.document) orelse return;
        const seen = if (from) |instance| if (node_base.ofLiveNode(instance)) |base| heading_offsets.seen(base) else true else true;
        if (seen) heading_offsets.note(document);
    }

    fn hasGlobalRegistry(document: *runtime.Instance) bool {
        return custom_elements.effectiveGlobal(interfaces.Document.get_customElementRegistry(document) catch null) != null;
    }

    /// Where an element of the document keeps the document's effective global registry.
    inline fn ownPlace(self: *const Destination) RegistryPlace {
        return if (self.has_registry) .node_document else .none;
    }

    /// The NodeBase of a node made in the document: a new node's, `element` an element's flags.
    /// `live` is its chain's live bits so far.
    inline fn newNode(self: *const Destination, node_type: u16, live: u8, element: NodeBase.ElementBits) NodeBase {
        return .{
            .node_type = @intCast(node_type),
            .live = live,
            .element = element,
            .document_word = self.word,
            .document_generation = self.generation,
        };
    }

    /// `register` and the document's count for a copy just made, `bytes` what it holds
    /// (instance_bridge.storageBytes).
    pub inline fn count(self: *Destination, bytes: usize) void {
        self.made += 1;
        self.made_bytes += bytes;
    }

    /// Give the figures the copies made since the last time.
    pub fn settle(self: *Destination) void {
        if (self.made == 0) return;
        instance_bridge.registerCopies(self.bridge, self.scope, self.made, self.made_bytes);
        refcount.copiesMade(self.counts, self.made);
        self.made = 0;
        self.made_bytes = 0;
    }

    /// The attribute state of `node`, an element made here.
    pub inline fn dataOf(self: *const Destination, node: *const NodeBase) *element_data.ElementData {
        return @constCast(self.reader.viewOf(node).data);
    }

    /// Whether some attribute of the element `source` has a change step that can act on its copy
    /// (attribute_change_steps.actsOnCopy).
    pub inline fn attributesAct(self: *Destination, source: *const NodeBase) bool {
        const view = self.reader.viewOf(source);
        const count_of = view.getAttributeCount();
        if (count_of == 0) return false;
        const tables: element_data.Tables = .of(self.scope);
        for (0..count_of) |index| {
            // The copy shares the list, whose values are written from here
            // (element_data.ElementData.shareFrom).
            if (attribute_change_steps.actsOnCopy(&self.copies, view.name, tables, view.entryAt(index))) return true;
        }
        return false;
    }

    /// What makes the copy of `source` from it, or null when "create an element", or the type's own
    /// construction, does. `in_shadow_tree`: in one of a host the clone copies, which "clone a node"
    /// step 6.7 gives no fallback registry.
    pub inline fn kindOf(self: *Destination, source: *const NodeBase, in_shadow_tree: bool) ?*const InterfaceKind {
        if (source.document_word != self.source_word or source.document_generation != self.source_generation) return null;
        switch (source.node_type) {
            NodeBase.ELEMENT_NODE => {
                switch (source.element.customElementState()) {
                    .uncustomized => {},
                    .undefined => if (!self.staysUndefined(source)) return null,
                    .failed, .precustomized, .custom => return null,
                }
                self.registry_place = self.placeOf(source, in_shadow_tree) orelse return null;
            },
            NodeBase.TEXT_NODE, NodeBase.COMMENT_NODE, NodeBase.DOCUMENT_FRAGMENT_NODE => {},
            else => return null,
        }
        return self.interfaces.find(source.instance().vtable.interface_key);
    }

    /// Whether the copy of `source`, an element whose custom element state is "undefined", is one too: no registry has a definition for its name,
    /// so "create an element" would find none in the copy's. An is value is for "create an element" to give, and an element of a static name
    /// is in that state for one alone.
    inline fn staysUndefined(self: *const Destination, source: *const NodeBase) bool {
        const name = self.dataOf(source).name;
        return !name.is_static and !name.defined and !node_rare_data.has(source.rare, .is_value);
    }

    /// `kindOf` of `source` where nobody is told of its copy, and it is all there is to make of `source` beside its children: no step
    /// of a clone is for it (`mayHaveSteps`), its kind has none for an insertion, and no shadow tree is its ("clone a node" step 6).
    /// Null for any other, and for a node that is being released, which is no node to copy.
    pub inline fn plainKindOf(self: *Destination, source: *const NodeBase) ?*const InterfaceKind {
        if (source.is_shadow_host or source.registeredInstance() == null) return null;
        const kind = self.kindOf(source, false) orelse return null;
        return if (@as(u8, @bitCast(kind.traits)) != 0 or self.mayHaveSteps(kind, source)) null else kind;
    }

    /// Whether the copy of `source`, made from it, may have steps of "clone a node" step 2 or 3 to run: attributes whose change can
    /// act on it, or cloning steps. Its kind declares none of those (`Interfaces`); what every element shares is the step of a nonce,
    /// which its rare data has a field for (node_steps.runCloning): what else script made it keep there - its classList, its
    /// childNodes, its listeners - is no copy's.
    pub inline fn mayHaveSteps(self: *Destination, kind: *const InterfaceKind, source: *const NodeBase) bool {
        if (node_rare_data.has(source.rare, .nonce) or self.plain_cloning_steps) return true;
        return source.node_type == NodeBase.ELEMENT_NODE and (kind.traits.attribute_changed or self.attributesAct(source));
    }

    /// Where the copy of the element `source` keeps its registry, steps 2.1 to 2.3: its own registry, or the fallback for
    /// one that has none; and for a global one the document's. Null for a scoped one.
    inline fn placeOf(self: *const Destination, source: *const NodeBase, in_shadow_tree: bool) ?RegistryPlace {
        const fallback: ?RegistryPlace = if (in_shadow_tree) .none else self.fallback_place;
        return switch (source.element.registry_place) {
            .none => fallback,
            .node_document => if (self.sources_have_registry) self.ownPlace() else fallback,
            .rare => null,
        };
    }

    /// The copy of `source`, of which `kindOf` answered `kind` before: only its creator holds it. Null as `Maker` answers it.
    pub inline fn make(self: *Destination, kind: *const InterfaceKind, source: *NodeBase) ?*NodeBase {
        if (source.node_type == NodeBase.ELEMENT_NODE) self.registry_place = self.placeOf(source, false) orelse return null;
        return kind.make.?(self, source);
    }
};

/// What a Browser keeps of the last clone that nobody was told of, for its next one: a page that clones a template clones it
/// again and again, and nothing of what a clone reads of the two documents (`Destination.forClone`, mutation.DetachedCopies)
/// is another then. It is read anew when a document is another one, when one of them has seen something since
/// (NodeBase.DocumentBits), or when its registry is not the one it had.
///
/// Blink's and WebKit's cloneNode ask each copy's Document for the same few things, Gecko's its NodeInfo.
pub const Last = struct {
    destination: Destination = undefined,
    /// How the copies are linked; null where a generic step may be for one that no document holds.
    links: ?mutation.DetachedCopies = null,
    /// The node of the Document the copies are made in; null while nothing is kept.
    document: ?*NodeBase = null,
    of_document: Read = undefined,
    /// The node of the sources' Document, that one or another.
    sources: *NodeBase = undefined,
    of_sources: Read = undefined,
    fallback_registry: ?*runtime.Instance = null,
    fallback_generation: u64 = 0,

    /// What was read of a document.
    const Read = struct {
        bits: NodeBase.DocumentBits,
        association: *const custom_elements.RegistryAssociation,
        registry: ?*runtime.Instance,
        generation: u64,

        fn of(document: *NodeBase) ?Read {
            const internal = document_internals.getInternal(document.instance()) orelse return null;
            const registry = internal.custom_element_registry.get();
            return .{
                .bits = document.documentBitsConst(),
                .association = &internal.custom_element_registry,
                .registry = registry,
                .generation = if (registry) |value| runtime.SlabAllocator.generationOf(value) else 0,
            };
        }

        inline fn stands(self: *const Read, document: *const NodeBase) bool {
            if (@as(u64, @bitCast(self.bits)) != @as(u64, @bitCast(document.documentBitsConst()))) return false;
            const registry = self.association.get();
            if (registry != self.registry) return false;
            return if (registry) |value| runtime.SlabAllocator.generationOf(value) == self.generation else true;
        }
    };

    /// The kept clone for one of `source`, a live node, into `document`: `Destination.forClone`'s answer, with its links. It is
    /// the caller's until its clone is done, in which no other begins: a step of a node's own would, and such a node is none of
    /// its (impls/Node.zig clonePlain).
    pub inline fn of(document: *runtime.Instance, source: *const NodeBase, fallback_registry: ?*runtime.Instance) ?*Last {
        const bridge = runtime.BrowserScope.ofInstance(document).existingTable(.node_bases, instance_bridge.Bridge) orelse return null;
        const last = &bridge.last_clone;
        if (!last.stands(document, source, fallback_registry)) return last.read(document, source, fallback_registry);
        last.destination.copies.base_is_blob = null;
        // What the document kept for the last clone may be gone, and so may the document that keeps it for an inert one.
        last.destination.dead_of = null;
        last.destination.keeper = prepared_elements.keeperOf(last.document.?);
        return last;
    }

    inline fn stands(self: *const Last, document: *runtime.Instance, source: *const NodeBase, fallback_registry: ?*runtime.Instance) bool {
        const base = self.document orelse return false;
        const kept = &self.destination;
        if (kept.word != @intFromPtr(document) or kept.generation != runtime.SlabAllocator.generationOf(document)) return false;
        if (kept.source_word != source.document_word or kept.source_generation != source.document_generation) return false;
        if (fallback_registry != self.fallback_registry or inspector_probes.active()) return false;
        if (fallback_registry) |registry| if (runtime.SlabAllocator.generationOf(registry) != self.fallback_generation) return false;
        if (!self.of_document.stands(base)) return false;
        // A document freed under its nodes says nothing any more.
        if (self.sources != base and !(source.documentIsLive() and self.of_sources.stands(self.sources))) return false;
        // The generic steps are a process's, but a test's are its own.
        if (builtin.is_test and (kept.plain_cloning_steps != node_steps.cloningMayActOnPlain(source) or (self.links == null) != (mutation.DetachedCopies.ofPlain(base, kept.counts) == null))) return false;
        return true;
    }

    noinline fn read(self: *Last, document: *runtime.Instance, source: *const NodeBase, fallback_registry: ?*runtime.Instance) ?*Last {
        work_counts.add(.clone_documents);
        self.document = null;
        self.destination = Destination.forClone(document, source, fallback_registry) orelse return null;
        const base = node_base.ofLiveNode(document) orelse return null;
        self.links = .ofPlain(base, self.destination.counts);
        // What follows is for the next clone: this one stands without it.
        const sources = if (source.documentIsLive()) node_base.ofLiveNode(source.documentInstance() orelse return self) orelse return self else return self;
        self.of_document = Read.of(base) orelse return self;
        self.of_sources = Read.of(sources) orelse return self;
        self.sources = sources;
        self.fallback_registry = fallback_registry;
        self.fallback_generation = if (fallback_registry) |registry| runtime.SlabAllocator.generationOf(registry) else 0;
        self.document = base;
        return self;
    }
};

/// How the copies of one interface are made and what they have steps for.
pub const InterfaceKind = struct {
    /// runtime.VTable.interface_key.
    key: u32 = 0,
    traits: node_steps.CopyTraits = .{},
    make: ?Maker = null,
};

/// The interfaces whose construction chain takes a `Birth`, by their vtable's key
/// (runtime.VTable.interface_key: node650's one numbering of interfaces). Made at compile time by
/// the owner of "create an element" (html/custom_elements/copying.zig), which names the interfaces;
/// two with one key do not compile, nor does one whose kind has cloning steps: its copies are
/// created, and the clone does not ask again.
pub const Interfaces = struct {
    /// Open addressing: a key is in the first free slot from its own on. 0 is no interface's key.
    kinds: [slots]InterfaceKind,

    pub const slots = 512;

    /// The table of `kinds`.
    pub fn init(comptime kinds: []const InterfaceKind) Interfaces {
        comptime {
            if (kinds.len > slots / 2) @compileError("node_copy.Interfaces: more than half full; double `slots`");
            @setEvalBranchQuota(1_000_000);
            var table: Interfaces = .{ .kinds = @splat(.{}) };
            for (kinds) |kind| {
                if (kind.key == 0 or kind.make == null) @compileError("node_copy.Interfaces: 0 is no interface's key, and each has its maker");
                if (kind.traits.cloning) @compileError("node_copy.Interfaces: an interface with cloning steps is created");
                var at: usize = kind.key % slots;
                while (table.kinds[at].key != 0) : (at = (at + 1) % slots) {
                    if (table.kinds[at].key == kind.key) @compileError("node_copy.Interfaces: two interfaces have one key (runtime.interfaceKey)");
                }
                table.kinds[at] = kind;
            }
            return table;
        }
    }

    pub inline fn find(self: *const Interfaces, key: u32) ?*const InterfaceKind {
        var at: usize = key % slots;
        while (self.kinds[at].key != key) : (at = (at + 1) % slots) {
            if (self.kinds[at].key == 0) return null;
        }
        return &self.kinds[at];
    }
};

/// Whether the tree under `copy` is linked as `source`'s is: the same node types in the same
/// places, each copy's parent, sibling and last-child links telling one story. A Debug build asks
/// it once of each clone whose copies were linked by the clone's own append and had no steps
/// (dom.mutation DetachedCopies), in place of the checks "insert" makes of each. No recursion.
pub fn linksAgree(source: *NodeBase, copy: *NodeBase) bool {
    var from = source;
    var to = copy;
    while (true) {
        if (from.node_type != to.node_type or from.child_facts.leaf != to.child_facts.leaf) return false;
        if (from.firstChild()) |child| {
            const child_copy = to.firstChild() orelse return false;
            if (child_copy.parent_node != to or child_copy.previousSibling() != null) return false;
            from = child;
            to = child_copy;
            continue;
        }
        if (to.firstChild() != null) return false;
        while (true) {
            if (from == source) return to == copy;
            const parent = from.parent_node orelse return false;
            const parent_copy = to.parent_node orelse return false;
            if (from.next_sibling) |next| {
                const next_copy = to.next_sibling orelse return false;
                if (next_copy.parent_node != parent_copy or next_copy.previousSibling() != to) return false;
                from = next;
                to = next_copy;
                break;
            }
            if (to.next_sibling != null or parent_copy.lastChild() != to) return false;
            from = parent;
            to = parent_copy;
        }
    }
}

test "Interfaces finds each kind past a collision, and none for another key" {
    const makers = struct {
        fn one(_: *Destination, _: *NodeBase) ?*NodeBase {
            return null;
        }
        fn two(destination: *Destination, _: *NodeBase) ?*NodeBase {
            destination.failure = error.Two;
            return null;
        }
        fn three(destination: *Destination, _: *NodeBase) ?*NodeBase {
            destination.failure = error.Three;
            return null;
        }
    };
    // The first two share a slot, and the third is in the slot after it: the second goes past it.
    const table = comptime Interfaces.init(&.{
        .{ .key = 5, .make = &makers.one },
        .{ .key = 6, .make = &makers.three, .traits = .{ .insertion = true } },
        .{ .key = 5 + Interfaces.slots, .make = &makers.two },
    });
    try std.testing.expectEqual(@as(?Maker, &makers.one), table.find(5).?.make);
    try std.testing.expectEqual(@as(?Maker, &makers.two), table.find(5 + Interfaces.slots).?.make);
    try std.testing.expectEqual(@as(?Maker, &makers.three), table.find(6).?.make);
    try std.testing.expect(table.find(6).?.traits.insertion and !table.find(5).?.traits.insertion);
    try std.testing.expect(table.find(5 + 2 * Interfaces.slots) == null);
    try std.testing.expect(table.find(100) == null);
}
