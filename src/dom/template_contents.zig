//! HTML 4.12.3 template ownership; each owner installs only its algorithms.
//! lint-impls: hook for Document, HTMLTemplateElement
//!
//! Which template a fragment is the contents of is that fragment's to say, and its state's one fact (`FragmentState`): what climbs
//! from a node in there to the template's own tree (dom.refcount) reads it here.
const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const process_start = @import("process_start.zig");
const instance_bridge = @import("instance_bridge.zig");
const node_base = @import("node_base.zig");
const NodeBase = node_base.NodeBase;
const refcount = @import("refcount.zig");
const wrapper_tracing = @import("wrapper_tracing.zig");
const engine = @import("engine");
const Hook = @import("hook.zig").Hook;

/// DocumentFragment's own state, in its generated State: its impl's `InternalState`. A ShadowRoot is one too, and names its host elsewhere.
pub const FragmentState = struct {
    /// Kept by value in this interface's own State (runtime.OwnState, the
    /// State's `_embedded`; lane perf2 batch 5, Z7): a node is one block.
    pub const embedded_in_state = true;

    /// Nothing to end: a template's contents name their template and hold nothing of it (dom.plain_teardown).
    pub const plain_teardown: @import("plain_teardown.zig").Level = .fragment;

    // No allocator copy (lane perf2 batch 7): nothing read it - 16 bytes on
    // every fragment. What a node allocates is its Browser's
    // (runtime.allocatorOf), the allocator it was made with (asserted in
    // Node's initOwn).

    /// The template whose contents this fragment is, null for any other: a native pointer, checked by
    /// generation on every read (`hostOf`). No edge is traced to the
    /// template's wrapper: that made a wrapper for a template script had not seen
    /// yet - from then on the collector's to free with it - and a constructor
    /// binding the template to NewTarget's object would replace that wrapper
    /// (PR-M1). The template owns the fragment natively instead
    /// (`ownedByLiveTemplate`).
    host: ?*runtime.Instance = null,
    host_generation: u64 = 0,
};

const FragmentRegistry = runtime.OwnState(interfaces.DocumentFragment.State, FragmentState);

/// Whether `instance` is a DocumentFragment, and no ShadowRoot. (Its vtable would bring the engine into every program that has the counts.)
inline fn isFragment(instance: *const runtime.Instance) bool {
    return instance.vtable.interface_key == comptime runtime.interfaceKey(interfaces.DocumentFragment.Meta.name);
}

/// `node`'s, a DocumentFragment that is no ShadowRoot; null for any other node, and once its teardown let go of it.
inline fn fragmentState(node: *const NodeBase, instance: *const runtime.Instance) ?*FragmentState {
    if (!isFragment(instance)) return null;
    const state: *interfaces.DocumentFragment.State = @ptrFromInt(@intFromPtr(node) - node_base.offset_in_state);
    return @constCast(FragmentRegistry.ofState(state));
}

pub const Hooks = struct {
    owner_document: ?*const fn (*runtime.Instance) anyerror!*runtime.Instance = null,
    existing_owner_document: ?*const fn (*runtime.Instance) ?*runtime.Instance = null,
    made: ?*const fn (*runtime.Instance) ?*runtime.Instance = null,
};

// process-wide: owner algorithms are identical for every Browser and installed only at process start
var hooks: Hook(Hooks) = .init(.{});

pub fn install(owned: Hooks) void {
    // Read, change, install: an install of what is there writes nothing.
    var next = hooks.get();
    inline for (@typeInfo(Hooks).@"struct".field_names) |field_name| {
        if (@field(owned, field_name)) |algorithm| @field(next, field_name) = algorithm;
    }
    hooks.install(next);
}

pub fn ownerDocument(document: *runtime.Instance) !*runtime.Instance {
    const algorithm = hooks.read().owner_document orelse return error.InvalidStateError;
    return algorithm(document);
}

/// HTML4.12.3's already-existing appropriate template owner, without
/// running the creating algorithm. Borrowed; null when none is established.
pub fn existingOwnerDocument(document: *runtime.Instance) ?*runtime.Instance {
    const algorithm = hooks.read().existing_owner_document orelse return null;
    return algorithm(document);
}

/// `contents`, a fragment that is nobody's, is what `template` has from here on: both live.
pub fn setHost(contents: *NodeBase, template: *NodeBase) error{InvalidStateError}!void {
    const state = fragmentState(contents, contents.instance()) orelse return error.InvalidStateError;
    const template_instance = template.instance();
    state.host = template_instance;
    state.host_generation = runtime.SlabAllocator.generationOf(template_instance);
    // The contents' holds count in the template's chain from here on (the
    // host-including chain of docs/refcount-design.md 1.4).
    refcount.hostAttached(contents, template);
}

/// The template whose contents `node`, which stands, is; null for any other node, and once that template has gone.
pub inline fn hostOf(node: *const NodeBase, instance: *const runtime.Instance) ?*NodeBase {
    const state = fragmentState(node, instance) orelse return null;
    return node_base.ofLiveNode(hostIn(state) orelse return null);
}

inline fn hostIn(state: *const FragmentState) ?*runtime.Instance {
    const template = state.host orelse return null;
    return if (runtime.SlabAllocator.generationOf(template) == state.host_generation) template else null;
}

/// `fragment` is no template's contents from here on.
inline fn clearHost(fragment: *const NodeBase, instance: *const runtime.Instance) void {
    const state = fragmentState(fragment, instance) orelse return;
    state.host = null;
    state.host_generation = 0;
}

/// The template whose contents `fragment` is has gone: the fragment is no
/// longer any template's (`ownedByLiveTemplate` answers false from now on),
/// and lives on only while script holds it.
pub fn releaseHost(fragment: *runtime.Instance) void {
    const content = instance_bridge.getNodeBase(fragment) orelse return;
    clearHost(content, fragment);
    // A detached root of its (inert) document from here on.
    refcount.hostGone(content);
}

/// Whether `contents`, the contents of `template`, is freed with it: the
/// question the template's own teardown asks, and the loop that empties the
/// contents before it (dom.tree_teardown).
pub fn goesWithItsTemplate(template: *const runtime.Instance, contents: *runtime.Instance) bool {
    if (!template.ctx.hasEngine()) return true;
    const unwrapped = runtime.instance_lifecycle.provablyUnwrapped(engine.capabilities.wrap_tracking != .unsupported, contents);
    const base = instance_bridge.getNodeBase(contents);
    // A realm's end frees what the realm holds, whatever the counts say - but
    // never under a wrapper its sweep is still to reach. The contents' own
    // wrapper state answers only for the contents since the wrapper redesign's
    // P7 (a wrap wraps no ancestor), so its tree is asked too.
    if (runtime.cleanup_coordinator.isContextTearingDown())
        return unwrapped and (base == null or !wrapper_tracing.holdsWrapper(base.?));
    // Held - a wrapper's reference, a native holder's - it is left to the
    // counts (refcount step 7): the last release makes it garbage, and the
    // agent's queue frees it.
    if (base) |root| if (root.subtree_holds != 0) return false;
    return unwrapped or !engine.hasWrapper(contents);
}

/// The template whose contents `fragment` is is being torn down, and the
/// caller frees the fragment now: it is no template's, and no tree of its own
/// either (refcount.hostedGoes).
pub fn goesWithHost(fragment: *runtime.Instance) void {
    const content = instance_bridge.getNodeBase(fragment) orelse return;
    clearHost(content, fragment);
    refcount.hostedGoes(content);
}

/// A template's contents, or null for anything else - and for a template
/// whose contents nobody asked for yet: they are made when they are, and are
/// empty until then (HTMLTemplateElement's establishContents). Makes none, so
/// a collection's walk and a teardown may ask.
pub fn contentOf(node: *runtime.Instance) ?*runtime.Instance {
    if (node.stateAs(interfaces.HTMLTemplateElement.State) == null) return null;
    const algorithm = hooks.read().made orelse return null;
    return algorithm(node);
}

/// Whether `fragment` is the template contents of a template that is alive:
/// that template owns it natively (WebKit's HTMLTemplateElement keeps a
/// RefPtr to its content, Blink's traces content_), so the collector taking
/// the fragment's wrapper must not free it - the template's teardown does, or
/// hands it to its wrapper (`releaseHost`). The DEFAULT is false: anything
/// that is not a template's contents - an ordinary fragment, a shadow root, a
/// non-node - is not owned this way (tests/v8/template_owns_predicate_test.zig).
pub fn ownedByLiveTemplate(fragment: *runtime.Instance) bool {
    return isFragment(fragment) and host(fragment) != null;
}

/// The host of `fragment`, a DocumentFragment that stands: its template, or a shadow root's own; null for one that has none.
pub fn host(fragment: *runtime.Instance) ?*runtime.Instance {
    if (fragment.stateAs(interfaces.ShadowRoot.State) != null)
        return interfaces.ShadowRoot.get_host(fragment) catch null;
    const node = instance_bridge.getNodeBase(fragment) orelse return null;
    return hostIn(fragmentState(node, fragment) orelse return null);
}

/// The parser targets a template's contents, while
/// ordinary DOM appendChild still targets the template element itself.
pub fn insertionTarget(node: *runtime.Instance) !*runtime.Instance {
    if (node.stateAs(interfaces.HTMLTemplateElement.State) != null)
        return interfaces.HTMLTemplateElement.get_content(node);
    return node;
}

/// Where the children are that the fragment serializer reads for `node`:
/// `insertionTarget`, or null for a template that has no contents yet, and so
/// no child in them.
pub fn readTarget(node: *runtime.Instance) ?*runtime.Instance {
    if (node.stateAs(interfaces.HTMLTemplateElement.State) != null) return contentOf(node);
    return node;
}

test "an absent owner algorithm fails without dereferencing an instance" {
    const override = hooks.overrideForTest(.{});
    defer override.restore();
    var document: runtime.Instance = undefined;
    try std.testing.expectError(error.InvalidStateError, ownerDocument(&document));
}
