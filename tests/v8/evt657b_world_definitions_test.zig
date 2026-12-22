//! An agent keeps an isolated world's definition - its name and policy -
//! while a realm of the world lives, and no longer (GitHub #700). World ids
//! are per frame and never given out again, so a session that makes and
//! removes frames, each with a utility world, left one definition a frame
//! until its tab's agent ended.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");

fn definitions(page: *fixture.Page) !usize {
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    const worlds = v8.protocol_agents.worldsOf(isolate) orelse return error.NoWorlds;
    return worlds.definitions.count();
}

test "evt657b: an ended frame's world leaves no definition behind" {
    var page = try fixture.Page.make();
    defer page.end();
    // The page's own world lives through it all.
    const own = try page.world(1);
    for (0..40) |i| {
        const frame = try page.childRealm();
        _ = try engine.createWorldRealm(frame, &.{ .world = @intCast(2 + i), .name = "__utility__", .content_security_policy = "script-src 'none'" });
        try testing.expectEqual(@as(usize, 2), try definitions(&page));
        engine.destroyWindowRealm(frame, .global_detached);
        try testing.expectEqual(@as(usize, 1), try definitions(&page));
    }
    try testing.expectEqualStrings("__evt657_world__", engine.worldInfoOf(own).?.name);
}

test "evt657b: a world's definition stays until its last realm ends, and a later realm of it has the options it is made with" {
    var page = try fixture.Page.make();
    defer page.end();
    _ = try page.world(1);
    const first = try page.childRealm();
    _ = try engine.createWorldRealm(first, &.{ .world = 7, .name = "seven", .content_security_policy = "script-src 'none'" });
    // The world has a realm in a second frame too, made with what the first
    // recorded, whatever it is asked with.
    const second = try page.childRealm();
    const in_second = try engine.createWorldRealm(second, &.{ .world = 7, .name = "other" });
    try testing.expectEqual(@as(usize, 2), try definitions(&page));
    engine.destroyWindowRealm(first, .global_detached);
    try testing.expectEqual(@as(usize, 2), try definitions(&page));
    const info = engine.worldInfoOf(in_second).?;
    try testing.expectEqualStrings("seven", info.name);
    try testing.expectEqualStrings("script-src 'none'", info.content_security_policy.?);
    engine.destroyWindowRealm(second, .global_detached);
    try testing.expectEqual(@as(usize, 1), try definitions(&page));

    // As the host does at a navigation: the same id, all its options again.
    const third = try page.childRealm();
    const again = try engine.createWorldRealm(third, &.{ .world = 7, .name = "seven again" });
    try testing.expectEqualStrings("seven again", engine.worldInfoOf(again).?.name);
    try testing.expectEqual(@as(?[]const u8, null), engine.worldInfoOf(again).?.content_security_policy);
    engine.destroyWindowRealm(third, .global_detached);
    try testing.expectEqual(@as(usize, 1), try definitions(&page));
}
