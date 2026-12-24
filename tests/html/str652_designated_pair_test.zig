//! Two elements that the style engine took for one (GitHub #1053's walk found it by chance).
//!
//! A style that asked for a state keeps which element was designated when it was made: hovered,
//! pressed, focused, or the address' target. That was the element's address and its generation in one
//! number, by exclusive or. Both grow along a page, so two elements of it can have the same number,
//! and a move from one to the other passed for none: a menu stayed open after the mouse had left it.
//! Such pairs are few in a page, and which they are is the allocator's: they are looked for here.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const dom = @import("dom");
const html = @import("html");
const interfaces = @import("interfaces");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const Page = helpers.Page;

const elements = 12000;

/// Two children of the body, by their places, with the same number.
fn pairIn(page: Page) ![2]usize {
    const document = page.browser.current_context.?.document_instance.?;
    const body = (try interfaces.Document.get_body(document)) orelse return error.NoBody;
    var first: std.AutoHashMapUnmanaged(usize, usize) = .empty;
    defer first.deinit(testing.allocator);
    var at = dom.instance_bridge.getNodeBase(body).?.firstChild();
    var place: usize = 0;
    while (at) |node| : (at = node.next_sibling) {
        const element = node.registeredInstance() orelse return error.NoInstance;
        const number: usize = @intCast(@intFromPtr(element) ^ runtime.SlabAllocator.generationOf(element));
        const seen = try first.getOrPut(testing.allocator, number);
        if (seen.found_existing) return .{ seen.value_ptr.*, place };
        seen.value_ptr.* = place;
        place += 1;
    }
    std.debug.print("{d} elements, and no two with the same number\n", .{place});
    return error.NoSuchPair;
}

fn onePassesForTheOther() !void {
    const page = try Page.open();
    defer page.close();
    const setup = std.fmt.comptimePrint(
        \\document.head.innerHTML = '<style>i:hover {{ order: 1 }} i:active {{ margin-top: 1px }} i:focus {{ padding-top: 1px }} i:target {{ z-index: 1 }}</style>';
        \\for (let n = 0; n < {d}; n++) {{ const i = document.body.appendChild(document.createElement('i')); i.tabIndex = 0; }}
        \\globalThis.states = e => {{ const s = getComputedStyle(e); return [s.order, s.marginTop, s.paddingTop, s.zIndex].join(' '); }};
    , .{elements});
    try page.run(setup);
    const pair = try pairIn(page);
    const names = try std.fmt.allocPrint(testing.allocator, "[globalThis.a, globalThis.b] = [{d}, {d}].map(n => document.body.children[n]); a.id = 'a'; b.id = 'b'; states(a) + ', ' + states(b);", .{ pair[0], pair[1] });
    defer testing.allocator.free(names);
    try page.run(names);
    const document = page.browser.current_context.?.document_instance.?;
    var mouse: user_input.Pointer = .{};
    for ([_][2][]const u8{ .{ "a", "1 1px 1px 1, 0 0px 0px auto" }, .{ "b", "0 0px 0px auto, 1 1px 1px 1" }, .{ "a", "1 1px 1px 1, 0 0px 0px auto" } }) |step| {
        errdefer std.debug.print("the mouse, the focus and the address at {s}\n", .{step[0]});
        const element = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned(step[0]))) orelse return error.NoElement;
        const source = try std.fmt.allocPrint(testing.allocator, "location.hash = '{s}'", .{step[0]});
        defer testing.allocator.free(source);
        try page.run(source);
        user_input.pointerMove(&mouse, element, .{});
        // It gives the element the focus, too.
        user_input.pointerDown(&mouse, 0, .{});
        const got = try page.evaluate("states(a) + ', ' + states(b)");
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(step[1], got);
        user_input.pointerUp(&mouse, 0, .{});
        try page.run("states(a) + states(b)");
    }
}

test "two elements whose addresses and generations make one number are hovered, pressed, focused and targeted each for itself" {
    try helpers.onFreshThread(onePassesForTheOther);
}
