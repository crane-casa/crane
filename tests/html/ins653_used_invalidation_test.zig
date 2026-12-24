//! Lane ins653 (GitHub #653): once a style of a page was read, each change of an attribute or a child asks which styles it
//! can make stale (dom.style invalidation.zig). Names and values have numbers: a change of a name and a value that no
//! selector of the page's sheets mentions is over after a look by them, and one that is mentioned is found by them too. So
//! no text is compared and none is hashed, whatever the element's name, however deep it is.
//!
//! That what the numbers answer is what the texts answered, every change of a Debug build checks
//! (invalidation.zig, `audits`), and tests/html/stylerecalc1_forced_read_test.zig that the styles are exact.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const runtime = @import("runtime");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const TextQuestions = dom.style.invalidation.TextQuestions;

/// A page whose styles were read, with rules of each relation, and an element ten levels down.
const used =
    \\doc.head.appendChild(doc.createElement('style')).textContent = '.on { color: rgb(1, 0, 0) } .open .leaf { color: rgb(2, 0, 0) } .on + b { color: rgb(3, 0, 0) } #main > .leaf { color: rgb(4, 0, 0) } [data-state] > .leaf { margin-left: 5px } li:first-child { color: rgb(6, 0, 0) } [title] { margin-top: 1px }';
    \\let at = doc.body.appendChild(doc.createElement('main'));
    \\for (let i = 0; i < 9; i++) at = at.appendChild(doc.createElement(i % 3 ? 'div' : 'section'));
    \\globalThis.deep = at; globalThis.leaf = at.appendChild(doc.createElement('i')); leaf.className = 'leaf'; globalThis.next = at.appendChild(doc.createElement('b'));
    \\globalThis.words = next.appendChild(doc.createTextNode('words')); globalThis.item = doc.createElement('li'); globalThis.color = (e) => getComputedStyle(e).color;
    \\color(el) === 'rgb(0, 0, 0)' && color(leaf) === 'rgb(0, 0, 0)' && color(next) === 'rgb(0, 0, 0)' ? 'ok' : 'styled at first'
;

/// A change of names and values no sheet mentions, run 100 times.
const unmentioned = [_][]const u8{
    "deep.setAttribute('data-x', i & 1 ? 'aa' : 'bb'); k++;",
    "deep.id = i & 1 ? 'aa' : 'bb'; k++;",
    "deep.className = i & 1 ? 'a b' : 'b c'; k++;",
    "deep.classList.toggle('active'); k++;",
    "deep.setAttribute('role', 'list'); deep.removeAttribute('role'); k++;",
    "deep.setAttribute('aria-label', 'x' + i); k++;",
    // Of an element that is a custom element's name, and in an observer's sight: the generic callback's.
    "deep.setAttribute(new String('data-y'), 'y' + i); k++;",
    // Children and texts.
    "deep.appendChild(item); item.remove(); if (!item.parentNode) k++;",
    "deep.insertBefore(item, leaf); deep.removeChild(item); k++;",
    "words.data = 'w' + i; k++;",
    "next.textContent = 'w' + i; k++;",
};

/// Changes to a value that the page has not had: each may be asked once whether a rule names it. (Which names the rules of a
/// page give to their own elements is kept as a filter, not as numbers: a page's sheets name thousands of classes.)
const new_values = [_][]const u8{
    "deep.id = 'row-' + i; k++;",
    "deep.className = 'row-' + i; k++;",
};

/// New values of an element that has no style yet, which none of them can make another: a page builds its elements so.
const unstyled = [_][]const u8{
    "const e = doc.createElement('p'); deep.append(e); e.className = 'new-' + i; e.id = 'id-' + i; e.dataset.row = 'r' + i; e.remove(); k++;",
    "leaf.append(doc.createElement('u')); leaf.lastChild.classList.add('on', 'new-' + i); leaf.lastChild.setAttribute('role', 'row-' + i); leaf.lastChild.remove(); k++;",
};

/// A change that is mentioned, and what the page reads of it then. Each ends, at an odd `i`, with the page as it was.
const mentioned = [_][]const u8{
    "el.className = i & 1 ? 'off' : 'on'; if (color(el) === (i & 1 ? 'rgb(0, 0, 0)' : 'rgb(1, 0, 0)')) k++;",
    "deep.className = i & 1 ? 'x' : 'x open'; if (color(leaf) === (i & 1 ? 'rgb(0, 0, 0)' : 'rgb(2, 0, 0)')) k++;",
    "leaf.className = i & 1 ? 'leaf' : 'leaf on'; if (color(next) === (i & 1 ? 'rgb(0, 0, 0)' : 'rgb(3, 0, 0)')) k++;",
    "deep.id = i & 1 ? 'other' : 'main'; if (color(leaf) === (i & 1 ? 'rgb(0, 0, 0)' : 'rgb(4, 0, 0)')) k++;",
    "if (i & 1) deep.removeAttribute('data-state'); else deep.setAttribute('data-state', ''); if (getComputedStyle(leaf).marginLeft === (i & 1 ? '0px' : '5px')) k++;",
    "deep.insertBefore(item, leaf); if (color(item) === 'rgb(6, 0, 0)') k++; item.remove();",
    "el.title = 't' + i; if (getComputedStyle(el).marginTop === '1px') k++; el.removeAttribute('title');",
};

fn textsAsked(fixture: *Fixture, comptime source: []const u8) !u64 {
    const scope = runtime.BrowserScope.ofInstance(fixture.browser.current_context.?.document_instance.?);
    const before = TextQuestions.read(scope);
    try fixture.expectOk(comptime loopOf(source));
    return TextQuestions.read(scope) - before;
}

test "in a page whose styles were read, a change asks of no name and no value as text" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(used);
    var failed = false;
    inline for (unmentioned ++ mentioned ++ unstyled ++ new_values, 0..) |source, i| {
        // A hundred new values, and the one that they replace.
        const most = if (i < unmentioned.len + mentioned.len + unstyled.len) 0 else 101;
        // The first change after the sheets were read makes what the numbers are looked up in.
        _ = try textsAsked(&fixture, source);
        const count = try textsAsked(&fixture, source);
        if (count > most) std.debug.print("{d} questions by text in 100 changes: {s}\n", .{ count, source });
        failed = failed or count > most;
    }
    try testing.expect(!failed);
}
