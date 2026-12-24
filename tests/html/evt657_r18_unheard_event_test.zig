//! Lane evt657 round 18 (GitHub #947): a simple event that the browser fires - the `input` and the `change` of a clicked checkbox -
//! is made only when somebody can hear it.
//!
//! Each was made, sent along its path and freed, whoever listened. The firer asks first now whether a target on the event's path
//! has a listener for its type (dom.event_path `mayBeHeard`). With that, and with no performance entry for a click that is let go
//! (evt657_r18_event_entries_test.zig), a checkbox's click() is 12,800 instructions and was 31,400 (x86-64, release build). The
//! tests hold it to every place a listener can be, a slot's tree and the Window among them, and to the count that
//! `performance.eventCounts` keeps of such events, heard or not.

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const runtime = @import("runtime");
const Fixture = @import("bind621_page.zig").Fixture;
const helpers = @import("edges_node_holders_helpers.zig");

/// Events that the browser fired and forgot since a test began to count.
var sent: usize = 0;
var installed: dom.fire_event.Implementation = undefined;

fn counted(target: *runtime.Instance, event: *runtime.Instance, trusted: bool, by: *dom.event_dispatch.ActiveDispatch.Forgotten) anyerror!bool {
    // The click itself is no event that the browser vouches for.
    sent += @intFromBool(trusted);
    return installed.dispatch_forgotten(target, event, trusted, by);
}

const page_start =
    \\globalThis.box = el.appendChild(Object.assign(document.createElement('input'), { type: 'checkbox' }));
    \\globalThis.heard = 0;
    \\globalThis.hear = () => { heard++; };
    \\globalThis.shadowOf = () => { const host = document.createElement('div'); el.append(host); return host.attachShadow({ mode: 'open' }); };
    \\'ok'
;

/// Ten clicks with a listener somewhere: how many events are sent, of the twenty that there may be, and how many times one is heard.
const cases = [_]struct { listen: []const u8, sent: usize, heard: usize }{
    .{ .listen = "", .sent = 0, .heard = 0 },
    .{ .listen = "box.addEventListener('change', hear)", .sent = 10, .heard = 10 },
    .{ .listen = "box.addEventListener('ping', hear)", .sent = 0, .heard = 0 },
    .{ .listen = "el.addEventListener('input', hear, true)", .sent = 10, .heard = 10 },
    .{ .listen = "document.addEventListener('change', hear); document.addEventListener('input', hear)", .sent = 20, .heard = 20 },
    .{ .listen = "window.addEventListener('input', hear)", .sent = 10, .heard = 10 },
    .{ .listen = "window.onchange = hear", .sent = 10, .heard = 10 },
    .{ .listen = "el.setAttribute('onchange', 'hear()')", .sent = 10, .heard = 10 },
    .{ .listen = "window.addEventListener('load', hear)", .sent = 0, .heard = 0 },
    // In a shadow tree: `input` is composed and leaves it, `change` does not.
    .{ .listen = "const root = shadowOf(); root.append(box); root.host.addEventListener('input', hear)", .sent = 10, .heard = 10 },
    .{ .listen = "const root = shadowOf(); root.append(box); root.addEventListener('change', hear)", .sent = 10, .heard = 10 },
    // Assigned to a slot, whose tree may hold a listener: it is not asked, and does or does not.
    .{ .listen = "const root = shadowOf(); root.innerHTML = '<p><slot></slot></p>'; root.host.append(box); root.firstChild.addEventListener('change', hear)", .sent = 20, .heard = 10 },
    .{ .listen = "const root = shadowOf(); root.innerHTML = '<p><slot></slot></p>'; root.host.append(box)", .sent = 20, .heard = 0 },
};

test "evt657 r18: what a checkbox's click fires is made when somebody listens for it, wherever, and only then" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    installed = dom.fire_event.installedForTest();
    var counting = installed;
    counting.dispatch_forgotten = &counted;
    const override = dom.fire_event.overrideForTest(counting);
    defer override.restore();
    var failed = false;
    inline for (cases) |case| {
        try fixture.expectOk(page_start);
        try fixture.expectOk("(() => { " ++ case.listen ++ "; return 'ok'; })()");
        sent = 0;
        try fixture.expectOk(std.fmt.comptimePrint("for (let i = 0; i < 10; i++) box.click(); heard === {d} ? 'ok' : 'heard ' + heard", .{case.heard}));
        if (sent != case.sent) {
            std.debug.print("{d} events sent, not {d}: {s}\n", .{ sent, case.sent, case.listen });
            failed = true;
        }
        try fixture.expectOk(
            \\for (const type of ['change', 'input', 'load']) for (const t of [document, window]) t.removeEventListener(type, hear);
            \\window.onchange = null; el.removeAttribute('onchange'); el.removeEventListener('input', hear, true); box.getRootNode().host?.remove(); box.remove(); 'ok'
        );
    }
    try testing.expect(!failed);
}

fn countedWhetherHeard() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = '<input id=c type=checkbox>'; for (let i = 0; i < 5; i++) c.click();");
    try page.settle();
    const unheard = try page.evaluate("String(performance.eventCounts.get('input'))");
    defer testing.allocator.free(unheard);
    try testing.expectEqualStrings("5", unheard);
    try page.run("document.addEventListener('input', () => {}); for (let i = 0; i < 3; i++) c.click();");
    try page.settle();
    const heard = try page.evaluate("String(performance.eventCounts.get('input'))");
    defer testing.allocator.free(heard);
    try testing.expectEqualStrings("8", heard);
}

test "evt657 r18: performance.eventCounts counts an input event that nobody heard" {
    try helpers.onFreshThread(countedWhetherHeard);
}
