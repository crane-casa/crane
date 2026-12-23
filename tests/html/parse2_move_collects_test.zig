//! A direct member that answers with a node that has no wrapper yet makes it one, and where something is owed at a return to
//! script - the wrappers that an earlier collection found dead - it makes it as the generic callback does, in a bracket whose end
//! pays what is owed: the dead wrappers were the last holders of trees, which are queued for their teardown. So what a member says
//! of the queue - a walker that moves changes no tree - is said of the member's own steps, and asked before its answer is made
//! (runtime/engines/v8/direct_members.zig tryWrite; GitHub #923, lane parse2).
//!
//! The check is a Debug build's, and it stopped one run in many: a collection that script's own allocation starts, and nothing
//! but the move between it and the next return. Here most collections are such.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const Probes = @import("natural_collection.zig").Probes;

/// Walks over new elements, which have no wrapper. Before each step script makes a tree that it does not keep, and then what fills
/// the young generation; until the engine has collected `times` times by itself. Answers how often it did.
const walks =
    \\globalThis.walkUntilCollected = function (times) {
    \\  const box = document.body, few = '<b></b>'.repeat(1000), count = () => minorCollections() + fullCollections(), from = count();
    \\  for (let round = 0; round < 400 && count() - from < times; round++) {
    \\    box.innerHTML = few;
    \\    const walker = document.createTreeWalker(box);
    \\    let filling, node;
    \\    do {
    \\      document.createElement('i').append('x');
    \\      filling = new Array(8192).fill(round);
    \\      node = walker.nextNode();
    \\    } while (node);
    \\  }
    \\  return count() - from;
    \\};
;

fn collectsBeforeItAnswers() !void {
    if (h.engine.capabilities.external_memory == .unsupported) return error.SkipZigTest;
    const page = try h.Page.open();
    defer page.close();
    var probes: Probes = .{};
    try probes.define(page.browser.getRealm() orelse return error.NoRealm);
    try page.run(walks ++ "globalThis.collected = walkUntilCollected(12);");
    const said = try page.browser.current_context.?.evaluateScriptToString("String(collected >= 12)", testing.allocator);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("true", said);
}

test "a walker's answer that pays for a collection before it queues what that found dead, and the move is a move" {
    try h.onFreshThread(collectsBeforeItAnswers);
}
