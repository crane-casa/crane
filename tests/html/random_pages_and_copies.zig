//! Random pages whose every style after a change is held against those of a copy of the page in another document (sites2_values_alone_test.zig).
//!
//! A copy has all its styles made from nothing, and that is most of what such a test costs. So a page is compared after every few steps, and after
//! each again if it differs then: the failure says which step it was. Between two comparisons its styles are read as before.
//!
//! This is for what stays wrong once it is. A style that the next change makes right again is not found so: where that is the fault, each step is
//! compared (`every` 1), and whoever takes another number shows with the fault put back that the test sees it as often as before.
const std = @import("std");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const helpers = @import("edges_node_holders_helpers.zig");
const styles_oracle = @import("styles_oracle.zig");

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
    /// The styles are compared here, in every longhand (`Beside`), and not by the script's `holds()`: of each element and of each of these.
    pseudos: ?[]const ?[]const u8 = null,
    skip: []const styles_oracle.Longhand = &.{},
};

/// A page whose script has two frames, with the IDs "own" and "other"; `copies()`, which puts a copy of the first one's whole document into the second;
/// and `told()`, what a failure says besides. The copy's elements are new ones, so none of its styles was there before a change.
///
/// A script that reads ten properties of an element has ten styles worked out in a Debug build, which proves each read. Each is read once here, as
/// getComputedStyle() reads it, and every longhand and custom property compared.
pub const Beside = struct {
    page: helpers.Page,
    /// Null is the element's own.
    pseudos: []const ?[]const u8,
    /// Those that move with the clock.
    skip: []const styles_oracle.Longhand = &.{},

    pub fn holds(self: Beside) !void {
        var kept = try styles_oracle.Styles.read(try self.documentIn("own"), self.pseudos);
        defer kept.deinit();
        try self.page.run("copies();");
        var anew = try styles_oracle.Styles.read(try self.documentIn("other"), self.pseudos);
        defer anew.deinit();
        if (try kept.othersThan(&anew, self.skip, "beside a copy") == 0) return;
        const told = try self.page.evaluate("told()");
        defer a.free(told);
        std.debug.print("{s}\n", .{told});
        return error.StaleStyle;
    }

    fn documentIn(self: Beside, id: []const u8) !*runtime.Instance {
        const document = (self.page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
        const frame = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned(id))) orelse return error.NoFrame;
        return (try interfaces.HTMLIFrameElement.get_contentDocument(frame)) orelse error.NoDocument;
    }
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
        if (of.pseudos) |pseudos| {
            try (Beside{ .page = page, .pseudos = pseudos, .skip = of.skip }).holds();
            continue;
        }
        const said = try page.evaluate("holds()");
        defer a.free(said);
        try std.testing.expectEqualStrings("ok", said);
    }
}
