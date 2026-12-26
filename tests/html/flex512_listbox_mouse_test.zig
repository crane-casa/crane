//! What a mouse and a finger do in a list box: which rows are chosen, what the page hears and when, and how the box scrolls (HTML 4.10.7, which leaves all of it
//! to the browser; GitHub #1403).
//!
//! The rows are Chrome for Testing 160's, Firefox 162's and WebKit 27.2's, asked by Playwright's mouse on Linux on December 26, 2026, which agree but where a row
//! says so. The options are 13 pixels high.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const pointer_point = html.pointer_point;

/// put(): a page. told(): what was heard since, which options are chosen, and what the box begins with if that is not its first row.
const setup =
    \\document.head.innerHTML = '<style>* { margin: 0 } body { font: 10px/12px Ahem; padding: 20px; height: 500px } select { font: inherit; display: block; width: 100px }</style>';
    \\const short = { pointerdown: 'pd', mousedown: 'md', pointerup: 'pu', mouseup: 'mu' };
    \\globalThis.list = (n) => Array.from({ length: n }, (_, i) => `<option id=o${i} value=${i}>row ${i}</option>`).join('');
    \\globalThis.put = (markup) => { document.body.innerHTML = markup; globalThis.heard = []; globalThis.s = document.getElementById('s'); };
    \\globalThis.chosen = () => { const l = [...s.selectedOptions].map((o) => o.value); return l.length > 4 && +l.at(-1) - +l[0] === l.length - 1 ? `${l[0]} to ${l.at(-1)}` : l.join(' ') || 'none'; };
    \\for (const type of ['pointerdown', 'mousedown', 'pointerup', 'mouseup', 'click', 'dblclick', 'input', 'change', 'focus', 'selectstart', 'dragstart']) addEventListener(type, (e) => { if (e.target !== document && e.target !== window) heard.push((short[type] ?? type) + '@' + (e.target.id || e.target.localName) + (/input|change/.test(type) ? '=' + chosen() : '')); }, true);
    \\globalThis.told = () => `${heard.splice(0).join(' ')} | ${chosen()}${s.scrollTop ? ', from ' + s.scrollTop / 13 : ''}`.trim();
    \\globalThis.where = (id, x, y) => { const r = document.getElementById(id).getBoundingClientRect(); return (r.x + (x || r.width / 2)) + ' ' + (r.y + (y || r.height / 2)); };
;

const Hand = struct {
    page: helpers.Page,
    mouse: user_input.Pointer = .{},
    keyboard: user_input.Keyboard = .{},

    fn document(self: *const Hand) !*runtime.Instance {
        return (self.page.browser.current_context orelse return error.NoPage).document_instance orelse error.NoDocument;
    }

    /// The pointer goes to the middle of an element, or `x` and `y` from its corner ("s 120 5").
    fn move(self: *Hand, to: []const u8, modifiers: user_input.Modifiers) !void {
        var words = std.mem.splitScalar(u8, to, ' ');
        const id = words.next().?;
        var buffer: [128]u8 = undefined;
        const found = try self.page.evaluate(try std.fmt.bufPrint(&buffer, "where('{s}', {s}, {s})", .{ id, words.next() orelse "0", words.next() orelse "0" }));
        defer testing.allocator.free(found);
        var parts = std.mem.splitScalar(u8, found, ' ');
        const x = try std.fmt.parseFloat(f64, parts.next().?);
        const y = try std.fmt.parseFloat(f64, parts.next().?);
        const top = try self.document();
        self.mouse.place(.{ .origin = .of((try interfaces.Document.get_documentElement(top)).?), .x = x, .y = y, .from_viewport = true });
        user_input.pointerMove(&self.mouse, pointer_point.elementAt(top, .{ .x = x, .y = y }) orelse return error.NothingThere, modifiers);
    }

    /// "Control+Shift+click o5", "press o1", "move s 20 300", "release", or a script.
    fn act(self: *Hand, step: []const u8) !void {
        var modifiers: user_input.Modifiers = .{};
        var left = step;
        while (true) {
            if (after(left, "Control+")) |rest| {
                left = rest;
                if (user_input.commandKeyIsMeta()) modifiers.meta = true else modifiers.ctrl = true;
            } else if (after(left, "Shift+")) |rest| {
                left = rest;
                modifiers.shift = true;
            } else break;
        }
        if (after(left, "move ")) |to| return self.move(to, modifiers);
        if (after(left, "press ")) |to| {
            try self.move(to, modifiers);
            return user_input.pointerDown(&self.mouse, 0, modifiers);
        }
        if (after(left, "click ")) |to| {
            try self.move(to, modifiers);
            user_input.pointerDown(&self.mouse, 0, modifiers);
            return user_input.pointerUp(&self.mouse, 0, modifiers);
        }
        if (after(left, "right ")) |to| {
            try self.move(to, modifiers);
            user_input.pointerDown(&self.mouse, 2, modifiers);
            return user_input.pointerUp(&self.mouse, 2, modifiers);
        }
        if (after(left, "tap ")) |to| {
            const target = (try interfaces.Document.call_getElementById(try self.document(), runtime.DOMString.initInterned(to))) orelse return error.NoElement;
            var tip: user_input.Pointer = .{ .pointer_id = 2, .pointer_type = .touch, .touch_hit = .of(target), .touch_change = .pressed };
            user_input.touchFrame(&.{&tip}, .{});
            tip.touch_change = .released;
            user_input.touchFrame(&.{&tip}, .{});
            return self.page.settle();
        }
        if (std.mem.eql(u8, left, "release")) return user_input.pointerUp(&self.mouse, 0, modifiers);
        if (after(left, "key ")) |name| {
            const top = try self.document();
            const key: user_input.Key = .{ .key = name, .code = name, .text = null };
            user_input.keyDown(&self.keyboard, top, key, modifiers);
            return user_input.keyUp(&self.keyboard, top, key, modifiers);
        }
        try self.page.run(left);
    }

    fn after(text: []const u8, start: []const u8) ?[]const u8 {
        return if (std.mem.startsWith(u8, text, start)) text[start.len..] else null;
    }
};

const Scene = struct { []const u8, []const [2][]const u8 };

fn play(scenes: []const Scene) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    var hand: Hand = .{ .page = try helpers.Page.open() };
    defer hand.page.close();
    try hand.page.run(setup);
    var wrong: usize = 0;
    for (scenes) |scene| {
        const markup, const steps = scene;
        const source = try std.fmt.allocPrint(testing.allocator, "put(`{s}`)", .{markup});
        defer testing.allocator.free(source);
        try hand.page.run(source);
        hand.mouse = .{};
        for (steps) |step| {
            const what, const wanted = step;
            try hand.act(what);
            const got = try hand.page.evaluate("told()");
            defer testing.allocator.free(got);
            if (std.mem.eql(u8, got, wanted)) continue;
            wrong += 1;
            std.debug.print("{s}\n{s}\n    is     \"{s}\"\n    wanted \"{s}\"\n", .{ markup, what, got, wanted });
        }
    }
    try testing.expectEqual(0, wrong);
}

fn one() !void {
    try play(&.{
        .{
            "<select id=s size=6>${list(12)}</select>",
            &.{
                .{ "click o2", "pd@o2 md@o2 focus@s pu@o2 mu@o2 input@s=2 change@s=2 click@o2 | 2" },
                .{ "click o2", "pd@o2 md@o2 pu@o2 mu@o2 click@o2 | 2" },
                // A key held down has no say.
                .{ "Control+click o4", "pd@o4 md@o4 pu@o4 mu@o4 input@s=4 change@s=4 click@o4 | 4" },
                .{ "Control+click o4", "pd@o4 md@o4 pu@o4 mu@o4 click@o4 | 4" },
                .{ "Shift+click o1", "pd@o1 md@o1 pu@o1 mu@o1 input@s=1 change@s=1 click@o1 | 1" },
                .{ "right o3", "pd@o3 md@o3 pu@o3 mu@o3 | 1" },
                // The choice goes with the pointer.
                .{ "press o1", "pd@o1 md@o1 | 1" },
                .{ "move o3", "| 3" },
                .{ "move o2", "| 2" },
                .{ "release", "pu@o2 mu@o2 input@s=2 change@s=2 click@s | 2" },
                .{ "press o4", "pd@o4 md@o4 | 4" },
                .{ "move o1", "| 1" },
                // Beside the box nothing changes.
                .{ "move s 200 35", "| 1" },
                // (In Chrome and WebKit the click comes first here, and in Firefox all of it goes to the select.)
                .{ "release", "pu@body mu@body input@s=1 change@s=1 click@body | 1" },
                // Back to what was chosen before the press: nothing to tell.
                .{ "press o4", "pd@o4 md@o4 | 4" },
                .{ "move o1", "| 1" },
                .{ "release", "pu@o1 mu@o1 click@s | 1" },
            },
        },
    });
}

test "a mouse in a list box with one choice: the row that is pressed is chosen, and that which the pointer goes on to" {
    try helpers.onFreshThread(one);
}

fn many() !void {
    try play(&.{
        .{
            "<select id=s size=6 multiple>${list(12)}</select>",
            &.{
                .{ "click o2", "pd@o2 md@o2 focus@s pu@o2 mu@o2 input@s=2 change@s=2 click@o2 | 2" },
                .{ "click o2", "pd@o2 md@o2 pu@o2 mu@o2 click@o2 | 2" },
                .{ "click o4", "pd@o4 md@o4 pu@o4 mu@o4 input@s=4 change@s=4 click@o4 | 4" },
                .{ "Control+click o1", "pd@o1 md@o1 pu@o1 mu@o1 input@s=1 4 change@s=1 4 click@o1 | 1 4" },
                .{ "Control+click o4", "pd@o4 md@o4 pu@o4 mu@o4 input@s=1 change@s=1 click@o4 | 1" },
                // From the last one that was pressed, chosen or not.
                .{ "Shift+click o3", "pd@o3 md@o3 pu@o3 mu@o3 input@s=3 4 change@s=3 4 click@o3 | 3 4" },
                .{ "Shift+click o0", "pd@o0 md@o0 pu@o0 mu@o0 input@s=0 to 4 change@s=0 to 4 click@o0 | 0 to 4" },
                // Firefox, and the keys in all three; with the mouse 4 5 in Chrome and WebKit.
                .{ "Control+Shift+click o5", "pd@o5 md@o5 pu@o5 mu@o5 input@s=0 to 5 change@s=0 to 5 click@o5 | 0 to 5" },
                .{ "right o1", "pd@o1 md@o1 pu@o1 mu@o1 | 0 to 5" },
                .{ "press o1", "pd@o1 md@o1 | 1" },
                .{ "move o3", "| 1 2 3" },
                .{ "move o2", "| 1 2" },
                .{ "release", "pu@o2 mu@o2 input@s=1 2 change@s=1 2 click@s | 1 2" },
                // With Control the others stay as they are, and come back behind the pointer.
                .{ "Control+press o5", "pd@o5 md@o5 | 1 2 5" },
                .{ "Control+move o3", "| 1 to 5" },
                .{ "Control+move o0", "| 0 to 5" },
                .{ "Control+move o4", "| 1 2 4 5" },
                .{ "Control+release", "pu@o4 mu@o4 input@s=1 2 4 5 change@s=1 2 4 5 click@s | 1 2 4 5" },
                .{ "Control+press o4", "pd@o4 md@o4 | 1 2 5" },
                .{ "Control+move o2", "| 1 5" },
                .{ "Control+move o3", "| 1 2 5" },
                .{ "Control+release", "pu@o3 mu@o3 input@s=1 2 5 change@s=1 2 5 click@s | 1 2 5" },
            },
        },
    });
}

test "a mouse in a list box with many choices: Shift, Control, both, and a range that goes with the pointer" {
    try helpers.onFreshThread(many);
}

const grouped = "<select id=s size=8 style='height: 150px; padding: 5px'><option id=a value=a>one<option id=b value=b disabled>two<optgroup id=g label=group><option id=c value=c>three<option id=d value=d>four</optgroup><optgroup id=h label=other disabled><option id=e value=e>five</optgroup><option id=f value=f>six</select>";

fn nothingToChoose() !void {
    try play(&.{
        .{
            grouped,
            &.{
                .{ "click a", "pd@a md@a focus@s pu@a mu@a input@s=a change@s=a click@a | a" },
                // (As in Firefox: in Chrome and WebKit nobody hears the mouse there.)
                .{ "click b", "pd@b md@b pu@b mu@b | a" },
                .{ "click g 10 5", "pd@g md@g pu@g mu@g click@g | a" },
                .{ "click e", "pd@e md@e pu@e mu@e | a" },
                .{ "click s 20 145", "pd@s md@s pu@s mu@s click@s | a" },
                .{ "click s 3 3", "pd@s md@s pu@s mu@s click@s | a" },
                .{ "press c", "pd@c md@c | c" },
                .{ "move b", "| c" },
                .{ "move g 10 5", "| c" },
                .{ "move a", "| a" },
                .{ "release", "pu@a mu@a click@s | a" },
            },
        },
        .{
            "<select id=s multiple" ++ grouped["<select id=s".len..],
            &.{
                .{ "press a", "pd@a md@a focus@s | a" },
                .{ "move f", "| a c d f" },
                .{ "release", "pu@f mu@f input@s=a c d f change@s=a c d f click@s | a c d f" },
                // (In Chrome and WebKit a range from the last press.)
                .{ "press s 20 145", "pd@s md@s | a c d f" },
                .{ "move d", "| a c d f" },
                .{ "release", "pu@d mu@d click@s | a c d f" },
            },
        },
        // The select is disabled: it scrolls all the same.
        .{ "<select id=s size=6 disabled>${list(12)}</select>", &.{
            .{ "click o2", "pd@o2 md@o2 pu@o2 mu@o2 | none" },
            .{ "s.scrollTop = 26", "| none, from 2" },
        } },
        .{
            "<select id=s size=6 multiple>${list(12)}</select>",
            &.{
                .{ "s.onmousedown = (e) => e.preventDefault()", "| none" },
                .{ "click o2", "pd@o2 md@o2 pu@o2 mu@o2 click@o2 | none" },
                .{ "s.onmousedown = null; s.onpointerdown = (e) => e.preventDefault()", "| none" },
                .{ "click o3", "pd@o3 pu@o3 click@o3 | none" },
                // It is chosen by then, and nobody is told.
                .{ "s.onpointerdown = null; s.onmouseup = (e) => e.preventDefault()", "| none" },
                .{ "click o4", "pd@o4 md@o4 focus@s pu@o4 mu@o4 click@o4 | 4" },
            },
        },
    });
}

test "a press in a list box where there is nothing to choose, and one that the page keeps for itself" {
    try helpers.onFreshThread(nothingToChoose);
}

fn beyond() !void {
    try play(&.{
        .{
            "<select id=s size=6>${list(24)}</select>",
            &.{
                .{ "press o1", "pd@o1 md@o1 focus@s | 1" },
                // Under the box by three rows: the third that did not show. (The browsers scroll on by the clock.)
                .{ "move s 20 110", "| 8, from 3" },
                .{ "move s 20 110", "| 11, from 6" },
                .{ "move s 20 400", "| 23, from 18" },
                .{ "move s 20 -5", "| 17, from 17" },
                .{ "move s 20 -18", "| 15, from 15" },
                .{ "s.scrollTop = 0", "| 15" },
                .{ "move s 300 110", "| 8, from 3" },
                .{ "release", "pu@body mu@body input@s=8 change@s=8 click@body | 8, from 3" },
                // A row that shows in part is brought into view as it is pressed.
                .{ "s.scrollTop = 9.75", "| 8, from 0.75" },
                .{ "click o6", "pd@o6 md@o6 pu@o6 mu@o6 input@s=6 change@s=6 click@o6 | 6, from 1" },
            },
        },
        // The page has the box show what has no room in it. It scrolls all the same, as in Firefox and Safari; in Chrome nothing brings the last row into view
        // that way (docs/deviations.md).
        .{
            "<select id=s size=6 style='overflow: visible'>${list(24)}</select>",
            &.{
                .{ "click o1", "pd@o1 md@o1 focus@s pu@o1 mu@o1 input@s=1 change@s=1 click@o1 | 1" },
                .{ "key End", "input@s=23 change@s=23 | 23, from 18" },
                .{ "key Home", "input@s=0 change@s=0 | 0" },
                .{ "press o1", "pd@o1 md@o1 | 1" },
                .{ "move s 20 110", "| 8, from 3" },
            },
        },
    });
}

test "a pointer that goes beyond a list box with its button down scrolls it" {
    try helpers.onFreshThread(beyond);
}

fn finger() !void {
    try play(&.{
        .{ "<select id=s size=6 multiple>${list(12)}</select>", &.{
            .{ "tap o1", "pd@o1 pu@o1 md@o1 focus@s mu@o1 input@s=1 change@s=1 click@o1 | 1" },
            .{ "tap o3", "pd@o3 pu@o3 md@o3 mu@o3 input@s=1 3 change@s=1 3 click@o3 | 1 3" },
            .{ "tap o1", "pd@o1 pu@o1 md@o1 mu@o1 input@s=3 change@s=3 click@o1 | 3" },
        } },
        .{ "<select id=s size=6>${list(12)}</select>", &.{
            .{ "tap o1", "pd@o1 pu@o1 md@o1 focus@s mu@o1 input@s=1 change@s=1 click@o1 | 1" },
            .{ "tap o3", "pd@o3 pu@o3 md@o3 mu@o3 input@s=3 change@s=3 click@o3 | 3" },
        } },
    });
}

test "a finger in a list box takes a row to those that are chosen, or from them (Chrome)" {
    try helpers.onFreshThread(finger);
}
