//! A list lets go of items and keeps its room (GitHub #1124).
//!
//! `clearRetainingCapacity` and `shrinkRetainingCapacity` of std write 0xAA over
//! what they drop, in every safe build, the release crane among them. Where the
//! list lives on, that is the one thing which says so to somebody who still walks
//! over the old items: the block is in use, and the engine's heap sees nothing.
//! So it stays. But they write over nothing at all just the same: a list that is
//! empty already costs a call of `memset` for 0 bytes, and a list that is emptied
//! before each use, for each element, box or line, is nearly always empty. That
//! was 45 percent of all that the fill cost in Speedometer 3.1.
//!
//! These look first, and do what std does where there is something to drop.
//! Every module of src/ imports this one (build.zig, where it imports
//! `invariant`), and `zig build lint-dropping` counts the calls of std's two.

const std = @import("std");
const hot = @import("invariant").hot;

/// The items of `list`, a pointer to it, are dropped, and its room is kept:
/// `clearRetainingCapacity`. Of anything but std's list, a map say, it is that
/// very call: a map with nothing in it may have marks of what was there.
pub fn all(list: anytype) callconv(hot) void {
    const it = pointerOf(list);
    if (comptime isList(@TypeOf(it.*))) {
        it.pointer_stability.assertUnlocked();
        if (it.items.len == 0) return;
    }
    it.clearRetainingCapacity();
}

/// The items of `list`, a pointer to it, from the one at `index` on:
/// `shrinkRetainingCapacity`. `index` is no larger than the list is long.
pub fn from(list: anytype, index: usize) callconv(hot) void {
    const it = pointerOf(list);
    if (comptime isList(@TypeOf(it.*))) {
        it.pointer_stability.assertUnlocked();
        if (it.items.len == index) return;
    }
    it.shrinkRetainingCapacity(index);
}

/// `list` itself: the caller may hold it by a pointer that is a variable of its own.
fn pointerOf(list: anytype) callconv(hot) Pointer(@TypeOf(list)) {
    return if (comptime isPointer(@typeInfo(@TypeOf(list)).pointer.child)) list.* else list;
}

fn Pointer(comptime Given: type) type {
    const child = @typeInfo(Given).pointer.child;
    return if (isPointer(child)) child else Given;
}

fn isPointer(comptime T: type) bool {
    return @typeInfo(T) == .pointer;
}

/// Whether `T` is std's list of something.
fn isList(comptime T: type) bool {
    if (@typeInfo(T) != .@"struct" or !@hasField(T, "items")) return false;
    const items = @typeInfo(@FieldType(T, "items"));
    return items == .pointer and items.pointer.size == .slice and T == std.ArrayList(items.pointer.child);
}
