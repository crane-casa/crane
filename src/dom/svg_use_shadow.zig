//! SVG 2 5.5.1: the use-element shadow tree.
//!
//! Spec: https://svgwg.org/svg2-draft/struct.html#UseShadowTree
//!
//! "When the user agent successfully resolves a use element to identify a
//! referenced element, the user agent must create a use-element shadow tree
//! whose host is the use element itself": each node of the referenced
//! subtree cloned (an element instance), the instance root a child of the
//! shadow root; "all mutations to the referenced document subtree are
//! reflected in the shadow tree"; an unresolved or invalid reference
//! discards the tree; "a set of references that directly or indirectly
//! reference a element to create a circular dependency is an invalid
//! circular reference"; "within a use-element shadow tree, script elements
//! are inert".
//!
//! As the browsers build it (Blink core/svg/svg_use_element.cc at chromium
//! ff9fc9b21d25; WebKit Source/WebCore/svg/SVGUseElement.cpp; reproduced,
//! not copied):
//!   - the shadow root is a closed user-agent shadow root
//!     (Element::CreateUserAgentShadowRoot / ensureUserAgentShadowRoot):
//!     script never reaches it through `shadowRoot`, events from the
//!     instances are retargeted to the use element;
//!   - a rebuild is scheduled, never run inside the mutation that asked for
//!     it (Blink InvalidateShadowTree -> ScheduleShadowTreeRecreation, run at
//!     the next style update; WebKit invalidateShadowTree likewise). Crane
//!     queues one element task per use element (coalesced while pending);
//!   - a rebuild clears the shadow root and clones the referenced element
//!     anew (Blink BuildPendingResource -> DetachShadowTree +
//!     AttachShadowTree), skipping it when an ancestor use is about to
//!     replace this one;
//!   - every SVG element of the referenced subtree is instanced but
//!     foreignObject, and no element outside SVG is (`isLeftOut`, which
//!     cites the browsers: SVG 2's "any valid SVG document subtree" as
//!     Firefox ships it, less what all three leave out). Crane clones node by
//!     node and leaves those subtrees out, where Blink and Gecko deep-clone
//!     and remove them (PostProcessInstanceTree, RemoveForbiddenNodes):
//!     nothing left out is ever created. What an instance must not do is the
//!     algorithms' own: "script elements are inert" (prepare the script
//!     element returns for one, html/script_execution.zig) and a style
//!     element makes no sheet (html/style_block.zig), both through
//!     `isInUseTree`;
//!   - a reference is circular when the referenced element is the use
//!     element or a shadow-including ancestor of it, or when an ancestor
//!     (through shadow hosts) carries the referenced element's id in the
//!     same document (HasCycleUseReferencing): nested uses stop there;
//!   - a mutation of the referenced subtree (children, character data,
//!     attributes) invalidates the use elements built from it
//!     (SVGElement::InvalidateInstances); a mutation of the instances does
//!     not; an element gaining or losing the referenced id re-resolves the
//!     reference (the id observer, ObserveTarget);
//!   - a reference into another document clones from that document once its
//!     download completes (ResourceNotifyFinished; style/svg_resources.zig).
//!
//! SVG 2 5.5.3's style scoping: `ruleSourceOf` names the sheets that match a
//! use-element shadow tree's instances - a tree of the use element's
//! document, or the other document the tree was cloned from (the style
//! engine, style/engine.zig collectMatched, matches them).
//!
//! Not done here (queued, integrator 2026-11-28 7:12 AM ET): the width/height
//! transfer to an svg or symbol instance root (5.5.2, layout), and Blink's
//! copying of non-markup event listeners to instances (Blink only).
//!
//! The document keeps, per use element with a tree, weak links
//! (same_object.Link) to the use and the element it was cloned from: what a
//! mutation is checked against. It holds nothing alive. The use element
//! holds its shadow root (Element's shadow root slot, a traced edge); a
//! queued rebuild holds the use element (node_holds.ElementTask).
//!
//! A page draws its icons so, a hundred of them easily, and changes other things all the time. Every change was held against each use
//! element, by a walk up from the changed node, and one that may move an ID queued a check of each: an insertion in a page of a hundred icons
//! cost 87 times Chrome's (GitHub #1140). A change asks from its own side now, as the browsers do:
//!   - only SVG's elements are ever in what a use element shows, so a change of any other, or of what it holds, asks nothing (Blink's
//!     SVGElement::InvalidateInstances runs from SVGElement::AttributeChanged and SVGElement::ChildrenChanged, WebKit's from
//!     SVGElement::attributeChanged; Gecko's SVGUseElement is a mutation observer on the referenced element, which hears of its
//!     subtree alone);
//!   - one of an SVG element looks for a referenced element above it, which is marked (NodeBase.ChildFacts.of_type), and holds the use
//!     elements against it only when there is one;
//!   - an ID that comes to a tree or leaves it, or moves to another element, is told by the tree's own map of them (tree_ordered_map), and only
//!     the use elements that name that very one look again (Blink's IdTargetObserverRegistry::NotifyObservers, WebKit's
//!     SVGTreeScopeResources, Gecko's IDTracker).

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const webidl = @import("webidl");
const typedefs = @import("typedefs");
const NodeBase = @import("node_base.zig").NodeBase;
const instance_bridge = @import("instance_bridge.zig");
const document_internals = @import("document_internals.zig");
const same_object = @import("same_object.zig");
const node_holds = @import("node_holds.zig");
const element_data = @import("element_data.zig");
const custom_elements = @import("custom_elements.zig");
const encoding_parse = @import("encoding_parse.zig");
const mutation = @import("mutation.zig");
const attribute_values = @import("attribute_values.zig");
const work_counts = @import("work_counts.zig");
const ValueId = attribute_values.ValueId;
const svg_resources = @import("style/svg_resources.zig");
const document_animations = @import("smil/document_animations.zig");
const developer_console = @import("developer_console.zig");
const tree_ordered_map = @import("tree_ordered_map.zig");

const Instance = runtime.Instance;
const Allocator = std.mem.Allocator;
const log = std.log.scoped(.svg_use_shadow);

const svg_namespace = "http://www.w3.org/2000/svg";

/// A document's use elements with a tree (built, or resolved to nothing in
/// the same document - an element that later takes the id builds one).
pub const DocumentState = struct {
    /// Keyed by the use element, which its entry's weak link says is still that one.
    entries: std.AutoArrayHashMapUnmanaged(*Instance, Entry) = .empty,
    /// The IDs that `entries` name. Each is held here, so that its number is no other text's.
    ids: std.AutoArrayHashMapUnmanaged(ValueId, Named) = .empty,
    /// The Browser that they are held in; null before the first.
    scope: ?*runtime.BrowserScope = null,
    /// How many `entries` there may be before the ones whose use element is gone are looked for (one that leaves its document says so,
    /// `forget`; one that ends with its tree does not).
    sweep_at: usize = 16,
    /// How many nodes the trees of `entries` have together (`Entry.made`), and how many they may.
    made: usize = 0,
    most_made: usize = most_instances,
    said_limit: bool = false,
    /// The use elements whose tree was cloned from another document, with
    /// that document, whose sheets match the instances (SVG 2 5.5.3,
    /// `ruleSourceOf`): weak links, keyed by the use element for the style
    /// engine's lookup.
    external: std.AutoArrayHashMapUnmanaged(*Instance, External) = .empty,

    pub fn deinit(self: *DocumentState, allocator: Allocator) void {
        if (self.scope) |scope| for (self.ids.keys()) |id| attribute_values.release(scope, id);
        self.entries.deinit(allocator);
        self.ids.deinit(allocator);
        self.external.deinit(allocator);
    }

    /// One entry more of `document`'s names `id`, `.empty` for none.
    fn name(self: *DocumentState, allocator: Allocator, document: *NodeBase, scope: *runtime.BrowserScope, id: ValueId) Allocator.Error!void {
        if (id == .empty) return;
        const named = try self.ids.getOrPutValue(allocator, id, .{});
        named.value_ptr.names += 1;
        if (named.value_ptr.names != 1) return;
        self.scope = scope;
        attribute_values.retain(scope, id);
        document.documentBits().use_ids |= bitOf(id);
    }

    /// One less does.
    fn unname(self: *DocumentState, document: *NodeBase, id: ValueId) void {
        const named = self.ids.getPtr(id) orelse return;
        named.names -= 1;
        if (named.names != 0) return;
        _ = self.ids.swapRemove(id);
        attribute_values.release(self.scope.?, id);
        var bits: u32 = 0;
        for (self.ids.keys()) |left| bits |= bitOf(left);
        document.documentBits().use_ids = bits;
    }
};

/// The most nodes that the use elements of one document make together. One that would go beyond shows nothing, as one whose reference is invalid does, and the console says so once. SVG 2 says
/// no number: docs/deviations.md, "the nodes that use elements make", has what Chrome, Firefox and Safari do and why Crane does not.
pub const most_instances = 1_000_000;

/// A test's own `most_instances` for `document`.
pub fn limitInstances(document: *Instance, most: usize) void {
    (stateOf(document, true) orelse return).most_made = most;
}

/// The bit that `id` chooses of the document's word of the IDs that its use elements name (NodeBase.DocumentBits.use_ids).
pub inline fn bitOf(id: ValueId) u32 {
    return @as(u32, 1) << @truncate(@backingInt(id));
}

/// One ID that use elements name, or animations.
const Named = struct {
    /// How many do.
    names: u32 = 0,
    /// An element came to have it, or has it no more, and they have not been asked since.
    moved: bool = false,
};

const External = struct {
    use: same_object.Link,
    /// The document the use element's tree was cloned from.
    document: same_object.Link,
};

const Entry = struct {
    use: same_object.Link,
    /// The same-document element the tree was cloned from; null for none or
    /// for another document's (which no mutation of this one reaches).
    target: ?same_object.Link,
    /// The ID that a reference into this document names (`DocumentState.ids`); `.empty` for none.
    id: ValueId,
    /// What is still to be done for it, by its task or by a read that comes first (`instanceRootOf`); null for nothing.
    waits: ?Reason = null,
    /// How many nodes its tree has.
    made: usize = 0,
    /// A task of the loop comes for it. It has nothing to do where a read came first. (Nobody looks for it: that is a walk over all that wait, and each of a page's
    /// icons looked through the others.)
    is_queued: bool = false,
};

/// Why a rebuild was asked for.
pub const Reason = enum {
    /// The reference or the referenced subtree changed: build again.
    full,
    /// An id may have moved: build again only if the reference now resolves
    /// to another element.
    check,
};

// ============================================================================
// Scheduling
// ============================================================================

/// SVG 2 5.5.1 for `use`: its shadow tree is (re)built in a task, unless a
/// rebuild is already queued (a full one wins over a check).
pub fn invalidate(use: *Instance, reason: Reason) void {
    const node = instance_bridge.getNodeBase(use) orelse return;
    if (!node.is_connected) return;
    const document = (node.getNodeDocument() orelse return).registeredInstance() orelse return;
    const state = stateOf(document, true) orelse return;
    tell(entryOf(state, document, use) catch return log.debug("a use shadow tree rebuild was not queued: out of memory", .{}), reason);
}

/// `invalidate` for the use element of `entry`.
fn tell(entry: *Entry, reason: Reason) void {
    if (!entry.use.isLive()) return;
    if (!entry.is_queued and !RebuildTask.queue(.{entry.use.instance}, .{})) return log.debug("a use shadow tree rebuild was not queued", .{});
    entry.is_queued = true;
    if (entry.waits != .full) entry.waits = reason;
}

/// `use` left `document` (removed from it, or adopted into another): no
/// rebuild runs for it there, and no mutation of `document` reaches it
/// (Blink SVGUseElement::RemovedFrom: ClearResourceReference +
/// CancelShadowTreeRecreation).
pub fn forget(use: *Instance, document: *Instance) void {
    const state = stateOf(document, false) orelse return;
    if (state.entries.fetchSwapRemove(use)) |gone| {
        if (instance_bridge.getNodeBase(document)) |base| state.unname(base, gone.value.id);
        state.made -= gone.value.made;
    }
    _ = state.external.swapRemove(use);
}

const RebuildPayload = struct {
    pub const held_count = 1;
    /// Queued given the element's relevant global, as before lane
    /// queuetask1's batch 2: the use element's shadow tree rebuild is no
    /// HTML element task, and nothing observable separates the two readings.
    pub const queued_given_relevant_global = true;
    /// No spec step queues it (Blink and WebKit rebuild at their next style
    /// update); a DOM change asked for it, so the DOM manipulation task
    /// source.
    pub const task_source: runtime.EventLoopTask.Source = .dom_manipulation;

    pub fn steps(_: *RebuildPayload, held: []const node_holds.TaskHold) void {
        const use = held[0].get() orelse return;
        const document = (interfaces.Node.get_ownerDocument(use) catch return) orelse return;
        const entry = entryFor(stateOf(document, false) orelse return, use) orelse return;
        entry.is_queued = false;
        rebuild(use, .shown) catch |err| log.debug("use shadow tree not built: {}", .{err});
    }
};
const RebuildTask = node_holds.ElementTask(RebuildPayload);

// ============================================================================
// Mutations
// ============================================================================

/// DOM "children changed steps" (installed by SVGUseElement, for a document that has recorded a use tree): `parent`'s
/// children or a child's data changed. The maps of its tree follow the IDs that came and went already (`idMoved`).
pub fn childrenChanged(parent: *NodeBase, _: mutation.ChildrenChange) bool {
    if (!parent.is_connected) return false;
    return changed(parent.getNodeDocument() orelse return false, parent);
}

/// An attribute of `element`, a connected element of `document`, changed (Element's "handle attribute changes"), in a document that has recorded
/// a use tree (NodeBase.DocumentBits.use_trees_seen): one bit of any other. The map of its tree follows its ID already.
pub inline fn attributeChanged(element: *NodeBase, document: *NodeBase) void {
    _ = changed(document, element);
}

/// Something of `node`, a connected node of `document`, changed: its children, a child's data or an attribute. Whether a use element was told.
///
/// A mutation of a node that is not connected reaches none: a referenced
/// element is connected (its tree scope's getElementById found it), and only
/// a connected element is in its tree's id map - Blink's Element::UpdateId
/// returns for an element in no tree scope (!IsInTreeScope()), so no id
/// observer (TreeScope::AddElementById / RemoveElementById ->
/// IdTargetObserverRegistry::NotifyObservers) runs for it (chromium
/// cdc82caac4d, core/dom/element.cc, core/dom/tree_scope.cc). The clones a
/// rebuild assembles before it attaches them are such nodes: treated as
/// moving ids, they queued a check of every use element, and an external
/// one's check rebuilt it and so cloned again, without end (lane svguse1,
/// GitHub #86). The callers return for them before this.
inline fn changed(document: *NodeBase, node: *NodeBase) bool {
    const moved = document.documentBitsConst().use_ids_moved;
    if (!moved and !isSvg(node)) return false;
    return tellThoseOf(document, node, moved);
}

noinline fn tellThoseOf(document: *NodeBase, node: *NodeBase, moved: bool) bool {
    const state = stateOf(document.registeredInstance() orelse return false, false) orelse return false;
    if (moved) askMoved(document, state);
    const shown = isSvg(node) and isShown(node);
    if (shown) for (state.entries.values()) |*entry| {
        work_counts.add(.icons_asked);
        const target = entry.target orelse continue;
        if (target.isLive() and isInclusiveAncestor(target.instance, node)) tell(entry, .full);
    };
    return moved or shown;
}

/// Whether `node`'s document ever recorded a use tree (its sticky
/// DocumentBits bit).
inline fn seen(node: *NodeBase) bool {
    const document = node.getNodeDocument() orelse return false;
    return document.documentBitsConst().use_trees_seen;
}

/// Whether `node` is one of the elements that a use-element shadow tree has instances of, with what they hold (`isLeftOut`): SVG's.
inline fn isSvg(node: *const NodeBase) bool {
    return node.node_type == NodeBase.ELEMENT_NODE and element_data.ofElement(node).name.namespace == .svg;
}

/// Whether `node` or an element above it, in its own tree, is one that a use element was built from. (An instance never is: a reference
/// finds the element that it is one of.)
fn isShown(node: *const NodeBase) bool {
    var at = node;
    while (true) {
        if (isSvg(at) and at.child_facts.of_type.shown_by_use) return true;
        at = at.parent_node orelse return false;
    }
}

/// An element with the ID `id` came to the connected tree of `document` whose root is `root`, or left it, or its ID became that one or is it no
/// more (tree_ordered_map, which knows; where `bitOf` says that a use element may name it). The use elements that name the ID are asked by the steps of
/// the change itself, which come after (`changed`): nothing is queued while a tree is linked.
///
/// A use-element shadow tree's IDs are not its document's: each instance has the ID of its element.
pub noinline fn idMoved(document: *NodeBase, root: *NodeBase, id: ValueId) void {
    const state = stateOf(document.registeredInstance() orelse return, false) orelse return;
    const named = state.ids.getPtr(id) orelse return;
    if (useHostOfRoot(root) != null) return;
    named.moved = true;
    document.documentBits().use_ids_moved = true;
}

/// The use elements that name an ID that moved look whether they show another element now, and the animations whether their target or their base
/// is another (`watchId`).
fn askMoved(document: *NodeBase, state: *DocumentState) void {
    document.documentBits().use_ids_moved = false;
    for (state.entries.values()) |*entry| {
        const named = state.ids.getPtr(entry.id) orelse continue;
        if (!named.moved) continue;
        work_counts.add(.icons_asked);
        // What it showed has left: it is built again even if that very element comes back before the task runs, for what was changed in it
        // meanwhile told nobody (Blink's SVGUseElement::TargetIdChanged builds again whenever the ID's element is told of).
        const left = if (entry.target) |target| !target.isLive() or !isConnected(target.instance) else false;
        tell(entry, if (left) .full else .check);
    }
    // (Nothing that is told of an ID here names one more, or one less.)
    for (state.ids.keys(), state.ids.values()) |id, *named| if (named.moved) {
        named.moved = false;
        document_animations.idMoved(document.instance(), id);
    };
}

/// An animation of `document` names the ID `id`: it is told (dom.smil.document_animations `idMoved`) when an element with that ID comes to one of the
/// document's trees or leaves it, by the steps of the change itself. The ID's number, for `unwatchId`; null where there is no memory for it.
pub fn watchId(document: *Instance, id: []const u8) ?ValueId {
    const state = stateOf(document, true) orelse return null;
    const base = instance_bridge.getNodeBase(document) orelse return null;
    const scope = runtime.BrowserScope.ofInstance(document);
    const named = attribute_values.intern(scope, id) catch return null;
    defer attribute_values.release(scope, named);
    state.name(document.ctx.allocator, base, scope, named) catch return null;
    // From now on the document's mutations are checked.
    base.documentBits().use_trees_seen = true;
    return named;
}

/// One that names `id` does no more.
pub fn unwatchId(document: *Instance, id: ValueId) void {
    const state = stateOf(document, false) orelse return;
    state.unname(instance_bridge.getNodeBase(document) orelse return, id);
}

fn isConnected(element: *Instance) bool {
    return (instance_bridge.getNodeBase(element) orelse return false).is_connected;
}

fn isInclusiveAncestor(ancestor: *Instance, node: *NodeBase) bool {
    const target = instance_bridge.getNodeBase(ancestor) orelse return false;
    var current: ?*NodeBase = node;
    while (current) |c| : (current = c.parent_node) {
        if (c == target) return true;
    }
    return false;
}

// ============================================================================
// Building
// ============================================================================

/// Builds all trees of `document` that wait for their task now, and those that come with them: of a picture that is a file, whose document is in no window and is drawn as it is read.
pub fn buildNow(document: *Instance) void {
    const state = stateOf(document, false) orelse return;
    const allocator = document.ctx.allocator;
    var waiting: std.ArrayList(*Instance) = .empty;
    defer waiting.deinit(allocator);
    // (Each round has the use elements that are in the trees of the one before; a tree in itself ends by `hasCycle`.)
    for (0..32) |_| {
        waiting.clearRetainingCapacity();
        for (state.entries.keys(), state.entries.values()) |use, *entry| if (entry.waits != null and entry.use.isLive()) waiting.append(allocator, use) catch return;
        if (waiting.items.len == 0) return;
        for (waiting.items) |use| rebuild(use, .picture) catch |err| log.debug("use shadow tree of a picture not built: {}", .{err});
    }
}

fn rebuild(use: *Instance, for_: enum { shown, picture }) !void {
    const node = instance_bridge.getNodeBase(use) orelse return;
    const document = (try interfaces.Node.get_ownerDocument(use)) orelse return;
    const state = stateOf(document, false) orelse return;
    // One that left its document has none (`forget`).
    const waiting = entryFor(state, use) orelse return;
    const reason = waiting.waits orelse return;
    waiting.waits = null;
    if (!node.is_connected) return;
    if (for_ == .shown and (try interfaces.Document.get_defaultView(document)) == null) return;
    const allocator = document.ctx.allocator;

    // "Check if this element is scheduled (by an ancestor) to be replaced."
    var host = useHostOfRoot(node.getRoot());
    while (host) |ancestor| {
        if (entryFor(state, ancestor)) |entry| if (entry.waits != null) return;
        const ancestor_node = instance_bridge.getNodeBase(ancestor) orelse break;
        host = useHostOfRoot(ancestor_node.getRoot());
    }

    const resolved = try resolveTarget(allocator, use, document);
    defer allocator.free(resolved.id);

    if (reason == .check) {
        // Only a reference that now names another element rebuilds.
        if (entryFor(state, use)) |entry| {
            const before: ?*Instance = if (entry.target) |t| (if (t.isLive()) t.instance else null) else null;
            if (before == resolved.target) return;
        }
    }

    const shadow = try custom_elements.attachUserAgentShadow(use);
    // Blink DetachShadowTree: "shadow_root.RemoveChildren()".
    while (try interfaces.Node.get_lastChild(shadow)) |child| _ = try interfaces.Node.call_removeChild(shadow, child);
    if (entryFor(state, use)) |entry| {
        state.made -= entry.made;
        entry.made = 0;
    }

    // The entry is what later mutations are checked against: recorded
    // whether or not a tree comes of it, so an element that takes the id
    // builds one.
    // An id that moves in this document never changes another document's
    // element, so an external reference records no id to re-resolve on:
    // Blink resolves a same-document target through an id observer on its
    // tree scope and an external one through its resource document alone
    // (SVGUseElement::ResolveTargetElement: ObserveTarget(target_id_observer_,
    // OriginatingTreeScope(), ...) for !IsStructurallyExternal(), else
    // document_content_->GetResourceTarget(); chromium cdc82caac4d,
    // core/svg/svg_use_element.cc). Its tree is rebuilt when that document
    // arrives (svg_resources UseLoad's delivery) or the href changes.
    try recordEntry(state, document, use, if (resolved.same_document) resolved.target else null, if (resolved.same_document) resolved.id else "");
    // SVG 2 5.5.3: the sheets the instances match are the other document's
    // when the referenced element is there (`ruleSourceOf`).
    try recordSource(state, allocator, use, if (resolved.same_document) null else resolved.target);

    const target = resolved.target orelse return;
    // "If the referenced element that results from resolving the URL is not
    // an SVG element, then the reference is invalid"; nor is a foreignObject,
    // which no instance tree holds (`isLeftOut`). Golden rule 2 (ruling
    // useclone1-3): any other SVG element may be referenced, as the spec
    // says. The browsers refuse more, each its own set, and none states
    // intent: Gecko only an SVGGraphicsElement (SVGUseElement::
    // UpdateShadowTree, SVGGraphicsElement::FromNodeOrNull; firefox
    // 8f4b9076fe39 - probed in Firefox 161: defs, symbol, a, switch, g, text
    // build, title, desc, metadata and linearGradient do not), Blink and
    // WebKit their SVG 1.1 lists (IsDisallowedElement, isDisallowedElement:
    // title, desc, metadata build, defs does not; Blink's lag on cloning
    // whole subtrees is crbug 386610909, open).
    if (isLeftOut(target)) return;
    // "If the referenced element is a (shadow-including) ancestor of the use
    // element, then this is an invalid circular reference."
    if (try hasCycle(use, target)) return;

    const count = countInstances(instance_bridge.getNodeBase(target) orelse return, state.most_made -| state.made) orelse return sayLimit(state, document);
    const instance_root = try cloneInstanceTree(allocator, document, target);
    // (Before its tree is in the document: the use elements in that one count on from here.)
    if (entryFor(state, use)) |entry| {
        entry.made = count;
        state.made += count;
    }
    _ = try interfaces.Node.call_appendChild(shadow, instance_root);
}

/// The console says once for a document that not all of its use elements are shown.
fn sayLimit(state: *DocumentState, document: *Instance) void {
    if (state.said_limit) return;
    state.said_limit = true;
    var buffer: [160]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "Some <use> elements are not shown: those of a document may make {d} nodes together.", .{state.most_made}) catch return;
    if (!developer_console.report(&.{ .realm = document.ctx, .kind = .console, .level = .warn, .text = text })) log.info("{s}", .{text});
}

/// How many nodes `cloneInstanceTree` makes of `target`; null for more than `most`.
fn countInstances(target: *NodeBase, most: usize) ?usize {
    var count: usize = 1;
    var at = target;
    while (count <= most) {
        if (if (at == target or isInstanced(at)) at.firstChild() else null) |child| {
            at = child;
        } else {
            while (at != target and at.next_sibling == null) at = at.parent_node.?;
            if (at == target) return count;
            at = at.next_sibling.?;
        }
        count += @intFromBool(isInstanced(at));
    }
    return null;
}

/// Whether a tree has an instance of `node`, one below an element that it has one of.
fn isInstanced(node: *const NodeBase) bool {
    return node.node_type != NodeBase.ELEMENT_NODE or (isSvg(node) and !std.mem.eql(u8, element_data.ofElement(node).localName(), "foreignObject"));
}

const Resolved = struct {
    target: ?*Instance,
    /// The fragment, decoded (owned); "" for none.
    id: []u8,
    same_document: bool,
};

/// SVG 2 5.5: "the target element that results from URL processing is the
/// referenced element of the use": the href (or xlink:href) parsed against
/// the document; a same-document fragment is looked up by id in the use
/// element's tree scope (an instance's in its originating scope, Blink's
/// OriginatingTreeScope), another document's through its completed download.
fn resolveTarget(allocator: Allocator, use: *Instance, document: *Instance) !Resolved {
    const none: Resolved = .{ .target = null, .id = &.{}, .same_document = true };
    const href = svg_resources.href(use) orelse return none;
    const url = (try encoding_parse.encodingParseAndSerialize(use, href)) orelse return none;
    defer use.ctx.allocator.free(url);
    const mark = std.mem.indexOfScalar(u8, url, '#');
    // The fragment, percent-decoded (Blink DecodeUrlEscapeSequences).
    const scratch = try allocator.dupe(u8, if (mark) |m| url[m + 1 ..] else "");
    defer allocator.free(scratch);
    const id = try allocator.dupe(u8, std.Uri.percentDecodeInPlace(scratch));
    errdefer allocator.free(id);
    // Blink: element_url_is_local_ = href.starts_with('#'); else the URL
    // without its fragment compared with the document's.
    const document_url = try interfaces.Document.get_URL(document);
    defer document.ctx.allocator.free(document_url);
    const local = std.mem.startsWith(u8, std.mem.trim(u8, href, " \t\n\r\x0C"), "#") or
        std.mem.eql(u8, url[0 .. mark orelse url.len], urlWithoutFragment(document_url));
    if (!local) return .{ .target = svg_resources.externalUseTarget(document, url), .id = id, .same_document = false };
    // No fragment: nothing in the same document (Blink ResolveTargetElement).
    if (id.len == 0) return .{ .target = null, .id = id, .same_document = true };
    const found = try interfaces.NonElementParentNode.call_getElementById(originatingScope(use), runtime.DOMString.initInterned(id));
    return .{ .target = found, .id = id, .same_document = true };
}

/// The element of its own document that the href of `element` names, found as a use element's referenced element is: a `textPath`'s path
/// (SVG 2 11.8.2). Null for none, and for one of another document.
pub fn targetInDocument(allocator: Allocator, element: *Instance) Allocator.Error!?*NodeBase {
    const written = std.mem.trim(u8, svg_resources.href(element) orelse return null, " \t\n\r\x0C");
    // An id alone needs no URL to be parsed.
    if (std.mem.startsWith(u8, written, "#") and std.mem.indexOfScalar(u8, written, '%') == null) {
        const root = instance_bridge.getNodeBase(originatingScope(element)) orelse return null;
        return if (written.len > 1) tree_ordered_map.firstInTree(root, written[1..]) else null;
    }
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return null;
    const resolved = resolveTarget(allocator, element, document) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => null,
    };
    defer allocator.free(resolved.id);
    return if (resolved.same_document) instance_bridge.getNodeBase(resolved.target orelse return null) else null;
}

fn urlWithoutFragment(url: []const u8) []const u8 {
    return url[0 .. std.mem.indexOfScalar(u8, url, '#') orelse url.len];
}

/// The tree scope `use`'s ids resolve in: its root, or for an instance in a
/// use-element shadow tree, its generating use element's (recursively).
fn originatingScope(use: *Instance) *Instance {
    var element = use;
    while (true) {
        const node = instance_bridge.getNodeBase(element) orelse return element;
        const root = node.getRoot();
        const host = useHostOfRoot(root) orelse return instance_bridge.getInstanceTyped(Instance, root) orelse element;
        element = host;
    }
}

// ============================================================================
// Style scoping
// ============================================================================

/// Whose style sheets match the element instances of a use-element shadow
/// tree (SVG 2 5.5.3).
pub const RuleSource = union(enum) {
    /// The sheets of a tree of the use element's own document: its root (the
    /// document, or a shadow root).
    tree: *NodeBase,
    /// The sheets of the other document the instances were cloned from.
    document: *Instance,
    /// No sheets: the document the instances were cloned from is gone.
    none,
};

/// SVG 2 5.5.3: when `root` is the root of a use-element shadow tree, whose
/// style sheets match its element instances; null for any other root.
///
/// "The shadow tree maintains its own list of stylesheets, whose CSS rules
/// are matched against elements in the shadow tree".
///   - "When the referenced element is from the same document as the use
///     element, the same document stylesheets will apply in both the
///     original document and the shadow tree document fragment". The
///     referenced element is in the tree the use element's reference
///     resolved in (`originatingScope`): the use element's own tree, or -
///     for an instance of a use element, in a nested use tree - the tree of
///     the use element that generated it, recursively.
///   - "When the referenced element is from an external document, the
///     stylesheet objects generated when processing that document apply to
///     the shadow tree": that document's (recorded when the tree was built).
///
/// Golden rule 2 (ruling svguse1-1): the browsers split, and the majorities
/// are the spec's.
///   - Blink (chromium cdc82caac4d, core/css/resolver/style_resolver.cc
///     ScopedResolverFor and MatchElementScopeRules) takes the rules of the
///     tree scope of an instance's CorrespondingElement() - the referencing
///     document's tree for a same-document reference, the other document for
///     an external one - and collects them with the instance's own tree root
///     as the scope, so selectors are matched in the shadow tree
///     (core/css/selector_checker.cc ParentElement and IsAtShadowHost: the
///     use element is the featureless host);
///   - Gecko (firefox 24ee853c9fe, servo/components/style/rule_collector.rs
///     containing_shadow_ignoring_svg_use) matches an instance with the rules
///     of the tree enclosing its use element, skipping use-element shadow
///     trees - for an external reference too, which its comment calls Gecko's
///     alone ("Gecko is the only engine supporting that"; w3c/svgwg#504) -
///     in the shadow tree likewise;
///   - WebKit (86e6d18dcd5, Source/WebCore/svg/SVGElement.cpp
///     SVGElement::resolveCustomStyle) resolves an instance's style as the
///     original element's, in the original's own document and tree: wpt.fyi
///     (2358bd4835) shows Safari alone failing svg/struct/reftests/
///     use-inheritance-001.svg and its :nth-child(of) variants.
/// Whose sheets: the referenced element's document (Blink, WebKit). Matched
/// how: on the instance, in its shadow tree (Blink, Gecko). Together, Blink's
/// behaviour, which is the spec's. Not done: Blink alone also matches
/// :target on an external use element's referenced element (selector_
/// checker.cc MatchesExternalSVGUseTarget, which wpt.fyi's
/// use-external-resource-target-pseudo-002.html shows only Chrome passing);
/// no spec text says it.
pub fn ruleSourceOf(root: *NodeBase) ?RuleSource {
    var host = useHostOfRoot(root) orelse return null;
    if (externalSource(host)) |document| return if (document.isLive()) .{ .document = document.instance } else .none;
    while (true) {
        const host_root = (instance_bridge.getNodeBase(host) orelse return .none).getRoot();
        host = useHostOfRoot(host_root) orelse return .{ .tree = host_root };
    }
}

/// The document `use`'s tree was cloned from, when it is another one.
fn externalSource(use: *Instance) ?same_object.Link {
    const node = instance_bridge.getNodeBase(use) orelse return null;
    const document_node = node.getNodeDocument() orelse return null;
    const document = instance_bridge.getInstanceTyped(Instance, document_node) orelse return null;
    const state = stateOf(document, false) orelse return null;
    const external = state.external.get(use) orelse return null;
    if (!external.use.isLive()) return null;
    return external.document;
}

/// The root of what `use` shows, for a read of where things are, which runs
/// no script: the tree is made first when its task still waits, as a style
/// update makes it in Blink and WebKit, and such a read asks for one there.
/// Null for a use element that shows nothing.
pub fn instanceRootOf(use: *NodeBase) ?*NodeBase {
    if (waits(use)) rebuild(use.registeredInstance().?, .shown) catch |err| log.debug("use shadow tree not built: {}", .{err});
    return presentRootOf(use);
}

/// `instanceRootOf`, of the tree that is there now.
pub fn presentRootOf(use: *NodeBase) ?*NodeBase {
    const shadow = custom_elements.shadowRootOf(use.registeredInstance() orelse return null) orelse return null;
    var child = (instance_bridge.getNodeBase(shadow) orelse return null).firstChild();
    while (child) |one| : (child = one.next_sibling) if (one.node_type == NodeBase.ELEMENT_NODE) return one;
    return null;
}

/// Whether the tree of `use` is still to be made or made again, which `instanceRootOf` does at once.
pub fn waits(use: *NodeBase) bool {
    const document = (use.getNodeDocument() orelse return false).registeredInstance() orelse return false;
    const entry = entryFor(stateOf(document, false) orelse return false, use.registeredInstance() orelse return false) orelse return false;
    return entry.waits != null;
}

/// The use element whose user-agent shadow root `root` is, if it is one.
pub fn useHostOfRoot(root: *NodeBase) ?*Instance {
    if (root.node_type != NodeBase.DOCUMENT_FRAGMENT_NODE) return null;
    const instance = instance_bridge.getInstanceTyped(Instance, root) orelse return null;
    if (instance.vtable != &interfaces.ShadowRoot.vtable) return null;
    const host = interfaces.ShadowRoot.get_host(instance) catch return null;
    return if (isSvgNamed(host, "use")) host else null;
}

fn isSvgNamed(element: *Instance, name: []const u8) bool {
    const data = element_data.of(element) orelse return false;
    return std.mem.eql(u8, data.namespaceSlice() orelse "", svg_namespace) and std.mem.eql(u8, data.localName(), name);
}

/// Whether a use-element shadow tree leaves `element` and its subtree out:
/// it is not an SVG element, or it is a foreignObject.
///
/// SVG 2 5.5.1: "Previous versions of SVG restricted the contents of the
/// shadow tree to SVG graphics elements. This specification allows any valid
/// SVG document subtree to be cloned."
///   - Every other SVG element is instanced (golden rule 2, the spec updated
///     and one browser shipping it; rulings svguse1-3, useclone1-2): Gecko
///     instances every SVG element but foreignObject from the same document
///     (SVGUseElement.cpp RemoveForbiddenNodes, pref
///     svg.use-element.graphics-element-restrictions = 1; firefox
///     8f4b9076fe39; probed in Firefox 161: defs, gradients, pattern, mask,
///     clipPath, marker, filter, style, script, view, animate, set and an
///     unknown SVG element are instanced). Blink lags - it instances SVG
///     1.1's list (IsDisallowedElement, chromium cafa3cc4d43), and its own
///     WPT commit 1682bdf5b4 (svg/styling/use-element-non-rendered-has-
///     selector.html, -sibling-selector.html) says so: "we do not clone all
///     elements into the <use> tree, contrary to what the SVG2 spec says"
///     (crbug 386610909, open); WebKit keeps the same list
///     (isDisallowedElement, WebKit 8f0490eaf51). Another document's subtree
///     follows the same rule: Gecko keeps only graphics elements there, by a
///     pref ("a compromise", its comment), while Blink lags - one declining
///     is no alignment.
///   - foreignObject and every element outside SVG are left out (golden rule
///     2, the spec updated and all three intentionally not following it;
///     ruling useclone1-1): Gecko bug 2080652 (34184ccdb968, 2026-10-21,
///     WPT export 73a91427c4: "Forbid foreignObject in <svg:use>. Even
///     same-origin. This introduces a lot of security edge cases like
///     clonable shadow DOM etc. Matches other engines."); Blink's
///     PostProcessInstanceTree names "<foreignObject>" as the element its
///     list removes; WebKit's list has none of them; svgwg#876 (open): the
///     WG's 2025-11-20 minutes say the spec text should follow the
///     implementations, and none draws a foreignObject or loads a frame in a
///     use tree. svg/struct/reftests/use-foreignObject.html fails in all three
///     (wpt.fyi 8becd6459e, 2026-12-02). So no HTML element - no frame,
///     media element, form control, script or custom element - is ever
///     instanced.
fn isLeftOut(element: *Instance) bool {
    const data = element_data.of(element) orelse return true;
    if (!std.mem.eql(u8, data.namespaceSlice() orelse "", svg_namespace)) return true;
    return std.mem.eql(u8, data.localName(), "foreignObject");
}

/// Whether `element` is in a use-element shadow tree: an element instance,
/// or a node script put there. The algorithms that make an instance inert
/// ask it ("script elements are inert"; a style element makes no sheet). A
/// document that never recorded a use tree answers with one bit (`seen`):
/// its trees are recorded before they are cloned (`rebuild`).
pub fn isInUseTree(element: *Instance) bool {
    const node = instance_bridge.getNodeBase(element) orelse return false;
    if (!seen(node)) return false;
    return useHostOfRoot(node.getRoot()) != null;
}

/// SVG 2, 5.5: "If the referenced element is a (shadow-including) ancestor of the use element, then this is an invalid circular reference"; and 5.5.1: the
/// "element instance whose shadow tree would create the circular reference is in error". So a use, or an instance of one, may not show what it is in
/// already: an ancestor of it, up through the use elements that show it, that is `target` or an instance of `target`. Two groups that name each other are
/// then shown once each (Chrome 160 the same; Firefox 162 goes round once more).
///
/// An instance is told by its ID, which it has from its element: `target` was found by its own, and the same document has to be where both come from.
fn hasCycle(use: *Instance, target: *Instance) !bool {
    const id = idOf(target);
    const document = try interfaces.Node.get_ownerDocument(target);
    var at: ?*Instance = use;
    while (at) |element| : (at = parentOrHost(element)) {
        if (element == target) return true;
        if (id.len == 0 or !std.mem.eql(u8, idOf(element), id)) continue;
        const root = (instance_bridge.getNodeBase(element) orelse continue).getRoot();
        const source = switch (ruleSourceOf(root) orelse continue) {
            .document => |external| external,
            .tree => try interfaces.Node.get_ownerDocument(element),
            .none => continue,
        };
        if (source == document) return true;
    }
    return false;
}

fn idOf(element: *Instance) []const u8 {
    const data = element_data.of(element) orelse return "";
    const attribute = data.findAttribute(null, "id") orelse return "";
    return attribute.value;
}

/// The parent element, or the host of a shadow root (Blink's
/// ParentOrShadowHostElement).
fn parentOrHost(element: *Instance) ?*Instance {
    const node = instance_bridge.getNodeBase(element) orelse return null;
    const parent = node.parent_node orelse return null;
    if (parent.node_type == NodeBase.ELEMENT_NODE) return instance_bridge.getInstanceTyped(Instance, parent);
    if (parent.node_type != NodeBase.DOCUMENT_FRAGMENT_NODE) return null;
    const instance = instance_bridge.getInstanceTyped(Instance, parent) orelse return null;
    if (instance.vtable != &interfaces.ShadowRoot.vtable) return null;
    return interfaces.ShadowRoot.get_host(instance) catch null;
}

/// The element instances: `target` and its subtree cloned node by node into
/// `document` (importNode, shallow, for each), the elements `isLeftOut`
/// names and what they hold left out.
fn cloneInstanceTree(allocator: Allocator, document: *Instance, target: *Instance) !*Instance {
    const root = try shallowClone(document, target);
    const Frame = struct { source: ?*Instance, clone: *Instance };
    var stack: std.ArrayListUnmanaged(Frame) = .empty;
    defer stack.deinit(allocator);
    try stack.append(allocator, .{ .source = try interfaces.Node.get_firstChild(target), .clone = root });
    while (stack.items.len != 0) {
        const frame = &stack.items[stack.items.len - 1];
        const source = frame.source orelse {
            _ = stack.pop();
            continue;
        };
        frame.source = try interfaces.Node.get_nextSibling(source);
        const parent_clone = frame.clone;
        const node_type = try interfaces.Node.get_nodeType(source);
        if (node_type == interfaces.Node.get_ELEMENT_NODE() and isLeftOut(source)) continue;
        const copy = try shallowClone(document, source);
        document_animations.instanceMade(copy, source);
        _ = try interfaces.Node.call_appendChild(parent_clone, copy);
        if (node_type == interfaces.Node.get_ELEMENT_NODE()) {
            if (try interfaces.Node.get_firstChild(source)) |first| try stack.append(allocator, .{ .source = first, .clone = copy });
        }
    }
    return root;
}

fn shallowClone(document: *Instance, node: *Instance) !*Instance {
    return interfaces.Document.call_importNode(document, node, webidl.Opt(typedefs.BooleanOrImportNodeOptions).passed(.{ .boolean = false }));
}

// ============================================================================
// The document's entries
// ============================================================================

fn stateOf(document: *Instance, create: bool) ?*DocumentState {
    const internal = document_internals.getInternal(document) orelse return null;
    if (!create) {
        const rare = internal.rareData() orelse return null;
        return &rare.use_shadow;
    }
    const rare = internal.ensureRareData(document) catch return null;
    return &rare.use_shadow;
}

fn entryFor(state: *DocumentState, use: *Instance) ?*Entry {
    const entry = state.entries.getPtr(use) orelse return null;
    return if (entry.use.isLive()) entry else null;
}

/// The entry of `use` in `document`, made if it has none.
fn entryOf(state: *DocumentState, document: *Instance, use: *Instance) Allocator.Error!*Entry {
    const base = instance_bridge.getNodeBase(document).?;
    if (state.entries.count() >= state.sweep_at) sweepEntries(state, base);
    const entry = try state.entries.getOrPut(document.ctx.allocator, use);
    if (entry.found_existing) {
        if (entry.value_ptr.use.isLive()) return entry.value_ptr;
        // Another's, which ended at this address.
        state.unname(base, entry.value_ptr.id);
        state.made -= entry.value_ptr.made;
    }
    entry.value_ptr.* = .{ .use = same_object.Link.to(use), .target = null, .id = .empty };
    return entry.value_ptr;
}

/// `use`, an element of `document`, shows `target`, or nothing, by the ID `id`, or by none that is of this document.
fn recordEntry(state: *DocumentState, document: *Instance, use: *Instance, target: ?*Instance, id: []const u8) Allocator.Error!void {
    const base = instance_bridge.getNodeBase(document) orelse return;
    // From now on the document's mutations are checked.
    base.documentBits().use_trees_seen = true;
    const entry = try entryOf(state, document, use);
    const scope = runtime.BrowserScope.ofInstance(document);
    const named = try attribute_values.intern(scope, id);
    defer attribute_values.release(scope, named);
    try state.name(document.ctx.allocator, base, scope, named);
    state.unname(base, entry.id);
    entry.id = named;
    entry.target = if (target) |t| same_object.Link.to(t) else null;
    if (target) |t| if (instance_bridge.getNodeBase(t)) |node| if (isSvg(node)) {
        node.child_facts.of_type = .{ .shown_by_use = true };
    };
}

/// The entries whose use element is gone go. The next look for them is when there are twice as many as are left, so that a page that makes
/// them one by one reads each of them a few times, not once for every other.
fn sweepEntries(state: *DocumentState, document: *NodeBase) void {
    var index = state.entries.count();
    while (index > 0) {
        index -= 1;
        const entry = state.entries.values()[index];
        if (entry.use.isLive()) continue;
        state.unname(document, entry.id);
        state.made -= entry.made;
        state.entries.swapRemoveAt(index);
    }
    state.sweep_at = 2 * state.entries.count() + 16;
}

/// `use`'s tree comes from `external_target`'s document, or - null - from
/// its own.
fn recordSource(state: *DocumentState, allocator: Allocator, use: *Instance, external_target: ?*Instance) !void {
    // Collected use elements go first.
    var index = state.external.count();
    while (index > 0) {
        index -= 1;
        if (!state.external.values()[index].use.isLive()) state.external.swapRemoveAt(index);
    }
    const target = external_target orelse {
        _ = state.external.swapRemove(use);
        return;
    };
    const source = (try interfaces.Node.get_ownerDocument(target)) orelse {
        _ = state.external.swapRemove(use);
        return;
    };
    try state.external.put(allocator, use, .{ .use = same_object.Link.to(use), .document = same_object.Link.to(source) });
}
