//! Two elements that the style engine took for one (GitHub #1053's walk found it by chance).
//!
//! A style that asked for a state keeps which element was designated when it was made: hovered,
//! pressed, focused, or the address' target. That was the element's address and its generation in one
//! number, by exclusive or. Two elements of a page can have the same number, and a move from one to
//! the other passed for none: an input kept the font of its hover after the mouse had left it. Where
//! the generations of a Browser begin is random, so the pair was another one in each run; here the
//! last element is given the generation that makes it one.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const dom = @import("dom");
const html = @import("html");
const interfaces = @import("interfaces");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const Page = helpers.Page;
const generationOf = runtime.SlabAllocator.generationOf;

/// What a style kept of `element`.
fn numberOf(element: *runtime.Instance) u64 {
    return @intFromPtr(element) ^ generationOf(element);
}

/// The children of the body, in their order.
fn childrenOf(page: Page, out: *std.ArrayList(*runtime.Instance)) !void {
    const document = page.browser.current_context.?.document_instance.?;
    const body = (try interfaces.Document.get_body(document)) orelse return error.NoBody;
    out.clearRetainingCapacity();
    var at = dom.instance_bridge.getNodeBase(body).?.firstChild();
    while (at) |node| : (at = node.next_sibling) try out.append(testing.allocator, node.registeredInstance() orelse return error.NoInstance);
}

const append_one = "document.body.append(document.createElement('i'))";

/// Two children of the body, by their places, with the same number: the last one is made with the
/// generation that gives it an earlier one's.
fn pairIn(page: Page) ![2]usize {
    var elements: std.ArrayList(*runtime.Instance) = .empty;
    defer elements.deinit(testing.allocator);
    try page.run("for (let n = 0; n < 300; n++) " ++ append_one);
    for (0..200) |_| {
        try childrenOf(page, &elements);
        const slab = runtime.SlabAllocator.ownerOf(elements.items[0]);
        // Where the next one goes, and how many generations are taken before its own, as with the last.
        const before = slab.generationNow();
        try page.run(append_one);
        try childrenOf(page, &elements);
        const count = elements.items.len;
        const last = elements.items[count - 1];
        const taken = generationOf(last) - before;
        const next_place = @intFromPtr(last) +% (@intFromPtr(last) -% @intFromPtr(elements.items[count - 2]));
        const now = slab.generationNow() + taken;
        const wanted = for (elements.items) |element| {
            const generation = numberOf(element) ^ next_place;
            if (generation > now and generation - now < 1 << 32) break generation;
        } else continue;
        slab.seedGenerations(wanted - taken);
        try page.run(append_one);
        try childrenOf(page, &elements);
        const made = elements.items[count];
        for (elements.items[0..count], 0..) |element, place| if (numberOf(element) == numberOf(made)) return .{ place, count };
    }
    return error.NoSuchPair;
}

fn onePassesForTheOther() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>i:hover { order: 1 } i:active { margin-top: 1px } i:focus { padding-top: 1px } i:target { z-index: 1 }</style>';
        \\globalThis.states = e => { const s = getComputedStyle(e); return [s.order, s.marginTop, s.paddingTop, s.zIndex].join(' '); };
        \\globalThis.both = () => states(a) + ', ' + states(b);
    );
    const pair = try pairIn(page);
    const names = try std.fmt.allocPrint(testing.allocator, "[globalThis.a, globalThis.b] = [{d}, {d}].map(n => document.body.children[n]); a.id = 'a'; b.id = 'b'; a.tabIndex = b.tabIndex = 0; both();", .{ pair[0], pair[1] });
    defer testing.allocator.free(names);
    try page.run(names);
    const document = page.browser.current_context.?.document_instance.?;
    var mouse: user_input.Pointer = .{};
    const at_a = "1 1px 1px 1, 0 0px 0px auto";
    const at_b = "0 0px 0px auto, 1 1px 1px 1";
    for ([_][2][]const u8{ .{ "a", at_a }, .{ "b", at_b }, .{ "a", at_a } }) |step| {
        errdefer std.debug.print("the mouse, the focus and the address at {s}\n", .{step[0]});
        const element = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned(step[0]))) orelse return error.NoElement;
        // Each state goes straight from one to the other, and the button is down once the other has it.
        user_input.pointerMove(&mouse, element, .{});
        user_input.pointerDown(&mouse, 0, .{});
        const source = try std.fmt.allocPrint(testing.allocator, "{s}.focus(); location.hash = '{s}'; {s}.focus()", .{ step[0], step[0], step[0] });
        defer testing.allocator.free(source);
        try page.run(source);
        const got = try page.evaluate("both()");
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(step[1], got);
        user_input.pointerUp(&mouse, 0, .{});
    }
}

test "two elements whose addresses and generations make one number are hovered, pressed, focused and targeted each for itself" {
    try helpers.onFreshThread(onePassesForTheOther);
}
