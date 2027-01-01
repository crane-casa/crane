//! An editing host that gets the focus is brought into view, as every element is: by focus(), by the Tab key, in a frame, and before its `focus` event.
//! (upstream: focus/focus-contenteditable-element-in-iframe-scroll-into-view.html)
const std = @import("std");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

fn expect(page: helpers.Page, expected: []const u8, expression: []const u8) !void {
    const said = try page.evaluate(expression);
    defer std.testing.allocator.free(said);
    std.testing.expectEqualStrings(expected, said) catch |err| {
        std.debug.print("{s}\n", .{expression});
        return err;
    };
}

fn editors() !void {
    if (platform.capabilities.layout == .unsupported) return;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>body { margin: 0 }</style>';
        \\const far = '<div style="height: 3000px"></div>';
        \\document.body.innerHTML = '<button id=first></button>' + far + '<div id=editor contenteditable style="height: 20px">text</div>' + far + '<iframe id=frame srcdoc="<div id=inside contenteditable>text</div>"></iframe>' + far;
        \\globalThis.seen = (e, view = e.ownerDocument.defaultView) => { const r = e.getBoundingClientRect(); return r.top >= 0 && r.bottom <= view.innerHeight; };
        \\globalThis.heard = [];
        \\editor.onfocus = () => heard.push('focus ' + seen(editor));
        \\globalThis.to = (e, options) => { document.activeElement.blur(); scrollTo(0, 0); heard.length = 0; e.focus(options); return [seen(e.ownerDocument == document ? e : frame), e.ownerDocument.activeElement == e, heard].join(); };
    );
    try page.settle();
    try expect(page, "true,true,focus true", "to(editor)");
    try expect(page, "0 text", "getSelection().focusOffset + ' ' + getSelection().focusNode.data");
    try expect(page, "false,true,focus false", "to(editor, { preventScroll: true })");
    // One that has the focus already stays where it is.
    try expect(page, "false", "(() => { editor.focus(); return seen(editor); })()");
    try expect(page, "true,true,", "to(frame.contentDocument.getElementById('inside'))");
    try page.run("document.activeElement.blur(); scrollTo(0, 0); first.focus(); heard.length = 0");
    const context = page.browser.current_context orelse return error.NoPage;
    const document = context.document_instance orelse return error.NoDocument;
    var keyboard: user_input.Keyboard = .{};
    user_input.keyDown(&keyboard, document, .{ .key = "Tab", .code = "Tab", .key_code = 9 }, .{});
    user_input.keyUp(&keyboard, document, .{ .key = "Tab", .code = "Tab", .key_code = 9 }, .{});
    try expect(page, "editor,true,focus true,true", "[document.activeElement.id, seen(editor), heard, editor.matches(':focus-visible')].join()");
}

test "an editing host that gets the focus is brought into view" {
    try helpers.onFreshThread(editors);
}

fn tall() !void {
    if (platform.capabilities.layout == .unsupported) return;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>body { margin: 0; font: 16px/20px monospace } #editor { margin-top: 8px } p { height: 3000px; margin: 0 }</style>';
        \\document.body.innerHTML = '<p></p><div id=editor contenteditable>' + Array.from({ length: 150 }, (_, i) => `<div>line ${i}</div>`).join('') + '</div><p></p>';
        \\globalThis.top_ = 3008;
        \\// The page at `from` with the caret in `line`, or nowhere: where it is once the editor has the focus, or how far the line is from the middle of the window.
        \\globalThis.to = (from, line) => {
        \\  document.activeElement.blur(); getSelection().empty();
        \\  if (line != null) { getSelection().collapse(editor.children[line].firstChild, 2); document.activeElement.blur(); getSelection().collapse(editor.children[line].firstChild, 2); document.activeElement.blur(); }
        \\  scrollTo(0, from); editor.focus();
        \\  const r = editor.children[line ?? 0].getBoundingClientRect(), off = Math.abs(r.top + 10 - innerHeight / 2);
        \\  return scrollY == from ? 'stays' : off < 2 ? 'in the middle' : 'at ' + scrollY;
        \\};
    );
    // The editor fills the window, or begins in it, and its caret is seen.
    try expect(page, "stays,stays,stays", "[to(top_ - 8), to(top_ - 300), to(top_ + 1400, 75)].join()");
    // It fills the window, and the caret is above or below it.
    try expect(page, "in the middle,in the middle,in the middle", "[to(top_ + 1000), to(top_, 75), to(top_, 149)].join()");
    // None of it is seen.
    try expect(page, "in the middle,in the middle,in the middle", "[to(0), to(0, 75), to(7000, 75)].join()");
}

test "an editor higher than the window is scrolled to its caret, and not at all where that is seen" {
    try helpers.onFreshThread(tall);
}
