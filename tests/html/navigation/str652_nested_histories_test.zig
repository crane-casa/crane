//! The nested histories of a joint session history (GitHub #449, #470;
//! [ruling str652-54]; joint_history NestedHistory): what the frames of a
//! document leave to its document state, who takes it up, and which step a
//! replace takes the place of. Pages show the same in
//! tests/html/str652_frame_history_test.zig.
//!
//! The last test is the definition: a history in which each step is the
//! whole page - its document, its frames' and theirs - as Blink's and
//! Gecko's lists of page entries have it, and every step of the joint history
//! shows the page that list says, whatever was navigated, replaced, reloaded
//! and traversed before.

const std = @import("std");
const testing = std.testing;
const joint = @import("html_core").navigation.joint_history;
const JointHistory = joint.JointHistory;
const FrameIdentity = joint.FrameIdentity;

const origin = "http://x.test";
const top: u64 = 1;

/// A history of one page, /page, with the frames that `identities` say, each
/// navigated from about:blank to its src, /src<i>. Their ids are 2, 3, ...
fn pageWith(identities: []const FrameIdentity) !JointHistory {
    var h = JointHistory.init(testing.allocator);
    errdefer h.deinit();
    try h.addInitialEntry(top, origin ++ "/page", null, origin);
    for (identities, 2..) |identity, id| try frame(&h, id, top, identity, id - 2);
    return h;
}

fn frame(h: *JointHistory, id: u64, parent: u64, identity: FrameIdentity, src: usize) !void {
    try h.addChildInitialEntry(id, parent, "about:blank", null, origin, identity);
    var buffer: [64]u8 = undefined;
    if (h.restoredEntry(id) == null) try h.commitDocument(id, try std.fmt.bufPrint(&buffer, origin ++ "/src{d}", .{src}), null, origin, .replace);
}

/// The current entry of the page is loaded again by a `kind`, in place of the
/// document whose frames `gone` are.
fn loadAgain(h: *JointHistory, gone: []const u64, kind: joint.NavigationType) !void {
    _ = h.leaveWithDocument(gone);
    try h.recordActivation(h.currentEntry(top).?.id, kind, null);
}

fn go(h: *JointHistory, navigable: u64, path: []const u8, handling: joint.HistoryHandling) !void {
    var buffer: [64]u8 = undefined;
    try h.commitDocument(navigable, try std.fmt.bufPrint(&buffer, origin ++ "{s}", .{path}), null, origin, handling);
}

/// What `navigable` shows at each used step, as paths: "-" for nothing yet.
fn expectSteps(h: *JointHistory, navigable: u64, expected: []const u8) !void {
    var steps: std.ArrayListUnmanaged(u32) = .empty;
    defer steps.deinit(testing.allocator);
    try h.usedSteps(testing.allocator, &steps);
    var shown: std.Io.Writer.Allocating = .init(testing.allocator);
    defer shown.deinit();
    for (steps.items, 0..) |step, i| {
        if (i > 0) try shown.writer.writeByte(' ');
        const entry = h.entryAt(navigable, step);
        try shown.writer.writeAll(if (entry) |e| (if (std.mem.startsWith(u8, e.url, origin)) e.url[origin.len..] else e.url) else "-");
    }
    try testing.expectEqualStrings(expected, shown.written());
}

test "the frame of a document loaded again takes up the steps of its name, or with none of its place; the entry of the step waits for its first navigation" {
    var h = try pageWith(&.{ .{ .name = "one", .place = .{ .frame = 0 } }, .{ .place = .{ .frame = 1 } }, .{ .name = "one", .place = .{ .frame = 2 } } });
    defer h.deinit();
    try go(&h, 2, "/a", .push);
    try go(&h, 3, "/b", .push);
    try go(&h, 4, "/c", .push);
    try testing.expectEqual(@as(u32, 4), h.lengthAndIndex().length);
    try go(&h, top, "/away", .push);
    const away = h.currentEntry(top).?.id;
    _ = h.leaveWithDocument(&.{ 2, 3, 4 });
    try testing.expectEqual(@as(u32, 5), h.lengthAndIndex().length);
    h.setCurrentStep(h.entryAt(top, 0).?.step + 3);
    try h.recordActivation(h.currentEntry(top).?.id, .traverse, null);
    try testing.expect(h.currentEntry(top).?.id != away);

    // Two of one name, in their order; one of no name, at its place now.
    try h.addChildInitialEntry(12, top, "about:blank", null, origin, .{ .name = "one", .place = .{ .frame = 0 } });
    try h.addChildInitialEntry(14, top, "about:blank", null, origin, .{ .name = "one", .place = .{ .frame = 1 } });
    try h.addChildInitialEntry(13, top, "about:blank", null, origin, .{ .place = .{ .frame = 1 } });
    // A fourth has nothing to take up, whatever its place or name; and an
    // object is no iframe.
    try h.addChildInitialEntry(17, top, "about:blank", null, origin, .{ .place = .{ .embedded = 1 } });
    try h.addChildInitialEntry(15, top, "about:blank", null, origin, .{ .place = .{ .frame = 1 } });
    try h.addChildInitialEntry(16, top, "about:blank", null, origin, .{ .name = "one", .place = .{ .frame = 0 } });
    try expectSteps(&h, 12, "/src0 /a /a /a /a");
    try expectSteps(&h, 13, "/src1 /src1 /b /b /b");
    try expectSteps(&h, 14, "/src2 /src2 /src2 /c /c");
    try expectSteps(&h, 15, "about:blank about:blank about:blank about:blank about:blank");
    for ([_]u64{ 15, 16, 17, top }) |other| try testing.expect(h.restoredEntry(other) == null);

    // Until its navigation commits, the frame's own entry is its about:blank
    // document's: not the state and not the key of the page it is to be.
    const restored = h.restoredEntry(12).?;
    try testing.expectEqualStrings(origin ++ "/a", restored.url);
    const shown = h.currentEntry(12).?;
    try testing.expectEqualStrings("about:blank", shown.url);
    try testing.expect(shown.id != restored.id and shown.document_state != restored.document_state);
    try testing.expectEqual(@as(u32, 5), h.lengthAndIndex().length);
    // The commit of a navigation to it (HTMLIFrameElement recordInHistory).
    h.dropPending(12);
    try testing.expectEqual(restored, h.currentEntry(12).?);
    try testing.expect(h.restoredEntry(12) == null);
}

test "a reloaded document's frame loads its src in place of the entry of the step alone, and the other steps are its own" {
    var h = try pageWith(&.{.{}});
    defer h.deinit();
    try go(&h, 2, "/a", .push);
    try go(&h, 2, "/b", .push);
    h.setCurrentStep(h.current_step - 1);
    try loadAgain(&h, &.{2}, .reload);
    try frame(&h, 3, top, .{}, 7);
    try expectSteps(&h, 3, "/src0 /src7 /b");
    try testing.expect(!h.hasPending(3));
    try testing.expectEqual(@as(usize, 0), h.left.count());
    // A frame that stays on about:blank has that document's entry there.
    try loadAgain(&h, &.{3}, .reload);
    try h.addChildInitialEntry(4, top, "about:blank", null, origin, .{});
    h.settleInitialDocument(4);
    try expectSteps(&h, 4, "/src0 about:blank /b");
    // And after a traversal the entry is the document's again, its state too.
    var document: u8 = 0;
    const entry = h.currentEntry(4).?;
    entry.state = .{ .string = try testing.allocator.dupe(u8, "kept") };
    try loadAgain(&h, &.{4}, .traverse);
    try h.addChildInitialEntry(5, top, "about:blank", &document, origin, .{});
    h.settleInitialDocument(5);
    try expectSteps(&h, 5, "/src0 about:blank /b");
    try testing.expectEqualStrings("kept", h.currentEntry(5).?.state.string);
    try testing.expectEqual(@as(?*anyopaque, @ptrCast(&document)), h.currentEntry(5).?.document);
}

test "script's pushState() on the first about:blank document of a frame that took up steps is a step after its entry's" {
    var h = try pageWith(&.{.{}});
    defer h.deinit();
    try go(&h, 2, "/a", .push);
    try loadAgain(&h, &.{2}, .traverse);
    try h.addChildInitialEntry(3, top, "about:blank", null, origin, .{});
    const pushed = try h.navigateSameDocument(3, "about:blank#p", .null, .push, null);
    // Its first navigation would be to its src now, as after any other.
    try testing.expect(h.restoredEntry(3) == null);
    _ = h.finalizeSameDocument(3, pushed.entry, pushed.replaces);
    try expectSteps(&h, 3, "/src0 about:blank about:blank#p");
}

test "an inline commit lists the synchronous navigations before it, and no frame's entry that waits for its document" {
    var h = try pageWith(&.{ .{ .place = .{ .frame = 0 } }, .{ .place = .{ .frame = 1 } } });
    defer h.deinit();
    try go(&h, 2, "/a", .push);
    try loadAgain(&h, &.{ 2, 3 }, .traverse);
    try h.addChildInitialEntry(4, top, "about:blank", null, origin, .{ .place = .{ .frame = 0 } });
    try h.addChildInitialEntry(5, top, "about:blank", null, origin, .{ .place = .{ .frame = 1 } });
    try go(&h, 5, "/b", .replace);
    try testing.expectEqualStrings(origin ++ "/a", h.restoredEntry(4).?.url);
    try expectSteps(&h, 4, "/src0 /a");
    try expectSteps(&h, 5, "/b /b");
}

test "a frame that script made leaves nothing: its steps go with its document, and those of the frames in it" {
    var h = try pageWith(&.{ .{ .place = .{ .frame = 0 } }, .{ .place = .by_script } });
    defer h.deinit();
    try frame(&h, 4, 3, .{ .place = .{ .frame = 0 } }, 4);
    try go(&h, 3, "/s", .push);
    // Its new document's frame.
    try frame(&h, 5, 3, .{ .place = .{ .frame = 0 } }, 5);
    try go(&h, 5, "/t", .push);
    try go(&h, 2, "/a", .push);
    try testing.expectEqual(@as(u32, 4), h.lengthAndIndex().length);
    try go(&h, top, "/away", .push);
    try testing.expect(h.leaveWithDocument(&.{ 2, 3, 4, 5 }));
    try expectSteps(&h, top, "/page /page /away");
    try testing.expect(!h.leaveWithDocument(&.{2}));
    // Made by script again, it is another; one that the parser makes is not it.
    h.setCurrentStep(h.usedStepAtOrBefore(h.current_step - 1).?);
    try h.recordActivation(h.currentEntry(top).?.id, .traverse, null);
    try h.addChildInitialEntry(6, top, "about:blank", null, origin, .{ .place = .by_script });
    try h.addChildInitialEntry(7, top, "about:blank", null, origin, .{ .place = .{ .frame = 1 } });
    try testing.expect(h.restoredEntry(6) == null and h.restoredEntry(7) == null);
    try h.addChildInitialEntry(8, top, "about:blank", null, origin, .{ .place = .{ .frame = 0 } });
    try testing.expectEqualStrings(origin ++ "/a", h.restoredEntry(8).?.url);
}

test "a replace takes the place of the current step alone when the page's frames made steps, with a key of its own; the step's record goes with it" {
    var h = try pageWith(&.{.{}});
    defer h.deinit();
    try go(&h, 2, "/a", .push);
    try go(&h, 2, "/b", .push);
    const key = h.currentEntry(top).?.api_key;
    var before: std.ArrayList(joint.NavigationEntry) = .empty;
    defer before.deinit(testing.allocator);
    _ = try h.navigationEntries(testing.allocator, &before);
    const ids = [3]u64{ before.items[0].id, before.items[1].id, before.items[2].id };

    _ = h.leaveWithDocument(&.{2});
    try go(&h, top, "/new", .replace);
    h.recordNavigationEntry(h.currentEntry(top).?.id, .typed, origin ++ "/new");
    try expectSteps(&h, top, "/page /page /new");
    try expectSteps(&h, 2, "/src0 /a /a");
    try testing.expect(!std.mem.eql(u8, &key, &h.currentEntry(top).?.api_key));
    try testing.expectEqualSlices(u8, &key, &h.entryAt(top, h.current_step - 1).?.api_key);
    var after: std.ArrayList(joint.NavigationEntry) = .empty;
    defer after.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 2), try h.navigationEntries(testing.allocator, &after));
    try testing.expectEqual(@as(usize, 3), after.items.len);
    try testing.expect(after.items[0].id == ids[0] and after.items[1].id == ids[1] and after.items[2].id != ids[2]);
    try testing.expect(after.items[2].transition == .typed and after.items[1].transition == .auto_toplevel);

    // Replaced again, it has no steps to leave to another: in place, its key
    // kept.
    const new_key = h.currentEntry(top).?.api_key;
    try go(&h, top, "/newer", .replace);
    try expectSteps(&h, top, "/page /page /newer");
    try testing.expectEqualSlices(u8, &new_key, &h.currentEntry(top).?.api_key);
}

test "a replace between the steps of the page's frames, at their first and at a middle one: the page is shown before and after it, until a push ends that" {
    var h = try pageWith(&.{.{}});
    defer h.deinit();
    try go(&h, 2, "/a", .push);
    try go(&h, 2, "/b", .push);
    h.setCurrentStep(h.current_step - 1);
    _ = h.leaveWithDocument(&.{2});
    try go(&h, top, "/middle", .replace);
    try expectSteps(&h, top, "/page /middle /page");
    try expectSteps(&h, 2, "/src0 /src0 /b");
    h.setCurrentStep(h.current_step - 1);
    try go(&h, top, "/first", .replace);
    // What is left of the page is its last step, and there it begins.
    try expectSteps(&h, top, "/first /middle /page");
    try expectSteps(&h, 2, "- - /b");
    h.setCurrentStep(h.current_step + 1);
    try h.addChildInitialEntry(3, top, "about:blank", null, origin, .{});
    try go(&h, 3, "/src3", .replace);
    try go(&h, 3, "/c", .push);
    try expectSteps(&h, top, "/first /middle /middle");
    try expectSteps(&h, 3, "- /src3 /c");
    // The page's steps are all gone, and with them what its frame had left.
    try testing.expectEqual(@as(usize, 0), h.left.count());
    try testing.expectEqual(@as(usize, 1), h.entries.nested.count());
}

test "a replace of one of a page's entries leaves the steps of the page's other entries, its frame's among them" {
    var h = try pageWith(&.{.{}});
    defer h.deinit();
    try go(&h, 2, "/a", .push);
    try h.commitSameDocument(top, origin ++ "/page#x", .null, .push, null);
    try go(&h, 2, "/b", .push);
    // At /page, its frame at /a: /page is shown at its first step too, and
    // /page#x has the frame at /a still.
    h.setCurrentStep(h.current_step - 2);
    _ = h.leaveWithDocument(&.{2});
    try go(&h, top, "/new", .replace);
    try expectSteps(&h, top, "/page /new /page#x /page#x");
    try expectSteps(&h, 2, "/src0 /src0 /a /b");
    // At the first step the frame made none: /page itself is replaced.
    h.setCurrentStep(h.current_step - 1);
    try go(&h, top, "/newer", .replace);
    try expectSteps(&h, top, "/newer /new /page#x /page#x");
    try expectSteps(&h, 2, "- - /a /b");
}

test "a history saved and restored, twice, has the frames' steps for the documents that are loaded into it" {
    var h = try pageWith(&.{ .{ .name = "one", .place = .{ .frame = 0 } }, .{ .place = .by_script } });
    defer h.deinit();
    try go(&h, 2, "/a", .push);
    try go(&h, 3, "/s", .push);
    try frame(&h, 4, 2, .{ .place = .{ .frame = 0 } }, 4);
    try go(&h, 4, "/n", .push);
    var saved = try h.save(testing.allocator);
    defer saved.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 2), saved.nested.len);

    var once = JointHistory.init(testing.allocator);
    defer once.deinit();
    try once.addInitialEntry(7, "about:blank", null, "null");
    try once.restore(7, &saved, .afresh);
    var again = try once.save(testing.allocator);
    defer again.deinit(testing.allocator);
    var twice = JointHistory.init(testing.allocator);
    defer twice.deinit();
    try twice.addInitialEntry(8, "about:blank", null, "null");
    try twice.restore(8, &again, .kept);
    try expectSteps(&twice, 8, "/page /page /page");
    try twice.recordActivation(twice.currentEntry(8).?.id, .traverse, null);
    try twice.addChildInitialEntry(9, 8, "about:blank", null, origin, .{ .name = "one" });
    try expectSteps(&twice, 9, "/src0 /a /a");
    try testing.expectEqualStrings(origin ++ "/a", twice.restoredEntry(9).?.url);
    twice.dropPending(9);
    try twice.recordActivation(twice.currentEntry(9).?.id, .traverse, null);
    try twice.addChildInitialEntry(10, 9, "about:blank", null, origin, .{});
    try expectSteps(&twice, 10, "- /src4 /n");
}

// ---------------------------------------------------------------------------
// The definition: a list of whole pages
// ---------------------------------------------------------------------------

/// One step of the list: the document of the page, of each of its two frames
/// and of the frame in each of those, by numbers. A number is one navigation's,
/// and its URL is /<number>. The entry that a document is at has a URL of its
/// own once the document has called pushState().
const Step = struct { page: u32, frames: [2]u32, inner: [2]u32, page_url: u32, frame_urls: [2]u32 };

/// A page of two frames, each with a frame in it, in a joint history and in a
/// list of `Step`s, navigated in both the same way.
const Both = struct {
    h: JointHistory,
    list: std.ArrayListUnmanaged(Step) = .empty,
    current: usize = 0,
    next_url: u32 = 1,
    next_navigable: u64 = top + 1,
    token: u64 = 1,
    /// The navigables of the document shown.
    frames: [2]u64 = undefined,
    inner: [2]u64 = undefined,

    fn start() !Both {
        var self: Both = .{ .h = .init(testing.allocator) };
        try self.h.addInitialEntry(top, "about:blank", null, origin);
        try self.list.append(testing.allocator, undefined);
        try self.navigatePage(.replace);
        return self;
    }

    fn deinit(self: *Both) void {
        self.h.deinit();
        self.list.deinit(testing.allocator);
    }

    fn url(self: *Both, buffer: []u8) !struct { u32, []const u8 } {
        const n = self.next_url;
        self.next_url += 1;
        return .{ n, try std.fmt.bufPrint(buffer, origin ++ "/{d}", .{n}) };
    }

    /// "Finalize a cross-document navigation" of `navigable` as the traversal
    /// queue runs it: the entry listed, the old document's frames `gone`
    /// unloaded, the new one active (HTMLIFrameElement listBeforeUnload,
    /// destroyChildNavigables, recordInHistory). The apply ends with the
    /// document's own frames made, which `then` does.
    fn commit(self: *Both, navigable: u64, handling: joint.HistoryHandling, gone: []const u64, context: anytype, then: *const fn (@TypeOf(context), *Both) anyerror!void) !u32 {
        var buffer: [64]u8 = undefined;
        const n, const to = try self.url(&buffer);
        const h = &self.h;
        const listed = try h.listCrossDocument(navigable, to, null, origin, handling, h.prepareDocument(navigable, origin, handling));
        h.beginApply(self.token, listed.step);
        h.setCurrentEntry(navigable, listed.entry);
        _ = h.leaveWithDocument(gone);
        try h.recordActivation(listed.entry, if (handling == .push) .push else .replace, null);
        h.dropPending(navigable);
        if (listed.replaced) |replaced| h.dropReplacedStep(replaced);
        try then(context, self);
        h.endApply(self.token);
        self.token += 1;
        return n;
    }

    const Nothing = struct {
        fn more(_: void, _: *Both) !void {}
    };

    /// The two frames of a new document of the page are made, and then each
    /// goes to its src or to the entry it was at.
    fn makeFrames(_: void, self: *Both) !void {
        for (&self.frames, 0..) |*slot, i| {
            slot.* = self.next_navigable;
            self.next_navigable += 1;
            try self.h.addChildInitialEntry(slot.*, top, "about:blank", null, origin, if (i == 0) .{ .name = "one" } else .{ .place = .{ .frame = 1 } });
        }
    }

    fn makeInner(i: usize, self: *Both) !void {
        self.inner[i] = self.next_navigable;
        self.next_navigable += 1;
        try self.h.addChildInitialEntry(self.inner[i], self.frames[i], "about:blank", null, origin, .{});
    }

    /// The first navigation of a frame made for a new document: whether it
    /// was to an entry the frame had taken up.
    fn takesUp(self: *Both, navigable: u64) !bool {
        const entry = self.h.restoredEntry(navigable) orelse return false;
        try self.h.recordActivation(entry.id, .traverse, null);
        self.h.dropPending(navigable);
        return true;
    }

    /// The page's frames go to their srcs - or, where a traversal loaded the
    /// page, to their entries - and the frames in them after them.
    fn loadFrames(self: *Both) !void {
        for (0..2) |i| {
            if (try self.takesUp(self.frames[i])) {
                try makeInner(i, self);
                try self.loadInner(i);
            } else try self.navigateFrame(i, .replace, &.{});
        }
    }

    fn loadInner(self: *Both, i: usize) !void {
        if (!try self.takesUp(self.inner[i])) try self.navigateInner(i, .replace);
    }

    fn aliveNow(self: *const Both) [4]u64 {
        return .{ self.frames[0], self.frames[1], self.inner[0], self.inner[1] };
    }

    fn navigatePage(self: *Both, handling: joint.HistoryHandling) !void {
        const gone = self.aliveNow();
        const n = try self.commit(top, handling, if (self.next_navigable == top + 1) &.{} else &gone, {}, &makeFrames);
        self.step(handling);
        // Every step of the replaced document is one of its frames'.
        self.list.items[self.current] = .{ .page = n, .frames = .{ 0, 0 }, .inner = .{ 0, 0 }, .page_url = n, .frame_urls = .{ 0, 0 } };
        try self.loadFrames();
    }

    /// The list's step for a navigation: a new one after the current.
    fn step(self: *Both, handling: joint.HistoryHandling) void {
        if (handling == .replace) return;
        self.list.shrinkRetainingCapacity(self.current + 1);
        self.list.append(testing.allocator, self.list.items[self.current]) catch unreachable;
        self.current += 1;
    }

    fn navigateFrame(self: *Both, i: usize, handling: joint.HistoryHandling, gone: []const u64) !void {
        const n = try self.commit(self.frames[i], handling, gone, i, &makeInner);
        const old = self.list.items[self.current];
        self.step(handling);
        // A replace: the entry's other steps show the new document too (HTML),
        // unless the frame in the old one made steps there - then they are
        // the old one's still.
        const alone = handling == .push or for (self.list.items) |s| {
            if (sameFrameEntry(s, old, i) and s.inner[i] != old.inner[i]) break true;
        } else false;
        for (self.list.items, 0..) |*s, at| {
            if (at != self.current and (alone or !sameFrameEntry(s.*, old, i))) continue;
            s.frames[i] = n;
            s.frame_urls[i] = n;
            s.inner[i] = 0;
        }
        try self.loadInner(i);
    }

    fn navigateInner(self: *Both, i: usize, handling: joint.HistoryHandling) !void {
        const n = try self.commit(self.inner[i], handling, &.{}, {}, &Nothing.more);
        const old = self.list.items[self.current];
        self.step(handling);
        for (self.list.items, 0..) |*s, at| {
            if (at == self.current or (handling == .replace and s.page == old.page and s.frames[i] == old.frames[i] and s.inner[i] == old.inner[i])) s.inner[i] = n;
        }
    }

    fn sameFrameEntry(a: Step, b: Step, i: usize) bool {
        return a.page == b.page and a.frames[i] == b.frames[i] and a.frame_urls[i] == b.frame_urls[i];
    }

    /// pushState() in the page, for null, or in its frame `i`.
    fn pushSameDocument(self: *Both, i: ?usize) !void {
        var buffer: [64]u8 = undefined;
        const n, const to = try self.url(&buffer);
        try self.h.commitSameDocument(if (i) |f| self.frames[f] else top, to, .null, .push, null);
        self.step(.push);
        const s = &self.list.items[self.current];
        if (i) |f| s.frame_urls[f] = n else s.page_url = n;
    }

    fn reload(self: *Both) !void {
        const h = &self.h;
        h.beginApply(self.token, h.current_step);
        const gone = self.aliveNow();
        _ = h.leaveWithDocument(&gone);
        try h.recordActivation(h.listedCurrentEntry(top).?.id, .reload, null);
        try makeFrames({}, self);
        h.endApply(self.token);
        self.token += 1;
        try self.loadFrames();
    }

    /// "Apply the traverse history step" to the list's step `to`: the page is
    /// loaded again when its entry changes, or else the frames whose do.
    fn traverse(self: *Both, to: usize) !void {
        const h = &self.h;
        var steps: std.ArrayListUnmanaged(u32) = .empty;
        defer steps.deinit(testing.allocator);
        try h.usedSteps(testing.allocator, &steps);
        const target = steps.items[to];
        const from_page = h.listedCurrentEntry(top).?;
        const page = h.entryAt(top, target).?;
        self.current = to;
        if (page.document_state != from_page.document_state) {
            h.beginApply(self.token, target);
            h.setCurrentEntry(top, page.id);
            const gone = self.aliveNow();
            _ = h.leaveWithDocument(&gone);
            try h.recordActivation(page.id, .traverse, null);
            try makeFrames({}, self);
            h.endApply(self.token);
            self.token += 1;
            return self.loadFrames();
        }
        var changed: [2]bool = undefined;
        for (&changed, self.frames) |*c, id| c.* = h.listedCurrentEntry(id).?.document_state != h.entryAt(id, target).?.document_state;
        h.beginApply(self.token, target);
        h.setCurrentEntry(top, page.id);
        for (self.frames) |id| h.setCurrentEntry(id, h.entryAt(id, target).?.id);
        for (self.inner, changed) |id, c| if (!c) h.setCurrentEntry(id, h.entryAt(id, target).?.id);
        for (0..2) |i| if (changed[i]) {
            _ = h.leaveWithDocument(&.{self.inner[i]});
            try h.recordActivation(h.entryAt(self.frames[i], target).?.id, .traverse, null);
            try makeInner(i, self);
        };
        h.endApply(self.token);
        self.token += 1;
        for (0..2) |i| if (changed[i]) try self.loadInner(i);
    }

    /// Every entry, and whose it is: for a failure.
    fn print(self: *Both) void {
        std.debug.print("at {d} of {d}, step {d}; frames {any}, in them {any}\n", .{ self.current, self.list.items.len, self.h.current_step, self.frames, self.inner });
        var all = self.h.entries.all();
        while (all.next()) |entry| std.debug.print("  navigable {d} step {d}..{?d} state {d} {s}{s}\n", .{ entry.navigable, entry.step, entry.until, entry.document_state, entry.url, if (entry.pending) " pending" else "" });
        for (self.h.entries.nested.values()) |record| std.debug.print("  nested {d} of state {d}{s}\n", .{ record.navigable, record.document_state, if (self.h.left.contains(record.navigable)) ", left" else "" });
        for (self.list.items) |s| std.debug.print("  list {any}\n", .{s});
    }

    fn expectUrl(self: *Both, navigable: u64, at: u32, expected: u32) !void {
        var buffer: [64]u8 = undefined;
        const entry = self.h.entryAt(navigable, at) orelse return error.NothingShown;
        try testing.expectEqualStrings(try std.fmt.bufPrint(&buffer, origin ++ "/{d}", .{expected}), entry.url);
    }

    /// Every step of the joint history shows what the list says it does: the
    /// page of each, and the frames of the document shown at each step of its.
    fn check(self: *Both) !void {
        const h = &self.h;
        var steps: std.ArrayListUnmanaged(u32) = .empty;
        defer steps.deinit(testing.allocator);
        try h.usedSteps(testing.allocator, &steps);
        try testing.expectEqual(self.list.items.len, steps.items.len);
        try testing.expectEqual(steps.items[self.current], h.current_step);
        const now = self.list.items[self.current];
        for (self.list.items, steps.items) |s, at| {
            try self.expectUrl(top, at, s.page_url);
            if (s.page != now.page) continue;
            for (0..2) |i| {
                try self.expectUrl(self.frames[i], at, s.frame_urls[i]);
                if (s.frames[i] == now.frames[i]) try self.expectUrl(self.inner[i], at, s.inner[i]);
            }
        }
        // One step's record each, as the browser lists them.
        var listed: std.ArrayList(joint.NavigationEntry) = .empty;
        defer listed.deinit(testing.allocator);
        try testing.expectEqual(self.current, try h.navigationEntries(testing.allocator, &listed));
        for (listed.items, 0..) |entry, i| for (listed.items[0..i]) |earlier| try testing.expect(earlier.id != entry.id);
        // No two entries of the page share a key, and nothing waits.
        const pages = h.entries.listedOf(top);
        for (pages, 0..) |entry, i| for (pages[0..i]) |other| try testing.expect(!std.mem.eql(u8, &entry.api_key, &other.api_key));
        try testing.expectEqual(@as(usize, 0), h.entries.pending.items.len);
        // Nothing is kept that no document state in the history lists.
        for (h.entries.nested.values()) |record| try testing.expect(h.hasDocumentState(record.document_state) and h.hasNavigable(record.navigable));
    }
};

test "every step shows the page that a list of whole pages has there, after any navigations, replaces, reloads and traversals" {
    var seed: u64 = 1;
    while (seed <= 300) : (seed += 1) {
        var prng = std.Random.DefaultPrng.init(seed);
        const random = prng.random();
        var both = try Both.start();
        defer both.deinit();
        var said: [40]u8 = undefined;
        for (&said, 0..) |*op, n| {
            const i = random.uintLessThan(usize, 2);
            op.* = "FFfIIirPpRSSssTTTTTTT"[random.uintLessThan(usize, 21)];
            errdefer {
                std.debug.print("seed {d}: {s}\n", .{ seed, said[0 .. n + 1] });
                both.print();
            }
            switch (op.*) {
                'F' => try both.navigateFrame(i, .push, &.{both.inner[i]}),
                'f' => try both.navigateFrame(i, .replace, &.{both.inner[i]}),
                'I' => try both.navigateInner(i, .push),
                'i' => try both.navigateInner(i, .replace),
                'P' => try both.navigatePage(.push),
                'p', 'r' => try both.navigatePage(.replace),
                'R' => try both.reload(),
                'S' => try both.pushSameDocument(null),
                's' => try both.pushSameDocument(i),
                else => try both.traverse(random.uintLessThan(usize, both.list.items.len)),
            }
            try both.check();
        }
    }
}
