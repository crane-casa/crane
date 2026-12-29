//! Groups of effects (Web Animations 2 2.9, 4.3 and 4.7 to 4.9; GitHub #223): the tree that a page makes of its effects with GroupEffect and SequenceEffect.
//! No browser has them.
//!
//! In the draft's IDL a group is no AnimationEffect: none is in another, and none is an animation's. So what is here is the tree, the timing that a group was
//! made with, and for the children of a sequence when each of them begins. Of the "inclusive ancestors" of an effect, itself and its group, a method that
//! takes effects can be given the first alone.
//!
//! An effect and its group keep one another alive, as two nodes of a tree do: by edges that the collector follows, so that a tree nobody reaches goes whole.

const std = @import("std");
const engine = @import("engine");
const hooks = @import("hooks.zig");
const interfaces = @import("interfaces");
const model = @import("model.zig");
const options = @import("options.zig");
const runtime = @import("runtime");
const timing_mod = @import("timing.zig");
const typedefs = @import("typedefs");
const webidl = @import("webidl");

const Allocator = std.mem.Allocator;
const Instance = runtime.Instance;
const Link = model.Link;
const exception_text = runtime.exception_text;

/// What a GroupEffect holds.
pub const Group = struct {
    pub const embedded_in_state = true;

    timing: timing_mod.Timing = .{},
    children: std.ArrayList(Link) = .empty,
    /// The object of its `children`, from when it is first asked for.
    list: ?Link = null,

    pub const initOwn = groupInit;
    pub const deinitOwn = groupDeinit;

    fn indexOf(self: *const Group, effect: *const Instance) ?usize {
        for (self.children.items, 0..) |child, i| if (child.instance == effect) return i;
        return null;
    }
};
const Own = runtime.OwnState(interfaces.GroupEffect.State, Group);

/// What an AnimationNodeList holds: the group whose children it is.
pub const List = struct {
    pub const embedded_in_state = true;

    group: ?Link = null,

    pub const initOwn = listInit;
    pub const deinitOwn = listDeinit;
};
const ListOwn = runtime.OwnState(interfaces.AnimationNodeList.State, List);

const parent_slot: engine.TracedSlot = .{ .name = "AnimationEffect:parent" };
const list_slot: engine.TracedSlot = .{ .name = "GroupEffect:children" };
const group_slot: engine.TracedSlot = .{ .name = "AnimationNodeList:group" };

fn childSlot(buffer: *[48]u8, child: *const Instance) engine.TracedSlot {
    return .{ .name = std.fmt.bufPrint(buffer, "GroupEffect:child:{x}", .{@intFromPtr(child)}) catch |err| @import("invariant").unexpected(err, @src()) };
}

fn groupInit(group: *Instance, _: Allocator, comptime Made: type, _: anytype) !void {
    Own.createFor(Made, group).* = .{};
}

fn groupDeinit(group: *Instance) void {
    const own = Own.get(group) orelse return;
    // (By their names: the collector may have taken a child first.)
    for (own.children.items) |child| {
        var buffer: [48]u8 = undefined;
        engine.forgetTracedChild(group, childSlot(&buffer, child.instance));
        if (child.get()) |effect| if (hooks.effectOf(effect)) |its| {
            its.parent = null;
        };
    }
    if (own.list != null) engine.forgetTracedChild(group, list_slot);
    own.children.deinit(group.ctx.allocator);
    own.timing.deinit(group.ctx.allocator);
    Own.remove(group);
}

fn listInit(list: *Instance, _: Allocator, comptime Made: type, _: anytype) !void {
    ListOwn.createFor(Made, list).* = .{};
}

fn listDeinit(list: *Instance) void {
    engine.forgetTracedChild(list, group_slot);
    ListOwn.remove(list);
}

fn groupOf(group: *Instance) !*Group {
    return Own.get(group) orelse error.InvalidStateError;
}

/// The GroupEffect constructor's steps (4.7), and SequenceEffect's, whose "meaning and handling of each of the parameters" is the same (4.9).
pub fn construct(group: *Instance, children: ?[]const *Instance, timing: webidl.Opt(typedefs.UnrestrictedDoubleOrEffectTiming)) !void {
    const allocator = group.ctx.allocator;
    // 2-3. "Process a timing argument".
    var converted = try options.effectOptions(@as(?typedefs.UnrestrictedDoubleOrEffectTiming, if (timing.was_passed) timing.value else null), allocator);
    defer converted.deinit(allocator);
    // 4.
    try options.setTiming(&(try groupOf(group)).timing, allocator, converted.timing);
    // 5.
    try insert(group, children orelse &.{}, null);
}

/// The group that `effect` is in.
pub fn parentOf(effect: *Instance) ?*Instance {
    const parent = (hooks.effectOf(effect) orelse return null).parent orelse return null;
    return parent.get();
}

pub fn siblingOf(effect: *Instance, comptime which: enum { previous, next }) ?*Instance {
    const own = Own.get(parentOf(effect) orelse return null) orelse return null;
    const at = own.indexOf(effect) orelse return null;
    return childAt(own, switch (which) {
        .previous => if (at == 0) return null else at - 1,
        .next => at + 1,
    });
}

fn childAt(own: *const Group, index: usize) ?*Instance {
    return if (index < own.children.items.len) own.children.items[index].get() else null;
}

pub fn firstChildOf(group: *Instance) !?*Instance {
    return childAt(try groupOf(group), 0);
}

pub fn lastChildOf(group: *Instance) !?*Instance {
    const own = try groupOf(group);
    return childAt(own, own.children.items.len -% 1);
}

/// append(): "Insert effects before null."
pub fn append(group: *Instance, effects: []const *Instance) !void {
    try insert(group, effects, null);
}

/// prepend(): "Insert effects before the first child" - the first that is none of them, where the draft has a child inserted before itself.
pub fn prepend(group: *Instance, effects: []const *Instance) !void {
    const first = (try firstChildOf(group)) orelse return insert(group, effects, null);
    try insert(group, effects, if (contains(effects, first)) nextNotIn(first, effects) else first);
}

/// before() (4.3).
pub fn before(effect: *Instance, effects: []const *Instance) !void {
    // 1.
    const group = parentOf(effect) orelse return;
    // 2.
    if (contains(effects, effect)) return itself();
    // 3.
    try insert(group, effects, effect);
}

/// after() (4.3).
pub fn after(effect: *Instance, effects: []const *Instance) !void {
    // 1.
    const group = parentOf(effect) orelse return;
    // 2.
    if (contains(effects, effect)) return itself();
    // 3-4.
    try insert(group, effects, nextNotIn(effect, effects));
}

/// replace() (4.3).
pub fn replace(effect: *Instance, effects: []const *Instance) !void {
    // 1-2.
    const group = parentOf(effect) orelse return;
    // 3.
    const reference = nextNotIn(effect, effects);
    // 4-5.
    remove(effect);
    try insert(group, effects, reference);
}

fn itself() error{HierarchyRequestError} {
    return exception_text.fail(error.HierarchyRequestError, "An effect cannot be put beside itself.");
}

fn contains(effects: []const *Instance, effect: *Instance) bool {
    return std.mem.indexOfScalar(*Instance, effects, effect) != null;
}

/// 4.7.2, "the next sibling of `effect` not included" in `effects`.
fn nextNotIn(effect: *Instance, effects: []const *Instance) ?*Instance {
    var next = siblingOf(effect, .next);
    while (next) |sibling| : (next = siblingOf(sibling, .next)) if (!contains(effects, sibling)) return sibling;
    return null;
}

/// 4.7.2, "remove": out of its group, or else from its animation.
pub fn remove(effect: *Instance) void {
    const its = hooks.effectOf(effect) orelse return;
    const group = parentOf(effect) orelse {
        if (its.animationModel()) |animation| animation.setEffect(null);
        return;
    };
    its.parent = null;
    engine.forgetTracedChild(effect, parent_slot);
    const own = Own.get(group) orelse return;
    _ = own.children.orderedRemove(own.indexOf(effect) orelse return);
    var buffer: [48]u8 = undefined;
    engine.forgetTracedChild(group, childSlot(&buffer, effect));
}

/// 4.7.2, "insert": `effects` into the children of `group`, in front of `reference`, or behind the last one.
fn insert(group: *Instance, effects: []const *Instance, reference: ?*Instance) !void {
    const own = try groupOf(group);
    for (effects) |effect| {
        const its = hooks.effectOf(effect) orelse return error.InvalidStateError;
        // 1.
        remove(effect);
        // 2. (Kept, then listed: lane traceerr1.)
        try own.children.ensureUnusedCapacity(group.ctx.allocator, 1);
        var buffer: [48]u8 = undefined;
        try engine.traceChildChecked(group, effect, childSlot(&buffer, effect));
        engine.traceChildChecked(effect, group, parent_slot) catch |err| {
            engine.forgetTracedChild(group, childSlot(&buffer, effect));
            return err;
        };
        const end = own.children.items.len;
        own.children.insertAssumeCapacity(if (reference) |child| own.indexOf(child) orelse end else end, .to(effect));
        its.parent = .to(group);
    }
}

/// clone() (4.7, 4.9): a deep copy, of the interface whose method it is.
pub fn clone(source: *Instance, comptime Interface: type) !*Instance {
    const realm = source.ctx;
    const own = try groupOf(source);
    const copy = try Interface.init(realm.allocator, realm);
    errdefer copy.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(copy));
    // 2.
    (try groupOf(copy)).timing = try own.timing.clone(realm.allocator);
    // 3-5. (Each of them is a KeyframeEffect: an AnimationEffect has no constructor.)
    for (own.children.items) |child| {
        const effect = child.get() orelse continue;
        const made = try interfaces.KeyframeEffect.init(realm.allocator, realm);
        const generation = runtime.SlabAllocator.generationOf(made);
        errdefer made.releaseIfUnwrapped(generation);
        try @import("root.zig").copyKeyframeEffect(made, effect);
        try insert(copy, &.{made}, null);
    }
    return copy;
}

/// 2.9.4.1: when `effect` begins in its group. A sequence has each of its children begin where the one before it ends; any other group, and none, at 0.
pub fn startTimeOf(effect: *Instance) f64 {
    const group = parentOf(effect) orelse return 0;
    if (group.stateAs(interfaces.SequenceEffect.State) == null) return 0;
    const own = Own.get(group) orelse return 0;
    var time: f64 = 0;
    for (own.children.items) |child| {
        if (child.instance == effect) break;
        time = endTimeFrom(time, hooks.effectOf(child.get() orelse continue) orelse continue);
    }
    return time;
}

/// 2.4.2 as Web Animations 2 has it: "max(start time + start delay + active duration + end delay, 0)".
pub fn endTimeOf(effect: *Instance, its: *const model.Effect) f64 {
    return endTimeFrom(startTimeOf(effect), its);
}

fn endTimeFrom(start: f64, its: *const model.Effect) f64 {
    var room: timing_mod.Timing = undefined;
    const timing = its.usedTiming(&room);
    return @max(start + timing.delay + timing.activeDuration() + timing.end_delay, 0);
}

/// `children`: one object, which shows what the group has when it is asked.
pub fn listOf(group: *Instance) !*Instance {
    const own = try groupOf(group);
    if (own.list) |link| if (link.get()) |list| return list;
    const list = try interfaces.AnimationNodeList.init(group.ctx.allocator, group.ctx);
    errdefer list.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(list));
    try engine.traceChildChecked(group, list, list_slot);
    errdefer engine.forgetTracedChild(group, list_slot);
    try engine.traceChildChecked(list, group, group_slot);
    (ListOwn.get(list) orelse return error.InvalidStateError).group = .to(group);
    own.list = .to(list);
    return list;
}

fn ofList(list: *Instance) ?*const Group {
    const group = (ListOwn.get(list) orelse return null).group orelse return null;
    return Own.get(group.get() orelse return null);
}

pub fn lengthOf(list: *Instance) u32 {
    return @intCast((ofList(list) orelse return 0).children.items.len);
}

pub fn itemOf(list: *Instance, index: u32) ?*Instance {
    return childAt(ofList(list) orelse return null, index);
}
