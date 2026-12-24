//! element.animate() (GitHub #968): the keyframes that a page gives as an array of plain
//! objects are the same whichever way they are read, and the event of a cancelled or a
//! finished animation is made when somebody hears it.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const give_up = @import("give_up");
const Browser = browser_mod.Browser;

const Page = struct {
    browser: *Browser,

    fn open() !Page {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigate("about:blank", .window);
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML("<!doctype html><body><div id=e></div><script>globalThis.e = document.getElementById('e');</script>", .{ .base_url = "https://bst598.test/" });
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn answer(self: Page, source: []const u8) ![]u8 {
        const context = self.browser.current_context orelse return error.NoPage;
        return context.evaluateScriptToString(source, testing.allocator);
    }

    fn expect(self: Page, source: []const u8, expected: []const u8) !void {
        const got = try self.answer(source);
        defer testing.allocator.free(got);
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expectEqualStrings(expected, got);
    }

    /// The loop runs until `source` is true.
    fn until(self: Page, source: []const u8) !void {
        const deadline = give_up.Deadline.default();
        while (true) {
            const got = try self.answer(source);
            defer testing.allocator.free(got);
            if (std.mem.eql(u8, got, "true")) return;
            try deadline.check(source);
            _ = try self.browser.runEventLoopBlocking(20);
        }
    }

    /// The platform objects that were made so far.
    fn made(self: Page) usize {
        return self.browser.scope.slab.stats().total_allocated;
    }
};

test "bst598 animate: the event of a cancelled animation is made when somebody hears it" {
    const page = try Page.open();
    defer page.close();
    try page.expect("globalThis.each = (n) => { for (let i = 0; i < n; i++) e.animate([{ opacity: 0 }, { opacity: 1 }], 1000).cancel(); return n; }; each(4)", "4");
    const before = page.made();
    try page.expect("each(100)", "100");
    // An animation and its effect, each.
    try testing.expectEqual(before + 200, page.made());
    // A listener that comes after cancel() and before the frame hears of it, with the time at which it was cancelled.
    try page.expect(
        \\// wall-clock: lower bound: the event's time is not before a reading made before the cancel, and a reading made after it is not before that.
        \\globalThis.heard = []; const a = e.animate([{ opacity: 0 }, { opacity: 1 }], 1000); const from = performance.now(); a.cancel(); const to = performance.now();
        \\const say = (event) => heard.push([event.type, event.constructor.name, event.target === a, event.currentTime, typeof event.timelineTime, event.timeStamp >= from - 0.2 && event.timeStamp <= to + 0.2, event.isTrusted, event.bubbles].join(' '));
        \\a.oncancel = say; a.addEventListener('cancel', say); a.addEventListener('finish', say); 'cancelled'
    , "cancelled");
    try page.until("heard.length >= 2");
    try page.expect("heard.join('; ')", "cancel AnimationPlaybackEvent true  number true true false; cancel AnimationPlaybackEvent true  number true true false");
    // One that finishes, and one that nobody hears before it.
    try page.expect("heard.length = 0; const quiet = e.animate([], 1); const b = e.animate([{ opacity: 0 }, { opacity: 1 }], 1); b.onfinish = (event) => heard.push(event.type + ' ' + event.currentTime + ' ' + (event.target === b)); 'started'", "started");
    try page.until("heard.length >= 1");
    try page.expect("heard.join()", "finish 1 true");
}

test "bst598 animate: keyframes are read the same from an array, from any other iterable, and from objects of any shape" {
    const page = try Page.open();
    defer page.close();
    try page.expect("globalThis.read = (frames) => { const a = e.animate(frames, 1000); const text = JSON.stringify(a.effect.getKeyframes()); a.cancel(); return text; }; 'ok'", "ok");
    const plain = "[{\"offset\":null,\"computedOffset\":0,\"easing\":\"linear\",\"composite\":\"auto\",\"left\":\"1px\",\"opacity\":\"0\"},{\"offset\":null,\"computedOffset\":1,\"easing\":\"ease-in\",\"composite\":\"auto\",\"left\":\"calc(2em + 1px)\",\"opacity\":\"0.5\"}]";
    for ([_][]const u8{
        "read([{ opacity: 0, left: '1px' }, { left: 'calc(1px + 2em)', easing: 'ease-in', opacity: '0.5' }])",
        "read(new Set([{ opacity: 0, left: '1px' }, { left: 'calc(1px + 2em)', easing: 'ease-in', opacity: '0.5' }]))",
        "read((function* () { yield { left: '1px', opacity: 0 }; yield { opacity: 0.5, easing: 'ease-in', left: 'calc(1px + 2em)' }; })())",
        "read([new (class { left = '1px'; opacity = 0; })(), Object.assign(Object.create({ width: '9px' }), { left: 'calc(1px + 2em)', easing: 'ease-in', opacity: '0.5' })])",
        "read([{ get opacity() { return 0; }, left: '1px', [Symbol('width')]: '1px' }, new Proxy({ left: 'calc(1px + 2em)', easing: 'ease-in', opacity: '0.5' }, {})])",
        // A name that is no property, one that is not animatable, a value that is none.
        "read([{ opacity: 0, left: '1px', nonsense: 1, 'margin-left': '3px', animationName: 'a', width: 'wide' }, { left: 'calc(1px + 2em)', easing: 'ease-in', opacity: '0.5' }])",
        // How Arrays iterate is the page's to change.
        "const own = [{ width: '9px' }]; own[Symbol.iterator] = function* () { yield { opacity: 0, left: '1px' }; yield { left: 'calc(1px + 2em)', easing: 'ease-in', opacity: '0.5' }; }; read(own)",
    }) |source| try page.expect(source, plain);
    // The members are read in the order of their names, after all the names.
    try page.expect(
        \\const log = []; const frame = new Proxy({ width: '1px', left: '2px', offset: 0 }, { ownKeys(t) { log.push('keys'); return Reflect.ownKeys(t); }, getOwnPropertyDescriptor(t, k) { log.push('own ' + k); return Reflect.getOwnPropertyDescriptor(t, k); }, get(t, k) { log.push('get ' + String(k)); return t[k]; } });
        \\e.animate([frame], 1).cancel(); log.join()
    , "get composite,get easing,get offset,keys,own width,own left,own offset,get left,get width");
    // What a getter throws ends it.
    try page.expect("let said = 'nothing'; try { e.animate([{ opacity: 0 }, { get left() { throw new RangeError('mine'); } }], 1); } catch (x) { said = x.name + ' ' + x.message; } said", "RangeError mine");
}
