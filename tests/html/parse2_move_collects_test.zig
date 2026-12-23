//! A direct member's answer is given its wrapper in the JavaScript heap, and that allocation may start a collection: the
//! wrappers it finds dead are the last holders of trees of their own, which it queues for their teardown. So what a member says
//! of the queue - a walker that moves changes no tree - is said of the member's own steps, and asked before its answer is made
//! (runtime/engines/v8/direct_members.zig tryWrite; GitHub #923, lane parse2).
//!
//! The check is a Debug build's, and it stopped one run in many: the collection has to come in that one allocation. Here the
//! wrappers of what the walker meets are nearly all that the young generation fills with, and the elements that die in it have
//! been wrapped.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const Probes = @import("natural_collection.zig").Probes;

/// Walks over new elements, which have no wrapper, and every so often makes one that nobody keeps; until the engine has collected
/// `times` times by itself. Answers how often it did.
const walks =
    \\globalThis.walkUntilCollected = function (times) {
    \\  const box = document.body, few = '<b></b>'.repeat(4000), count = () => minorCollections() + fullCollections(), from = count();
    \\  for (let round = 0; round < 400 && count() - from < times; round++) {
    \\    box.innerHTML = few;
    \\    const walker = document.createTreeWalker(box);
    \\    for (let i = 0; walker.nextNode(); i++) if (i % 16 === 0) document.createElement('i');
    \\  }
    \\  return count() - from;
    \\};
;

fn collectsAsItAnswers() !void {
    if (h.engine.capabilities.external_memory == .unsupported) return error.SkipZigTest;
    const page = try h.Page.open();
    defer page.close();
    var probes: Probes = .{};
    try probes.define(page.browser.getRealm() orelse return error.NoRealm);
    try page.run(walks ++ "globalThis.collected = walkUntilCollected(6);");
    const said = try page.browser.current_context.?.evaluateScriptToString("String(collected >= 6)", testing.allocator);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("true", said);
}

test "a collection that comes as a walker's answer gets its wrapper queues what it finds dead, and the move is a move" {
    try h.onFreshThread(collectsAsItAnswers);
}
