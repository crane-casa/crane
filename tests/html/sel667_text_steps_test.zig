//! An agent reads a page's text after each of its steps, and a page's source is written in lines: most of the characters of its texts are
//! the spaces and line breaks of the indentation, which CSS collapses. `innerText` looked at each of them by itself, some 25 instructions
//! for one that is dropped, and copied the text word by word. On three of eight saved public pages the read cost 2.2 to 2.5 times what
//! it does in Chrome, which keeps the collapsed text in its layout (GitHub #1147).
//!
//! The first test counts the steps in which a Debug build reads the texts of a page that is written as they are: a run of white space
//! is one, and so is the text of a line. The second holds the answer against a walk of the characters in script, for random texts in
//! random elements: white space of each kind, texts in other scripts, bidirectional controls, halves of a pair, and each `white-space`
//! and `text-transform`.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const html = @import("html");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const helpers = @import("edges_node_holders_helpers.zig");

/// Runs `source` as a function body, which throws or answers what is wrong; nothing is right.
fn check(page: helpers.Page, source: []const u8) !void {
    const script = try std.fmt.allocPrint(testing.allocator, "(() => {{ try {{\n{s}\nreturn 'ok'; }} catch (e) {{ return String(e && e.stack || e); }} }})()", .{source});
    defer testing.allocator.free(script);
    const answer = try page.evaluate(script);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

fn indentedPage() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try check(page,
        \\const line = '\n' + ' '.repeat(24), block = `<div>${line}<p>${line}the words of a line, one after another,<b> and more</b> of them${line}over two lines${line}</p>${line}</div>`;
        \\document.body.innerHTML = '<main>' + block.repeat(20) + `<h2 style="text-transform: uppercase">${line}${'A heading in capitals '.repeat(5)}</h2></main>`;
        \\const wanted = Array(20).fill('the words of a line, one after another, and more of them over two lines').join('\n\n') + '\n\n' + 'A HEADING IN CAPITALS '.repeat(5).trim();
        \\if (document.body.innerText !== wanted) return document.body.innerText;
    );
    const document = page.browser.current_context.?.document_instance.?;
    const body = (try interfaces.Document.get_body(document)) orelse return error.NoBody;
    // Read cold, then as the last read left it.
    for (0..2) |_| {
        var stats: html.inner_text.Stats = .{};
        var text = try html.inner_text.getTextCounting(body, &stats);
        defer text.deinit(body.ctx.allocator);
        // Seven texts a block, of white space and one piece each at the most, and two more pieces of white space.
        if (stats.steps > 20 * 16 + 10) std.debug.print("{d} characters were read in {d} steps\n", .{ text.asSlice().len, stats.steps });
        try testing.expect(stats.steps <= 20 * 16 + 10);
        try testing.expect(stats.steps >= 20);
    }
}

test "a text is read by its runs of white space and what is between two of them" {
    try helpers.onFreshThread(indentedPage);
}

const random_page =
    \\globalThis.random = (seed) => {
    \\  let state = seed; const next = (n) => { state = (Math.imul(state, 1103515245) + 12345) >>> 0; return (state >>> 8) % n; };
    \\  const marks = ['\u061c', '\u200e', '\u200f', '\u202a', '\u202e', '\u2066', '\u2069'];
    \\  const pieces = [() => ' '.repeat(next(40)), () => '\n' + ' '.repeat(next(30)), () => '\t', () => ' ', () => ' ', () => '\r', () => '\f', () => 'word', () => 'a', () => 'long-words-and-1234 numbers, too; ', () => 'i I',
    \\    () => 'b '.repeat(next(20)), () => '\u00e9t\u00e9', () => '\u4e2d\u6587 \u5b57', () => '\u201cquoted\u201d \u2013', () => '\ud55c\uad6d\uc5b4', () => '\ud83d\ude00', () => marks[next(7)], () => ' ' + marks[next(7)] + ' ', () => 'x\u00a0y'];
    \\  const text = () => { let s = ''; for (let i = next(9); i > 0; i--) s += pieces[next(pieces.length)](); return s; };
    \\  const root = document.createElement('div'); root.style.whiteSpace = ['normal', 'normal', 'normal', 'pre', 'pre-wrap', 'pre-line', 'nowrap'][next(7)];
    \\  const cased = next(3) ? 'none' : ['uppercase', 'lowercase'][next(2)]; root.style.textTransform = cased;
    \\  // Texts and inline elements, some of which are not seen: one line of text for collapsing.
    \\  const all = []; let at = root; for (let i = 1 + next(7); i > 0; i--) { const s = text(); let seen = true; if (next(3) === 0) { const e = document.createElement('b'); if (next(3) === 0) { e.style.visibility = 'hidden'; seen = false; } root.append(e); at = e; } else at = root; at.append(s); all.push([s, seen]); }
    \\  document.body.replaceChildren(root);
    \\  // CSS Text 4 4.3, character by character.
    \\  const mode = root.style.whiteSpace, collapses = mode === 'normal' || mode === 'nowrap' || mode === 'pre-line', isMark = (c) => marks.includes(c);
    \\  let out = '', space = -1, shown = true, start = true;
    \\  for (const [s, seen] of all) for (let c of (cased === 'uppercase' ? s.toUpperCase() : cased === 'lowercase' ? s.toLowerCase() : s)) {
    \\    if (isMark(c)) { if (seen) out += c; continue; }
    \\    if (c === '\r') c = ' ';
    \\    if (c === '\n' && !(mode === 'normal' || mode === 'nowrap')) { space = -1; if (seen) out += c; start = true; continue; }
    \\    if ((c === ' ' || c === '\t' || c === '\n') && collapses) { if (!start && space < 0) { space = out.length; shown = seen; } continue; }
    \\    if (space >= 0) { if (shown) out = out.slice(0, space) + ' ' + out.slice(space); space = -1; }
    \\    if (seen) out += c; start = false;
    \\  }
    \\  const got = root.innerText;
    \\  if (got !== out) { let k = 0; while (got[k] === out[k]) k++; return `${mode}, ${cased}, at ${k}: ${JSON.stringify(got.slice(Math.max(0, k - 12), k + 12))}, not ${JSON.stringify(out.slice(Math.max(0, k - 12), k + 12))} of ${JSON.stringify(all)}`; }
    \\  return '';
    \\};
;

fn randomTexts() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(random_page);
    try check(page, "for (let seed = 1; seed <= 600; seed++) { const bad = random(seed * 7919); if (bad) return 'text ' + seed + ', ' + bad; }");
}

test "random texts have the characters that CSS leaves of them, in each white-space and case" {
    try helpers.onFreshThread(randomTexts);
}
