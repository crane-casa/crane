//! One step of the caret goes over one letter, however many characters it is made of (GitHub #2088).
//! Chrome 160 and Firefox 162 go over each of these in one step, Safari 27.3 over all but Thai's.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn steps() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const got = try page.evaluate(
        \\(() => {
        \\  const wrong = [], selection = getSelection(), p = document.body.appendChild(document.createElement('p'));
        \\  for (const [script, letter] of Object.entries({
        \\    Tamil: '\u0BA8\u0BBF', Telugu: '\u0C15\u0C3F', Kannada: '\u0C95\u0CC0', Malayalam: '\u0D15\u0D3F', Gujarati: '\u0A95\u0ABF', Khmer: '\u1780\u17B6',
        \\    Myanmar: '\u1000\u1031', Thai: '\u0E01\u0E33', 'a conjunct of Devanagari': '\u0915\u094D\u0937', Devanagari: '\u0915\u093F', Latin: 'e\u0301',
        \\    'a person with a skin and a calling': '\u{1F468}\u{1F3FD}\u200D\u{1F680}', 'a flag': '\u{1F1EB}\u{1F1F7}', Korean: '\u1112\u1161\u11AB' })) {
        \\    p.textContent = letter + 'x' + letter + letter;
        \\    const text = p.firstChild, at = [];
        \\    selection.collapse(text, 0);
        \\    for (let i = 0; i < 4; i++) { selection.modify('move', 'forward', 'character'); at.push(selection.focusOffset); }
        \\    for (let i = 0; i < 4; i++) { selection.modify('move', 'backward', 'character'); at.push(selection.focusOffset); }
        \\    const n = letter.length, want = [n, n + 1, 2 * n + 1, 3 * n + 1, 2 * n + 1, n + 1, n, 0];
        \\    if (at.join() != want.join()) wrong.push(`${script}: ${at}, and not ${want}`);
        \\  }
        \\  return wrong.join('\n');
        \\})()
    );
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("", got);
}

test "one step of the caret goes over one letter of each script" {
    try helpers.onFreshThread(steps);
}
