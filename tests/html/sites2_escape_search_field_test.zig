//! Escape empties a search field (GitHub #2384). No standard says so, and Chrome 160, Firefox 162 and Safari 27.3 all do it, where the page lets the keydown be, the
//! user may edit the field and there is something in it: before Escape is asked to close a dialog or a popover that the field is in. What they tell the page is not
//! the same (docs/deviations.md); here it is an edit as every other.
const std = @import("std");
const testing = std.testing;
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

const script =
    \\document.body.innerHTML = `<input id=other><input id=text><input id=search type=search><input id=given type=search value=given><input id=fixed type=search value=given readonly>
    \\  <input id=held type=search value=held><input id=kept type=search value=kept><dialog id=box><input id=inner type=search></dialog><div id=pop popover><input id=popped type=search></div>`;
    \\globalThis.log = [];
    \\for (const kind of ['keydown', 'beforeinput', 'input', 'change', 'cancel', 'close', 'keyup']) addEventListener(kind, (e) => log.push(kind + (e.inputType ? ` ${e.inputType} ${JSON.stringify(e.data)}` : '')), true);
    \\held.addEventListener('keydown', (e) => { if (e.key === 'Escape') e.preventDefault(); }); kept.addEventListener('beforeinput', (e) => { if (e.inputType === 'insertReplacementText') e.preventDefault(); });
    \\globalThis.said = (field) => `${JSON.stringify(field.value)}: ${log.splice(0).join(', ')}`;
;

const Page = struct {
    page: helpers.Page,
    keyboard: user_input.Keyboard = .{},

    fn press(self: *Page, name: []const u8) !void {
        const document = (self.page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
        const key: user_input.Key = .{ .key = name, .code = name, .text = if (name.len == 1) name else null };
        user_input.keyDown(&self.keyboard, document, key, .{});
        user_input.keyUp(&self.keyboard, document, key, .{});
    }

    /// Escape in the field that `focusing` gives the focus, once `typed` stands in it.
    fn escape(self: *Page, focusing: []const u8, typed: []const u8) !void {
        try self.page.run(focusing);
        for (0..typed.len) |i| try self.press(typed[i..][0..1]);
        try self.page.run("log.length = 0");
        try self.press("Escape");
    }

    fn expect(self: *Page, comptime what: []const u8, expected: []const u8) !void {
        const got = try self.page.evaluate(what);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
};

const emptied = "\"\": keydown, beforeinput insertReplacementText \"\", input insertReplacementText \"\", keyup";

fn fields() !void {
    var its: Page = .{ .page = try helpers.Page.open() };
    defer its.page.close();
    try its.page.run(script);
    try its.escape("search.focus()", "ab");
    try its.expect("said(search)", emptied);
    // It is as it was when the user came to it.
    try its.page.run("other.focus()");
    try its.expect("said(search)", "\"\": ");
    // There is nothing to empty.
    try its.escape("search.focus()", "");
    try its.expect("said(search)", "\"\": keydown, keyup");
    // What the page had given it goes too, which is a change.
    try its.escape("given.focus()", "");
    try its.expect("said(given)", emptied);
    try its.page.run("other.focus()");
    try its.expect("said(given)", "\"\": change");
    // An edit like another: it can be undone.
    try its.page.run("given.focus(); document.execCommand('undo'); log.length = 0");
    try its.expect("said(given)", "\"given\": ");
    // Not in another field, nor in one that nobody may edit.
    try its.escape("text.focus()", "ab");
    try its.expect("said(text)", "\"ab\": keydown, keyup");
    try its.escape("fixed.focus()", "");
    try its.expect("said(fixed)", "\"given\": keydown, keyup");
    // The page says no: to the key, or to the edit.
    try its.escape("held.focus()", "");
    try its.expect("said(held)", "\"held\": keydown, keyup");
    try its.escape("kept.focus()", "");
    try its.expect("said(kept)", "\"kept\": keydown, beforeinput insertReplacementText \"\", keyup");
}

test "Escape empties a search field, and the page hears of it and may refuse it" {
    try helpers.onFreshThread(fields);
}

fn inWhatEscapeCloses() !void {
    var its: Page = .{ .page = try helpers.Page.open() };
    defer its.page.close();
    try its.page.run(script);
    try its.escape("box.showModal(); inner.focus()", "a");
    try its.expect("said(inner) + ' ' + box.open", emptied ++ " true");
    try its.press("Escape");
    try its.expect("String(box.open)", "false");
    try its.escape("pop.showPopover(); popped.focus()", "a");
    try its.expect("said(popped) + ' ' + pop.matches(':popover-open')", emptied ++ " true");
    try its.press("Escape");
    try its.expect("String(pop.matches(':popover-open'))", "false");
}

test "Escape empties a search field first, and closes the dialog or the popover that it is in when it is pressed again" {
    try helpers.onFreshThread(inWhatEscapeCloses);
}
