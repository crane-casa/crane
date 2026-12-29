//! The session history entries of a traversable and its nested histories, with
//! what finds them: what `JointHistory` (joint_history.zig, which has HTML's
//! algorithms) keeps them in.
//!
//! The history has every entry of every navigable that the traversable has
//! had: a page of a hundred frames adds a hundred, and they stay when the page
//! is left. A frame's navigation asks for a few of them a few dozen times, and
//! each ask that goes over the list makes it dearer with every page the tab has
//! shown (GitHub #943). So nothing here goes over the entries to find one. An
//! entry stays at one address for as long as it lives, and is found
//!
//! - by its id;
//! - by its navigable: the listed ones in the order of their steps, the
//!   pending ones in the order they were made;
//! - by its step: the used steps in order, each with the entries that have it;
//! - by its document state, which has its nested histories as well;
//! - by its document.
//!
//! An entry's id, navigable, step, document state and document, and whether it
//! is pending, are changed here and nowhere else: each change keeps all of
//! these. Room for them is made when an entry is (`add`), so that is what can
//! run out of memory, and then nothing has changed; a change of an entry that
//! is there cannot fail.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const joint = @import("joint_history.zig");
const Allocator = std.mem.Allocator;
const Entry = joint.Entry;
const NestedHistory = joint.NestedHistory;
const Node = std.DoublyLinkedList.Node;

/// Where an entry is in the lists that go through the entries themselves
/// (`Entry.links`).
pub const Links = struct {
    /// Every entry, in list order.
    list: Node = .{},
    /// The listed entries of its step.
    step: Node = .{},
    /// The entries of its document state.
    state: Node = .{},
};

const Place = enum { list, step, state };

fn entryOf(comptime place: Place, node: *Node) *Entry {
    const links: *Links = @alignCast(@fieldParentPtr(@tagName(place), node));
    return @alignCast(@fieldParentPtr("links", links));
}

/// The entries of one navigable.
const Own = struct {
    /// The listed ones, by step.
    listed: std.ArrayListUnmanaged(*Entry) = .empty,
    /// The pending ones, in list order.
    pending: std.ArrayListUnmanaged(*Entry) = .empty,
    /// `HistoryEntries.changes` as one of them last changed (`changesOf`).
    changed: u64 = 0,

    fn deinit(self: *Own, allocator: Allocator) void {
        self.listed.deinit(allocator);
        self.pending.deinit(allocator);
    }

    fn count(self: *const Own) usize {
        return self.listed.items.len + self.pending.items.len;
    }
};

/// A used history step.
const Step = struct {
    step: u32,
    /// Its listed entries, in the order they came to it.
    entries: std.DoublyLinkedList = .{},
};

/// A document state.
const State = struct {
    /// Its entries, in list order: a document's next entry is a push's, so
    /// that is the order of their steps too.
    entries: std.DoublyLinkedList = .{},
    /// Its nested histories, in the order their navigables were made.
    nested: std.ArrayListUnmanaged(*NestedHistory) = .empty,
    /// The walk that last came by (`nestedUnder`).
    walk: u32 = 0,
};

pub const HistoryEntries = struct {
    allocator: Allocator,
    /// Every entry, in list order: the order they were made in, but that a
    /// replace's is in its replaced one's place.
    order: std.DoublyLinkedList = .{},
    by_id: std.AutoArrayHashMapUnmanaged(u64, *Entry) = .empty,
    /// Every navigable that has an entry.
    navigables: std.AutoArrayHashMapUnmanaged(u64, Own) = .empty,
    /// "All used history steps", in order.
    steps: std.ArrayListUnmanaged(Step) = .empty,
    /// Every document state that has an entry or a nested history.
    states: std.AutoArrayHashMapUnmanaged(u64, State) = .empty,
    /// The document state of every document that an entry has.
    documents: std.AutoArrayHashMapUnmanaged(*anyopaque, u64) = .empty,
    /// The pending entries of every navigable, in list order.
    pending: std.ArrayListUnmanaged(*Entry) = .empty,
    pending_pushes: u32 = 0,
    /// The entries that are one step's alone (`Entry.until`).
    bounded: std.ArrayListUnmanaged(*Entry) = .empty,
    /// Every nested history, by the navigable it belongs to.
    nested: std.AutoArrayHashMapUnmanaged(u64, *NestedHistory) = .empty,
    /// The document states that have a nested history and no entry any more,
    /// and the navigables of nested histories that have none: what `JointHistory`
    /// prunes the nested histories by.
    unlisted: std.AutoArrayHashMapUnmanaged(u64, void) = .empty,
    bare: std.AutoArrayHashMapUnmanaged(u64, void) = .empty,
    /// Goes up with every change of an entry that the navigation API's list
    /// of its navigable's entries is made of.
    changes: u64 = 0,
    /// Goes up with every change of anything that `JointHistory.describe` tells of. A change of what it tells of one entry is that entry's
    /// (`changed`), so that whoever knows the history as it was is told of no other.
    version: u64 = 0,
    walks: u32 = 0,
    /// How many entries have been looked at one after another, in a list or a
    /// search: what the tests count (`visit`).
    visits: if (builtin.is_test) u64 else void = if (builtin.is_test) 0 else {},

    pub fn init(allocator: Allocator) HistoryEntries {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *HistoryEntries) void {
        const allocator = self.allocator;
        var next = self.order.first;
        while (next) |node| {
            next = node.next;
            const entry = entryOf(.list, node);
            entry.deinit(allocator);
            allocator.destroy(entry);
        }
        self.by_id.deinit(allocator);
        for (self.navigables.values()) |*own| own.deinit(allocator);
        self.navigables.deinit(allocator);
        self.steps.deinit(allocator);
        for (self.states.values()) |*state| state.nested.deinit(allocator);
        self.states.deinit(allocator);
        self.documents.deinit(allocator);
        self.pending.deinit(allocator);
        self.bounded.deinit(allocator);
        for (self.nested.values()) |record| {
            record.deinit(allocator);
            allocator.destroy(record);
        }
        self.nested.deinit(allocator);
        self.unlisted.deinit(allocator);
        self.bare.deinit(allocator);
    }

    /// What `JointHistory.describe` tells of `entry` is changing.
    pub fn changed(self: *HistoryEntries, entry: *Entry) void {
        self.version += 1;
        entry.version = self.version;
    }

    fn visit(self: *const HistoryEntries, entries: usize) void {
        if (comptime builtin.is_test) @constCast(&self.visits).* += entries;
    }

    // =========================================================================
    // Finding entries
    // =========================================================================

    pub fn len(self: *const HistoryEntries) usize {
        return self.by_id.count();
    }

    pub fn byId(self: *const HistoryEntries, id: u64) ?*Entry {
        return self.by_id.get(id);
    }

    fn Iterator(comptime place: Place) type {
        return struct {
            entries: *const HistoryEntries,
            at: ?*Node,

            /// The next one. The one before it may have been removed.
            pub fn next(self: *@This()) ?*Entry {
                const node = self.at orelse return null;
                self.at = node.next;
                self.entries.visit(1);
                return entryOf(place, node);
            }
        };
    }

    /// Every entry, in list order.
    pub fn all(self: *const HistoryEntries) Iterator(.list) {
        return .{ .entries = self, .at = self.order.first };
    }

    /// The listed entries that have the step `step`.
    pub fn ofStep(self: *const HistoryEntries, step: u32) Iterator(.step) {
        const upto = self.stepsUpTo(step);
        const has = upto > 0 and self.steps.items[upto - 1].step == step;
        return .{ .entries = self, .at = if (has) self.steps.items[upto - 1].entries.first else null };
    }

    /// The entries of the document state `state`, pending ones too.
    pub fn ofState(self: *const HistoryEntries, state: u64) Iterator(.state) {
        return .{ .entries = self, .at = if (self.states.getPtr(state)) |of| of.entries.first else null };
    }

    /// The listed entry of the document state `state` with the least step.
    pub fn firstOfState(self: *const HistoryEntries, state: u64) ?*Entry {
        var entries = self.ofState(state);
        while (entries.next()) |entry| if (!entry.pending) return entry;
        return null;
    }

    /// The document state whose document is `document`.
    pub fn stateOf(self: *const HistoryEntries, document: *anyopaque) ?u64 {
        return self.documents.get(document);
    }

    /// `navigable`'s listed entries, by step - in list order those that have
    /// the same one. Borrowed until one of its entries changes.
    pub fn listedOf(self: *const HistoryEntries, navigable: u64) []const *Entry {
        const own = self.navigables.getPtr(navigable) orelse return &.{};
        self.visit(own.listed.items.len);
        return own.listed.items;
    }

    /// `navigable`'s pending entries, in list order. Borrowed until one of
    /// its entries changes.
    pub fn pendingOf(self: *const HistoryEntries, navigable: u64) []const *Entry {
        if (self.pending.items.len == 0) return &.{};
        const own = self.navigables.getPtr(navigable) orelse return &.{};
        self.visit(own.pending.items.len);
        return own.pending.items;
    }

    /// One of `navigable`'s entries: its last pending one, or else its last
    /// listed one.
    pub fn lastOf(self: *const HistoryEntries, navigable: u64) ?*Entry {
        const own = self.navigables.getPtr(navigable) orelse return null;
        self.visit(1);
        return own.pending.getLastOrNull() orelse own.listed.getLastOrNull();
    }

    /// How many entries `navigable` has, and how many of them are listed.
    pub fn countOf(self: *const HistoryEntries, navigable: u64) struct { all: usize, listed: usize } {
        const own = self.navigables.getPtr(navigable) orelse return .{ .all = 0, .listed = 0 };
        return .{ .all = own.count(), .listed = own.listed.items.len };
    }

    /// A number that is another one after each change of an entry of
    /// `navigable` - one that comes or goes, a new id or step.
    pub fn changesOf(self: *const HistoryEntries, navigable: u64) u64 {
        const own = self.navigables.getPtr(navigable) orelse return 0;
        return own.changed;
    }

    /// How many of `navigable`'s listed entries have a step at or before
    /// `step`.
    pub fn listedUpTo(self: *const HistoryEntries, navigable: u64, step: u32) usize {
        const own = self.navigables.getPtr(navigable) orelse return 0;
        return self.upTo(own.listed.items, step);
    }

    fn upTo(self: *const HistoryEntries, listed: []const *Entry, step: u32) usize {
        // Most often the history is at its end.
        self.visit(1);
        if (listed.len == 0 or listed[listed.len - 1].step <= step) return listed.len;
        var low: usize = 0;
        var high = listed.len - 1;
        while (low < high) {
            const middle = low + (high - low) / 2;
            self.visit(1);
            if (listed[middle].step <= step) low = middle + 1 else high = middle;
        }
        return low;
    }

    /// "Get the target history entry" for `navigable`: the last of its listed
    /// entries that can be its entry at `step`.
    pub fn entryAt(self: *const HistoryEntries, navigable: u64, step: u32) ?*Entry {
        const own = self.navigables.getPtr(navigable) orelse return null;
        const listed = own.listed.items;
        var index = self.upTo(listed, step);
        while (index > 0) {
            index -= 1;
            self.visit(1);
            if (listed[index].showsAt(step)) return listed[index];
        }
        return null;
    }

    /// How many used steps are at or before `step`.
    pub fn stepsUpTo(self: *const HistoryEntries, step: u32) usize {
        const steps = self.steps.items;
        if (steps.len == 0 or steps[steps.len - 1].step <= step) return steps.len;
        var low: usize = 0;
        var high = steps.len - 1;
        while (low < high) {
            const middle = low + (high - low) / 2;
            if (steps[middle].step <= step) low = middle + 1 else high = middle;
        }
        return low;
    }

    // =========================================================================
    // Changing them
    // =========================================================================

    /// `entry` joins the list, as its last: at its step, or pending. Owned here
    /// from now on; out of memory it is the caller's still, and nothing has
    /// changed.
    pub fn add(self: *HistoryEntries, entry: Entry) !*Entry {
        const allocator = self.allocator;
        const all_count = self.by_id.count() + 1;
        try self.by_id.ensureTotalCapacity(allocator, all_count);
        try self.states.ensureUnusedCapacity(allocator, 1);
        try self.documents.ensureTotalCapacity(allocator, all_count);
        try self.steps.ensureTotalCapacity(allocator, all_count);
        if (entry.until != null) try self.roomToBound();
        if (entry.pending) try self.pending.ensureUnusedCapacity(allocator, 1);
        const made = try allocator.create(Entry);
        errdefer allocator.destroy(made);
        {
            const slot = try self.navigables.getOrPut(allocator, entry.navigable);
            const own = slot.value_ptr;
            if (!slot.found_existing) own.* = .{};
            errdefer if (own.count() == 0) {
                own.deinit(allocator);
                self.navigables.swapRemoveAt(slot.index);
            };
            // A pending one is listed later, with no way to fail.
            try roomFor(allocator, &own.listed, own.count() + 1);
            if (entry.pending) try roomFor(allocator, &own.pending, own.pending.items.len + 1);
        }
        made.* = entry;
        made.links = .{};
        made.until = null;
        self.changed(made);
        self.order.append(&made.links.list);
        self.by_id.putAssumeCapacityNoClobber(made.id, made);
        self.joinState(made);
        if (made.document) |document| self.setDocument(made.document_state, document);
        _ = self.bare.swapRemove(made.navigable);
        if (made.pending) {
            self.pending.appendAssumeCapacity(made);
            if (made.pending_push) self.pending_pushes += 1;
            self.navigables.getPtr(made.navigable).?.pending.appendAssumeCapacity(made);
            self.touch(made.navigable);
        } else self.joinStep(made);
        if (entry.until) |last| self.bound(made, last);
        return made;
    }

    /// Room for `all_of_them`: the first time for no more, for most navigables
    /// never have a second entry.
    fn roomFor(allocator: Allocator, entries: *std.ArrayListUnmanaged(*Entry), all_of_them: usize) !void {
        if (entries.capacity == 0) return entries.ensureTotalCapacityPrecise(allocator, all_of_them);
        return entries.ensureTotalCapacity(allocator, all_of_them);
    }

    /// `entry` leaves the list, and is freed.
    pub fn remove(self: *HistoryEntries, entry: *Entry) void {
        self.version += 1;
        const allocator = self.allocator;
        self.bound(entry, null);
        if (entry.pending) self.leavePending(entry) else self.leaveStep(entry);
        self.leaveState(entry);
        self.order.remove(&entry.links.list);
        _ = self.by_id.swapRemove(entry.id);
        const index = self.navigables.getIndex(entry.navigable).?;
        const own = &self.navigables.values()[index];
        if (own.count() == 0) {
            own.deinit(allocator);
            self.navigables.swapRemoveAt(index);
            if (self.nested.contains(entry.navigable)) self.bare.putAssumeCapacity(entry.navigable, {});
        }
        entry.deinit(allocator);
        allocator.destroy(entry);
    }

    /// `entry` has the id `id` from now on: it is another entry to the
    /// navigation API.
    pub fn setId(self: *HistoryEntries, entry: *Entry, id: u64) void {
        self.changed(entry);
        _ = self.by_id.swapRemove(entry.id);
        entry.id = id;
        self.by_id.putAssumeCapacityNoClobber(id, entry);
        self.touch(entry.navigable);
    }

    /// The listed `entry` has the step `step` from now on.
    pub fn setStep(self: *HistoryEntries, entry: *Entry, step: u32) void {
        self.changed(entry);
        self.leaveStep(entry);
        entry.step = step;
        self.joinStep(entry);
    }

    /// Room for one more document state: what `renew` needs.
    pub fn roomToRenew(self: *HistoryEntries) !void {
        try self.states.ensureUnusedCapacity(self.allocator, 1);
    }

    /// `entry` is the document state `state`'s from now on, whose document is
    /// `document`. Room for it was made (`roomToRenew`).
    pub fn renew(self: *HistoryEntries, entry: *Entry, state: u64, document: ?*anyopaque) void {
        self.changed(entry);
        if (entry.document_state != state) {
            self.leaveState(entry);
            entry.document_state = state;
            entry.document = null;
            self.joinState(entry);
        }
        self.setDocument(state, document);
    }

    /// `document` is the document of the document state `state` from now on, or
    /// it has none. A document has one document state: another that had it has
    /// none any more.
    pub fn setDocument(self: *HistoryEntries, state: u64, document: ?*anyopaque) void {
        self.version += 1;
        const of = self.states.getPtr(state) orelse return;
        const first = of.entries.first orelse return;
        if (document) |given| {
            const had = self.documents.get(given);
            // Its entries have it already.
            if (had == state) return;
            if (had) |other| self.setDocument(other, null);
        }
        if (entryOf(.state, first).document) |old| _ = self.documents.swapRemove(old);
        if (document) |given| self.documents.putAssumeCapacityNoClobber(given, state);
        var entries = self.ofState(state);
        while (entries.next()) |entry| {
            self.changed(entry);
            entry.document = document;
        }
    }

    /// Room for one more entry that is one step's alone (`bound`).
    pub fn roomToBound(self: *HistoryEntries) !void {
        try self.bounded.ensureUnusedCapacity(self.allocator, 1);
    }

    /// `entry` is its navigable's up to the step `last` alone (`Entry.until`),
    /// or with null until the navigable's next one. Room was made for a last
    /// step (`roomToBound`).
    pub fn bound(self: *HistoryEntries, entry: *Entry, last: ?u32) void {
        if (std.meta.eql(entry.until, last)) return;
        self.changed(entry);
        if (entry.until == null) {
            if (last != null) self.bounded.appendAssumeCapacity(entry);
        } else if (last == null) {
            _ = self.bounded.swapRemove(std.mem.indexOfScalar(*Entry, self.bounded.items, entry).?);
        }
        entry.until = last;
    }

    /// The pending `entry` is listed: at `step`.
    pub fn listAt(self: *HistoryEntries, entry: *Entry, step: u32) void {
        self.changed(entry);
        self.leavePending(entry);
        entry.pending = false;
        entry.pending_push = false;
        entry.step = step;
        self.joinStep(entry);
    }

    /// The pending `entry` is listed in the place of `replaced`, which is
    /// freed: at its step, for as long, and where it was in the list.
    pub fn listInPlaceOf(self: *HistoryEntries, entry: *Entry, replaced: *Entry) void {
        self.changed(entry);
        const step = replaced.step;
        const until = replaced.until;
        self.leavePending(entry);
        entry.pending = false;
        self.order.remove(&entry.links.list);
        self.order.insertAfter(&replaced.links.list, &entry.links.list);
        if (entry.document_state == replaced.document_state) {
            const of = self.states.getPtr(entry.document_state).?;
            of.entries.remove(&entry.links.state);
            of.entries.insertAfter(&replaced.links.state, &entry.links.state);
        }
        entry.step = step;
        self.joinStep(entry);
        self.remove(replaced);
        if (until) |last| self.bound(entry, last);
    }

    /// The entries of `from`, a navigable that has gone, are `to`'s from now
    /// on, and so is its nested history. `to` has pending entries, and no
    /// other. They are listed later, with no way to fail (`add`): the list that
    /// it takes has room for them too (GitHub #1297). Out of memory nothing has
    /// changed.
    pub fn handOver(self: *HistoryEntries, from: u64, to: u64) !void {
        self.version += 1;
        try self.navigables.getPtr(from).?.listed.ensureUnusedCapacity(self.allocator, self.navigables.getPtr(to).?.pending.items.len);
        var given = self.navigables.fetchSwapRemove(from).?.value;
        const own = self.navigables.getPtr(to).?;
        invariant.assert(given.pending.items.len == 0 and own.listed.items.len == 0, @src());
        for (given.listed.items) |entry| {
            self.changed(entry);
            entry.navigable = to;
        }
        self.visit(given.listed.items.len);
        std.mem.swap(std.ArrayListUnmanaged(*Entry), &own.listed, &given.listed);
        given.deinit(self.allocator);
        self.touch(to);
        if (self.nested.fetchSwapRemove(from)) |kept| {
            self.unnest(to);
            kept.value.navigable = to;
            self.nested.putAssumeCapacity(to, kept.value);
        }
    }

    fn touch(self: *HistoryEntries, navigable: u64) void {
        self.changes += 1;
        self.navigables.getPtr(navigable).?.changed = self.changes;
    }

    fn joinStep(self: *HistoryEntries, entry: *Entry) void {
        const own = self.navigables.getPtr(entry.navigable).?;
        own.listed.insertAssumeCapacity(self.upTo(own.listed.items, entry.step), entry);
        self.touch(entry.navigable);
        const upto = self.stepsUpTo(entry.step);
        const has = upto > 0 and self.steps.items[upto - 1].step == entry.step;
        if (!has) self.steps.insertAssumeCapacity(upto, .{ .step = entry.step });
        self.steps.items[if (has) upto - 1 else upto].entries.append(&entry.links.step);
    }

    fn leaveStep(self: *HistoryEntries, entry: *Entry) void {
        const own = self.navigables.getPtr(entry.navigable).?;
        // Most often its last one, or the one before.
        var index = self.upTo(own.listed.items, entry.step);
        while (own.listed.items[index - 1] != entry) index -= 1;
        _ = own.listed.orderedRemove(index - 1);
        self.touch(entry.navigable);
        const upto = self.stepsUpTo(entry.step);
        const step = &self.steps.items[upto - 1];
        step.entries.remove(&entry.links.step);
        if (step.entries.first == null) _ = self.steps.orderedRemove(upto - 1);
    }

    fn leavePending(self: *HistoryEntries, entry: *Entry) void {
        _ = self.pending.orderedRemove(std.mem.indexOfScalar(*Entry, self.pending.items, entry).?);
        if (entry.pending_push) self.pending_pushes -= 1;
        const own = self.navigables.getPtr(entry.navigable).?;
        _ = own.pending.orderedRemove(std.mem.indexOfScalar(*Entry, own.pending.items, entry).?);
        self.touch(entry.navigable);
    }

    fn joinState(self: *HistoryEntries, entry: *Entry) void {
        const slot = self.states.getOrPutAssumeCapacity(entry.document_state);
        if (!slot.found_existing) slot.value_ptr.* = .{};
        slot.value_ptr.entries.append(&entry.links.state);
        _ = self.unlisted.swapRemove(entry.document_state);
    }

    fn leaveState(self: *HistoryEntries, entry: *Entry) void {
        const state = entry.document_state;
        const of = self.states.getPtr(state).?;
        of.entries.remove(&entry.links.state);
        if (of.entries.first != null) return;
        if (entry.document) |document| _ = self.documents.swapRemove(document);
        if (of.nested.items.len > 0) {
            self.unlisted.putAssumeCapacity(state, {});
        } else self.dropState(state);
    }

    fn dropState(self: *HistoryEntries, state: u64) void {
        var gone = self.states.fetchSwapRemove(state).?.value;
        gone.nested.deinit(self.allocator);
        _ = self.unlisted.swapRemove(state);
    }

    // =========================================================================
    // Nested histories
    // =========================================================================

    /// The nested history of `navigable`, a child navigable.
    pub fn nestedOf(self: *const HistoryEntries, navigable: u64) ?*const NestedHistory {
        return self.nested.get(navigable);
    }

    /// The nested histories of the document state `state`, in the order their
    /// navigables were made. Borrowed until one of them comes or goes.
    pub fn nestedIn(self: *const HistoryEntries, state: u64) []const *NestedHistory {
        const of = self.states.getPtr(state) orelse return &.{};
        self.visit(of.nested.items.len);
        return of.nested.items;
    }

    /// `record` is one of its document state's nested histories from now on. It
    /// is its navigable's only one: one that is left of entries that went with a
    /// cleared forward history goes. Owned here; out of memory it is the
    /// caller's still.
    pub fn nest(self: *HistoryEntries, record: NestedHistory) !void {
        self.version += 1;
        const allocator = self.allocator;
        try self.nested.ensureUnusedCapacity(allocator, 1);
        try self.unlisted.ensureTotalCapacity(allocator, self.nested.count() + 1);
        try self.bare.ensureTotalCapacity(allocator, self.nested.count() + 1);
        const made = try allocator.create(NestedHistory);
        errdefer allocator.destroy(made);
        const slot = try self.states.getOrPut(allocator, record.document_state);
        if (!slot.found_existing) slot.value_ptr.* = .{};
        slot.value_ptr.nested.append(allocator, made) catch |err| {
            if (!slot.found_existing) self.dropState(record.document_state);
            return err;
        };
        made.* = record;
        self.unnest(record.navigable);
        self.nested.putAssumeCapacityNoClobber(record.navigable, made);
        if (self.states.getPtr(record.document_state).?.entries.first == null) self.unlisted.putAssumeCapacity(record.document_state, {});
        if (!self.navigables.contains(record.navigable)) self.bare.putAssumeCapacity(record.navigable, {});
    }

    /// The nested history of `navigable`, if it has one, goes. Its entries are
    /// the caller's to remove.
    pub fn unnest(self: *HistoryEntries, navigable: u64) void {
        self.version += 1;
        const record = (self.nested.fetchSwapRemove(navigable) orelse return).value;
        const state = record.document_state;
        const of = self.states.getPtr(state).?;
        _ = of.nested.orderedRemove(std.mem.indexOfScalar(*NestedHistory, of.nested.items, record).?);
        if (of.nested.items.len == 0 and of.entries.first == null) self.dropState(state);
        _ = self.bare.swapRemove(navigable);
        record.deinit(self.allocator);
        self.allocator.destroy(record);
    }

    /// The navigables whose nested histories are `state`'s, and in turn those
    /// of the document states of their entries, into `out`.
    pub fn nestedUnder(self: *HistoryEntries, state: u64, allocator: Allocator, out: *std.ArrayListUnmanaged(u64)) !void {
        out.clearRetainingCapacity();
        self.walks +%= 1;
        try self.nestedInto(state, allocator, out);
        var i: usize = 0;
        while (i < out.items.len) : (i += 1) {
            const own = self.navigables.getPtr(out.items[i]) orelse continue;
            for ([_][]const *Entry{ own.listed.items, own.pending.items }) |entries| {
                self.visit(entries.len);
                for (entries) |entry| try self.nestedInto(entry.document_state, allocator, out);
            }
        }
    }

    /// `state`'s own, once in a walk: a document's entries share its state.
    fn nestedInto(self: *HistoryEntries, state: u64, allocator: Allocator, out: *std.ArrayListUnmanaged(u64)) !void {
        const of = self.states.getPtr(state) orelse return;
        if (of.walk == self.walks) return;
        of.walk = self.walks;
        try out.ensureUnusedCapacity(allocator, of.nested.items.len);
        for (of.nested.items) |record| out.appendAssumeCapacity(record.navigable);
    }
};
