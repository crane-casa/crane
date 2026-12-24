//! Implementation for Comment interface
//! DOM §4.11 - Comment nodes contain arbitrary character data (comments)
//!
//! Inheritance: Comment → CharacterData → Node → EventTarget

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const webidl = @import("webidl");
const Comment = interfaces.Comment;

pub const State = Comment.State;

pub const ImplError = error{
    NotImplemented,
    InvalidStateError,
    OutOfMemory,
};

/// Internal state for Comment
/// Comment doesn't need additional state beyond CharacterData
pub const InternalState = struct {
    /// Kept by value in this interface's own State (runtime.OwnState, the
    /// State's `_embedded`; lane perf2 batch 5, Z7): a node is one block.
    pub const embedded_in_state = true;

    /// Nothing to end (dom.plain_teardown).
    pub const plain_teardown: @import("dom").plain_teardown.Level = .nothing;

    // Nothing here (lane perf2 batch 6): its one field was an allocator copy
    // nothing read, 16 bytes on every Comment.

    pub fn deinit(self: *InternalState) void {
        _ = self;
    }
};

// Its internal state, in its own generated State (`own._internal`): runtime.OwnState.
const utils = @import("webidl").utils;
const Registry = runtime.OwnState(State, InternalState);

/// Comment's own construction steps: the generated chain runs CharacterData's first.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = allocator;
    _ = args;

    // Initialize Comment internal state in its own State (runtime.OwnState)
    // The block is the arena's, and `Registry.remove` returns it to the
    // arena. With `set` it was dropped from the map and held to process
    // exit - 904 bytes per discarded element, measured.
    const internal = Registry.createFor(StateType, instance);
    internal.* = .{};
}

/// Get Comment's internal state
pub fn getInternalState(instance: *runtime.Instance) ?*InternalState {
    return Registry.get(instance);
}

/// Comment's own teardown: the generated chain runs CharacterData's after it.
pub fn deinitOwn(instance: *runtime.Instance) void {
    // Clean up its internal state
    if (Registry.get(instance)) |internal| {
        internal.deinit();
    }
    Registry.remove(instance);
}

/// Constructor implementation
/// DOM §4.11 - Comment(data)
/// Creates a new Comment node with the given data
pub fn call_constructor(ctx: runtime.Context, data: webidl.Opt(runtime.DOMString)) !*runtime.Instance {
    // The data is CharacterData's construction argument.
    const data_slice = if (data.was_passed) data.value.asSlice() else "";
    const realm = ctx.realm orelse return error.InvalidStateError;
    const global: *runtime.Instance = @ptrCast(@alignCast(realm.global_object orelse return error.InvalidStateError));
    const document = try interfaces.Window.get_document(global);
    const instance = try Comment.initWith(ctx.allocator, ctx, .{ .data = data_slice });
    // Until it is returned, the construction holds the node's creator's
    // reference: a failed step frees it - uninserted, unwrapped - through
    // Node's own teardown (dom.node_creation.releaseIfUnwrapped). Its deinit
    // alone was a destructor, not a free: the slot and State stayed until
    // the Browser ended (lane ctor1).
    const generation = runtime.SlabAllocator.generationOf(instance);
    errdefer @import("dom").node_creation.releaseIfUnwrapped(instance, generation);
    // Constructor steps: node document is the current global's document.
    try @import("dom").node_document.set(instance, document);
    return instance;
}

/// `new Comment(data)`, answered from the call's own words (codegen direct_members.zig `constructors`): the node its realm's
/// document makes of `data`, which is what the steps above come to.
pub fn direct_constructor(realm: runtime.Context, data: *@import("dom").CallText) error{AskGeneric}!*runtime.Instance {
    const global: *runtime.Instance = @ptrCast(@alignCast((realm.realm orelse return error.AskGeneric).global_object orelse return error.AskGeneric));
    const document = interfaces.Window.get_document(global) catch return error.AskGeneric;
    // The document's own node is of the document's realm.
    if (document.ctx != realm) return error.AskGeneric;
    return (try interfaces.Document.direct_createComment(@import("dom").node_base.ofState(document.state), data)).instance();
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    // Its states left at its Browser's end (Browser.deinit).
    @import("dom").teardown_sweeps.install(.node_types, &sweepRemaining);
}

/// dom.teardown_sweeps: at its Browser's end, every Comment state still in
/// `scope`'s table - an orphan's no teardown reached - frees what it owns.
fn sweepRemaining(scope: *runtime.BrowserScope) void {
    Registry.deinitAllAndClear(scope);
}
