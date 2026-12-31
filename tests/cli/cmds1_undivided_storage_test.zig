//! crane takes Chrome's `--disable-features=ThirdPartyStoragePartitioning` (GitHub #2373), as Playwright writes it among many others, and gives it to every Browser and to the Profile that they share.
const std = @import("std");
const testing = std.testing;
const crane = @import("crane");

const playwrights = "--disable-features=AvoidUnnecessaryBeforeUnloadCheckSync,PaintHolding,ThirdPartyStoragePartitioning,OptimizationHints";

test "--disable-features=ThirdPartyStoragePartitioning is taken alone and in a list, and beside the other one of crane's" {
    var bad: []const u8 = "";
    for ([_]struct { []const []const u8, bool, bool }{
        .{ &.{}, true, false },
        .{ &.{"--disable-features=ThirdPartyStoragePartitioning"}, false, false },
        .{ &.{ playwrights, "--remote-debugging-pipe" }, false, false },
        .{ &.{"--disable-features=LocalNetworkAccessChecks,ThirdPartyStoragePartitioning"}, false, true },
        .{ &.{"--disable-features=LocalNetworkAccessChecks"}, true, true },
    }) |row| {
        const options = try crane.parseOptions(@ptrCast(row[0]), &bad);
        const config = crane.browser_cli.browserConfig(options, null);
        try testing.expectEqual(row[1], config.third_party_storage_partitioning);
        try testing.expectEqual(row[2], config.local_network == .allow);
        const profile = (try crane.browser_cli.defaultProfile(testing.allocator, options)) orelse continue;
        defer profile.release();
        try testing.expectEqual(row[1], profile.scope.divides_storage);
    }
    try testing.expect(std.mem.indexOf(u8, crane.usage, "--disable-features=ThirdPartyStoragePartitioning") != null);
}
