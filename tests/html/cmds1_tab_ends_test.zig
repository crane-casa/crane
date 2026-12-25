//! Tab after the last stop of a page, and Shift+Tab before the first (HTML 6.6.7, "sequential focus navigation", step 8; GitHub #1343):
//! the focus leaves the page, whose field commits what was typed and hears `blur`, and the next one comes back in at the end that it
//! goes to. Asked of Chrome 160: wpt-results/lanes/cmds1/evidence/fields/tabends-chrome160.txt. (There the browser's own window has the
//! focus for a moment, and the page's hears that; Crane's has no controls that could take the keys, so the page's window keeps them.)

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

/// What the user presses, where the focus is after it and what the page has heard: of an element its id, of a frame's its window's name.
const Step = struct { enum { tab, back, x }, []const u8, []const u8 };
const Case = struct { markup: []const u8, first: []const u8, steps: []const Step };

const cases = [_]Case{
    .{ .markup = "<input id=a><input id=b>", .first = "a.focus()", .steps = &.{
        .{ .x, "a", "" },
        .{ .tab, "b", "change a, blur a, focus b" },
        .{ .x, "b", "" },
        .{ .tab, "BODY", "change b, blur b" },
        .{ .tab, "a", "focus a" },
        .{ .back, "BODY", "blur a" },
        .{ .back, "b", "focus b" },
        .{ .back, "a", "blur b, focus a" },
    } },
    // One field, which would have the focus for ever.
    .{ .markup = "<input id=a>", .first = "a.focus()", .steps = &.{ .{ .x, "a", "" }, .{ .tab, "BODY", "change a, blur a" }, .{ .tab, "a", "focus a" }, .{ .back, "BODY", "blur a" }, .{ .back, "a", "focus a" } } },
    // A frame's last field is the page's: the focus leaves both.
    .{ .markup = "<input id=a><iframe id=f></iframe>", .first = "f.contentDocument.body.innerHTML = '<input id=c>'; hear(f.contentWindow, 'frame: '); a.focus()", .steps = &.{
        .{ .tab, "f c", "blur a, blur window, frame: focus window, frame: focus c" },
        .{ .x, "f c", "" },
        .{ .tab, "BODY BODY", "frame: change c, frame: blur c, frame: blur window, focus window" },
        .{ .tab, "a BODY", "focus a" },
        .{ .back, "BODY BODY", "blur a" },
        .{ .back, "f c", "blur window, frame: focus window, frame: focus c" },
    } },
    // The rest of the page is inert: Tab goes round in the dialog, and out of the page at its end. (With no tabindex the dialog is a stop
    // itself: html.focus isFocusableByDefault.)
    .{ .markup = "<input id=o><dialog id=d tabindex=-1><input id=x><input id=y></dialog><input id=q>", .first = "d.showModal()", .steps = &.{ .{ .tab, "y", "blur x, focus y" }, .{ .tab, "BODY", "blur y" }, .{ .tab, "x", "focus x" }, .{ .back, "BODY", "blur x" }, .{ .back, "y", "focus y" } } },
    // A listener has the last word on where the focus is.
    .{ .markup = "<input id=a><input id=b>", .first = "b.onblur = () => a.focus(); b.focus()", .steps = &.{ .{ .tab, "a", "blur b, focus a" }, .{ .tab, "b", "blur a, focus b" } } },
    .{ .markup = "<input id=a><div id=e contenteditable>e</div>", .first = "e.focus()", .steps = &.{ .{ .tab, "BODY", "blur e" }, .{ .tab, "a", "focus a" } } },
    // Nothing to stop at: nothing to hear.
    .{ .markup = "<p>p", .first = "", .steps = &.{ .{ .tab, "BODY", "" }, .{ .back, "BODY", "" } } },
    .{ .markup = "<input id=a><input id=b>", .first = "", .steps = &.{ .{ .back, "b", "focus b" }, .{ .back, "a", "blur b, focus a" }, .{ .back, "BODY", "blur a" }, .{ .back, "b", "focus b" } } },
};

const script =
    \\globalThis.log = [];
    \\globalThis.hear = (w, name) => { for (const type of ['change', 'blur', 'focus']) w.addEventListener(type, e => log.push(`${name}${type} ${e.target === w ? 'window' : e.target.id}`), true); };
    \\hear(window, '');
    \\globalThis.active = w => w.document.activeElement.id || w.document.activeElement.tagName;
    \\globalThis.at = () => [window, ...document.querySelectorAll('iframe')].map(w => active(w.contentWindow || w)).join(' ') + ': ' + log.splice(0).join(', ');
;

fn walk() !void {
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(testing.allocator);
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(testing.allocator);
    for (cases) |case| {
        const page = try helpers.Page.open();
        defer page.close();
        try page.run(script);
        const setup = try std.fmt.allocPrint(testing.allocator, "document.body.innerHTML = `{s}`; {s}; log.length = 0", .{ case.markup, case.first });
        defer testing.allocator.free(setup);
        try page.run(setup);
        const document = page.browser.current_context.?.document_instance.?;
        var keyboard: user_input.Keyboard = .{};
        for ([_]*std.ArrayList(u8){ &got, &expected }) |list| try list.print(testing.allocator, "{s}\n", .{case.markup});
        for (case.steps) |step| {
            const key: user_input.Key = if (step[0] == .x) .{ .key = "x", .code = "KeyX", .key_code = 88, .text = "x" } else .{ .key = "Tab", .code = "Tab", .key_code = 9 };
            {
                // The user's input is a task of the event loop's, which keeps what it hands to script.
                const task = engine.enterNativeFrame(page.browser.agent);
                defer task.leave();
                user_input.keyDown(&keyboard, document, key, .{ .shift = step[0] == .back });
                user_input.keyUp(&keyboard, document, key, .{ .shift = step[0] == .back });
            }
            const said = try page.evaluate("at()");
            defer testing.allocator.free(said);
            try got.print(testing.allocator, "  {t}: {s}\n", .{ step[0], said });
            try expected.print(testing.allocator, "  {t}: {s}: {s}\n", .{ step[0], step[1], step[2] });
        }
    }
    try testing.expectEqualStrings(expected.items, got.items);
}

test "Tab after a page's last stop takes the focus out of the page, and the next Tab brings it back" {
    try helpers.onFreshThread(walk);
}
