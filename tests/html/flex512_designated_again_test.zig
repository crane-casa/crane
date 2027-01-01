//! An element that a state designates again, in another place than before (GitHub #2457, which the random walk of
//! str652_state_fuzz_test.zig found).
//!
//! A style that asked for a state keeps which element was designated when it was made. What is around that element has
//! the state with it, so the same element in another place is another answer: the mouse was over a word in one card, left
//! it, the word was put into another card, and the mouse came over it again. Where nobody read a style in between, the
//! first card kept the look of its :hover, and the second never had one.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const html = @import("html");
const interfaces = @import("interfaces");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const Page = helpers.Page;

const State = enum { hover, active, focus, target };

/// The mouse, its button, the focus or the address goes to the element `id`.
fn designate(page: Page, mouse: *user_input.Pointer, state: State, id: []const u8) !void {
    const document = page.browser.current_context.?.document_instance.?;
    switch (state) {
        .hover, .active => {
            const element = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned(id))) orelse return error.NoElement;
            user_input.pointerUp(mouse, 0, .{});
            user_input.pointerMove(mouse, element, .{});
            if (state == .active) user_input.pointerDown(mouse, 0, .{});
        },
        .focus, .target => {
            const source = try std.fmt.allocPrint(testing.allocator, "{s}'{s}'{s}", .{ if (state == .focus) "document.getElementById(" else "location.hash = ", id, if (state == .focus) ").focus()" else "" });
            defer testing.allocator.free(source);
            try page.run(source);
        },
    }
}

fn inAnotherPlace() !void {
    for (std.enums.values(State)) |state| {
        errdefer std.debug.print("with :{s}\n", .{@tagName(state)});
        const page = try Page.open();
        defer page.close();
        const rule = switch (state) {
            .hover => ".card:hover",
            .active => ".card:active",
            .focus => ".card:focus-within",
            .target => ".card:has(:target)",
        };
        const script = try std.fmt.allocPrint(testing.allocator,
            \\document.head.innerHTML = '<style>{s} {{ order: 1 }}</style>';
            \\document.body.innerHTML = '<div id=one class=card><p id=word tabindex=0>word</p></div><div id=two class=card></div><p id=away tabindex=0>away</p>';
            \\globalThis.cards = () => [one, two].map(e => getComputedStyle(e).order + ' ' + e.matches('{s}')).join();
            \\cards();
        , .{ rule, rule });
        defer testing.allocator.free(script);
        try page.run(script);
        var mouse: user_input.Pointer = .{};
        for ([_]?[]const u8{ null, "two", "one" }, [_][]const u8{ "1 true,0 false", "0 false,1 true", "1 true,0 false" }) |to, wanted| {
            if (to) |card| {
                const source = try std.fmt.allocPrint(testing.allocator, "{s}.append(word)", .{card});
                defer testing.allocator.free(source);
                try page.run(source);
            }
            try designate(page, &mouse, state, "word");
            const got = try page.evaluate("cards()");
            defer testing.allocator.free(got);
            errdefer std.debug.print("in the card {s}\n", .{to orelse "one, at first"});
            try testing.expectEqualStrings(wanted, got);
            // And elsewhere, with nothing read.
            try designate(page, &mouse, state, "away");
        }
    }
}

test "an element that is hovered, pressed, focused or targeted again in another place says so to what is around it there, and no more where it was (GitHub #2457)" {
    try helpers.onFreshThread(inAnotherPlace);
}

/// The same where a slot decides what is around it: the word goes to the slot of the other card while it is designated, or
/// while another element is.
fn inAnotherSlot() !void {
    for ([_]State{ .hover, .active, .focus }) |state| for ([_]bool{ true, false }) |stays| for ([_]bool{ true, false }) |by_name| {
        errdefer std.debug.print("with :{s}, {s} {s}\n", .{ @tagName(state), if (stays) "designated all the time," else "designated again,", if (by_name) "by the slot's name" else "by assign()" });
        const page = try Page.open();
        defer page.close();
        const rule = switch (state) {
            .hover => "div:hover",
            .active => "div:active",
            .focus => "div:focus-within",
            .target => unreachable,
        };
        const script = try std.fmt.allocPrint(testing.allocator,
            \\document.body.innerHTML = '<section id=host><p id=word slot=one tabindex=0>word</p></section><p id=away tabindex=0>away</p>';
            \\const root = host.attachShadow({{ mode: 'open', slotAssignment: '{s}' }});
            \\root.innerHTML = '<style>{s} {{ order: 1 }}</style><div><slot name=one></slot></div><div><slot name=two></slot></div>';
            \\const [first, second] = root.querySelectorAll('slot');
            \\globalThis.goes = to => {{ if ({}) return word.slot = to; first.assign(...to === 'one' ? [word] : []); second.assign(...to === 'two' ? [word] : []); }};
            \\globalThis.cards = () => [first, second].map(e => getComputedStyle(e.parentNode).order + ' ' + e.parentNode.matches('{s}')).join();
            \\goes('one'); cards();
        , .{ if (by_name) "named" else "manual", rule, by_name, rule });
        defer testing.allocator.free(script);
        try page.run(script);
        var mouse: user_input.Pointer = .{};
        try designate(page, &mouse, state, "word");
        for ([_][]const u8{ "one", "two", "one" }, [_][]const u8{ "1 true,0 false", "0 false,1 true", "1 true,0 false" }) |to, wanted| {
            const source = try std.fmt.allocPrint(testing.allocator, "goes('{s}')", .{to});
            defer testing.allocator.free(source);
            if (!stays) try designate(page, &mouse, state, "away");
            try page.run(source);
            if (!stays) try designate(page, &mouse, state, "word");
            const got = try page.evaluate("cards()");
            defer testing.allocator.free(got);
            errdefer std.debug.print("in the slot {s}\n", .{to});
            try testing.expectEqualStrings(wanted, got);
        }
    };
}

test "an element that is hovered, pressed or focused says so to what is around the slot that has it now (GitHub #2457, #1142)" {
    try helpers.onFreshThread(inAnotherSlot);
}
