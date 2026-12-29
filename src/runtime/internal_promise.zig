//! A promise of a specification's own, which script can never reach.
//!
//! Some algorithms are written with promises that only their own steps ever
//! see: Streams 6.4's [[backpressureChangePromise]], the result of reacting to
//! it, the startPromise of a TransformStream. Script can tell one thing of
//! such a promise - how many microtasks pass before the steps that react to it
//! run, and which of script's own run between them. So Crane keeps it as this:
//! a field of the object whose slot (or whose algorithm's variable) the
//! specification names, with the reactions waiting on it in a list. Settling it
//! queues one realm microtask per reaction (engine.queueRealmMicrotask), in the
//! order they were made and in the one queue of script's promise jobs - where
//! ECMAScript's TriggerPromiseReactions queues their jobs. No JavaScript object
//! is made, and nothing is rooted while a reaction waits.
//!
//! WHAT IT IS NOT. It is never a JSValue. A promise script can get hold of - a
//! reader's `closed`, a write()'s result, cancel()'s - is the engine's
//! (engine.createPromise), and one of these is never handed out as one.
//!
//! DEVIATION (docs/deviations.md, [ruling str652-29]). Reacting to a promise
//! never calls a page's `then` (WebIDL "react" is PerformPromiseThen), but
//! resolving one promise with another does: ECMA-262 27.2.1.3.2 "Promise Resolve
//! Functions" step 9 reads `then` of the inner promise, and the job of 27.2.2.2
//! NewPromiseResolveThenableJob calls it. The specification does so to promises
//! no page ever gets - Streams 6.4.3 step 3.3 returns the result of reacting to
//! [[backpressureChangePromise]] with steps that themselves return a promise,
//! and "a promise resolved with startResult" is one resolved with startPromise -
//! so a page that replaced Promise.prototype.then sees calls for them. Here it
//! sees none, as in Safari (private @then); Chrome shows it one for a write that
//! waited for room, Firefox by its code both. The turns are the specification's.
//!
//! WHO KEEPS WHAT. While a reaction waits here it keeps nothing: the promise and the
//! reacting object are expected to reach each other by traced edges, as
//! Blink's do by its members' Trace, so that a wait nobody can end is collected
//! with its objects. From the moment it is settled until its steps end, the
//! reaction holds the object they run on (ObjectHold). A reaction that never
//! runs - its promise's owner freed, its realm ended, its object collected -
//! ends in `dropped`. Exactly one of its three steps runs, once. One that waits
//! for an engine promise instead (`follow`) is kept by that promise, and keeps
//! its object by a link (engine.reactToPromiseFor).
//!
//! [[PromiseIsHandled]] has no counterpart: whoever makes one of these reacts
//! to it before control returns to script, so it is always handled and never
//! an `unhandledrejection`.
//!
//! The agent's thread only, as every engine object. This module keeps no state
//! of its own.

const engine = @import("engine");
const Context = @import("context.zig").Context;
const Instance = @import("instance.zig").Instance;
const JSValue = @import("js_value.zig").JSValue;
const ObjectHold = @import("object_hold.zig").ObjectHold;
const SlabAllocator = @import("slab_allocator.zig").SlabAllocator;
const lifetime = @import("lifetime.zig");
const invariant = @import("invariant");

pub const InternalPromise = struct {
    /// The object this is a slot of. It outlives this.
    owner: *Instance,
    state: State = .pending,
    /// Jobs queued to react to this (`reactInJob`), not run yet.
    jobs: u8 = 0,
    /// The waiting reactions, in the order they were made.
    first: ?*Reaction = null,
    last: ?*Reaction = null,
    /// Rejected: the reason, OWNED, for a reaction still to come. Following:
    /// the engine promise, OWNED until the jobs queued so far have reacted.
    result: ?engine.Owned = null,

    pub const State = enum(u8) {
        pending,
        /// With undefined, the only value these are ever fulfilled with.
        fulfilled,
        rejected,
        /// Resolved with an engine promise (`follow`).
        following,
    };

    pub fn init(owner: *Instance) InternalPromise {
        return .{ .owner = owner };
    }

    /// The owner's end: the reactions still waiting are dropped.
    pub fn deinit(self: *InternalPromise) void {
        self.releaseResult();
        self.dropWaiting();
    }

    /// Whether `deinit` has nothing to do: no steps wait, and it keeps no result.
    pub fn holdsNothing(self: *const InternalPromise) bool {
        return self.first == null and self.result == null;
    }

    /// "Set the slot to a new promise": this one again, pending. What waited
    /// on the promise it was has been settled, or is dropped.
    pub fn renew(self: *InternalPromise) void {
        // A job still to run is to react to the promise it was queued for.
        invariant.assert(self.jobs == 0, @src());
        self.deinit();
        self.* = .{ .owner = self.owner };
    }

    /// ECMAScript FulfillPromise, with undefined. A promise already resolved
    /// stays as it is.
    pub fn fulfill(self: *InternalPromise) void {
        if (self.state != .pending) return;
        self.state = .fulfilled;
        var next = self.takeWaiting();
        while (next) |reaction| {
            next = reaction.next;
            reaction.queue(null);
        }
    }

    /// ECMAScript RejectPromise. `reason` BORROWED.
    pub fn reject(self: *InternalPromise, reason: JSValue) void {
        if (self.state != .pending) return;
        // With nobody waiting yet the reason stays for who comes later.
        if (self.first == null) self.result = engine.retainValue(self.owner.ctx, reason) catch null;
        self.rejectWaiting(reason);
    }

    /// `reject`, for an owner that keeps the reason itself, traced from it
    /// where this would root it: a slot that stays rejected as long as its
    /// object lives. It gives the reason to who comes later
    /// (`reactRejected`). `reason` BORROWED.
    pub fn rejectWaiting(self: *InternalPromise, reason: JSValue) void {
        if (self.state != .pending) return;
        self.state = .rejected;
        var next = self.takeWaiting();
        while (next) |reaction| {
            next = reaction.next;
            reaction.queue(.{ .reason = reason });
        }
    }

    /// `react`, to a promise rejected with `reason` (BORROWED), which its
    /// owner kept (`rejectWaiting`).
    pub fn reactRejected(self: *InternalPromise, reaction: *Reaction, reason: JSValue) void {
        invariant.assert(self.state == .rejected, @src());
        reaction.queue(.{ .reason = reason });
    }

    /// Resolved with `promise` (OWNED), an engine promise only its maker has:
    /// what reacts to this reacts to `promise`, in the turns it would take
    /// were this one that promise. For a slot resolved with an object of
    /// script's - what a transformer's start() returned - whose own `then`
    /// needs the engine's resolving functions. The promise is held until the
    /// jobs queued so far have reacted to it, and no longer: one that never
    /// settles is script's to keep.
    pub fn follow(self: *InternalPromise, promise: engine.Owned) void {
        if (self.state != .pending) return promise.release();
        self.state = .following;
        self.result = promise;
        var next = self.takeWaiting();
        while (next) |reaction| {
            next = reaction.next;
            reaction.followEngine(promise.borrow());
        }
        if (self.jobs == 0) self.releaseResult();
    }

    /// ECMAScript PerformPromiseThen: `reaction`'s steps run in the microtask
    /// after this settles - queued now if it has.
    pub fn react(self: *InternalPromise, reaction: *Reaction) void {
        switch (self.state) {
            .pending => {
                reaction.next = null;
                if (self.last) |last| last.next = reaction else self.first = reaction;
                self.last = reaction;
            },
            .fulfilled => reaction.queue(null),
            .rejected => reaction.queue(.{ .reason = if (self.result) |kept| kept.borrow() else .undefined }),
            .following => if (self.result) |promise| reaction.followEngine(promise.borrow()) else reaction.steps.dropped(reaction),
        }
    }

    /// `react`, from a job of its own: what resolving another promise with this
    /// one queues (ECMA-262 27.2.2.2 NewPromiseResolveThenableJob, whose `then`
    /// is this promise's). `reaction`'s steps are to settle that other promise.
    /// The owner is held until the job has run. On an error no job is queued,
    /// none of the steps runs, and `reaction` stays the caller's.
    pub fn reactInJob(self: *InternalPromise, reaction: *Reaction) engine.Error!void {
        try reaction.queueHolding(self.owner, null);
        reaction.job = self;
        self.jobs += 1;
    }

    /// `reaction` waits no more: who made it has nothing left for its steps to
    /// do. None of them runs, and its memory is the caller's again. False when
    /// it is not waiting here - it is queued, or has run.
    pub fn stopWaiting(self: *InternalPromise, reaction: *Reaction) bool {
        var previous: ?*Reaction = null;
        var next = self.first;
        while (next) |waiting| : (next = waiting.next) {
            if (waiting == reaction) {
                if (previous) |before| before.next = waiting.next else self.first = waiting.next;
                if (self.last == waiting) self.last = previous;
                return true;
            }
            previous = waiting;
        }
        return false;
    }

    /// The reactions waiting, taken off: a singly linked list by `next`.
    fn takeWaiting(self: *InternalPromise) ?*Reaction {
        const first = self.first;
        self.first = null;
        self.last = null;
        return first;
    }

    fn dropWaiting(self: *InternalPromise) void {
        var next = self.takeWaiting();
        while (next) |reaction| {
            next = reaction.next;
            reaction.steps.dropped(reaction);
        }
    }

    fn releaseResult(self: *InternalPromise) void {
        const kept = self.result orelse return;
        self.result = null;
        kept.release();
    }

    fn jobRan(self: *InternalPromise) void {
        self.jobs -= 1;
        if (self.jobs == 0 and self.state == .following) self.releaseResult();
    }

    /// Steps that react to an internal promise, in memory of whoever reacts:
    /// it must stay where it is until one of the steps runs, and is the
    /// steps' own again from then - to free, or to react with anew.
    ///
    /// It waits in the promise's list, so it may be a part of the promise's
    /// owner, or memory of its own that `dropped` frees - never a part of
    /// another object, which the collector may free first.
    pub const Reaction = struct {
        steps: *const Steps,
        /// The object the steps run on.
        object: *Instance,
        generation: u64,
        /// The realm the reaction is made in, whose microtask it is.
        realm: Context,
        next: ?*Reaction = null,
        /// The promise a queued job is to react to (`reactInJob`).
        job: ?*InternalPromise = null,
        /// While queued: what the microtask keeps, and the reason it carries.
        hold: ?ObjectHold = null,
        reason: ?engine.Owned = null,
        rejected: bool = false,

        /// Exactly one of the three runs, once.
        pub const Steps = struct {
            fulfilled: *const fn (reaction: *Reaction) void,
            /// `reason` BORROWED for the call.
            rejected: *const fn (reaction: *Reaction, reason: JSValue) void,
            /// The reaction ends without running. Runs no script, and may run
            /// while the objects it was made for are being torn down: it lets
            /// go of memory, no more.
            dropped: *const fn (reaction: *Reaction) void,
        };

        const Rejection = struct { reason: JSValue };

        pub fn init(realm: Context, object: *Instance, steps: *const Steps) Reaction {
            return .{ .steps = steps, .object = object, .generation = SlabAllocator.generationOf(object), .realm = realm };
        }

        /// The steps wait for something that is no slot of an object's, and that has settled now: with `reason` (BORROWED) where it was rejected.
        pub fn settled(self: *Reaction, reason: ?JSValue) void {
            self.queue(if (reason) |r| .{ .reason = r } else null);
        }

        /// The microtask of a settled promise's reaction.
        fn queue(self: *Reaction, rejection: ?Rejection) void {
            // The object went while the reaction waited: its steps have
            // nothing to run on.
            if (SlabAllocator.generationOf(self.object) != self.generation) return self.steps.dropped(self);
            // On an error the realm's end began, or memory ran out: nothing
            // of the realm's runs later either.
            self.queueHolding(self.object, rejection) catch self.steps.dropped(self);
        }

        fn queueHolding(self: *Reaction, held: *Instance, rejection: ?Rejection) engine.Error!void {
            const hold = try ObjectHold.take(held);
            errdefer hold.give();
            const reason: ?engine.Owned = if (rejection) |r| try engine.retainValue(self.realm, r.reason) else null;
            errdefer if (reason) |r| r.release();
            try engine.queueRealmMicrotask(self.realm, &microtask, self);
            self.next = null;
            self.rejected = rejection != null;
            self.hold = hold;
            self.reason = reason;
        }

        /// What was queued ends without its steps.
        fn end(self: *Reaction) void {
            const hold = self.hold;
            if (self.job) |promise| {
                self.job = null;
                if (hold.?.alive()) promise.jobRan();
            }
            const reason = self.reason;
            self.hold = null;
            self.reason = null;
            if (reason) |r| r.release();
            self.steps.dropped(self);
            if (hold) |h| h.give();
        }

        const microtask: engine.PromiseReactionSteps = .{ .fulfilled = run, .dropped = droppedByRealm };

        fn droppedByRealm(data: ?*anyopaque) void {
            const self: *Reaction = @ptrCast(@alignCast(data.?));
            self.end();
        }

        fn run(data: ?*anyopaque, _: JSValue) void {
            const self: *Reaction = @ptrCast(@alignCast(data.?));
            const hold = self.hold.?;
            if (!hold.alive()) return self.end();
            // The steps may free this, or react with it again: what the
            // microtask holds is its own from here.
            self.hold = null;
            defer hold.give();
            if (self.job) |promise| {
                self.job = null;
                promise.react(self);
                return promise.jobRan();
            }
            if (!self.rejected) return self.steps.fulfilled(self);
            const reason = self.reason;
            self.reason = null;
            defer if (reason) |r| r.release();
            self.steps.rejected(self, if (reason) |r| r.borrow() else .undefined);
        }

        /// React to an engine promise (`follow`; a slot script has read).
        /// Script may settle it, and until it does nothing else may reach the
        /// object: the promise keeps it, and nothing roots it, so a promise
        /// nobody can settle any more takes the object along.
        pub fn followEngine(self: *Reaction, promise: JSValue) void {
            if (SlabAllocator.generationOf(self.object) != self.generation) return self.steps.dropped(self);
            self.next = null;
            self.rejected = false;
            engine.reactToPromiseFor(self.realm, promise, &following, self, lifetime.rootOf(self.object)) catch return self.end();
        }

        const following: engine.PromiseReactionSteps = .{ .fulfilled = runFulfilled, .rejected = runRejected, .dropped = droppedByRealm };

        fn runFulfilled(data: ?*anyopaque, _: JSValue) void {
            const self: *Reaction = @ptrCast(@alignCast(data.?));
            self.steps.fulfilled(self);
        }

        fn runRejected(data: ?*anyopaque, reason: JSValue) void {
            const self: *Reaction = @ptrCast(@alignCast(data.?));
            self.steps.rejected(self, reason);
        }
    };
};
