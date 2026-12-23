//! The lists a document's queries keep (dom.query_index) are freed when the page's loop has been idle, with the memory it
//! gives back then, and at a critical memory notice (lane sel667 round 6, GitHub #566, #743, [ruling sel667-49]): a page that
//! stopped asking keeps none.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const give_up = @import("give_up");
const Fixture = @import("bind621_page.zig").Fixture;

fn lists(fixture: *Fixture) usize {
    return dom.tree_ordered_map.queryIndexStats(fixture.browser.current_context.?.document_instance.?).lists;
}

/// Three queries of each kind: the first walks and pays, the second makes the list.
const ask =
    \\(() => {
    \\  for (let i = 0; i < 3; i++) {
    \\    if (doc.querySelectorAll('.x').length !== 1 || doc.querySelectorAll('b').length !== 1 || doc.querySelectorAll('[id]').length !== 1) return 'wrong';
    \\  }
    \\  return 'ok';
    \\})()
;

/// Turns the loop, with nothing to do, until the lists are gone; at most the give-up limit.
fn waitForRelease(fixture: *Fixture) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the lists to be released")) {
        if (lists(fixture) == 0) return;
        _ = try fixture.browser.runEventLoopBlocking(20);
    }
    return error.TheListsAreKept;
}

test "a critical memory notice frees the lists queries keep, and so does an idle loop" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(ask);
    try testing.expectEqual(3, lists(&fixture));
    fixture.browser.notifyMemoryPressure(.critical);
    try waitForRelease(&fixture);
    // The queries begin again.
    try fixture.expectOk(ask);
    try testing.expectEqual(3, lists(&fixture));
    try waitForRelease(&fixture);
    try fixture.expectOk(ask);
}
