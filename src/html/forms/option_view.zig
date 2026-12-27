//! What a list box shows of its options: how many of them, and that the one that a key has come to is among them (HTML 15.5.17; GitHub #1692, #1403).

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const scrolling = @import("../scrolling.zig");

const Instance = runtime.Instance;

/// Bring `option` into what `select`, a list box, shows of its rows: to the nearest edge, and nothing around the box moves, as in Chrome, Firefox and
/// Safari. An option without a box is nowhere to bring it from.
pub fn show(select: *Instance, option: *Instance) void {
    _ = select;
    _ = scrolling.reveal(option, .{ .x = .nearest, .y = .nearest, .nearest_only = true });
}

/// How many rows `select`, a list box, shows: its display size (HTML 4.10.7), and 4 where the element does not say it and has many choices.
/// TODO(#1403): the whole rows in its box, once they have places.
pub fn rowsShown(select: *Instance) u32 {
    const size = interfaces.HTMLSelectElement.get_size(select) catch 0;
    return if (size > 0) size else 4;
}
