//! The name of the processor that a part is compiled for, in the arguments that an object is kept under.
//!
//! A processor can be asked for in several ways: on an arm64 Mac the oldest one is `-Dcpu=apple_m1`, and it is what
//! `baseline` means there. An object was kept under the words, so a build with the one took nothing of what a
//! build with the other had made (January 1, 2027: 256 parts of the same bytes, and none of their objects).

const std = @import("std");

/// As `-mcpu` takes it: the model, and the features that it has beside the model's own or lacks.
pub fn nameOf(gpa: std.mem.Allocator, target: *const std.Target) error{OutOfMemory}![]const u8 {
    return std.Target.Query.fromTarget(target).serializeCpuAlloc(gpa);
}

const testing = std.testing;

fn resolved(triple: []const u8, cpu: ?[]const u8) !std.Target {
    return std.zig.system.resolveTargetQuery(testing.io, try std.Target.Query.parse(.{ .arch_os_abi = triple, .cpu_features = cpu }));
}

test "a processor has one name, whichever way it was asked for" {
    for ([_][3]?[]const u8{ .{ "aarch64-macos", "apple_m1", "baseline" }, .{ "x86_64-linux", "x86_64", "baseline" }, .{ "aarch64-linux", "baseline", null } }) |ways| {
        const one = try nameOf(testing.allocator, &try resolved(ways[0].?, ways[1]));
        defer testing.allocator.free(one);
        const other = try nameOf(testing.allocator, &try resolved(ways[0].?, ways[2]));
        defer testing.allocator.free(other);
        try testing.expectEqualStrings(one, other);
        // And who asks with that name gets that processor.
        const again = try resolved(ways[0].?, one);
        const is = try resolved(ways[0].?, ways[1]);
        try testing.expect(again.cpu.model == is.cpu.model and again.cpu.features.eql(is.cpu.features));
    }
    const m1 = try nameOf(testing.allocator, &try resolved("aarch64-macos", "apple_m1"));
    defer testing.allocator.free(m1);
    const m2 = try nameOf(testing.allocator, &try resolved("aarch64-macos", "apple_m2"));
    defer testing.allocator.free(m2);
    try testing.expect(!std.mem.eql(u8, m1, m2));
}
