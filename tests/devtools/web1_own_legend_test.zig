//! A details element without a summary shows a line of the browser's in its place (HTML 4.11.1: "the user agent should provide its own legend (e.g.,
//! "Details")"), which opens and closes it, by a press and by the keyboard, as a summary does. (upstream: html/semantics/interactive-elements/
//! the-details-element/details-toggle-source.html)

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const harness = @import("cdpd1_harness.zig");
const Harness = harness.Harness;

/// (No double quotes and no number sign: the harness puts the URL into its JSON as it is.)
const page = "data:text/html,<!doctype html><style>body{margin:0;font:20px/40px monospace} details{width:400px}</style>" ++
    "<body><details id=bare>inside</details><details id=whole><summary id=legend>legend</summary>inside</details><details id=narrow style='width:max-content'></details>" ++
    "<script>var heard = []; for (const d of document.querySelectorAll('details')) d.ontoggle = (e) => heard.push(d.id + ' ' + e.newState); onclick = (e) => heard.push('click ' + e.target.id);" ++
    "var says = () => [bare.open, document.activeElement.id || 'none', bare.offsetHeight, heard.splice(0)].join();</script>";

const Fixture = struct {
    h: Harness = undefined,

    fn open(self: *Fixture) !void {
        try self.h.init(testing.allocator);
        errdefer self.h.deinit();
        try self.h.load(page);
    }

    fn says(self: *Fixture, source: []const u8) ![]const u8 {
        const h = &self.h;
        const got = try h.host.evaluate(h.allocator, h.tab, source, .{ .await_promise = true }, give_up.hostCall(give_up.default_ms));
        defer got.deinit(h.allocator);
        return h.arena().dupe(u8, got.json);
    }

    fn expect(self: *Fixture, expected: []const u8, source: []const u8) !void {
        const value = try std.fmt.allocPrint(self.h.arena(), "{{\"type\":\"string\",\"value\":\"{s}\"}}", .{expected});
        testing.expectEqualStrings(value, try self.says(source)) catch |err| {
            std.debug.print("{s}\n", .{source});
            return err;
        };
    }

    fn press(self: *Fixture, x: u32, y: u32) !void {
        for ([_][]const u8{ "mousePressed", "mouseReleased" }) |event| {
            _ = try self.h.call("Input.dispatchMouseEvent", try std.fmt.allocPrint(self.h.arena(), "{{\"type\":\"{s}\",\"x\":{d},\"y\":{d},\"button\":\"left\",\"clickCount\":1}}", .{ event, x, y }));
        }
    }

    fn key(self: *Fixture, name: []const u8, code: u32, letter: []const u8) !void {
        for ([_][]const u8{ "keyDown", "keyUp" }) |event| {
            const text = if (event[3] == 'D') letter else "";
            _ = try self.h.call("Input.dispatchKeyEvent", try std.fmt.allocPrint(self.h.arena(), "{{\"type\":\"{s}\",\"key\":\"{s}\",\"code\":\"{s}\",\"windowsVirtualKeyCode\":{d},\"text\":\"{s}\"}}", .{ event, name, if (code == 32) "Space" else name, code, text }));
        }
    }

    /// `says()` once the toggle event has come.
    fn state(self: *Fixture, expected: []const u8) !void {
        try self.expect(expected, "new Promise(done => setTimeout(() => done(says())))");
    }
};

test "a press of the line opens and closes the element, and one of what is in it does not" {
    var fixture: Fixture = .{};
    try fixture.open();
    defer fixture.h.deinit();
    try fixture.expect("40,40", "[bare.offsetHeight, whole.offsetHeight].join()");
    try fixture.press(30, 20);
    try fixture.state("true,bare,80,click bare,bare open");
    try fixture.press(30, 60);
    try fixture.state("true,none,80,click bare");
    // (The line is as wide as the element.)
    try fixture.press(390, 20);
    try fixture.state("false,bare,40,click bare,bare closed");
    // What script does with it is no press of the line.
    try fixture.expect("false", "bare.click(), heard.length = 0, String(bare.open)");
    try fixture.expect("none", "document.activeElement.blur(), bare.focus(), document.activeElement.id || 'none'");
}

test "the keyboard comes to the line and opens it" {
    var fixture: Fixture = .{};
    try fixture.open();
    defer fixture.h.deinit();
    try fixture.key("Tab", 9, "");
    try fixture.state("false,bare,40,");
    try fixture.expect("true,-1", "[bare.matches(':focus-visible'), bare.tabIndex].join()");
    try fixture.key("Enter", 13, "\\r");
    try fixture.state("true,bare,80,click bare,bare open");
    try fixture.key(" ", 32, " ");
    try fixture.state("false,bare,40,click bare,bare closed");
    try fixture.key("Tab", 9, "");
    try fixture.state("false,legend,40,");
}

test "the line is there as long as there is no summary, and a page cannot name it" {
    var fixture: Fixture = .{};
    try fixture.open();
    defer fixture.h.deinit();
    // As wide as the mark and the word.
    try fixture.expect("true", "String(narrow.offsetWidth > 60 && narrow.offsetWidth < 200)");
    try fixture.expect("80,40", "(() => { const own = Object.assign(document.createElement('summary'), { innerHTML: 'two<br>lines' }); bare.append(own); const high = bare.offsetHeight; own.remove(); return [high, bare.offsetHeight].join(); })()");
    try fixture.press(30, 20);
    try fixture.state("true,bare,80,click bare,bare open");
    try fixture.expect("false,", "[CSS.supports('selector(details::-internal-legend)'), getComputedStyle(bare, '::-internal-legend').content].join()");
    // (A rule for it is none, as one for any name that no browser knows.)
    try fixture.expect("0,40", "(() => { const own = document.head.appendChild(document.createElement('style')); own.textContent = 'details::-internal-legend { display: none; height: 300px }'; bare.open = false; return [own.sheet.cssRules.length, bare.offsetHeight].join(); })()");
    // What the element says itself goes into the line by inheritance alone.
    try fixture.expect("60,40", "(() => { bare.style.cssText = 'line-height: 60px; list-style: none'; const high = bare.offsetHeight; bare.style.cssText = ''; return [high, bare.offsetHeight].join(); })()");
    try fixture.expect("", "[bare.innerText.includes('Details') ? 'Details' : ''].join()");
}

test "the accessibility tree has it as a disclosure triangle" {
    var fixture: Fixture = .{};
    try fixture.open();
    defer fixture.h.deinit();
    const answer = try fixture.h.call("Accessibility.getFullAXTree", "{}");
    const text = try std.json.Stringify.valueAlloc(fixture.h.arena(), answer, .{});
    try testing.expectEqual(@as(usize, 3), std.mem.count(u8, text, "\"DisclosureTriangle\""));
    try testing.expect(std.mem.indexOf(u8, text, "\"value\":\"Details\"") != null);
}
