//! Permissions B.1.1 "Set Permission" step 4: the names WebDriver's set
//! permission converts to a permission descriptor (GitHub #205). They are the
//! names permissions.query supports, the clipboard's two among them since
//! GitHub #1679.
const std = @import("std");
const permissions = @import("permissions");

const query_names = [_][]const u8{ "geolocation", "notifications", "push", "persistent-storage", "midi", "storage-access", "screen-wake-lock", "camera", "microphone" };

test "set permission accepts every name permissions.query supports" {
    for (query_names) |name| {
        const accepted = permissions.automation.setPermissionName(name) orelse return error.TestExpectedAcceptedName;
        try std.testing.expectEqualStrings(name, accepted.toString());
    }
}

test "set permission accepts clipboard-read, clipboard-write and local-network-access, as permissions.query does" {
    for ([_][]const u8{ "clipboard-read", "clipboard-write", "local-network-access" }) |name| {
        const accepted = permissions.automation.setPermissionName(name) orelse return error.TestExpectedAcceptedName;
        try std.testing.expectEqualStrings(name, accepted.toString());
        try std.testing.expectEqual(accepted, permissions.query.supportedName(name));
    }
}

test "set permission refuses a name no permission of Crane's answers to" {
    for ([_][]const u8{ "", "not-a-permission", "Clipboard-read", "clipboard-read\x00", "clipboard", "device-info", "accelerometer", "idle-detection", "local-fonts", "window-management", "xr-spatial-tracking" }) |name| {
        try std.testing.expectEqual(null, permissions.automation.setPermissionName(name));
    }
}
