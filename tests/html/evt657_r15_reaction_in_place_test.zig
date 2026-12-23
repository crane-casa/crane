//! Lane evt657 round 15 (GitHub #880): the reaction of an attribute that a
//! custom element observes is invoked from the exit of the call that changed
//! it.
//!
//! A direct member that changes an observed attribute runs no script itself;
//! the element's attributeChangedCallback runs before the call returns
//! (HTML 4.13.6, [CEReactions]). It was put in the element's reaction queue
//! for that moment, with copies of the texts, and the element in the member's
//! element queue. Nothing can see either while none of the element's own
//! reactions waits, so it takes no place in them; when one does, the change's
//! comes after it.

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const engine = @import("engine");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const page_start =
    \\globalThis.log = [];
    \\globalThis.told = () => log.splice(0).join(' ');
    \\globalThis.Watching = class extends HTMLElement {
    \\  static observedAttributes = ['a', 'title'];
    \\  attributeChangedCallback(...change) { log.push(change.map(String).join(':')); }
    \\};
    \\customElements.define('x-watching', Watching);
    \\globalThis.watching = new Watching();
    \\'ok'
;

/// The custom element reactions of the page's agent.
fn reactionsOf(fixture: *Fixture) !*dom.custom_elements.AgentState {
    const AgentState = dom.custom_elements.AgentState;
    const scopes = (try fixture.realm()).reaction_scopes orelse return error.NoReactions;
    const queues: *@FieldType(AgentState, "queues") = @alignCast(@fieldParentPtr("scopes", scopes));
    return @alignCast(@fieldParentPtr("queues", queues));
}

test "evt657 r15: the reaction of an attribute that a page changes takes no place in a queue" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    const state = try reactionsOf(&fixture);
    // A record that ended is kept for the next.
    try testing.expectEqual(0, state.record_count + state.spare_count);
    try fixture.expectOk(comptime loopOf("watching.setAttribute('a', 'v' + i); if (told() === `a:${i ? 'v' + (i - 1) : 'null'}:v${i}:null`) k++;"));
    try fixture.expectOk(comptime loopOf("watching.title = 't' + i; watching.removeAttribute('title'); if (told() === `title:null:t${i}:null title:t${i}:null:null`) k++;"));
    try testing.expectEqual(0, state.record_count + state.spare_count);
}

/// Scripts whose answer is the order of the reactions; each runs with the
/// direct writers and without them.
const orders = [_]struct { []const u8, []const u8 }{
    // Two elements come in together, and the first one's callback changes the
    // second, whose own connectedCallback waits: that comes first.
    .{
        "const [one, two] = make('o-two', 2); one.then = () => two.setAttribute('a', '1'); host.append(one, two); told()",
        "0( 1( )1 1:null>1 )0",
    },
    // ... or itself, whose queue is empty: at once, before the second's.
    .{
        "const [one, two] = make('o-self', 2); one.then = () => one.setAttribute('a', '1'); host.append(one, two); told()",
        "0( 0:null>1 )0 1( )1",
    },
    // It has a second reaction of its own waiting: it left, and came in.
    .{
        "const [one] = make('o-moved', 1); host.append(one); told(); one.gone = () => one.setAttribute('a', '1'); other.append(one); told()",
        "0<( 0( )0 0:null>1 )0<",
    },
    // The callback changes another element that has one waiting, which changes
    // the first again.
    .{
        "const [one, two] = make('o-both', 2); one.then = () => { one.setAttribute('a', '1'); two.title = '2'; }; two.then = () => one.setAttribute('a', '3'); host.append(one, two); told()",
        "0( 0:null>1 1( 0:1>3 )1 1:null>2 )0",
    },
    // A callback of a change adds an element and changes it: its own come in
    // their order, inside.
    .{
        "const [one, two] = make('o-adds', 2); one.told = () => { if (!two.isConnected) { host.append(two); two.setAttribute('a', '2'); } }; one.setAttribute('a', '1'); told()",
        "0:null>1 1( )1 1:null>2",
    },
};

const orders_start =
    \\globalThis.log = [];
    \\globalThis.told = () => log.splice(0).join(' ');
    \\globalThis.host = document.body.appendChild(document.createElement('div'));
    \\globalThis.other = document.body.appendChild(document.createElement('div'));
    \\globalThis.make = (name, count) => {
    \\  const Made = class extends HTMLElement {
    \\    static observedAttributes = ['a', 'title'];
    \\    connectedCallback() { log.push(this.n + '('); this.then?.(); log.push(')' + this.n); }
    \\    disconnectedCallback() { log.push(this.n + '<('); this.gone?.(); log.push(')' + this.n + '<'); }
    \\    attributeChangedCallback(name, before, after) { log.push(this.n + ':' + before + '>' + after); this.told?.(); }
    \\  };
    \\  customElements.define(name, Made);
    \\  return Array.from({ length: count }, (_, n) => Object.assign(new Made(), { n }));
    \\};
    \\'ok'
;

test "evt657 r15: an element's reactions come in their order, whoever waits when its attribute changes" {
    for ([_]bool{ true, false }) |direct| {
        const how = dom.node_steps.overrideDirectForTest(direct);
        defer how.restore();
        var fixture = try Fixture.start();
        defer fixture.stop();
        try fixture.expectOk(orders_start);
        for (orders) |case| {
            errdefer std.debug.print("direct: {}\n", .{direct});
            var script: [1024]u8 = undefined;
            const run = try std.fmt.bufPrint(&script, "(() => {{ {s}return told(); }})()", .{case[0][0 .. case[0].len - "told()".len]});
            var source: [2048]u8 = undefined;
            try fixture.expectOk(try std.fmt.bufPrint(&source, "(() => {{ const got = (0, eval)({f}), want = {f}; return got === want ? 'ok' : got; }})()", .{ std.json.fmt(run, .{}), std.json.fmt(case[1], .{}) }));
        }
    }
}

test "evt657 r15: a change from inside another element's reaction is direct, unless its own element's wait" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(orders_start);
    const before = try fixture.counter("direct_writes");
    try fixture.expectOk("const [one, two] = make('o-count', 2); one.then = () => { for (let i = 0; i < 50; i++) one.setAttribute('a', i); }; host.append(one, two); 'ok'");
    const itself = try fixture.counter("direct_writes") - before;
    try testing.expect(itself >= 50);
}

test "evt657 r15: collections while a change's reaction runs leave its element, its texts and its callback" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(orders_start);
    // Nothing but the call has the element, and the callback fills the heap.
    try fixture.expectOk(
        \\customElements.define('c-fill', class extends HTMLElement {
        \\  static observedAttributes = ['a'];
        \\  attributeChangedCallback(name, before, after) {
        \\    this.mine = after.length;
        \\    let kept = []; for (let i = 0; i < 20; i++) { kept.push(new Array(100000).fill(i)); if (kept.length > 4) kept = []; }
        \\    this.removeAttribute('b');
        \\    log.push(this.mine === after.length && this.getAttribute('a') === after && this.constructor === customElements.get('c-fill'));
        \\  }
        \\});
        \\for (let i = 0; i < 20; i++) (() => document.createElement('c-fill'))().setAttribute('a', 'x'.repeat(200) + i);
        \\const answer = told(); answer === Array(20).fill('true').join(' ') ? 'ok' : answer
    );
}

test "evt657 r15: an element of a page that is gone hears of a change what the general way tells it" {
    var answers: [2][]const u8 = undefined;
    for ([_]bool{ true, false }, &answers) |direct, *answer| {
        const how = dom.node_steps.overrideDirectForTest(direct);
        defer how.restore();
        var fixture = try Fixture.start();
        defer fixture.stop();
        try fixture.expectOk(orders_start);
        try fixture.expectOk(
            \\const frame = document.body.appendChild(document.createElement('iframe')), inside = frame.contentWindow;
            \\inside.customElements.define('x-gone', class extends inside.HTMLElement { static observedAttributes = ['a']; attributeChangedCallback(n, o, v) { log.push(v); } });
            \\globalThis.left = inside.document.createElement('x-gone');
            \\left.setAttribute('a', '1'); frame.remove(); left.setAttribute('a', '2'); left.setAttribute('a', '3');
            \\log.push(left.getAttribute('a')); 'ok'
        );
        answer.* = try engine.evaluateClassicScriptToString(try fixture.realm(), .{ .utf8 = "told()" }, "", null, testing.allocator, .{ .report = bind621_page.ignoreReport });
    }
    defer for (answers) |answer| testing.allocator.free(answer);
    try testing.expectEqualStrings(answers[1], answers[0]);
}
