//! What a client that drives the browser sets for an origin, or for every one (CDP
//! Browser.grantPermissions and setPermission; GitHub #1001): OverrideStore.everywhere and
//! grantAlone.

const std = @import("std");
const testing = std.testing;
const permissions = @import("permissions");
const OverrideStore = permissions.OverrideStore;
const Descriptor = permissions.PermissionDescriptor;
const State = permissions.PermissionState;

const here = "https://a.test";
const there = "https://b.test";
const keys: OverrideStore.Keys = .{ .origin = here, .sites = "https://a.test\x00https://a.test" };

fn expect(store: *OverrideStore, expected: ?State, key: []const u8, descriptor: Descriptor) !void {
    try testing.expectEqual(expected, store.get(key, descriptor));
}

test "what is set for every origin stands where an origin has nothing of its own" {
    var store = OverrideStore.init(testing.allocator);
    defer store.deinit();
    _ = try store.set(OverrideStore.everywhere, .simple(.geolocation), .granted);
    try expect(&store, .granted, here, .simple(.geolocation));
    try expect(&store, null, here, .simple(.microphone));
    _ = try store.set(here, .simple(.geolocation), .denied);
    try expect(&store, .denied, here, .simple(.geolocation));
    try expect(&store, .granted, there, .simple(.geolocation));
    // Each strength of a permission by itself: the weaker grant says nothing of the
    // stronger one, which is as it is everywhere.
    _ = try store.set(OverrideStore.everywhere, .midi(false), .denied);
    _ = try store.set(here, .midi(false), .granted);
    try expect(&store, .granted, here, .midi(false));
    try expect(&store, .denied, here, .midi(true));
}

test "a grant of some permissions denies the origin every other, whatever was set before" {
    var store = OverrideStore.init(testing.allocator);
    defer store.deinit();
    _ = try store.set(here, .simple(.microphone), .granted);
    _ = try store.set(there, .simple(.microphone), .granted);
    try store.grantAlone(keys, &.{ .simple(.geolocation), .midi(true), .push(true), .simple(.storage_access) });
    try expect(&store, .granted, here, .simple(.geolocation));
    // The stronger grant is the weaker one's too, and not the other way round.
    try expect(&store, .granted, here, .midi(true));
    try expect(&store, .granted, here, .midi(false));
    try expect(&store, .granted, here, .push(true));
    try expect(&store, .denied, here, .push(false));
    try expect(&store, .denied, here, .simple(.microphone));
    try expect(&store, .denied, here, .camera(false));
    try expect(&store, .granted, there, .simple(.microphone));
    // Storage access is by the pair of sites.
    try expect(&store, .granted, keys.sites, .simple(.storage_access));
    try expect(&store, null, here, .simple(.storage_access));
    // The next grant stands for itself.
    try store.grantAlone(keys, &.{});
    for (std.enums.values(permissions.PermissionName)) |name| try expect(&store, .denied, keys.of(name), .simple(name));
    store.clear();
    try expect(&store, null, here, .simple(.geolocation));
}

fn grantWith(allocator: std.mem.Allocator) !void {
    var store = OverrideStore.init(allocator);
    defer store.deinit();
    _ = try store.set(here, .simple(.camera), .granted);
    store.grantAlone(keys, &.{.simple(.geolocation)}) catch |err| {
        // Nothing of it is left behind.
        try expect(&store, .granted, here, .simple(.camera));
        try expect(&store, null, here, .simple(.geolocation));
        return err;
    };
}

test "a grant that runs out of memory changes nothing" {
    try testing.checkAllAllocationFailures(testing.allocator, grantWith, .{});
}
