//! Where a line ends between two characters. The layout had two places beside a space - behind a hyphen, and before and behind an ideograph - so
//! a line of Japanese began with a full stop or a closing bracket, `word-break: keep-all` did nothing (GitHub #1209), and a text with dashes
//! between its words ran out of its box (GitHub #1208).
//!
//! The rows are in sel667_line_ends.js, which a browser runs as it stands; line_breaks.zig has the rules, and holds them to Unicode's own test file.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn ends() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_line_ends.js"));
    const answer = try page.evaluate("lineEnds()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
    // A box as wide as its letters to a 64th of a px holds them: five of 12.0024 px in 60 px, and not in 59.95 px. And a word that has no room on
    // a line of its own, under each value that lets it be taken apart (GitHub #1206).
    const tight = try page.evaluate(
        \\(() => { const p = document.createElement('p'); document.body.append(p); const word = 'a'.repeat(10), long = 'a'.repeat(12);
        \\  const lines = (text, style) => { p.textContent = text; p.style.cssText = 'font: 20px/20px "Courier New"; margin: 0; width: 60px; ' + style; return p.getBoundingClientRect().height / 20; };
        \\  return [lines(word, 'overflow-wrap: break-word'), lines(word, 'overflow-wrap: break-word; width: 59.95px'), lines(word, 'word-break: break-all'), lines(word, 'line-break: anywhere'),
        \\    lines(long, 'overflow-wrap: break-word'), lines(long, 'overflow-wrap: anywhere'), lines(long, 'word-break: break-word'), lines('aa ' + long, 'line-break: anywhere'), lines('aa ' + long, 'word-break: break-all')].join(' '); })()
    );
    defer testing.allocator.free(tight);
    try testing.expectEqualStrings("2 3 2 2 3 3 3 3 3", tight);
    // The smallest width of such a word is that of its widest letter, through its elements too; only `anywhere` has it so.
    const smallest = try page.evaluate(
        \\(() => { const p = document.createElement('p'); document.body.append(p); const wide = (html, style) => { p.innerHTML = html; p.style.cssText = 'font: 20px/20px "Courier New"; width: min-content; ' + style; return Math.round(p.getBoundingClientRect().width); };
        \\  return [wide('<b>aa</b>bb', 'overflow-wrap: anywhere'), wide('a<b style="padding: 0 5px">b</b>', 'overflow-wrap: anywhere'), wide('<b>aa</b>bb', 'overflow-wrap: break-word'), wide('<b style="overflow-wrap: anywhere">aa</b>bb', '')].join(' '); })()
    );
    defer testing.allocator.free(smallest);
    try testing.expectEqualStrings("12 22 48 24", smallest);
    // A page's text gets another language: its own, that of an element around it, or the one that the page says it is written in. And so does
    // what CSS writes there.
    const moved = try page.evaluate(
        \\(() => { const box = document.createElement('div'); box.style.cssText = 'font: 20px/20px Arial; width: 0; line-break: normal'; box.innerHTML = '<style>.k::before { content: "日〜日" }</style><p style="margin: 0"><b>日〜日</b></p><p style="margin: 0" class=k></p>'; document.body.append(box);
        \\  const [p, k] = box.querySelectorAll('p'), is = [], lines = () => is.push([p, k].map((e) => e.getBoundingClientRect().height / 20).join('/')); lines();
        \\  box.lang = 'ja'; lines(); box.lang = 'fr'; lines(); document.documentElement.lang = 'zh'; lines(); box.removeAttribute('lang'); lines(); document.documentElement.removeAttribute('lang'); lines();
        \\  const meta = document.createElement('meta'); meta.httpEquiv = 'content-language'; meta.content = 'ja'; document.head.append(meta); lines(); return is.join(' '); })()
    );
    defer testing.allocator.free(moved);
    try testing.expectEqualStrings("2/2 3/3 2/2 2/2 3/3 2/2 3/3", moved);
}

test "a line ends between two characters where CSS and Unicode have it" {
    try helpers.onFreshThread(ends);
}
