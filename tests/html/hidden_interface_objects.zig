//! An interface whose object is off the window until its feature is whole (src/webidl/codegen/interface_object_removals.zig) keeps its source, and its
//! tests. `give` puts the interface object on a test's page, where every page will have it again.

const std = @import("std");
const browser_mod = @import("browser");
const engine = @import("engine");

pub fn give(page: *browser_mod.Context, comptime Interface: type) !void {
    const realm = page.realm orelse return error.NoRealm;
    {
        const global = try page.evaluateScript("globalThis");
        defer global.release();
        try engine.setProperty(realm, global.borrow(), "given", .{ .instance = try Interface.init(realm.allocator, realm) });
    }
    try page.runScript(std.fmt.comptimePrint("globalThis.{s} = Object.getPrototypeOf(given).constructor; delete globalThis.given;", .{Interface.Meta.name}));
}
