//! Where :focus-visible goes by more than the last press (Selectors 4 9.4; GitHub #2490): what a script focuses after a press that gave nothing the focus, and what an access key focuses.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

const Hand = struct {
    page: helpers.Page,
    mouse: user_input.Pointer = .{},
    keyboard: user_input.Keyboard = .{},

    fn document(self: *Hand) *runtime.Instance {
        return self.page.browser.current_context.?.document_instance.?;
    }

    /// Nothing has the focus, and nothing but a page that is new was used.
    fn begin(self: *Hand, on_click: []const u8) !void {
        const script = try std.fmt.allocPrint(testing.allocator, "document.activeElement.blur(); globalThis.seen = []; globalThis.does = () => {{ {s} }};", .{on_click});
        defer testing.allocator.free(script);
        try self.page.run(script);
    }

    fn click(self: *Hand, id: []const u8) !void {
        const element = (try interfaces.Document.call_getElementById(self.document(), runtime.DOMString.initInterned(id))) orelse return error.NoElement;
        user_input.pointerMove(&self.mouse, element, .{});
        user_input.pointerDown(&self.mouse, 0, .{});
        user_input.pointerUp(&self.mouse, 0, .{});
    }

    fn key(self: *Hand, name: []const u8, code: []const u8, key_code: u16, modifiers: user_input.Modifiers) void {
        const one: user_input.Key = .{ .key = name, .code = code, .key_code = key_code };
        user_input.keyDown(&self.keyboard, self.document(), one, modifiers);
        user_input.keyUp(&self.keyboard, self.document(), one, modifiers);
    }

    fn expect(self: *Hand, want: []const u8) !void {
        const got = try self.page.evaluate("seen.join(' ') + ' | ' + (document.activeElement.id || 'nothing') + (document.querySelector(':focus-visible') ? ' shown' : ' not shown')");
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(want, got);
    }
};

const markup =
    \\document.body.innerHTML = '<p id=text>text</p><p id=held>held</p><button id=button>button</button><input id=field><div id=target tabindex=0>target</div><div id=other tabindex=0>other</div><button id=keyed accesskey=b>keyed</button>';
    \\held.onmousedown = (e) => e.preventDefault(); globalThis.does = () => {}; globalThis.seen = [];
    \\for (const e of document.querySelectorAll('#target, #other, #keyed')) e.onfocus = () => seen.push(e.id + (e.matches(':focus-visible') ? '+' : '-'));
    \\for (const e of [text, held, button, field]) e.onclick = () => does(); keyed.onclick = () => seen.push('click');
;

fn scripted() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(markup);
    var hand: Hand = .{ .page = page };
    // A press on a text, which takes the focus from whatever had it: what a script focuses then is shown, as the listeners of its focus event see it.
    try hand.begin("target.focus()");
    try hand.click("text");
    try hand.expect("target+ | target shown");
    try hand.begin("target.focus(); other.focus()");
    try hand.click("text");
    try hand.expect("target+ other+ | other shown");
    // One that the press focuses is not shown, and what a script focuses in its place is not either; whether it was a field or not, and whether it has lost the focus in between.
    for ([_][]const u8{ "button", "field" }) |id| for ([_][]const u8{ "target.focus()", "document.activeElement.blur(); target.focus()" }) |does| {
        try hand.begin(does);
        try hand.click(id);
        try hand.expect("target- | target not shown");
    };
    // A press that leaves the focus where it is: as what has it is shown.
    try hand.begin("other.focus()");
    try page.run("seen.length = 0; target.focus()");
    try hand.click("held");
    try hand.expect("target- other- | other not shown");
    try hand.begin("other.focus()");
    try page.run("field.focus()");
    try hand.click("held");
    try hand.expect("other+ | other shown");
    // The script says so itself; and a press ends what was decided.
    try hand.begin("target.focus({ focusVisible: false })");
    try hand.click("text");
    try hand.expect("target- | target not shown");
    try hand.begin("target.focus()");
    try hand.click("text");
    try hand.begin("");
    try page.run("target.focus()");
    try hand.click("target");
    try hand.expect("target+ | target not shown");
}

test "what a script focuses is shown where the press before gave nothing the focus (GitHub #2490)" {
    try helpers.onFreshThread(scripted);
}

fn keyed() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(markup);
    var hand: Hand = .{ .page = page };
    const chord: user_input.Modifiers = .{ .alt = true, .ctrl = std.mem.startsWith(u8, @import("platform").identity.navigator_platform.slice(), "Mac") };
    try hand.begin("");
    try hand.click("button");
    hand.key("b", "KeyB", 66, chord);
    try hand.expect("keyed+ click | keyed shown");
    // One that is disabled has neither.
    try hand.begin("");
    try page.run("keyed.disabled = true");
    hand.key("b", "KeyB", 66, chord);
    try hand.expect(" | nothing not shown");
}

test "an access key focuses the button that it clicks (GitHub #2490)" {
    try helpers.onFreshThread(keyed);
}
