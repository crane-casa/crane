//! DOM 4.2.10.1 NodeList: nodes in tree order that a page reads by number.
//!
//! Two kinds (DOM 4.2.10, "live" and "static"): a static list is the nodes that were found when it was made, querySelectorAll()'s; a live
//! one is asked of the tree at each read - an element's childNodes and labels, a document's getElementsByName(), the controls or images
//! of a form that have one name. A page's childNodes and labels have no instance (`kept_child_nodes`, `kept_labels`).

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const engine = @import("engine");
const dom = @import("dom");
const live_collections = dom.live_collections;
const invariant = @import("invariant");
const debug_checks = @import("builtin").mode == .debug;
const form_associated = @import("html").form_associated;
const ListNodes = dom.node_holds.ListNodes;
const Answer = dom.node_holds.Answer;
const MemberHold = dom.node_holds.MemberHold;
const NodeMemberHold = dom.node_holds.NodeMemberHold;

pub const State = interfaces.NodeList.State;
const Own = runtime.OwnState(State, InternalState);

pub const ImplError = error{
    NotImplemented,
    InvalidState,
    OutOfMemory,
};

pub const InternalState = struct {
    /// In the list's own State (runtime.OwnState): a page that reads what is in its elements makes a list for each of them, and in a long
    /// page each block that a read of one goes through is one more that is not in the cache (GitHub #864).
    pub const embedded_in_state = true;

    items: Items,

    /// runtime.VTable.trace_held_nodes (the wrapper redesign's P6, design
    /// 4.4 "Holders"): a static list's nodes (Blink's StaticNodeTypeList::
    /// Trace visits nodes_, core/dom/static_node_list.h, Chromium
    /// 131.0.6778.0) and the node a live list is of (LiveNodeListBase traces its
    /// owner node), in the collector's atomic pause. Makes no wrapper.
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const self = Own.get(instance) orelse return;
        switch (self.items) {
            .fixed => |*nodes| nodes.trace(tracer),
            .children, .labels => |*of| of.trace(tracer),
            .elements_by_name => |list| list.document.trace(tracer),
            .of_form => |list| list.of.trace(tracer),
        }
    }

    /// runtime.VTable.ends_plainly: a list of what a search found, whose nodes it does not hold one by one in an array.
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{"length"});
            runtime.endKnowsFields(InternalState, &.{"items"});
        }
        const items: *const Items = &state._embedded.items;
        return items.* == .fixed and items.fixed.endsPlainly();
    }

    pub fn letGo(state: anytype, queue: ?*runtime.gc.DeferredTeardown, instance: *runtime.Instance) void {
        state._embedded.items.fixed.letGo(instance, queue);
    }

    /// Whether the list is its wrapper's alone (the engine adapter's interface_bindings `Outside.lone`): nobody keeps a list of what a
    /// search found and gives it out again, or asks whether its wrapper is gone, as a document and an element ask their live lists.
    pub fn isLone(self: *const InternalState) bool {
        return self.items == .fixed;
    }
};

/// What a list's items are.
///
/// A live list HOLDS the node that it is of (refcount design 5h; WebKit's LiveNodeList keeps `Ref<ContainerNode> m_ownerNode`, its
/// ChildNodeList `Ref<ContainerNode> m_parent`): one counted reference for its life, and its wrapper keeps the node's opaque root
/// (`live_collections.root_slot`).
const Items = union(enum) {
    /// The nodes that the list was given: a static list. It HOLDS them for as long as it lives,
    /// whatever happens to the trees they came from, with no wrapper for each; and it names them to the collector while its
    /// wrapper is kept (`traceHeldNodes`; the wrapper redesign's P6, src/dom/node_holds.zig).
    fixed: ListNodes,
    /// The children of this node: childNodes. It keeps their count and a place among them itself (dom.child_index).
    children: NodeMemberHold,
    /// The labels of this element.
    labels: NodeMemberHold,
    elements_by_name: *ElementsByName,
    of_form: *OfForm,

    /// What the list keeps beside its State, which the collector is told with its wrapper (the V8 adapter's interface_bindings
    /// `StateBlock.outside`), and again when an array of items grew (`liveLength`).
    pub fn outsideBytes(self: *const Items) usize {
        return switch (self.*) {
            .fixed => |*nodes| nodes.outsideBytes(),
            .children, .labels => 0,
            .elements_by_name => |list| @sizeOf(ElementsByName) + list.name.outsideBytes() + list.items.outsideBytes(),
            .of_form => |list| @sizeOf(OfForm) + list.name.len,
        };
    }
};

/// HTML 3.1.3 getElementsByName().
const ElementsByName = struct {
    name: dom.kept_lists.KeptName,
    document: NodeMemberHold = .{},
    cache: live_collections.IndexCache = .{},
    /// The items that the count walked (GitHub #552), valid with `cache`.
    items: live_collections.ItemList = .{},
};

/// What more than one control or image of a form that has a name is read as (HTML 2.6.4.2, a RadioNodeList; 4.10.3).
const OfForm = struct {
    name: []const u8,
    what: enum { controls, images },
    /// The HTMLCollection whose controls they are, which is no node: kept, and not counted. The form itself, whose images they are: a
    /// temporary backing HTMLCollection would have no native owner, codex-lpo Q6.
    of: MemberHold = .{},
};

pub fn initOwn(list: *runtime.Instance, _: std.mem.Allocator, comptime StateType: type, _: anytype) !void {
    Own.createFor(StateType, list).* = .{ .items = .{ .fixed = .{} } };
}

pub fn deinitOwn(list: *runtime.Instance) void {
    const internal = Own.get(list) orelse return;
    const allocator = runtime.allocatorOf(list);
    switch (internal.items) {
        .fixed => |*nodes| nodes.release(allocator),
        .children => |*of| {
            // The node caches its list raw: it lets go of it now.
            if (of.get()) |parent| dom.refcount.childNodesFreed(parent, list);
            of.release(list, live_collections.root_slot);
        },
        .labels => |*of| of.release(list, live_collections.root_slot),
        .elements_by_name => |named| {
            // Before the document, whose last hold this may be.
            named.cache.endList();
            named.document.release(list, live_collections.root_slot);
            named.items.deinit(allocator);
            named.name.deinit(allocator);
            allocator.destroy(named);
        },
        .of_form => |named| {
            named.of.release(list, live_collections.root_slot);
            allocator.free(named.name);
            allocator.destroy(named);
        },
    }
    Own.remove(list);
}

// ============================================================================
// What a list is made (dom.node_lists)
// ============================================================================

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    dom.node_lists.install(.{
        .set_static = &setStatic,
        .set_found = &setFound,
        .lend = &lend,
        .set_again = &setAgain,
        .labels = &makeLabels,
        .named_controls = &makeNamedControls,
        .named_form_images = &makeNamedFormImages,
        .elements_by_name = &makeElementsByName,
        .is_by_name = &isByName,
        .child_nodes = &makeChildNodes,
    });
}

/// `list`, just made and empty, to be of something.
fn emptyList(list: *runtime.Instance) error{InvalidState}!*InternalState {
    const internal = Own.get(list) orelse return error.InvalidState;
    return if (internal.items == .fixed and internal.items.fixed.len == 0) internal else error.InvalidState;
}

fn setStatic(list: *runtime.Instance, nodes: []const *runtime.Instance) anyerror!void {
    try (try emptyList(list)).items.fixed.hold(runtime.allocatorOf(list), nodes);
}

fn setFound(list: *runtime.Instance, searched: *dom.NodeBase, found: *std.ArrayList(*dom.NodeBase), borrowed: bool) anyerror!void {
    try (try emptyList(list)).items.fixed.take(runtime.allocatorOf(list), list, searched, found, borrowed);
}

fn lend(list: *runtime.Instance) ?Answer {
    const internal = Own.get(list) orelse return null;
    return if (internal.items == .fixed) internal.items.fixed.lend() else null;
}

fn setAgain(list: *runtime.Instance, searched: *dom.NodeBase, answer: *const Answer) anyerror!void {
    try (try emptyList(list)).items.fixed.takeAgain(runtime.allocatorOf(list), list, searched, answer);
}

/// DOM 4.4 childNodes: "a NodeList rooted at this matching only children".
fn makeChildNodes(list: *runtime.Instance, parent: *runtime.Instance) anyerror!void {
    const internal = try emptyList(list);
    internal.items = .{ .children = .{} };
    internal.items.children.take(list, parent, live_collections.root_slot);
}

fn makeLabels(list: *runtime.Instance, element: *runtime.Instance) anyerror!void {
    const internal = try emptyList(list);
    internal.items = .{ .labels = .{} };
    internal.items.labels.take(list, element, live_collections.root_slot);
}

fn makeElementsByName(list: *runtime.Instance, document: *runtime.Instance, name: dom.kept_lists.Name) anyerror!void {
    const internal = try emptyList(list);
    const allocator = runtime.allocatorOf(list);
    const named = try allocator.create(ElementsByName);
    errdefer allocator.destroy(named);
    named.* = .{ .name = try .init(allocator, name) };
    internal.items = .{ .elements_by_name = named };
    named.document.take(list, document, live_collections.root_slot);
}

/// Whether `list` is the one of what is asked, which is always a getElementsByName() (dom.node_lists.keptByName). One of an heir of
/// NodeList's is none.
fn isByName(list: *const runtime.Instance, asked: *const dom.kept_lists.Asked) bool {
    if (list.vtable != &interfaces.NodeList.vtable) return false;
    const internal = Own.ofState(@ptrCast(@alignCast(list.state))) orelse return false;
    if (internal.items != .elements_by_name) return false;
    const named = internal.items.elements_by_name;
    return named.document.hold.node == asked.instance and named.name.is(asked.name);
}

fn makeNamedControls(list: *runtime.Instance, collection: *runtime.Instance, name: []const u8) anyerror!void {
    try makeOfForm(list, collection, name, .controls);
}

fn makeNamedFormImages(list: *runtime.Instance, form: *runtime.Instance, name: []const u8) anyerror!void {
    try makeOfForm(list, form, name, .images);
}

fn makeOfForm(list: *runtime.Instance, of: *runtime.Instance, name: []const u8, what: @FieldType(OfForm, "what")) !void {
    const internal = try emptyList(list);
    const allocator = runtime.allocatorOf(list);
    const named = try allocator.create(OfForm);
    errdefer allocator.destroy(named);
    named.* = .{ .name = try allocator.dupe(u8, name), .what = what };
    internal.items = .{ .of_form = named };
    named.of.take(list, of, live_collections.root_slot);
}

// ============================================================================
// Direct members (codegen direct_members.zig)
// ============================================================================

// The lists that the direct members give an item of: a static one, whose nodes it holds; a node's childNodes, whose parent keeps the count
// and a place (dom.child_index); and getElementsByName's, while nothing has changed since its items were counted. The other live lists'
// are the generic callback's. `inline`: "an item, no item, or ask the generic callback" is three answers, which a function returns
// through memory.

/// `length`. It answers for every list, so V8's optimized code calls it with no callback of the binding's
/// (engines/v8 direct_members.fastOf). What it does for a list that is walked - the walk, the array of what it found, the note of that
/// array's size, a number added to another (engine.instanceStorageChanged) - reaches nothing of V8's.
pub inline fn direct_length(list: dom.WithState(State)) u32 {
    const internal = Own.ofState(list.state) orelse return 0;
    return switch (internal.items) {
        .fixed => |*nodes| nodes.len,
        .children => |*of| kept_child_nodes.kept_direct_length(of.treeNode() orelse return 0),
        // Counted, and nothing changed since.
        .elements_by_name => if (countedItems(internal)) |items| @intCast(items.len) else walkedLength(list.instance),
        else => walkedLength(list.instance),
    };
}

/// `item(index)`, and `list[index]`.
pub inline fn direct_item(state: *const State, index: u32) error{AskGeneric}!?*const dom.NodeBase {
    dom.work_counts.add(.list_items);
    const internal = Own.ofState(state) orelse return error.AskGeneric;
    switch (internal.items) {
        .fixed => |*nodes| return nodes.baseAt(index),
        .children => |*of| return kept_child_nodes.itemHere(of.treeNode() orelse return null, index),
        else => {
            const items = countedItems(internal) orelse return error.AskGeneric;
            if (index >= items.len) return null;
            if (items[index].get()) |item| return dom.node_base.ofState(item.state);
            return error.AskGeneric;
        },
    }
}

/// The items from `from` on, for who takes them all (codegen direct_members.zig `Entry.whole`): as many as `nodes` has room for, and how
/// many there were; none past the end, and none of a list that is to be asked for each.
pub fn direct_item_run(state: *const State, from: u32, nodes: []*const dom.NodeBase) u32 {
    const internal = Own.ofState(state) orelse return 0;
    return switch (internal.items) {
        .fixed => |*fixed| fixed.run(from, nodes),
        .children => |*of| kept_child_nodes.kept_direct_item_run(of.treeNode() orelse return 0, from, nodes),
        else => live_collections.runOf(countedItems(internal) orelse return 0, from, nodes),
    };
}

/// The first index from `from` on whose item is `node`, or null where the list has none (`Entry.whole`). A child of the list's parent
/// knows its own place there, so nothing is compared with the items before it.
pub fn direct_item_place(state: *const State, node: *const dom.NodeBase, from: u32) error{AskGeneric}!?u32 {
    const internal = Own.ofState(state) orelse return error.AskGeneric;
    switch (internal.items) {
        .fixed => |*nodes| return nodes.placeOf(node, from),
        .children => |*of| return kept_child_nodes.kept_direct_item_place(of.treeNode() orelse return null, node, from),
        else => return live_collections.placeOf(countedItems(internal) orelse return error.AskGeneric, node, from),
    }
}

/// The items of a getElementsByName list as its count walked them, when they are the tree's still: `prepareCache`'s first
/// test, `liveItem`'s kept list. Null: the generic callback walks.
inline fn countedItems(internal: *const InternalState) ?[]const live_collections.Link {
    if (internal.items != .elements_by_name) return null;
    const named = internal.items.elements_by_name;
    const document = named.document.treeNode() orelse return null;
    return if (named.items.complete and named.cache.freshList(document)) named.items.items.items else null;
}

/// `childNodes` as the page has it: a list with no instance (codegen held_results.zig, "Kept objects"), each of whose members is a function
/// of the node it is of. What lasts is the node's own, the number of its children and a place among them (dom.child_index), so a list that
/// has an instance - an isolated world's - asks here too.
pub const kept_child_nodes = struct {
    pub fn kept_get_length(node: *runtime.Instance) anyerror!u32 {
        return kept_direct_length(dom.node_base.ofState(node.state));
    }

    pub fn kept_call_item(node: *runtime.Instance, index: u32) anyerror!?*runtime.Instance {
        return (itemHere(dom.node_base.ofState(node.state), index) orelse return null).registeredInstance();
    }

    pub inline fn kept_direct_length(node: *const dom.NodeBase) u32 {
        return dom.child_index.lengthHere(@constCast(node));
    }

    pub inline fn kept_direct_item(node: *const dom.NodeBase, index: u32) error{AskGeneric}!?*const dom.NodeBase {
        dom.work_counts.add(.list_items);
        return itemHere(node, index);
    }

    inline fn itemHere(node: *const dom.NodeBase, index: u32) ?*const dom.NodeBase {
        return dom.child_index.itemHere(@constCast(node), index);
    }

    pub fn kept_direct_item_run(node: *const dom.NodeBase, from: u32, nodes: []*const dom.NodeBase) u32 {
        return dom.child_index.run(@constCast(node), from, nodes);
    }

    pub fn kept_direct_item_place(node: *const dom.NodeBase, child: *const dom.NodeBase, from: u32) error{AskGeneric}!?u32 {
        if (child.parent_node != node) return null;
        const place = dom.child_index.indexOf(@constCast(node), @constCast(child));
        return if (place < from) null else place;
    }
};

/// `labels` of a control as the page has it: a list with no instance (codegen held_results.zig, "Kept objects"), each of whose members is a
/// function of the control. The labels that a look through its tree found are with the control (dom.node_rare_data `found_list`) for as long as
/// its document's tree is what it was, whose version every change moves that can give a label another control: of the tree, of an `id`, a
/// `for` or a `type`, and the upgrade of a form-associated custom element (dom.refcount.formAssociationChanged).
pub const kept_labels = struct {
    pub fn kept_get_length(node: *runtime.Instance) anyerror!u32 {
        return kept_direct_length(dom.node_base.ofState(node.state));
    }

    pub fn kept_call_item(node: *runtime.Instance, index: u32) anyerror!?*runtime.Instance {
        const labels = labelsOf(dom.node_base.ofState(node.state));
        return if (index < labels.len) labels[index].get() else null;
    }

    pub inline fn kept_direct_length(node: *const dom.NodeBase) u32 {
        return @intCast(labelsOf(node).len);
    }

    pub inline fn kept_direct_item(node: *const dom.NodeBase, index: u32) error{AskGeneric}!?*const dom.NodeBase {
        dom.work_counts.add(.list_items);
        const labels = labelsOf(node);
        return if (index < labels.len) dom.node_base.ofState((labels[index].get() orelse return error.AskGeneric).state) else null;
    }

    pub fn kept_direct_item_run(node: *const dom.NodeBase, from: u32, nodes: []*const dom.NodeBase) u32 {
        return live_collections.runOf(labelsOf(node), from, nodes);
    }

    pub fn kept_direct_item_place(node: *const dom.NodeBase, label: *const dom.NodeBase, from: u32) error{AskGeneric}!?u32 {
        return live_collections.placeOf(labelsOf(node), label, from);
    }

    inline fn labelsOf(node: *const dom.NodeBase) []const live_collections.Link {
        // One that a page has just made is in no label, and has none in it.
        if (node.parent_node == null and node.firstChild() == null) return &.{};
        if (dom.node_rare_data.get(node.rare, .found_list)) |found| if (found.stands(node)) {
            if (comptime debug_checks) if (found.isChecked()) check(node, found.elements.slice());
            return found.elements.slice();
        };
        return lookAgain(@constCast(node));
    }

    noinline fn lookAgain(node: *dom.NodeBase) []const live_collections.Link {
        dom.work_counts.add(.lists_filled);
        const context = node.rareContext();
        // With no memory for what it finds a list has nothing to say.
        const found = dom.node_rare_data.ensureOwn(context, &node.rare, .found_list) catch return &.{};
        found.clear();
        const lasts = found.begin(.tree, node, .{});
        const kept = found.outsideBytes();
        const filled = if (form_associated.findLabels(context.allocator, &found.elements, node.instance())) |_| true else |_| false;
        if (context.memory) |memory| memory.add(found.outsideBytes() - kept);
        // What is not all of them is no answer to keep.
        if (!filled or !lasts) found.seen = .{};
        return found.elements.slice();
    }

    /// Debug: labels that are said to stand are those that a look finds now.
    fn check(node: *const dom.NodeBase, kept: []const live_collections.Link) void {
        const allocator = node.rareContext().allocator;
        var now: live_collections.LinkList = .{};
        defer now.deinit(allocator);
        form_associated.findLabels(allocator, &now, node.instance()) catch return;
        invariant.assert(now.len == kept.len, @src());
        for (now.slice(), kept) |a, b| invariant.assert(a.instance == b.instance, @src());
    }
};

pub fn get_length(instance: *runtime.Instance) anyerror!u32 {
    return direct_length(.{ .instance = instance, .state = instance.getState(State) });
}

/// `item(index)`: the node at `index`, or null where the list has none.
pub fn call_item(instance: *runtime.Instance, index: u32) anyerror!?*runtime.Instance {
    const internal = Own.get(instance) orelse return null;
    return switch (internal.items) {
        .fixed => |*nodes| nodes.get(index),
        .children => |*of| kept_child_nodes.kept_call_item(of.get() orelse return null, index),
        .labels => |*of| {
            const allocator = runtime.allocatorOf(instance);
            const labels = labelsNow(allocator, of);
            defer allocator.free(labels);
            return if (index < labels.len) labels[index] else null;
        },
        .elements_by_name => |named| {
            var walk = NameWalk.init(prepareCache(named) orelse return null, &named.name);
            return named.items.item(&named.cache, &walk, index);
        },
        .of_form => |named| {
            var count: u32 = 0;
            return itemOfForm(named, index, &count);
        },
    };
}

// ============================================================================
// Live lists whose items are walked
// ============================================================================

noinline fn walkedLength(of: *const runtime.Instance) u32 {
    const list = @constCast(of);
    const internal = Own.get(list) orelse return 0;
    switch (internal.items) {
        .fixed => |*nodes| return nodes.len,
        .children => |*parent| return kept_child_nodes.kept_direct_length(parent.treeNode() orelse return 0),
        .labels => |*element| {
            const allocator = runtime.allocatorOf(list);
            const labels = labelsNow(allocator, element);
            defer allocator.free(labels);
            return @intCast(labels.len);
        },
        .elements_by_name => |named| {
            var walk = NameWalk.init(prepareCache(named) orelse return 0, &named.name);
            const kept = named.items.outsideBytes();
            const length = named.items.count(&named.cache, runtime.allocatorOf(list), &walk);
            // The array the count filled grew: the engine counts what this
            // list's wrapper keeps alive again (GitHub #321).
            if (named.items.outsideBytes() != kept) engine.instanceStorageChanged(list);
            return length;
        },
        .of_form => |named| {
            var count: u32 = 0;
            _ = itemOfForm(named, null, &count);
            return count;
        },
    }
}

/// The labels of the element that `of` holds, the caller's to free. Asked at each read: which element a label is for can change with no
/// change of the tree.
fn labelsNow(allocator: std.mem.Allocator, of: *const NodeMemberHold) []*runtime.Instance {
    dom.work_counts.add(.lists_filled);
    return form_associated.labelsOf(allocator, of.get() orelse return &.{}) catch &.{};
}

/// Item `wanted` of a list of what a form names, or null after a look at each, which `count` counts. Asked at each read: a name and a form
/// owner can change with no change of the tree.
fn itemOfForm(named: *const OfForm, wanted: ?u32, count: *u32) ?*runtime.Instance {
    const of = named.of.get() orelse return null;
    if (runtime.instance_lifecycle.isCleanedUp(of)) return null;
    switch (named.what) {
        .controls => {
            const length = interfaces.HTMLCollection.get_length(of) catch return null;
            for (0..length) |index| {
                const element = (interfaces.HTMLCollection.call_item(of, @intCast(index)) catch null) orelse continue;
                if (isWanted(element, named.name, wanted, count)) return element;
            }
        },
        // HTML form named getter step 2: image candidates in tree order.
        .images => {
            var held = form_associated.heldBy(of);
            while (held.next()) |element| {
                if (element.stateAs(interfaces.HTMLImageElement.State) == null) continue;
                if (isWanted(element, named.name, wanted, count)) return element;
            }
        },
    }
    return null;
}

/// Whether `element` is item `wanted` of those with the name `name`, of which `count` came before it.
fn isWanted(element: *runtime.Instance, name: []const u8, wanted: ?u32, count: *u32) bool {
    if (!form_associated.hasControlName(element, name)) return false;
    if (count.* == wanted) return true;
    count.* += 1;
    return false;
}

/// The document of `named` while it stands, with the cache one that may be read: begun again, and the items that were counted under it
/// dropped, when an element came or went, or the name of one is another (dom.list_watch).
fn prepareCache(named: *ElementsByName) ?*runtime.Instance {
    const document = named.document.get() orelse {
        named.cache.endList();
        named.items.drop();
        return null;
    };
    const base = dom.node_base.ofState(document.state);
    if (named.cache.freshList(base)) return document;
    dom.work_counts.add(.lists_filled);
    named.items.drop();
    named.cache.beginList(base, .{ .of = .{ .name = true } });
    return document;
}

/// HTML 3.1.3 getElementsByName: "all the HTML elements in that document
/// that have a name attribute whose value is identical to the elementName
/// argument, in tree order" - a present name="" matches "", a missing name
/// never does (Blink NameNodeList::ElementMatches, name_node_list.cc; WebKit
/// NameNodeList::elementMatches; Gecko Document::MatchNameAttribute).
///
/// The walk (dom.descendant_elements) follows the document's own tree links
/// (light tree only, so no shadow tree and no template contents) and asks
/// each element two numbers: its attribute named `name`, and whether that
/// attribute's value is the wanted one. The name's bytes are compared with no
/// element's (lane sel667 round 7); it read each node through
/// get_firstChild, get_nextSibling, get_namespaceURI and call_getAttributeNS,
/// two DOMStrings allocated per element (GitHub #552's profile), and then
/// each through its Instance, by bytes.
const NameWalk = struct {
    root_instance: *runtime.Instance,
    name: *const dom.kept_lists.KeptName,
    /// The root's tree node, the reader of its Browser's elements and the
    /// wanted value's number, filled on the walk's first step (`prepare`): a
    /// list whose kept items answer the read never walks, and pays for none
    /// of them (lane gebn1, GitHub #595).
    root: *dom.NodeBase = undefined,
    reader: dom.element_data.NodeReader = undefined,
    wanted: dom.attribute_values.ValueId = undefined,
    prepared: bool = false,

    fn init(root: *runtime.Instance, name: *const dom.kept_lists.KeptName) NameWalk {
        return .{ .root_instance = root, .name = name };
    }

    /// False when no element is named so: no attribute of the Browser has
    /// the value.
    fn prepare(self: *@This()) bool {
        if (self.prepared) return true;
        const scope = runtime.BrowserScope.ofInstance(self.root_instance);
        self.root = dom.instance_bridge.getNodeBase(@ptrCast(self.root_instance)) orelse return false;
        self.reader = dom.element_data.NodeReader.of(scope) orelse return false;
        var room: dom.kept_lists.KeptName.Room = undefined;
        self.wanted = if (self.name.len == 0) .empty else (dom.attribute_values.tableOf(scope) orelse return false).find(self.name.bytes(&room)) orelse return false;
        self.prepared = true;
        return true;
    }

    pub fn first(self: *@This()) ?*runtime.Instance {
        if (!self.prepare()) return null;
        return self.seek(self.root);
    }
    pub fn next(self: *@This(), node: *runtime.Instance) ?*runtime.Instance {
        if (!self.prepare()) return null;
        return self.seek(dom.instance_bridge.getNodeBase(@ptrCast(node)) orelse return null);
    }
    /// The first of them after `start` in tree order.
    fn seek(self: *const @This(), start: *dom.NodeBase) ?*runtime.Instance {
        const root = self.root;
        const reader = self.reader;
        const wanted = self.wanted;
        var at = start;
        while (dom.descendant_elements.elementAfter(at, root)) |node| {
            at = node;
            const data = reader.viewOf(node);
            if (dom.descendant_elements.hasValue(data, "name", wanted) and data.name.isHtml()) return node.instance();
        }
        return null;
    }
};
