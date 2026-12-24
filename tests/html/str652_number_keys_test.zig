//! The up and down arrows step a number field (HTML 4.10.5.1.12, which leaves the control to the
//! browser; GitHub #1035). The values are Firefox 162's, which are those of stepUp() and stepDown(),
//! and Chrome 160's but where a row says so (wpt-results/lanes/str652/fields-evidence/
//! numberkeys.txt).

const std = @import("std");
const testing = std.testing;
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

const script =
    \\globalThis.make = attributes => {
    \\  document.body.innerHTML = `<input id=d type=number ${attributes}><button id=after>after</button>`;
    \\  globalThis.log = [];
    \\  for (const kind of ['beforeinput', 'input', 'change']) d.addEventListener(kind, e => log.push(kind[0] + (e.inputType ? ' ' + e.inputType + ' ' + e.data : '')));
    \\  d.focus();
    \\};
    \\globalThis.said = () => d.value + log.splice(0).map(line => ' [' + line + ']').join('');
;

/// One key, and what the field says after it: its value, and the first letter of each event with the
/// kind of its input.
const Step = struct { []const u8, user_input.Modifiers, []const u8 };
const up = "ArrowUp";
const down = "ArrowDown";

/// The events of a step to `value`.
fn to(comptime value: []const u8) []const u8 {
    return value ++ " [b insertReplacementText " ++ value ++ "] [i insertReplacementText " ++ value ++ "] [c]";
}

fn expectSteps(page: helpers.Page, attributes: []const u8, steps: []const Step) !void {
    const source = try std.fmt.allocPrint(testing.allocator, "make(`{s}`)", .{attributes});
    defer testing.allocator.free(source);
    try page.run(source);
    var keyboard: user_input.Keyboard = .{};
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    for (steps, 0..) |step, i| {
        errdefer std.debug.print("{s}, step {d}\n", .{ attributes, i });
        const name, const modifiers, const expected = step;
        if (name[0] == '!') {
            try page.run(name[1..]);
        } else {
            const key: user_input.Key = .{ .key = name, .code = name, .text = if (name.len == 1) name else null };
            user_input.keyDown(&keyboard, document, key, modifiers);
            user_input.keyUp(&keyboard, document, key, modifiers);
        }
        const got = try page.evaluate("said()");
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
}

fn values() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    const Row = struct { []const u8, []const Step };
    for ([_]Row{
        .{ "value=4", &.{ .{ up, .{}, to("5") }, .{ down, .{}, to("4") }, .{ down, .{}, to("3") } } },
        // An empty one counts from 0, into the range.
        .{ "", &.{.{ up, .{}, to("1") }} },
        .{ "", &.{.{ down, .{}, to("-1") }} },
        .{ "min=5", &.{ .{ up, .{}, to("5") }, .{ up, .{}, to("6") } } },
        .{ "min=5", &.{.{ down, .{}, to("5") }} },
        .{ "max=-5", &.{ .{ down, .{}, to("-5") }, .{ down, .{}, to("-6") } } },
        .{ "min=-10 max=10 step=3", &.{.{ up, .{}, to("2") }} },
        .{ "min=-10 max=10 step=3", &.{.{ down, .{}, to("-1") }} },
        // Out of the range it comes back into it, and goes no further out. Chrome comes to 20 first.
        .{ "min=5 max=20 step=4 value=1", &.{ .{ down, .{}, "1" }, .{ up, .{}, to("5") }, .{ up, .{}, to("9") } } },
        .{ "min=5 max=20 step=4 value=40", &.{ .{ up, .{}, "40" }, .{ down, .{}, to("17") }, .{ down, .{}, to("13") } } },
        .{ "max=5 value=5", &.{ .{ up, .{}, "5" }, .{ down, .{}, to("4") } } },
        // Off the steps it goes to the next.
        .{ "min=0 step=10 value=14", &.{.{ up, .{}, to("20") }} },
        .{ "min=0 step=10 value=14", &.{.{ down, .{}, to("10") }} },
        .{ "step=any value=1.5", &.{ .{ up, .{}, to("2.5") }, .{ down, .{}, to("1.5") } } },
        .{ "step=any value=1.5 max=2", &.{ .{ up, .{}, to("2") }, .{ up, .{}, "2" } } },
        .{ "step=0.1 value=0.2", &.{ .{ up, .{}, to("0.3") }, .{ up, .{}, to("0.4") }, .{ up, .{}, to("0.5") } } },
        // No number is between them. Chrome goes to 5, and to 1.
        .{ "min=5 max=1 value=3", &.{ .{ up, .{}, "3" }, .{ down, .{}, "3" } } },
        // One more is the same number.
        .{ "value=1e20", &.{.{ up, .{}, "1e20" }} },
        .{ "value=1e3", &.{.{ up, .{}, to("1001") }} },
        // With a modifier too, on each platform.
        .{ "value=4", &.{ .{ up, .{ .shift = true }, to("5") }, .{ up, .{ .ctrl = true }, to("6") }, .{ down, .{ .alt = true }, to("5") }, .{ down, .{ .meta = true }, to("4") } } },
        .{ "value=4 readonly", &.{ .{ up, .{}, "4" }, .{ down, .{}, "4" } } },
    }) |row| try expectSteps(page, row[0], row[1]);
}

test "the arrows step a number into its range and by its step" {
    try helpers.onFreshThread(values);
}

fn events() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    try expectSteps(page, "value=4", &.{
        // The page takes the key, and then the edit.
        .{ "!d.onkeydown = e => e.preventDefault()", .{}, "4" },
        .{ up, .{}, "4" },
        .{ "!d.onkeydown = null; d.addEventListener('beforeinput', e => e.preventDefault(), { once: true })", .{}, "4" },
        .{ up, .{}, "4 [b insertReplacementText 5]" },
        .{ up, .{}, to("5") },
        // The caret is behind the number.
        .{ "1", .{}, "51 [b insertText 1] [i insertText 1]" },
        .{ up, .{}, to("52") },
        // The step has committed what was typed: the blur has nothing to say.
        .{ "!after.focus()", .{}, "52" },
    });
    // The page writes another number while it hears of the edit: what it has heard of is done.
    try expectSteps(page, "value=4", &.{
        .{ "!d.addEventListener('beforeinput', () => d.value = 40, { once: true })", .{}, "4" },
        .{ up, .{}, "5 [b insertReplacementText 5] [i insertReplacementText 5] [c]" },
    });
}

test "a step of a number is an edit that the page hears of and may cancel" {
    try helpers.onFreshThread(events);
}
