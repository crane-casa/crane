//! Lane evt657 round 10 (GitHub #657): a dispatch no listener hears asks
//! nothing for one.
//!
//! Script's dispatchEvent(ev) keeps the event's wrapper in its own frame, and
//! a listener is handed it as it is (dom.event_dispatch.ActiveDispatch.
//! event_kept). Whether that holds is a question for the first listener:
//! round 9 asked it as each dispatch began, 87 instructions of the 1,951 an
//! event on an element with no listener took, for nobody.
//!
//! The first test counts the questions (DispatchCounts.keeper_questions,
//! Debug builds): none for a call the binding answers directly, which has the
//! wrapper before it (round 14). The second pins what the answer depends on: it
//! is the one that held when script made the call, whatever the first listener
//! does.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const fixture = @import("evt657_page.zig");

const DispatchCounts = dom.event_listener_list.DispatchCounts;

fn expectQuestions(page: *fixture.Page, comptime script: []const u8, comptime calls: []const u8, questions: u64) !void {
    const before = DispatchCounts.read(page.browser, .keeper_questions);
    try fixture.expect(page.realm, "n = 0; " ++ script ++ "; String(n)", calls);
    if (builtin.mode != .debug) return;
    testing.expectEqual(before + questions, DispatchCounts.read(page.browser, .keeper_questions)) catch |err| {
        std.debug.print("script: {s}\n", .{script});
        return err;
    };
}

test "evt657 r10: a dispatch asks who keeps the event before its first listener, once, and not at all without one" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm,
        \\globalThis.n = 0;
        \\globalThis.outer = document.createElement('div');
        \\globalThis.inner = outer.appendChild(document.createElement('div'));
        \\for (const el of [outer, inner]) for (const capture of [true, false]) el.addEventListener('ping', () => { n++; }, capture);
        \\outer.onclick = () => { n++; };
        \\'ok'
    );
    for ([_]u64{ 1, 0 }) |asks| {
        const how = dom.node_steps.overrideDirectForTest(asks == 0);
        defer how.restore();
        // Nobody listens: no path item, one with listeners of other types only.
        try expectQuestions(&page, "document.createElement('div').dispatchEvent(new Event('ping'))", "0", 0);
        try expectQuestions(&page, "inner.dispatchEvent(new Event('other', { bubbles: true }))", "0", 0);
        // Four listeners on two targets, and an event handler.
        try expectQuestions(&page, "inner.dispatchEvent(new Event('ping', { bubbles: true }))", "4", asks);
        try expectQuestions(&page, "inner.dispatchEvent(new Event('click', { bubbles: true }))", "1", asks);
        // A dispatch inside a dispatch asks for its own event.
        try expectQuestions(&page, "outer.addEventListener('nest', () => inner.dispatchEvent(new Event('ping', { bubbles: true })), { once: true }); outer.dispatchEvent(new Event('nest'))", "4", 2 * asks);
        // One that no script passed, click()'s own, its maker answers for (round 51: dom.fire_event `dispatchForgotten`).
        try expectQuestions(&page, "inner.click()", "1", 0);
    }
}

test "evt657 r10: an event keeps its own properties and its identity for every listener of a dispatch" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.expect(page.realm,
        \\const seen = [];
        \\const map = new WeakMap();
        \\const outer = document.createElement('div');
        \\const inner = outer.appendChild(document.createElement('div'));
        \\inner.addEventListener('ping', (e) => { e.mark = 'inner'; map.set(e, 'known'); seen.push(e.mark); });
        \\outer.addEventListener('ping', (e) => seen.push(e.mark + ' ' + map.get(e)));
        \\const event = new Event('ping', { bubbles: true });
        \\event.mark = 'script';
        \\inner.dispatchEvent(event);
        \\// One no script passed: click() makes its own event.
        \\let clicked;
        \\outer.onclick = (e) => { clicked = e; e.mark = 'handler'; };
        \\outer.addEventListener('click', (e) => seen.push(String(e === clicked) + ' ' + e.mark));
        \\inner.click();
        \\seen.push(event.mark);
        \\seen.join('|')
    , "inner|inner known|true handler|inner");
}
