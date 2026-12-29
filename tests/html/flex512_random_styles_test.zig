//! What is kept of a page's styles from one change to the next is what a page would have that keeps nothing (GitHub #1983, #1929): random pages with random rules,
//! transitions of elements and of their pseudo-elements among them, changed at random. Each is read in full now and then; then it forgets all of its styles, and is read
//! in full once more, with nothing changed between the two. A style that is an old one until the next read is a fault that nobody sees on a page that stands still.
//!
//! (It is no other page with the same changes that it is compared with: how often a style is made in one read, where the size of a container changes with it, decides which
//! transitions begin. Whether the short ways begin the same ones as the long ones is asked by flex512_restyle_memo_test.zig.)
//!
//! A page has 60 changes. After most of them it is read by a layout, which asks for its styles from the top down and has transitions begin on the way, or by an element
//! of its own. Every other page forgets its styles four times as rarely as the one before it. A run has a few pages: with `-Dtest-seed` or another start it has others.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const interfaces = @import("interfaces");
const helpers = @import("edges_node_holders_helpers.zig");
const random_pages = @import("flex512_random_pages.zig");

fn engineOf(page: helpers.Page) !*dom.style.engine.StyleEngine {
    return dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse error.NoStyleEngine;
}

/// From here on `page` has no style of before: the next read of each makes it. Of its root's it is only said that what animates it is not what did: the style of what is
/// below is made again with it.
fn forgetStyles(page: helpers.Page) !void {
    const document = page.browser.current_context.?.document_instance.?;
    const root = (try interfaces.Document.get_documentElement(document)) orelse return;
    const state = dom.style.element_style.existingOfNode(dom.instance_bridge.getNodeBase(root).?) orelse return;
    // (And that its parent is another: it has none, and one that is animated keeps what is below where only its own effects moved.)
    if (state.cached) |*cached| {
        cached.animations +%= 1;
        cached.parent_serial +%= 1;
    }
    // (What was proved of the styles, and how far the last read came, is as old as they are.)
    dom.animations.registry.valuesChanged(document.ctx);
    (try engineOf(page)).layoutReadsAll();
}

const rounds = 6;
const steps = 60;

/// What a step reads. One element by itself is as script asks for it, with nothing above it asked before.
const reads = [_][]const u8{
    "read(false)",
    "{ const all = document.querySelectorAll('body *'), e = all[@STEP@ * 7 % (all.length || 1)]; if (e) { getComputedStyle(e, '::after').color; getComputedStyle(e).color; getComputedStyle(e, '::before').opacity; } }",
    "read(false)",
};

fn agree() !void {
    // (Another build begins transitions with what was only made again.)
    if (builtin.mode != .debug) return error.SkipZigTest;
    var random = std.Random.DefaultPrng.init(testing.random_seed);
    for (0..rounds) |round| {
        const seed = random.random().int(u32);
        errdefer std.debug.print("a page of seed {d}, the {d}th of the run of 0x{x}\n", .{ seed, round, testing.random_seed });
        const page = try helpers.Page.open();
        defer page.close();
        try page.run(random_pages.script);
        var buffer: [512]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "start({d}); read(false)", .{seed}));
        // (A Debug build makes in full what it finds in its table, but where it is told to take it as the others do.)
        (try (try engineOf(page)).ensureRare()).takes_known = true;
        const between: usize = if (round % 2 == 0) 3 else 12;
        for (0..steps) |step| {
            errdefer std.debug.print("step {d}\n", .{step});
            var number: [16]u8 = undefined;
            const read = try std.mem.replaceOwned(u8, testing.allocator, reads[step % reads.len], "@STEP@", try std.fmt.bufPrint(&number, "{d}", .{step}));
            defer testing.allocator.free(read);
            try page.run("change()");
            try page.run(read);
            if (step % between != between - 1) continue;
            const kept = try page.evaluate("read(true)");
            defer testing.allocator.free(kept);
            try forgetStyles(page);
            const engine = try engineOf(page);
            (try engine.ensureRare()).nothing_changed = true;
            const anew = try page.evaluate("read(true)");
            defer testing.allocator.free(anew);
            (try engine.ensureRare()).nothing_changed = false;
            try testing.expectEqualStrings(anew, kept);
        }
    }
}

test "on random pages with transitions, of pseudo-elements too, every style after a change is the one that it is when it is made anew" {
    try helpers.onFreshThread(agree);
}
