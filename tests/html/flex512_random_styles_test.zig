//! What is kept of a page's styles from one change to the next is what a page would have that keeps nothing (GitHub #1983, #1929): random pages with random rules,
//! transitions of elements and of their pseudo-elements among them, changed at random, beside the same pages with the same changes in a document that makes every
//! style anew before each read. A style that is an old one until the next read is a fault that nobody sees on a page that stands still.
//!
//! A page has 60 changes, and each is read in one of three ways: by a layout, which asks for its styles from the top down and has transitions begin on the way, by
//! an element of its own, and in full. A run has a few pages: with `-Dtest-seed` or another start it has others.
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

/// From here on `page` has no style of before: the next read of each makes it. Of its root's it is only said that what animates it is not what did: a style is made
/// again below another one, and nothing of that is a change of the page, which would begin transitions that no change of a script's begins.
fn forgetStyles(page: helpers.Page) !void {
    const document = page.browser.current_context.?.document_instance.?;
    const root = (try interfaces.Document.get_documentElement(document)) orelse return;
    const state = dom.style.element_style.existingOfNode(dom.instance_bridge.getNodeBase(root).?) orelse return;
    if (state.cached) |*cached| cached.animations +%= 1;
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
    "read(false); globalThis.seen = read(true)",
};

fn agree() !void {
    const kept = try helpers.Page.open();
    defer kept.close();
    const anew = try helpers.Page.open();
    defer anew.close();
    var random = std.Random.DefaultPrng.init(testing.random_seed);
    for ([_]helpers.Page{ kept, anew }) |page| {
        try page.run(random_pages.script);
        try page.run("globalThis.alone = true");
    }
    for (0..rounds) |_| {
        const seed = random.random().int(u32);
        errdefer std.debug.print("a page of seed {d}\n", .{seed});
        var buffer: [512]u8 = undefined;
        for ([_]helpers.Page{ kept, anew }) |page| try page.run(try std.fmt.bufPrint(&buffer, "start({d}); read(false)", .{seed}));
        // (A Debug build makes in full what it finds in its table, but where it is told to take it as the others do.)
        if (builtin.mode == .debug) (try (try engineOf(kept)).ensureRare()).takes_known = true;
        for (0..steps) |step| {
            errdefer std.debug.print("step {d}\n", .{step});
            var number: [16]u8 = undefined;
            const read = try std.mem.replaceOwned(u8, testing.allocator, reads[step % reads.len], "@STEP@", try std.fmt.bufPrint(&number, "{d}", .{step}));
            defer testing.allocator.free(read);
            for ([_]helpers.Page{ kept, anew }) |page| {
                try page.run("change()");
                if (page.browser == anew.browser) try forgetStyles(page);
                try page.run(read);
            }
            if (step % reads.len != 2) continue;
            const a = try anew.evaluate("seen");
            defer testing.allocator.free(a);
            const b = try kept.evaluate("seen");
            defer testing.allocator.free(b);
            try testing.expectEqualStrings(a, b);
        }
    }
}

test "on random pages with transitions, of pseudo-elements too, every style after a change is the one of a page that makes all of them anew" {
    try helpers.onFreshThread(agree);
}
