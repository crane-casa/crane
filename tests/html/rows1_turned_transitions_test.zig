//! Random pages of transitions that are changed while they run, several times in a frame: a page is the same whether its styles are made of what is kept of a transition or by the
//! cascade, or a script is handed each transition as it begins. A Debug build holds much more of it against one another on the way, and that is how the faults were found that it has tests of its own for (GitHub #2649, #2650).
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");
const Page = helpers.Page;

fn until(page: Page, source: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(source)) {
        const got = try page.evaluate(source);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "true")) return;
        _ = try page.browser.runEventLoopBlocking(5);
    }
    return error.NeverHappened;
}

fn standsStill() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<div id=e style="margin-left: 0">x</div>';
        \\globalThis.out = []; globalThis.come = false; const e = document.getElementById('e'), value = () => getComputedStyle(e).marginLeft;
        \\for (const type of ['transitionrun', 'transitionstart', 'transitionend', 'transitioncancel']) e.addEventListener(type, (v) => { out.push(type + ' ' + v.elapsedTime); come = type === 'transitionend'; });
        \\value(); const values = [];
        \\for (const [transition, to] of [['margin-left 1000s cubic-bezier(0, 2, 1, 2) -500s', 100], ['margin-left 1000s linear', 0], ['margin-left 1000s linear', 100]]) {
        \\  e.style.transition = transition; e.style.marginLeft = to + 'px'; values.push(value() + ' ' + e.getAnimations().length);
        \\}
        \\globalThis.said = values.join(', ');
    );
    try until(page, "come");
    const got = try page.evaluate("said + '; ' + out.join(', ') + '; ' + getComputedStyle(document.getElementById('e')).marginLeft");
    defer testing.allocator.free(got);
    // (The last one has nothing left of its second: it is where it goes, and says so in the next frame.)
    try testing.expectEqualStrings("162.5px 1, 162.5px 1, 100px 0; transitionrun 0, transitionstart 0, transitionend 0; 100px", got);
}

test "a transition that has no time left ends with its events in the next frame" {
    try helpers.onFreshThread(standsStill);
}

/// Pages that were not the same once (GitHub #2652), and how many new ones each run draws.
const found = [_]u32{ 2854008725, 1519701953, 3534364294, 2736112522, 910835787, 2285410346, 3051605092 };
const drawn = 6;

fn saysTheSame() !void {
    var random = std.Random.DefaultPrng.init(testing.random_seed);
    for (0..found.len + drawn) |i| {
        const seed = if (i < found.len) found[i] else random.random().int(u32);
        errdefer std.debug.print("the page of seed {d}, in a run of 0x{x}\n", .{ seed, testing.random_seed });
        const page = try Page.open();
        defer page.close();
        try page.run(@import("rows1_turned_pages.zig").script);
        var buffer: [64]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "turn({d})", .{seed}));
        try until(page, "turned");
        const got = try page.evaluate("faults.join('\\n')");
        defer testing.allocator.free(got);
        try testing.expectEqualStrings("", got);
    }
}

test "random pages of transitions that are changed while they run are the same by the cascade and for a script that is handed each" {
    try helpers.onFreshThread(saysTheSame);
}
