//! The IO domain, on the devtools thread: IO.read and IO.close of the streams that a
//! page's commands make (streams.zig; GitHub #1001). Chrome's IOHandler
//! (content/browser/devtools/protocol/io_handler.cc), its order and its words. A session's
//! own trace is one too (tracing.zig), the only one that the browser session has.

const std = @import("std");
const targets = @import("../targets.zig");
const protocol = @import("../protocol/root.zig");
const Session = targets.Session;
const IO = protocol.IO;
const Streams = @import("../streams.zig").Streams;
const Server = @import("../server.zig").Server;
const tracing = @import("../tracing.zig");

/// kDefaultChunkSize.
const default_size = 10 * 1024 * 1024;

pub fn read(session: *Session, params: IO.read.Params) !IO.read.Result {
    const its = streamsOf(session, params.handle) orelse return invalid(session);
    const size = params.size orelse default_size;
    const arena = session.arena.?;
    // A stream that is not there is said first.
    const chunk = try its.streams.read(arena, its.owner, params.handle, if (params.offset) |at| std.math.lossyCast(u64, at) else null, std.math.lossyCast(usize, size)) orelse return invalid(session);
    if (size <= 0) return session.failWithCode(.invalid_params, "Invalid max read size");
    return .{ .base64Encoded = chunk.base64, .data = chunk.data, .eof = chunk.eof };
}

pub fn close(session: *Session, params: IO.close.Params) !IO.close.Result {
    const its = streamsOf(session, params.handle) orelse return invalid(session);
    if (!its.streams.close(its.allocator, its.owner, params.handle)) return invalid(session);
    return .{};
}

/// Where the stream `handle` is, if it is anywhere: the session's own trace, which the server has (tracing.zig), or one of its page's. (In a page's process there
/// is no server, and its client's traces are not asked for there: Server.isOfATrace.)
fn streamsOf(session: *Session, handle: []const u8) ?struct { streams: *Streams, allocator: std.mem.Allocator, owner: u64 } {
    if (session.server) |its| if (tracing.hasStream(session, handle)) {
        const server: *Server = @ptrCast(@alignCast(its));
        return .{ .streams = &server.tracing.streams, .allocator = server.allocator, .owner = tracing.ownerOf(session) };
    };
    const target = session.target orelse return null;
    return .{ .streams = &target.context.side.streams, .allocator = target.context.side.allocator, .owner = target.tab };
}

fn invalid(session: *Session) error{Protocol} {
    return session.failWithCode(.invalid_params, "Invalid stream handle");
}
