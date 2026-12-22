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
//! WHICH copies (`Destination.kindOf`): the source is in the document the copy is for, and it is a
//! Text or a Comment, or an element that is "uncustomized" - so no definition matched when it was
//! made, and none can: DOM "create an element" step 6 gives an HTML element with a valid custom
//! element name or an is value the state "undefined" - whose registry is its document's or none,
//! and whose kind has no cloning steps. Every other copy (another document, importNode's and a
//! template's among them, a scoped registry, a custom element name, a template, an input) goes
//! through "create an element" as before.
const std = @import("std");
const builtin = @import("builtin");
const runtime = @import("runtime");
const invariant = @import("invariant");
const attribute_change_steps = @import("attribute_change_steps.zig");
const custom_elements = @import("custom_elements.zig");
const element_data = @import("element_data.zig");
const inspector_probes = @import("inspector_probes.zig");
const instance_bridge = @import("instance_bridge.zig");
const interfaces = @import("interfaces");
const node_base = @import("node_base.zig");
const node_steps = @import("node_steps.zig");
const refcount = @import("refcount.zig");
const NodeBase = node_base.NodeBase;

/// Makes `source`'s copy: its interface's construction chain, given a `Birth`. Null when it failed,
/// with the error in `destination.failure`: a pointer and no error union, which a call through a
/// pointer would return in memory.
pub const Maker = *const fn (destination: *Destination, source: *NodeBase) ?*NodeBase;

/// What a copy is born with: its source, and what its clone read once.
pub const Birth = struct {
    destination: *Destination,
    /// The source's NodeBase: a live node the clone reached through its tree.
    source: *NodeBase,

    /// The copy's NodeBase, as Node's own construction step writes it: a new node's, with the node
    /// document, the custom element state and the registry's place its source has. `live` is its
    /// chain's live bits so far.
    pub inline fn nodeBase(self: Birth, node_type: u16, live: u8) NodeBase {
        const element: NodeBase.ElementBits = if (node_type != NodeBase.ELEMENT_NODE) .{} else .{
            .custom_element_state = self.source.element.custom_element_state,
            .registry_place = self.source.element.registry_place,
        };
        return .{
            .node_type = @intCast(node_type),
            .live = live,
            .element = element,
            .document_word = self.destination.word,
            .document_generation = self.destination.generation,
        };
    }

    /// The source element's own data: its name record and its attribute list.
    pub inline fn sourceData(self: Birth) *element_data.ElementData {
        return self.destination.dataOf(self.source);
    }
};

/// The document a clone's copies are made in, with what every copy asks of it and of its Browser.
/// None of that can change while a clone runs: no script does (mutation.appendClonedChild).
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
    /// Where an element's data is from its NodeBase.
    reader: element_data.NodeReader,
    interfaces: *const Interfaces,
    /// Whether an element whose registry is its document's keeps one: the document's registry is a
    /// global one (DOM "clone a single node" steps 2.1.1-2.1.2 then give the copy the same).
    has_registry: bool,
    /// Whether some cloning step is for a source with no rare data.
    plain_cloning_steps: bool,
    /// What the attribute change steps of the copies ask of the document.
    copies: attribute_change_steps.Copies,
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
        const registry = interfaces.Document.get_customElementRegistry(document) catch null;
        return .{
            .ctx = ctx,
            .scope = scope,
            .bridge = scope.existingTable(.node_bases, instance_bridge.Bridge) orelse return null,
            .counts = refcount.documentCounts(document) orelse return null,
            .word = @intFromPtr(document),
            .generation = runtime.SlabAllocator.generationOf(document),
            .reader = element_data.NodeReader.of(scope) orelse return null,
            .interfaces = custom_elements.copyMakers() orelse return null,
            .has_registry = custom_elements.effectiveGlobal(registry) != null,
            .plain_cloning_steps = node_steps.cloningMayActOnPlain(base),
            .copies = .{ .document = document },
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

    inline fn dataOf(self: *const Destination, node: *const NodeBase) *element_data.ElementData {
        return @constCast(self.reader.viewOf(node).data);
    }

    /// Whether some attribute of the element `source` has a change step that can act on its copy
    /// (attribute_change_steps.actsOnCopy).
    pub inline fn attributesAct(self: *Destination, source: *const NodeBase) bool {
        const view = self.reader.viewOf(source);
        const entries = view.data.stored();
        if (entries.len == 0) return false;
        const tables: element_data.Tables = .of(self.scope);
        for (entries) |entry| {
            if (attribute_change_steps.actsOnCopy(&self.copies, view.name, tables, entry)) return true;
        }
        return false;
    }

    /// What makes the copy of `source` from it, or null when "create an element", or the type's own
    /// construction, does. `fallback_registry` is "clone a node"'s, for an element with none.
    pub inline fn kindOf(self: *const Destination, source: *const NodeBase, fallback_registry: ?*runtime.Instance) ?*const InterfaceKind {
        if (source.document_word != self.word or source.document_generation != self.generation) return null;
        switch (source.node_type) {
            NodeBase.ELEMENT_NODE => {
                if (source.element.customElementState() != .uncustomized) return null;
                switch (source.element.registry_place) {
                    // Step 2.1.1 takes the fallback for an element with no registry.
                    .none => if (fallback_registry != null) return null,
                    .node_document => if (!self.has_registry) return null,
                    .rare => return null,
                }
            },
            NodeBase.TEXT_NODE, NodeBase.COMMENT_NODE => {},
            else => return null,
        }
        return self.interfaces.find(source.instance().vtable.interface_key);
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
