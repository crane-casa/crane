//! Crane's sorts: in place, and with no buffer for a short list (GitHub #302).
//!
//! `std.mem.sort` (std.sort.block) declares `var cache: [512]T = undefined`
//! before it looks at the list's length, and a safe build fills every
//! `undefined` with 0xAA (Debug, and ReleaseSafe, which the release crane is):
//! 512 * @sizeOf(T) bytes written on every call, for a list of one item too.
//! Sorting the one cookie of a document.cookie read wrote 100 KB, half of the
//! whole set and read (#301). `std.mem.sortUnstable` (std.sort.pdq) declares its
//! stack of ranges the same way, 2.5 KB a call.
//!
//! A short list, which nearly every list an engine sorts for a page is - a
//! line's boxes, an element's declarations, a request's headers - is sorted here
//! by insertion, which needs room for one item. A longer one whose equal items
//! keep their order goes to `long_sort.zig`, one sort for the items of every list,
//! which is told how large one is and how two of them compare: the standard sort
//! was made anew for each of a hundred lists, and was 2 MB of the program (GitHub
//! #2005). One whose equal items may come in any order goes to the same standard
//! sort as before, in a function of its own, so that its buffer is on the stack
//! only where the sort outweighs the fill.
//!
//! Every module of src/ imports this one (build.zig, where it imports
//! `invariant`), and `zig build lint-sorts` fails on the standard library's
//! buffered sorts anywhere else in src/ (tools/lint_sorts.zig).

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const long_sort = @import("long_sort.zig");

/// The longest list `stable` sorts by insertion. Beyond it the n log n of a merge
/// wins over insertion's n^2 / 4 moves, the fill of its buffer included.
pub const stable_short = 32;

/// The longest list `unstable` sorts by insertion: std.sort.pdq's own bound, so
/// the order of equal items is the one std.mem.sortUnstable gives, at every
/// length.
pub const unstable_short = 24;

/// Sort `items` ascending by `lessThan`, items that are equal by it in the order
/// they were in: std.mem.sort, whose answer this is at every length.
pub inline fn stable(
    comptime T: type,
    items: []T,
    context: anytype,
    comptime lessThan: fn (@TypeOf(context), lhs: T, rhs: T) bool,
) void {
    // No buffer costs anything at compile time, where no function that must not
    // be inlined can be called.
    if (@inComptime()) return std.sort.block(T, items, context, lessThan);
    if (items.len > 1) stableSome(T, items, context, lessThan);
}

/// Sort `items` ascending by `lessThan`, items that are equal by it in any
/// order: std.mem.sortUnstable, whose answer this is at every length.
pub inline fn unstable(
    comptime T: type,
    items: []T,
    context: anytype,
    comptime lessThan: fn (@TypeOf(context), lhs: T, rhs: T) bool,
) void {
    if (@inComptime()) return std.sort.pdq(T, items, context, lessThan);
    if (items.len > 1) unstableSome(T, items, context, lessThan);
}

/// `unstable` of the places `a` to `b` (without `b`) of whatever `context` holds
/// there, by its methods `lessThan(a: usize, b: usize) bool` and `swap(a: usize,
/// b: usize) void`: std.mem.sortUnstableContext.
pub inline fn unstableContext(a: usize, b: usize, context: anytype) void {
    invariant.assert(a <= b, @src());
    if (b - a <= unstable_short) return std.sort.insertionContext(a, b, context);
    unstableContextLong(a, b, context);
}

fn stableSome(comptime T: type, items: []T, context: anytype, comptime lessThan: fn (@TypeOf(context), lhs: T, rhs: T) bool) void {
    if (items.len > stable_short) return stableLong(T, items, context, lessThan);
    insert(T, items, context, lessThan);
}

fn unstableSome(comptime T: type, items: []T, context: anytype, comptime lessThan: fn (@TypeOf(context), lhs: T, rhs: T) bool) void {
    if (items.len > unstable_short) return unstableLong(T, items, context, lessThan);
    insert(T, items, context, lessThan);
}

/// Insertion, with the item on its way held out of the list: one move for each
/// place it passes. A list that is in order costs a comparison an item.
inline fn insert(comptime T: type, items: []T, context: anytype, comptime lessThan: fn (@TypeOf(context), lhs: T, rhs: T) bool) void {
    for (1..items.len) |i| {
        if (!less(T, context, lessThan, items[i], items[i - 1])) continue;
        const item = items[i];
        var at = i;
        while (true) {
            items[at] = items[at - 1];
            at -= 1;
            if (at == 0 or !less(T, context, lessThan, item, items[at - 1])) break;
        }
        items[at] = item;
    }
}

/// `lessThan`, which a Debug build holds to a strict order, as std.sort.block
/// does: an order with "less or equal" in it has no stable answer.
inline fn less(comptime T: type, context: anytype, comptime lessThan: fn (@TypeOf(context), lhs: T, rhs: T) bool, lhs: T, rhs: T) bool {
    const answer = lessThan(context, lhs, rhs);
    if (builtin.mode == .debug) invariant.assert(!(answer and lessThan(context, rhs, lhs)), @src());
    return answer;
}

noinline fn stableLong(comptime T: type, items: []T, context: anytype, comptime lessThan: fn (@TypeOf(context), lhs: T, rhs: T) bool) void {
    if (@sizeOf(T) == 0) return;
    comptime std.debug.assert(@sizeOf(T) <= long_sort.largest and @alignOf(T) <= long_sort.alignment);
    const kept = context;
    const Order = struct {
        fn isLess(of: *const anyopaque, lhs: *const anyopaque, rhs: *const anyopaque) bool {
            const its: *const @TypeOf(context) = @ptrCast(@alignCast(of));
            const one: *const T, const other: *const T = .{ @ptrCast(@alignCast(lhs)), @ptrCast(@alignCast(rhs)) };
            return less(T, its.*, lessThan, one.*, other.*);
        }
    };
    long_sort.sort(.{ .items = @ptrCast(items.ptr), .size = @sizeOf(T), .context = @ptrCast(&kept), .isLess = Order.isLess }, items.len);
}

noinline fn unstableLong(comptime T: type, items: []T, context: anytype, comptime lessThan: fn (@TypeOf(context), lhs: T, rhs: T) bool) void {
    std.sort.pdq(T, items, context, lessThan);
}

noinline fn unstableContextLong(a: usize, b: usize, context: anytype) void {
    std.sort.pdqContext(a, b, context);
}
