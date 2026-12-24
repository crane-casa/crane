//! What a task of the page's own scheduler hands on to the jobs that come of it: the "scheduling state" of Prioritized Task Scheduling
//! (2.3, 4.1.2), which is the signal that aborts the task and the priority it has. A `scheduler.yield()` goes by it, however many promises
//! after the callback it is called.
//!
//! The engine carries it from job to job (engine.setContinuationState), as two values: the abort source, or undefined; and the priority
//! source, which is a priority, by its place in the enumeration, or undefined where the abort source is that too. Whose it is needs no
//! third: the specification keeps a state for a scheduler, a realm has one scheduler, and the engine keeps a state for a realm.
//!
//! A state is set for the steps of one task, by a `Scope`: Scheduler's around the callback of a task it was given, and Window's around an
//! idle callback, whose task is of the background (4.2.1). Between two tasks there is none, which both event loops look after in Debug
//! builds (`endOfTask`).

const builtin = @import("builtin");
const runtime = @import("runtime");
const engine = @import("engine");
const invariant = @import("invariant");
const Priority = @import("enums").TaskPriority;

/// "Set the current scheduling state for scheduler to state", for the steps that run until `leave`: the one way in which a state comes to
/// be current for more than a job.
pub const Scope = struct {
    /// Whose scheduler's. Null: the steps have no state.
    realm: ?runtime.Context = null,

    /// For a task that hands nothing on: one that has what a `yield()` finds without a state.
    pub const none: Scope = .{};

    /// `priority` null: `abort_source`'s, a TaskSignal, whatever becomes of it. Without memory for a state there is none, and a `yield()`
    /// finds what it does in a task that nobody scheduled.
    pub fn enter(realm: runtime.Context, abort_source: ?*runtime.Instance, priority: ?Priority) Scope {
        engine.setContinuationState(realm, &.{
            if (abort_source) |signal| .{ .instance = signal } else .undefined,
            if (priority) |fixed| .{ .number = @floatFromInt(@backingInt(fixed)) } else .undefined,
        }) catch return .none;
        return .{ .realm = realm };
    }

    /// "Set eventLoop's current continuation state to null", however the steps ended: after a callback that threw, and in an agent whose
    /// script is terminated, it is this one write all the same.
    pub fn leave(self: Scope) void {
        engine.setContinuationState(self.realm orelse return, &.{}) catch |err| invariant.unexpected(err, @src());
    }
};

/// A task of `agent`'s is over, and its microtasks: nothing that it handed on is the next one's.
pub inline fn endOfTask(agent: *engine.Agent) void {
    if (builtin.mode == .debug) invariant.assert(!engine.hasContinuationState(agent), @src());
}

/// "Get the current scheduling state" for the scheduler of `realm`, with what the specification's `yield()` takes where there is none.
pub const Inherited = struct {
    /// `abort_source`'s value, held while this stands: the state may be all that has it.
    held: ?engine.Owned = null,
    abort_source: ?*runtime.Instance = null,
    priority: Priority = ._user_visible_,
    /// The priority source is `abort_source`.
    follows: bool = false,

    pub fn of(realm: runtime.Context) Inherited {
        var self: Inherited = .{};
        if (engine.continuationStateValue(realm, 0)) |value| {
            if (engine.convertToPlatformObject(realm, value.borrow())) |signal| {
                self.held = value;
                self.abort_source = signal;
            } else value.release();
        }
        const priority = engine.continuationStateValue(realm, 1) orelse {
            self.follows = self.abort_source != null;
            return self;
        };
        defer priority.release();
        if (priority.borrow().asNumber()) |place| self.priority = @fromBackingInt(@intFromFloat(place));
        return self;
    }

    pub fn deinit(self: Inherited) void {
        if (self.held) |value| value.release();
    }
};
