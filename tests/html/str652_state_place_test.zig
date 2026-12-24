//! A state of an element that moves boxes by its rules moves them for the next question
//! of where things are: the rectangle that a script asks for, and what a pointer hits.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");
const harness = @import("editing4_harness.zig");

const user_input = html.user_input;

fn byId(page: helpers.Page, id: []const u8) !*runtime.Instance {
    const document = page.browser.current_context.?.document_instance.?;
    return (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned(id))) orelse error.NoElement;
}

fn hitAt(page: helpers.Page, x: f64, y: f64) ![]const u8 {
    const document = page.browser.current_context.?.document_instance.?;
    const hit = html.pointer_point.elementAt(document, .{ .x = x, .y = y }) orelse return "nothing";
    const id = try interfaces.Element.get_id(hit);
    return if (id.asSlice().len == 0) "another" else id.asSlice();
}

const markup =
    \\document.body.innerHTML = `<style>* { margin: 0; padding: 0; border: 0 } #under, #sub { position: absolute; left: 200px; top: 0; width: 100px; height: 100px }
    \\#sub { display: none } #button, #field, #target { position: absolute; left: 0; width: 100px; height: 20px } #field { top: 30px } #target { top: 60px }
    \\#button:hover ~ #sub, #button:active ~ #sub, #field:focus ~ #sub, #target:target ~ #sub { display: block }</style>
    \\<div id=button>button</div><input id=field><div id=target>target</div><div id=under></div><div id=sub>sub</div><div id=away style="position: absolute; top: 200px; width: 10px; height: 10px"></div>`;
    \\globalThis.box = () => { const r = sub.getBoundingClientRect(); return [r.x, r.y, r.width, r.height].join(); };
;

fn movesBoxes(comptime which: enum { hovered, pressed, focused, targeted }) !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(markup);
    const button = try byId(page, "button");
    const away = try byId(page, "away");
    var mouse: user_input.Pointer = .{};
    for (0..2) |by| {
        // Laid out, and nothing shown.
        try testing.expectEqualStrings("under", try hitAt(page, 250, 50));
        try harness.expectEval(page, "box()", "0,0,0,0");
        switch (which) {
            .hovered => user_input.pointerMove(&mouse, button, .{}),
            .pressed => {
                user_input.pointerMove(&mouse, button, .{});
                user_input.pointerDown(&mouse, 0, .{});
            },
            .focused => try page.run("field.focus()"),
            .targeted => try page.run("location.hash = 'target'"),
        }
        if (by == 0) try testing.expectEqualStrings("sub", try hitAt(page, 250, 50)) else try harness.expectEval(page, "box()", "200,0,100,100");
        switch (which) {
            .hovered => user_input.pointerMove(&mouse, away, .{}),
            .pressed => {
                user_input.pointerUp(&mouse, 0, .{});
                user_input.pointerMove(&mouse, away, .{});
            },
            .focused => try page.run("field.blur()"),
            .targeted => try page.run("location.hash = ''"),
        }
        if (by == 0) try testing.expectEqualStrings("under", try hitAt(page, 250, 50)) else try harness.expectEval(page, "box()", "0,0,0,0");
    }
}

test "what a hover shows is there for the next question of a place" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            try movesBoxes(.hovered);
        }
    }.run);
}

test "what a press shows is there for the next question of a place" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            try movesBoxes(.pressed);
        }
    }.run);
}

test "what the focus shows is there for the next question of a place" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            try movesBoxes(.focused);
        }
    }.run);
}

test "what an address's target shows is there for the next question of a place" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            try movesBoxes(.targeted);
        }
    }.run);
}
