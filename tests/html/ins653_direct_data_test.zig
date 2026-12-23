//! Lane ins653 (GitHub #653): the data of a Text or a Comment, written whole - `data = ..`, `nodeValue = ..`,
//! `textContent = ..` - is written by the binding's direct path (engines/v8 direct_members.zig; the list is codegen's) where
//! nobody is told: no observer of the node's data, no range in it, no step of its parent's kind. It is what a framework
//! does to a page that is there: React sets `nodeValue`, lit, Preact and Solid `data`.
//!
//! The direct path only leaves work out, so the first test counts that it engaged, once a write and outside the
//! DOM-algorithm bracket, in a page that somebody has used too; the second that it did not where somebody is to be told,
//! and that he was. The mixed changes of ins653_direct_tree_test.zig compare the rest. Reads of the same members are direct
//! too, for as long as the text is not a very long one.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const start =
    \\globalThis.note = el.appendChild(doc.createComment('note')); globalThis.loner = doc.createTextNode('loner');
    \\'ok'
;

/// Statements with one write, and what the page reads of it. `text` is the span's.
const direct = [_][]const u8{
    "const v = i & 1 ? 'aa' : 'bb'; text.data = v; if (text.data === v && text.length === 2 && span.textContent === v) k++;",
    "const v = 'row ' + i; text.nodeValue = v; if (text.nodeValue === v && span.firstChild === text) k++;",
    "text.textContent = 'c' + i; if (text.textContent === 'c' + i && el.textContent.startsWith('c' + i)) k++;",
    "note.data = 'n' + i; if (note.nodeValue === 'n' + i && el.textContent.indexOf('n' + i) < 0) k++;",
    "loner.data = 'l' + i; if (loner.data === 'l' + i && !loner.isConnected) k++;",
    "text.data = 'a text of more than thirty-two bytes, number ' + i; if (text.data.endsWith(', number ' + i)) k++;",
    "text.data = '\\u00e9t\\u00e9 \\ud83d\\ude00 ' + i; if (text.data === '\\u00e9t\\u00e9 \\ud83d\\ude00 ' + i && text.length === 7 + String(i).length) k++;",
    "text.data = ''; if (text.data === '' && text.length === 0 && span.childNodes.length === 1) k++;",
    "text.data = 'same'; if (text.data === 'same') k++;",
    // A title's, whose step reads the text and tells a DevTools client's targets of it.
    "doc.querySelector('title').firstChild.data = 'title ' + i; if (doc.title === 'title ' + i) k++;",
};

/// What a page has that somebody has used, and what a document has somewhere else.
const used =
    \\const beside = doc.body.appendChild(doc.createElement('section')); beside.innerHTML = '<p>range</p><p>observed</p>';
    \\globalThis.range = doc.createRange(); range.selectNodeContents(beside.firstChild);
    \\globalThis.watch = new MutationObserver(() => {}); watch.observe(beside.lastChild, { characterData: true, subtree: true }); watch.observe(doc.body, { childList: true, subtree: true });
    \\const field = doc.body.appendChild(doc.createElement('p')); field.tabIndex = 0; field.focus();
    \\getComputedStyle(span).color; watch.takeRecords(); 'ok'
;

fn expectDirect(fixture: *Fixture) !void {
    var failed = false;
    inline for (direct) |statement| {
        const before = try fixture.counter("direct_writes");
        try fixture.expectOk(comptime loopOf(statement));
        const made = try fixture.counter("direct_writes") - before;
        if (made != 100) {
            std.debug.print("{d} direct writes of 100: {s}\n", .{ made, statement });
            failed = true;
        }
    }
    try testing.expect(!failed);
}

test "a text's data that nobody is told of is written by the direct path, once a write, in a page that was used too" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(start);
    try expectDirect(&fixture);
    try fixture.expectOk(used);
    try expectDirect(&fixture);
    try fixture.expectOk("watch.takeRecords().length === 0 && range.endOffset === 1 ? 'ok' : 'told'");
    const entries = try fixture.bindingEntries();
    try fixture.expectOk(comptime loopOf("text.data = 'x' + i; note.nodeValue = 'y'; if (text.data === 'x' + i && note.data === 'y') k++;"));
    try testing.expectEqual(entries, try fixture.bindingEntries());
}

/// A write the generic callback makes, and what the page sees of it: run once, then 100 times.
const Generic = struct { setup: []const u8 = "", change: []const u8 };

/// In one page.
const generic = [_]Generic{
    // The value, which is no String.
    .{ .change = "text.data = null; if (text.data === '') k++;" },
    .{ .change = "text.data = undefined; if (text.data === 'undefined') k++;" },
    .{ .change = "text.nodeValue = null; if (text.data === '') k++;" },
    .{ .change = "text.data = BigInt(i); if (text.data === String(i)) k++;" },
    .{ .change = "let ran = 0; text.data = { toString() { ran++; return 'made'; } }; if (ran === 1 && text.data === 'made') k++;" },
    // A node with no data, and one whose data says more.
    .{ .change = "el.nodeValue = 'x'; if (el.nodeValue === null && span.parentNode === el) k++;" },
    .{ .setup = "globalThis.attr = doc.createAttribute('a');", .change = "attr.nodeValue = 'v' + i; if (attr.value === 'v' + i) k++;" },
    .{ .setup = "globalThis.pi = doc.createProcessingInstruction('xml-stylesheet', 'a=\"b\"');", .change = "pi.data = 'c=\"d' + i + '\"'; if (pi.data === 'c=\"d' + i + '\"') k++;" },
    .{ .change = "try { Object.getOwnPropertyDescriptor(CharacterData.prototype, 'data').set.call(el, 'x'); } catch (e) { if (e instanceof TypeError) k++; }" },
    // A step of its parent's kind.
    .{ .setup = "globalThis.style = doc.head.appendChild(doc.createElement('style')); style.append('b {}');", .change = "style.firstChild.data = '#a { margin-left: ' + i + 'px }'; if (getComputedStyle(el).marginLeft === i + 'px') k++;" },
    .{ .setup = "globalThis.area = doc.createElement('textarea'); area.append('t');", .change = "area.firstChild.data = 't' + i; if (area.value === 't' + i) k++;" },
    // A range that starts or ends in it (the document keeps the fact, and is asked where they are).
    .{ .setup = "globalThis.range = doc.createRange(); text.data = 'text';", .change = "text.data = 'text'; range.setStart(text, 1); range.setEnd(text, 3); text.data = 'other'; if (range.startContainer === text && range.startOffset === 0 && range.endOffset === 0) k++; range.selectNode(note);" },
};

/// Each in a page of its own.
const generic_documents = [_]Generic{
    .{
        .setup = "globalThis.watch = new MutationObserver(() => {}); watch.observe(text, { characterData: true, characterDataOldValue: true });",
        .change = "const was = text.data; text.data = 'd' + i; const [r] = watch.takeRecords(); if (r.target === text && r.type === 'characterData' && r.oldValue === was) k++;",
    },
    .{
        .setup = "globalThis.watch = new MutationObserver(() => {}); watch.observe(doc.body, { characterData: true, subtree: true });",
        .change = "text.nodeValue = 'd' + i; const [r] = watch.takeRecords(); if (r.target === text && r.oldValue === null) k++;",
    },
    .{
        .setup = "globalThis.selection = getSelection();",
        .change = "selection.setBaseAndExtent(text, 0, text, 1); text.data = 'd' + i; if (selection.anchorNode === text && selection.focusOffset === 0) k++;",
    },
};

fn isGeneric(fixture: *Fixture, comptime case: Generic) !bool {
    if (case.setup.len != 0) try fixture.expectOk(comptime case.setup ++ " 'ok'");
    const before = try fixture.counter("direct_writes");
    fixture.expectOk(comptime loopOf(case.change)) catch |err| {
        std.debug.print("{s}: {s}\n", .{ @errorName(err), case.change });
        return false;
    };
    const made = try fixture.counter("direct_writes") - before;
    // The one that says 'text' again before each write that a range is in, is direct by then.
    const others: i64 = if (std.mem.startsWith(u8, case.change, "text.data = 'text';")) 100 else 0;
    if (made != others) std.debug.print("{d} direct writes: {s}\n", .{ made, case.change });
    return made == others;
}

test "a write that somebody is told of, or whose value is no String, is the generic callback's" {
    if (!counts) return error.SkipZigTest;
    var failed = false;
    {
        var fixture = try Fixture.start();
        defer fixture.stop();
        try fixture.expectOk(start);
        inline for (generic) |case| failed = !try isGeneric(&fixture, case) or failed;
    }
    inline for (generic_documents) |case| {
        var fixture = try Fixture.start();
        defer fixture.stop();
        failed = !try isGeneric(&fixture, case) or failed;
    }
    try testing.expect(!failed);
}

test "a text's data is read by the direct path, a very long one by the getter" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(start);
    inline for (.{ "if (text.data === 'one') k++;", "if (text.nodeValue === 'one') k++;", "if (note.data === 'note') k++;", "if (note.nodeValue === 'note') k++;", "if (el.nodeValue === null) k++;", "if (doc.nodeValue === null) k++;" }) |read| {
        const before = try fixture.counter("direct_member_calls");
        try fixture.expectOk(comptime loopOf(read));
        errdefer std.debug.print("{s}\n", .{read});
        try testing.expectEqual(before + 100, try fixture.counter("direct_member_calls"));
    }
    try fixture.expectOk("text.data = 'x'.repeat(1 << 20); text.data.length === 1 << 20 && text.nodeValue.length === 1 << 20 ? 'ok' : 'short'");
}
