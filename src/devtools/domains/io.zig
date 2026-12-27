//! The IO domain, on the devtools thread: IO.read and IO.close of the streams that a
//! page's commands make (streams.zig; GitHub #1001). Chrome's IOHandler
//! (content/browser/devtools/protocol/io_handler.cc), its order and its words. The browser
//! session has the domain too, and no stream.

const std = @import("std");
const targets = @import("../targets.zig");
const protocol = @import("../protocol/root.zig");
const Session = targets.Session;
const IO = protocol.IO;

/// kDefaultChunkSize.
const default_size = 10 * 1024 * 1024;

pub fn read(session: *Session, params: IO.read.Params) !IO.read.Result {
    const target = session.target orelse return invalid(session);
    const size = params.size orelse default_size;
    const arena = session.arena.?;
    // A stream that is not there is said first.
    const chunk = try target.context.side.streams.read(arena, target.tab, params.handle, if (params.offset) |at| std.math.lossyCast(u64, at) else null, std.math.lossyCast(usize, size)) orelse return invalid(session);
    if (size <= 0) return session.failWithCode(.invalid_params, "Invalid max read size");
    return .{ .base64Encoded = chunk.base64, .data = chunk.data, .eof = chunk.eof };
}

pub fn close(session: *Session, params: IO.close.Params) !IO.close.Result {
    const target = session.target orelse return invalid(session);
    const side = target.context.side;
    if (!side.streams.close(side.allocator, target.tab, params.handle)) return invalid(session);
    return .{};
}

fn invalid(session: *Session) error{Protocol} {
    return session.failWithCode(.invalid_params, "Invalid stream handle");
}
