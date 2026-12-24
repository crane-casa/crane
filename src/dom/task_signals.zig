//! Prioritized Task Scheduling 3.3, "The TaskSignal interface": the steps on a TaskSignal that no IDL member has. TaskController's
//! constructor makes one and its setPriority() changes one's priority, and Scheduler's tasks follow a signal's priority; the state is
//! TaskSignal's, which installs the steps once, at process start (process_start.zig).
//!
//! Spec: https://wicg.github.io/scheduling-apis/#sec-task-signal
//!
//! lint-impls: hook for TaskSignal

const Hook = @import("hook.zig").Hook;
const runtime = @import("runtime");
const Priority = @import("enums").TaskPriority;

/// A priority change algorithm of a signal's ("add a priority change algorithm"), a field of whatever keeps it, where it stands.
///
/// The specification has a queue of tasks for each signal and one algorithm a queue; here each waiting task has one
/// (runtime.ScheduledTasks is ordered by priority, whichever signal a task has).
pub const Follower = struct {
    /// The signal's priority is `priority` from here. Runs no script, and takes none off the signal.
    changed: *const fn (self: *Follower, priority: Priority) void,
    /// Its place among the signal's; the signal's to write.
    place: u32 = none,

    pub const none = @import("std").math.maxInt(u32);

    pub fn follows(self: *const Follower) bool {
        return self.place != none;
    }
};

pub const Implementation = struct {
    /// A TaskController's new signal: of `priority`, and no other signal's dependent.
    make: *const fn (ctx: runtime.Context, priority: Priority) anyerror!*runtime.Instance,
    /// `signal`'s priority, and whether it can change ("has fixed priority" 3.3).
    priority: *const fn (signal: *runtime.Instance) Priority,
    has_fixed_priority: *const fn (signal: *runtime.Instance) bool,
    follow: *const fn (signal: *runtime.Instance, follower: *Follower) error{OutOfMemory}!void,
    unfollow: *const fn (signal: *runtime.Instance, follower: *Follower) void,
    /// "Signal priority change" on `signal`, which its caller keeps to the end: it fires an event.
    change: *const fn (signal: *runtime.Instance, priority: Priority) anyerror!void,
};

// process-wide: a hook table TaskSignal's installHooks writes once at process start, the same for every Browser
var implementation: Hook(?Implementation) = .init(null);

pub fn install(impl: Implementation) void {
    implementation.install(impl);
}

pub fn make(ctx: runtime.Context, first: Priority) !*runtime.Instance {
    const impl = implementation.get() orelse return error.NotSupported;
    return impl.make(ctx, first);
}

pub fn change(signal: *runtime.Instance, to: Priority) !void {
    const impl = implementation.get() orelse return error.NotSupported;
    return impl.change(signal, to);
}

pub fn priority(signal: *runtime.Instance) Priority {
    const impl = implementation.get() orelse return ._user_visible_;
    return impl.priority(signal);
}

/// Whether `signal`'s priority never changes ("has fixed priority").
pub fn hasFixedPriority(signal: *runtime.Instance) bool {
    const impl = implementation.get() orelse return true;
    return impl.has_fixed_priority(signal);
}

/// `follower` hears of `signal`'s priority changes until `unfollow`. `signal` stays meanwhile: its caller keeps it.
pub fn follow(signal: *runtime.Instance, follower: *Follower) error{OutOfMemory}!void {
    const impl = implementation.get() orelse return;
    return impl.follow(signal, follower);
}

pub fn unfollow(signal: *runtime.Instance, follower: *Follower) void {
    const impl = implementation.get() orelse return;
    impl.unfollow(signal, follower);
}
