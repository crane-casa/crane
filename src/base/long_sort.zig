//! One stable sort for the items of any list, in place: it is told how many bytes an item has and how two of them compare, and is in the program once, and once more for each of a few sizes, in place of
//! once for each list (GitHub #2005). Who sorts calls `sorting.stable`, which comes here with a list that is longer than `sorting.stable_short`.
//!
//! Runs of `run` items are sorted by insertion, and then merged two by two, each pass twice as long ones. The shorter of two runs goes to a buffer while they are merged. Where it has no room there the two
//! are parted at one item of their order, what is between is turned around, and the halves are merged by themselves (Dudzinski and Dydek, "On a stable minimum storage merging algorithm", 1981): n log n
//! comparisons for every list, and as many moves for one of up to twice the buffer.
//!
//! Beside a sort that is made for its list each comparison is a call. In instructions, on x86-64 Linux, a list in random order takes as many as with the standard library's block sort where an item has 16
//! bytes, 1.4 times as many with 24 and 40, 1.8 times with 8, 2.2 times with a size that has no copy of its own, and half as many with 200; of a list that is nearly in order each of these is lower.

const std = @import("std");
const hot = @import("invariant").hot;

/// So many bytes of items are beside the list while two runs of it are merged. The standard library's block sort has room for 512 items: as many as these are of 16 bytes.
const room = 8192;

/// The largest item there may be: a sort needs room for some.
pub const largest = room / 4;

/// As far as an item's place may have to be a multiple of something.
pub const alignment = 16;

/// So many are sorted by insertion.
const run = 8;

/// A list: where its items begin, how many bytes each has, and whether one of them stands before another.
pub const List = struct {
    items: [*]u8,
    size: usize,
    context: *const anyopaque,
    isLess: *const fn (context: *const anyopaque, lhs: *const anyopaque, rhs: *const anyopaque) bool,
};

/// And so many are enough for a list of twice as much. (A safe build writes all of a buffer before it is used.)
const small_room = 1024;

const Buffer = []align(alignment) u8;

/// Sorts the first `count` items of `list`, those that are equal in the order that they were in.
pub fn sort(list: List, count: usize) void {
    if (@max(2, count) * list.size <= 2 * small_room) sortWith(small_room, &list, count) else sortWith(room, &list, count);
}

/// (Not inline: each has its buffer on the stack.)
noinline fn sortWith(comptime bytes: usize, list: *const List, count: usize) void {
    var buffer: [bytes]u8 align(alignment) = undefined;
    switch (list.size) {
        inline 4, 8, 16, 24, 32, 40, 48 => |size| Of(size).sortBeside(list, &buffer, count),
        else => Of(null).sortBeside(list, &buffer, count),
    }
}

/// The sort for items of `known` bytes, or of as many as the list says: most long lists are of pointers, slices and such with a number beside them, and a move of one costs a fifth where its size is known.
fn Of(comptime known: ?usize) type {
    return struct {
        // inline: its caller knows the result where the size is known.
        inline fn sizeOf(list: *const List) usize {
            return known orelse list.size;
        }

        fn at(list: *const List, i: usize) callconv(hot) [*]u8 {
            return list.items + i * sizeOf(list);
        }

        fn less(list: *const List, a: [*]const u8, b: [*]const u8) callconv(hot) bool {
            return list.isLess(list.context, a, b);
        }

        /// One item goes from `from` to `to`, another place.
        fn move(list: *const List, to: [*]u8, from: [*]const u8) callconv(hot) void {
            if (known) |size| {
                to[0..size].* = from[0..size].*;
            } else @memcpy(to[0..list.size], from[0..list.size]);
        }

        fn moveMany(list: *const List, to: [*]u8, from: [*]const u8, count: usize) callconv(hot) void {
            const size = count * sizeOf(list);
            @memmove(to[0..size], from[0..size]);
        }

        noinline fn sortBeside(list: *const List, buffer: Buffer, count: usize) void {
            var from: usize = 0;
            while (from < count) : (from += run) insert(list, buffer, from, @min(count, from + run));
            var length: usize = run;
            while (length < count) : (length *= 2) {
                from = 0;
                while (from + length < count) : (from += 2 * length) merge(list, buffer, from, from + length, @min(count, from + 2 * length));
            }
        }

        /// The items `from` to `to`, a few, are in order.
        fn insert(list: *const List, buffer: Buffer, from: usize, to: usize) void {
            const size = sizeOf(list);
            const first = at(list, from);
            var item = first + size;
            for (from + 1..to) |_| {
                defer item += size;
                if (!less(list, item, item - size)) continue;
                move(list, buffer.ptr, item);
                var place = item;
                while (true) {
                    move(list, place, place - size);
                    place -= size;
                    if (place == first or !less(list, buffer.ptr, place - size)) break;
                }
                move(list, place, buffer.ptr);
            }
        }

        /// The first of the items `from` to `to`, which are in order, that `item` stands before; `to` for none.
        fn firstBehind(list: *const List, from: usize, to: usize, item: [*]const u8) usize {
            var least, var most = .{ from, to };
            while (least < most) {
                const middle = least + (most - least) / 2;
                if (less(list, item, at(list, middle))) most = middle else least = middle + 1;
            }
            return least;
        }

        /// The first of them that does not stand before `item`; `to` for none.
        fn firstNotBefore(list: *const List, from: usize, to: usize, item: [*]const u8) usize {
            var least, var most = .{ from, to };
            while (least < most) {
                const middle = least + (most - least) / 2;
                if (less(list, at(list, middle), item)) least = middle + 1 else most = middle;
            }
            return least;
        }

        /// The items `first` to `second` are in order, and so are those from there to `end`: now all of them are.
        fn merge(list: *const List, buffer: Buffer, first: usize, second: usize, end: usize) void {
            var from, var middle = .{ first, second };
            while (from < middle and middle < end) {
                if (!less(list, at(list, middle), at(list, middle - 1))) return;
                // (A list that is the other way around.)
                if (less(list, at(list, end - 1), at(list, from))) return turn(list, buffer, from, middle, end);
                if (@min(middle - from, end - middle) * sizeOf(list) <= buffer.len) return mergeBeside(list, buffer, from, middle, end);
                // The half of the longer one, and as much of the other as belongs before it.
                const is_first_longer = middle - from > end - middle;
                const one = if (is_first_longer) from + (middle - from) / 2 else firstBehind(list, from, middle, at(list, middle + (end - middle) / 2));
                const other = if (is_first_longer) firstNotBefore(list, middle, end, at(list, one)) else middle + (end - middle) / 2;
                turn(list, buffer, one, middle, other);
                const parted = one + (other - middle);
                // (Each has half of the longer one at the most, and the first is no deeper than that many halves.)
                merge(list, buffer, from, one, parted);
                from, middle = .{ parted, other };
            }
        }

        /// `merge`, with the shorter of the two in the buffer.
        fn mergeBeside(list: *const List, buffer: Buffer, from: usize, middle: usize, end: usize) void {
            const size = sizeOf(list);
            if (middle - from <= end - middle) {
                moveMany(list, buffer.ptr, at(list, from), middle - from);
                var beside: [*]u8 = buffer.ptr;
                const beside_end = beside + (middle - from) * size;
                var to, var other = .{ at(list, from), at(list, middle) };
                const other_end = at(list, end);
                while (beside != beside_end) : (to += size) {
                    if (other != other_end and less(list, other, beside)) {
                        move(list, to, other);
                        other += size;
                    } else {
                        move(list, to, beside);
                        beside += size;
                    }
                }
                return;
            }
            moveMany(list, buffer.ptr, at(list, middle), end - middle);
            const beside: [*]u8 = buffer.ptr;
            var beside_end = beside + (end - middle) * size;
            var to, var other_end = .{ at(list, end), at(list, middle) };
            const other = at(list, from);
            while (beside != beside_end) {
                to -= size;
                if (other_end != other and less(list, beside_end - size, other_end - size)) {
                    other_end -= size;
                    move(list, to, other_end);
                } else {
                    beside_end -= size;
                    move(list, to, beside_end);
                }
            }
        }

        /// What is at `from` to `middle` stands behind what is there to `end`, each in its own order.
        fn turn(list: *const List, buffer: Buffer, first: usize, middle: usize, last: usize) void {
            var from, var end = .{ first, last };
            while (from < middle and middle < end) {
                const before, const behind = .{ middle - from, end - middle };
                if (before * sizeOf(list) <= buffer.len) {
                    moveMany(list, buffer.ptr, at(list, from), before);
                    moveMany(list, at(list, from), at(list, middle), behind);
                    return moveMany(list, at(list, from + behind), buffer.ptr, before);
                }
                if (behind * sizeOf(list) <= buffer.len) {
                    moveMany(list, buffer.ptr, at(list, middle), behind);
                    moveMany(list, at(list, from + behind), at(list, from), before);
                    return moveMany(list, at(list, from), buffer.ptr, behind);
                }
                // The shorter one changes places with as much of the other, and is where it belongs.
                if (before <= behind) {
                    swap(list, buffer, from, end - before, before);
                    end -= before;
                } else {
                    swap(list, buffer, from, middle, behind);
                    from += behind;
                }
            }
        }

        /// `count` items from `one` on change places with as many from `other` on.
        fn swap(list: *const List, buffer: Buffer, one: usize, other: usize, count: usize) void {
            const at_once = buffer.len / sizeOf(list);
            var i: usize = 0;
            while (i < count) : (i += at_once) {
                const some = @min(at_once, count - i);
                moveMany(list, buffer.ptr, at(list, one + i), some);
                moveMany(list, at(list, one + i), at(list, other + i), some);
                moveMany(list, at(list, other + i), buffer.ptr, some);
            }
        }
    };
}
