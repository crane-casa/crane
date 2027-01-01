//! Paint Timing: when a page first showed something, and when it first showed something of its content (GitHub #2460). Nothing of it is there yet.

const std = @import("std");
const runtime = @import("runtime");
const element_data = @import("element_data.zig");
const NodeBase = @import("node_base.zig").NodeBase;

/// Whether `document` waits for its first content.
pub fn waits(_: *runtime.Instance) bool {
    return false;
}

/// Whether there is something to look at in `document`.
pub fn isDue(_: *runtime.Instance, _: u41) bool {
    return false;
}

const Markup = enum { shown, replaced, hidden, asks };

pub fn markupOf(_: *const NodeBase, _: element_data.View) Markup {
    return .asks;
}

pub const markup_names: std.StaticStringMap(Markup) = .initComptime(.{.{ "p", .shown }});
