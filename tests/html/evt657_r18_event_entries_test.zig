//! Lane evt657 round 18 (GitHub #947): what an event that a user makes costs a page that times none.
//!
//! Event Timing (dom.event_timing) considers each trusted event of 36 types. An entry was made for every one of them as it was
//! sent, with a wrapper and an edge from the page's Performance to keep it until the next rendering update - where nearly all of
//! them were counted and let go, for an entry is queued only when its event took 16 ms or was the first with an interaction. What
//! an entry says is kept as it is until then (event_timing.Entry). That the entries that are queued say what they said, and that
//! the others are counted, is bindfix2_event_timing_test.zig's.

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const html = @import("html");
const runtime = @import("runtime");
const Fixture = @import("bind621_page.zig").Fixture;

const user_input = html.user_input;

fn elementOf(fixture: *Fixture, selector: []const u8) !*runtime.Instance {
    const context = fixture.browser.current_context orelse return error.NoPage;
    return (try dom.selector_matching.querySelector(context.document_instance orelse return error.NoDocument, selector)) orelse error.NoElement;
}

/// The pointer goes to `target`, and its button down and up: five events of the 36 types.
fn click(target: *runtime.Instance) void {
    var pointer = user_input.Pointer{};
    user_input.pointerMove(&pointer, target, .{});
    pointer.click_count = 1;
    user_input.pointerDown(&pointer, 0, .{});
    user_input.pointerUp(&pointer, 0, .{});
}

test "evt657 r18: the events that a user makes have no performance entries before one is queued" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const target = try elementOf(&fixture, "#a");
    // The first click has the page make what it keeps for all of them.
    click(target);
    const before = try fixture.counter("wrapper_cache_entries");
    for (0..20) |_| click(target);
    const made = try fixture.counter("wrapper_cache_entries") - before;
    if (made >= 20) std.debug.print("20 clicks that nobody hears made {d} objects\n", .{made});
    try testing.expect(made < 20);
}

test "evt657 r18: entries that no rendering update came for go with their page" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const target = try elementOf(&fixture, "#a");
    for (0..3) |_| click(target);
    // One that waits for its pointer to go up, and one for its key.
    var pointer = user_input.Pointer{};
    user_input.pointerMove(&pointer, target, .{});
    user_input.pointerDown(&pointer, 0, .{});
    var keyboard = user_input.Keyboard{};
    const context = fixture.browser.current_context orelse return error.NoPage;
    user_input.keyDown(&keyboard, context.document_instance orelse return error.NoDocument, .{ .key = "a", .code = "KeyA", .key_code = 65, .text = "a" }, .{});
}
