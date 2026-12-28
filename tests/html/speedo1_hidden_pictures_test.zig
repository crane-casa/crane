//! Lane speedo1 (GitHub #1975): a look at every element for the pictures that its style names goes past what is in an element that
//! has no box.
//!
//! No picture in it is asked for, and nobody else has a use for its styles: no update makes them, and no layout reads them. The
//! look made each of them, two thirds of its work on a page whose first picture came with a component's style sheet: of
//! that page's 6,635 elements 2,986 are in one without a box. Chrome, Firefox and Safari make no style in such an element
//! until somebody asks for one.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");
const resource_loading = dom.style.engine.resource_loading;

const Page = helpers.Page;

fn stateOf(page: Page) !*resource_loading.State {
    const engine = dom.style.hooks.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
    return engine.resourceState() orelse error.NoSelection;
}

/// `change` in a task of its own, with all that it brings.
fn after(page: Page, comptime change: []const u8) !void {
    try page.run("setTimeout(() => { " ++ change ++ "; }, 0);");
    try page.settle();
}

fn hiddenIsPassed() !void {
    const page = try Page.open();
    defer page.close();
    // Ten elements that are shown, and a thousand in each kind of place that is not: in a closed menu, beside the shadow tree of a
    // host without a box, and in that tree.
    try page.run(
        \\const fill = (into, name) => { for (let i = 0; i < 1000; i++) into.append(Object.assign(document.createElement('b'), { className: i ? '' : name })); };
        \\document.body.innerHTML = '<p></p>'.repeat(10) + '<div id=menu style="display: none"></div><div id=host style="display: none"></div>';
        \\fill(menu, 'a'); fill(host, 'b'); fill(host.attachShadow({ mode: 'open' }), 'c');
    );
    try page.settle();
    // The first picture of the page.
    try after(page, "document.head.insertAdjacentHTML('beforeend', '<style>.a { background-image: url(data:image/png;base64,AAAA) } .b { background-image: url(data:image/png;base64,BBBB) }</style>')");
    const state = try stateOf(page);
    try testing.expectEqual(@as(usize, 0), state.cache.count());
    if (state.last_selection_reads > 64) {
        std.debug.print("the look read {d} styles\n", .{state.last_selection_reads});
        return error.HiddenStylesRead;
    }
    // What comes into sight has its picture then.
    try after(page, "menu.style.display = 'block'");
    try testing.expectEqual(@as(usize, 1), state.cache.count());
    try after(page, "host.style.display = 'contents'; host.shadowRoot.append(document.createElement('slot'))");
    try testing.expectEqual(@as(usize, 2), state.cache.count());
}

test "speedo1: a look at every element for its pictures goes past what is in an element without a box" {
    try helpers.onFreshThread(hiddenIsPassed);
}
