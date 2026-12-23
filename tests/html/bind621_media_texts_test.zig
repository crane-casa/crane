//! Lane bind621 (GitHub #621): matchMedia() asked for a query it was asked for before does not parse it again.
//!
//! A component that reads `matchMedia('(min-width: 600px)').matches` whenever it renders makes a MediaQueryList each time, of one
//! text. Parsing the text and writing the list out again (`media`) was 17,000 of the 26,000 instructions of such a call.
//!
//! - a call for the last call's text costs half of one for a new text at most;
//! - every list is an object of its own that answers for its text, however many texts the page has, whatever is collected and
//!   whichever document is gone;
//! - `matches` and `media` are read off the list (codegen direct_members.zig).
const std = @import("std");
const testing = std.testing;
const instruction_count = @import("instruction_count");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

/// The instructions of a hundred calls: of one text, or each of a text of its own, all as long.
fn instructionsOf(comptime texts: []const u8) !u64 {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.texts = Array.from({ length: 200 }, (_, i) => `(min-width: 1px) and (max-width: ${100000 + " ++ texts ++ "}px)`); globalThis.ask = (from) => { let k = 0; for (let i = from; i < from + 100; i++) if (matchMedia(texts[i]).matches) k++; return k === 100 ? 'ok' : 'k=' + k; }; ask(0)");
    try fixture.collect();
    var counter = try instruction_count.Counter.start();
    defer counter.deinit();
    try fixture.expectOk("ask(100)");
    return counter.read();
}

test "a query asked for again is not parsed again" {
    // The least of up to three, as what the collector leaves to its threads this one may have to do, on a machine that is busy.
    var least: [2]u64 = @splat(std.math.maxInt(u64));
    for (0..3) |_| {
        least[0] = @min(least[0], try instructionsOf("0"));
        least[1] = @min(least[1], try instructionsOf("i"));
        if (least[0] < least[1] / 2) return;
    }
    std.debug.print("a hundred calls: {d} instructions of one text, {d} of a hundred texts\n", .{ least[0], least[1] });
    try testing.expect(false);
}

test "each list answers for its own text, however many a page asks for" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.texts = Array.from({ length: 40 }, (_, i) => `(MIN-width:${i}px)  and (max-width:${90000 + i}px)`);
        \\globalThis.media = (i) => `(min-width: ${i}px) and (max-width: ${90000 + i}px)`;
        \\globalThis.kept = []; globalThis.seen = new Set();
        \\globalThis.ask = (from) => {
        \\  for (const [i, text] of texts.entries()) {
        \\    const list = from.matchMedia(text), other = from.matchMedia(text);
        \\    if (list === other || seen.has(list) || seen.has(other)) return 'one object for two calls: ' + i;
        \\    if (list.media !== media(i) || other.media !== media(i)) return 'its text: ' + i + ' ' + list.media;
        \\    if (!list.matches || from.matchMedia(`not all and ${text}`).matches) return 'its answer: ' + i;
        \\    seen.add(list); if (i % 3 === 0) kept.push([i, list]);
        \\  }
        \\  return 'ok';
        \\};
        \\globalThis.stand = () => { for (const [i, list] of kept) if (list.media !== media(i) || !list.matches) return 'a kept one: ' + i + ' ' + list.media; return 'ok'; };
        \\ask(window)
    );
    try fixture.expectOk("ask(window)");
    try fixture.expectOk("seen.clear(); stand()");
    try fixture.collect();
    try fixture.expectOk("stand()");
    try fixture.expectOk("ask(window)");
    // One text two ways, two texts one way, and texts that are no query.
    try fixture.expectOk(
        \\(() => {
        \\  const pairs = [['', ''], ['screen', 'screen'], [' SCREEN ', 'screen'], ['screen', 'screen'], ['(foo)', '(foo)'], ['not', 'not all'], ['all,,', 'all, not all, not all']];
        \\  for (let round = 0; round < 3; round++) for (const [text, media] of pairs) if (matchMedia(text).media !== media) return JSON.stringify([text, matchMedia(text).media]);
        \\  return 'ok';
        \\})()
    );
}

test "a list outlives the document it was asked of" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const frame = doc.body.appendChild(doc.createElement('iframe')), inner = frame.contentWindow;
        \\  globalThis.first = inner.matchMedia('(min-width: 0px)'); globalThis.second = inner.matchMedia('(min-width: 0px)');
        \\  frame.remove();
        \\  return first.media === '(min-width: 0px)' && second.media === first.media ? 'ok' : 'lost: ' + first.media;
        \\})()
    );
    try fixture.collect();
    try fixture.expectOk("first.media === '(min-width: 0px)' ? 'ok' : 'lost: ' + first.media");
    try fixture.expectOk("globalThis.first = undefined; 'ok'");
    try fixture.collect();
    try fixture.expectOk("second.media === '(min-width: 0px)' && matchMedia('(min-width: 0px)').matches ? 'ok' : 'lost: ' + second.media");
}

test "a list's two answers are read off it" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.list = matchMedia('(min-width:1px)'); globalThis.none = matchMedia('(min-width:1000000px)'); 'ok'");
    inline for (.{ "if (list.matches && !none.matches) k++;", "if (list.media === '(min-width: 1px)' && none.media === '(min-width: 1000000px)') k++;" }) |body| {
        errdefer std.debug.print("read: {s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        try fixture.expectOk(comptime bind621_page.loopOf(body));
        try testing.expectEqual(@as(i64, 200), try fixture.counter("direct_member_calls") - direct);
    }
}
