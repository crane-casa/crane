const std = @import("std");
const permissions = @import("permissions");

test "permission query support is an allowlist with unsupported default" {
    const names = [_][]const u8{ "geolocation", "notifications", "push", "persistent-storage", "midi", "storage-access", "screen-wake-lock", "camera", "microphone", "local-network", "loopback-network" };
    for (names) |name| {
        const supported = permissions.query.supportedName(name) orelse return error.TestExpectedSupportedName;
        try std.testing.expectEqualStrings(name, supported.toString());
    }
    for ([_][]const u8{ "", "not-a-permission", "accelerometer", "clipboard-read", "clipboard-write", "device-info", "bluetooth", "xr-spatial-tracking", "local-network-access", "Geolocation", "geolocation\x00" }) |name| {
        try std.testing.expectEqual(null, permissions.query.supportedName(name));
    }
}

test "permission default denies insecure contexts and prompts secure contexts" {
    try std.testing.expectEqual(permissions.PermissionState.denied, permissions.query.defaultState(false));
    try std.testing.expectEqual(permissions.PermissionState.prompt, permissions.query.defaultState(true));
}

test "a frame of another origin is denied notifications, and push with them, before anybody has said anything" {
    const own = permissions.query.defaultStateOf;
    for ([_]permissions.PermissionName{ .notifications, .push }) |name| {
        try std.testing.expectEqual(permissions.PermissionState.prompt, own(name, true, true));
        try std.testing.expectEqual(permissions.PermissionState.denied, own(name, true, false));
        try std.testing.expectEqual(permissions.PermissionState.denied, own(name, false, true));
    }
    try std.testing.expectEqual(permissions.PermissionState.prompt, own(.geolocation, true, false));
    try std.testing.expectEqual(permissions.PermissionState.denied, own(.geolocation, false, false));
}

test "storage access query hides a denied permission state" {
    try std.testing.expectEqual(permissions.PermissionState.prompt, permissions.query.resultState(.storage_access, .denied));
    try std.testing.expectEqual(permissions.PermissionState.granted, permissions.query.resultState(.storage_access, .granted));
    try std.testing.expectEqual(permissions.PermissionState.denied, permissions.query.resultState(.geolocation, .denied));
}
