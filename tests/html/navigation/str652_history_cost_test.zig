//! What a frame's first navigation costs the session history, by how much
//! history the tab has (GitHub #943): the same with ten entries behind the page
//! as with a thousand. Each change of one entry went over all of them, several
//! times - to write every navigable's view, to rebuild the indexes, to ask
//! whether a document state still has an entry - so a page of a hundred frames
//! cost more with every page that the tab had shown.

const std = @import("std");
const testing = std.testing;
const joint = @import("html_core").navigation.joint_history;
const instruction_count = @import("instruction_count");
const JointHistory = joint.JointHistory;

const top: u64 = 1;
const origin = "http://x.test";

/// What the entries behind the page are.
const Behind = enum {
    /// The page's own document's: a pushState() each.
    states,
    /// Pages', four entries each: a page and its three frames, which left
    /// theirs to its document state.
    pages,
};

fn go(h: *JointHistory, navigable: u64, handling: joint.HistoryHandling) !joint.ListedCrossDocument {
    return h.listCrossDocument(navigable, origin ++ "/page", null, origin, handling, h.prepareDocument(navigable, origin, handling));
}

/// A tab with about `count` entries behind the page that it shows, and one
/// frame in that.
fn tabWith(h: *JointHistory, count: usize, behind: Behind) !void {
    try h.addInitialEntry(top, origin ++ "/", null, origin);
    var id: u64 = 100;
    switch (behind) {
        .states => for (0..count) |_| try h.commitSameDocument(top, origin ++ "/#state", .null, .push, null),
        .pages => for (0..count / 4) |_| {
            var frames: [3]u64 = undefined;
            for (&frames, 0..) |*frame, i| {
                frame.* = id;
                id += 1;
                try h.addChildInitialEntry(frame.*, top, "about:blank", null, origin, .{ .place = .{ .frame = @intCast(i) } });
            }
            const listed = try go(h, top, .push);
            h.setCurrentStep(listed.step);
            _ = h.leaveWithDocument(&frames);
        },
    }
}

/// One frame of the page, from its container's insertion to its first page, as
/// the engine has the history go through it: "create a new child navigable"
/// (BrowsingContext.ensureHistoryEntries), and "finalize a cross-document
/// navigation" with its push/replace history step (HTMLIFrameElement
/// listBeforeUnload and recordInHistory, apply_history_step.ApplyItem).
fn frameComes(h: *JointHistory, frame: u64, place: u32, document: *u8) !void {
    try h.addChildInitialEntry(frame, top, "about:blank", null, origin, .{ .place = .{ .frame = place } });
    const listed = try go(h, frame, .replace);
    h.holdAllViews();
    h.beginApply(1, listed.step);
    h.setCurrentEntry(frame, listed.entry);
    const state = h.entryById(listed.entry).?.document_state;
    h.setInitiator(state, origin, null);
    try h.recordActivation(listed.entry, .replace, null);
    h.setDocumentOfState(state, document);
    h.setKeepableResponse(state, true);
    h.dropPending(frame);
    if (listed.replaced) |replaced| h.dropReplacedStep(replaced);
    h.releaseView(frame);
    const script = h.lengthAndIndex();
    const has = h.historyView(top);
    if (has.length == script.length and has.index == script.index) h.releaseView(top);
    h.endApply(1);
    h.releaseAllViews();
}

/// The instructions of one frame in a tab with `count` entries behind the page.
fn costOf(count: usize, behind: Behind) !u64 {
    var h = JointHistory.init(testing.allocator);
    defer h.deinit();
    // (More than a tab keeps.)
    h.most_steps = std.math.maxInt(u32);
    try tabWith(&h, count, behind);
    const frames = 20;
    var documents: [frames]u8 = undefined;
    var counter = try instruction_count.Counter.start();
    defer counter.deinit();
    for (&documents, 0..) |*document, i| try frameComes(&h, 100_000 + i, @intCast(i), document);
    return counter.read() / frames;
}

test "a frame's first navigation costs the history as much with 1,000 entries behind the page as with 10" {
    for (std.enums.values(Behind)) |behind| {
        const few = try costOf(12, behind);
        const many = try costOf(1000, behind);
        errdefer std.debug.print("{t}: {d} instructions with 12 entries behind the page, {d} with 1,000\n", .{ behind, few, many });
        try testing.expect(many < 2 * few);
    }
}

/// How many entries, and nested histories, one frame's coming has the history
/// look at one after another: all but those that it finds in a map. It is the
/// page's second: with the first, the tab's own list for the navigation API is
/// written, once for as long as the tab's own entries stay as they are.
fn visitsOf(count: usize, behind: Behind) !u64 {
    var h = JointHistory.init(testing.allocator);
    defer h.deinit();
    // (More than a tab keeps.)
    h.most_steps = std.math.maxInt(u32);
    try tabWith(&h, count, behind);
    var documents: [2]u8 = undefined;
    try frameComes(&h, 100_000, 0, &documents[0]);
    const before = h.entries.visits;
    try frameComes(&h, 100_001, 1, &documents[1]);
    return h.entries.visits - before;
}

test "a frame's first navigation looks at as many entries with 1,000 behind the page as with 10" {
    for (std.enums.values(Behind)) |behind| {
        const few = try visitsOf(12, behind);
        const many = try visitsOf(1000, behind);
        errdefer std.debug.print("{t}: {d} entries with 12 behind the page, {d} with 1,000\n", .{ behind, few, many });
        try testing.expect(few > 0);
        try testing.expectEqual(few, many);
    }
}
