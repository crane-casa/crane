//! Which interface objects codegen leaves off which globals.
//!
//! An entry is added ONLY with the user's explicit approval for that
//! interface, and what does its work stays: an interface object goes when it
//! promises a feature that Crane has not (2026-12-26), so that a page that
//! asks takes its other way. That no browser has it is no reason: the 150
//! interfaces that lane exposure1 listed here for that on 2026-12-03
//! (285fdd40f, #30) came back on 2026-12-09 ("restore"). The entry names the
//! issue that brings the feature; the entry goes with it, not before.
//!
//! An entry leaves the interface exposed in WebIDL's
//! sense - its members work on any instance another member hands out - but
//! the global has no property for its interface object, which is the shape
//! of [LegacyNoInterfaceObject] (WebIDL 3.4.5), given per global. Codegen
//! writes `Meta.no_interface_object_in` for each listed interface
//! (writer.zig), the bindings subtract those globals from the globals its
//! interface object goes on (src/runtime/engines/v8/interface_bindings.zig
//! `interfaceObjectExposure`), and codegen stops on a stale entry: one that
//! names a global the interface's [Exposed] does not cover, or an interface
//! that is [LegacyNoInterfaceObject] already (ir.zig
//! `checkInterfaceObjectRemovals`). [LegacyNoInterfaceObject] itself is the
//! WebIDL spec, honoured without an entry here.
//!
//! specs/idl is a pinned webref snapshot, never edited (specs/idl/WEBREF.md);
//! this table is the codegen means to change an interface's exposure, the
//! way include_removals.zig is for an `includes` line and alias_removals.zig
//! for a [LegacyWindowAlias] name. An entry names the user's approval (its
//! date) and what the three browsers have in `reason`. The source of the
//! interface stays, and so do its tests (tests/html/hidden_interface_objects.zig).

const std = @import("std");

pub const Removal = struct {
    /// The interface whose interface object is left off.
    interface: []const u8,
    /// The globals it is left off, by their [Exposed] names (Window,
    /// DedicatedWorker, SharedWorker, ServiceWorker ...); null for every
    /// global the interface is exposed in, worklets included.
    globals: ?[]const []const u8,
    /// The user's approval (its date), what Crane has not, and what the browsers have.
    reason: []const u8,
    /// The issue that brings the interface object back. It is closed when the feature is implemented in full and the entry is gone, not before.
    issue: u32,
};

pub const table = [_]Removal{
    .{
        .interface = "GroupEffect",
        .globals = null,
        .reason = "The user, 2026-12-26. An animation of a group is refused, and youtube.com asks by the name before it makes one: each press of a button there ended in an exception (GitHub #1605). None of Chrome 160, Firefox 162 and Safari 27.3 has it",
        .issue = 1637,
    },
    .{
        .interface = "SequenceEffect",
        .globals = null,
        .reason = "The user, 2026-12-26. It is a GroupEffect, and an animation of it is refused as well (GitHub #1605). None of Chrome 160, Firefox 162 and Safari 27.3 has it",
        .issue = 1638,
    },
    .{
        .interface = "XSLTProcessor",
        .globals = null,
        .reason = "The user, 2026-12-26. Every transformation throws. Chrome 160 has it no more, Firefox 162 and Safari 27.3 have it and transform",
        .issue = 1617,
    },
};

/// The entry for `interface` in `entries`, if any.
pub fn find(entries: []const Removal, interface: []const u8) ?Removal {
    for (entries) |entry| {
        if (std.mem.eql(u8, entry.interface, interface)) return entry;
    }
    return null;
}

/// Whether [Exposed] identifier `exposed` covers global `global`: the same
/// name, `*` (every global), or Worker / Worklet for each of their kinds.
fn covers(exposed: []const u8, global: []const u8) bool {
    if (std.mem.eql(u8, exposed, "*") or std.mem.eql(u8, exposed, global)) return true;
    const workers = [_][]const u8{ "DedicatedWorker", "SharedWorker", "ServiceWorker" };
    const worklets = [_][]const u8{ "PaintWorklet", "LayoutWorklet", "AnimationWorklet", "AudioWorklet" };
    const kinds: []const []const u8 = if (std.mem.eql(u8, exposed, "Worker")) &workers else if (std.mem.eql(u8, exposed, "Worklet")) &worklets else return false;
    for (kinds) |kind| if (std.mem.eql(u8, kind, global)) return true;
    return false;
}

/// What makes `entry` stale for an interface whose [Exposed] names
/// `exposed` (and which is [LegacyNoInterfaceObject] when `no_interface_object`),
/// or null when it is not.
pub fn problem(entry: Removal, exposed: []const []const u8, no_interface_object: bool) ?[]const u8 {
    if (no_interface_object) return "the interface is [LegacyNoInterfaceObject] already";
    if (exposed.len == 0) return "the interface has no [Exposed]";
    const globals = entry.globals orelse return null;
    if (globals.len == 0) return "the entry names no global (null means every global)";
    for (globals) |global| {
        var covered = false;
        for (exposed) |name| {
            if (covers(name, global)) covered = true;
        }
        if (!covered) return "the interface is not exposed in a global the entry names";
    }
    return null;
}

test "each entry names its interface once, a reason, and the issue that brings the interface object back" {
    for (&table, 0..) |*entry, i| {
        try std.testing.expect(entry.reason.len > 0);
        try std.testing.expect(entry.issue > 0);
        for (table[i + 1 ..]) |other| try std.testing.expect(!std.mem.eql(u8, entry.interface, other.interface));
    }
    try std.testing.expect(find(&table, "GroupEffect") != null);
    // What does its work, or was never asked about, stays (2026-12-09).
    for ([_][]const u8{ "AnimationNodeList", "CSSRGB", "MathMLAnchorElement" }) |kept| try std.testing.expect(find(&table, kept) == null);
}

test "Worker covers each worker kind, Worklet each worklet, * every global" {
    try std.testing.expect(covers("Worker", "SharedWorker"));
    try std.testing.expect(!covers("Worker", "Window"));
    try std.testing.expect(covers("Worklet", "PaintWorklet"));
    try std.testing.expect(covers("*", "ServiceWorker"));
    try std.testing.expect(!covers("DedicatedWorker", "SharedWorker"));
}
