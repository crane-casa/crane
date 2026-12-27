//! What the other end of a TCP connection has acknowledged of the bytes that
//! the connection was given (GitHub #1669).
//!
//! A server ends a kept connection at any time, and a request may be on its
//! way to it just then. The end of the connection says how much the server's
//! system had taken by then (TCP's acknowledgement goes with it), so a
//! request of which nothing was acknowledged came too late for the server,
//! which cannot have acted on it.
//!
//! That holds for an end, not for a reset: a reset may overtake the
//! acknowledgement of what the server has read. So a connection that was
//! reset says nothing here. And it holds for the other end of this very
//! connection: through a proxy that is the proxy.

const std = @import("std");
const builtin = @import("builtin");
const c = std.c;

/// How many of the bytes that `socket` was given the other end has not
/// acknowledged, whether they have left or not. Null when that cannot be
/// said: it was reset or closed here, or the system does not tell.
pub fn unacknowledged(socket: c.fd_t) ?u64 {
    var count: c_int = 0;
    switch (builtin.os.tag) {
        .linux => {
            // TCP_INFO begins with the connection's state, and a shorter
            // buffer than the whole of it is allowed.
            var info: [8]u8 = undefined;
            var length: c.socklen_t = info.len;
            if (c.getsockopt(socket, c.IPPROTO.TCP, linux_tcp_info, &info, &length) != 0 or length == 0) return null;
            if (info[0] != linux_established and info[0] != linux_close_wait) return null;
            if (c.ioctl(socket, linux_siocoutq, &count) != 0) return null;
        },
        .macos, .ios, .tvos, .watchos, .visionos => {
            var state: [8]u8 = undefined;
            var length: c.socklen_t = state.len;
            // A connection that was reset is not a TCP connection any more
            // for this call, and what it had queued is gone.
            if (c.getsockopt(socket, c.IPPROTO.TCP, darwin_tcp_connection_info, &state, &length) != 0 or length == 0) return null;
            if (state[0] != darwin_established and state[0] != darwin_close_wait) return null;
            length = @sizeOf(c_int);
            if (c.getsockopt(socket, c.SOL.SOCKET, darwin_so_nwrite, &count, &length) != 0) return null;
        },
        else => return null,
    }
    return if (count < 0) null else @intCast(count);
}

/// linux/tcp.h and linux/sockios.h (netinet/tcp_states.h's numbers).
const linux_tcp_info = 11;
const linux_established = 1;
const linux_close_wait = 8;
const linux_siocoutq = 0x5411;

/// netinet/tcp.h, sys/socket.h and netinet/tcp_fsm.h.
const darwin_tcp_connection_info = 0x106;
const darwin_established = 4;
const darwin_close_wait = 5;
const darwin_so_nwrite = 0x1024;
