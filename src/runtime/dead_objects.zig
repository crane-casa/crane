//! The storage of a realm's dead objects that are no nodes, for its next ones of their interfaces (GitHub #650).
//!
//! A page that handles a message makes an event for it, and drops it; one that measures makes an observer, and drops it. An object like
//! that holds nothing when it dies (VTable.ends_plainly), and still the heap was given its two blocks and asked for two like
//! them, 365 of an Event's 3,600 instructions. Here they stay with the realm that made the object, and its next object of
//! the interface is written into a pair of them. The pairs are a `DeadObjectStorage`'s, as a document's elements are a `DeadStorage`'s
//! (dom.prepared_elements), with all dead_storage.zig says of them: freed to anyone who still names one, never issued while it is one of
//! the newest, never as an object of another interface or another realm.
//!
//! WHICH INTERFACES. The ones `interfaces` names; `VTable.keeps_storage` is the place there. One whose objects may have
//! something to end does not compile (`placeOf`). An interface is there when an object of it that is made and dropped takes fewer
//! instructions AND fewer cycles for it, counted in one program that can give the heap everything too (in a timer's callback, where most
//! of a page's script runs; Linux, a shared host): an event 2,580 and 889 where the heap's way took 2,900 and 979, a tree walker 2,113
//! and 602 for 2,401 and 607, a node iterator 2,264 and 557 for 2,569 and 678, a range 2,264 and 591 for 2,570 and 675, the list of a
//! small search 2,733 and 804 for 3,035 and 906, an XPathResult 4,862 and 1,425 for 5,177 and 1,624, a collection of a new element
//! 4,359 and 1,528 for 4,703 and 1,634 (GitHub #939, #945, #973). Both have to be counted: before the storage went one run after
//! another (dead_storage.zig "ONE AFTER ANOTHER") a walker had 250 instructions fewer than with the heap and took 730 cycles for 628,
//! an iterator 1,140 for 717.
//!
//! WHEN. An agent's safe point that ends what a collection found dead leaves with a realm as many of an interface as the realm
//! wants (`Agent.storageFor`, `Agent.close`; dead_storage.zig "HOW MANY WAIT"); they go back to the heap at the first such one
//! after the page made many other objects and the realm none of these, whether another of them died or not. A page that drops no
//! object of these interfaces any more has no such safe point: there they go after the next collection of any kind
//! (`Agent.collectionOver`). All of them go when the realm leaves its agent (`destroy`), when the agent's event loop has nothing to
//! do and at a critical memory notice (`Agent.letGo`). A realm that never drops one has none of this.
//!
//! On the agent's thread, outside its collector.

const std = @import("std");
const invariant = @import("invariant");
const Context = @import("context.zig").Context;
const DeadObjectStorage = @import("dead_storage.zig").DeadObjectStorage;
const Instance = @import("instance.zig").Instance;
const VTable = @import("instance.zig").VTable;

/// The interfaces whose dead objects leave their storage with their realm.
pub const interfaces = [_][]const u8{
    "Event",           "CustomEvent",  "MutationObserver", "ResizeObserver", "URL",
    "AbortController", "AbortSignal",  "Headers",          "Response",       "NodeList",
    "HTMLCollection",  "TreeWalker",   "NodeIterator",     "Range",          "XPathResult",
    "MouseEvent",      "PointerEvent", "MutationRecord",   "MessageChannel", "MessagePort",
} ++ small;

/// What a page makes to ask something once, and the events that it makes itself: each one's row takes 4 to 12 percent fewer
/// instructions than with the heap in the storage's place, and up to 14 percent fewer cycles.
const small = [_][]const u8{
    "EventTarget",   "TextDecoder",       "FormData",     "FileReader",          "DataTransfer",              "StaticRange",
    "DOMMatrix",     "DOMMatrixReadOnly", "Path2D",       "PerformanceObserver", "ByteLengthQueuingStrategy", "CountQueuingStrategy",
    "UIEvent",       "FocusEvent",        "WheelEvent",   "KeyboardEvent",       "InputEvent",                "CompositionEvent",
    "ProgressEvent", "URLSearchParams",   "DOMException",
};

/// `VTable.keeps_storage` of the interface `name`, whose generated State is `State`: its place in `interfaces`, from 1 on; 0
/// for one that is not there.
pub fn placeOf(comptime name: []const u8, comptime State: type) u8 {
    comptime {
        for (interfaces, 1..) |kept, place| {
            if (!std.mem.eql(u8, kept, name)) continue;
            if (@import("plain_end_of.zig").endsPlainlyOf(State) == null) @compileError(name ++ " is in dead_objects.interfaces, and a level of its State does not say that its objects can end with nothing to do (plain_end_of.zig)");
            return place;
        }
        return 0;
    }
}

/// The interfaces whose objects are their wrapper's alone (`VTable.lone`; GitHub #973). Script has one through its wrapper or not at
/// all, whatever native code knows of it: a document knows its iterators and ranges, for the steps of a removal, and hands none to
/// script. Not here are those that something keeps weakly and would hand out again, or asks whether their wrapper is gone, which their
/// slot has to say from the collection on: a live collection (its document, dom.live_collections), an observer (the nodes it watches), a
/// signal (those that depend on it), a FormData (the control whose value it is), a record or an entry (the delivery that hands it over,
/// dom.callback_sequences). A Debug build fails where one of these is asked. A list that a search found is its wrapper's alone too, where
/// other lists are not: the list says it itself (the engine adapter's `StateBlock.outside`).
///
/// What it saves is two lines of memory and 50 instructions for each that a page drops (an XPathResult 4,290 to 4,235, a URL 3,237 to
/// 3,188, the list of a small search 2,316 to 2,264, a controller 1,959 and 787 cycles to 1,915 and 732, linux): the collection writes
/// in the engine's record of the wrapper alone.
pub const lone = [_][]const u8{
    "Event",           "CustomEvent",      "MouseEvent",    "PointerEvent", "UIEvent",    "FocusEvent",   "WheelEvent", "KeyboardEvent",
    "InputEvent",      "CompositionEvent", "ProgressEvent", "URL",          "TreeWalker", "NodeIterator", "Range",      "XPathResult",
    "AbortController", "MessageChannel",
};

pub fn isLone(comptime name: []const u8) bool {
    comptime {
        for (lone) |one| if (std.mem.eql(u8, one, name)) return true;
        return false;
    }
}

/// A realm's: made at the first death of an object of one of the interfaces, and gone with the realm.
pub const DeadObjects = struct {
    agent: *Agent,
    allocator: std.mem.Allocator,
    /// BORROWED: its `dead_objects` is this one until `destroy`.
    realm: Context,
    /// The agent's next realm that has one.
    next: ?*DeadObjects,
    /// OWNED. By the interface's place, less one: made at the first death of an object of it.
    kinds: [interfaces.len]?*Kind = @splat(null),

    const Kind = struct {
        storage: DeadObjectStorage,
        /// The collection whose dead left their storage here last.
        collection: u32,
        /// `storage` takes them now, and this is on the agent's list.
        open: bool = false,
        next_open: ?*Kind = null,
    };

    /// Storage an object of the interface whose vtable is `vtable` is made in, as SlabAllocator.allocWithState answers it.
    /// Null when there is none. The interface is one of `interfaces`.
    pub inline fn take(self: *DeadObjects, vtable: *const VTable, comptime State: type) ?*Instance {
        const kind = self.kinds[vtable.keeps_storage - 1] orelse return null;
        return kind.storage.take(State);
    }

    /// The realm leaves its agent, or ends: the storage goes back to the heap, and it keeps none from here.
    pub fn destroy(self: *DeadObjects) void {
        const agent = self.agent;
        // A finalizer may end a realm while others of the same collection still wait.
        agent.close();
        var link = &agent.first;
        while (link.*) |objects| : (link = &objects.next) if (objects == self) {
            link.* = self.next;
            break;
        };
        for (self.kinds) |made| if (made) |kind| {
            kind.storage.letGo();
            self.allocator.destroy(kind);
        };
        self.realm.dead_objects = null;
        self.allocator.destroy(self);
    }

    /// An agent's: a field of its queue (runtime.gc.DeferredTeardown), used on its thread.
    pub const Agent = struct {
        /// Its realms', linked by `next`. BORROWED: each is its realm's cache's.
        first: ?*DeadObjects = null,
        /// The kinds that take storage now, linked by `next_open`.
        opened: ?*Kind = null,
        /// The storages that hold any, or whose realm made an object since the last safe point.
        busy: DeadObjectStorage.Busy = .{},
        /// The collection whose dead the last safe point ended.
        collection: u32 = 0,
        /// The collection that `collectionOver` was last told of.
        over: u32 = 0,
        /// What the engine keeps for the realms' next objects beside their storage, which goes with it (`letGo`). BORROWED: it stands
        /// as long as this does, or is taken away.
        beside: ?struct { of: *anyopaque, letGo: *const fn (of: *anyopaque) void } = null,

        /// Where a dead object of `realm`, of the interface whose vtable is `vtable`, leaves its storage at the safe point that
        /// ends what `collection` found dead, `waiting` objects at most; null for the heap. It takes some until `close`.
        /// `realm` is attached and in its agent's map: its end, which gives all of this back (`destroy`), is still to come.
        pub fn storageFor(self: *Agent, allocator: std.mem.Allocator, realm: Context, vtable: *const VTable, collection: u32, waiting: usize) ?*DeadObjectStorage {
            if (vtable.keeps_storage == 0) return null;
            if (collection != self.collection) {
                self.collection = collection;
                self.busy.newPeriod();
            }
            const objects = realm.dead_objects orelse self.create(allocator, realm) orelse return null;
            const place = vtable.keeps_storage - 1;
            const kind = objects.kinds[place] orelse {
                // How many the realm made of it nobody counted: the next collection's stay.
                const slab = &(realm.browserScope() orelse return null).slab;
                const made = allocator.create(Kind) catch return null;
                made.* = .{ .storage = .init(allocator, slab, vtable), .collection = collection };
                made.storage.busy = &self.busy;
                objects.kinds[place] = made;
                return null;
            };
            if (!kind.open) {
                if (kind.collection == collection) kind.storage.openMore() else kind.storage.openNew(waiting);
                kind.open = true;
                kind.next_open = self.opened;
                self.opened = kind;
            } else if (kind.collection != collection) kind.storage.openNew(waiting);
            kind.collection = collection;
            return &kind.storage;
        }

        fn create(self: *Agent, allocator: std.mem.Allocator, realm: Context) ?*DeadObjects {
            const objects = allocator.create(DeadObjects) catch return null;
            objects.* = .{ .agent = self, .allocator = allocator, .realm = realm, .next = self.first };
            self.first = objects;
            realm.dead_objects = objects;
            return objects;
        }

        /// The objects of a slice of the safe point are ended: what they left may be taken, all but the newest.
        pub fn close(self: *Agent) void {
            while (self.opened) |kind| {
                self.opened = kind.next_open;
                kind.next_open = null;
                kind.open = false;
                kind.storage.close();
            }
        }

        /// The agent's safe point after `collection`, a short one or a full one, once a collection, when the end of what that
        /// found dead has begun. What waits goes back to the heap when neither it nor another one since the last such safe point
        /// found a dead object of these interfaces. That one's own may have ended after it, a slice at a time: they are none.
        ///
        /// A page made and dropped 150,000 events in a round, and measured or drew after it: 10 MB of the heap waited for the next
        /// dead event until the page came to rest.
        pub fn collectionOver(self: *Agent, collection: u32) void {
            const found_some = @as(i32, @bitCast(self.collection -% self.over)) > 0;
            self.over = collection;
            if (!found_some) self.busy.giveBack();
        }

        /// Every realm's storage goes back to the heap: the event loop has nothing to do, or the system is short of memory.
        pub fn letGo(self: *Agent) void {
            invariant.assert(self.opened == null, @src());
            self.busy.letGo();
            if (self.beside) |more| more.letGo(more.of);
        }

        /// How many dead objects' storage waits, for tests and reports.
        pub fn resting(self: *const Agent) usize {
            var count: usize = 0;
            var at = self.first;
            while (at) |objects| : (at = objects.next) {
                for (objects.kinds) |made| if (made) |kind| {
                    count += kind.storage.waiting();
                };
            }
            return count;
        }
    };
};

// Tests: tests/html/node650_reused_objects_test.zig; the storage's own, tests/runtime/node650_dead_storage_test.zig.
