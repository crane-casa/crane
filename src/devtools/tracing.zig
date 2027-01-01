//! A trace that a client records of the browser's pages (CDP's Tracing domain, domains/tracing.zig; GitHub #415): one at a time,
//! on the devtools thread. Each Browser that it is of writes its own records (dom.trace), in pieces that come here as events of
//! its side (browser_side.TargetEvent.traced), from another process over its channel. They are kept as they come, and made into the
//! text that the client reads once it has said that this is the end.
//!
//! What a client can say of it, what it is told and in which words follows Chromium's TracingHandler
//! (content/browser/devtools/protocol/tracing_handler.cc) and, for the size and what happens when it is reached, GetDefaultPerfettoConfig
//! (services/tracing/public/cpp/perfetto/perfetto_config.cc), both at 8b6a04becbc8, BSD-3-Clause; THIRD_PARTY_NOTICES.md.
//!
//! OF WHOM. A client of the browser records all pages. One of a page records what runs in that page's process - for Crane without
//! processes, on its Browser - as in Chrome.
//!
//! HOW MUCH. Nothing is taken at the start. What is recorded is held up to the size that the client says, or 200 MB; then the
//! recording is over, or the oldest goes, as the client has chosen, and the client is told that something is lost.
//!
//! WHO GOES IN THE MIDDLE. The client: the trace goes with it. A page, its context, its process: the trace goes on without them,
//! and has what they had written down but for a process's last piece.

const std = @import("std");
const platform = @import("platform");
const dropping = @import("dropping");
const invariant = @import("invariant");
const trace = @import("dom").trace;
const categories = @import("trace_categories.zig");
const trace_json = @import("trace_json.zig");
const json_rpc = @import("json_rpc.zig");
const ids = @import("ids.zig");
const outbound = @import("outbound.zig");
const protocol = @import("protocol/root.zig");
const Streams = @import("streams.zig").Streams;
const targets = @import("targets.zig");
const BrowserSide = @import("browser_side.zig").BrowserSide;
const Server = @import("server.zig").Server;

const Allocator = std.mem.Allocator;
const T = protocol.Tracing;

const log = std.log.scoped(.devtools);

/// What the client has asked for.
pub const Wanted = struct {
    filter: categories.Filter = .{},
    /// The oldest goes when it is full, and not the newest.
    keeps_newest: bool = false,
    /// In bytes.
    size: usize = default_size,
    returns_stream: bool = false,
    /// The pictures of the page, if they are asked for: their longer side at most, and how many.
    picture_size: u32 = 500,
    most_pictures: u32 = 450,
    /// How often it is told how full it is; null: never.
    usage_every_ms: ?i64 = null,

    pub const default_size = 200 * 1024 * 1024;
    /// kMinimumReportingInterval.
    pub const shortest_usage_ms = 250;
};

/// How long the end of a trace waits for the last piece of a page's process. One that is alive says it at once, whatever its page
/// does (renderer_process.zig).
const last_piece_ms = 5000;

const Writer = struct { side: *BrowserSide, thread: u64 };

const Trace = struct {
    allocator: Allocator,
    arena: std.heap.ArenaAllocator,
    wanted: Wanted,
    /// Of the session that records, by a reference.
    link: *outbound.SessionLink,
    /// The page that it is of; null for a trace of the whole browser. Compared alone.
    of: ?*const targets.Context,
    /// The id of that page's target, if the trace has pictures of it.
    page: ?[]const u8 = null,
    /// The kinds of records that it wants, as each recorder has them.
    kinds: u64,
    started_ns: i64,
    /// Of a page, its frame as the trace begins. The number of its process is the page's to say, with its first piece.
    frames: ?[]trace_json.Frame,
    /// The sides that record for it and have not said their last, each as which thread. Compared alone.
    writers: std.ArrayList(Writer) = .empty,
    /// OWNED, in the order in which they came.
    pieces: std.ArrayList([]u8) = .empty,
    held: usize = 0,
    records: u64 = 0,
    lost: bool = false,
    /// Nothing more is recorded: it is full, or over.
    is_closed: bool = false,
    /// The client has said that it is over; when it is, whoever has said nothing by then.
    ends_ms: ?i64 = null,
    next_usage_ms: ?i64 = null,

    fn destroy(self: *Trace) void {
        for (self.pieces.items) |bytes| self.allocator.free(bytes);
        self.pieces.deinit(self.allocator);
        self.writers.deinit(self.allocator);
        self.link.release();
        self.arena.deinit();
        self.allocator.destroy(self);
    }

    /// Where `side` is among the writers.
    fn writerOf(self: *const Trace, side: *const BrowserSide) ?usize {
        for (self.writers.items, 0..) |*writer, i| if (writer.side == side) return i;
        return null;
    }

    fn isOf(self: *const Trace, context: *const targets.Context) bool {
        return self.of == null or self.of.? == context;
    }

    /// A piece of a recorder's, OWNED from here on.
    fn take(self: *Trace, bytes: []u8) void {
        if (bytes.len == 0) return;
        const has = trace.Piece.countOf(bytes);
        self.lost = self.lost or has.lost;
        while (self.held + bytes.len > self.wanted.size) {
            self.lost = true;
            if (!self.wanted.keeps_newest or self.pieces.items.len == 0) {
                self.is_closed = self.is_closed or !self.wanted.keeps_newest;
                return self.allocator.free(bytes);
            }
            self.forget(self.pieces.orderedRemove(0));
        }
        self.pieces.append(self.allocator, bytes) catch {
            self.lost = true;
            return self.allocator.free(bytes);
        };
        self.held += bytes.len;
        self.records += has.records;
    }

    fn forget(self: *Trace, bytes: []u8) void {
        self.held -= bytes.len;
        self.records -= trace.Piece.countOf(bytes).records;
        self.allocator.free(bytes);
    }

    fn full(self: *const Trace) f64 {
        return @min(1, @as(f64, @floatFromInt(self.held)) / @as(f64, @floatFromInt(self.wanted.size)));
    }

    fn write(_: *Trace, writer: *trace_json.Writer, bytes: []const u8, arena: Allocator) trace.Piece.Error!void {
        var piece = try trace.Piece.open(bytes, arena);
        try writer.records(&piece);
    }

    /// Tracing.dataCollected with what `writer` has, which begins anew.
    fn report(self: *Trace, writer: *trace_json.Writer) void {
        if (writer.count == 0) return;
        defer {
            dropping.all(&writer.json.out);
            writer.count = 0;
        }
        const params = std.mem.concat(self.allocator, u8, &.{ "{\"value\":[", writer.json.out.items, "]}" }) catch {
            self.lost = true;
            return;
        };
        defer self.allocator.free(params);
        self.link.send(json_rpc.encodeRawEvent(self.link.allocator, T.dataCollected.method, params, self.link.sessionId()) catch {
            self.lost = true;
            return;
        });
    }

    fn nameThreads(self: *Trace, writer: *trace_json.Writer) !void {
        const arena = self.arena.allocator();
        var named: std.ArrayList(trace_json.Writer.Thread) = .empty;
        try writer.name(writer.browser, .process_name, "Browser");
        try writer.name(writer.browser, .thread_name, "CrBrowserMain");
        try named.append(arena, writer.browser);
        each: for (self.pieces.items) |bytes| {
            const whose = trace.Piece.whoseOf(bytes) orelse continue;
            const of: trace_json.Writer.Thread = .{ .process = whose.process, .thread = whose.thread };
            if (self.frames) |frames| for (frames) |*frame| {
                if (frame.processId == 0 and ids.parseFrameId(frame.frame).?.browser_token == whose.frames) frame.processId = whose.process;
            };
            var has_process = false;
            for (named.items) |known| {
                if (known.process != of.process) continue;
                if (known.thread == of.thread) continue :each;
                has_process = true;
            }
            if (!has_process) try writer.name(of, .process_name, "Renderer");
            try writer.name(of, .thread_name, "CrRendererMain");
            try named.append(arena, of);
        }
    }

    /// Whose trace it is, and of what: Crane's own words. `trace-config` is what the client asked for, as text: a member
    /// that earlier versions of Chrome wrote too.
    fn writeMetadata(self: *Trace, server: *Server, out: *json_rpc.Compiled, arena: Allocator) !void {
        var config: json_rpc.Compiled = .{ .allocator = arena };
        try config.write(.{ .excluded_categories = self.wanted.filter.excluded, .included_categories = self.wanted.filter.included, .record_mode = @as([]const u8, if (self.wanted.keeps_newest) "record-continuously" else "record-until-full") });
        const now: std.time.epoch.EpochSeconds = .{ .secs = @intCast(@divFloor(platform.wallNow().ns_since_epoch, std.time.ns_per_s)) };
        const day = now.getEpochDay().calculateYearDay();
        const month = day.calculateMonthDay();
        const time = now.getDaySeconds();
        try out.write(.{
            .@"product-version" = server.options.product,
            .revision = server.options.revision,
            .@"trace-capture-datetime" = try std.fmt.allocPrint(arena, "{d}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}:{d:0>2}", .{ day.year, month.month.numeric(), month.day_index + 1, time.getHoursIntoDay(), time.getMinutesIntoHour(), time.getSecondsIntoMinute() }),
            .@"trace-config" = config.out.items,
            .@"user-agent" = server.options.user_agent,
        });
    }

    fn emit(self: *Trace, comptime E: type, params: E.Params) void {
        self.link.send(json_rpc.encodeEvent(self.link.allocator, E, params, self.link.sessionId()) catch return);
    }
};

pub const State = struct {
    trace: ?*Trace = null,
    /// The thread that the last recorder writes as: each has its own, of all traces, for what one of an earlier trace says last may
    /// come when the next has begun. The browser's own is 1.
    last_thread: u64 = 1,
    /// The traces that are over, for their sessions to read, each its own. Their handles are none that a page's process gives.
    streams: Streams = .{ .last = 1 << 32 },

    /// The server ends, and its Browsers have by now.
    pub fn deinit(self: *State, allocator: Allocator) void {
        if (self.trace) |its| its.destroy();
        self.trace = null;
        self.streams.deinit(allocator);
    }
};

/// Whose `session`'s streams are, among all sessions'.
pub fn ownerOf(session: *const targets.Session) u64 {
    return @intFromPtr(session.link);
}

/// Whether `handle` is a trace of `session`'s.
pub fn hasStream(session: *const targets.Session, handle: []const u8) bool {
    return serverOf(session).tracing.streams.has(ownerOf(session), handle);
}

// ------------------------------------------------------------------
// What the client says
// ------------------------------------------------------------------

pub const words_started = "Tracing has already been started (possibly in another tab).";

/// Whether somebody records already: one trace at a time.
pub fn isRecording(session: *const targets.Session) bool {
    return serverOf(session).tracing.trace != null;
}

/// `session`, where nobody records yet, records from here on.
pub fn start(session: *targets.Session, wanted: Wanted) Allocator.Error!void {
    const server = serverOf(session);
    const allocator = server.allocator;
    const self = try allocator.create(Trace);
    self.* = .{
        .allocator = allocator,
        .arena = .init(allocator),
        .wanted = wanted,
        .link = session.link.retain(),
        .of = if (session.target) |target| target.context else null,
        .kinds = trace.bitsOf(wanted.filter.kinds()),
        .started_ns = @intCast(platform.monotonicNow().ns),
        .frames = null,
        .next_usage_ms = if (wanted.usage_every_ms) |every| platform.monotonicMillis() + every else null,
    };
    errdefer self.destroy();
    const arena = self.arena.allocator();
    self.wanted.filter = .{ .included = try copyOf(arena, wanted.filter.included), .excluded = try copyOf(arena, wanted.filter.excluded) };
    if (session.target) |target| {
        const list = try arena.alloc(trace_json.Frame, 1);
        list[0] = .{
            .frame = try arena.dupe(u8, target.id.slice()),
            .isInPrimaryMainFrame = true,
            .isOpaqueOrigin = !std.mem.startsWith(u8, target.url, "http"),
            .isOutermostMainFrame = true,
            .name = "",
            .processId = 0,
            .url = try arena.dupe(u8, trace_json.withoutFragment(target.url)),
        };
        self.frames = list;
        if (wanted.filter.kinds().contains(.screenshot)) self.page = list[0].frame;
    }
    server.tracing.trace = self;
    for (server.contexts.items) |context| if (!context.disposed and !context.retired and !context.crashed) began(server, context.side);
}

fn copyOf(arena: Allocator, list: []const []const u8) Allocator.Error![]const []const u8 {
    const made = try arena.alloc([]const u8, list.len);
    for (list, made) |text, *into| into.* = try arena.dupe(u8, text);
    return made;
}

/// `session` has recorded enough: it is told of the trace once all who write have said their last (`Tracing.tracingComplete`).
pub fn end(session: *targets.Session) error{Protocol}!void {
    const server = serverOf(session);
    const self = server.tracing.trace orelse return session.fail("Tracing is not started");
    if (self.link != session.link) return session.fail("Tracing is not started");
    if (self.ends_ms != null) return session.fail("Tracing is already being stopped");
    self.ends_ms = platform.monotonicMillis() + last_piece_ms;
    self.next_usage_ms = null;
    close(server, self);
}

/// (Behind the answer to `end`, which comes first.) Nobody writes any more: the client gets its trace.
pub fn finishIfOver(server: *Server) void {
    const self = server.tracing.trace orelse return;
    if (self.ends_ms == null or self.writers.items.len != 0) return;
    server.tracing.trace = null;
    defer self.destroy();
    deliver(server, self) catch |err| {
        log.warn("devtools: a trace was lost: {t}", .{err});
        self.emit(T.tracingComplete, .{ .dataLossOccurred = true });
    };
}

/// `session` is gone, and its traces with it.
pub fn sessionEnded(server: *Server, session: *const targets.Session) void {
    server.tracing.streams.closeAllOf(server.allocator, ownerOf(session));
    const self = server.tracing.trace orelse return;
    if (self.link != session.link) return;
    server.tracing.trace = null;
    close(server, self);
    self.destroy();
}

/// Every recorder of it is told that it is over. What they had comes behind this.
fn close(server: *Server, self: *Trace) void {
    self.is_closed = true;
    for (server.contexts.items) |context| if (self.writerOf(context.side) != null) say(context.side, null);
}

// ------------------------------------------------------------------
// Who writes
// ------------------------------------------------------------------

/// What a side is told: as which thread of the trace it writes, and what.
pub const Asked = struct { thread: u64, kinds: u64, names_frames: bool, pictures: ?@import("trace_pictures.zig").Asked = null };

/// `side`'s Browser is there: it writes, if somebody records it.
pub fn began(server: *Server, side: *BrowserSide) void {
    const self = server.tracing.trace orelse return;
    if (self.is_closed) return;
    const context = server.contextOfSide(side) orelse return;
    if (!self.isOf(context) or self.writerOf(side) != null) return;
    const thread = server.tracing.last_thread + 1;
    self.writers.append(self.allocator, .{ .side = side, .thread = thread }) catch {
        self.lost = true;
        return;
    };
    server.tracing.last_thread = thread;
    say(side, .{ .thread = thread, .kinds = self.kinds, .names_frames = self.of != null, .pictures = if (self.page) |page| .{ .page = page, .size = self.wanted.picture_size, .most = self.wanted.most_pictures } else null });
}

/// `side`'s Browser is about to end: what it has written comes first.
pub fn leaves(server: *Server, side: *BrowserSide) void {
    const self = server.tracing.trace orelse return;
    if (self.writerOf(side) != null) say(side, null);
}

/// (One whose process has gone hears nothing, and `isGone` says so.)
fn say(side: *BrowserSide, asked: ?Asked) void {
    if (side.remote) |remote| remote.tell(.{ .trace = asked }) catch {} else side.record(asked);
}

/// A piece of `side`'s, OWNED from here on.
pub fn take(server: *Server, side: *BrowserSide, thread: u64, bytes: []u8, is_last: bool) void {
    // (Of a trace whose client has gone, where another one may have begun.)
    const self = server.tracing.trace orelse return server.allocator.free(bytes);
    const at = self.writerOf(side) orelse return server.allocator.free(bytes);
    if (self.writers.items[at].thread != thread) return server.allocator.free(bytes);
    const was_closed = self.is_closed;
    self.take(bytes);
    if (is_last) _ = self.writers.swapRemove(at);
    if (self.is_closed and !was_closed) close(server, self);
    finishIfOver(server);
}

/// `side`'s Browser has gone, whether it has said its last or not.
pub fn isGone(server: *Server, side: *BrowserSide) void {
    const self = server.tracing.trace orelse return;
    const at = self.writerOf(side) orelse return;
    _ = self.writers.swapRemove(at);
    self.lost = true;
    finishIfOver(server);
}

// ------------------------------------------------------------------
// What the client is told
// ------------------------------------------------------------------

/// When there is something to do next (`tick`), in the server's time; null: nothing.
pub fn nextMs(server: *const Server) ?i64 {
    const self = server.tracing.trace orelse return null;
    return self.ends_ms orelse self.next_usage_ms;
}

pub fn tick(server: *Server) void {
    const self = server.tracing.trace orelse return;
    const now = platform.monotonicMillis();
    if (self.ends_ms) |ends| {
        if (now < ends or self.writers.items.len == 0) return;
        dropping.all(&self.writers);
        self.lost = true;
        return finishIfOver(server);
    }
    const next = self.next_usage_ms orelse return;
    if (now < next) return;
    self.next_usage_ms = now + self.wanted.usage_every_ms.?;
    const full = self.full();
    self.emit(T.bufferUsage, .{ .percentFull = full, .eventCount = @floatFromInt(self.records), .value = full });
}

fn deliver(server: *Server, self: *Trace) !void {
    var writer: trace_json.Writer = .init(self.allocator, .{ .process = platform.currentProcessNumber(), .thread = 1 });
    defer writer.deinit();
    if (self.wanted.returns_stream) try writer.json.bytes("{\"traceEvents\":[");
    try self.nameThreads(&writer);
    try writer.started(self.started_ns, self.frames);
    var arena: std.heap.ArenaAllocator = .init(self.allocator);
    defer arena.deinit();
    for (self.pieces.items) |*bytes| {
        if (!self.wanted.returns_stream) self.report(&writer);
        _ = arena.reset(.retain_capacity);
        self.write(&writer, bytes.*, arena.allocator()) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // What a page's process says that is no trace.
            error.Malformed => self.lost = true,
        };
        // It is in the text now.
        self.allocator.free(bytes.*);
        bytes.* = &.{};
    }
    if (!self.wanted.returns_stream) {
        self.report(&writer);
        return self.emit(T.tracingComplete, .{ .dataLossOccurred = self.lost });
    }
    try writer.json.bytes("],\"metadata\":");
    try self.writeMetadata(server, &writer.json, arena.allocator());
    try writer.json.byte('}');
    const text = try writer.json.out.toOwnedSlice(self.allocator);
    const handle = try server.tracing.streams.add(self.allocator, @intFromPtr(self.link), text);
    var buffer: [24]u8 = undefined;
    self.emit(T.tracingComplete, .{ .dataLossOccurred = self.lost, .stream = std.fmt.bufPrint(&buffer, "{d}", .{handle}) catch |err| invariant.unexpected(err, @src()), .traceFormat = .json, .streamCompression = .none });
}

fn serverOf(session: *const targets.Session) *Server {
    return @ptrCast(@alignCast(session.server.?));
}
