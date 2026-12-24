//! Implementation for DocumentFragment interface
//!
//! Spec: https://dom.spec.whatwg.org/#interface-documentfragment
//! WHATWG DOM Standard §4.8
//!
//! DocumentFragment is a lightweight container for DOM nodes.
//! It's commonly used to build up DOM structures before inserting them.
//!
//! Migrated from: webidl/src/dom/DocumentFragment.zig

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const DocumentFragment = interfaces.DocumentFragment;
const dom = @import("dom");

// Import mixins for shared interface methods
const mixins = @import("mixins");

pub const State = DocumentFragment.State;

pub const ImplError = error{
    NotImplemented,
    InvalidStateError,
    OutOfMemory,
    SyntaxError,
};

/// Its own state: whose contents it is, which src/dom reads (dom.template_contents).
pub const InternalState = dom.template_contents.FragmentState;

// Its internal state, in its own generated State (`own._internal`): runtime.OwnState.
const utils = @import("webidl").utils;
const Registry = runtime.OwnState(State, InternalState);

pub fn installHooks() void {
    // Its states left at its Browser's end (Browser.deinit).
    @import("dom").teardown_sweeps.install(.node_types, &sweepRemaining);
}

/// Public function to get internal state (for other impls that need it)
pub fn getInternalState(instance: *runtime.Instance) ?*InternalState {
    return Registry.get(instance);
}

/// DocumentFragment's own construction steps: the generated chain runs Node's first.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = allocator;
    _ = StateType;
    _ = args;
    // Initialize DocumentFragment's own internal state and register it
    // The block is the arena's, and `Registry.remove` returns it to the
    // arena. With `set` it was dropped from the map and held to process
    // exit - 904 bytes per discarded element, measured.
    const internal = try Registry.create(instance);
    internal.* = .{};
}

/// DocumentFragment's own teardown: the generated chain runs Node's after it.
pub fn deinitOwn(instance: *runtime.Instance) void {
    Registry.remove(instance);
}

/// Constructor implementation
/// DOM §4.8 - DocumentFragment()
pub fn call_constructor(ctx: runtime.Context) !*runtime.Instance {
    const realm = ctx.realm orelse return error.InvalidStateError;
    const global: *runtime.Instance = @ptrCast(@alignCast(realm.global_object orelse return error.InvalidStateError));
    const document = try interfaces.Window.get_document(global);
    // As the document's own factory makes one, from the last it made: what the steps below come to, where the document is of this realm.
    if (document.ctx == ctx) {
        if (interfaces.Document.direct_createDocumentFragment(dom.node_base.ofState(document.state))) |fragment| return fragment.instance() else |_| {}
    }
    const instance = try DocumentFragment.init(ctx.allocator, ctx);
    // Until it is returned, the construction holds the node's creator's
    // reference: a failed step frees it - uninserted, unwrapped - through
    // Node's own teardown (dom.node_creation.releaseIfUnwrapped). Its deinit
    // alone was a destructor, not a free: the slot and State stayed until
    // the Browser ended (lane ctor1).
    const generation = runtime.SlabAllocator.generationOf(instance);
    errdefer @import("dom").node_creation.releaseIfUnwrapped(instance, generation);
    // Constructor steps: node document is the current global's document.
    try dom.node_document.set(instance, document);
    return instance;
}

// =============================================================================
// ParentNode Mixin Getters
// =============================================================================

// =============================================================================
// ParentNode Mixin Operations
// =============================================================================

// =============================================================================
// NonElementParentNode Mixin Operations
// =============================================================================

/// dom.teardown_sweeps: at its Browser's end, every DocumentFragment state still in
/// `scope`'s table - an orphan's no teardown reached - frees what it owns.
fn sweepRemaining(scope: *runtime.BrowserScope) void {
    Registry.deinitAllAndClear(scope);
}
