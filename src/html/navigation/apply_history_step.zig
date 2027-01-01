//! HTML 7.4.6.1 "apply the history step", run as items of a traversable's
//! session history traversal queue (traversal_queue.zig): the traversals of
//! "traverse the history by a delta" and the navigation API, "apply the
//! reload history step", "update for navigable creation/destruction", and
//! "finalize a cross-document navigation" with the "apply the push/replace
//! history step" it ends with (lane nav2 F1: `.push_replace`, whose one
//! changing navigable's step-12 job is the rest of its commit - the entry
//! listed, then the displayed document unloaded and the new one made active,
//! dom.navigables.commitNavigation).
//!
//! Spec: https://html.spec.whatwg.org/multipage/browsing-the-web.html#apply-the-history-step
//!
//! One item is one apply, run from the queue's service task on the
//! traversable's loop, in phases:
//!
//! 1. `run` (steps 2-12): the target step; the initiator check; checking if
//!    unloading is canceled (the traversable's beforeunload and traverse
//!    navigate event, then the other documents' beforeunload); the changing
//!    and the non-changing navigables; step 8 for each changing one - its
//!    current session history entry is its target (JointHistory.beginApply,
//!    setCurrentEntry), and one whose target is not its active document has
//!    its ongoing navigation set to "traversal"; every view held
//!    (JointHistory.holdAllViews); then step 12: a task per changing
//!    navigable on its active window's loop, each waited for.
//! 2. Each step-12 task: the traverse navigate event (12.7), then a
//!    same-document change queues its afterPotentialUnloads task (14.10.2),
//!    which runs "update document for history step application"; a
//!    cross-document change populates its target entry's document
//!    (dom.navigables.traverseNavigable), whose navigation reports its end -
//!    the new document made active (the change job's end, 14.12.6), failed,
//!    aborted, superseded or its navigable gone.
//! 3. `proceed` once every change job has ended (steps 15-19): a task per
//!    non-changing navigable whose History length or index changes, each
//!    writing its view, each waited for.
//! 4. `proceed` again (step 20): the current session history step.
//!
//! Every task carries the traversable's ID, the item's token and its
//! navigable's ID, never a pointer: a task whose item ended, or whose
//! navigable went, finds nothing and ends its wait; a dropped task ends it
//! too, so the queue always reaches its next item (integrator's condition
//! 2).
//!
//! Engine-free: what needs a window, a realm or a document comes from
//! History through dom.history_traversal (H-NAV2-HT-APPLY); the navigation
//! API and the navigation machinery through their own hooks.
//!
//! Stated deviations:
//! - Step 5 fires beforeunload at each crossing navigable's active document
//!   and its descendants', parents first, as browsers do for a navigation
//!   away (lane nav2 C1); the spec names the crossing navigables' documents
//!   only.
//! - Step 8.3.2-3 (the ongoing navigate event and API method tracker set to
//!   null, so a successful cross-document traversal fires no navigateerror)
//!   is not modelled: with 8.4 no navigation of the navigable can abort them
//!   before it unloads, and their promises never settle in the spec either
//!   (integrator, 2026-10-28).
//! - Step 14.1: while a traversal waits for its change jobs, the
//!   synchronous navigation steps ("finalize a same-document navigation",
//!   `FinalizeItem`) whose target navigable is not in its must-wait set
//!   (`mustWait`) run nested, from the queue's service task
//!   (TraversalQueue.jumpAhead). Only a traversal lets them: the step 20 of
//!   a reload, an update for navigable creation/destruction or a finalize's
//!   own push/replace step would set the current step back under a jumped
//!   push (whatwg/html#10232, #12961). A cross-document navigation's
//!   finalize is an apply of its own (.push_replace, lane nav2 F1), which
//!   waits; only the commits still made inline (a javascript: URL's
//!   result, committed in its evaluation task as Chrome and Safari do -
//!   JointHistory.settleApply states the evidence) settle a running apply.
//! - Steps 12 to 14 and 20: a traversal or a reload that waits for the pages of
//!   frames alone lets by what has nothing to do with those frames
//!   (`ApplyItem.letsBy`; GitHub #1007).
//! - "Apply the push/replace history step" runs inline in the finalize
//!   (JointHistory.finalizeSameDocument says why).
//! - A traversal whose target step is forward of the current one, appended
//!   before a synchronous push that is still pending, does nothing
//!   (`start`, golden rule 2, whatwg/html#12961).
//! - Step 18 queues a task only for a navigable whose History length or
//!   index changes; one that would be written the values it has is not
//!   (unobservable).
//! - Consecutive queued "update for navigable creation/destruction" items
//!   are one: each applies the current step, so a second one right behind
//!   the first changes nothing (unobservable; a document's n frames go in
//!   one item, not n).

const std = @import("std");
const dropping = @import("dropping");
const Allocator = std.mem.Allocator;
const joint_history = @import("joint_history.zig");
const JointHistory = joint_history.JointHistory;
const traversal_queue = @import("traversal_queue.zig");
const TraversalQueue = traversal_queue.TraversalQueue;
const Item = traversal_queue.Item;
const Outcome = traversal_queue.Outcome;
const sandbox_navigation = @import("sandbox_navigation.zig");
const browsing_context = @import("../window/browsing_context.zig");
const BrowsingContext = browsing_context.BrowsingContext;
const Navigables = browsing_context.Navigables;
const dom = @import("dom");
const history_traversal = dom.history_traversal;

/// Where a traversal goes: `delta` used steps away from the current one
/// ("traverse the history by a delta"), or to a given step (the navigation
/// API's traversals).
pub const Target = union(enum) {
    delta: i32,
    step: u32,
};

/// The navigable whose document asked for a traversal - by id: it can go
/// before the traversal runs - and that document's source snapshot params
/// (step 3's initiatorToCheck and sourceSnapshotParams).
pub const Initiator = struct {
    navigable: u64,
    snapshot: sandbox_navigation.SourceSnapshot,
};

/// Which entry point appended the apply.
pub const Kind = enum {
    /// "Apply the traverse history step" (or its resumption).
    traverse,
    /// "Apply the reload history step".
    reload,
    /// "Update for navigable creation/destruction".
    update,
    /// "Finalize a cross-document navigation" and the "apply the push/replace
    /// history step" it ends with (lane nav2 F1): one changing navigable,
    /// whose step-12 job is the rest of its navigation's commit
    /// (dom.navigables.commitNavigation).
    push_replace,
};

/// One navigable whose current session history entry changes (step 6), by
/// id: script runs between its steps and can take it away.
const Change = struct {
    navigable: u64,
    /// The URL of the entry it displays (12.1's displayedEntry), owned: a
    /// same-document change's hashchange compares it.
    old_url: []u8,
    /// Its current entry before the apply (12.1's previousEntry).
    from_entry: u64,
    target_entry: u64,
    /// The target entry's document is the active one (and no reload is
    /// pending): updated in place, without unloading.
    same_document: bool,
    /// The target entry's origin is the displayed one's (12.6-12.7).
    same_origin: bool,
    /// Its continuation was dequeued (14.8): it is in
    /// navigablesThatMustWaitBeforeHandlingSyncNavigation.
    continued: bool = false,
    /// The navigable stays on the entry it displays (`giveWay`): its step-12
    /// task, if it comes still, does nothing.
    given_up: bool = false,
    /// Its step-12 task has asked for its page (12.8), which is all that is waited
    /// for now.
    populating: bool = false,
};

/// An apply on the traversable's queue (see the file comment).
pub const ApplyItem = struct {
    item: Item,
    /// The traversable's Browser's list, which outlives every task of its
    /// loop: the traversable is looked up by id on it.
    navigables: *Navigables,
    top_id: u64,
    allocator: Allocator,
    kind: Kind,
    /// `.traverse`: where to.
    target: Target = .{ .step = 0 },
    /// "Resume applying the traverse history step": the traversable's
    /// navigate event was fired and intercepted; checkForCancelation is
    /// false.
    resumed: bool = false,
    /// `.reload`: the pages have been asked whether they may go (step 5).
    may_leave: bool = false,
    initiator: ?Initiator = null,
    /// A delta traversal ("traverse the history by a delta") whose target
    /// step, when it was appended, took some navigable to another document:
    /// a pending traversal for the delta rules (`pendingCrossDocumentDelta`).
    cross_document_delta: bool = false,
    /// A delta traversal: the navigable whose History asked for it.
    delta_navigable: u64 = 0,
    /// `.reload`: the navigable whose entry's reload is pending, and the
    /// entry it reloads, which keeps its navigation API state ("reload").
    reload_navigable: u64 = 0,
    reload_entry: u64 = 0,
    /// `.reload` made by history.go(0) (the reload rules in History).
    go_zero: bool = false,
    /// `.reload`: the navigation that was on its way as it was asked for has
    /// ended (`reload`), its page's load has begun, and something that was
    /// asked for after it has taken its place (`replaceReloads`).
    ended_navigation: bool = false,
    populated: bool = false,
    replaced: bool = false,
    /// Asked for by the user (the browser's own back, forward or reload), not
    /// by a document.
    browser_ui: bool = false,
    /// `.traverse` and `.reload`: when it was asked for (`timeOf`).
    asked_at: f64 = 0,
    /// `.reload` made by a declarative refresh (`ReloadCause.declarative_refresh`):
    /// once beforeunload let it go on, the reloaded navigable's active
    /// document and its descendants are aborted, as the navigate the refresh
    /// stands for aborts them (navigate step 24.3).
    reload_aborts_document: bool = false,
    /// `.reload` that a document asked for: with what.
    reload_reason: @import("observer.zig").Reason = .reload,
    /// A navigation API traversal ("perform a navigation API traversal" step
    /// 12): its key's checks, which run first (12.1-12.3), and the navigable
    /// whose navigation API asked. Owned until rejected or dropped.
    api: ?history_traversal.ApiTraversal = null,
    api_navigable: u64 = 0,
    /// `.push_replace`: the navigable and its cross-document navigation's id,
    /// and whether its step-12 job handed it the commit.
    commit_navigable: u64 = 0,
    commit_id: u64 = 0,
    commit_ran: bool = false,

    /// It has given way while its beforeunload handlers ran (`giveWay`): it ends
    /// as they return.
    gave_way: bool = false,
    /// It has let something else by (`letsBy`): the history is at its target step,
    /// and it waits for its pages.
    aside: bool = false,

    // What the run decided, for the later phases.
    phase: enum { start, changes, nonchanging } = .start,
    target_step: u32 = 0,
    changes: std.ArrayListUnmanaged(Change) = .empty,
    nonchanging: std.ArrayListUnmanaged(u64) = .empty,

    fn make(top: *BrowsingContext, allocator: Allocator, kind: Kind) ?*ApplyItem {
        const navigables = top.navigables orelse return null;
        const self = allocator.create(ApplyItem) catch return null;
        self.* = .{
            .item = .{
                .run = &run,
                .destroy = &destroy,
                .proceed = &proceed,
                // Step 14.1: only a traversal lets synchronous navigation
                // steps jump it (see the file comment).
                .accepts_sync = if (kind == .traverse) &acceptsSync else null,
                .lets_by = if (kind == .traverse or kind == .reload) &letsBy else null,
                .steps_aside = &stepsAside,
            },
            .navigables = navigables,
            .top_id = top.id,
            .allocator = allocator,
            .kind = kind,
        };
        return self;
    }

    /// Step 14.1's condition for synchronous navigation steps targeting
    /// `target`: the apply waits for its change jobs, and `target` is not in
    /// navigablesThatMustWaitBeforeHandlingSyncNavigation.
    ///
    /// Not where this one will let them by (`letsBy`), a task or two from now: their
    /// step comes after this one's then, and not ahead of it.
    fn acceptsSync(item: *Item, target: u64) bool {
        const self: *ApplyItem = @fieldParentPtr("item", item);
        if (self.phase != .changes or self.mustWait(target)) return false;
        const navigable = self.navigables.byId(target) orelse return true;
        return !self.awaitsCrossDocumentChange() or self.concerns(navigable);
    }

    /// Whether what is asked of `navigable` has to do with the pages that this apply
    /// waits for: it is on its way to one, is in the page that such a frame shows, or
    /// the tab itself is on its way.
    fn concerns(self: *const ApplyItem, navigable: *BrowsingContext) bool {
        for (self.changes.items) |c| {
            if (!self.awaits(c)) continue;
            const bc = self.navigables.byId(c.navigable) orelse continue;
            if (bc.parent == null or isSelfOrUnder(navigable, bc)) return true;
        }
        return false;
    }

    /// Whether the end of `change` is waited for still.
    fn awaits(self: *const ApplyItem, change: Change) bool {
        return std.mem.indexOfScalar(u64, self.item.waiting_on.items, change.navigable) != null;
    }

    /// Whether `next`, which is behind this traversal or reload in the queue, runs
    /// while this one waits.
    ///
    /// STATED DEVIATION ([ruling bugs808-27]; docs/deviations.md; GitHub #1007): when
    /// all that a traversal or a reload waits for is the pages of frames, what has
    /// nothing to do with those frames goes on: another frame is shown its next page
    /// or is loaded again, one is added or taken away. In HTML all of it waits behind
    /// the traversal, and that for its last page (steps 12 to 14): a frame that went
    /// back to a page which did not come kept every other frame where it was. In
    /// Chrome 159 and Firefox 161 each frame waits for its own page alone.
    ///
    /// The traversal steps aside then: its step 20 comes at once
    /// (JointHistory.stepAside), so that what the others are shown is a step after
    /// it, as in HTML's order, and Back undoes what was shown last. Chrome and
    /// Firefox put it after the step that the traversal leaves, and move back over it
    /// when the page has come: Back does nothing then, and what the other frame
    /// showed before is a Forward away, or lost. The page that is being left keeps a
    /// place ahead (JointHistory.clearAfter), which HTML's order forgets.
    ///
    /// Nothing passes the tab's own traversal or reload. Another traversal waits for
    /// this one as in HTML, but once this one is aside: the history is at a step that
    /// it can count from, and a page that is wanted no more is not waited for.
    fn letsBy(item: *Item, next: *Item) bool {
        const self: *ApplyItem = @fieldParentPtr("item", item);
        if (self.phase != .changes) return false;
        for (self.changes.items) |c| {
            if (!self.awaits(c)) continue;
            // A task of it is still to run, or it is the tab's.
            if (!c.populating) return false;
            if (self.navigables.byId(c.navigable)) |bc| if (bc.parent == null) return false;
        }
        const navigable = if (next.target) |target|
            // What the page that is being left does with its own history has its place
            // (JointHistory.listPending). Before this one is aside, it jumps.
            if (self.aside) return true else target
        else navigable: {
            if (next.run != &run) return false;
            const other: *const ApplyItem = @fieldParentPtr("item", next);
            break :navigable switch (other.kind) {
                .traverse => return self.aside,
                .update => return true,
                .push_replace => other.commit_navigable,
                .reload => other.reload_navigable,
            };
        };
        return !self.concerns(self.navigables.byId(navigable) orelse return true);
    }

    fn stepsAside(item: *Item) void {
        const self: *ApplyItem = @fieldParentPtr("item", item);
        self.aside = true;
        const top = self.navigables.byId(self.top_id) orelse return;
        if (top.joint_history) |history| history.stepAside(item.token);
    }

    /// Whether `navigable` is in navigablesThatMustWaitBeforeHandlingSyncNavigation:
    /// a changing navigable whose continuation was dequeued (14.8) - in
    /// Crane, a same-document change whose step-12 task ran, or a change
    /// whose job ended (a cross-document one's document was made active
    /// with its continuation).
    fn mustWait(self: *const ApplyItem, navigable: u64) bool {
        for (self.changes.items) |c| {
            if (c.navigable != navigable) continue;
            if (c.continued) return true;
            return std.mem.indexOfScalar(u64, self.item.waiting_on.items, navigable) == null;
        }
        return false;
    }

    fn run(item: *Item) Outcome {
        const self: *ApplyItem = @fieldParentPtr("item", item);
        return self.start() catch .done;
    }

    fn proceed(item: *Item) Outcome {
        const self: *ApplyItem = @fieldParentPtr("item", item);
        return switch (self.phase) {
            .start => .done,
            .changes => self.nonchangingJobs() catch self.finish(),
            .nonchanging => self.finish(),
        };
    }

    fn destroy(item: *Item) void {
        const self: *ApplyItem = @fieldParentPtr("item", item);
        // However it ended - finished, completed early by the delta rules,
        // out of memory, or its traversable ending - an apply that began
        // has its step 20 (the step what its documents were shown).
        if (self.navigables.byId(self.top_id)) |top| {
            if (top.joint_history) |history| history.endApply(item.token);
        }
        if (self.api) |api| api.drop(api.context);
        // A .push_replace apply that ends before its job ran - unrun when
        // its traversable ended, its job not queued or dropped - ends its
        // navigation, which otherwise waits for it (liveness, condition 2).
        // Not for a navigable being destroyed: its navigations end with it.
        if (self.kind == .push_replace and !self.commit_ran) {
            if (self.navigables.byId(self.commit_navigable)) |bc| {
                if (!bc.orphaned and !bc.is_closed and bc.active_document != null) _ = dom.navigables.commitNavigation(@ptrCast(bc), self.commit_id, null);
            }
        }
        // A reload that ends before its page's load has begun - a beforeunload
        // handler's prompt was answered "stay", its navigable went - with
        // nothing in its place: the navigable is not loading any more.
        if (self.kind == .reload and !self.populated and !self.replaced) {
            if (self.navigables.byId(self.reload_navigable)) |bc| {
                if (!bc.orphaned and !bc.is_closed and bc.active_document != null) dom.navigables.reloadEnded(@ptrCast(bc), self.ended_navigation);
            }
        }
        for (self.changes.items) |c| self.allocator.free(c.old_url);
        self.changes.deinit(self.allocator);
        self.nonchanging.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    fn token(self: *const ApplyItem) u64 {
        return self.item.token;
    }

    /// Steps 2-12.
    fn start(self: *ApplyItem) !Outcome {
        if (self.kind == .push_replace) return self.startPushReplace();
        const navigables = self.navigables;
        const allocator = self.allocator;
        const top = navigables.byId(self.top_id) orelse return .done;
        var tree: std.ArrayListUnmanaged(*BrowsingContext) = .empty;
        defer tree.deinit(allocator);
        try top.collectDescendants(allocator, &tree);
        const history = try top.jointHistory();
        for (tree.items) |bc| _ = ensureEntries(bc) catch {};

        // "Perform a navigation API traversal" 12.1-12.3, in the queued steps
        // before they apply: "Let targetSHE be the session history entry in
        // navigableSHEs whose navigation API key is key. If no such entry
        // exists ... reject the finished promise ... with an
        // "InvalidStateError" DOMException. Abort these steps." "If targetSHE
        // is navigable's active session history entry" - a traversal queued
        // before took it there - the same. Step 4 applies targetSHE's step:
        // the nearest one that shows it (JointHistory.nearestStepOf, as
        // browsers do), asked now that the traversals queued before have run.
        if (self.api) |api| {
            // STATED DEVIATION ([ruling train-184]; docs/deviations.md; GitHub #1896): another traversal, asked for before this one, went to the same entry, and its navigate event took this one's promises, which are
            // answered with it. In HTML this one goes there again: it fires a second navigate event, and where the first one's precommit handlers are still awaited that ends it, and with it
            // the promises. In Chrome 160 and Firefox 162 the two are one.
            if (!api.waits(api.context)) return .done;
            const target_she = history.entryByKey(self.api_navigable, &api.key);
            const active = history.activeEntry(self.api_navigable);
            if (target_she == null or target_she == active) {
                self.api = null;
                api.reject(api.context);
                return .done;
            }
            self.target = .{ .step = history.nearestStepOf(target_she.?) };
        }

        // Step 2: "Let targetStep be the result of getting the used step
        // given traversable and step" - for a traversal its target ("traverse
        // the history by a delta" 4.2-4.4 asks the delta's used step as its
        // queued steps run), for a reload or an update the current step.
        const step: u32 = switch (self.kind) {
            .traverse => switch (self.target) {
                .delta => |delta| history.stepByDelta(delta) orelse return .done,
                .step => |s| s,
            },
            .reload, .update => history.current_step,
            // `startPushReplace` took it above.
            .push_replace => return .done,
        };
        const target = history.usedStepAtOrBefore(step) orelse return .done;
        self.target_step = target;
        // Deviation, stated (golden rule 2): a traversal forward of the
        // current step that was appended before a synchronous push still
        // pending does nothing. That push's finalize jumps it (14.1) and
        // clears the forward history - its target - and the spec activates
        // the pruned target anyway (whatwg/html#12961, open: no engine keeps
        // a pre-resolved target; Blink discards a pruned pending entry).
        // wpt.fyi (WPT 07ce6e987a, Chrome 156 / Firefox 159 / Safari 27):
        // html/browsers/browsing-the-web/overlapping-navigations-and-
        // traversals/forward-to-pruned-entry PASS/PASS/PASS - no popstate;
        // navigation-api/navigation-methods/forward-to-pruned-entry
        // PASS/FAIL/PASS - the traversal aborts before its navigate event
        // fires (Firefox rejects with InvalidStateError, not AbortError).
        if (self.kind == .traverse and target > history.current_step and history.hasPendingPush()) return .done;

        // The navigable a reload reloads: its entry's reload is pending.
        const reloading: ?*BrowsingContext = if (self.kind == .reload) blk: {
            const bc = navigables.byId(self.reload_navigable) orelse return .done;
            if (bc.orphaned or bc.is_closed or bc.getTop() != top) return .done;
            break :blk bc;
        } else null;

        // Step 3: "If initiatorToCheck is not null ... for each navigable of
        // get all navigables whose current session history entry will change
        // or reload: if initiatorToCheck is not allowed by sandboxing to
        // navigate navigable given sourceSnapshotParams, then return
        // "initiator-disallowed"." An initiator gone since it asked is
        // allowed nothing.
        if (self.initiator) |initiator| {
            const source = navigables.byId(initiator.navigable) orelse return .done;
            for (tree.items) |bc| {
                const current = history.listedCurrentEntry(bc.id) orelse continue;
                const target_entry = history.entryAt(bc.id, target) orelse continue;
                if (current == target_entry) continue;
                if (!sandbox_navigation.allowedBySandboxingToNavigate(source, bc, initiator.snapshot)) return .done;
            }
        }

        // Steps 4, 6 and 7, in one walk from the traversable, parents first:
        // the navigables that change (6), those under a navigable whose
        // document changes - which go with it, and are not looked at (4's
        // note) - and the navigables that only need their History length
        // and index (7): those whose entry stays, under ones whose entry
        // stays.
        var skipped: std.ArrayListUnmanaged(*BrowsingContext) = .empty;
        defer skipped.deinit(allocator);
        var crossing: std.ArrayListUnmanaged(*BrowsingContext) = .empty;
        defer crossing.deinit(allocator);
        var changed: std.ArrayListUnmanaged(*BrowsingContext) = .empty;
        defer changed.deinit(allocator);
        // Those whose page has not come from a traversal that stepped aside, and which
        // this one leaves on the page that they show still.
        var staying: std.ArrayListUnmanaged(u64) = .empty;
        defer staying.deinit(allocator);
        for (tree.items) |bc| {
            if (bc.parent) |parent| {
                if (std.mem.indexOfScalar(*BrowsingContext, skipped.items, parent) != null) {
                    try skipped.append(allocator, bc);
                    continue;
                }
            }
            const current = history.listedCurrentEntry(bc.id) orelse continue;
            const target_entry = history.entryAt(bc.id, target) orelse continue;
            const reload_pending = reloading == bc;
            if (current == target_entry and !reload_pending) {
                // Step 7, "getting all navigables that only need history
                // object length/index update": its parent's entry stays too.
                const parent_stays = if (bc.parent) |parent| std.mem.indexOfScalar(*BrowsingContext, changed.items, parent) == null else true;
                if (parent_stays) try self.nonchanging.append(allocator, bc.id);
                continue;
            }
            const late = history.lateEntry(bc.id);
            if (late == target_entry and !reload_pending) {
                try staying.append(allocator, bc.id);
                try self.nonchanging.append(allocator, bc.id);
                continue;
            }
            const shown = late orelse current;
            const same_document = !reload_pending and shown.document_state == target_entry.document_state and
                target_entry.document != null and target_entry.document == bc.getActiveDocument();
            const displayed = history.activeEntry(bc.id) orelse current;
            const old_url = try allocator.dupe(u8, displayed.url);
            self.changes.append(allocator, .{
                .navigable = bc.id,
                .old_url = old_url,
                .from_entry = shown.id,
                .target_entry = target_entry.id,
                .same_document = same_document,
                .same_origin = std.mem.eql(u8, displayed.origin, target_entry.origin),
            }) catch |err| {
                allocator.free(old_url);
                return err;
            };
            try changed.append(allocator, bc);
            if (!same_document) {
                // Step 4: it might experience a cross-document traversal; its
                // descendants are unloaded with its document, not traversed.
                try crossing.append(allocator, bc);
                try skipped.append(allocator, bc);
            }
        }

        if (self.goesWithADocument()) return .done;

        // A navigation API traversal whose navigable shows the target's step already - what the document has shown since is not listed yet - fires no navigate event, which would take its
        // promises over. It is as if it had found its entry the active one (12.3, above): a promise that nobody settles any more is given to every later traversal to that entry
        // ("perform a navigation API traversal" step 6), which then goes nowhere.
        if (self.api) |api| {
            self.api = null;
            if (self.changeOf(self.api_navigable) == null) api.reject(api.context) else api.drop(api.context);
        }

        // Step 5: "If checkForCancelation is true, and the result of checking
        // if unloading is canceled given navigablesCrossingDocuments,
        // traversable, targetStep, and userInvolvement is not "continue",
        // then return that result." An update does not check; neither does
        // a resumed traversal (its navigate event was fired and intercepted).
        if (self.kind != .update and !self.resumed and !self.may_leave) {
            if (try self.unloadingCanceled(top, history, target, crossing.items, skipped.items)) return .done;
            // The handlers ran script: the traversable - and its history -
            // may be gone, or this traversal have given way (`giveWay`).
            if (navigables.byId(self.top_id) != top or self.gave_way) return .done;
            // STATED DEVIATION ([ruling cmds1-78]; docs/deviations.md; GitHub #1553): the entry that a page
            // has added or written in its beforeunload is the one that is reloaded. By
            // the letter of HTML it waits in the queue behind this reload, which loads
            // the entry of step 2, and "finalize a same-document navigation" step 2
            // finds another page's entry active then: a scroll position that a page
            // keeps as it is asked whether it may go was lost to a reload. No browser
            // loses it.
            if (self.kind == .reload) if (top.traversal_queue) |queue| if (queue.runSyncNavigations()) {
                for (self.changes.items) |c| allocator.free(c.old_url);
                dropping.all(&self.changes);
                dropping.all(&self.nonchanging);
                self.may_leave = true;
                return self.start();
            };
        }

        // A declarative refresh's reload: the refresh steps navigate (HTML
        // "shared declarative refresh steps" step 13), and navigate step 24.3
        // aborts the active document and its descendants once checking if
        // unloading is canceled said "continue" - before the reload's fetch,
        // which step 12's job starts. Document.refreshComesDue reloads
        // instead, as all three browsers do (stated there); the abort it
        // would lose is kept here. Firefox and Safari stop the old document's
        // loads when any reload begins (nsDocShell::InternalLoad,
        // StopInternal(STOP_NETWORK); FrameLoader::
        // continueLoadAfterNavigationPolicy, stopAllLoaders), so a fetch the
        // refreshing document started is never answered
        // (html/webappapis/dynamic-markup-insertion/opening-the-input-stream/
        // abort-refresh-immediate.window.js: the fetch() cases pass in every
        // Firefox and Safari run on wpt.fyi). Without it, the document's
        // fetch raced the reload's response.
        if (self.kind == .reload and self.reload_aborts_document) {
            if (navigables.byId(self.reload_navigable)) |bc| history_traversal.abortForNavigation(bc, self.allocator);
            // Aborting runs the documents' abort steps: the traversable may
            // be gone.
            if (navigables.byId(self.top_id) != top) return .done;
        }

        // Step 8 for each changing navigable: "Set navigable's current
        // session history entry to targetEntry" - and the documents read
        // given targetStep from here on (JointHistory.Apply). Each changing
        // navigable's document keeps reading the history it saw until its
        // "update document for history step application", every other one
        // until its step 18: all views are held.
        history.holdAllViews();
        history.beginApply(self.token(), target);
        for (self.changes.items) |c| history.setCurrentEntry(c.navigable, c.target_entry);
        for (staying.items) |id| {
            const bc = navigables.byId(id) orelse continue;
            if (dom.navigables.integrationOf(@ptrCast(bc))) |integration| integration.clearOngoingNavigation();
        }
        // Step 8.4: "Set navigable's ongoing navigation to "traversal"" -
        // for every changing navigable before any step-12 task runs
        // (integrator, 2026-10-28: a navigate handler of an earlier navigable
        // that navigates a later one is ignored, navigate step 18). Set here,
        // in the apply, which the spec runs on the traversal queue. Not
        // modelled, stated in the file comment: 8.3.2-3, the queued task of
        // a cross-document target.
        //
        // 8.4 is a step of its own, not 8.3's (whose task touches only the
        // navigation API), so a SAME-document traversal sets it too: it ends
        // a cross-document navigation of the navigable still fetching, which
        // 14.10.1 then lets new ones start again ("whereas during the
        // traversal they were blocked"). Before lane nav2 batch 11 it was
        // ended only at 14.10.1 (the step read as part of 8.3). A navigation
        // whose finalize is queued already is mature
        // (HTMLIFrameElement setOngoingNavigation) and still commits, as the
        // spec's queued finalize never rechecks. Only a
        // traversal's same-document change: a finalize's own push/replace
        // step leaves a navigation started after it alone (whatwg/html#12861,
        // whose open PR #12942 limits these writes to traversals and
        // reloads), and a reload's target document is its active one.
        //
        // Nor for a finalize's own cross-document push/replace (lane fw2): it
        // would end a navigation started after the finalize was queued -
        // beginTraversal ends the ongoing navigation - which Chrome lets go on
        // and commit after it (golden rule 2; HTMLIFrameElement.zig
        // commitAfterFinalize has the evidence). whatwg/html#12942 deletes
        // this push/replace write; revisit when it merges or closes.
        for (self.changes.items) |c| {
            if (self.kind == .reload or self.kind == .push_replace or (c.same_document and self.kind != .traverse)) continue;
            const bc = navigables.byId(c.navigable) orelse continue;
            const integration = dom.navigables.integrationOf(@ptrCast(bc)) orelse continue;
            integration.beginTraversal();
        }

        // Steps 9-12: a task per changing navigable, on its active window's
        // loop, each one's end waited for (14) - the wait recorded before
        // its task is queued. (Out of memory, a wait not recorded is not
        // waited for; its task still runs.)
        self.phase = .changes;
        var waiting = false;
        for (self.changes.items) |c| {
            const recorded = TraversalQueue.waitFor(navigables, self.top_id, self.token(), c.navigable);
            if (recorded) waiting = true;
            const queued = if (navigables.byId(c.navigable)) |bc| JobTask.queue(self, bc, .change) else false;
            if (!queued) {
                clearTraversal(navigables, c.navigable);
                if (recorded) TraversalQueue.populationEnded(navigables, self.top_id, self.token(), c.navigable);
            }
        }
        if (waiting) return .pending;
        return self.nonchangingJobs() catch self.finish();
    }

    /// "Finalize a cross-document navigation" and its push/replace step's
    /// steps 2-12, as far as they run before the navigable's step-12 job
    /// (lane nav2 F1). The entry is listed - steps 5-9 - and the apply begun
    /// (step 8: `beginPushReplace`) by that job, from the commit, right
    /// before the navigable's active document unloads: so a navigation that
    /// cannot go on lists nothing. Not here:
    /// - step 5: "apply the push/replace history step" passes
    ///   checkForCancelation false (beforeunload ran in "navigate");
    /// - step 8.3-8.4: its target is no traversal;
    /// - 14.1: only a traversal lets synchronous navigation steps jump it
    ///   (`make`), so a same-document navigation's finalize appended after
    ///   this one waits for it.
    /// Step 7: the non-changing navigables, those not under the navigable,
    /// whose views step 18 writes.
    fn startPushReplace(self: *ApplyItem) !Outcome {
        const navigables = self.navigables;
        const allocator = self.allocator;
        const top = navigables.byId(self.top_id) orelse return .done;
        const bc = navigables.byId(self.commit_navigable) orelse return .done;
        if (bc.orphaned or bc.is_closed or bc.getTop() != top) return .done;
        var tree: std.ArrayListUnmanaged(*BrowsingContext) = .empty;
        defer tree.deinit(allocator);
        try top.collectDescendants(allocator, &tree);
        for (tree.items) |other| {
            if (isSelfOrUnder(other, bc)) continue;
            try self.nonchanging.append(allocator, other.id);
        }
        const old_url = try allocator.dupe(u8, "");
        self.changes.append(allocator, .{
            .navigable = bc.id,
            .old_url = old_url,
            .from_entry = 0,
            .target_entry = 0,
            .same_document = false,
            .same_origin = false,
        }) catch |err| {
            allocator.free(old_url);
            return err;
        };
        self.phase = .changes;
        const recorded = TraversalQueue.waitFor(navigables, self.top_id, self.token(), bc.id);
        if (!JobTask.queue(self, bc, .change)) {
            if (recorded) TraversalQueue.populationEnded(navigables, self.top_id, self.token(), bc.id);
            return .done;
        }
        return if (recorded) .pending else .done;
    }

    /// Step 5, "checking if unloading is canceled", for a traversal or a
    /// reload: whether it was.
    fn unloadingCanceled(self: *ApplyItem, top: *BrowsingContext, history: *JointHistory, target: u32, crossing: []const *BrowsingContext, skipped: []const *BrowsingContext) !bool {
        const allocator = self.allocator;
        var before: []const *BrowsingContext = skipped;
        // Step 2: "Let unloadPromptShown be false" - one for the whole
        // check: step 4's beforeunload at the traversable's document sets it
        // (4.4.1.2), step 7's at the others reads and sets it (7.1-7.2), so
        // at most one prompt to unload is shown.
        var unload_prompt_shown = false;
        // Step 4: the traversable's own navigate event, when its entry
        // changes within its origin - with its beforeunload first, when it
        // crosses documents ("because we want beforeunload events to fire
        // before navigate events").
        if (self.kind == .traverse) {
            const current = history.listedCurrentEntry(top.id);
            const target_entry = history.entryAt(top.id, target);
            if (current != null and target_entry != null and current.? != target_entry.? and
                std.mem.eql(u8, current.?.origin, target_entry.?.origin))
            {
                if (crossing.len > 0 and crossing[0] == top) {
                    if (history_traversal.beforeUnloadCanceled(&.{top}, allocator, &unload_prompt_shown)) return true;
                    // The traversable's document had its beforeunload: the
                    // rest have theirs below.
                    before = skipped[1..];
                    if (self.navigables.byId(self.top_id) != top) return true;
                }
                if (top.getActiveWindow()) |w| {
                    const window = @as(*anyopaque, w);
                    if (!dom.navigation_api.fireTraverse(@ptrCast(@alignCast(window)), target_entry.?.id, .none)) return true;
                }
                if (self.navigables.byId(self.top_id) != top) return true;
            }
        }
        // Steps 5-8: beforeunload at the other crossing documents, and
        // their descendants', parents first.
        if (history_traversal.beforeUnloadCanceled(before, allocator, &unload_prompt_shown)) return true;
        return false;
    }

    /// Steps 15-19: when every change job has ended, a task per navigable
    /// that only needs its History length and index, each waited for.
    /// Returns `.done` through `finish` when there is none to wait for.
    fn nonchangingJobs(self: *ApplyItem) !Outcome {
        const navigables = self.navigables;
        self.phase = .nonchanging;
        const top = navigables.byId(self.top_id) orelse return .done;
        const history = top.joint_history orelse return .done;
        // A commit settled the apply (JointHistory.settleApply): the views
        // were released then.
        if (!history.isApplying(self.token())) return self.finish();
        // Step 17: "Let (scriptHistoryLength, scriptHistoryIndex) be the
        // result of getting the history object length and index given
        // traversable and targetStep."
        const script = history.lengthAndIndex();
        var waiting = false;
        for (self.nonchanging.items) |id| {
            const bc = navigables.byId(id) orelse continue;
            if (!history.isViewHeld(id) or history.lateEntry(id) != null) continue;
            // Stated (file comment): one that would be written the length
            // and index it has needs no task.
            const has = history.historyView(id);
            if (has.length == script.length and has.index == script.index) {
                history.releaseView(id);
                continue;
            }
            if (!TraversalQueue.waitFor(navigables, self.top_id, self.token(), id)) {
                history.releaseView(id);
                continue;
            }
            waiting = true;
            if (!JobTask.queue(self, bc, .nonchanging)) TraversalQueue.populationEnded(navigables, self.top_id, self.token(), id);
        }
        if (waiting) return .pending;
        return self.finish();
    }

    /// Step 20: "Set traversable's current session history step to
    /// targetStep." (Done by `destroy`, which every way out reaches.)
    fn finish(self: *ApplyItem) Outcome {
        _ = self;
        return .done;
    }

    /// Whether a change job of a cross-document change is still waited for
    /// (step 14): its target document is not active yet.
    fn awaitsCrossDocumentChange(self: *const ApplyItem) bool {
        if (self.phase != .changes) return false;
        for (self.changes.items) |c| {
            if (c.same_document) continue;
            if (std.mem.indexOfScalar(u64, self.item.waiting_on.items, c.navigable) != null) return true;
        }
        return false;
    }

    /// Whether all that this traversal or reload changes is in a document that
    /// something behind it in the queue replaces (`endUnder`).
    fn goesWithADocument(self: *const ApplyItem) bool {
        if (self.kind != .traverse and self.kind != .reload) return false;
        const top = self.navigables.byId(self.top_id) orelse return false;
        const queue = top.traversal_queue orelse return false;
        for (queue.items.items) |item| {
            if (item.run != &run) continue;
            const other: *const ApplyItem = @fieldParentPtr("item", item);
            const navigable = self.navigables.byId(switch (other.kind) {
                .push_replace => other.commit_navigable,
                .reload => other.reload_navigable,
                .traverse, .update => continue,
            }) orelse continue;
            if (self.isUnder(navigable)) return true;
        }
        return false;
    }

    /// Whether every navigable that this one changes is a descendant of
    /// `navigable`.
    fn isUnder(self: *const ApplyItem, navigable: *BrowsingContext) bool {
        for (self.changes.items) |c| {
            const bc = self.navigables.byId(c.navigable) orelse continue;
            if (bc == navigable or !isSelfOrUnder(bc, navigable)) return false;
        }
        return self.changes.items.len > 0;
    }

    /// Whether this traversal, running or still to run, takes `navigable` to
    /// another document that is not there yet.
    fn takesElsewhere(self: *ApplyItem, navigable: *BrowsingContext) bool {
        if (self.kind != .traverse or self.gave_way) return false;
        if (self.phase == .start) {
            const history = navigable.getTop().joint_history orelse return false;
            const step = switch (self.target) {
                .delta => |delta| switch (history.predictedStepByDelta(delta) orelse return false) {
                    .listed => |step| step,
                    .pushed => return false,
                },
                .step => |step| step,
            };
            return showsAnotherDocument(navigable, history, step);
        }
        const change = self.changeOf(navigable.id) orelse return false;
        return !change.same_document and !change.given_up and !self.mustWait(navigable.id);
    }

    /// The change of `navigable`, if this apply changes it.
    fn changeOf(self: *ApplyItem, navigable: u64) ?*Change {
        for (self.changes.items) |*c| {
            if (c.navigable == navigable) return c;
        }
        return null;
    }
};

/// A task of an apply for one navigable: its step-12 task, its
/// afterPotentialUnloads task (14.10.2), or its step-18 task. By ids only.
const JobTask = struct {
    navigables: *Navigables,
    top_id: u64,
    token: u64,
    navigable: u64,
    kind: enum { change, update, nonchanging },
    allocator: Allocator,

    /// Queue `kind`'s task for `bc` (its active window's loop). False when
    /// it could not be queued: the caller ends the wait.
    fn queue(owner: *ApplyItem, bc: *BrowsingContext, kind: @FieldType(JobTask, "kind")) bool {
        const allocator = owner.navigables.allocator;
        const self = allocator.create(JobTask) catch return false;
        self.* = .{
            .navigables = owner.navigables,
            .top_id = owner.top_id,
            .token = owner.token(),
            .navigable = bc.id,
            .kind = kind,
            .allocator = allocator,
        };
        // Document-less, a stated deviation ([ruling queuetask1-1]): a task
        // named by the outgoing window would be dropped once its document is
        // destroyed, and the apply would wait forever (History's
        // queueApplyTask).
        if (history_traversal.queueTask(owner.navigables, bc, .{ .callback = &JobTask.run, .context = self, .drop = &JobTask.drop })) return true;
        allocator.destroy(self);
        return false;
    }

    /// The task's job is over: the apply stops waiting for it.
    fn ended(self: *const JobTask) void {
        TraversalQueue.populationEnded(self.navigables, self.top_id, self.token, self.navigable);
    }

    fn drop(context: ?*anyopaque) void {
        const self: *JobTask = @ptrCast(@alignCast(context orelse return));
        defer self.allocator.destroy(self);
        if (self.kind == .change) clearTraversal(self.navigables, self.navigable);
        self.ended();
    }

    fn run(context: ?*anyopaque) void {
        const self: *JobTask = @ptrCast(@alignCast(context orelse return));
        defer self.allocator.destroy(self);
        // Ended here unless the job went on: a queued update task, or a
        // population that will report its end.
        if (self.steps()) {
            // Its page is waited for, and nothing else: others may go by.
            if (self.kind == .change) TraversalQueue.stirred(self.navigables, self.top_id);
            return;
        }
        if (self.kind == .change) clearTraversal(self.navigables, self.navigable);
        self.ended();
    }

    /// The apply this task is for, if it is still the running one.
    fn apply(self: *const JobTask) ?*ApplyItem {
        const top = self.navigables.byId(self.top_id) orelse return null;
        const traversals = top.traversal_queue orelse return null;
        const running = traversals.running orelse return null;
        if (running.token != self.token or running.run != &ApplyItem.run) return null;
        return @fieldParentPtr("item", running);
    }

    /// The task's steps: true when its job goes on past this task.
    fn steps(self: *JobTask) bool {
        const item = self.apply() orelse return false;
        const navigable = self.navigables.byId(self.navigable) orelse return false;
        if (navigable.orphaned or navigable.is_closed) return false;
        const top = self.navigables.byId(self.top_id) orelse return false;
        const history = top.joint_history orelse return false;
        switch (self.kind) {
            .nonchanging => {
                // Step 18: "Set document's history object's index to
                // scriptHistoryIndex ... length to scriptHistoryLength."
                history.releaseView(self.navigable);
                return false;
            },
            .update => {
                // 14.10.2, afterPotentialUnloads for a same-document change:
                // "activate history entry", then "update document for
                // history step application". Its handlers can end the apply:
                // what it reads is copied.
                const c = item.changeOf(self.navigable) orelse return false;
                const entry_id = c.target_entry;
                if (history.entryById(entry_id) == null) return false;
                const old_url = self.allocator.dupe(u8, c.old_url) catch return false;
                defer self.allocator.free(old_url);
                // 14.12.2 "activate history entry": the navigable's pending
                // same-document entries - made since this traversal's
                // continuation for it was dequeued - are no longer active,
                // and their finalize steps do nothing (JointHistory
                // .finalizeSameDocument, step 2's case).
                history.dropPending(self.navigable);
                const entry = history.entryById(entry_id) orelse return false;
                history_traversal.updateSameDocument(navigable, old_url, entry);
                return false;
            },
            .change => return self.changeSteps(item, navigable, history),
        }
    }

    /// Step 12 for one changing navigable.
    fn changeSteps(self: *JobTask, item: *ApplyItem, navigable: *BrowsingContext, history: *JointHistory) bool {
        const c = item.changeOf(self.navigable) orelse return false;
        if (c.given_up) return false;
        // "Apply the push/replace history step" (lane nav2 F1): the rest of
        // the navigation's commit, whose new document's activation ends the
        // job (14.12.6).
        if (item.kind == .push_replace) {
            item.commit_ran = true;
            return dom.navigables.commitNavigation(@ptrCast(navigable), item.commit_id, .{ .traversable_id = self.top_id, .token = self.token });
        }
        const top_id = self.top_id;
        const navigables = self.navigables;
        // 12.7: "If navigationType is "traverse", navigable is not
        // traversable, targetEntry is not displayedEntry, and oldOrigin is the
        // same as displayedEntry's document state's origin: fire a traverse
        // navigate event" (not cancelable).
        if (item.kind == .traverse and navigable.parent != null and c.same_origin and c.target_entry != c.from_entry) {
            if (navigable.getActiveWindow()) |w| {
                const window = @as(*anyopaque, w);
                _ = dom.navigation_api.fireTraverse(@ptrCast(@alignCast(window)), c.target_entry, .none);
            }
            // The listeners ran script: the apply, the traversable, the
            // navigable may be gone (a destroyed one's wait ended with it).
            if (self.apply() != item) return false;
            if (navigables.byId(self.navigable) != navigable or navigable.orphaned or navigable.is_closed) return false;
        }
        const entry = history.entryById(c.target_entry) orelse return false;
        if (c.same_document) {
            // 14.2-14.8: its continuation is dequeued - the navigable joins
            // navigablesThatMustWaitBeforeHandlingSyncNavigation - and 12.1's
            // displayedEntry is the one its document shows now: a
            // synchronous navigation that jumped this apply (14.1) moved it
            // (its URL is the hashchange's oldURL).
            c.continued = true;
            if (history.displayedEntry(navigable.id)) |displayed| {
                if (displayed.id != c.target_entry) {
                    // The apply's allocator: it frees the changes' URLs.
                    if (item.allocator.dupe(u8, displayed.url)) |url| {
                        item.allocator.free(c.old_url);
                        c.old_url = url;
                    } else |_| {}
                }
            }
            // 14.10.1: "Set navigable's ongoing navigation to null" - for a
            // traversal, whose step 8.4 set it to "traversal" and so ended a
            // navigation of the navigable in flight (overlapping-navigations-
            // and-traversals/cross-document-nav-same-document-traversal);
            // new navigations may start again. A reload is never
            // same-document here. Not for the push/replace step a finalize
            // applies (inline, JointHistory.finalizeSameDocument):
            // whatwg/html#12861 - there it would end a cross-document
            // navigation started after the synchronous one, which no browser
            // does (same-document-nav-cross-document-nav, both subtests
            // PASS/PASS/PASS at 07ce6e987a); its open PR #12942 limits these
            // writes to traversals and reloads.
            if (item.kind == .traverse) {
                if (dom.navigables.integrationOf(@ptrCast(navigable))) |integration| integration.clearOngoingNavigation();
                if (self.apply() != item) return false;
                if (navigables.byId(self.navigable) != navigable or navigable.orphaned or navigable.is_closed) return false;
            }
            // 14.10.2: it goes on in an afterPotentialUnloads task of its own.
            return JobTask.queue(item, navigable, .update);
        }
        // 12.8: populate the target entry's document - a navigation, whose
        // end the apply waits for (recorded at step 12, before this task was
        // queued). "Not started" is an end.
        // Its navigation takes over the "traversal" step 8.4 set (its id is
        // the ongoing traversal's); one that commits at once has ended it.
        if (item.kind == .reload) item.populated = true;
        c.populating = true;
        const by: dom.navigables.TraversedBy = if (item.browser_ui) .browser_ui else if (item.kind == .reload and item.reload_navigable == navigable.id) .{ .reloading_document = item.reload_reason } else .document;
        return dom.navigables.traverseNavigable(@ptrCast(navigable), entry.id, entry.url, entry.resource, c.from_entry, .{ .traversable_id = top_id, .token = self.token }, by);
    }
};

/// A changing navigable that step 8.4 marked "traversal" and whose
/// population never started - its step-12 task found its apply gone, was
/// dropped or could not be queued - is no longer traversing. One whose
/// population started is its navigation's to end
/// (IFrameIntegration.traversal_navigation).
fn clearTraversal(navigables: *Navigables, navigable: u64) void {
    const bc = navigables.byId(navigable) orelse return;
    const integration = dom.navigables.integrationOf(@ptrCast(bc)) orelse return;
    if (integration.ongoing_navigation == .traversal and integration.traversal_navigation == 0) integration.ongoing_navigation = .none;
}

// =============================================================================
// Appending
// =============================================================================

/// The traversable's queue, made on first use with this module's service
/// schedule. Null when the traversable is on no Browser's list.
fn queueOf(top: *BrowsingContext) ?*TraversalQueue {
    return top.traversalQueue(&scheduleService) catch null;
}

/// The traversable's history, with entries for `bc` and its ancestors
/// (BrowsingContext.ensureHistoryEntries).
fn ensureEntries(bc: *BrowsingContext) !*JointHistory {
    return bc.ensureHistoryEntries(&history_traversal.documentInfo);
}

fn append(top: *BrowsingContext, self: *ApplyItem) void {
    const queue = queueOf(top) orelse {
        self.item.destroy(&self.item);
        return;
    };
    // STATED DEVIATION ([ruling train-184]; docs/deviations.md; GitHub #1896): "commit a navigate event" step 7.2 appends the resumption of a traversal that was intercepted, behind whatever the page has asked
    // for since that traversal. A second traversal then fires its navigate event before the first has committed: its promises were those that the first one's commit settled, with the
    // wrong entry, and the first one's were settled by nobody. In Chrome 160 and Firefox 162 the first commits at its own navigate event. So it does here, before anything else has its turn.
    _ = if (self.resumed) queue.appendNext(&self.item) else queue.append(&self.item);
}

/// Whether the traversal that has its turn takes `navigable` to the entry `entry_id` in the document that it shows: the navigate event for it is being fired or has been, and the entry is not the
/// active one yet.
pub fn takesTo(navigable: *BrowsingContext, entry_id: u64) bool {
    const queue = navigable.getTop().traversal_queue orelse return false;
    const item = queue.running orelse return false;
    if (item.run != &ApplyItem.run) return false;
    const self: *ApplyItem = @fieldParentPtr("item", item);
    if (self.kind != .traverse or self.gave_way) return false;
    const change = self.changeOf(navigable.id) orelse return false;
    return change.target_entry == entry_id and change.same_document and !change.given_up;
}

/// "Append session history traversal steps" to `top`'s queue: a traversal
/// to `target` ("traverse the history by a delta", "perform a navigation API
/// traversal", "resume applying the traverse history step").
pub fn traverse(top: *BrowsingContext, allocator: Allocator, target: Target, options: struct {
    resumed: bool = false,
    initiator: ?Initiator = null,
    cross_document_delta: bool = false,
    delta_navigable: u64 = 0,
    /// Taken: rejected or dropped exactly once.
    api: ?history_traversal.ApiTraversal = null,
    api_navigable: u64 = 0,
    browser_ui: bool = false,
}) void {
    const self = ApplyItem.make(top, allocator, .traverse) orelse {
        if (options.api) |api| api.drop(api.context);
        return;
    };
    self.api = options.api;
    self.api_navigable = options.api_navigable;
    self.target = target;
    self.resumed = options.resumed;
    self.initiator = options.initiator;
    self.cross_document_delta = options.cross_document_delta;
    self.delta_navigable = options.delta_navigable;
    self.browser_ui = options.browser_ui;
    self.asked_at = timeOf(top);
    append(top, self);
}

/// Now, on the clock of `navigable`'s Browser that the user's activations are
/// timed by, in milliseconds.
pub fn timeOf(navigable: *BrowsingContext) f64 {
    const state = dom.user_activation_state;
    const window: *anyopaque = navigable.getActiveWindow() orelse return state.sharedCurrentTime();
    return state.currentTime(@ptrCast(@alignCast(window)));
}

/// What asked for a reload: script (location.reload(), navigation.reload()),
/// history.go(0) (`go_zero`), a declarative refresh, whose reload aborts
/// the active document as the navigate it stands for does
/// (`reload_aborts_document`), or the user (the browser's own reload).
/// `declarative_refresh` says whose: a meta element's or a header's.
pub const ReloadCause = union(enum) {
    reload,
    location_reload,
    go_zero,
    declarative_refresh: enum { meta, header },
    browser_ui,
};

/// HTML "reload" step 4: "Append the following session history traversal
/// steps to traversable: apply the reload history step to traversable" -
/// for `navigable`, whose active entry `entry_id` is the one reloaded,
/// asked for by `cause`. The entry keeps its navigation API state: "reload"
/// gives navigationAPIState to the navigate event's destination only (step
/// 1.2-1.4), and nothing after sets the entry's (lane stateser1; Chrome 157,
/// Firefox 161 and Safari 27 keep the old state, as upstream PR wpt#64000's
/// cross-document-reload-state-ignored.html asserts).
///
/// STATED DEVIATION ([ruling str652-63]; docs/deviations.md; GitHub #942 and
/// #955): a reload is its navigable's navigation from the moment it is asked
/// for. It ends the navigation on its way, a form's that is planned, and a
/// reload asked for before it; and what is asked for after it ends it
/// (`replaceReloads`). In HTML it is so once its turn in the traversal queue
/// has come, "apply the history step" step 8.4: until then the navigation on
/// its way may commit, behind the reload in the queue - `location.href = a;
/// location.reload()` ended at `a`, once in hundreds of runs, and each time
/// when another frame's Back held the queue - and one that is asked for
/// meanwhile is ended by the reload, so that `location.reload(); location.href
/// = a` never reached `a`. In every browser a reload is a navigation like
/// another, and the last one asked for wins: Blink's LocalFrame::Reload starts
/// it by FrameLoader::StartNavigation, Gecko's nsDocShell::ReloadNavigable by
/// InternalLoad, and WebKit's NavigationScheduler holds one navigation, a
/// reload or another (Chrome 160, Firefox 162 and Safari 27.3, asked for every
/// pair: wpt-results/lanes/str652/942-evidence/). What stays ahead of a reload
/// is its caller's to ask (`staysOnItsWay`).
pub fn reload(navigable: *BrowsingContext, allocator: Allocator, entry_id: u64, cause: ReloadCause) void {
    const top = navigable.getTop();
    const self = ApplyItem.make(top, allocator, .reload) orelse return;
    self.asked_at = timeOf(top);
    endUnder(navigable);
    self.ended_navigation = replaceReloads(navigable, .user).ended_navigation;
    dom.form_submission.cancelPlannedNavigationsTo(navigable);
    if (dom.navigables.endNavigationForReload(@ptrCast(navigable))) self.ended_navigation = true;
    self.reload_navigable = navigable.id;
    self.reload_entry = entry_id;
    self.go_zero = cause == .go_zero;
    self.reload_aborts_document = cause == .declarative_refresh;
    self.reload_reason = switch (cause) {
        .reload => .script,
        .declarative_refresh => |whose| if (whose == .meta) .meta_refresh else .header_refresh,
        .location_reload, .go_zero, .browser_ui => .reload,
    };
    self.browser_ui = cause == .browser_ui;
    append(top, self);
}

/// HTML "update for navigable creation/destruction" for `top`'s
/// traversable, appended by "create a new child navigable" step 12 and
/// "destroy a child navigable" step 9. Stated (file comment): one already
/// queued last, not yet running, is this one.
pub fn updateForNavigableCreationDestruction(top: *BrowsingContext) void {
    const queue = top.traversal_queue orelse (queueOf(top) orelse return);
    if (queue.items.items.len > 0) {
        const last = queue.items.items[queue.items.items.len - 1];
        if (last.run == &ApplyItem.run) {
            const queued: *ApplyItem = @fieldParentPtr("item", last);
            if (queued.kind == .update) return;
        }
    }
    const self = ApplyItem.make(top, top.allocator, .update) orelse return;
    append(top, self);
}

// =============================================================================
// Synchronous navigations: "finalize a same-document navigation"
// =============================================================================

/// HTML "URL and history update steps" step 14 and "navigate to a fragment"
/// step 18: "Append the following session history synchronous navigation
/// steps involving navigable to traversable: finalize a same-document
/// navigation" - for `nav`, the pending entry `navigable`'s synchronous
/// steps made (JointHistory.navigateSameDocument). With no queue to append
/// to (a traversable on no Browser's list), or no memory to, it is
/// finalized now.
pub fn finalizeSameDocument(navigable: *BrowsingContext, allocator: Allocator, nav: joint_history.SameDocumentNavigation) void {
    const top = navigable.getTop();
    const queue = queueOf(top) orelse return finalizeNow(top, navigable.id, nav);
    const self = allocator.create(FinalizeItem) catch return finalizeNow(top, navigable.id, nav);
    self.* = .{
        .item = .{ .target = navigable.id, .run = &FinalizeItem.run, .destroy = &FinalizeItem.destroy },
        .navigables = queue.navigables,
        .top_id = top.id,
        .navigable = navigable.id,
        .nav = nav,
        .allocator = allocator,
    };
    // Out of memory, the queue destroyed it unrun.
    if (!queue.append(&self.item)) finalizeNow(top, navigable.id, nav);
}

/// "Append session history traversal steps to navigable's traversable
/// navigable to finalize a cross-document navigation" (navigate step 23.9's
/// completionSteps; lane nav2 F1): the commit of `navigable`'s
/// cross-document navigation `navigation_id` goes on as a .push_replace
/// apply of its traversable's queue. False when no item was appended (no
/// queue, no memory): the caller commits now, as before F1.
pub fn finalizeCrossDocument(navigable: *BrowsingContext, allocator: Allocator, navigation_id: u64) bool {
    const top = navigable.getTop();
    const queue = queueOf(top) orelse return false;
    const self = ApplyItem.make(top, allocator, .push_replace) orelse return false;
    self.commit_navigable = navigable.id;
    self.commit_id = navigation_id;
    endUnder(navigable);
    // Out of memory, the queue destroys it unrun - and the caller, told so,
    // commits itself: that destroy must not end the navigation.
    self.commit_ran = true;
    if (!queue.append(&self.item)) return false;
    // Appended: never run inside `append`, so its job is still to come.
    self.commit_ran = false;
    return true;
}

/// The .push_replace apply `waiter` names lists `navigable`'s entry
/// (`listed`, from JointHistory.listCrossDocument) - "finalize a
/// cross-document navigation" steps 5-9 - and begins its "apply the
/// push/replace history step" to `listed.step`: step 8 (the navigable's
/// current entry is the new one), every document's view held until the
/// spec writes it (the navigable's when its new document is active, the
/// others' at step 18). The commit calls it right before the navigable's
/// active document unloads. Nothing when that apply is not the running one.
pub fn beginPushReplace(navigable: *BrowsingContext, waiter: dom.navigables.TraversalWaiter, listed: joint_history.ListedCrossDocument) void {
    const top = navigable.getTop();
    if (top.id != waiter.traversable_id) return;
    const traversals = top.traversal_queue orelse return;
    const running = traversals.running orelse return;
    if (running.token != waiter.token or running.run != &ApplyItem.run) return;
    const item: *ApplyItem = @fieldParentPtr("item", running);
    if (item.kind != .push_replace) return;
    const history = top.joint_history orelse return;
    item.target_step = listed.step;
    if (item.changeOf(navigable.id)) |c| c.target_entry = listed.entry;
    history.holdAllViews();
    history.beginApply(waiter.token, listed.step);
    history.setCurrentEntry(navigable.id, listed.entry);
}

/// The session history traversal steps appended to `navigable`'s
/// traversable before now have run, as far as they go without waiting
/// (TraversalQueue.catchUp says why and what runs). For the task of
/// "attempt to populate the history entry's document" step 5, before its
/// step 5.1 reads the navigable's ongoing navigation: a traversal appended
/// before the response's task ran - history.back() right after
/// location.href= - has set it to "traversal" by then (step 8.4), and the
/// navigation ends. Script may run (a traversal's beforeunload and navigate
/// events): the caller holds nothing across it.
pub fn catchUp(navigable: *BrowsingContext) void {
    const top = navigable.getTop();
    const navigables = top.navigables orelse return;
    TraversalQueue.catchUp(navigables, top.id);
}

/// Whether `bc` is `ancestor` or one of its descendants.
fn isSelfOrUnder(bc: *BrowsingContext, ancestor: *BrowsingContext) bool {
    var at: ?*BrowsingContext = bc;
    while (at) |current| : (at = current.parent) {
        if (current == ancestor) return true;
    }
    return false;
}

/// `finalizeSameDocument` at once, from the synchronous steps themselves.
fn finalizeNow(top: *BrowsingContext, navigable: u64, nav: joint_history.SameDocumentNavigation) void {
    const history = top.joint_history orelse return;
    const done = history.finalizeSameDocument(navigable, nav.entry, nav.replaces) orelse return;
    if (done.removed) dom.navigation_api.entriesRemoved(@ptrCast(top));
}

/// "Finalize a same-document navigation" as synchronous navigation steps
/// targeting the navigable (TraversalQueue Item.target): run in turn, or
/// nested while a traversal waits (step 14.1). Steps 2-6 are
/// JointHistory.finalizeSameDocument's, its push/replace step applied
/// inline; it runs no script.
const FinalizeItem = struct {
    item: Item,
    navigables: *Navigables,
    top_id: u64,
    navigable: u64,
    nav: joint_history.SameDocumentNavigation,
    allocator: Allocator,

    fn run(item: *Item) Outcome {
        const self: *FinalizeItem = @fieldParentPtr("item", item);
        const top = self.navigables.byId(self.top_id) orelse return .done;
        const history = top.joint_history orelse return .done;
        const done = history.finalizeSameDocument(self.navigable, self.nav.entry, self.nav.replaces) orelse return .done;
        // A push cleared forward entries of the whole traversable: the
        // navigation APIs that handed them out dispose of them - in a task of
        // their own (dispose handlers run script), after the views the push
        // wrote (dispose-for-navigation-in-child-entries-updated).
        if (done.removed) EntriesRemovedTask.queue(self.navigables, top);
        return .done;
    }

    fn destroy(item: *Item) void {
        const self: *FinalizeItem = @fieldParentPtr("item", item);
        self.allocator.destroy(self);
    }
};

/// dom.navigation_api.entriesRemoved for a traversable, by id, in a task on
/// its loop, once the kept pages of the entries that are gone have gone too.
/// Not queued (no loop, no memory): no dispose event fires.
const EntriesRemovedTask = struct {
    navigables: *Navigables,
    top_id: u64,
    allocator: Allocator,

    fn queue(navigables: *Navigables, top: *BrowsingContext) void {
        const allocator = navigables.allocator;
        const self = allocator.create(EntriesRemovedTask) catch return;
        self.* = .{ .navigables = navigables, .top_id = top.id, .allocator = allocator };
        // Document-less (lane queuetask1): one task for every navigable of
        // the traversable, each reached by id when it runs, which skips a
        // gone one - naming the top's window would drop every other
        // navigable's dispose with it.
        if (!history_traversal.queueTask(navigables, top, .{ .callback = &run, .context = self, .drop = &drop })) allocator.destroy(self);
    }

    fn run(context: ?*anyopaque) void {
        const self: *EntriesRemovedTask = @ptrCast(@alignCast(context orelse return));
        const navigables = self.navigables;
        const id = self.top_id;
        self.allocator.destroy(self);
        {
            // The pages of theirs that the back/forward cache keeps go, as with a push of another document.
            const top = navigables.byId(id) orelse return;
            const history = top.joint_history orelse return;
            if (top.getActiveWindow()) |window| dom.bfcache.pruneIn(@ptrCast(@alignCast(window)), @ptrCast(top), @ptrCast(history), &hasDocumentState);
        }
        const top = navigables.byId(id) orelse return;
        dom.navigation_api.entriesRemoved(@ptrCast(top));
    }

    fn hasDocumentState(context: *anyopaque, document_state: u64) bool {
        const history: *JointHistory = @ptrCast(@alignCast(context));
        return history.hasDocumentState(document_state);
    }

    fn drop(context: ?*anyopaque) void {
        const self: *EntriesRemovedTask = @ptrCast(@alignCast(context orelse return));
        self.allocator.destroy(self);
    }
};

// =============================================================================
// The delta rules (History's call_go states them)
// =============================================================================

/// The latest delta traversal of `top` that takes some navigable to another
/// document and is queued or running - one asked for by the navigable
/// `navigable`'s History when given, by any otherwise.
pub fn pendingCrossDocumentDelta(top: *BrowsingContext, navigable: ?u64) ?*ApplyItem {
    const queue = top.traversal_queue orelse return null;
    var i = queue.items.items.len;
    while (i > 0) {
        i -= 1;
        if (crossDocumentDelta(queue.items.items[i], navigable)) |pending| return pending;
    }
    var begun = queue.waiting();
    while (begun.next()) |item| if (crossDocumentDelta(item, navigable)) |pending| return pending;
    return null;
}

fn crossDocumentDelta(item: *Item, navigable: ?u64) ?*ApplyItem {
    if (item.run != &ApplyItem.run) return null;
    const apply: *ApplyItem = @fieldParentPtr("item", item);
    if (apply.kind != .traverse or !apply.cross_document_delta) return null;
    if (navigable) |id| if (apply.delta_navigable != id) return null;
    // Running, it is pending until its cross-document populations have made
    // their documents active (the rules' "target document is not yet
    // active"); its steps 15-20 after that are not.
    if (apply.item.started and !apply.awaitsCrossDocumentChange()) return null;
    return apply;
}

/// A delta that counts on from `pending`, a traversal that takes a document
/// elsewhere: it goes to its target plus `delta` now. One that waits for its turn
/// goes there itself. One that runs - its documents read its target step
/// (JointHistory.viewStep), its page is on its way - ends, the history at the step
/// that is shown, and one to the new target takes its place: one document loads, or
/// none when the target is what is shown (WPT's cross-document-traversal-
/// cross-document-traversal.html, a child navigable's own History; the page's Back
/// that the user presses while the tab goes back, GitHub #975). One that has stepped
/// aside (`letsBy`) goes on beside the new one, which counts from the step that the
/// history is at, unless it takes the same navigable elsewhere.
pub fn coalesceDelta(top: *BrowsingContext, pending: *ApplyItem, delta: i32) void {
    const history = top.jointHistory() catch return;
    const queue = top.traversal_queue orelse return;
    if (pending.aside) {
        const target = history.stepByDelta(delta) orelse return;
        return traverse(top, pending.allocator, .{ .step = target }, .{
            .cross_document_delta = changesDocument(top, history, target),
            .delta_navigable = pending.delta_navigable,
        });
    }
    const running = if (queue.running) |item| item == &pending.item else false;
    if (!running) {
        switch (pending.target) {
            .delta => |before| if (history.stepByDelta(before + delta) != null) {
                pending.target = .{ .delta = before + delta };
            },
            .step => |before| if (history.stepFrom(before, delta)) |step| {
                pending.target = .{ .step = step };
            },
        }
        pending.asked_at = timeOf(top);
        return;
    }
    const target = history.stepByDelta(delta) orelse return;
    const allocator = pending.allocator;
    const delta_navigable = pending.delta_navigable;
    var ended: std.ArrayListUnmanaged(u64) = .empty;
    defer ended.deinit(allocator);
    abandonInto(queue, top, &pending.item, allocator, &ended);
    if (history.usedStepAtOrBefore(history.viewStep()) == target) return tellStopped(top, ended.items);
    const self = ApplyItem.make(top, allocator, .traverse) orelse return;
    self.target = .{ .step = target };
    self.cross_document_delta = changesDocument(top, history, target);
    self.delta_navigable = delta_navigable;
    self.asked_at = timeOf(top);
    // Ahead of anything queued after the pending one: it replaces it.
    if (queue.append(&self.item)) queue.items.insertAssumeCapacity(0, queue.items.pop().?);
}

/// Who asks for what may take the place of a traversal or a reload that is on its
/// way.
///
/// STATED DEVIATION ([rulings str652-61, str652-65]; docs/deviations.md; GitHub
/// #933, #975, #985): what is on its way gives way to what the user has asked for
/// since it was asked for, and to nothing else. HTML knows of no user here:
/// "navigate" ignores whatever is asked for while its navigable traverses (step
/// 19), a click on a link as well, and otherwise lets the last one win, a timer
/// of the page that the user is leaving as well. In Chrome 160 what a page asks
/// for without a user activation is dropped while a traversal or a navigation of
/// the browser's own side is on its way (content/browser/renderer_host/
/// navigator.cc, Navigator::ShouldIgnoreIncomingRendererRequest), and any
/// activation of the last five seconds wins; in Firefox 162 the last one asked for
/// wins. Both lose a Back to what a page does late for a press that came before
/// it - `history.back(); setTimeout(() => { location.href = '/' }, 400)`, the usual
/// way out for a page with nothing behind it, on a slow line.
pub const Asker = union(enum) {
    /// The user, by the browser's own side.
    user,
    /// A page: with null on its own, or because the user acted on it at this time
    /// (`timeOf`), by an activation that lasts still.
    page: ?f64,

    /// Whether the user has asked for it after `time`.
    pub fn askedSince(self: Asker, time: f64) bool {
        return switch (self) {
            .user => true,
            .page => |acted| (acted orelse return false) > time,
        };
    }
};

/// Something is asked for that takes the place of the traversals and the reloads
/// of `navigable` that have not shown their page yet: those that the user has
/// asked for it since give way (`Asker`). Of a tab, those that wait in the queue
/// are not run. The one that runs ends, its page's load with it, and the history
/// stays at its step - unless it changes other navigables too, which go on, as
/// each frame's history navigation does in Chrome (content/browser/renderer_host/
/// navigation_controller_impl.cc, NavigateToExistingPendingEntry: a request for
/// each frame): then this navigable alone stays on the entry it displays.
pub fn giveWay(navigable: *BrowsingContext, asker: Asker) void {
    const top = navigable.getTop();
    const queue = top.traversal_queue orelse return;
    if (navigable == top) giveWayQueued(queue, asker);
    var begun = queue.waiting();
    while (begun.next()) |item| if (givesWay(item, asker)) giveUp(queue, navigable, item);
}

/// The traversals and the reloads that wait in `queue` and give way to what
/// `asker` asks for are not run.
fn giveWayQueued(queue: *TraversalQueue, asker: Asker) void {
    var i: usize = 0;
    while (i < queue.items.items.len) {
        const item = queue.items.items[i];
        if (givesWay(item, asker)) {
            _ = queue.items.orderedRemove(i);
            replace(item);
        } else i += 1;
    }
}

/// Whether `item` is a traversal or a reload that gives way to what `asker` asks
/// for.
fn givesWay(item: *Item, asker: Asker) bool {
    if (item.run != &ApplyItem.run) return false;
    const apply: *ApplyItem = @fieldParentPtr("item", item);
    return (apply.kind == .traverse or apply.kind == .reload) and asker.askedSince(apply.asked_at);
}

/// What a page's own request is asked against: whatever has the navigable on its
/// way, or what the user has asked for alone.
pub const Whose = enum { anyones, the_users };

/// Whether `navigable` is on its way, by a traversal to another document or by the
/// user's own reload, and does not give way to what `asker` asks for: that is
/// ignored.
pub fn staysOnItsWay(navigable: *BrowsingContext, asker: Asker, whose: Whose) bool {
    const queue = navigable.getTop().traversal_queue orelse return false;
    var begun = queue.waiting();
    while (begun.next()) |item| if (holdsAgainst(item, navigable, asker, whose)) return true;
    for (queue.items.items) |item| if (holdsAgainst(item, navigable, asker, whose)) return true;
    return false;
}

fn holdsAgainst(item: *Item, navigable: *BrowsingContext, asker: Asker, whose: Whose) bool {
    if (item.run != &ApplyItem.run or givesWay(item, asker)) return false;
    const apply: *ApplyItem = @fieldParentPtr("item", item);
    if (whose == .the_users and !apply.browser_ui) return false;
    if (isReloadOf(item, navigable.id)) return apply.browser_ui and !(apply.phase != .start and apply.mustWait(navigable.id));
    return apply.takesElsewhere(navigable);
}

/// The traversal or reload `item`, which has begun, leaves `navigable` on the entry
/// it displays: it ends, unless it changes other navigables too or `navigable`'s
/// page is there already.
fn giveUp(queue: *TraversalQueue, navigable: *BrowsingContext, item: *Item) void {
    const top = navigable.getTop();
    const self: *ApplyItem = @fieldParentPtr("item", item);
    // Its beforeunload handlers run, or a prompt of theirs is open.
    if (item.in_run) {
        if (navigable != top and self.kind != .reload) return;
        self.gave_way = true;
        self.replaced = true;
        return;
    }
    if (self.phase != .changes) return;
    const change = self.changeOf(navigable.id) orelse return;
    // Its page is there already.
    if (self.mustWait(navigable.id)) return;
    change.given_up = true;
    self.replaced = true;
    const alone = self.changes.items.len == 1;
    if (top.joint_history) |history| {
        if (alone) history.abandonApply(item.token);
        // The history is past the page that it was to show, or goes there with others.
        if (!alone or history.lateEntry(navigable.id) != null) history.keepActiveEntry(navigable.id, change.from_entry) catch {};
    }
    if (dom.navigables.integrationOf(@ptrCast(navigable))) |integration| {
        if (integration.ongoing_navigation == .traversal) integration.clearOngoingNavigation();
    }
    if (alone) {
        TraversalQueue.completeById(queue.navigables, top.id, item.token);
    } else TraversalQueue.populationEnded(queue.navigables, top.id, item.token, navigable.id);
}

/// The running traversal or reload `item` ends, whatever it changes: the history
/// stays at its step, unless one of its pages is there already. Then the others'
/// navigables stay on the entries that they display.
fn abandon(queue: *TraversalQueue, top: *BrowsingContext, item: *Item) void {
    const self: *ApplyItem = @fieldParentPtr("item", item);
    if (item.in_run) {
        self.gave_way = true;
        self.replaced = true;
        return;
    }
    if (self.phase != .changes) return;
    const partly = for (self.changes.items) |c| {
        if (self.mustWait(c.navigable)) break true;
    } else false;
    if (partly) {
        // The item goes on, from the service, once the last of them has ended.
        for (0..self.changes.items.len) |i| {
            if (self.navigables.byId(self.changes.items[i].navigable)) |bc| giveUp(queue, bc, item);
        }
        return;
    }
    self.replaced = true;
    if (top.joint_history) |history| history.abandonApply(item.token);
    for (self.changes.items) |*c| {
        c.given_up = true;
        // It was on its way before, by one that had stepped aside.
        if (top.joint_history) |history| if (history.lateEntry(c.navigable) != null) history.keepActiveEntry(c.navigable, c.from_entry) catch {};
        const bc = self.navigables.byId(c.navigable) orelse continue;
        const integration = dom.navigables.integrationOf(@ptrCast(bc)) orelse continue;
        if (integration.ongoing_navigation == .traversal) integration.clearOngoingNavigation();
    }
    TraversalQueue.completeById(queue.navigables, top.id, item.token);
}

/// `navigable`'s document is about to go, for another page of it is there or it is
/// loaded again: the traversal or the reload that runs for its frames alone ends.
///
/// STATED DEVIATION ([ruling str652-66]; docs/deviations.md; GitHub #983): HTML
/// finalizes a cross-document navigation on the traversal queue, behind the
/// traversal that runs, and that waits for each of its pages (steps 12 to 14): a
/// tab whose frame went back to a page that did not answer never left. In Chrome
/// 160 and Firefox 162 the tab's page is shown when it has come, and the frame's
/// Back goes with the page that the frame is in: the new entry comes after the step
/// that was shown before it.
fn endUnder(navigable: *BrowsingContext) void {
    const top = navigable.getTop();
    const queue = top.traversal_queue orelse return;
    const item = queue.running orelse return;
    if (item.run != &ApplyItem.run) return;
    const apply: *ApplyItem = @fieldParentPtr("item", item);
    if ((apply.kind == .traverse or apply.kind == .reload) and apply.isUnder(navigable)) abandon(queue, top, item);
}

/// The step that `top`'s history is on its way to: the last traversal's that runs
/// or waits. Null with none.
pub fn stepOnItsWay(top: *BrowsingContext) ?u32 {
    const queue = top.traversal_queue orelse return null;
    const history = top.joint_history orelse return null;
    var on_its_way: ?u32 = null;
    if (queue.running) |item| on_its_way = targetOf(item, history, history.viewStep());
    for (queue.items.items) |item| on_its_way = targetOf(item, history, on_its_way orelse history.viewStep()) orelse on_its_way;
    return on_its_way;
}

/// The step that `item`, a traversal, goes to from `step`.
fn targetOf(item: *Item, history: *JointHistory, step: u32) ?u32 {
    if (item.run != &ApplyItem.run) return null;
    const apply: *ApplyItem = @fieldParentPtr("item", item);
    if (apply.kind != .traverse or apply.gave_way) return null;
    if (apply.phase != .start) return apply.target_step;
    return switch (apply.target) {
        .delta => |delta| history.stepFrom(step, delta),
        .step => |target| if (history.isAdded(target)) target else history.usedStepAtOrBefore(target),
    };
}

/// The browser's own side goes to the step `step` of `top`'s history: its Back and
/// Forward, and an entry picked from its list. Whatever is on its way in the tab
/// ends, its frames' too, so only what that step has is loaded, and nothing is
/// waited for (GitHub #984): Chrome's NavigationController has one pending entry,
/// and a new one takes its place. HTML adds each press to the queue, and each
/// loads its page there. When the history is at the step, that is all. The page of a
/// frame that others went by (`letsBy`) is part of the step that the history is at:
/// it still comes if `step` has it too.
pub fn goToStep(top: *BrowsingContext, allocator: Allocator, step: u32) void {
    var ended: std.ArrayListUnmanaged(u64) = .empty;
    defer ended.deinit(allocator);
    if (top.traversal_queue) |queue| {
        giveWayQueued(queue, .user);
        if (queue.running) |item| if (givesWay(item, .user)) abandonInto(queue, top, item, allocator, &ended);
    }
    const history = top.joint_history orelse return;
    // An entry that the page has just added has its step once the queue comes to it, before this traversal.
    var ahead = history.ahead(allocator) catch return tellStopped(top, ended.items);
    defer if (ahead) |*its| its.deinit();
    const from = if (ahead) |*its| its else history;
    if (from.usedStepAtOrBefore(from.viewStep()) != step) {
        return traverse(top, allocator, .{ .step = step }, .{
            .cross_document_delta = changesDocument(top, from, step),
            .delta_navigable = top.id,
            .browser_ui = true,
        });
    }
    // The tab stays: an address or a reload whose page is on its way ends too.
    const stopped = dom.navigables.endNavigationForReload(@ptrCast(top));
    if (stopped and std.mem.indexOfScalar(u64, ended.items, top.id) == null) ended.append(allocator, top.id) catch {};
    tellStopped(top, ended.items);
}

/// The browser's own Stop, for the history of the tab `top`: every traversal and every
/// reload ends, whatever it changes, and the history stays at its step. HTML 7.5.11,
/// at "stop loading": "Through their user interface, user agents also allow stopping
/// traversals", which window.stop() does not. What else is on its way the caller ends
/// (dom.content_navigables.stopLoading).
pub fn stopTraversals(top: *BrowsingContext, allocator: Allocator) void {
    const queue = top.traversal_queue orelse return;
    var ended: std.ArrayListUnmanaged(u64) = .empty;
    defer ended.deinit(allocator);
    giveWayQueued(queue, .user);
    var begun = queue.waiting();
    while (begun.next()) |item| if (givesWay(item, .user)) abandonInto(queue, top, item, allocator, &ended);
    tellStopped(top, ended.items);
}

/// `abandon`s `item`: the navigables that it was taking elsewhere go into `ended`.
fn abandonInto(queue: *TraversalQueue, top: *BrowsingContext, item: *Item, allocator: Allocator, ended: *std.ArrayListUnmanaged(u64)) void {
    const self: *ApplyItem = @fieldParentPtr("item", item);
    for (self.changes.items) |c| ended.append(allocator, c.navigable) catch {};
    abandon(queue, top, item);
}

/// What was on its way in the navigables `ended` has ended, and nothing takes its
/// place: they show what they did, and do not load any more.
fn tellStopped(top: *BrowsingContext, ended: []const u64) void {
    const navigables = top.navigables orelse return;
    for (ended) |id| if (navigables.byId(id)) |bc| dom.navigables.reloadEnded(@ptrCast(bc), true);
}

/// `item`, taken off its queue unrun, is destroyed: something else has taken its
/// place.
fn replace(item: *Item) void {
    const self: *ApplyItem = @fieldParentPtr("item", item);
    self.replaced = true;
    item.destroy(item);
}

/// What `replaceReloads` has done: whether there was a reload, and whether one
/// had ended a navigation that was on its way.
pub const Replaced = struct { any: bool = false, ended_navigation: bool = false };

/// The reloads of `navigable` whose page's load has not begun end, for something
/// that is asked for after them takes their place (`reload` states the
/// deviation): those that wait for their turn are not run, and the one that runs
/// is given up. One whose page is on its way is the navigable's ongoing
/// navigation, which the caller replaces. A page's own reload gives way to
/// whatever is asked for; the user's, as `Asker` says.
pub fn replaceReloads(navigable: *BrowsingContext, asker: Asker) Replaced {
    var replaced: Replaced = .{};
    const top = navigable.getTop();
    const queue = top.traversal_queue orelse return replaced;
    var i: usize = 0;
    while (i < queue.items.items.len) {
        const item = queue.items.items[i];
        if (givesWayTo(item, navigable.id, asker)) |apply| {
            replaced = .{ .any = true, .ended_navigation = replaced.ended_navigation or apply.ended_navigation };
            _ = queue.items.orderedRemove(i);
            replace(item);
        } else i += 1;
    }
    var begun = queue.waiting();
    while (begun.next()) |item| {
        const apply = givesWayTo(item, navigable.id, asker) orelse continue;
        const ended_navigation = apply.ended_navigation and !apply.populated;
        giveUp(queue, navigable, item);
        replaced = .{ .any = true, .ended_navigation = replaced.ended_navigation or ended_navigation };
    }
    return replaced;
}

/// `item`'s apply, when it is a reload of the navigable `navigable` that gives
/// way to what `asker` asks for.
fn givesWayTo(item: *Item, navigable: u64, asker: Asker) ?*ApplyItem {
    if (!isReloadOf(item, navigable)) return null;
    const apply: *ApplyItem = @fieldParentPtr("item", item);
    return if (apply.browser_ui and !asker.askedSince(apply.asked_at)) null else apply;
}

/// The reload rule (b) in History: a history.go(0) reload of `top`'s own
/// navigable that is queued or running is cancelled - removed, or finished
/// with its population left to be superseded by the traversal appended
/// next. Whether one was.
pub fn cancelGoZeroReload(top: *BrowsingContext) bool {
    const queue = top.traversal_queue orelse return false;
    var cancelled = false;
    var i: usize = 0;
    while (i < queue.items.items.len) {
        const item = queue.items.items[i];
        if (isGoZeroReloadOf(item, top.id)) {
            _ = queue.items.orderedRemove(i);
            replace(item);
            cancelled = true;
        } else i += 1;
    }
    if (queue.running) |item| {
        if (isGoZeroReloadOf(item, top.id)) {
            const self: *ApplyItem = @fieldParentPtr("item", item);
            self.replaced = true;
            TraversalQueue.completeById(queue.navigables, top.id, item.token);
            cancelled = true;
        }
    }
    return cancelled;
}

/// Whether a reload of `navigable` ("apply the reload history step" for it)
/// is queued on its traversable's session history traversal queue or
/// running there: the reload its document's `location.reload()` or
/// `navigation.reload()` asked for has not finished.
pub fn reloadPendingFor(navigable: *BrowsingContext) bool {
    return pendingReload(navigable) != 0;
}

/// The token of the reload of `navigable` that was asked for last and has not
/// finished; 0 with none.
pub fn pendingReload(navigable: *BrowsingContext) u64 {
    const top = navigable.getTop();
    const queue = top.traversal_queue orelse return 0;
    var last: u64 = 0;
    for (queue.items.items) |item| if (isReloadOf(item, navigable.id)) {
        last = @max(last, item.token);
    };
    var begun = queue.waiting();
    while (begun.next()) |item| if (isReloadOf(item, navigable.id)) {
        last = @max(last, item.token);
    };
    return last;
}

/// Whether the cross-document navigation of `navigable`, a child navigable,
/// is finalized beside its traversable's session history traversal queue -
/// its change job (step 12's task) queued at once from its response's task,
/// with no wait behind other frames' finalizes - rather than as "finalize a
/// cross-document navigation" on that queue: true when the queue holds -
/// queued or running - nothing but other navigables' finalizes
/// (.push_replace applies), none of them `navigable`'s own, an ancestor's or
/// a descendant's. A top-level traversable's navigation always takes the
/// queue.
///
/// Stated deviation, golden rule 2 ([ruling frame1-1], GH #218): HTML has
/// every navigable's finalize wait its turn on the queue, and each "apply
/// the history step" there waits for its change job's task (steps 12 and
/// 14) and the nonchanging navigables' tasks (steps 18-19) - tasks on the
/// container's event loop for a frame still on its initial about:blank, so
/// a page whose loop stays busy commits the frames it inserts several of
/// its tasks apart, one after another (nytimes.com: 46 frames, a median of
/// 45 s waiting on the queue, the page's load not reached in 90 s). No
/// engine orders frame commits that way: Chromium records each frame's
/// commit when its renderer reports it
/// (content/browser/renderer_host/navigation_controller_impl.cc,
/// NavigationControllerImpl::RendererDidNavigate: "a slow history
/// navigation is pending while an auto-subframe commit occurs"), Gecko
/// records it when its process does (docshell/base/
/// CanonicalBrowsingContext.cpp, CanonicalBrowsingContext::
/// SessionHistoryCommit, from ContentParent::RecvHistoryCommit), and
/// WebKit, which implemented the spec's queue in October 2026 (bug 326453,
/// 324250@main), scoped it to traversals: a main-frame load is only
/// something a queued traversal waits for. Chrome 157, Firefox 161 and
/// Safari 27 load 12 or 24 cross-origin or same-origin frames inserted
/// together within one or two of a busy container's tasks
/// (crane/frame1-cross-origin-frames-commit-while-busy.sub.html: Crane
/// spread them 66 tasks apart). Everything the browsers order against a
/// commit - a traversal, a reload, an update for navigable creation or
/// destruction, synchronous navigation steps, an earlier navigation of the
/// same frame line - keeps it on the queue, as before. whatwg/html#13409.
pub fn commitsBesideQueue(navigable: *BrowsingContext) bool {
    if (navigable.parent == null) return false;
    const top = navigable.getTop();
    const queue = top.traversal_queue orelse return true;
    var begun = queue.waiting();
    while (begun.next()) |item| if (!isOtherLinesFinalize(item, navigable)) return false;
    for (queue.items.items) |item| if (!isOtherLinesFinalize(item, navigable)) return false;
    return true;
}

/// Whether `item` is the finalize (.push_replace apply) of a navigable that
/// is neither `navigable` nor one of its ancestors or descendants. A
/// finalize whose navigable is gone does nothing more: it orders nothing.
fn isOtherLinesFinalize(item: *Item, navigable: *BrowsingContext) bool {
    if (item.target != null or item.run != &ApplyItem.run) return false;
    const apply: *ApplyItem = @fieldParentPtr("item", item);
    if (apply.kind != .push_replace) return false;
    const other = apply.navigables.byId(apply.commit_navigable) orelse return true;
    return !isSelfOrUnder(other, navigable) and !isSelfOrUnder(navigable, other);
}

fn isReloadOf(item: *Item, navigable: u64) bool {
    if (item.run != &ApplyItem.run) return false;
    const apply: *ApplyItem = @fieldParentPtr("item", item);
    return apply.kind == .reload and apply.reload_navigable == navigable;
}

fn isGoZeroReloadOf(item: *Item, navigable: u64) bool {
    if (item.run != &ApplyItem.run) return false;
    const apply: *ApplyItem = @fieldParentPtr("item", item);
    return apply.kind == .reload and apply.go_zero and apply.reload_navigable == navigable;
}

/// Whether applying `step` would take some navigable of `top`'s tree to
/// another document: its entry there differs from its current one and is
/// not on the document it shows.
pub fn changesDocument(top: *BrowsingContext, history: *JointHistory, step: u32) bool {
    var tree: std.ArrayListUnmanaged(*BrowsingContext) = .empty;
    defer tree.deinit(top.allocator);
    top.collectDescendants(top.allocator, &tree) catch return false;
    for (tree.items) |bc| if (showsAnotherDocument(bc, history, step)) return true;
    return false;
}

/// `changesDocument`, of the navigable `bc` alone.
fn showsAnotherDocument(bc: *BrowsingContext, history: *JointHistory, step: u32) bool {
    const current = history.listedCurrentEntry(bc.id) orelse return false;
    const target_entry = history.entryAt(bc.id, step) orelse return false;
    if (current == target_entry) return false;
    return current.document_state != target_entry.document_state or
        target_entry.document == null or target_entry.document != bc.getActiveDocument();
}

// =============================================================================
// The service task
// =============================================================================

/// The queue's schedule (traversal_queue.Schedule): one service task on the
/// traversable's active window's loop - or, with none, the next in
/// TraversalQueue.serviceContext's order (History's queue_task). Never
/// inline.
fn scheduleService(navigables: *Navigables, traversable_id: u64) bool {
    const top = navigables.byId(traversable_id) orelse return false;
    const allocator = navigables.allocator;
    const in_parallel = nextService(top) == .between_tasks;
    const task = allocator.create(ServiceTask) catch return false;
    task.* = .{ .navigables = navigables, .traversable_id = traversable_id, .allocator = allocator, .in_parallel = in_parallel };
    // Document-less (lane queuetask1): the service task stands for the
    // session history traversal queue, a parallel queue (HTML 7.4.1.3),
    // not a global task; no document's state may hold it back. And a
    // parallel queue waits for none of the event loop's tasks: steps that
    // run no script run at the loop's next task boundary (runtime
    // Task.in_parallel; GH #220, [ruling busynav1-1]), never behind the
    // tasks the page queued before them. Those are:
    // - a push/replace apply's steps - "finalize a cross-document
    //   navigation" - its `run` and its `proceed`;
    // - every apply's `proceed`, "apply the history step" steps 15-20 (GH
    //   #684, [rulings reload684-1, -2]).
    //
    // Why `proceed` runs between tasks, on its merits:
    // 1. The spec. Steps 15-17 count the nonchanging navigables and read the
    //    history's length and index; 18 queues a global task for each (a
    //    JobTask, behind the page's tasks, as HTML has it); 19 waits for
    //    those; 20 sets the current session history step (`destroy`:
    //    JointHistory.endApply). None of them waits for a task of the page's:
    //    once the last change job has ended - its document made active - a
    //    top-level reload or traversal, whose step 7 lists no navigable,
    //    reaches step 20 at once, in parallel. Queued behind the page's
    //    tasks, as before, a reload's steps 15-20 waited for the task its
    //    reloaded document's load event queued, and the traversable read as
    //    navigating until that task had run.
    // 2. What a client of the browser needs. WebDriver's Refresh, Back and
    //    Forward ("wait for navigation to complete": the page load
    //    strategy's document readiness) and crane_tab_reload answer at the
    //    readiness point (BrowserHost.waitForReadiness), as Navigate To does
    //    (GH #645). Held behind the page's next task, the answer came that
    //    task's length late, and never at all behind a task that never
    //    yields: page script decided when, or whether, an automation client
    //    heard that its navigation had completed. A completion signal page
    //    script cannot delay is what the test-flakiness research asks of a
    //    driver: asynchronous waits are the largest cause of flaky UI tests
    //    (Romano et al., "An Empirical Analysis of UI-based Flaky Tests",
    //    ICSE 2021: 45% of those studied), and clients answer an unreliable
    //    signal with fixed sleeps and longer timeouts (Kai et al., "Wait Wait.
    //    No, Tell Me. Analyzing Selenium Configuration Effects on Test
    //    Flakiness", AST 2019; Pei et al., "Non-Flaky and Nearly Optimal
    //    Time-Based Treatment of Asynchronous Wait Web Tests", ACM TOSEM,
    //    doi 10.1145/3695989; WEFix, WWW 2024). None proposes a completion
    //    point other than the readiness the spec names.
    // 3. Security and simplicity. A page cannot stall the browser's own
    //    session history bookkeeping, or its host, with a busy task. The
    //    steps run no script, and they run by the code a push/replace apply
    //    already runs between tasks: no new path.
    // Evidence, not the reason (lane reload684's probe, 2026-12-20,
    // headless, a reload's load event queuing a 3 s task): Firefox 161
    // answers Refresh in 7-18 ms and Back in 4 ms, before the task:
    // Marionette's waitForNavigationCompleted (remote/marionette/
    // navigate.sys.mjs) ends on the content process's pageshow
    // notification. Safari ends the wait in the UI process
    // (WebAutomationSession::reloadBrowsingContext ->
    // waitForNavigationToCompleteOnPage, ended by navigationOccurredForFrame
    // from WebPageProxy::didFinishLoadForFrame; WebKit aa9be12578, read from
    // source, not run). Chrome 159's driver answers after the task, and after
    // one queued at a first load for Navigate To as well: chromedriver's
    // NavigationTracker::IsPendingNavigation forces a Runtime.evaluate round
    // trip to the renderer (crbug.com/41196874). That is a mechanism of the
    // driver, which lets page script hold every navigation command, not a
    // better design.
    //
    // The jobs these steps queue (JobTask: "queue a global task on the
    // navigation and traversal task source", steps 12, 14 and 18) stay
    // tasks, behind the page's.
    //
    // The service of every other item stays a task on the navigation and
    // traversal task source, behind the page's, as before GH #220: a
    // traversal's or a reload's `run` (steps 2-12) fires the traversable's
    // beforeunload and traverse navigate event inline ("checking if
    // unloading is canceled", which the spec runs in a global task it
    // queues on that source), so its service runs where that task would -
    // never ahead of a task the page queued first. Run between tasks, a
    // traversal's navigate event came before the page's setTimeout(0) task
    // that called navigation.traverseTo(), whose upcoming traverse API
    // method tracker it no longer promoted (WPT navigation-api/
    // navigation-methods/traverseTo-target-made-current-by-earlier-
    // traversal.html). So do an update's `run` and the synchronous
    // navigation steps a waiting traversal lets through (step 14.1), as
    // before.
    if (history_traversal.queueTask(navigables, top, .{ .callback = &ServiceTask.run, .context = task, .drop = &ServiceTask.drop, .in_parallel = in_parallel })) return true;
    allocator.destroy(task);
    return false;
}

/// What the next service of `top`'s queue runs, and so where it is queued
/// (`scheduleService`): nothing; steps that run no script - an apply's
/// `proceed` once its waits ended (steps 15-20), or a push/replace apply's
/// `run` - between tasks; or other steps - a traversal's, reload's or
/// update's `run`, or the synchronous navigation steps a waiting traversal
/// lets through (TraversalQueue.service) - as a task.
const NextService = enum { nothing, between_tasks, task };

fn nextService(top: *BrowsingContext) NextService {
    const queue = top.traversal_queue orelse return .nothing;
    const first = switch (queue.nextStep()) {
        .none => return .nothing,
        // Steps 15-20 of any apply (`scheduleService` says why).
        .proceed => |running| return if (running.run == &ApplyItem.run) .between_tasks else .task,
        // The synchronous navigation steps it lets through (step 14.1).
        .jump => return .task,
        .first => |item| item,
    };
    if (first.run != &ApplyItem.run) return .task;
    const apply: *ApplyItem = @fieldParentPtr("item", first);
    return if (apply.kind == .push_replace) .between_tasks else .task;
}

/// The queue's service task: by the traversable's id, never a pointer to
/// its queue.
const ServiceTask = struct {
    navigables: *Navigables,
    traversable_id: u64,
    /// Its own copy: a task dropped at teardown reads nothing else.
    allocator: Allocator,
    /// Queued to run between tasks, for steps that run no script
    /// (`scheduleService`).
    in_parallel: bool,

    fn run(context: ?*anyopaque) void {
        const self: *ServiceTask = @ptrCast(@alignCast(context orelse return));
        const navigables = self.navigables;
        const id = self.traversable_id;
        // Queued between tasks for steps that have since gone (a reload
        // cancelled a push/replace apply, its traversable completed an
        // apply): what the service would run now waits its turn as a task,
        // as the service of those steps always does (`scheduleService`).
        if (self.in_parallel) {
            if (navigables.byId(id)) |top| {
                if (nextService(top) == .task) {
                    self.in_parallel = false;
                    if (history_traversal.queueTask(navigables, top, .{ .callback = &run, .context = self, .drop = &drop })) return;
                }
            }
        }
        self.allocator.destroy(self);
        TraversalQueue.service(navigables, id);
    }

    fn drop(context: ?*anyopaque) void {
        const self: *ServiceTask = @ptrCast(@alignCast(context orelse return));
        self.allocator.destroy(self);
    }
};
