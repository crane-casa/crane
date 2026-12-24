//! What the user typed, deleted, cut, pasted or stepped in a field is undone and done again (GitHub
//! #1034): by Control+Z, Control+Shift+Z and Control+Y, and by execCommand().
//!
//! The history is the browser's own. Chrome has one for the whole document, whose last edit is undone
//! wherever the focus is, and Firefox one for each field, which ends when a script writes another
//! value. The rows are Chrome 160's where no script writes, and Firefox 162's where one does: Chrome
//! then goes on to tell the page of a `historyUndo` that changes nothing, and does what was typed again
//! into the text of the script (wpt-results/lanes/str652/fields-evidence/fieldundo.txt).

const std = @import("std");
const testing = std.testing;
const builtin = @import("builtin");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

const script =
    \\document.body.innerHTML = '<form id=form><input id=text><textarea id=area></textarea><input id=number type=number></form><div id=host contenteditable>host</div><button id=away>away</button>';
    \\globalThis.log = [];
    \\for (const kind of ['beforeinput', 'input', 'change']) document.addEventListener(kind, e => { if (kind === 'change' || /^history/.test(e.inputType)) log.push(kind === 'change' ? 'change ' + e.target.id : kind[0] + ' ' + e.inputType.slice(7) + ' ' + e.target.id + (e.data === null ? '' : ' with data')); });
    \\globalThis.can = () => (document.queryCommandEnabled('undo') ? 'u' : '') + (document.queryCommandEnabled('redo') ? 'r' : '');
    \\globalThis.of = field => field.value + (field.selectionStart === null ? '' : ' ' + field.selectionStart + '-' + field.selectionEnd);
    \\globalThis.said = field => of(field) + ' (' + can() + ')' + log.splice(0).map(line => ' [' + line + ']').join('');
;

const Act = union(enum) {
    /// The keys of a text, one by one.
    types: []const u8,
    key: []const u8,
    /// Backspace by the word; cut and paste.
    word,
    cut,
    paste,
    undo,
    redo,
    /// Control+Y.
    redo_y,
    js: []const u8,
};

/// An act, and what `said()` says of the row's field after it; null where that is not asked.
const Step = struct { Act, ?[]const u8 };
const Row = struct { name: []const u8, field: []const u8 = "text", steps: []const Step };

fn press(page: helpers.Page, act: Act) !void {
    var keyboard: user_input.Keyboard = .{};
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    const mac = builtin.os.tag == .macos;
    const command: user_input.Modifiers = if (mac) .{ .meta = true } else .{ .ctrl = true };
    var with_shift = command;
    with_shift.shift = true;
    const key: []const u8, const modifiers: user_input.Modifiers = switch (act) {
        .types => |text| {
            for (0..text.len) |i| {
                const one: user_input.Key = .{ .key = text[i .. i + 1], .code = text[i .. i + 1], .text = text[i .. i + 1] };
                user_input.keyDown(&keyboard, document, one, .{});
                user_input.keyUp(&keyboard, document, one, .{});
            }
            return;
        },
        .key => |name| .{ name, .{} },
        .word => .{ "Backspace", if (mac) .{ .alt = true } else .{ .ctrl = true } },
        .cut => .{ "x", command },
        .paste => .{ "v", command },
        .undo => .{ "z", command },
        .redo => .{ "z", with_shift },
        .redo_y => if (mac) .{ "z", with_shift } else .{ "y", command },
        .js => |source| return page.run(source),
    };
    const pressed: user_input.Key = .{ .key = key, .code = key };
    user_input.keyDown(&keyboard, document, pressed, modifiers);
    user_input.keyUp(&keyboard, document, pressed, modifiers);
}

fn expectRows(rows: []const Row) !void {
    for (rows) |row| {
        errdefer std.debug.print("{s}\n", .{row.name});
        const page = try helpers.Page.open();
        defer page.close();
        try page.run(script);
        const question = try std.fmt.allocPrint(testing.allocator, "said({s})", .{row.field});
        defer testing.allocator.free(question);
        for (row.steps, 0..) |step, i| {
            errdefer std.debug.print("  step {d}, {t}\n", .{ i, step[0] });
            try press(page, step[0]);
            const expected = step[1] orelse {
                try page.run("log.length = 0");
                continue;
            };
            const got = try page.evaluate(question);
            defer testing.allocator.free(got);
            try testing.expectEqualStrings(expected, got);
        }
    }
}

const focus: Step = .{ .{ .js = "text.focus()" }, null };
const undone = " [b Undo text] [i Undo text]";
const redone = " [b Redo text] [i Redo text]";

const typed = [_]Row{
    .{ .name = "a run of typing is one step, and a deletion begins another", .steps = &.{
        focus,
        .{ .{ .types = "abc" }, "abc 3-3 (u)" },
        .{ .{ .key = "Backspace" }, "ab 2-2 (u)" },
        .{ .{ .types = "de" }, "abde 4-4 (u)" },
        .{ .undo, "abc 3-3 (ur)" ++ undone },
        .{ .undo, " 0-0 (r)" ++ undone },
        .{ .undo, " 0-0 (r)" },
        .{ .redo, "abc 3-3 (ur)" ++ redone },
        .{ .redo_y, "abde 4-4 (u)" ++ redone },
        .{ .redo, "abde 4-4 (u)" },
    } },
    .{ .name = "the caret goes elsewhere", .steps = &.{
        focus,
        .{ .{ .types = "ab" }, null },
        .{ .{ .key = "ArrowLeft" }, "ab 1-1 (u)" },
        .{ .{ .types = "c" }, "acb 2-2 (u)" },
        .{ .undo, "ab 1-1 (ur)" ++ undone },
        .{ .undo, " 0-0 (r)" ++ undone },
        .{ .redo, "ab 2-2 (ur)" ++ redone },
        .{ .redo, "acb 2-2 (u)" ++ redone },
    } },
    .{ .name = "a selection is typed over", .steps = &.{
        focus,
        .{ .{ .types = "hello" }, null },
        .{ .{ .js = "text.setSelectionRange(1, 3)" }, null },
        .{ .{ .types = "XY" }, "hXYlo 3-3 (u)" },
        .{ .undo, "hello 1-3 (ur)" ++ undone },
        .{ .undo, " 0-0 (r)" ++ undone },
        .{ .redo, "hello 5-5 (ur)" ++ redone },
        .{ .redo, "hXYlo 3-3 (u)" ++ redone },
    } },
    .{ .name = "characters that take two places", .steps = &.{
        .{ .{ .js = "text.value = 'a\\u{1F600}b'; text.focus(); text.setSelectionRange(3, 3)" }, null },
        .{ .{ .key = "Backspace" }, "ab 1-1 (u)" },
        .{ .{ .types = "c" }, "acb 2-2 (u)" },
        .{ .undo, "a\u{1F600}b 3-3 (r)" ++ undone },
        .{ .redo, "acb 2-2 (u)" ++ redone },
    } },
    .{ .name = "Backspace and Delete are one run", .steps = &.{
        .{ .{ .js = "text.value = 'hello'; text.focus(); text.setSelectionRange(3, 3)" }, null },
        .{ .{ .key = "Backspace" }, null },
        .{ .{ .key = "Backspace" }, null },
        .{ .{ .key = "Delete" }, "ho 1-1 (u)" },
        .{ .undo, "hello 3-3 (r)" ++ undone },
        .{ .redo, "ho 1-1 (u)" ++ redone },
    } },
    .{ .name = "a word", .steps = &.{
        .{ .{ .js = "text.value = 'hello world'; text.focus(); text.setSelectionRange(11, 11)" }, null },
        .{ .word, "hello  6-6 (u)" },
        .{ .undo, "hello world 11-11 (r)" ++ undone },
        .{ .redo, "hello  6-6 (u)" ++ redone },
    } },
    .{ .name = "cut and paste", .steps = &.{
        .{ .{ .js = "text.value = 'hello'; text.focus(); text.setSelectionRange(1, 3)" }, null },
        .{ .cut, "hlo 1-1 (u)" },
        .{ .paste, "hello 3-3 (u)" },
        .{ .undo, "hlo 1-1 (ur)" ++ undone },
        .{ .undo, "hello 1-3 (r)" ++ undone },
        .{ .redo, "hlo 1-1 (ur)" ++ redone },
        .{ .redo, "hello 3-3 (u)" ++ redone },
    } },
    .{ .name = "what is typed after an undo ends what could be done again", .steps = &.{
        focus,
        .{ .{ .types = "ab" }, null },
        .{ .undo, " 0-0 (r)" ++ undone },
        .{ .{ .types = "c" }, "c 1-1 (u)" },
        .{ .redo, "c 1-1 (u)" },
        .{ .undo, " 0-0 (r)" ++ undone },
    } },
    .{ .name = "the focus goes and comes", .steps = &.{
        focus,
        .{ .{ .types = "ab" }, null },
        .{ .{ .js = "away.focus(); text.focus()" }, null },
        .{ .{ .types = "cd" }, "abcd 4-4 (u)" },
        .{ .undo, "ab 2-2 (ur)" ++ undone },
        .{ .undo, " 0-0 (r)" ++ undone },
    } },
    .{ .name = "the lines of a text area", .field = "area", .steps = &.{
        .{ .{ .js = "area.focus()" }, null },
        .{ .{ .types = "ab" }, null },
        .{ .{ .key = "Enter" }, null },
        .{ .{ .types = "cd" }, "ab\ncd 5-5 (u)" },
        .{ .undo, " 0-0 (r) [b Undo area] [i Undo area]" },
        .{ .redo, "ab\ncd 5-5 (u) [b Redo area] [i Redo area]" },
    } },
    // Chrome undoes nothing after a step of the arrows; this is Firefox's.
    .{ .name = "a number that was stepped", .field = "number", .steps = &.{
        .{ .{ .js = "number.focus()" }, null },
        .{ .{ .types = "12" }, "12 (u)" },
        .{ .{ .key = "ArrowUp" }, "13 (u) [change number]" },
        .{ .undo, "12 (ur) [b Undo number] [i Undo number]" },
        .{ .undo, " (r) [b Undo number] [i Undo number]" },
        .{ .redo, "12 (ur) [b Redo number] [i Redo number]" },
        .{ .redo, "13 (u) [b Redo number] [i Redo number]" },
    } },
};

test "what the user typed, deleted, cut and pasted in a field is undone and done again, with its events and the caret where it was" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            try expectRows(&typed);
        }
    }.run);
}

const written = [_]Row{
    .{ .name = "another value ends the history", .steps = &.{
        focus,
        .{ .{ .types = "abc" }, null },
        .{ .{ .js = "text.value = 'set'" }, "set 3-3 ()" },
        .{ .undo, "set 3-3 ()" },
        .{ .{ .types = "de" }, "setde 5-5 (u)" },
        .{ .undo, "set 3-3 (r)" ++ undone },
        .{ .undo, "set 3-3 (r)" },
        .{ .redo, "setde 5-5 (u)" ++ redone },
        .{ .redo, "setde 5-5 (u)" },
    } },
    .{ .name = "and what was undone is not done again into it", .steps = &.{
        focus,
        .{ .{ .types = "abc" }, null },
        .{ .undo, null },
        .{ .{ .js = "text.value = 'set'" }, "set 3-3 ()" },
        .{ .redo, "set 3-3 ()" },
    } },
    .{ .name = "the value that it has does not", .steps = &.{
        .{ .{ .js = "text.oninput = () => text.value = text.value; text.focus()" }, null },
        .{ .{ .types = "abc" }, "abc 3-3 (u)" },
        .{ .undo, " 0-0 (r)" ++ undone },
        .{ .redo, "abc 3-3 (u)" ++ redone },
    } },
    .{ .name = "a listener that writes as the user types", .steps = &.{
        .{ .{ .js = "text.oninput = () => text.value = text.value.toUpperCase(); text.focus()" }, null },
        .{ .{ .types = "abc" }, "ABC 3-3 ()" },
        .{ .undo, "ABC 3-3 ()" },
    } },
    .{ .name = "setRangeText", .steps = &.{
        focus,
        .{ .{ .types = "abc" }, null },
        .{ .{ .js = "text.setRangeText('X', 1, 2)" }, "aXc 3-3 ()" },
        .{ .undo, "aXc 3-3 ()" },
    } },
    .{ .name = "a form that is reset", .steps = &.{
        focus,
        .{ .{ .types = "abc" }, null },
        .{ .{ .js = "form.reset()" }, " 0-0 ()" },
        .{ .undo, " 0-0 ()" },
    } },
};

test "a value that a script writes ends the history of a field" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            try expectRows(&written);
        }
    }.run);
}

const one_document = [_]Row{
    .{ .name = "two fields", .steps = &.{
        focus,
        .{ .{ .types = "ab" }, null },
        .{ .{ .js = "area.focus()" }, null },
        .{ .{ .types = "cd" }, null },
        .{ .undo, "ab 2-2 (ur) [b Undo area] [i Undo area]" },
        .{ .undo, " 0-0 (r)" ++ undone },
        .{ .{ .js = "log.push(document.activeElement.id)" }, " 0-0 (r) [text]" },
        .{ .redo, "ab 2-2 (ur)" ++ redone },
        .{ .redo, "ab 2-2 (u) [b Redo area] [i Redo area]" },
        .{ .{ .js = "log.push(document.activeElement.id + ' ' + of(area))" }, "ab 2-2 (u) [area cd 2-2]" },
    } },
    .{ .name = "a script writes to one of them", .steps = &.{
        focus,
        .{ .{ .types = "ab" }, null },
        .{ .{ .js = "area.focus()" }, null },
        .{ .{ .types = "cd" }, null },
        .{ .{ .js = "area.value = ''" }, "ab 2-2 (u)" },
        .{ .undo, " 0-0 (r)" ++ undone },
    } },
    .{ .name = "a field and an editing host", .steps = &.{
        .{ .{ .js = "host.focus(); getSelection().collapse(host, 0)" }, null },
        .{ .{ .types = "ab" }, null },
        focus,
        .{ .{ .types = "cd" }, "cd 2-2 (u)" },
        .{ .undo, " 0-0 (ur)" ++ undone },
        .{ .undo, " 0-0 (r) [b Undo host] [i Undo host]" },
        .{ .{ .js = "log.push(host.textContent)" }, " 0-0 (r) [host]" },
    } },
    .{ .name = "a field that left the page", .steps = &.{
        .{ .{ .js = "area.focus()" }, null },
        .{ .{ .types = "cd" }, null },
        focus,
        .{ .{ .types = "ab" }, null },
        .{ .{ .js = "globalThis.gone = text; text.remove(); globalThis.text = gone; area.focus()" }, "ab 2-2 (u)" },
        .{ .undo, "ab 2-2 (r) [b Undo area] [i Undo area]" },
    } },
};

test "the edits of a page's fields and editing hosts are one history, and an undo takes the focus along" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            try expectRows(&one_document);
        }
    }.run);
}

const may = [_]Row{
    .{ .name = "the page cancels it", .steps = &.{
        .{ .{ .js = "text.focus(); globalThis.no = e => /^history/.test(e.inputType) && e.preventDefault(); text.addEventListener('beforeinput', no)" }, null },
        .{ .{ .types = "ab" }, null },
        .{ .undo, "ab 2-2 (u) [b Undo text]" },
        .{ .{ .js = "text.removeEventListener('beforeinput', no)" }, null },
        .{ .undo, " 0-0 (r)" ++ undone },
    } },
    .{ .name = "the page writes while it hears of it", .steps = &.{
        .{ .{ .js = "text.focus(); text.addEventListener('beforeinput', e => { if (/^history/.test(e.inputType)) text.value = 'mine'; })" }, null },
        .{ .{ .types = "ab" }, null },
        .{ .undo, "mine 4-4 () [b Undo text]" },
    } },
    .{ .name = "nobody may write to it", .steps = &.{
        focus,
        .{ .{ .types = "ab" }, null },
        .{ .{ .js = "text.readOnly = true" }, "ab 2-2 ()" },
        .{ .undo, "ab 2-2 ()" },
        .{ .{ .js = "text.readOnly = false" }, "ab 2-2 (u)" },
        .{ .undo, " 0-0 (r)" ++ undone },
    } },
    .{ .name = "the commands say input alone, and leave the focus where it is", .steps = &.{
        focus,
        .{ .{ .types = "ab" }, null },
        .{ .{ .js = "log.push(document.execCommand('undo'))" }, " 0-0 (r) [i Undo text] [true]" },
        .{ .{ .js = "log.push(document.execCommand('redo'))" }, "ab 2-2 (u) [i Redo text] [true]" },
        .{ .{ .js = "away.focus(); log.push(document.execCommand('undo'), document.activeElement.id)" }, " 0-0 (r) [change text] [i Undo text] [true] [away]" },
        .{ .{ .js = "log.push(document.execCommand('undo'))" }, " 0-0 (r) [false]" },
    } },
    .{ .name = "what a command inserts goes on with what was typed", .steps = &.{
        focus,
        .{ .{ .types = "a" }, null },
        .{ .{ .js = "document.execCommand('insertText', false, 'xyz')" }, null },
        .{ .{ .types = "b" }, "axyzb 5-5 (u)" },
        .{ .undo, " 0-0 (r)" ++ undone },
        .{ .redo, "axyzb 5-5 (u)" ++ redone },
    } },
    .{ .name = "a change is what is left when the focus goes", .steps = &.{
        focus,
        .{ .{ .types = "ab" }, null },
        .{ .undo, null },
        .{ .{ .js = "away.focus()" }, " 0-0 (r)" },
        focus,
        .{ .{ .types = "cd" }, null },
        .{ .{ .js = "away.focus()" }, "cd 2-2 (u) [change text]" },
        focus,
        .{ .undo, " 0-0 (r)" ++ undone },
        .{ .{ .js = "away.focus()" }, " 0-0 (r) [change text]" },
    } },
};

test "an undo in a field is an edit that the page hears of, and the commands do the same" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            try expectRows(&may);
        }
    }.run);
}
