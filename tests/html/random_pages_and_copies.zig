//! Random pages whose every style after a change is held against those of a copy of the page in another document: what sites2_values_alone_test.zig and
//! sites2_has_anchors_test.zig have in common.
//!
//! A copy has all its styles made from nothing, and that is most of what such a test costs. So a page is compared after every few steps, and after
//! each again if it differs then: the failure says which step it was. Between two comparisons its styles are read as before. What is wrong after one
//! step alone is not found so. But a style that a change did not reach stays wrong, and more pages find more: with a fault in `:has()`, four pages that
//! are compared after every fourth step saw it in four runs of six, and two pages that are compared after each, for as many instructions, in one.
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

pub const Pages = struct {
    /// A script with `@SEED@` in it, that defines `step()`, `look()`, which reads every style, and `holds()`, which compares them too and answers "ok" or what differs.
    script: []const u8,
    /// Of this test alone, so that two tests do not have the same pages.
    salt: u64,
    /// How many pages a run has. Each run has others, and a day has more than three hundred.
    pages: usize,
    steps: usize,
    /// After how many steps a page is compared.
    every: usize = 4,
    step: []const u8 = "step();",
};

pub fn hold(comptime of: Pages) !void {
    var prng = std.Random.DefaultPrng.init(std.testing.random_seed ^ of.salt);
    for (0..of.pages) |_| {
        const seed = prng.random().int(u31) | 1;
        holdPage(of, seed, of.every) catch |err| {
            if (of.every != 1) try holdPage(of, seed, 1);
            return err;
        };
    }
}

pub fn holdPage(comptime of: Pages, seed: u31, every: usize) !void {
    errdefer std.debug.print("a random page of seed {d}, compared after every {d} steps\n", .{ seed, every });
    const page = try helpers.Page.open();
    defer page.close();
    var number: [16]u8 = undefined;
    const script = try std.mem.replaceOwned(u8, a, of.script, "@SEED@", try std.fmt.bufPrint(&number, "{d}", .{seed}));
    defer a.free(script);
    try page.run(script);
    for (1..of.steps + 1) |step| {
        errdefer std.debug.print("step {d}\n", .{step});
        try page.run(of.step);
        if (step % every != 0 and step != of.steps) {
            try page.run("look();");
            continue;
        }
        const said = try page.evaluate("holds()");
        defer a.free(said);
        try std.testing.expectEqualStrings("ok", said);
    }
}
