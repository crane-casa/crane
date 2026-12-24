//! Lane nav2 C2: the session history while "apply the history step" runs
//! (HTML 7.4.6.1), from its step 8 to its step 20 (JointHistory.beginApply /
//! endApply):
//!
//! - step 8.2 sets each changing navigable's current session history entry
//!   to its target entry, while the traversable's current session history
//!   step stays where it was until step 20;
//! - what the documents read is computed given targetStep (steps 14.7, 14.9
//!   and 17): a view written meanwhile, and a navigable made meanwhile, see
//!   the target step;
//! - an update-only change (a population that made no document) keeps the
//!   displayed entry at the target step;
//! - a destroyed navigable's entries go at once ("destroy a child navigable"
//!   step 7), and so do the other documents' History lengths - main's
//!   behaviour, a stated deviation from the queued update's step 18 (see
//!   JointHistory.removeNavigable: the browsers split three ways) -
//!   while the step moves only with the queued "update for navigable
//!   creation/destruction" ("getting the used step");
//! - a cross-document commit made inline while an apply runs settles the
//!   apply first - the stated deviation until F1 makes those commits queue
//!   items (the test that pins it says what flips it). Same-document
//!   navigations no longer do (lane nav2 E: their finalize is a queue item;
//!   tests/html/navigation/nav2_sync_navigation_test.zig pins the flip).

const std = @import("std");
const testing = std.testing;
const joint = @import("html_core").navigation.joint_history;

const top: u64 = 1;
const frame: u64 = 2;
const other: u64 = 3;

/// top at step 0; the frame's entries f0 (step 0) and f1 (step 1, a
/// cross-document push); the other frame's single entry o0.
fn twoFrames(h: *joint.JointHistory) !void {
    try h.addInitialEntry(top, "http://x.test/t", null, "http://x.test");
    try h.addChildInitialEntry(frame, top, "http://x.test/f0", null, "http://x.test", .{});
    try h.addChildInitialEntry(other, top, "http://x.test/o0", null, "http://x.test", .{});
    try h.commitDocument(frame, "http://x.test/f1", null, "http://x.test", .push);
}

test "while an apply runs, a changing navigable's current entry is its target and the step is set only at step 20" {
    var h = joint.JointHistory.init(testing.allocator);
    defer h.deinit();
    try twoFrames(&h);
    const f0 = h.entryAt(frame, 0).?.id;
    try testing.expectEqual(@as(u32, 1), h.current_step);

    h.beginApply(7, 0);
    h.setCurrentEntry(frame, f0);
    // Step 8.2: the frame's current entry is the target; the step is not.
    try testing.expectEqual(f0, h.currentEntry(frame).?.id);
    try testing.expectEqual(@as(u32, 1), h.current_step);
    // A navigable that does not change reads what it read.
    try testing.expectEqualStrings("http://x.test/t", h.currentEntry(top).?.url);
    try testing.expect(h.isApplying(7));
    // Another apply's step 20 changes nothing.
    h.endApply(8);
    try testing.expectEqual(@as(u32, 1), h.current_step);

    // Step 20.
    h.endApply(7);
    try testing.expect(!h.isApplying(7));
    try testing.expectEqual(@as(u32, 0), h.current_step);
    try testing.expectEqual(f0, h.currentEntry(frame).?.id);
}

test "an apply that is given up leaves the step, the current entries and what the documents read as they were (GitHub #933)" {
    var h = joint.JointHistory.init(testing.allocator);
    defer h.deinit();
    try twoFrames(&h);
    const f0 = h.entryAt(frame, 0).?.id;
    const f1 = h.entryAt(frame, 1).?.id;

    h.holdAllViews();
    h.beginApply(7, 0);
    h.setCurrentEntry(frame, f0);
    // Another apply's end changes nothing.
    h.abandonApply(8);
    try testing.expect(h.isApplying(7));

    h.abandonApply(7);
    try testing.expect(!h.isApplying(7));
    try testing.expectEqual(@as(u32, 1), h.current_step);
    try testing.expectEqual(f1, h.currentEntry(frame).?.id);
    try testing.expectEqual(f1, h.apiCurrentView(frame).?.id);
    try testing.expect(!h.isViewHeld(top));
    // Its item's end, step 20, comes too late.
    h.endApply(7);
    try testing.expectEqual(@as(u32, 1), h.current_step);
    // The next page of the frame comes after the one that it shows.
    try h.commitDocument(frame, "http://x.test/f2", null, "http://x.test", .push);
    try testing.expectEqual(@as(u32, 2), h.current_step);
    try testing.expectEqual(@as(u32, 3), h.historyView(top).length);
}

test "views written while an apply runs are computed given its target step, and so is a navigable made meanwhile" {
    var h = joint.JointHistory.init(testing.allocator);
    defer h.deinit();
    try twoFrames(&h);
    const f0 = h.entryAt(frame, 0).?.id;
    const f1 = h.entryAt(frame, 1).?.id;

    h.holdAllViews();
    h.beginApply(1, 0);
    h.setCurrentEntry(frame, f0);
    // Held: every document still reads index 1, the frame f1.
    try testing.expectEqual(@as(u32, 1), h.historyView(top).index);
    try testing.expectEqual(f1, h.apiCurrentView(frame).?.id);

    // "Update document for history step application" for the frame: index
    // and entries given the target step.
    h.releaseView(frame);
    try testing.expectEqual(@as(u32, 0), h.historyView(frame).index);
    try testing.expectEqual(f0, h.apiCurrentView(frame).?.id);
    // The others stay held until their step 18.
    try testing.expectEqual(@as(u32, 1), h.historyView(top).index);

    // The frame's new document makes a frame of its own: its first entry is
    // at the step its parent's (target) document began at, and its view -
    // never held - reads the target step.
    const nested: u64 = 4;
    try h.addChildInitialEntry(nested, frame, "about:blank", null, "http://x.test", .{});
    try testing.expectEqual(@as(u32, 0), h.entryAt(nested, 0).?.step);
    try testing.expectEqual(@as(u32, 0), h.historyView(nested).index);

    // Step 18 for the rest, then step 20: everyone reads the live history.
    h.releaseView(top);
    h.releaseView(other);
    try testing.expectEqual(@as(u32, 0), h.historyView(top).index);
    h.endApply(1);
    h.releaseAllViews();
    try testing.expectEqual(@as(u32, 0), h.current_step);
    try testing.expectEqual(@as(u32, 0), h.historyView(other).index);
}

test "an update-only change during an apply keeps the displayed entry at the target step" {
    var h = joint.JointHistory.init(testing.allocator);
    defer h.deinit();
    try twoFrames(&h);
    const f0 = h.entryAt(frame, 0).?.id;
    const f1 = h.entryAt(frame, 1).?.id;

    h.beginApply(2, 0);
    h.setCurrentEntry(frame, f0);
    // The population of f0 made no document (a 204): the frame keeps
    // showing f1, at the step the traversal goes to.
    try h.keepActiveEntry(frame, f1);
    h.endApply(2);
    try testing.expectEqual(@as(u32, 0), h.current_step);
    try testing.expectEqual(f1, h.activeEntry(frame).?.id);
    try testing.expectEqual(f0, h.currentEntry(frame).?.id);
}

test "a destroyed navigable's entries and the other documents' lengths go at once; the step moves with the queued update" {
    var h = joint.JointHistory.init(testing.allocator);
    defer h.deinit();
    try twoFrames(&h);
    // The frame pushed the only step-1 entry; the current step is 1.
    try testing.expectEqual(@as(u32, 2), h.historyView(top).length);

    h.removeNavigable(frame);
    // Step 7: its entries are gone...
    try testing.expect(!h.hasNavigable(frame));
    try testing.expect(!h.views.contains(frame));
    // ...the other documents' History lengths with them (stated deviation,
    // see removeNavigable), and the step stays until the update: no longer a
    // used step.
    try testing.expectEqual(@as(u32, 1), h.current_step);
    try testing.expectEqual(@as(u32, 1), h.historyView(top).length);
    try testing.expectEqual(@as(u32, 0), h.historyView(top).index);
    // "Getting the used step": the greatest used step at or before it.
    try testing.expectEqual(@as(?u32, 0), h.usedStepAtOrBefore(h.current_step));
    // Readers of the step treat it as that used step meanwhile.
    try testing.expectEqual(@as(u32, 1), h.lengthAndIndex().length);
    try testing.expectEqual(@as(u32, 0), h.lengthAndIndex().index);
    try testing.expect(h.stepByDelta(-1) == null);
    try testing.expectEqual(@as(?u32, 0), h.stepByDelta(0));

    // "Update for navigable creation/destruction": apply the used step.
    h.setCurrentStep(h.usedStepAtOrBefore(h.current_step).?);
    try testing.expectEqual(@as(u32, 0), h.current_step);
    try testing.expectEqual(@as(u32, 1), h.historyView(top).length);
    try testing.expectEqual(@as(u32, 1), h.historyView(other).length);
}

test "holdAllViews holds every navigable the history has" {
    var h = joint.JointHistory.init(testing.allocator);
    defer h.deinit();
    try twoFrames(&h);
    h.holdAllViews();
    for ([_]u64{ top, frame, other }) |navigable| try testing.expect(h.isViewHeld(navigable));
    h.releaseAllViews();
    for ([_]u64{ top, frame, other }) |navigable| try testing.expect(!h.isViewHeld(navigable));
}

// Lane nav2 F1: "finalize a cross-document navigation" is an item of the
// traversal queue (apply_history_step's .push_replace apply), so a
// cross-document commit never runs inside another apply: it waits behind a
// running traversal and lists its entry after that apply's step 20, and its
// own "apply the push/replace history step" sets the current step at ITS
// step 20 - this test FLIPPED the C2 deviation ("a cross-document commit made
// while an apply runs settles it first"), which now holds only for a commit
// still made inline - a javascript: URL's result (the next test). (An
// embedder's load of the host page made one too until lane loadpath1 made it
// a navigation like any other.)
test "a cross-document finalize lists its entry after the running apply ends, and sets the step at its own step 20" {
    var h = joint.JointHistory.init(testing.allocator);
    defer h.deinit();
    try twoFrames(&h);
    const f0 = h.entryAt(frame, 0).?.id;

    // A traversal of the frame back to f0 runs (target step 0).
    h.holdAllViews();
    h.beginApply(5, 0);
    h.setCurrentEntry(frame, f0);
    // The other frame's response arrives meanwhile: its finalize is queued
    // behind the traversal - nothing is listed, nothing settled.
    try testing.expect(h.isApplying(5));
    try testing.expectEqual(@as(u32, 1), h.current_step);
    // The traversal's step 20.
    h.releaseAllViews();
    h.endApply(5);
    try testing.expectEqual(@as(u32, 0), h.current_step);

    // Then the finalize runs: a push clears the forward history (the frame's
    // f1) and lists the entry at the current step + 1 - without moving the
    // current step, which its push/replace step sets at its step 20.
    const listed = try h.listCrossDocument(other, "http://x.test/o1", null, "http://x.test", .push, null);
    try testing.expectEqual(@as(u32, 1), listed.step);
    try testing.expect(listed.removed);
    try testing.expectEqual(@as(usize, 1), h.entryCount(frame));
    try testing.expectEqual(@as(u32, 0), h.current_step);
    h.holdAllViews();
    h.beginApply(6, listed.step);
    h.setCurrentEntry(other, listed.entry);
    // The navigating frame's current entry is its new one from step 8.2;
    // every document keeps the view it had until the spec writes it.
    try testing.expectEqualStrings("http://x.test/o1", h.currentEntry(other).?.url);
    try testing.expectEqual(@as(u32, 0), h.historyView(top).index);
    // Its new document is active ("update document for history step
    // application"): its view reads the push; the others' wait for step 18.
    h.releaseView(other);
    try testing.expectEqual(@as(u32, 2), h.historyView(other).length);
    try testing.expectEqual(@as(u32, 1), h.historyView(other).index);
    try testing.expectEqual(@as(u32, 0), h.historyView(top).index);
    h.releaseAllViews();
    h.endApply(6);
    try testing.expectEqual(@as(u32, 1), h.current_step);
    try testing.expectEqual(@as(u32, 2), h.historyView(top).length);
    try testing.expectEqual(@as(u32, 1), h.historyView(top).index);
}

test "a cross-document finalize's replace takes the navigable's current entry's place, keeps a same-origin key, and applies the current step" {
    var h = joint.JointHistory.init(testing.allocator);
    defer h.deinit();
    try twoFrames(&h);
    const before = h.currentEntry(other).?;
    const key = before.api_key;
    // The frame's entry sits at step 0, where its parent's document began;
    // the traversable is at step 1.
    try testing.expectEqual(@as(u32, 0), before.step);
    const listed = try h.listCrossDocument(other, "http://x.test/o2", null, "http://x.test", .replace, null);
    try testing.expect(!listed.removed);
    // Step 9's targetStep is the traversable's current step: the apply's
    // step 20 leaves it there (whatwg html "finalize a cross-document
    // navigation" step 9.4) - an apply to the entry's own step would take
    // the whole page back to step 0.
    try testing.expectEqual(@as(u32, 1), listed.step);
    try testing.expectEqual(@as(u32, 1), h.current_step);
    const entry = h.entryById(listed.entry).?;
    try testing.expectEqualStrings("http://x.test/o2", entry.url);
    try testing.expectEqualSlices(u8, &key, &entry.api_key);
    try testing.expectEqual(@as(usize, 1), h.entryCount(other));
}

// Stated deviation (lane nav2 C2; since F1 only a commit made inline - a
// javascript: URL's result; since lane loadpath1 no longer an embedder's
// load, which is a navigation): a commit that is not queued, made while an
// apply runs, settles it first - the step moves to the apply's target and
// the non-changing documents' views are released - and the push lands after
// the target.
test "STATED DEVIATION (inline commits): a commit made inline while an apply runs settles it first" {
    var h = joint.JointHistory.init(testing.allocator);
    defer h.deinit();
    try twoFrames(&h);
    const f0 = h.entryAt(frame, 0).?.id;

    h.holdAllViews();
    h.beginApply(5, 0);
    h.setCurrentEntry(frame, f0);
    // The other frame commits a cross-document push meanwhile.
    try h.commitDocument(other, "http://x.test/o1", null, "http://x.test", .push);
    // The apply was settled: step 0 (its target), then the push at step 1 -
    // which cleared the frame's f1 (forward of the target).
    try testing.expect(!h.isApplying(5));
    try testing.expectEqual(@as(u32, 1), h.current_step);
    try testing.expectEqualStrings("http://x.test/o1", h.currentEntry(other).?.url);
    try testing.expectEqual(f0, h.currentEntry(frame).?.id);
    try testing.expectEqual(@as(usize, 1), h.entryCount(frame));
    // The changing frame's view stays held until its target is active; the
    // non-changing ones were released and read the push.
    try testing.expect(h.isViewHeld(frame));
    try testing.expect(!h.isViewHeld(other));
    try testing.expectEqual(@as(u32, 1), h.historyView(other).index);
    // The apply's own step 20, later, does not move the step back.
    h.endApply(5);
    try testing.expectEqual(@as(u32, 1), h.current_step);
}

// GitHub #1007: a traversal that waits for the pages of frames lets others by
// (apply_history_step.letsBy states the deviation), and the history is at the step
// that it goes to from then on.

/// `frame` goes from f1 (step 1) to f0 (step 0), by the queue's item 7, whose page
/// has not come as something else is let by.
fn frameLate(h: *joint.JointHistory) !void {
    try twoFrames(h);
    h.holdAllViews();
    h.beginApply(7, 0);
    h.setCurrentEntry(frame, h.entryAt(frame, 0).?.id);
    h.stepAside(7);
}

/// The history as each used step shows it: the frame's page, the other's, and a star
/// at the current step.
fn expectSteps(h: *joint.JointHistory, expected: []const u8) !void {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(testing.allocator);
    var steps: std.ArrayListUnmanaged(u32) = .empty;
    defer steps.deinit(testing.allocator);
    try h.usedSteps(testing.allocator, &steps);
    const current = h.usedStepAtOrBefore(h.current_step).?;
    for (steps.items) |step| {
        try out.print(testing.allocator, "[{s} {s}]{s} ", .{
            std.fs.path.basename(h.entryAt(frame, step).?.url),
            std.fs.path.basename(h.entryAt(other, step).?.url),
            if (step == current) "*" else "",
        });
    }
    try testing.expectEqualStrings(expected, std.mem.trimEnd(u8, out.items, " "));
}

fn push(h: *joint.JointHistory, navigable: u64, comptime name: []const u8) !void {
    _ = try h.listCrossDocument(navigable, "http://x.test/" ++ name, null, "http://x.test", .push, null);
    h.current_step += 1;
}

/// history.pushState() in `navigable`'s page, and its finalize.
fn pushState(h: *joint.JointHistory, navigable: u64, comptime name: []const u8) !void {
    const nav = try h.navigateSameDocument(navigable, "http://x.test/" ++ name, .null, .push, null);
    _ = h.finalizeSameDocument(navigable, nav.entry, nav.replaces);
}

test "an apply that lets others by has moved the step, and the frame reads what it did until its page has come" {
    var h = joint.JointHistory.init(testing.allocator);
    defer h.deinit();
    try frameLate(&h);
    try expectSteps(&h, "[f0 o0]* [f1 o0]");
    try testing.expect(!h.isApplying(7));
    try testing.expectEqual(joint.LengthAndIndex{ .length = 2, .index = 1 }, h.historyView(frame));
    try testing.expectEqualStrings("http://x.test/f1", h.apiCurrentView(frame).?.url);
    try testing.expectEqualStrings("http://x.test/f1", h.lateEntry(frame).?.url);
    try testing.expectEqual(joint.LengthAndIndex{ .length = 2, .index = 0 }, h.historyView(other));
    // What another apply holds, it alone releases.
    h.holdAllViews();
    h.releaseAllViews();
    try testing.expect(h.isViewHeld(frame) and !h.isViewHeld(other));

    h.releaseView(frame);
    try testing.expectEqual(joint.LengthAndIndex{ .length = 2, .index = 0 }, h.historyView(frame));
    try testing.expect(h.lateEntry(frame) == null);
    // Its item's end: the step is where it is.
    h.endApply(7);
    h.abandonApply(7);
    try expectSteps(&h, "[f0 o0]* [f1 o0]");
}

test "what others push while a frame's page is still to come is a step after it, and the page that the frame shows is ahead" {
    var h = joint.JointHistory.init(testing.allocator);
    defer h.deinit();
    try frameLate(&h);
    try push(&h, other, "o1");
    try expectSteps(&h, "[f0 o0] [f0 o1]* [f1 o1]");
    try pushState(&h, other, "o2");
    try expectSteps(&h, "[f0 o0] [f0 o1] [f0 o2]* [f1 o2]");
    // The page has come: what is ahead goes by the next push, as ever.
    h.releaseView(frame);
    try push(&h, other, "o3");
    try expectSteps(&h, "[f0 o0] [f0 o1] [f0 o2] [f0 o3]*");
}

test "what the page that is being left pushes comes after its own entry, and its replace takes that one's place" {
    var h = joint.JointHistory.init(testing.allocator);
    defer h.deinit();
    try frameLate(&h);
    try pushState(&h, frame, "f2");
    try expectSteps(&h, "[f0 o0]* [f1 o0] [f2 o0]");
    try testing.expectEqualStrings("http://x.test/f2", h.lateEntry(frame).?.url);
    try push(&h, other, "o1");
    try expectSteps(&h, "[f0 o0] [f0 o1]* [f1 o1] [f2 o1]");
    const nav = try h.navigateSameDocument(frame, "http://x.test/f3", .null, .replace, null);
    _ = h.finalizeSameDocument(frame, nav.entry, nav.replaces);
    try expectSteps(&h, "[f0 o0] [f0 o1]* [f1 o1] [f3 o1]");
    try testing.expectEqualStrings("http://x.test/f3", h.lateEntry(frame).?.url);
}

test "a frame whose page does not come stays on the one that it shows, at the step that has what the window shows" {
    {
        var h = joint.JointHistory.init(testing.allocator);
        defer h.deinit();
        try frameLate(&h);
        try push(&h, other, "o1");
        try h.keepActiveEntry(frame, h.lateEntry(frame).?.id);
        h.releaseView(frame);
        try expectSteps(&h, "[f0 o0] [f0 o1] [f1 o1]*");
        try testing.expectEqualStrings("http://x.test/f1", h.activeEntry(frame).?.url);
        try testing.expectEqual(joint.LengthAndIndex{ .length = 3, .index = 2 }, h.historyView(frame));
    }
    // On its way forward, with something shown to the others since.
    {
        var h = joint.JointHistory.init(testing.allocator);
        defer h.deinit();
        try twoFrames(&h);
        try h.commitDocument(frame, "http://x.test/f2", null, "http://x.test", .push);
        h.current_step = 0;
        h.holdAllViews();
        h.beginApply(7, 2);
        h.setCurrentEntry(frame, h.entryAt(frame, 2).?.id);
        h.stepAside(7);
        try expectSteps(&h, "[f0 o0] [f1 o0] [f2 o0]*");
        try push(&h, other, "o1");
        try expectSteps(&h, "[f0 o0] [f1 o0] [f2 o0] [f2 o1]*");
        try h.keepActiveEntry(frame, h.lateEntry(frame).?.id);
        h.releaseView(frame);
        try expectSteps(&h, "[f0 o0] [f0 o1]* [f1 o1] [f2 o1]");
        try testing.expectEqualStrings("http://x.test/f0", h.activeEntry(frame).?.url);
    }
    // On its way forward, with nothing shown to the others: where it was.
    {
        var h = joint.JointHistory.init(testing.allocator);
        defer h.deinit();
        try twoFrames(&h);
        try h.commitDocument(frame, "http://x.test/f2", null, "http://x.test", .push);
        h.current_step = 0;
        h.holdAllViews();
        h.beginApply(7, 1);
        h.setCurrentEntry(frame, h.entryAt(frame, 1).?.id);
        h.stepAside(7);
        try h.keepActiveEntry(frame, h.lateEntry(frame).?.id);
        h.releaseView(frame);
        try expectSteps(&h, "[f0 o0]* [f1 o0] [f2 o0]");
    }
}

test "of two frames whose pages are still to come, the one whose does not come is kept where no step has both" {
    var h = joint.JointHistory.init(testing.allocator);
    defer h.deinit();
    try twoFrames(&h);
    try h.commitDocument(other, "http://x.test/o1", null, "http://x.test", .push);
    h.holdAllViews();
    h.beginApply(7, 0);
    h.setCurrentEntry(frame, h.entryAt(frame, 0).?.id);
    h.setCurrentEntry(other, h.entryAt(other, 0).?.id);
    h.stepAside(7);
    try expectSteps(&h, "[f0 o0]* [f1 o0] [f1 o1]");
    // The other's page does not come: the window shows [f1 o1] still.
    try h.keepActiveEntry(other, h.lateEntry(other).?.id);
    h.releaseView(other);
    try expectSteps(&h, "[f0 o0]* [f1 o0] [f1 o1]");
    try testing.expectEqualStrings("http://x.test/o1", h.activeEntry(other).?.url);
}

test "the frames of a page that is being left are late with it, and a new document of the page around it takes them all away" {
    const inner: u64 = 4;
    var h = joint.JointHistory.init(testing.allocator);
    defer h.deinit();
    try twoFrames(&h);
    try h.addChildInitialEntry(inner, frame, "http://x.test/i0", null, "http://x.test", .{});
    try h.commitDocument(inner, "http://x.test/i1", null, "http://x.test", .push);
    h.holdAllViews();
    h.beginApply(7, 0);
    h.setCurrentEntry(frame, h.entryAt(frame, 0).?.id);
    h.stepAside(7);
    try testing.expectEqualStrings("http://x.test/i1", h.lateEntry(inner).?.url);
    try push(&h, other, "o1");
    // The frame's page and what it has in it, a step further on.
    try expectSteps(&h, "[f0 o0] [f0 o1]* [f1 o1] [f1 o1]");
    try testing.expectEqualStrings("http://x.test/i1", h.apiCurrentView(inner).?.url);
    // The page that the frame is in goes on: nothing is ahead of that.
    try h.commitDocument(top, "http://x.test/t2", null, "http://x.test", .push);
    try expectSteps(&h, "[f0 o0] [f0 o1] [f0 o1]*");
    try testing.expect(h.lateEntry(frame) == null and h.lateEntry(inner) == null);
}
