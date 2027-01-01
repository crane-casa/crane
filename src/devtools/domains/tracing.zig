//! The Tracing domain (GitHub #415), on the devtools thread: Tracing.start, end and getCategories of the browser's own session and of
//! a page's, for the one trace that the browser records at a time (src/devtools/tracing.zig).
//!
//! The checks, their order and their words are those of Chromium's TracingHandler::Start and End
//! (content/browser/devtools/protocol/tracing_handler.cc at 8b6a04becbc8, BSD-3-Clause; THIRD_PARTY_NOTICES.md), and were asked of
//! Chrome 160.0.8195.19. What Crane does not have is refused by name, where a client would take what it gets for something else:
//! the binary format and a compressed stream.

const std = @import("std");
const protocol = @import("../protocol/root.zig");
const dispatch = @import("../dispatch.zig");
const json_rpc = @import("../json_rpc.zig");
const params_reader = @import("../params.zig");
const targets = @import("../targets.zig");
const categories = @import("../trace_categories.zig");
const tracing = @import("../tracing.zig");
const Session = targets.Session;
const T = protocol.Tracing;

/// The params as crdtp decodes them: a string where the protocol has an enum. One that it does not know is no error: it is what
/// is the default.
const Start = struct {
    categories: ?[]const u8 = null,
    options: ?[]const u8 = null,
    bufferUsageReportingInterval: ?f64 = null,
    transferMode: ?[]const u8 = null,
    streamFormat: ?[]const u8 = null,
    streamCompression: ?[]const u8 = null,
    traceConfig: ?Config = null,
    perfettoConfig: ?[]const u8 = null,
    screenshotMaxSize: ?i64 = null,
    screenshotMaxCount: ?i64 = null,

    const Config = struct {
        recordMode: ?[]const u8 = null,
        traceBufferSizeInKb: ?f64 = null,
        includedCategories: ?[]const []const u8 = null,
        excludedCategories: ?[]const []const u8 = null,
    };
};

/// dispatch.zig's raw entry, for `start` alone.
pub fn dispatchRaw(session: *Session, arena: std.mem.Allocator, command: *const json_rpc.Command) bool {
    if (!std.mem.eql(u8, command.method, T.start.method)) return false;
    if (start(session, arena, command)) {
        const reply: dispatch.Reply(T.start) = .{ .link = session.link.retain(), .id = command.id };
        reply.ok(.{});
    } else |err| switch (err) {
        error.Protocol => dispatch.sendError(session.link, command.id, session.failure.code, session.failure.message(), null),
        error.OutOfMemory => dispatch.sendError(session.link, command.id, @backingInt(json_rpc.Code.internal_error), "Out of memory", null),
    }
    return true;
}

fn start(session: *Session, arena: std.mem.Allocator, command: *const json_rpc.Command) error{ Protocol, OutOfMemory }!void {
    const params = params_reader.read(Start, arena, command.params) catch return session.failWithCode(.invalid_params, "Invalid parameters");
    if (params.perfettoConfig != null or isSaid(params.streamFormat, "proto")) return session.fail("Crane records traces as JSON, not in the binary format");
    if (isSaid(params.streamCompression, "gzip")) return session.fail("Crane does not compress a trace");
    if (tracing.isRecording(session)) return session.fail(tracing.words_started);
    if (params.traceConfig != null and (params.categories != null or params.options != null)) {
        return session.failWithCode(.invalid_params, "Either trace config (preferred), or categories+options should be specified, but not both.");
    }
    var wanted: tracing.Wanted = .{ .returns_stream = isSaid(params.transferMode, "ReturnAsStream") };
    if (params.screenshotMaxSize) |size| {
        if (size <= 0 or size > 4096) return session.failWithCode(.invalid_params, "screenshotMaxSize must be in [1, 4096].");
        wanted.picture_size = @intCast(size);
    }
    if (params.screenshotMaxCount) |count| {
        if (count <= 0 or count > 100_000) return session.failWithCode(.invalid_params, "screenshotMaxCount must be in [1, 100000].");
        wanted.most_pictures = @intCast(count);
    }
    // (Chrome's budget, of pixels. Crane holds files, which count toward the size of the trace.)
    const most: u64 = 500 * 500 * 4 * 450;
    const all = @as(u64, wanted.picture_size) * wanted.picture_size * 4 * wanted.most_pictures;
    if (all > most) {
        var words: [200]u8 = undefined;
        return session.failWithCode(.invalid_params, std.fmt.bufPrint(&words, "screenshotMaxSize^2 * 4 * screenshotMaxCount ({d}) exceeds the per-session screenshot memory budget ({d}).", .{ all, most }) catch "screenshotMaxSize and screenshotMaxCount are too large.");
    }
    if (params.traceConfig) |config| {
        wanted.filter = .{ .included = config.includedCategories orelse &.{}, .excluded = config.excludedCategories orelse &.{} };
        wanted.keeps_newest = isSaid(config.recordMode, "recordContinuously");
        const size = @floor(config.traceBufferSizeInKb orelse 0);
        if (size >= 1) wanted.size = std.math.lossyCast(usize, size * 1024);
    } else {
        if (params.categories) |text| wanted.filter = try .parse(arena, text);
        if (params.options) |text| wanted.keeps_newest = std.mem.indexOf(u8, text, "record-continuously") != null;
    }
    if (params.bufferUsageReportingInterval) |every| {
        if (every > 0) wanted.usage_every_ms = @max(std.math.lossyCast(i64, @ceil(every)), tracing.Wanted.shortest_usage_ms);
    }
    return tracing.start(session, wanted);
}

fn isSaid(given: ?[]const u8, word: []const u8) bool {
    return std.mem.eql(u8, given orelse return false, word);
}

/// Answered first: what there is comes behind the answer.
pub fn end(session: *Session, _: T.end.Params, reply: dispatch.Reply(T.end)) !void {
    try tracing.end(session);
    reply.ok(.{});
    tracing.finishIfOver(@ptrCast(@alignCast(session.server.?)));
}

pub fn getCategories(session: *Session, _: T.getCategories.Params) !T.getCategories.Result {
    return .{ .categories = try categories.all(session.arena.?) };
}
