//! Implementation for DOMRectList interface
//!
//! CSSOM View Module - DOMRectList
//! Spec: https://drafts.csswg.org/cssom-view/#domrectlist
//!
//! ```idl
//! [Exposed=Window]
//! interface DOMRectList {
//!   readonly attribute unsigned long length;
//!   getter DOMRect? item(unsigned long index);
//! };
//! ```
//!
//! What getClientRects() returns. Its rects are set natively, by the member
//! that makes the list (Element's getClientRects, CSSOM View 6 steps 2-3),
//! through the hook this impl installs (dom.rect_lists): no other impl
//! reaches into this one.
//!
//! The list keeps the rects as the numbers they are, and makes a DOMRect of
//! one when the page asks for it (GitHub #968): most pages read the length
//! of a list, or its first rect. Blink makes them all at once (DOMRectList's
//! `HeapVector<Member<DOMRect>>`); a list with one is an object, a block and
//! an edge less here.
//!
//! Lifetime (GitHub #309's "traced entries"). A DOMRectList keeps the
//! DOMRects it made alive the browsers' way: Blink traces them
//! (DOMRectList::Trace). Here each is held by an edge from the list's wrapper
//! (engine.traceChild, one slot per index: "rect.<i>"), FileList's pattern.
//! The list never frees a rect: a DOMRect's lifetime is its wrapper's. The
//! pointer kept beside each edge carries the rect's slab generation and
//! realm (KeptInstance): only the teardown net, so a rect a realm's teardown
//! freed reads as absent, never as a freed or reissued object.

const std = @import("std");
const invariant = @import("invariant");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const engine = @import("engine");
const dom = @import("dom");
const KeptInstance = dom.custom_elements.KeptInstance;
const Rect = dom.client_rects.Rect;
const InternalStateAccessor = @import("webidl").utils.InternalStateAccessor;
const DOMRectList = interfaces.DOMRectList;

pub const State = DOMRectList.State;

pub const ImplError = error{
    NotImplemented,
    InvalidState,
    OutOfMemory,
};

/// The list's rects, in order, in one block of memory with them behind it. A
/// list of nothing (an element with no box) has none, and reads as empty.
pub const InternalState = struct {
    /// `rectSlot`'s place in the wrapper.
    pub const traced_fields: u8 = 1;

    allocator: std.mem.Allocator,
    rects: []const Rect,
    /// The DOMRects that were asked for, each kept by the edge in slot
    /// "rect.<index>"; null before the first.
    objects: ?[]?KeptInstance = null,

    const alignment: std.mem.Alignment = .fromByteUnits(@max(@alignOf(InternalState), @alignOf(Rect)));
    const start = std.mem.alignForward(usize, @sizeOf(InternalState), @alignOf(Rect));

    fn create(allocator: std.mem.Allocator, rects: []const Rect) error{OutOfMemory}!*InternalState {
        // std's `alloc` fills what it gives, in every safe build.
        const memory = allocator.rawAlloc(start + @sizeOf(Rect) * rects.len, alignment, @returnAddress()) orelse return error.OutOfMemory;
        const own: [*]Rect = @ptrCast(@alignCast(memory + start));
        @memcpy(own[0..rects.len], rects);
        const self: *InternalState = @ptrCast(@alignCast(memory));
        self.* = .{ .allocator = allocator, .rects = own[0..rects.len] };
        return self;
    }

    fn destroy(self: *InternalState) void {
        const allocator = self.allocator;
        if (self.objects) |objects| allocator.free(objects);
        const memory: [*]u8 = @ptrCast(self);
        allocator.rawFree(memory[0 .. start + @sizeOf(Rect) * self.rects.len], alignment, @returnAddress());
    }
};

/// The slot that keeps the rect at `index`: Blink's `list_[index]`. The first
/// has a place in the list's wrapper itself: it is the one that a page asks
/// for (`el.getClientRects()[0]`).
fn rectSlot(buffer: []u8, index: usize) engine.TracedSlot {
    return .{
        .name = std.fmt.bufPrint(buffer, "rect.{d}", .{index}) catch |err| invariant.unexpected(err, @src()),
        .field = if (index == 0) 0 else null,
    };
}

/// Initialize instance (creates the instance)
pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    return runtime.Instance.init(allocator, StateType, vtable, ctx);
}

/// Deinitialize instance: the list's own storage, never its rects. A list
/// freed without ever being wrapped lets the holds waiting for its wrapper
/// go; a collected one's edges went with the wrapper.
pub fn deinit(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return;
    state.own._internal = null;
    if (internal.objects) |objects| for (objects, 0..) |object, index| if (object != null) {
        var buffer: [32]u8 = undefined;
        engine.forgetTracedChild(instance, rectSlot(&buffer, index));
    };
    internal.destroy();
    // NOTE: Do NOT call runtime.Instance.deinit() - GC layer handles slab freeing
}

/// The process-wide hook: DOMRectList's step with no IDL member.
pub fn installHooks() void {
    dom.rect_lists.install(.{ .fill = &fill });
}

const Accessor = InternalStateAccessor(InternalState, State, *runtime.Instance);

fn getInternal(instance: *runtime.Instance) ?*InternalState {
    return Accessor.get(instance);
}

/// dom.rect_lists.fill: `list`, which its maker has made and nobody has seen,
/// is of `rects`.
fn fill(list: *runtime.Instance, rects: []const Rect) error{ OutOfMemory, InvalidState }!void {
    const state = list.stateAs(State) orelse return error.InvalidState;
    invariant.assert(state.own._internal == null, @src());
    if (rects.len == 0) return;
    state.own._internal = try .create(list.ctx.allocator, rects);
}

/// Getter for length
/// Spec: https://drafts.csswg.org/cssom-view/#dom-domrectlist-length
/// "The length attribute must return the total number of DOMRect objects
/// associated with the object."
pub fn get_length(instance: *runtime.Instance) anyerror!u32 {
    return direct_length(instance.getState(State));
}

/// `length`, a direct member (codegen/direct_members.zig).
pub fn direct_length(state: *const State) u32 {
    const internal = state.own._internal orelse return 0;
    return @intCast(internal.rects.len);
}

/// Operation: item
/// Spec: https://drafts.csswg.org/cssom-view/#dom-domrectlist-item
/// "The item(index) method, when invoked, must return null when index is
/// greater than or equal to the number of DOMRect objects associated with
/// the DOMRectList. Otherwise, the DOMRect object at index must be returned.
/// Indices are zero-based."
pub fn call_item(instance: *runtime.Instance, index: u32) anyerror!?*runtime.Instance {
    const internal = getInternal(instance) orelse return null;
    if (index >= internal.rects.len) return null;
    const objects = internal.objects orelse none: {
        const objects = try internal.allocator.alloc(?KeptInstance, internal.rects.len);
        @memset(objects, null);
        internal.objects = objects;
        break :none objects;
    };
    if (objects[index]) |*object| return object.get();
    const rect = internal.rects[index];
    const object = try interfaces.DOMRect.call_constructor(instance.ctx, .passed(rect.x), .passed(rect.y), .passed(rect.width), .passed(rect.height));
    errdefer runtime.gc.releaseOwned(object);
    // Kept, then listed (lane traceerr1).
    var buffer: [32]u8 = undefined;
    try engine.traceChildChecked(instance, object, rectSlot(&buffer, index));
    objects[index] = .of(object);
    return object;
}
