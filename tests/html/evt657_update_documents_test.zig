//! The documents of an update of the rendering (GitHub #1461).
//!
//! HTML 8.1.7.3 "update the rendering" goes over the documents of its page once for each of about thirty steps, and script runs in between
//! that can take a frame away. So each step asks each document whether it is still shown. The answer was looked for among all of the
//! Browser's navigables, for each document in each step: a page with 600 iframes paid 26 ms of processor time for a frame in which nothing
//! happens, where Chrome pays 7.
//!
//! The clock is the Browser's virtual one: a frame comes as soon as the loop has nothing else to do.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");

const Page = struct {
    browser: *browser_mod.Browser,

    fn open() !Page {
        const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .platform = .{ .virtual_clock = true } });
        errdefer browser.deinit();
        try browser.navigateWithOptions("https://evt657-d.test/page.html", .window, .{ .skip_load = true });
        const page = browser.current_context orelse return error.NoPage;
        try page.loadHTML("<!doctype html><link rel=icon href=data:,><body></body>", .{ .base_url = "https://evt657-d.test/page.html" });
        try loop_settle.settle(browser);
        try page.runScript(
            \\globalThis.make = (n) => Array.from({ length: n }, () => document.body.appendChild(document.createElement('iframe')));
            \\globalThis.all = () => [...document.querySelectorAll('iframe')];
            \\globalThis.updates = (n) => new Promise((done) => { requestAnimationFrame(function again() { --n ? requestAnimationFrame(again) : setTimeout(done); }); });
        );
        return .{ .browser = browser };
    }

    /// The body `script` of an async function says `answer`.
    fn expect(self: Page, what: []const u8, script: []const u8, answer: []const u8) !void {
        const page = self.browser.current_context orelse return error.NoPage;
        const source = try std.fmt.allocPrint(testing.allocator, "globalThis.answer = undefined; (async () => {{ {s} }})().then((a) => {{ answer = a; }}, (e) => {{ answer = 'failed: ' + e; }});", .{script});
        defer testing.allocator.free(source);
        try page.runScript(source);
        try loop_settle.settle(self.browser);
        const found = try page.evaluateScriptToString("String(answer)", testing.allocator);
        defer testing.allocator.free(found);
        errdefer std.debug.print("{s}\n", .{what});
        try testing.expectEqualStrings(answer, found);
    }

    /// How many navigables ten updates look at to find one of them.
    fn lookedAt(self: Page) !u64 {
        const navigables = dom.browser_state.navigablesOf(self.browser.getRealm() orelse return error.NoRealm) orelse return error.NoNavigables;
        const before = navigables.looked_at;
        try self.expect("ten updates", "await updates(10); return 'done';", "done");
        return navigables.looked_at - before;
    }
};

test "evt657 update's documents: an update does not look for each document's navigable among all of them" {
    const page = try Page.open();
    defer page.browser.deinit();
    try page.expect("twenty frames", "make(20); return frames.length;", "20");
    const few = try page.lookedAt();
    try page.expect("eighty frames", "make(60); return frames.length;", "80");
    const many = try page.lookedAt();
    // Four times the documents: four times the work at most, and not sixteen times.
    errdefer std.debug.print("ten updates looked at {d} navigables with 20 frames, at {d} with 80\n", .{ few, many });
    try testing.expect(many <= 4 * few + 80);
    try testing.expect(many <= 10 * 81 * 2);
}

test "evt657 update's documents: a frame that is taken away in the middle of an update is passed over" {
    const page = try Page.open();
    defer page.browser.deinit();
    try page.expect("by an animation frame callback: every other one, those before it had their turn",
        \\const ran = [], frames = make(30);
        \\frames.forEach((frame, i) => frame.contentWindow.requestAnimationFrame(() => { ran.push(i); if (i === 5) frames.forEach((one, at) => { if (at % 2 === 0) one.remove(); }); }));
        \\await updates(3);
        \\return ran.join(' ');
    , "0 1 2 3 4 5 7 9 11 13 15 17 19 21 23 25 27 29");
    try page.expect("the ones that stay go on, and new ones begin with the next update",
        \\const ran = [], frames = make(3);
        \\frames.forEach((frame, i) => frame.contentWindow.requestAnimationFrame(() => { ran.push(i); if (i === 0) make(1).at(-1).contentWindow.requestAnimationFrame(() => ran.push('new')); }));
        \\requestAnimationFrame(() => { ran.push('page'); requestAnimationFrame(() => ran.push('page again')); });
        \\await updates(3);
        \\return ran.join(' ');
    , "page 0 1 2 page again new");
    try page.expect("one that moves is another navigable: what its first window asked for does not come",
        \\const ran = [], frames = all().slice(0, 3);
        \\frames.forEach((frame, i) => frame.contentWindow.requestAnimationFrame(() => { ran.push(i); if (i === 0) { document.body.append(frames[1]); frames[1].contentWindow.requestAnimationFrame(() => ran.push('moved')); } }));
        \\await updates(3);
        \\return ran.join(' ');
    , "0 2 moved");
    try page.expect("by a listener of an earlier step",
        \\all().forEach((frame) => frame.remove());
        \\const heard = [], frames = make(12);
        \\frames.forEach((frame, i) => { frame.contentWindow.onresize = () => { heard.push('resize ' + i); if (i === 2) frames.slice(3, 11).forEach((one) => one.remove()); }; });
        \\await updates(2);
        \\frames.forEach((frame, i) => { frame.style.width = 120 + i + 'px'; frame.contentWindow.requestAnimationFrame(() => heard.push('frame ' + i)); });
        \\await updates(3);
        \\return heard.join(', ');
    , "resize 0, resize 1, resize 2, resize 11, frame 0, frame 1, frame 2, frame 11");
    try page.expect("all of them, and the page has its next update", "all().forEach((frame) => frame.contentWindow.requestAnimationFrame(() => all().forEach((one) => one.remove()))); await updates(3); return all().length;", "0");
}
