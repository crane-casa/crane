//! A custom element is wrapped in one entry into V8 before its definition, as any node, upgraded in place, and made by its
//! constructor after (GitHub #650): the case of tests/v8/node650_one_entry_test.zig that needs a page's custom elements,
//! which a page of the HTML layer has.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const engine = h.engine;

fn ignore(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

/// Run `source` in the page; it must answer "ok".
fn ok(page: h.Page, source: []const u8) !void {
    const answer = try engine.evaluateClassicScriptToString(page.browser.getRealm() orelse return error.NoRealm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = ignore });
    defer testing.allocator.free(answer);
    testing.expectEqualStrings("ok", answer) catch |err| {
        std.debug.print("script: {s}\n", .{source});
        return err;
    };
}

/// The wraps that took the one entry so far.
fn entries(page: h.Page) !i64 {
    const Read = struct {
        value: ?i64 = null,

        fn steps(data: ?*anyopaque) void {
            const read: *@This() = @ptrCast(@alignCast(data.?));
            const counters = engine.diagnosticCounters(testing.allocator) catch return;
            defer testing.allocator.free(counters);
            for (counters) |c| if (std.mem.eql(u8, c.name, "plain_node_wraps")) {
                read.value = c.value;
            };
        }
    };
    var read: Read = .{};
    try engine.runInRealm(page.browser.getRealm() orelse return error.NoRealm, Read.steps, &read);
    return read.value orelse error.CounterMissing;
}

fn wrappedUpgradedAndMade() !void {
    const page = try h.Page.open();
    defer page.close();
    // The first HTMLElement script sees in the realm is wrapped the long way.
    try ok(page, "document.createElement('x-first') instanceof HTMLElement ? 'ok' : 'no HTMLElement'");

    // Valid custom element names, not defined yet: HTMLElements, as unknown to script as any.
    var before = try entries(page);
    try ok(page,
        \\globalThis.late = Array.from({ length: 10 }, () => document.createElement('x-late'));
        \\late.every((e, i) => Object.getPrototypeOf(e) === HTMLElement.prototype && Reflect.ownKeys(e).length === 0 && late.indexOf(e) === i) ? 'ok' : 'not plain'
    );
    try testing.expectEqual(before + 10, try entries(page));

    before = try entries(page);
    try ok(page,
        \\late.forEach((e) => document.body.appendChild(e)); late[3].mark = 3;
        \\customElements.define('x-late', class XLate extends HTMLElement { constructor() { super(); this.made = true; } hi() { return this.localName; } });
        \\globalThis.XLate = customElements.get('x-late');
        \\late.every((e, i) => e instanceof XLate && e.made && e.hi() === 'x-late' && document.body.childNodes[i] === e) && late[3].mark === 3 ? 'ok' : 'not upgraded in place'
    );
    // Upgraded objects are script's own: they stay, whatever collection runs.
    try ok(page, "late = null; 'ok'");
    try page.collect();
    try ok(page, "(() => { const all = [...document.body.querySelectorAll('x-late')]; return all.length === 10 && all[3].mark === 3 && all.every((e) => e instanceof XLate && e.made) ? 'ok' : 'an upgraded element lost its class'; })()");

    // Made by the constructor: V8 made the object, for its new target.
    try ok(page,
        \\globalThis.made = [...Array.from({ length: 10 }, () => new XLate()), ...Array.from({ length: 10 }, () => document.createElement('x-late'))];
        \\made.every((e) => e instanceof XLate && e.made && Object.getPrototypeOf(e) === XLate.prototype) ? 'ok' : 'not constructed'
    );
    try testing.expectEqual(before, try entries(page));
}

test "node650: a custom element is wrapped in one entry before its definition, upgraded in place, and made by its constructor after" {
    try h.onFreshThread(wrappedUpgradedAndMade);
}
