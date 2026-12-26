//! What the browser itself has answered a page that asked for a permission
//! (BrowserStore.answer; GitHub #1464) is the origin's own entry, and stands beneath
//! what a client that drives the browser sets.

const std = @import("std");
const testing = std.testing;
const permissions = @import("permissions");
const State = permissions.PermissionState;

const here = "https://a.test";

test "an answer of the browser's own gives way to a client's word, and is there again when that goes" {
    var store: permissions.BrowserStore = .init(testing.allocator);
    defer store.deinit();
    const asked: permissions.PermissionDescriptor = .simple(.notifications);
    try testing.expectEqual(@as(?State, null), store.get(here, asked));
    (try store.answer(here, asked, .denied)).release();
    try testing.expectEqual(@as(?State, .denied), store.get(here, asked));
    try testing.expectEqual(@as(?State, null), store.get("https://b.test", asked));
    // A client's, of the origin and of every one, "prompt" said outright among them.
    for ([_][]const u8{ here, permissions.OverrideStore.everywhere }) |key| for ([_]State{ .granted, .prompt }) |state| {
        (try store.set(key, asked, state)).release();
        try testing.expectEqual(@as(?State, state), store.get(here, asked));
        (try store.resetOverrides()).release();
        try testing.expectEqual(@as(?State, .denied), store.get(here, asked));
    };
}
