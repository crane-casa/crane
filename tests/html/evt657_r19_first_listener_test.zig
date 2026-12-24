//! Lane evt657 round 19 (GitHub #947): what an element's first listener makes, and what goes with the element.
//!
//! A page that listens to each button and row it makes pays for the first listener of an element as often as for the element. The
//! list had a block, and the node a rare block of one place that named it; and an element with a rare block went through its whole
//! destruction chain when it was dropped. That was 8,000 instructions of an element made, listened to and dropped, where Chrome
//! takes 1,900. A lone list stands in the place of the rare block now (dom.node_rare_data Holder), and is released with an element
//! that is freed the plain way (dom.plain_teardown).
//!
//! The first test counts blocks; the others put something rare beside the list, before it and after, and hold what is heard, what
//! is collected and what is kept to what they were. parse2_plain_words_test.zig says how such a node is freed.

const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const Fixture = @import("bind621_page.zig").Fixture;

/// The blocks that the Browser's heap holds now, but for the nodes'.
fn blocksNow(page: helpers.Page) !usize {
    const stats = (page.browser.scope.existingHeapEngine() orelse return error.NoEngine).stats();
    return stats.satellite.live_blocks + stats.objects.live_blocks + stats.general_objects.live_blocks + stats.bytes.live_blocks;
}

/// How many blocks a thousand elements hold that `made` has been done to.
fn heldByAThousand(page: helpers.Page, comptime made: []const u8) !usize {
    try page.run("globalThis.f = () => {}; globalThis.keep = []; globalThis.make = (n) => { for (let i = 0; i < n; i++) { const e = document.createElement('p'); " ++ made ++ " keep.push(e); } }; make(3000); keep.length = 0;");
    for (0..2) |_| {
        try page.run("collectNow();");
        try page.settle();
    }
    try page.run("make(100)");
    const before = try blocksNow(page);
    try page.run("make(1000)");
    const after = try blocksNow(page);
    try page.run("keep.length = 0");
    return after -| before;
}

fn oneBlock() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const none = try heldByAThousand(page, "");
    const listened = try heldByAThousand(page, "e.addEventListener('click', f);");
    if (listened > none + 1050) std.debug.print("a thousand elements with a listener hold {d} blocks, and with none {d}\n", .{ listened, none });
    try testing.expect(listened <= none + 1050);
}

test "evt657 r19: an element's first listener takes one block" {
    try helpers.onFreshThread(oneBlock);
}

/// What an element has beside its listeners, put there after them or before.
const beside = [_][]const u8{
    "e.style.color = 'red'; if (e.style.color !== 'red') throw 1;",
    "e.classList.add('x'); if (e.className !== 'x') throw 2;",
    "e.attachShadow({ mode: 'open' }); if (!e.shadowRoot) throw 3;",
    "new MutationObserver(() => {}).observe(e, { attributes: true });",
    "e.getAttributeNode('id') || e.setAttributeNode(document.createAttribute('data-a')); if (!e.hasAttribute('data-a')) throw 4;",
    "e.nonce = 'n'; if (e.nonce !== 'n') throw 5;",
    "e.dataset.x = '1'; if (e.getAttribute('data-x') !== '1') throw 6;",
    "for (let i = 0; i < 40; i++) e.append(document.createElement('i')); if (e.children[39] !== e.lastChild) throw 7;",
};

test "evt657 r19: listeners stay an element's own whatever is put beside them, and in which order" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.heard = ''; globalThis.say = (x) => () => { heard += x; }; 'ok'");
    inline for (beside) |more| {
        errdefer std.debug.print("beside: {s}\n", .{more});
        try fixture.expectOk("(() => { heard = ''; const e = document.createElement('div'); const a = say('a'); e.addEventListener('ping', a); " ++ more ++
            " e.addEventListener('ping', say('b')); e.onclick = say('c'); e.dispatchEvent(new Event('ping')); e.click(); e.removeEventListener('ping', a); e.onclick = null; e.dispatchEvent(new Event('ping')); return heard === 'abcb' ? 'ok' : heard; })()");
        try fixture.expectOk("(() => { heard = ''; const e = document.createElement('div'); " ++ more ++
            " const a = say('a'); e.addEventListener('ping', a); e.onclick = say('c'); e.dispatchEvent(new Event('ping')); e.click(); e.removeEventListener('ping', a); e.dispatchEvent(new Event('ping')); return heard === 'ac' ? 'ok' : heard; })()");
    }
}

test "evt657 r19: elements come and go with their listeners, which let go of what they hold" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.registered = 0; globalThis.gone = new FinalizationRegistry(() => { registered++; });
        \\globalThis.source = new AbortController();
        \\globalThis.churn = (n) => {
        \\  for (let i = 0; i < n; i++) {
        \\    const e = document.createElement('div'), big = { i };
        \\    gone.register(big, i);
        \\    const hear = () => big.i;
        \\    e.addEventListener('click', hear); if (i % 3 === 0) e.addEventListener('ping', hear, { signal: source.signal });
        \\    if (i % 4 === 0) e.append(document.createTextNode('t')), e.firstChild.addEventListener('ping', hear);
        \\    if (i % 5 === 0) e.style.color = 'red';
        \\    if (i % 100 === 0) (globalThis.kept ??= []).push(e);
        \\  }
        \\};
        \\churn(2000); 'ok'
    );
    try fixture.collect();
    try fixture.expectOk("churn(2000); 'ok'");
    try fixture.collect();
    try fixture.expectOk("kept.length === 40 && kept.every((e) => { let heard = 0; e.addEventListener('click', () => { heard++; }); e.click(); return heard === 1; }) ? 'ok' : 'kept ' + kept.length");
    // Aborted: those whose element went are no signal's any more.
    try fixture.expectOk("source.abort(); kept = null; 'ok'");
    try fixture.collect();
}
