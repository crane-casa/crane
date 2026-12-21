//! A node type's DOM steps, dispatched by its kind (GitHub #653, #675, #676; lane ins653,
//! [ruling ins653-2]).
//!
//! DOM lets other specifications define insertion, removing, children changed, post-connection,
//! moving and cloning steps, and the HTML Standard defines its own BY LOCAL NAME: "if this standard
//! defines HTML element insertion steps for insertedNode's local name, then run the corresponding
//! HTML element insertion steps" (HTML 2.1.? "Interactions with the DOM": the insertion,
//! post-connection, removing and moving steps for the HTML Standard). Crane flattened them into
//! global lists of callbacks run for EVERY node, each re-deriving the node's kind (brand checks,
//! interface-name and local-name string compares, registry lookups): every inserted node called 24
//! insertion callbacks and every removed node 27 removing callbacks, which were 13-40% of the
//! tree-mutation rows (wpt-results/lanes/ins653/measure/split-main.log).
//!
//! Here a node type declares its steps where the type is defined, on its impl's InternalState:
//!
//!     pub const node_steps: dom.node_steps.Steps = .{ .insertion = &inserted, .removing = &removed };
//!
//! and runtime.buildVTable composes the declarations of every level of the type's State chain,
//! base first, into the type's one VTable entry (`VTable.node_steps`, runtime's `nodeStepsOf`), as
//! it composes `trace_held_nodes`. A node finds its steps with one load through its owner's vtable;
//! a node whose type declares none - div, span, li, a, p, Text - pays that load and a null test.
//! This is the dispatch of Blink's virtual Node::InsertedInto/RemovedFrom, WebKit's
//! Node::insertionSteps/removingSteps and Gecko's nsIContent::BindToTree/UnbindFromTree: one
//! virtual call per node, which only the types that override pay.
//!
//! A step that applies to every element whatever its kind (focus, fullscreen, popover, pointer
//! states, CSS transitions, internal resource links, nonce hiding) is a GENERIC step: registered
//! at process start with a `Filter` the dispatch tests inline before any call (#675: connected
//! only, elements only, the removal's subtree root only, ...), and a `Phase` - before or after the
//! node's kind steps.
//!
//! The per-node order is the HTML Standard's: the element's own steps, then the generic ones
//! (HTML insertion steps 1, then 2-4: form owner, process internal resource links); for removing,
//! the generic `before_kind` ones (HTML removing step 2, the focused area) before the element's
//! own (step 3) and the `after_kind` ones (step 6, popover) after. A step keyed on the PARENT's
//! kind (a media element's children: its source, track and cursor) runs right after the node's
//! own kind steps.
//!
//! Every step returns whether it acted: false from its guard (the kind or state test that made it
//! do nothing), true once it did anything. A Debug build calls every step the dispatch skipped -
//! the generic ones its filter rejected, and every other kind's - and fails if one would have
//! acted ([ruling ins653-2]'s safety net; `audit`). Each step therefore keeps its own guard.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const runtime = @import("runtime");
const hook = @import("hook.zig");
const NodeBase = @import("node_base.zig").NodeBase;

const ELEMENT_NODE = NodeBase.ELEMENT_NODE;
const DOCUMENT_NODE = NodeBase.DOCUMENT_NODE;

/// Why a parent's children changed (DOM "children changed steps"); `moved`: a child left (for the
/// old parent) or joined (for the new one) by DOM "move".
pub const ChildrenChange = enum { inserted, removed, replaced_data, moved };

/// DOM insertion steps, given the inserted node (insert step 7.7.3).
pub const Insertion = *const fn (node: *NodeBase) bool;
/// DOM removing steps, given the removed node and the parent the subtree was removed from
/// (remove steps 13-14: the subtree root's parent, for every descendant too).
pub const Removing = *const fn (node: *NodeBase, old_parent: ?*NodeBase) bool;
/// DOM children changed steps, given the parent.
pub const ChildrenChanged = *const fn (parent: *NodeBase, change: ChildrenChange) bool;
/// DOM post-connection steps, given a connected inserted node (insert steps 10-12).
pub const PostConnection = *const fn (node: *NodeBase) bool;
/// DOM moving steps, given the moved node and, for the subtree root alone, its old parent
/// (isSubtreeRoot and oldAncestor in one argument: null for a descendant).
pub const Moving = *const fn (node: *NodeBase, old_parent: ?*NodeBase) bool;
/// DOM cloning steps, given the node, its copy and subtree ("clone a node" step 3).
pub const Cloning = *const fn (node: *runtime.Instance, copy: *runtime.Instance, subtree: bool) anyerror!bool;
/// Insertion steps for a node whose PARENT is of the declaring kind (the parent's kind decides).
pub const ChildInsertion = *const fn (child: *NodeBase, parent: *NodeBase) bool;
/// Removing steps for the removal's subtree root, removed from a parent of the declaring kind.
pub const ChildRemoving = *const fn (child: *NodeBase, old_parent: *NodeBase) bool;
/// Moving steps for a node whose new or old parent is of the declaring kind.
pub const ChildMoving = *const fn (child: *NodeBase, old_parent: ?*NodeBase) bool;

/// A node type's steps. Every field is optional; a level of a State chain declares the ones it
/// defines, and `compose` joins the levels' declarations base first.
pub const Steps = struct {
    insertion: ?Insertion = null,
    removing: ?Removing = null,
    children_changed: ?ChildrenChanged = null,
    post_connection: ?PostConnection = null,
    moving: ?Moving = null,
    cloning: ?Cloning = null,
    child_insertion: ?ChildInsertion = null,
    child_removing: ?ChildRemoving = null,
    child_moving: ?ChildMoving = null,

    /// The steps of a State chain whose levels declare `levels`, base first: each field a function
    /// that runs every level's in that order (and acted if any did), or the one level's own, or
    /// null. runtime.buildVTable calls it through the declaration's type, so runtime names no DOM
    /// type.
    pub fn compose(comptime levels: []const Steps) Steps {
        comptime {
            var out: Steps = .{};
            for (@typeInfo(Steps).@"struct".field_names) |name| {
                var list: []const @typeInfo(@FieldType(Steps, name)).optional.child = &.{};
                for (levels) |level| {
                    if (@field(level, name)) |f| list = list ++ .{f};
                }
                @field(out, name) = switch (list.len) {
                    0 => null,
                    1 => list[0],
                    else => &Composed(name, list[0..list.len].*).run,
                };
            }
            return out;
        }
    }
};

/// A field's composed function: every level's, in order.
fn Composed(comptime name: []const u8, comptime list: anytype) type {
    const F = @typeInfo(@FieldType(Steps, name)).optional.child;
    const Fn = @typeInfo(F).pointer.child;
    const params = @typeInfo(Fn).@"fn".param_types;
    return switch (params.len) {
        2 => struct {
            fn run(a: params[0].?, b: params[1].?) @typeInfo(Fn).@"fn".return_type.? {
                var acted = false;
                inline for (list) |f| {
                    if (@typeInfo(@typeInfo(Fn).@"fn".return_type.?) == .error_union) {
                        if (try f(a, b)) acted = true;
                    } else if (f(a, b)) acted = true;
                }
                return acted;
            }
        },
        1 => struct {
            fn run(a: params[0].?) bool {
                var acted = false;
                inline for (list) |f| {
                    if (f(a)) acted = true;
                }
                return acted;
            }
        },
        3 => struct {
            fn run(a: params[0].?, b: params[1].?, c: params[2].?) @typeInfo(Fn).@"fn".return_type.? {
                var acted = false;
                inline for (list) |f| {
                    if (try f(a, b, c)) acted = true;
                }
                return acted;
            }
        },
        else => @compileError("node_steps: no composition for " ++ name),
    };
}

/// The steps `node`'s type declares, or null: one load through the owner's vtable.
pub inline fn of(node: *const NodeBase) ?*const Steps {
    const instance = node.registeredInstance() orelse return null;
    return ofInstance(instance);
}

/// The steps `instance`'s type declares, or null.
pub inline fn ofInstance(instance: *const runtime.Instance) ?*const Steps {
    const steps = instance.vtable.node_steps orelse return null;
    return @ptrCast(@alignCast(steps));
}

/// An interface, as a value: whether an instance implements it is one read of its vtable's
/// ancestry (runtime.Instance.implements, with the comptime answers kept).
pub const Kind = struct {
    id: runtime.TypeId,
    depth: usize,

    pub fn of(comptime State: type) Kind {
        return .{ .id = runtime.typeId(State), .depth = runtime.depthOf(State) };
    }

    pub fn matches(self: Kind, instance: *const runtime.Instance) bool {
        const ancestors = instance.vtable.ancestors;
        return ancestors.len > self.depth and ancestors[ancestors.len - 1 - self.depth].id == self.id;
    }
};

/// When a generic step applies (#675). Each true field is one more test; all must pass.
pub const Filter = struct {
    /// Only an element (the node; for children changed, the parent).
    elements: bool = false,
    /// Only a connected node - for removing, only a node removed from a connected parent; for
    /// children changed, only a connected parent (a document counts).
    connected: bool = false,
    /// Removing and moving: only the subtree root (a descendant keeps its parent).
    subtree_root: bool = false,
    /// Only a node with rare data (where a nonce slot lives).
    rare_data: bool = false,
    /// Only a node of this node type (for children changed, the parent): a Document is any node
    /// of type DOCUMENT_NODE, whatever its interface.
    node_type: ?u8 = null,
    /// Only a node implementing one of these interfaces (for children changed, the parent).
    /// Implies `elements` when every kind is an element's (the caller says so).
    kinds: []const Kind = &.{},

    /// The facts this filter requires (`Facts`): its boolean tests as one mask.
    fn requires(self: Filter) u8 {
        var mask: u8 = 0;
        if (self.elements) mask |= Facts.element;
        if (self.connected) mask |= Facts.connected;
        if (self.subtree_root) mask |= Facts.subtree_root;
        if (self.rare_data) mask |= Facts.rare_data;
        return mask;
    }

    /// Whether `subject` passes - for tests and the audit; the dispatch reads `Entry.passes`.
    pub fn accepts(self: Filter, subject: *const NodeBase, connected: bool, subtree_root: bool) bool {
        const entry: Entry(void) = .{ .run = {}, .requires = self.requires(), .node_type = self.node_type, .kinds = self.kinds };
        return entry.passes(Facts.of(subject, connected, subtree_root), subject);
    }
};

/// What a filter can ask of a node without a call, as bits: computed once per node and step
/// kind, and tested against each entry's mask with one AND.
const Facts = struct {
    const element: u8 = 1;
    const connected: u8 = 2;
    const subtree_root: u8 = 4;
    const rare_data: u8 = 8;

    inline fn of(node: *const NodeBase, is_connected: bool, is_root: bool) u8 {
        var bits: u8 = 0;
        if (node.node_type == ELEMENT_NODE) bits |= element;
        if (is_connected) bits |= connected;
        if (is_root) bits |= subtree_root;
        if (node.rare.block != null) bits |= rare_data;
        return bits;
    }
};

/// Before or after the node's kind steps.
pub const Phase = enum { before_kind, after_kind };

/// What a generic step registers: its function, its filter and its phase.
pub fn Generic(comptime F: type) type {
    return struct {
        run: F,
        filter: Filter = .{},
        phase: Phase = .after_kind,
    };
}

/// A registered generic step as the dispatch keeps it: its filter folded into a mask.
fn Entry(comptime F: type) type {
    return struct {
        const Self = @This();
        run: F,
        requires: u8,
        node_type: ?u8,
        kinds: []const Kind,

        inline fn passes(self: *const Self, facts: u8, subject: *const NodeBase) bool {
            if (facts & self.requires != self.requires) return false;
            if (self.node_type) |node_type| if (subject.node_type != node_type) return false;
            if (self.kinds.len != 0) {
                const instance = subject.registeredInstance() orelse return false;
                for (self.kinds) |kind| {
                    if (kind.matches(instance)) return true;
                }
                return false;
            }
            return true;
        }
    };
}

const max_generic = 16;

/// One phase's generic steps, in registration order, with the facts EVERY one of them requires:
/// a node lacking one skips the whole list with one test (a Text skips every elements-only step).
fn PhaseList(comptime F: type) type {
    return struct {
        const Self = @This();
        entries: [max_generic]Entry(F) = undefined,
        len: u8 = 0,
        all_require: u8 = 0,

        fn slice(self: *const Self) []const Entry(F) {
            return self.entries[0..self.len];
        }

        fn append(self: *Self, entry: Entry(F)) void {
            for (self.slice()) |existing| {
                // Once per function: a repeated install (a test that installs again) adds nothing.
                if (std.meta.eql(existing, entry)) return;
            }
            if (self.len == max_generic) std.debug.panic("node_steps: more than {d} generic steps in a phase", .{max_generic});
            self.all_require = if (self.len == 0) entry.requires else self.all_require & entry.requires;
            self.entries[self.len] = entry;
            self.len += 1;
        }

        /// Whether a node with `facts` can pass any entry: false skips the list.
        inline fn mayPass(self: *const Self, facts: u8) bool {
            return self.len != 0 and facts & self.all_require == self.all_require;
        }
    };
}

/// A step kind's generic steps, by phase.
fn Lists(comptime F: type) type {
    return struct {
        before: PhaseList(F) = .{},
        after: PhaseList(F) = .{},
    };
}

// Process-wide, written once at start-up (hook.zig): the generic steps.
var generic_insertion: hook.Hook(Lists(Insertion)) = .init(.{});
var generic_removing: hook.Hook(Lists(Removing)) = .init(.{});
var generic_children_changed: hook.Hook(Lists(ChildrenChanged)) = .init(.{});
var generic_post_connection: hook.Hook(Lists(PostConnection)) = .init(.{});
var generic_moving: hook.Hook(Lists(Moving)) = .init(.{});
var generic_cloning: hook.Hook(Lists(Cloning)) = .init(.{});

fn register(comptime F: type, slot: anytype, step: Generic(F)) void {
    const lists = slot.installing();
    const entry: Entry(F) = .{ .run = step.run, .requires = step.filter.requires(), .node_type = step.filter.node_type, .kinds = step.filter.kinds };
    switch (step.phase) {
        .before_kind => lists.before.append(entry),
        .after_kind => lists.after.append(entry),
    }
}

pub fn registerInsertion(step: Generic(Insertion)) void {
    register(Insertion, &generic_insertion, step);
}
pub fn registerRemoving(step: Generic(Removing)) void {
    register(Removing, &generic_removing, step);
}
pub fn registerChildrenChanged(step: Generic(ChildrenChanged)) void {
    register(ChildrenChanged, &generic_children_changed, step);
}
pub fn registerPostConnection(step: Generic(PostConnection)) void {
    register(PostConnection, &generic_post_connection, step);
}
pub fn registerMoving(step: Generic(Moving)) void {
    register(Moving, &generic_moving, step);
}
pub fn registerCloning(step: Generic(Cloning)) void {
    register(Cloning, &generic_cloning, step);
}

/// The step kinds a node gets while the fast fragment parser builds its tree (mutation.
/// appendParserBuilt) and when that tree's fragment gives its children up (forgetUnnotifiedChildren).
pub const DetachedStep = enum { insertion, removing, children_changed };

/// Whether a generic step of `which` could act on `node` - for children changed, the parent - in a
/// tree no document holds: a step whose filter `node` passes as a disconnected subtree root (the
/// most a filter can be passed by such a node). Its own kind's steps are `of(node)`'s. The fast
/// fragment parser's audit (mutation.fast_parser_audited_kinds) rests on the answer being false for
/// every kind it makes; tests/dom/ins653_node_steps_test.zig holds it to that.
pub fn genericMayActDetached(comptime which: DetachedStep, node: *const NodeBase) bool {
    const facts = Facts.of(node, false, true);
    return switch (which) {
        .insertion => anyPasses(Insertion, generic_insertion.read(), facts, node),
        .removing => anyPasses(Removing, generic_removing.read(), facts, node),
        .children_changed => anyPasses(ChildrenChanged, generic_children_changed.read(), facts, node),
    };
}

fn anyPasses(comptime F: type, lists: *const Lists(F), facts: u8, node: *const NodeBase) bool {
    for (lists.before.slice()) |*entry| if (entry.passes(facts, node)) return true;
    for (lists.after.slice()) |*entry| if (entry.passes(facts, node)) return true;
    return false;
}

/// A test's own copies of the generic registries, until `restore()`.
pub const RegistriesOverride = struct {
    insertion: @TypeOf(generic_insertion).Override,
    removing: @TypeOf(generic_removing).Override,
    children_changed: @TypeOf(generic_children_changed).Override,
    post_connection: @TypeOf(generic_post_connection).Override,
    moving: @TypeOf(generic_moving).Override,
    cloning: @TypeOf(generic_cloning).Override,

    pub fn restore(self: RegistriesOverride) void {
        self.cloning.restore();
        self.moving.restore();
        self.post_connection.restore();
        self.children_changed.restore();
        self.removing.restore();
        self.insertion.restore();
    }
};

pub fn overrideRegistriesForTest() RegistriesOverride {
    return .{
        .insertion = generic_insertion.overrideForTest(generic_insertion.get()),
        .removing = generic_removing.overrideForTest(generic_removing.get()),
        .children_changed = generic_children_changed.overrideForTest(generic_children_changed.get()),
        .post_connection = generic_post_connection.overrideForTest(generic_post_connection.get()),
        .moving = generic_moving.overrideForTest(generic_moving.get()),
        .cloning = generic_cloning.overrideForTest(generic_cloning.get()),
    };
}

inline fn connectedNode(node: *const NodeBase) bool {
    return node.is_connected or node.node_type == DOCUMENT_NODE;
}

// ============================================================================
// The dispatch
// ============================================================================

/// DOM insertion steps for `node` (insert step 7.7.3): the generic steps before the kind's, the
/// node's kind's, its parent's kind's steps for a child, the generic steps after.
pub fn runInsertion(node: *NodeBase) void {
    const lists = generic_insertion.read();
    const facts = Facts.of(node, node.is_connected, false);
    if (lists.before.mayPass(facts)) for (lists.before.slice()) |*step| {
        if (step.passes(facts, node)) _ = step.run(node);
    };
    const own = of(node);
    if (own) |steps| if (steps.insertion) |run| {
        _ = run(node);
    };
    const parent = node.parent_node;
    const parent_steps = if (parent) |p| of(p) else null;
    if (parent_steps) |steps| if (steps.child_insertion) |run| {
        _ = run(node, parent.?);
    };
    if (lists.after.mayPass(facts)) for (lists.after.slice()) |*step| {
        if (step.passes(facts, node)) _ = step.run(node);
    };
    if (auditing_now()) auditInsertion(node, lists, facts);
}

/// DOM removing steps for `node`, removed from `old_parent` (the subtree root's parent, for every
/// descendant too; remove steps 13-14).
pub fn runRemoving(node: *NodeBase, old_parent: ?*NodeBase) void {
    const root = node.parent_node == null;
    const lists = generic_removing.read();
    const facts = Facts.of(node, if (old_parent) |p| connectedNode(p) else false, root);
    if (lists.before.mayPass(facts)) for (lists.before.slice()) |*step| {
        if (step.passes(facts, node)) _ = step.run(node, old_parent);
    };
    const own = of(node);
    if (own) |steps| if (steps.removing) |run| {
        _ = run(node, old_parent);
    };
    // A child step's removal is the subtree root's alone: a descendant kept its parent.
    const parent_steps = if (root) (if (old_parent) |p| of(p) else null) else null;
    if (parent_steps) |steps| if (steps.child_removing) |run| {
        _ = run(node, old_parent.?);
    };
    if (lists.after.mayPass(facts)) for (lists.after.slice()) |*step| {
        if (step.passes(facts, node)) _ = step.run(node, old_parent);
    };
    if (auditing_now()) auditRemoving(node, old_parent, lists, facts, root);
}

/// DOM children changed steps for `parent`.
pub fn runChildrenChanged(parent: *NodeBase, change: ChildrenChange) void {
    const lists = generic_children_changed.read();
    const facts = Facts.of(parent, connectedNode(parent), false);
    if (lists.before.mayPass(facts)) for (lists.before.slice()) |*step| {
        if (step.passes(facts, parent)) _ = step.run(parent, change);
    };
    if (of(parent)) |steps| if (steps.children_changed) |run| {
        _ = run(parent, change);
    };
    if (lists.after.mayPass(facts)) for (lists.after.slice()) |*step| {
        if (step.passes(facts, parent)) _ = step.run(parent, change);
    };
    if (auditing_now()) auditChildrenChanged(parent, change, lists, facts);
}

/// Whether `node` has post-connection steps to run: its kind declares some, or a generic step's
/// filter accepts it. Insert steps 10-12 snapshot only such nodes.
pub fn needsPostConnection(node: *const NodeBase) bool {
    if (of(node)) |steps| if (steps.post_connection != null) return true;
    const lists = generic_post_connection.read();
    const facts = Facts.of(node, connectedNode(node), false);
    inline for (.{ &lists.before, &lists.after }) |list| {
        if (list.mayPass(facts)) for (list.slice()) |*step| {
            if (step.passes(facts, node)) return true;
        };
    }
    // A Debug build snapshots every node, and runPostConnection audits the skipped steps.
    return auditing_now();
}

/// DOM post-connection steps for `node`.
pub fn runPostConnection(node: *NodeBase) void {
    const lists = generic_post_connection.read();
    const facts = Facts.of(node, connectedNode(node), false);
    if (lists.before.mayPass(facts)) for (lists.before.slice()) |*step| {
        if (step.passes(facts, node)) _ = step.run(node);
    };
    if (of(node)) |steps| if (steps.post_connection) |run| {
        _ = run(node);
    };
    if (lists.after.mayPass(facts)) for (lists.after.slice()) |*step| {
        if (step.passes(facts, node)) _ = step.run(node);
    };
    if (auditing_now()) auditPostConnection(node, lists, facts);
}

/// DOM moving steps for `node`; `old_parent` is non-null for the subtree root alone.
pub fn runMoving(node: *NodeBase, old_parent: ?*NodeBase) void {
    const root = old_parent != null;
    const lists = generic_moving.read();
    const facts = Facts.of(node, node.is_connected, root);
    if (lists.before.mayPass(facts)) for (lists.before.slice()) |*step| {
        if (step.passes(facts, node)) _ = step.run(node, old_parent);
    };
    if (of(node)) |steps| if (steps.moving) |run| {
        _ = run(node, old_parent);
    };
    // A child's steps, for its new parent's kind and, when it moved out of another, its old one's.
    const new_steps = if (node.parent_node) |p| of(p) else null;
    const new_run = if (new_steps) |steps| steps.child_moving else null;
    if (new_run) |run| _ = run(node, old_parent);
    const old_steps = if (old_parent) |p| of(p) else null;
    if (old_steps) |steps| if (steps.child_moving) |run| {
        if (new_run == null or new_run.? != run) _ = run(node, old_parent);
    };
    if (lists.after.mayPass(facts)) for (lists.after.slice()) |*step| {
        if (step.passes(facts, node)) _ = step.run(node, old_parent);
    };
    if (auditing_now()) auditMoving(node, old_parent, lists, facts);
}

/// DOM cloning steps for `node` and its `copy` ("clone a node" step 3).
pub fn runCloning(node: *runtime.Instance, copy: *runtime.Instance, subtree: bool) !void {
    const base = nodeBaseOf(node) orelse return;
    const lists = generic_cloning.read();
    const facts = Facts.of(base, connectedNode(base), false);
    if (lists.before.mayPass(facts)) for (lists.before.slice()) |*step| {
        if (step.passes(facts, base)) _ = try step.run(node, copy, subtree);
    };
    if (ofInstance(node)) |steps| if (steps.cloning) |run| {
        _ = try run(node, copy, subtree);
    };
    if (lists.after.mayPass(facts)) for (lists.after.slice()) |*step| {
        if (step.passes(facts, base)) _ = try step.run(node, copy, subtree);
    };
    if (auditing_now()) try auditCloning(node, copy, subtree, base, lists, facts);
}

fn nodeBaseOf(instance: *runtime.Instance) ?*NodeBase {
    return @import("instance_bridge.zig").getNodeBase(instance);
}

// ============================================================================
// The Debug audit ([ruling ins653-2]): every step the dispatch skipped is called, and none may act
// ============================================================================

/// Whether this build audits the dispatch: Debug, the unit tests and the bug-finding runner.
pub const audits = builtin.mode == .debug;

/// Process-wide, written once at start-up (hook.zig): whether a Debug build audits. Only a test
/// turns it off (`overrideAuditForTest`) - one that counts how often a step of its own is called,
/// which the audit's own calls of the steps it skipped would count too.
var auditing: hook.Hook(bool) = .init(true);

pub fn overrideAuditForTest(on: bool) @TypeOf(auditing).Override {
    return auditing.overrideForTest(on);
}

inline fn auditing_now() bool {
    return audits and auditing.get();
}

/// One level's declared steps and the interface that declares them.
const Declared = struct { kind: Kind, steps: *const Steps, name: []const u8 };

/// Process-wide, written once at start-up (hook.zig): every interface whose OWN impl level
/// declares steps, for the audit (`installDeclared`). Installed by the interfaces' process start
/// (Document's installHooks), never computed here: listing them names every interface's steps,
/// and so links every impl into whatever links this file (src/dom's own tests link no engine).
var declared: hook.Hook([]const Declared) = .init(&.{});

/// Install the audit's list of declared steps from the generated interfaces module (a Debug
/// build's; a release build lists none).
pub fn installDeclared(comptime Interfaces: type) void {
    if (!audits) return;
    declared.install(comptime declaredStepsOf(Interfaces));
}

/// Every interface of `Interfaces` whose OWN impl level declares steps: found through each
/// generated State's `internal_state` (runtime.FlattenedState), as runtime finds them, so nothing
/// names an impl.
fn declaredStepsOf(comptime Interfaces: type) []const Declared {
    const interfaces = Interfaces;
    comptime {
        @setEvalBranchQuota(2_000_000);
        var out: []const Declared = &.{};
        for (@typeInfo(interfaces).@"struct".decl_names) |decl_name| {
            const member = @field(interfaces, decl_name);
            if (@TypeOf(member) != type) continue;
            // hasdecl: a member of the generated interfaces module - an interface declares State and vtable, process_hooks and the other helpers do not
            if (@typeInfo(member) != .@"struct" or !@hasDecl(member, "State") or !@hasDecl(member, "vtable")) continue;
            const State = member.State;
            const Internal = ownInternal(State) orelse continue;
            // hasdecl: a level's impl InternalState (src/webidl/impls/*.zig) - the node types with DOM steps declare node_steps
            if (!@hasDecl(Internal, "node_steps")) continue;
            out = out ++ &[_]Declared{.{ .kind = Kind.of(State), .steps = &Internal.node_steps, .name = decl_name }};
        }
        const final = out[0..out.len].*;
        return &final;
    }
}

fn ownInternal(comptime State: type) ?type {
    comptime {
        // hasdecl: an interface's generated State (runtime.FlattenedState declares internal_state; a hand-written State does not)
        if (@typeInfo(State) != .@"struct" or !@hasDecl(State, "internal_state")) return null;
        const T = State.internal_state orelse return null;
        if (@typeInfo(T) != .@"struct") return null;
        return T;
    }
}

fn implementsKind(node: ?*const NodeBase, kind: Kind) bool {
    const instance = (node orelse return false).registeredInstance() orelse return false;
    return kind.matches(instance);
}

/// Whether the dispatch ran `run` - the `field` step of some kind - for `subject`: one kind that
/// declares that same function is `subject`'s (one step function can serve two kinds, as the
/// SMIL steps serve the svg element and the animation elements).
fn dispatchedFor(subject: ?*const NodeBase, comptime field: []const u8, run: anytype) bool {
    for (declared.get()) |d| {
        const declared_step = @field(d.steps.*, field) orelse continue;
        if (declared_step == run and implementsKind(subject, d.kind)) return true;
    }
    return false;
}

fn skippedActed(comptime what: []const u8, name: []const u8) noreturn {
    std.log.scoped(.node_steps).err("audit: a skipped {s} step ({s}) acted", .{ what, name });
    invariant.fail(@src(), "a DOM step the dispatch by kind or a generic step's filter skipped would have acted");
}

fn auditInsertion(node: *NodeBase, lists: *const Lists(Insertion), facts: u8) void {
    inline for (.{ &lists.before, &lists.after }) |list| for (list.slice()) |*step| {
        if (!step.passes(facts, node) and step.run(node)) skippedActed("generic insertion", "a generic step");
    };
    for (declared.get()) |d| {
        if (d.steps.insertion) |run| if (!dispatchedFor(node, "insertion", run) and run(node)) skippedActed("insertion", d.name);
        if (d.steps.child_insertion) |run| if (node.parent_node) |p| if (!dispatchedFor(p, "child_insertion", run) and run(node, p)) skippedActed("child insertion", d.name);
    }
}

fn auditRemoving(node: *NodeBase, old_parent: ?*NodeBase, lists: *const Lists(Removing), facts: u8, root: bool) void {
    inline for (.{ &lists.before, &lists.after }) |list| for (list.slice()) |*step| {
        if (!step.passes(facts, node) and step.run(node, old_parent)) skippedActed("generic removing", "a generic step");
    };
    for (declared.get()) |d| {
        if (d.steps.removing) |run| if (!dispatchedFor(node, "removing", run) and run(node, old_parent)) skippedActed("removing", d.name);
        if (d.steps.child_removing) |run| if (old_parent) |p| {
            const dispatched = root and dispatchedFor(p, "child_removing", run);
            if (!dispatched and run(node, p)) skippedActed("child removing", d.name);
        };
    }
}

fn auditChildrenChanged(parent: *NodeBase, change: ChildrenChange, lists: *const Lists(ChildrenChanged), facts: u8) void {
    inline for (.{ &lists.before, &lists.after }) |list| for (list.slice()) |*step| {
        if (!step.passes(facts, parent) and step.run(parent, change)) skippedActed("generic children changed", "a generic step");
    };
    for (declared.get()) |d| {
        if (d.steps.children_changed) |run| if (!dispatchedFor(parent, "children_changed", run) and run(parent, change)) skippedActed("children changed", d.name);
    }
}

fn auditPostConnection(node: *NodeBase, lists: *const Lists(PostConnection), facts: u8) void {
    inline for (.{ &lists.before, &lists.after }) |list| for (list.slice()) |*step| {
        if (!step.passes(facts, node) and step.run(node)) skippedActed("generic post-connection", "a generic step");
    };
    for (declared.get()) |d| {
        if (d.steps.post_connection) |run| if (!dispatchedFor(node, "post_connection", run) and run(node)) skippedActed("post-connection", d.name);
    }
}

fn auditMoving(node: *NodeBase, old_parent: ?*NodeBase, lists: *const Lists(Moving), facts: u8) void {
    inline for (.{ &lists.before, &lists.after }) |list| for (list.slice()) |*step| {
        if (!step.passes(facts, node) and step.run(node, old_parent)) skippedActed("generic moving", "a generic step");
    };
    for (declared.get()) |d| {
        if (d.steps.moving) |run| if (!dispatchedFor(node, "moving", run) and run(node, old_parent)) skippedActed("moving", d.name);
        if (d.steps.child_moving) |run| {
            const dispatched = dispatchedFor(node.parent_node, "child_moving", run) or dispatchedFor(old_parent, "child_moving", run);
            if (!dispatched and run(node, old_parent)) skippedActed("child moving", d.name);
        }
    }
}

fn auditCloning(node: *runtime.Instance, copy: *runtime.Instance, subtree: bool, base: *NodeBase, lists: *const Lists(Cloning), facts: u8) !void {
    inline for (.{ &lists.before, &lists.after }) |list| for (list.slice()) |*step| {
        if (!step.passes(facts, base) and try step.run(node, copy, subtree)) skippedActed("generic cloning", "a generic step");
    };
    for (declared.get()) |d| {
        if (d.steps.cloning) |run| if (!dispatchedFor(base, "cloning", run) and try run(node, copy, subtree)) skippedActed("cloning", d.name);
    }
}

test "a Kind matches the interface it was made from and its derived ones" {
    // Pinned with real interfaces in tests/dom/ins653_node_steps_test.zig.
    _ = Kind;
}
