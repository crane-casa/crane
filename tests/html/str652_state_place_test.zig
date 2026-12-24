//! A state that a rule reads moves boxes for the next question of where things are: the
//! rectangle that a script asks for, and what a pointer hits (GitHub #1053). Once a page
//! had been laid out, nothing told the layout of a :hover, a :focus or a :popover-open, and
//! a menu that one of them showed had no box until something else changed.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

fn documentOf(page: helpers.Page) *runtime.Instance {
    return page.browser.current_context.?.document_instance.?;
}

fn byId(page: helpers.Page, id: []const u8) !*runtime.Instance {
    return (try interfaces.Document.call_getElementById(documentOf(page), runtime.DOMString.initInterned(id))) orelse error.NoElement;
}

/// The id of what a pointer hits at 250,50, where #sub is while it is shown.
fn hit(page: helpers.Page) ![]const u8 {
    const element = html.pointer_point.elementAt(documentOf(page), .{ .x = 250, .y = 50 }) orelse return "nothing";
    const id = try interfaces.Element.get_id(element);
    return if (id.asSlice().len == 0) "another" else id.asSlice();
}

const styles =
    \\* { margin: 0; padding: 0; border: 0 } #under, #sub { position: absolute; left: 200px; top: 0; width: 100px; height: 100px }
    \\#under { z-index: -1 } #sub { display: none } .row { position: absolute; left: 0; width: 100px; height: 20px }
;
const body =
    \\<div id=outer><div id=button class=row>button</div><input id=field class=row style="top: 30px"><div id=target class=row style="top: 60px">target</div>
    \\<label id=label for=check class=row style="top: 90px">label</label><input type=checkbox id=check class=row style="top: 120px"><div id=sub>sub</div></div>
    \\<div id=under></div><div id=away class=row style="top: 200px">away</div><div id=pop popover style="inset: auto; left: 0; top: 230px">pop <i id=inner>inner</i></div>
    \\<div id=far class=row style="top: 260px"><label id=second for=check>far</label></div>
;

const Action = enum { hover_button, hover_label, hover_away, press_button, press_away, press_label, remove_label, hover_second, press_second, remove_second, let_go, focus_field, blur, focus_deep, remove_deep, target, no_target, key, press_field, show, hide, hover_inner, focus_inner };

const Hand = struct {
    page: helpers.Page,
    mouse: user_input.Pointer = .{},
    keyboard: user_input.Keyboard = .{},

    fn over(self: *Hand, id: []const u8) !void {
        user_input.pointerMove(&self.mouse, try byId(self.page, id), .{});
    }

    fn do(self: *Hand, action: Action) !void {
        switch (action) {
            .hover_button => try self.over("button"),
            .hover_label => try self.over("label"),
            .hover_away => try self.over("away"),
            .hover_inner => try self.over("inner"),
            .press_button => {
                try self.over("button");
                user_input.pointerDown(&self.mouse, 0, .{});
            },
            // Let go where it is, so that the press alone has moved.
            .press_away => {
                user_input.pointerUp(&self.mouse, 0, .{});
                try self.over("button");
            },
            .press_label => {
                try self.over("label");
                user_input.pointerDown(&self.mouse, 0, .{});
            },
            .remove_label => try self.page.run("label.remove()"),
            .hover_second => try self.over("second"),
            .press_second => {
                try self.over("second");
                user_input.pointerDown(&self.mouse, 0, .{});
            },
            .remove_second => try self.page.run("second.remove()"),
            .press_field => {
                try self.over("field");
                user_input.pointerDown(&self.mouse, 0, .{});
                user_input.pointerUp(&self.mouse, 0, .{});
            },
            .let_go => user_input.pointerUp(&self.mouse, 0, .{}),
            .key => {
                const key: user_input.Key = .{ .key = "x", .code = "KeyX", .key_code = 88, .text = "x" };
                user_input.keyDown(&self.keyboard, documentOf(self.page), key, .{});
                user_input.keyUp(&self.keyboard, documentOf(self.page), key, .{});
            },
            .focus_field => try self.page.run("field.focus()"),
            .focus_deep => try self.page.run("sub.previousElementSibling.insertAdjacentHTML('beforebegin', '<span id=box><input id=deep></span>'); deep.focus()"),
            .remove_deep => try self.page.run("deep.remove()"),
            .focus_inner => try self.page.run("inner.tabIndex = -1; inner.focus()"),
            .blur => try self.page.run("document.activeElement.blur()"),
            .target => try self.page.run("location.hash = 'target'"),
            .no_target => try self.page.run("location.hash = ''"),
            .show => try self.page.run("pop.showPopover()"),
            .hide => try self.page.run("pop.hidePopover()"),
        }
    }
};

/// A page with `rule`, which shows #sub: where each action leaves #sub. The pointer's hit asks
/// it of one page, and a script's rectangle of another.
fn follows(rule: []const u8, steps: []const struct { Action, bool }) !void {
    const arena = testing.allocator;
    const markup = try std.fmt.allocPrint(arena, "document.body.innerHTML = `<style>{s} {s} {{ display: block }}</style>{s}`; globalThis.box = () => {{ const r = sub.getBoundingClientRect(); return [r.x, r.y, r.width, r.height].join(); }};", .{ styles, rule, body });
    defer arena.free(markup);
    for ([_]enum { pointer, script }{ .pointer, .script }) |asked_by| {
        const page = try helpers.Page.open();
        defer page.close();
        try page.run(markup);
        var hand: Hand = .{ .page = page };
        // Laid out, and not shown.
        try testing.expectEqualStrings("under", try hit(page));
        for (steps, 0..) |step, i| {
            errdefer std.debug.print("{s}, step {d}, {t}, asked by the {t}\n", .{ rule, i, step[0], asked_by });
            try hand.do(step[0]);
            switch (asked_by) {
                .pointer => try testing.expectEqualStrings(if (step[1]) "sub" else "under", try hit(page)),
                .script => {
                    const got = try page.evaluate("box()");
                    defer testing.allocator.free(got);
                    try testing.expectEqualStrings(if (step[1]) "200,0,100,100" else "0,0,0,0", got);
                },
            }
        }
    }
}

test "what a hover shows is at its place at once, and gone at once, however the rule comes from it to the box" {
    const on_and_off = [_]struct { Action, bool }{ .{ .hover_button, true }, .{ .hover_away, false }, .{ .hover_button, true }, .{ .hover_away, false } };
    // Beside it, below it, next to it, above it, and by what it is not.
    try inPages(&.{ "#button:hover ~ #sub", "#outer:hover #sub", "#outer:hover > #sub", "#outer:has(#button:hover) > #sub", ":root:has(.row:hover:not(#away)) #sub", "body:not(:has(#away:hover)):has(:hover) #sub" }, &on_and_off);
}

test "the states that go with a hover show their boxes: a press's, and a label's at its control" {
    try inPages(&.{ "#button:active ~ #sub", "#outer:active #sub" }, &.{ .{ .hover_button, false }, .{ .press_button, true }, .{ .let_go, false }, .{ .press_button, true }, .{ .let_go, false } });
    try inPages(&.{"#check:hover ~ #sub"}, &.{ .{ .hover_label, true }, .{ .hover_button, false }, .{ .hover_label, true }, .{ .hover_away, false } });
}

test "a label that leaves the page takes the hover and the press from its control" {
    try inPages(&.{"#check:hover ~ #sub"}, &.{ .{ .hover_label, true }, .{ .remove_label, false }, .{ .hover_away, false } });
    try inPages(&.{"#check:active ~ #sub"}, &.{ .{ .press_label, true }, .{ .remove_label, false }, .{ .let_go, false } });
    // One that is far from its control, so that nothing beside that is laid out for its removal.
    try inPages(&.{"#check:hover ~ #sub"}, &.{ .{ .hover_second, true }, .{ .remove_second, false }, .{ .hover_away, false } });
    try inPages(&.{"#check:active ~ #sub"}, &.{ .{ .press_second, true }, .{ .remove_second, false }, .{ .let_go, false } });
}

test "what the focus shows is at its place at once" {
    try inPages(&.{ "#field:focus ~ #sub", "#outer:focus-within #sub", "#outer:has(:focus) #sub" }, &.{ .{ .focus_field, true }, .{ .blur, false }, .{ .focus_field, true }, .{ .key, true }, .{ .blur, false } });
    // A field shows that it has the focus however it came to it, a button after a key alone.
    try inPages(&.{"#outer:focus-visible #sub, #outer:has(:focus-visible) #sub"}, &.{ .{ .press_field, true }, .{ .blur, false }, .{ .focus_field, true }, .{ .blur, false } });
}

test "what is above a focused element that leaves the page is under the focus no more" {
    try inPages(&.{ "#outer:focus-within #sub", "#box:focus-within ~ #sub", "#outer:has(:focus) #sub" }, &.{ .{ .focus_deep, true }, .{ .remove_deep, false }, .{ .hover_away, false } });
}

test "what an address's target shows is at its place at once" {
    try inPages(&.{ "#target:target ~ #sub", "#outer:has(:target) > #sub" }, &.{ .{ .target, true }, .{ .no_target, false }, .{ .target, true }, .{ .no_target, false } });
}

test "what a popover shows is at its place at once, and what is in it is under none of the page's hovers" {
    try inPages(&.{ ":root:has(#pop:popover-open) #sub", ":root:has(:popover-open) #sub" }, &.{ .{ .show, true }, .{ .hide, false }, .{ .show, true }, .{ .hide, false } });
    // Selectors 4, 9: the states of what is above a popover end at it.
    try inPages(&.{"body:hover #sub"}, &.{ .{ .hover_button, true }, .{ .show, true }, .{ .hover_inner, false }, .{ .hover_button, true }, .{ .hover_inner, false }, .{ .hide, true } });
    try inPages(&.{"body:focus-within #sub"}, &.{ .{ .focus_field, true }, .{ .show, true }, .{ .focus_inner, false }, .{ .focus_field, true }, .{ .hide, true } });
}

/// Components, each with a rule in its own sheet for a state of its host: how high it is without
/// the state, and with it.
const components = [_]struct { css: []const u8, press: bool = false, without: []const u8, with: []const u8 }{
    .{ .css = ":host(:hover) { padding-top: 30px }", .without = "5", .with = "35" },
    .{ .css = ":host(:hover) .in { height: 30px }", .without = "5", .with = "30" },
    .{ .css = ":host(:not(:hover)) .in { height: 30px }", .without = "30", .with = "5" },
    .{ .css = ":host(.named:hover) .in { height: 30px }", .without = "5", .with = "30" },
    .{ .css = ":host(:hover) ::slotted(p) { height: 25px }", .without = "5", .with = "30" },
    .{ .css = ":host(:hover)::before { content: ''; display: block; height: 10px }", .without = "5", .with = "15" },
    .{ .css = ":host(:active) .in { height: 30px }", .press = true, .without = "5", .with = "30" },
    .{ .css = ":host(:active) { padding-top: 30px }", .press = true, .without = "5", .with = "35" },
};

fn hosts() !void {
    for (components) |component| {
        errdefer std.debug.print("{s}\n", .{component.css});
        const page = try helpers.Page.open();
        defer page.close();
        const setup = try std.fmt.allocPrint(testing.allocator,
            \\document.body.innerHTML = '<style>p {{ margin: 0 }}</style><div class=around><div id=host class=named><p></p></div></div><div id=away>away</div>';
            \\host.attachShadow({{ mode: 'open' }}).innerHTML = `<style>.in {{ height: 5px }} {s}</style><div class=in></div><slot></slot>`;
            \\globalThis.height = () => host.getBoundingClientRect().height;
        , .{component.css});
        defer testing.allocator.free(setup);
        try page.run(setup);
        var hand: Hand = .{ .page = page };
        for (0..2) |_| {
            try hand.over("away");
            try expectHeight(page, component.without);
            try hand.over("host");
            if (component.press) {
                try expectHeight(page, component.without);
                user_input.pointerDown(&hand.mouse, 0, .{});
            }
            try expectHeight(page, component.with);
            if (component.press) user_input.pointerUp(&hand.mouse, 0, .{});
            if (component.press) try expectHeight(page, component.without);
        }
    }
}

fn expectHeight(page: helpers.Page, expected: []const u8) !void {
    const got = try page.evaluate("height()");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

test "a component's own rule for a hover or a press of its host moves its boxes at once" {
    try helpers.onFreshThread(hosts);
}

test "a state that comes and goes between two reads of a style leaves the style that was read" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            try goesByUnread("#button:hover { color: red }", &.{ .hover_button, .hover_away });
            try goesByUnread("#outer:hover > #button { color: red }", &.{ .hover_label, .hover_away });
            try goesByUnread("#outer:has(#label:hover) > #button { color: red }", &.{ .hover_label, .hover_away });
            try goesByUnread("#button:hover, #button:active, #outer:focus-within #button { color: red }", &.{ .press_button, .let_go, .hover_away, .focus_field, .blur });
            try goesByUnread("#outer:focus-within #button { color: red }", &.{ .focus_field, .blur });
        }
    }.run);
}

fn goesByUnread(comptime rule: []const u8, actions: []const Action) !void {
    errdefer std.debug.print("{s}\n", .{rule});
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = `<style>" ++ styles ++ rule ++ "</style>" ++ body ++ "`; globalThis.colour = () => getComputedStyle(button).color;");
    var hand: Hand = .{ .page = page };
    try testing.expectEqualStrings("under", try hit(page));
    try hand.do(.hover_away);
    // Read so often that the last takes for granted what the ones before found.
    for (0..4) |_| try expectColour(page, "rgb(0, 0, 0)");
    for (0..2) |_| {
        for (actions) |action| try hand.do(action);
        for (0..4) |_| try expectColour(page, "rgb(0, 0, 0)");
    }
}

test "a style that was made again while a state had moved is not the one that was read before, once the state is back" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            for ([_]Between{ .layout, .update }) |between| {
                errdefer std.debug.print("made again by a {t}\n", .{between});
                try goesByRead("#button:hover { color: red; padding: 1px }", .hover_button, .hover_away, between);
                try goesByRead("#outer:hover > #button { color: red; padding: 1px }", .hover_label, .hover_away, between);
                try goesByRead("#button:active { color: red; padding: 1px }", .press_button, .press_away, between);
                try goesByRead("#outer:focus-within #button { color: red; padding: 1px }", .focus_field, .blur, between);
                try goesByRead("#target:target ~ #button, #outer:has(:target) > #button { color: red; padding: 1px }", .target, .no_target, between);
            }
        }
    }.run);
}

/// Who makes the styles again in between, without a script that asks for one: a layout, or the update of the
/// rendering in a page that declares a transition and that nobody has laid out.
const Between = enum { layout, update };

/// The colour of a button is read until nothing of its style is looked at any more; the state comes, and the
/// style is made again; the state goes, and the colour is read.
fn goesByRead(comptime rule: []const u8, there: Action, back: Action, between: Between) !void {
    errdefer std.debug.print("{s}\n", .{rule});
    const page = try helpers.Page.open();
    defer page.close();
    const more = if (between == .update) " #far { transition: margin-left 1ms }" else "";
    const markup = try std.fmt.allocPrint(testing.allocator, "document.body.innerHTML = `<style>" ++ styles ++ rule ++ "{s}</style>" ++ body ++ "`; globalThis.colour = () => getComputedStyle(button).color;", .{more});
    defer testing.allocator.free(markup);
    try page.run(markup);
    var hand: Hand = .{ .page = page };
    if (between == .layout) try testing.expectEqualStrings("under", try hit(page));
    try hand.do(back);
    try page.settle();
    for (0..2) |_| {
        for (0..4) |_| try expectColour(page, "rgb(0, 0, 0)");
        try hand.do(there);
        if (between == .layout) _ = try hit(page) else try page.settle();
        try hand.do(back);
    }
    try expectColour(page, "rgb(0, 0, 0)");
}

fn expectColour(page: helpers.Page, expected: []const u8) !void {
    const got = try page.evaluate("colour()");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

fn inPages(comptime rules: []const []const u8, comptime steps: []const struct { Action, bool }) !void {
    inline for (rules) |rule| try helpers.onFreshThread(struct {
        fn run() !void {
            try follows(rule, steps);
        }
    }.run);
}

test "a root element that is shown no more has no box, nor has anything in it, and they come back with it" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            const page = try helpers.Page.open();
            defer page.close();
            try page.run("document.body.innerHTML = '<style>.hidden, html:has(#away:hover) { display: none }</style><p id=away style=\"height: 9px\">p</p>'; globalThis.size = () => [document.documentElement, document.body, away].map(e => Math.round(e.getBoundingClientRect().height)).map(n => n > 0).join()");
            const Expect = struct {
                fn size(p: helpers.Page, expected: []const u8) !void {
                    const got = try p.evaluate("size()");
                    defer testing.allocator.free(got);
                    try testing.expectEqualStrings(expected, got);
                }
            };
            for (0..2) |_| {
                try Expect.size(page, "true,true,true");
                try page.run("document.documentElement.className = 'hidden'");
                try Expect.size(page, "false,false,false");
                try page.run("document.documentElement.className = ''");
            }
            var hand: Hand = .{ .page = page };
            try Expect.size(page, "true,true,true");
            try hand.over("away");
            try Expect.size(page, "false,false,false");
        }
    }.run);
}
