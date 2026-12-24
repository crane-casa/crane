//! HTML 4.12.3 template ownership; each owner installs only its algorithms.
//! lint-impls: hook for Document, HTMLTemplateElement, DocumentFragment
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const process_start = @import("process_start.zig");
const instance_bridge = @import("instance_bridge.zig");
const NodeBase = @import("node_base.zig").NodeBase;
const refcount = @import("refcount.zig");
const wrapper_tracing = @import("wrapper_tracing.zig");
const engine = @import("engine");
const Hook = @import("hook.zig").Hook;

pub const Hooks = struct {
    owner_document: ?*const fn (*runtime.Instance) anyerror!*runtime.Instance = null,
    existing_owner_document: ?*const fn (*runtime.Instance) ?*runtime.Instance = null,
    made: ?*const fn (*runtime.Instance) ?*runtime.Instance = null,
    set_host: ?*const fn (*runtime.Instance, *runtime.Instance) anyerror!void = null,
    host: ?*const fn (*runtime.Instance) ?*runtime.Instance = null,
    clear_host: ?*const fn (*runtime.Instance) void = null,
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
pub fn setHost(contents: *NodeBase, template: *NodeBase) !void {
    const algorithm = hooks.read().set_host orelse return error.InvalidStateError;
    try algorithm(contents.instance(), template.instance());
    // The contents' holds count in the template's chain from here on (the
    // host-including chain of docs/refcount-design.md 1.4).
    refcount.hostAttached(contents, template);
}

/// The template whose contents `fragment` is has gone: the fragment is no
/// longer any template's (`ownedByLiveTemplate` answers false from now on),
/// and lives on only while script holds it.
pub fn releaseHost(fragment: *runtime.Instance) void {
    const algorithm = hooks.read().clear_host orelse return;
    algorithm(fragment);
    // A detached root of its (inert) document from here on.
    if (instance_bridge.getNodeBase(fragment)) |content| refcount.hostGone(content);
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
    const algorithm = hooks.read().clear_host orelse return;
    algorithm(fragment);
    if (instance_bridge.getNodeBase(fragment)) |content| refcount.hostedGoes(content);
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
    if (fragment.stateAs(interfaces.DocumentFragment.State) == null) return false;
    if (fragment.stateAs(interfaces.ShadowRoot.State) != null) return false;
    const algorithm = hooks.read().host orelse return false;
    return algorithm(fragment) != null;
}

pub fn host(fragment: *runtime.Instance) ?*runtime.Instance {
    if (fragment.stateAs(interfaces.ShadowRoot.State) != null)
        return interfaces.ShadowRoot.get_host(fragment) catch null;
    const algorithm = hooks.read().host orelse return null;
    return algorithm(fragment);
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
    const std = @import("std");
    const override = hooks.overrideForTest(.{});
    defer override.restore();
    var document: runtime.Instance = undefined;
    try std.testing.expectError(error.InvalidStateError, ownerDocument(&document));
    var node: NodeBase = undefined;
    try std.testing.expectError(error.InvalidStateError, setHost(&node, &node));
}
