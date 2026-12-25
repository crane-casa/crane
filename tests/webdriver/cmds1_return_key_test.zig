//! Selenium's `Keys.RETURN`, U+E006, is the key Enter (GitHub #1389): `search.send_keys("crane" + Keys.RETURN)` sends the form. WebDriver's
//! table names it "Return", a key that UI Events does not have and no page asks for; Firefox, Chromium and WPT's own webdriver tests have
//! "Enter" ([ruling cmds1-22]; docs/deviations.md).
const std = @import("std");
const testing = std.testing;
const h = @import("harness.zig");

const page =
    \\<!doctype html><form id=form><input id=line></form><textarea id=lines></textarea>
    \\<script>
    \\globalThis.heard = [];
    \\for (const type of ['keydown', 'keypress', 'keyup']) addEventListener(type, e => heard.push([type, e.key, e.code, e.location, e.keyCode].join(' ')));
    \\form.onsubmit = e => { e.preventDefault(); heard.push('submit') };
    \\</script>
;

const Typed = struct {
    harness: h.Harness,

    fn start() !Typed {
        return .{ .harness = try h.Harness.start(page) };
    }

    fn deinit(self: *Typed) void {
        self.harness.deinit();
    }

    fn element(self: *Typed, id: []const u8) ![]u8 {
        const selector = try std.fmt.allocPrint(testing.allocator, "{{\"using\":\"css selector\",\"value\":\"#{s}\"}}", .{id});
        defer testing.allocator.free(selector);
        const found = try self.harness.send(.find_element, selector);
        defer found.deinit();
        return h.referenceOf(try found.data(), h.element_identifier);
    }

    /// The page has heard `events` since the last call, and `script` comes to `value`.
    fn expect(self: *Typed, events: []const u8, script: []const u8, value: []const u8) !void {
        self.harness.settle();
        const said = try self.harness.eval("return heard.splice(0).join(', ')");
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(events, std.mem.trim(u8, said, "\""));
        const got = try self.harness.eval(script);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(value, got);
    }

    fn send(self: *Typed, id: []const u8, text: []const u8) !void {
        const to = try self.element(id);
        defer testing.allocator.free(to);
        const answer = try self.harness.sendTo(.element_send_keys, to, text);
        defer answer.deinit();
        try testing.expectEqualStrings("null", try answer.data());
    }

    fn act(self: *Typed, id: []const u8, actions: []const u8) !void {
        const focused = try self.harness.eval(if (std.mem.eql(u8, id, "line")) "line.focus()" else "lines.focus()");
        testing.allocator.free(focused);
        const answer = try self.harness.send(.perform_actions, actions);
        defer answer.deinit();
        try testing.expectEqualStrings("null", try answer.data());
    }
};

const pressed = "keydown Enter Enter 0 13, keypress Enter Enter 0 13";
const sent = pressed ++ ", submit, keyup Enter Enter 0 13";
const broke = pressed ++ ", keyup Enter Enter 0 13";

fn byText() !void {
    var typed: Typed = try .start();
    defer typed.deinit();
    try typed.send("line", "{\"text\":\"\\uE006\"}");
    try typed.expect(sent, "return line.value", "\"\"");
    try typed.send("lines", "{\"text\":\"a\\uE006\"}");
    try typed.expect("keydown a KeyA 0 65, keypress a KeyA 0 97, keyup a KeyA 0 65, " ++ broke, "return lines.value", "\"a\\n\"");
    // The one beside the numbers, Keys.ENTER, says that it is there.
    try typed.send("line", "{\"text\":\"\\uE007\"}");
    try typed.expect("keydown Enter NumpadEnter 1 13, keypress Enter NumpadEnter 1 13, submit, keyup Enter NumpadEnter 1 13", "return line.value", "\"\"");
}

test "Element Send Keys sends a form with Keys.RETURN, and puts a new line into a text area" {
    try h.onFreshThread(byText);
}

const press = "{\"actions\":[{\"type\":\"key\",\"id\":\"k\",\"actions\":[{\"type\":\"keyDown\",\"value\":\"\\uE006\"},{\"type\":\"keyUp\",\"value\":\"\\uE006\"}]}]}";

fn byActions() !void {
    var typed: Typed = try .start();
    defer typed.deinit();
    try typed.act("line", press);
    try typed.expect(sent, "return line.value", "\"\"");
    try typed.act("lines", press);
    try typed.expect(broke, "return lines.value", "\"\\n\"");
}

test "a key source of Perform Actions presses Keys.RETURN as the key Enter" {
    try h.onFreshThread(byActions);
}
