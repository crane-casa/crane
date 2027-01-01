//! crane's end in order, whoever asks for it (GitHub #1844).
//!
//! What a page keeps is not in its profile at once: localStorage is written up to five seconds after a change and a cookie up to
//! thirty, as Chrome's are, and crane writes the rest when it ends. So everything that asks crane to end leads there: a client that
//! closes its end of stdin, Browser.close, and three signals. SIGINT is Ctrl-C, SIGTERM is what an MCP client, `kill` or a service
//! manager sends, and SIGHUP comes when the terminal goes away.
//!
//! Two things cut the end short:
//! - A second signal of the same kind has its own action, which ends the process at once: the handler of each is good for one. That is
//!   the person who presses Ctrl-C twice. A signal of another kind is not one: a parent that sends SIGINT and soon SIGTERM asks for the
//!   same end.
//! - The limit, `default_limit_ms` after the end was asked for: an end that hangs says so on stderr and is over.
//!
//! The exit status tells the parent which it was: 0 when all was written, and the signal itself (128 + its number, to a shell) when
//! the end was cut short.
//!
//! Chrome does the same (chrome/browser/shutdown_signal_handlers_posix.cc: one handler for each of the three, good for one signal, and
//! a thread that reads what they write to a pipe), and 160.0.8195.19 ends with 0 after each. Firefox 162.0 ends by the signal itself,
//! at once: its cookies are in the profile by then, the last of localStorage is not. Safari has no such way to run.
//!
//! A SIGHUP that crane was started to ignore stays ignored: that is what nohup(1) asks for.

const std = @import("std");
const posix = std.posix;

/// The signals that ask for an end.
pub const signals = [_]posix.SIG{ .INT, .TERM, .HUP };

/// Far longer than a profile takes to be written, and shorter than a service manager waits.
pub const default_limit_ms: u32 = 30 * std.time.ms_per_s;

pub const Callback = struct {
    context: ?*anyopaque = null,
    run: *const fn (context: ?*anyopaque) void,
};

/// Where the handler writes: the pipe of the one OrderlyEnd there is, -1 without one.
// process-wide: a signal's handler can reach nothing else. Set by OrderlyEnd.begin and cleared by its deinit (atomic).
var heard_at: std.atomic.Value(i32) = .init(-1);
/// The first signal that asked, 0 until then.
// process-wide: written by the handler, read by the threads of the OrderlyEnd (atomic).
var first_signal: std.atomic.Value(i32) = .init(0);

/// What a byte in the pipe says.
const Said = enum(u8) {
    /// A signal came.
    signal,
    /// The end was asked for in another way: its time runs.
    begun,
    /// All of it is written.
    over,
};

fn heard(sig: posix.SIG) callconv(.c) void {
    // The thread that it interrupts may be about to read its own error.
    const error_before = std.c._errno().*;
    defer std.c._errno().* = error_before;
    _ = first_signal.cmpxchgStrong(0, @intCast(@backingInt(sig)), .acq_rel, .acquire);
    const fd = heard_at.load(.acquire);
    if (fd >= 0) say(fd, .signal);
}

/// Async-signal-safe.
fn say(fd: posix.fd_t, what: Said) void {
    _ = std.c.write(fd, &[1]u8{@backingInt(what)}, 1);
}

/// One for the process at a time, at a fixed address from `begin` to `deinit`.
pub const OrderlyEnd = struct {
    limit_ms: u32 = default_limit_ms,
    pipe: [2]posix.fd_t = .{ -1, -1 },
    /// What the signals did before; null, one that is left as it was.
    before: [signals.len]?posix.Sigaction = @splat(null),
    thread: ?std.Thread = null,
    /// Set when a signal asked, or `ask` did.
    asked: std.Io.Event = .unset,
    lock: std.Io.Mutex = .init,
    /// Under `lock`.
    callback: ?Callback = null,

    /// From here on a signal asks for the end. The first thing that a run does, so that its `deinit` is the last: the limit is for all
    /// of the end, the profile's own among it.
    pub fn begin(self: *OrderlyEnd) !void {
        if (std.c.pipe(&self.pipe) != 0) return error.NoPipe;
        errdefer for (self.pipe) |fd| {
            _ = std.c.close(fd);
        };
        self.thread = try .spawn(.{ .stack_size = 512 * 1024 }, watch, .{self});
        first_signal.store(0, .release);
        heard_at.store(self.pipe[1], .release);
        const action: posix.Sigaction = .{ .handler = .{ .handler = heard }, .mask = posix.sigemptyset(), .flags = posix.SA.RESETHAND };
        for (signals, &self.before) |sig, *before| {
            var was: posix.Sigaction = undefined;
            posix.sigaction(sig, null, &was);
            if (sig == .HUP and was.handler.handler == posix.SIG.IGN) continue;
            posix.sigaction(sig, &action, null);
            before.* = was;
        }
    }

    /// The end is over: all is written. The signals do again what they did before.
    pub fn deinit(self: *OrderlyEnd) void {
        for (signals, self.before) |sig, before| if (before) |was| posix.sigaction(sig, &was, null);
        heard_at.store(-1, .release);
        say(self.pipe[1], .over);
        self.thread.?.join();
        for (self.pipe) |fd| _ = std.c.close(fd);
    }

    /// The end is asked for in another way than by a signal, and its time runs. Any thread.
    pub fn ask(self: *OrderlyEnd) void {
        say(self.pipe[1], .begun);
        self.asked.set(io());
    }

    /// Wait until somebody asks.
    pub fn wait(self: *OrderlyEnd) void {
        self.asked.waitUncancelable(io());
    }

    /// The signal that asked; null, none did.
    pub fn signal(_: *const OrderlyEnd) ?posix.SIG {
        const number = first_signal.load(.acquire);
        return if (number == 0) null else @fromBackingInt(@intCast(number));
    }

    /// Run `callback` when a signal asks, on a thread of its own; at once, if one has. For a run whose thread does not `wait`.
    pub fn onSignal(self: *OrderlyEnd, callback: Callback) void {
        self.lock.lockUncancelable(io());
        defer self.lock.unlock(io());
        self.callback = callback;
        if (self.signal() != null) callback.run(callback.context);
    }

    /// The callback runs no more, and has returned.
    pub fn forget(self: *OrderlyEnd) void {
        self.lock.lockUncancelable(io());
        defer self.lock.unlock(io());
        self.callback = null;
    }

    fn watch(self: *OrderlyEnd) void {
        if (!self.hear(self.next(null).?)) return;
        const until = nowMs() + self.limit_ms;
        while (self.hear(self.next(until) orelse self.cutShort())) {}
    }

    /// False, the end is over.
    fn hear(self: *OrderlyEnd, said: Said) bool {
        switch (said) {
            .over => return false,
            .begun => {},
            .signal => {
                {
                    self.lock.lockUncancelable(io());
                    defer self.lock.unlock(io());
                    if (self.callback) |callback| callback.run(callback.context);
                }
                self.asked.set(io());
            },
        }
        return true;
    }

    /// The next byte in the pipe; null, none came until `until`.
    fn next(self: *OrderlyEnd, until: ?u64) ?Said {
        while (true) {
            const left: i32 = if (until) |at| @intCast(at -| nowMs()) else -1;
            var fds = [1]posix.pollfd{.{ .fd = self.pipe[0], .events = posix.POLL.IN, .revents = 0 }};
            const ready = std.c.poll(&fds, 1, left);
            if (ready == 0) return null;
            var byte: [1]u8 = undefined;
            if (ready > 0 and std.c.read(self.pipe[0], &byte, 1) == 1) return @fromBackingInt(byte[0]);
        }
    }

    fn cutShort(self: *OrderlyEnd) noreturn {
        var buffer: [160]u8 = undefined;
        const text = std.fmt.bufPrint(&buffer, "crane: its end took longer than {d} s and is cut short: what its pages kept last may be lost\n", .{self.limit_ms / std.time.ms_per_s}) catch "crane: its end is cut short\n";
        // A parent that reads no more of a full pipe would hold the write, and with it the end.
        var fds = [1]posix.pollfd{.{ .fd = 2, .events = posix.POLL.OUT, .revents = 0 }};
        if (std.c.poll(&fds, 1, 0) > 0) _ = std.c.write(2, text.ptr, text.len);
        self.endBySignal();
    }

    /// The process ends by the signal that asked, as if nobody had heard it.
    pub fn endBySignal(self: *const OrderlyEnd) noreturn {
        const sig = self.signal() orelse std.c._exit(1);
        const default: posix.Sigaction = .{ .handler = .{ .handler = posix.SIG.DFL }, .mask = posix.sigemptyset(), .flags = 0 };
        posix.sigaction(sig, &default, null);
        _ = std.c.raise(sig);
        std.c._exit(128 + @as(u8, @intCast(@backingInt(sig))));
    }
};

/// CLOCK_MONOTONIC in milliseconds.
fn nowMs() u64 {
    var now: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &now);
    return @as(u64, @intCast(now.sec)) * std.time.ms_per_s + @as(u64, @intCast(now.nsec)) / std.time.ns_per_ms;
}

/// For the futexes of `lock` and `asked`.
fn io() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}
