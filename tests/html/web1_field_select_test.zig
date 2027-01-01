//! select() on a text field gives it the focus first, without a scroll: a copy button that selects a field copies its text (GitHub #2590).
//! (upstream: old-tests/submission/Microsoft/selection/)
const std = @import("std");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn expect(page: helpers.Page, expected: []const u8, expression: []const u8) !void {
    const said = try page.evaluate(expression);
    defer std.testing.allocator.free(said);
    std.testing.expectEqualStrings(expected, said) catch |err| {
        std.debug.print("{s}\n", .{expression});
        return err;
    };
}

fn selects() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<button id=button></button><input id=field value="some text"><textarea id=area>of an area</textarea><input id=email type=email value=a@b.c><input id=disabled disabled value=no><input id=hidden style="display: none" value=no><input id=date type=date value=2027-01-01><input id=box type=checkbox><div style="height: 5000px"></div><input id=far value=far>';
        \\globalThis.heard = [];
        \\for (const type of ['focus', 'blur', 'copy']) document.addEventListener(type, e => heard.push(type + ' ' + e.target.id), true);
        \\// What has the focus after `use`, what is heard of it at once, and what is selected.
        \\globalThis.after = use => { button.focus(); getSelection().removeAllRanges(); scrollTo(0, 0); heard.length = 0; use(); const s = getSelection(); return [document.activeElement.id, heard.join(), s.anchorNode && s.anchorNode.nodeName + ' ' + s.anchorOffset, s.toString(), scrollY].join(' | '); };
    );
    try page.settle();
    try expect(page, "field | blur button,focus field | BODY 1 | some text | 0", "after(() => field.select())");
    try expect(page, "area | blur button,focus area | BODY 2 | of an area | 0", "after(() => area.select())");
    try expect(page, "email | blur button,focus email | BODY 3 | a@b.c | 0", "after(() => email.select())");
    try expect(page, "far | blur button,focus far | BODY 9 | far | 0", "after(() => far.select())");
    // One that has the focus keeps it, and hears nothing.
    try expect(page, "field |  | BODY 1 | some text | 0", "after(() => { field.focus(); heard.length = 0; field.select(); })");
    // The selection is there when the focus has come, whatever its event does.
    try expect(page, "area | 0-9", "(() => { button.focus(); field.setSelectionRange(2, 2); field.onfocus = () => area.focus(); field.select(); field.onfocus = null; return document.activeElement.id + ' | ' + field.selectionStart + '-' + field.selectionEnd; })()");
    for ([_][]const u8{ "disabled.select()", "hidden.select()", "date.select()", "box.select()", "field.setSelectionRange(1, 3)", "field.selectionStart = 1", "field.setRangeText('SOME', 0, 4, 'select')" }) |use| {
        var buffer: [128]u8 = undefined;
        try expect(page, "button |  |  |  | 0", try std.fmt.bufPrint(&buffer, "after(() => {{ {s}; }})", .{use}));
    }
}

test "select() on a field focuses it, without a scroll, and no other call of its selection does" {
    try helpers.onFreshThread(selects);
}

fn copies() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<button id=button></button><input id=other value=other><textarea id=area>to copy</textarea><iframe id=frame srcdoc="<textarea id=inside>in a frame</textarea>"></iframe><div id=host></div>';
        \\host.attachShadow({ mode: 'open' }).innerHTML = '<input id=deep value="in a shadow tree">';
        \\globalThis.heard = [];
        \\globalThis.hear = document => document.addEventListener('copy', e => heard.push(e.target.id + ' "' + document.getSelection() + '"'));
        \\// Selects, and copies, while `who` has the focus, or nobody.
        \\globalThis.copy = (who, select, document_ = document) => { document.activeElement.blur(); if (who) who.focus(); heard.length = 0; select(); return document_.execCommand('copy') + ' ' + heard.join(); };
        \\hear(document);
    );
    try page.settle();
    try page.run("hear(frame.contentDocument)");
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    html.user_activation.notifyActivation(document);
    // The button that is pressed has the focus in Chrome and in Firefox, and has not in Safari.
    for ([_][]const u8{ "button", "null", "other", "area", "frame" }) |who| {
        var buffer: [128]u8 = undefined;
        try expect(page, "true area \"to copy\"", try std.fmt.bufPrint(&buffer, "copy({s}, () => area.select())", .{who}));
    }
    try expect(page, "true host \"in a shadow tree\"", "copy(button, () => host.shadowRoot.getElementById('deep').select())");
    try expect(page, "deep", "host.shadowRoot.activeElement.id");
    try expect(page, "true inside \"in a frame\"", "copy(button, () => frame.contentDocument.getElementById('inside').select(), frame.contentDocument)");
    try expect(page, "frame inside", "document.activeElement.id + ' ' + frame.contentDocument.activeElement.id");
}

test "a button that selects a field and copies copies the field's text" {
    try helpers.onFreshThread(copies);
}
