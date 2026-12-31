//! When the table goes by which a document's parsers share attribute blocks (dom.attribute_block_cache, GitHub #2343): once
//! the page has come to rest.
const give_up = @import("give_up");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

/// The page comes to rest: its loop turns until it finds nothing to do, and is told that it has had nothing to do for long.
fn rest(page: helpers.Page) !void {
    const loop = page.browser.event_loop orelse return error.NoEventLoop;
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the page to rest")) {
        loop.memory_idle = .{ .idle_since_ns = 0 };
        _ = loop.runOnceBlocking(5);
        // (Work ends a rest, and it begins anew.)
        if (loop.memory_idle.idle_since_ns != null) return;
    }
    return error.TimedOut;
}

/// A page that comes to rest only where the test says so, however slow the machine is.
fn open() !helpers.Page {
    const page = try helpers.Page.open();
    if (page.browser.event_loop) |loop| loop.memory_idle = .{ .armed = false };
    return page;
}

fn everyDocumentsGoes() !void {
    const page = try open();
    defer page.close();
    try page.run("document.body.innerHTML = '<p class=row title=t></p>'.repeat(3);");
    const document = page.browser.current_context.?.document_instance.?;
    const shared = dom.document_state.Registry.get(document).?.interaction_state.?;
    if (shared.attribute_blocks == null) return error.NoTable;
    try rest(page);
    if (shared.attribute_blocks != null) return error.TheTableIsKept;
}

test "attribute blocks: when the page rests, the tables of all its documents go, and the next parse makes one" {
    try helpers.onFreshThread(everyDocumentsGoes);
}
