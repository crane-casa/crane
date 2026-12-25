//! `textInput`, the legacy event of the text that the user puts in a field or an editing host (UI Events 8.4 and its algorithms 8.3, 9.4
//! and 17.3; GitHub #1342): React's onBeforeInput hears a typed letter from it alone. Keys, a client's text, a paste and a drop, as
//! Playwright sends them.
//!
//! Asked of Chrome 160: wpt-results/lanes/cmds1/evidence/fields/textinput-chrome160.txt. A drop is the one that differs: Chrome tells
//! `textInput` before its `beforeinput`, Firefox after it, as every other insertion is told in both.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const page =
    \\<!doctype html><title>page</title><style>#f { width: 200px; height: 40px }</style><body><script>
    \\log = []; act = null;
    \\for (const type of ['beforeinput', 'textInput', 'input']) addEventListener(type, e => {
    \\  log.push(type === 'textInput' ? `${type} ${JSON.stringify(e.data)}` : type);
    \\  if (type === 'textInput') { its = [e instanceof TextEvent, e.bubbles, e.cancelable, e.composed, e.view === window, e.detail, e.isTrusted, e.target.id].join(); act?.(e); }
    \\}, true);
    \\make = html => { document.body.innerHTML = html; act = null; f = document.querySelector('#f'); f.focus(); f.isContentEditable ? getSelection().collapse(f, f.childNodes.length) : f.type !== 'number' && f.setSelectionRange(9, 9); log.length = 0; };
    \\at = () => log.splice(0).join(', ') + ' -> ' + (f.value ?? f.textContent);
    \\</script>
;
const pages = [_]events.Page{.{ "/page", page, "" }};

/// What the user does, or a client for them, or script.
const Act = enum { a, enter, shift_enter, backspace, text, paste, drop, script };

fn does(tab: Tab, act: Act) !void {
    const Key = struct { key: []const u8, code: []const u8, vk: i64, text: ?[]const u8 = null, modifiers: i64 = 0, commands: ?[]const []const u8 = null };
    const key: Key = switch (act) {
        .a => .{ .key = "a", .code = "KeyA", .vk = 65, .text = "a" },
        .enter => .{ .key = "Enter", .code = "Enter", .vk = 13, .text = "\r" },
        .shift_enter => .{ .key = "Enter", .code = "Enter", .vk = 13, .text = "\r", .modifiers = 8 },
        .backspace => .{ .key = "Backspace", .code = "Backspace", .vk = 8 },
        .paste => .{ .key = "v", .code = "KeyV", .vk = 86, .modifiers = 2, .commands = &.{"paste"} },
        .text => {
            _ = try tab.ok("Input.insertText", .{ .text = "x\u{1f600}y" });
            return;
        },
        .drop => {
            const Item = struct { mimeType: []const u8 = "text/plain", data: []const u8 = "dropped" };
            const data = .{ .items = @as([]const Item, &.{.{}}), .dragOperationsMask = 1 };
            for ([_][]const u8{ "dragEnter", "dragOver", "drop" }) |kind| _ = try tab.ok("Input.dispatchDragEvent", .{ .type = kind, .x = 20, .y = 20, .data = data });
            return;
        },
        .script => return tab.run("document.execCommand('insertText', false, 'z')"),
    };
    for ([_][]const u8{ if (key.text != null) "keyDown" else "rawKeyDown", "keyUp" }, 0..) |kind, i| {
        _ = try tab.ok("Input.dispatchKeyEvent", .{ .type = kind, .key = key.key, .code = key.code, .windowsVirtualKeyCode = key.vk, .modifiers = key.modifiers, .text = if (i == 0) key.text else null, .commands = if (i == 0) key.commands else null });
    }
}

const input = "<input id=f value=v>";
const area = "<textarea id=f>v</textarea>";
const host = "<div id=f contenteditable>v</div>";
const plain = "<div id=f contenteditable=plaintext-only>v</div>";

const cancels = "e => e.preventDefault()";
const Case = struct { []const u8, Act, []const u8, []const u8 };
const cases = [_]Case{
    // The field, what happens, what a textInput listener does, what the page hears and what the field has then.
    .{ input, .a, "null", "beforeinput, textInput \"a\", input -> va" },
    .{ input, .text, "null", "beforeinput, textInput \"x\u{1f600}y\", input -> vx\u{1f600}y" },
    .{ input, .paste, "null", "beforeinput, textInput \"copied\", input -> vcopied" },
    .{ input, .drop, "null", "beforeinput, textInput \"dropped\", input -> vdropped" },
    // An input has no lines.
    .{ input, .enter, "null", "beforeinput -> v" },
    .{ input, .backspace, "null", "beforeinput, input -> " },
    .{ input, .a, cancels, "beforeinput, textInput \"a\" -> v" },
    .{ input, .text, cancels, "beforeinput, textInput \"x\u{1f600}y\" -> v" },
    .{ input, .paste, cancels, "beforeinput, textInput \"copied\" -> v" },
    .{ input, .drop, cancels, "beforeinput, textInput \"dropped\" -> v" },
    .{ input, .a, "() => f.remove()", "beforeinput, textInput \"a\" -> v" },
    .{ input, .a, "() => { f.value = 'other' }", "beforeinput, textInput \"a\", input -> othera" },
    .{ input, .a, "() => f.blur()", "beforeinput, textInput \"a\", input -> va" },
    // It comes before the field refuses the text.
    .{ "<input id=f type=number value=1>", .a, "null", "beforeinput, textInput \"a\" -> 1" },
    .{ "<input id=f maxlength=1 value=v>", .a, "null", "beforeinput, textInput \"a\" -> v" },
    .{ area, .a, "null", "beforeinput, textInput \"a\", input -> va" },
    .{ area, .enter, "null", "beforeinput, textInput \"\\n\", input -> v\n" },
    .{ area, .shift_enter, "null", "beforeinput, textInput \"\\n\", input -> v\n" },
    .{ area, .backspace, "null", "beforeinput, input -> " },
    .{ area, .enter, cancels, "beforeinput, textInput \"\\n\" -> v" },
    .{ host, .a, "null", "beforeinput, textInput \"a\", input -> va" },
    .{ host, .text, "null", "beforeinput, textInput \"x\u{1f600}y\", input -> vx\u{1f600}y" },
    .{ host, .enter, "null", "beforeinput, textInput \"\\n\", input -> v" },
    .{ host, .shift_enter, "null", "beforeinput, textInput \"\\n\", input -> v" },
    .{ host, .backspace, "null", "beforeinput, input -> " },
    // What a rich editor is given is in the beforeinput's dataTransfer.
    .{ host, .paste, "null", "beforeinput, textInput \"\", input -> vcopied" },
    .{ host, .drop, "null", "beforeinput, textInput \"\", input -> vdropped" },
    .{ host, .script, "null", "input -> vz" },
    .{ host, .a, cancels, "beforeinput, textInput \"a\" -> v" },
    .{ host, .enter, cancels, "beforeinput, textInput \"\\n\" -> v" },
    .{ host, .paste, cancels, "beforeinput, textInput \"\" -> v" },
    .{ host, .drop, cancels, "beforeinput, textInput \"\" -> v" },
    .{ host, .a, "() => f.remove()", "beforeinput, textInput \"a\" -> v" },
    .{ plain, .a, "null", "beforeinput, textInput \"a\", input -> va" },
    .{ plain, .enter, "null", "beforeinput, textInput \"\\n\", input -> v" },
    .{ plain, .a, cancels, "beforeinput, textInput \"a\" -> v" },
};

test "text that the user puts in is told by textInput, after its beforeinput and before the change, which it can cancel" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/page");
    // What is pasted.
    try tab.run("make('<input id=f value=copied>'); f.select()");
    _ = try tab.ok("Input.dispatchKeyEvent", .{ .type = "rawKeyDown", .key = "c", .code = "KeyC", .windowsVirtualKeyCode = 67, .modifiers = 2, .commands = @as([]const []const u8, &.{"copy"}) });
    var got: std.ArrayList(u8) = .empty;
    var expected: std.ArrayList(u8) = .empty;
    const arena = fx.arena_state.allocator();
    for (cases) |case| {
        const markup, const act, const listener, const said = case;
        try tab.run(try tab.format("make('{s}'); act = {s}", .{ markup, listener }));
        try does(tab, act);
        for ([_]*std.ArrayList(u8){ &got, &expected }, [_][]const u8{ try tab.says("at()"), said }) |list, line| try list.print(arena, "{s} {t} {s}: {s}\n", .{ markup, act, listener, line });
    }
    try testing.expectEqualStrings(expected.items, got.items);
    try tab.run("make('<input id=f>')");
    try does(tab, .a);
    try tab.expect("true,true,true,true,true,0,true,f", "its");
}

test "a TextEvent that a page makes has the data that it was given" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/page");
    for ([_][2][]const u8{
        .{ "", "document.createEvent('TextEvent').data" },
        .{ "foo,false,false,true,undefined", "(e => (e.initTextEvent('foo'), [e.type, e.bubbles, e.cancelable, e.view === null, e.data]))(document.createEvent('textevent'))" },
        .{ "foo,true,true,true,bar", "(e => (e.initTextEvent('foo', true, true, window, 'bar'), [e.type, e.bubbles, e.cancelable, e.view === window, e.data]))(document.createEvent('TextEvent'))" },
        // One that is on its way stays as it is.
        .{ "foo bar", "(e => { let said; e.initTextEvent('foo', false, false, null, 'bar'); onfoo = null; addEventListener('foo', () => { e.initTextEvent('other', true, true, window, 'other'); said = e.type + ' ' + e.data }, { once: true }); dispatchEvent(e); return said })(document.createEvent('TextEvent'))" },
        .{ "TypeError", "(() => { try { new TextEvent('textInput') } catch (e) { return e.name } })()" },
        .{ "TypeError", "(() => { try { document.createEvent('TextEvent').initTextEvent() } catch (e) { return e.name } })()" },
        .{ "true", "TextEvent.prototype instanceof UIEvent" },
    }) |case| try tab.expect(case[0], case[1]);
}
