//! A loopback TCP listener for test fixtures, whose accept loop stops
//! without a race (module `loopback_listener`, imported by every test
//! directory's root; build.zig addTestRoot).
//!
//! The fixtures' common shape set a stop flag, closed the listener "to
//! unblock accept()", and joined the thread in accept(). That raced the
//! thread: an accept() begun after the close gets EBADF, which Zig's
//! Io.Threaded treats as a programmer bug (errnoBug) and panics on in Debug,
//! and the closed descriptor's number may already belong to another file -
//! tests-fetch "TestServer - WebSocket URL" panicked that way in lane
//! tstate1's gates (2026-11-02). Here `stop` wakes the thread from accept()
//! with a connection of its own, the owner joins the thread, and only then
//! does `close` close the listener: no thread can be in accept() on a closed
//! descriptor.
//!
//! The wake-up connection leaves no TIME_WAIT behind - accept() resets it
//! (SO_LINGER 0), or the listener's close does if no thread took it, and its
//! own end is closed only after that - so stopping many listeners does not
//! use up the host's ephemeral ports: a first version that closed its end at
//! once ran a stress test of 3,000 stops into EADDRNOTAVAIL within seconds
//! when four copies ran together (lane fixes1).
//!
//! A client connecting as the listener closes may get no answer at all on
//! Linux: when its final ACK meets the close, the kernel drops the ACK
//! without a reset and leaves the client ESTABLISHED with no peer
//! (tests/fetch/loopback_listener_test.zig's connectOnce says how; lane
//! linux1 b2). A client of a fixture bounds its wait for the end of a
//! connection the fixture's stop may have dropped, as every real client's
//! timeout does.
//!
//!     // start:  self.listener = try LoopbackListener.open(.{});
//!     //         thread = try std.Thread.spawn(.{}, serve, .{self});
//!     // serve:  while (self.listener.accept()) |stream| { ... }
//!     // stop:   self.listener.stop(); thread.join(); self.listener.close();
const std = @import("std");

pub const LoopbackListener = struct {
    server: std.Io.net.Server,
    stopping: std.atomic.Value(bool) = .init(false),
    /// `stop`'s end of its wake-up connection, until `close`.
    wake: ?std.Io.net.Stream = null,

    pub const Options = struct {
        /// SO_REUSEADDR and SO_REUSEPORT, as `std.Io.net.IpAddress.listen`
        /// sets them.
        reuse_address: bool = true,
        /// Another address of this machine's own (`::1`), and a port that the
        /// test chooses: 0 is one that the kernel picks.
        address: std.Io.net.IpAddress = .{ .ip4 = std.Io.net.Ip4Address.loopback(0) },
    };

    /// Listen on 127.0.0.1, on a port the kernel picks, or where `options` say.
    pub fn open(options: Options) !LoopbackListener {
        return .{ .server = try options.address.listen(std.testing.io, .{ .reuse_address = options.reuse_address }) };
    }

    pub fn port(self: *const LoopbackListener) u16 {
        return self.server.socket.address.getPort();
    }

    /// The next connection, or null once `stop` has begun: a connection
    /// accepted then - `stop`'s own, or a client's that came as the fixture
    /// stops - is closed unanswered. Any other accept error is retried.
    pub fn accept(self: *LoopbackListener) ?std.Io.net.Stream {
        while (!self.isStopping()) {
            const stream = self.server.accept(std.testing.io) catch continue;
            if (self.isStopping()) {
                resetClose(stream);
                return null;
            }
            return stream;
        }
        return null;
    }

    /// Whether `stop` has begun: for a fixture's own loops (a held answer,
    /// a long-lived connection) that must end with the listener's.
    pub fn isStopping(self: *const LoopbackListener) bool {
        return self.stopping.load(.acquire);
    }

    /// Begin stopping: every `accept` from now returns null, and one
    /// blocked in accept() is woken by a connection of this listener's own.
    /// Then join every thread that calls `accept`, and `close`.
    pub fn stop(self: *LoopbackListener) void {
        self.stopping.store(true, .release);
        const address = self.server.socket.address;
        // The listener is open (`close` comes after this), so the connection
        // is taken while its backlog has room. A host out of ephemeral ports
        // (EADDRNOTAVAIL) frees them as their TIME_WAITs end - 30 s on macOS
        // - so that is retried for as long; a thread left blocked in accept()
        // would hang its join, so anything else says so at once.
        var attempt: u32 = 0;
        // counted wait: each attempt asks the kernel for a port again, 60 seconds of them.
        while (true) : (attempt += 1) {
            self.wake = address.connect(std.testing.io, .{ .mode = .stream }) catch |err| switch (err) {
                // Delivered: the accept thread took the connection and reset
                // it (accept, while stopping) before this thread came back
                // from connect() - the kernel then reports the reset as the
                // connect's error. Seen under gate load (lane fixes1).
                error.ConnectionResetByPeer => return,
                error.AddressUnavailable, error.SystemResources => {
                    if (attempt < wake_attempts) {
                        std.Io.sleep(std.testing.io, .fromMilliseconds(wake_retry_ms), .awake) catch {};
                        continue;
                    }
                    std.debug.panic("LoopbackListener.stop: cannot wake the accept thread: {t}", .{err});
                },
                else => std.debug.panic("LoopbackListener.stop: cannot wake the accept thread: {t}", .{err}),
            };
            return;
        }
    }

    /// 6,000 tries 10 ms apart: a minute, twice macOS's TIME_WAIT.
    const wake_attempts = 6000;
    const wake_retry_ms = 10;

    /// Close the listener - only after every thread that calls `accept`
    /// has been joined.
    pub fn close(self: *LoopbackListener) void {
        // A wake-up connection no thread took is reset with the listener;
        // one accept() took it reset already. Either way its own end goes
        // last, with nothing left to wait out.
        self.server.deinit(std.testing.io);
        if (self.wake) |wake| wake.close(std.testing.io);
        self.wake = null;
    }
};

/// A loopback port that refuses every connection for as long as it is held.
/// For a test of a refused connection. The port of a server that has stopped
/// is not one: the kernel hands it out again, and of the thousands of test
/// processes a whole run starts one listens on it before the test is through
/// (GitHub #859).
///
/// It is the port of one end of a live connection, whose other end this holds
/// too. No socket listens on it, so a connect() to it is answered with a reset
/// at once; it is in use, so no socket that asks for any port is given it. A
/// socket that is bound and never listens is not enough: Linux resets a
/// connect() to its port, and macOS drops it, so that the client waits for its
/// own timeout.
///
/// And that end is bound before it connects. Linux gives a port that only
/// connections use to a further connection, as long as the four addresses
/// differ, so a client asking this port could be given this port as its own,
/// and TCP then connects it to itself: about one connect in 14,000 was
/// answered on a port where nothing listens (GitHub #969). A port that a
/// socket is bound to, Linux gives to no connect().
pub const RefusingPort = struct {
    end: std.Io.net.Stream,
    peer: std.Io.net.Stream,

    pub fn hold() !RefusingPort {
        const io = std.testing.io;
        const address: std.Io.net.IpAddress = .{ .ip4 = std.Io.net.Ip4Address.loopback(0) };
        var server = try address.listen(io, .{});
        defer server.deinit(io);
        const end = try connectFrom(try address.bind(io, .{ .mode = .stream }), server.socket.address);
        errdefer resetClose(end);
        return .{ .end = end, .peer = try server.accept(io) };
    }

    pub fn port(self: *const RefusingPort) u16 {
        // A connected socket's address is its own end's.
        return self.end.socket.address.getPort();
    }

    pub fn release(self: *const RefusingPort) void {
        // Reset: neither end's port waits out a TIME_WAIT.
        resetClose(self.end);
        self.peer.close(std.testing.io);
    }
};

/// The connection of `socket`, which is bound to a port of 127.0.0.1, to `to`,
/// another. `socket` is the connection's from here on, and is closed where it
/// fails. std's own connect() always leaves the choice of the port to the
/// kernel.
pub fn connectFrom(socket: std.Io.net.Socket, to: std.Io.net.IpAddress) !std.Io.net.Stream {
    errdefer socket.close(std.testing.io);
    const address: std.c.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, to.ip4.port), .addr = @bitCast(to.ip4.bytes) };
    if (std.c.connect(socket.handle, @ptrCast(&address), @sizeOf(@TypeOf(address))) != 0) return switch (std.posix.errno(@as(c_int, -1))) {
        .ADDRNOTAVAIL => error.AddressUnavailable,
        .CONNREFUSED => error.ConnectionRefused,
        // macOS lets no socket connect to itself.
        .INVAL => error.OwnAddress,
        else => |e| std.debug.panic("connect() from {d} to {d}: {t}", .{ socket.address.getPort(), to.getPort(), e }),
    };
    return .{ .socket = socket };
}

/// Close `stream` with a reset (SO_LINGER 0) instead of a FIN: neither end
/// waits out a TIME_WAIT. For connections whose bytes no longer matter - a
/// wake-up, a stress test's clients.
pub fn resetClose(stream: std.Io.net.Stream) void {
    const linger: std.posix.linger = .{ .onoff = 1, .linger = 0 };
    std.posix.setsockopt(stream.socket.handle, std.posix.SOL.SOCKET, std.posix.SO.LINGER, std.mem.asBytes(&linger)) catch {};
    stream.close(std.testing.io);
}

/// One connection to `port` made in a thread of its own: a connect to a
/// listener whose queue is full blocks until the kernel gives up or the
/// listener closes.
const Filler = struct {
    port: u16,
    /// 0 connecting, 1 connected, 2 failed.
    state: std.atomic.Value(u8) = .init(0),
    stream: ?std.Io.net.Stream = null,
    thread: ?std.Thread = null,

    fn run(self: *Filler) void {
        const address: std.Io.net.IpAddress = .{ .ip4 = std.Io.net.Ip4Address.loopback(self.port) };
        if (address.connect(std.testing.io, .{ .mode = .stream })) |stream| {
            self.stream = stream;
            self.state.store(1, .release);
        } else |_| self.state.store(2, .release);
    }

    /// Whether the connect completed within `ms`.
    fn connectedWithin(self: *Filler, ms: u32) bool {
        // counted wait: the time in which a connect that is taken would be, so that one that is not says that the queue is full.
        for (0..ms / 5) |_| {
            if (self.state.load(.acquire) != 0) break;
            std.Io.sleep(std.testing.io, .fromMilliseconds(5), .awake) catch {};
        }
        return self.state.load(.acquire) == 1;
    }
};

/// A listener nobody accepts on, with its accept queue full (Linux only: load119_connect_caps_test.zig): connects to it
/// are made until one does not complete within half a second - its SYNs are
/// being dropped, and so will the next one's be.
pub const FullQueue = struct {
    server: std.Io.net.Server,
    fillers: [16]Filler = undefined,
    used: usize = 0,

    pub fn open(self: *FullQueue) !void {
        return self.openOn(.loopback(0));
    }

    /// On every address of the machine's with `.unspecified(0)`.
    pub fn openOn(self: *FullQueue, on: std.Io.net.Ip4Address) !void {
        const address: std.Io.net.IpAddress = .{ .ip4 = on };
        self.* = .{ .server = try address.listen(std.testing.io, .{ .kernel_backlog = 0, .reuse_address = true }) };
        const listening = self.server.socket.address.getPort();
        while (self.used < self.fillers.len) {
            const filler = &self.fillers[self.used];
            filler.* = .{ .port = listening };
            filler.thread = try std.Thread.spawn(.{}, Filler.run, .{filler});
            self.used += 1;
            if (!filler.connectedWithin(500)) return;
        }
        return error.QueueNeverFilled;
    }

    pub fn port(self: *const FullQueue) u16 {
        return self.server.socket.address.getPort();
    }

    /// Close the listener - a connect still waiting is refused at its next
    /// SYN - then join every filler and close what it holds.
    pub fn close(self: *FullQueue) void {
        self.server.deinit(std.testing.io);
        for (self.fillers[0..self.used]) |*filler| {
            if (filler.thread) |t| t.join();
            if (filler.stream) |stream| resetClose(stream);
        }
    }
};
