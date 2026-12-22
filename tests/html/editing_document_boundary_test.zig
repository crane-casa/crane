//! Selection.modify(..., "documentboundary") and the keys that ask for it (GitHub #712): the caret,
//! or with "extend" / Shift the selection's focus, goes to the first or last caret position of the
//! editing host it is in, and outside every editing host to the document's. Blink's and WebKit's
//! selection modifiers both do (ModifyMovingForward: EndOfEditableContent for an editable position,
//! else EndOfDocument), and Gecko's Ctrl+End stays in the host the selection is limited to
//! (PresShell::CompleteMove). The keys are Ctrl+Home and Ctrl+End, and Meta+ArrowUp and
//! Meta+ArrowDown where navigator.platform names a Mac.
const std = @import("std");
const dom = @import("dom");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");
const harness = @import("editing4_harness.zig");

const script =
    \\globalThis.describe = (n, o) => (n.nodeType === 1 ? n.nodeName : JSON.stringify(n.data)) + '@' + o;
    \\globalThis.where = () => {
    \\  const s = getSelection();
    \\  return describe(s.anchorNode, s.anchorOffset) + (s.isCollapsed ? '' : '..' + describe(s.focusNode, s.focusOffset));
    \\};
    \\globalThis.edge = (markup, find, offset, direction, alter) => {
    \\  document.body.innerHTML = markup;
    \\  const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    \\  while (walker.nextNode()) if (walker.currentNode.data.includes(find)) break;
    \\  getSelection().collapse(walker.currentNode, offset);
    \\  getSelection().modify(alter || 'move', direction, 'documentboundary');
    \\  return where();
    \\};
;

fn modifyCases() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    const Row = struct { call: []const u8, expected: []const u8 };
    const rows = [_]Row{
        // In an editing host: its own edges, not the document's. Its last line, whatever wraps.
        .{ .call = "edge('<p>before</p><div contenteditable>abc def<br>ghi</div><p>after</p>', 'abc', 2, 'forward')", .expected = "\"ghi\"@3" },
        .{ .call = "edge('<p>before</p><div contenteditable>abc def<br>ghi</div><p>after</p>', 'ghi', 1, 'backward')", .expected = "\"abc def\"@0" },
        .{ .call = "edge('<p>before</p><div contenteditable>abc def<br>ghi</div><p>after</p>', 'abc', 2, 'forward', 'extend')", .expected = "\"abc def\"@2..\"ghi\"@3" },
        .{ .call = "edge('<p>before</p><div contenteditable>abc def<br>ghi</div><p>after</p>', 'ghi', 1, 'backward', 'extend')", .expected = "\"ghi\"@1..\"abc def\"@0" },
        .{ .call = "edge('<div contenteditable><p>abc</p><ul><li>def</li></ul></div>', 'abc', 1, 'forward')", .expected = "\"def\"@3" },
        // The edge is a caret position: no comment holds one, nor white space that collapses, nor
        // content that is not rendered.
        .{ .call = "edge('<div contenteditable> <!--a-->abc <!--b--> </div>', 'abc', 1, 'forward')", .expected = "\"abc \"@3" },
        .{ .call = "edge('<div contenteditable> <!--a-->abc <!--b--> </div>', 'abc', 1, 'backward')", .expected = "\"abc \"@0" },
        .{ .call = "edge('<div contenteditable>abc<span style=\"display:none\">gone</span></div>', 'abc', 1, 'forward')", .expected = "\"abc\"@3" },
        // An editing host inside another's non-editable content: the outermost host is the text
        // being edited (Blink's and WebKit's HighestEditableRoot).
        .{ .call = "edge('<div contenteditable>out<span contenteditable=false>x<b contenteditable>in</b>y</span>er</div>', 'in', 1, 'forward')", .expected = "\"er\"@2" },
        // Outside every editing host: the document's first and last caret position.
        .{ .call = "edge('<p>before</p><div contenteditable>abc</div><p>after</p>', 'before', 3, 'forward')", .expected = "\"after\"@5" },
        .{ .call = "edge('<p>before</p><div contenteditable>abc</div><p>after</p>', 'after', 3, 'backward')", .expected = "\"before\"@0" },
        .{ .call = "edge('<!--first--><p>one</p><p>two</p><!--last-->', 'one', 1, 'forward')", .expected = "\"two\"@3" },
        .{ .call = "edge('<!--first--><p>one</p><p>two</p><!--last-->', 'two', 1, 'backward')", .expected = "\"one\"@0" },
        .{ .call = "edge('<p>one</p><p>two</p><p style=\"display:none\">gone</p>', 'one', 1, 'forward')", .expected = "\"two\"@3" },
        // An empty host has one caret position.
        .{ .call = "document.body.innerHTML = '<p>before</p><div contenteditable id=h><br></div><p>after</p>'; getSelection().collapse(h, 0); getSelection().modify('move', 'forward', 'documentboundary'); where()", .expected = "DIV@0" },
    };
    var failures: usize = 0;
    for (rows) |row| {
        const actual = try page.evaluate(row.call);
        defer std.testing.allocator.free(actual);
        if (!std.mem.eql(u8, actual, row.expected)) {
            std.debug.print("{s}: expected {s}, got {s}\n", .{ row.call, row.expected, actual });
            failures += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 0), failures);
}

test "Selection.modify documentboundary goes to the edges of the editing host, or of the document outside one" {
    try helpers.onFreshThread(modifyCases);
}

/// The page's navigator.platform from here on: what the key bindings follow.
fn usePlatform(page: helpers.Page, name: []const u8) !void {
    const tab = page.browser.hostTraversableId() orelse return error.NoTab;
    const navigables = dom.browser_state.existingNavigablesIn(page.browser.scope) orelse return error.NoNavigables;
    const top = navigables.byId(tab) orelse return error.NoTab;
    try top.host_overrides.setUserAgent(top.allocator, 1, null, name, null);
}

const Press = struct { key: html.user_input.Key, modifiers: html.user_input.Modifiers };

fn press(page: helpers.Page, what: Press) void {
    var keyboard: html.user_input.Keyboard = .{};
    const document = page.browser.current_context.?.document_instance.?;
    html.user_input.keyDown(&keyboard, document, what.key, what.modifiers);
    html.user_input.keyUp(&keyboard, document, what.key, what.modifiers);
}

const home: html.user_input.Key = .{ .key = "Home", .code = "Home", .key_code = 36 };
const end: html.user_input.Key = .{ .key = "End", .code = "End", .key_code = 35 };
const up: html.user_input.Key = .{ .key = "ArrowUp", .code = "ArrowUp", .key_code = 38 };
const down: html.user_input.Key = .{ .key = "ArrowDown", .code = "ArrowDown", .key_code = 40 };

/// One platform's bindings, and the other's, which do nothing here.
const Bindings = struct {
    platform: []const u8,
    to_start: Press,
    to_end: Press,
    extend_to_start: Press,
    extend_to_end: Press,
    others: []const Press,
};

const bindings = [_]Bindings{
    .{
        .platform = "Linux x86_64",
        .to_start = .{ .key = home, .modifiers = .{ .ctrl = true } },
        .to_end = .{ .key = end, .modifiers = .{ .ctrl = true } },
        .extend_to_start = .{ .key = home, .modifiers = .{ .ctrl = true, .shift = true } },
        .extend_to_end = .{ .key = end, .modifiers = .{ .ctrl = true, .shift = true } },
        .others = &.{
            .{ .key = down, .modifiers = .{ .meta = true } },
            .{ .key = end, .modifiers = .{ .ctrl = true, .alt = true } },
            .{ .key = end, .modifiers = .{ .meta = true } },
        },
    },
    .{
        .platform = "MacIntel",
        .to_start = .{ .key = up, .modifiers = .{ .meta = true } },
        .to_end = .{ .key = down, .modifiers = .{ .meta = true } },
        .extend_to_start = .{ .key = up, .modifiers = .{ .meta = true, .shift = true } },
        .extend_to_end = .{ .key = down, .modifiers = .{ .meta = true, .shift = true } },
        .others = &.{
            .{ .key = end, .modifiers = .{ .ctrl = true } },
            .{ .key = down, .modifiers = .{ .ctrl = true } },
            .{ .key = down, .modifiers = .{ .meta = true, .alt = true } },
        },
    },
};

fn keysOfEachPlatform() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(harness.setup_script);
    try page.run(script);
    for (bindings) |binding| {
        errdefer std.debug.print("on {s}\n", .{binding.platform});
        try usePlatform(page, binding.platform);
        try page.run("setupHost('ab[]cd ef<br>ghi').focus();");
        press(page, binding.to_end);
        try harness.expectEval(page, "where()", "\"ghi\"@3");
        press(page, binding.to_start);
        try harness.expectEval(page, "where()", "\"abcd ef\"@0");
        // Shift: the selection's focus goes, its anchor stays.
        try page.run("setupHost('ab[]cd ef<br>ghi').focus();");
        press(page, binding.extend_to_end);
        try harness.expectEval(page, "where()", "\"abcd ef\"@2..\"ghi\"@3");
        press(page, binding.extend_to_start);
        try harness.expectEval(page, "where()", "\"abcd ef\"@2..\"abcd ef\"@0");
        // A page that cancels the keydown keeps its caret, and no other binding moves it.
        try page.run("setupHost('ab[]cd ef<br>ghi').focus(); host.addEventListener('keydown', (e) => e.preventDefault(), { once: true });");
        press(page, binding.to_end);
        try harness.expectEval(page, "where()", "\"abcd ef\"@2");
        for (binding.others) |other| press(page, other);
        try harness.expectEval(page, "where()", "\"abcd ef\"@2");
    }
}

test "Ctrl+Home and Ctrl+End, Cmd+Up and Cmd+Down on a Mac, move and extend to the editing host's edges" {
    try helpers.onFreshThread(keysOfEachPlatform);
}
