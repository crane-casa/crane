//! What a trace records of a Browser's pages, while a client records one (CDP's Tracing domain, src/devtools/tracing/;
//! GitHub #415): when each task, script, style, layout and part of the parser's work began and ended, how each load
//! went, and what a page marked. The clock is the one of `performance.timeOrigin`: a mark of a page's is at the same
//! moment in both.
//!
//! WHO WRITES. Whoever does the work, on the Browser's own thread, into the one `Recorder` of the Browser. Each place asks
//! `on` first, which is a load and a branch while nobody records. A recorder is asked for again behind the work: a
//! task may be the one with which the Browser's record goes.
//!
//! HOW. In pieces of `piece_size`, each of which can be read by itself: whose it is, its texts - an address, the name of a
//! function - once each, and its records, some thirty bytes. A full piece goes to the sink, which has it on its way to the client's
//! process: a page's process that dies in the middle takes the last piece with it and no more.

const std = @import("std");
const runtime = @import("runtime");
const dropping = @import("dropping");

const Allocator = std.mem.Allocator;

/// A moment of a document's load, which a trace has by itself (`Event.load_moment`), in the words of Navigation Timing.
pub const LoadMoment = enum(u8) {
    fetch_start,
    response_end,
    unload_event_start,
    unload_event_end,
    dom_loading,
    dom_interactive,
    dom_content_loaded_event_start,
    dom_content_loaded_event_end,
    dom_complete,
    load_event_start,
    load_event_end,
};

const InFrame = struct { frame: u64 };
const InNavigation = struct { frame: u64, navigation: u64 };
const OfTimer = struct { frame: u64, timer: u64 };
const OfCallback = struct { frame: u64, id: u32 };
const OfSource = struct { url: []const u8, line: i64, column: i64 };
const OfHeap = struct { before: u64, after: u64 };
const OfProfile = struct { id: u64, data: []const u8 };

/// What is recorded. A frame is its navigable's id, a navigation its own, a request as the network observer counts it; 0 is
/// none. Texts are BORROWED for the call that records, and of the piece's bytes when it is read.
pub const Event = union(enum) {
    // What took time.
    run_task,
    parse_html: struct { frame: u64, url: []const u8, start_line: u32, end_line: u32 },
    evaluate_script: struct { frame: u64, url: []const u8, line: i64, column: i64 },
    evaluate_module: struct { frame: u64, url: []const u8 },
    function_call: struct { frame: u64, name: []const u8, url: []const u8, line: i64, column: i64 },
    update_style: InFrame,
    layout: InFrame,
    /// Of the script that is evaluated next, inside the same task.
    compile_script: OfSource,
    compile_module: OfSource,
    timer_fire: OfTimer,
    fire_animation_frame: OfCallback,
    fire_idle_callback: struct { frame: u64, id: u32, allotted_ms: f64, timed_out: bool },
    /// Of an event that somebody has heard.
    event_dispatch: struct { type: []const u8 },
    /// `console.time` to `console.timeEnd`.
    console_time: struct { name: []const u8 },
    /// The engine's collections, young and full ones: the bytes in use before and after.
    minor_gc: OfHeap,
    major_gc: OfHeap,
    /// From the measure's start to its end, which the page has chosen both. `start_ms`: as it has them.
    user_measure: struct { name: []const u8, start_ms: f64 },

    // What came to pass.
    timer_install: struct { frame: u64, timer: u64, timeout_ms: i64, single_shot: bool },
    timer_remove: OfTimer,
    request_animation_frame: OfCallback,
    cancel_animation_frame: OfCallback,
    request_idle_callback: struct { frame: u64, id: u32, timeout_ms: u32 },
    cancel_idle_callback: OfCallback,
    time_stamp: struct { frame: u64, message: []const u8 },
    /// The samples of where the page's scripts are, as the engine says them (engine.TraceHooks.samples): `data` is a JSON object.
    profile: OfProfile,
    profile_chunk: OfProfile,
    user_mark: struct { name: []const u8, start_ms: f64 },
    /// How the page looked from then on: `file` is a JPEG.
    screenshot: struct { number: u32, file: []const u8 },
    navigation_start: struct { frame: u64, navigation: u64, url: []const u8, is_main: bool },
    load_moment: struct { frame: u64, what: LoadMoment },
    /// Something of the page was first seen, and something of its content (dom.paint_timing).
    first_paint: InNavigation,
    first_contentful_paint: InNavigation,
    /// ... and a larger part of it than each before. `node`: as a client's DOM commands call the element.
    largest_contentful_paint: struct { frame: u64, navigation: u64, is_main: bool, node: i64, name: []const u8, size: u32, index: u32, is_picture: bool },
    frame_started_loading: InFrame,
    /// `page`: the frame that is the page's own.
    commit_load: struct { frame: u64, page: u64, name: []const u8, url: []const u8 },
    mark_dom_content: struct { frame: u64, page: u64 },
    mark_load: struct { frame: u64, page: u64 },
    /// A frame shows a document of `url`, or did when the trace began; and one has gone.
    frame_committed: struct { frame: u64, parent: u64, name: []const u8, url: []const u8, is_opaque: bool },
    frame_deleted: InFrame,
    resource_will_send: struct { request: u64 },
    resource_send: struct { request: u64, frame: u64, url: []const u8, method: []const u8, type: []const u8, priority: []const u8 },
    /// `headers`: a JSON list of `{name, value}`. `timing`: a JSON object, the times of its connection as the protocol has them, or "".
    resource_response: struct { request: u64, frame: u64, status: u16, mime_type: []const u8, protocol: []const u8, head_size: u32, connection: i64, reused: bool, from_cache: bool, from_worker: bool, received_ms: f64, headers: []const u8, timing: []const u8 },
    resource_data: struct { request: u64, frame: u64, length: u64 },
    resource_finish: struct { request: u64, failed: bool, encoded: u64, decoded: u64 },
};

pub const Kind = std.meta.Tag(Event);

/// Which kinds somebody wants.
pub const Kinds = std.EnumSet(Kind);

/// Whose a piece is: what stands for its process and its thread in the trace, and the halves of the ids that its pages' frames
/// and what else they name have (src/devtools/ids.zig).
pub const Whose = struct { process: u64, thread: u64, frames: u64, others: u64 };

/// Who takes the pieces, on the thread that filled one or the one that ends the recording. `thread`: `Whose.thread`, by which one
/// recording is told from the next. `bytes`: OWNED by whoever takes them, of the recorder's allocator. `is_last`: none comes behind
/// it, and it may have none.
pub const Sink = struct {
    context: *anyopaque,
    take: *const fn (context: *anyopaque, thread: u64, bytes: []u8, is_last: bool) void,
};

const piece_size = 32 * 1024;

pub const Recorder = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// What it wants, `Kinds` in bits, which each place reads without the lock.
    wanted: std.atomic.Value(u64) = .init(0),
    lock: std.Io.Mutex = .init,
    /// Under the lock, all that follows. Null: nobody records.
    sink: ?Sink = null,
    whose: Whose = undefined,
    records: std.ArrayList(u8) = .empty,
    count: u32 = 0,
    /// The piece's texts, each behind its length, and the place of each among them.
    texts: std.ArrayList(u8) = .empty,
    places: std.StringHashMapUnmanaged(u32) = .empty,
    keys: std.heap.ArenaAllocator.State = .{},
    /// Something of the piece could not be kept.
    lost: bool = false,

    /// Any thread: from now on what `wanted` says (`bitsOf`) is recorded, for `sink`.
    pub fn start(self: *Recorder, whose: Whose, wanted: u64, sink: Sink) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        self.empty();
        self.whose = whose;
        self.sink = sink;
        self.wanted.store(wanted, .release);
    }

    /// Any thread: nobody records any more. What there is goes to the sink, as the last.
    pub fn stop(self: *Recorder) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        if (self.sink != null) self.finish();
    }

    /// Under the lock.
    fn finish(self: *Recorder) void {
        self.wanted.store(0, .release);
        self.send(true);
        self.sink = null;
        self.free();
    }

    /// `stop`, where `thread` is the recording's still.
    pub fn stopFor(self: *Recorder, thread: u64) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        if (self.sink != null and self.whose.thread == thread) self.finish();
    }

    /// What there is goes to the sink now: something of the Browser's ends, and what else may end the process is no matter to it then.
    pub fn flush(self: *Recorder) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        if (self.sink != null) self.send(false);
    }

    /// Nobody uses it any more. (Nor hears of what is left: whoever made it goes.)
    pub fn deinit(self: *Recorder) void {
        self.free();
    }

    pub fn wants(self: *const Recorder, kind: Kind) bool {
        return self.wanted.load(.acquire) & bitsOf(.initOne(kind)) != 0;
    }

    /// `event` came to pass at `at_ns`, on the Browser's clock.
    pub fn mark(self: *Recorder, event: Event, at_ns: i64) void {
        self.span(event, at_ns, at_ns);
    }

    /// `event` went on from `start_ns` to `end_ns`, on the Browser's clock.
    pub fn span(self: *Recorder, event: Event, start_ns: i64, end_ns: i64) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        if (!self.wants(event)) return;
        const before = self.records.items.len;
        if (self.write(event, start_ns, end_ns)) {
            self.count += 1;
        } else |_| {
            dropping.from(&self.records, before);
            self.lost = true;
        }
        if (self.records.items.len + self.texts.items.len >= piece_size) self.send(false);
    }

    fn write(self: *Recorder, event: Event, start_ns: i64, end_ns: i64) Allocator.Error!void {
        try self.number(u8, @backingInt(std.meta.activeTag(event)));
        try self.number(i64, start_ns);
        try self.number(i64, end_ns -| start_ns);
        switch (event) {
            inline else => |of| if (comptime @TypeOf(of) != void) inline for (@typeInfo(@TypeOf(of)).@"struct".field_names) |name| {
                try self.put(@field(of, name));
            },
        }
    }

    fn put(self: *Recorder, value: anytype) Allocator.Error!void {
        const T = @TypeOf(value);
        return switch (@typeInfo(T)) {
            .int => self.number(T, value),
            .float => self.number(u64, @bitCast(value)),
            .bool => self.number(u8, @intFromBool(value)),
            .@"enum" => self.number(u8, @backingInt(value)),
            .pointer => self.number(u32, try self.placeOf(value)),
            else => comptime unreachable,
        };
    }

    fn number(self: *Recorder, comptime N: type, value: N) Allocator.Error!void {
        const little = std.mem.nativeToLittle(N, value);
        try self.records.appendSlice(self.allocator, std.mem.asBytes(&little));
    }

    /// `text`'s place among the texts of the piece, which has it once.
    fn placeOf(self: *Recorder, text: []const u8) Allocator.Error!u32 {
        if (self.places.get(text)) |place| return place;
        const place: u32 = @intCast(self.places.count());
        try self.places.ensureUnusedCapacity(self.allocator, 1);
        try self.texts.ensureUnusedCapacity(self.allocator, text.len + @sizeOf(u32));
        var arena = self.keys.promote(self.allocator);
        defer self.keys = arena.state;
        const key = try arena.allocator().dupe(u8, text);
        var length: [4]u8 = undefined;
        std.mem.writeInt(u32, &length, @intCast(text.len), .little);
        self.texts.appendSliceAssumeCapacity(&length);
        self.texts.appendSliceAssumeCapacity(text);
        self.places.putAssumeCapacityNoClobber(key, place);
        return place;
    }

    /// The piece, whole, to the sink; the next one begins.
    fn send(self: *Recorder, is_last: bool) void {
        const sink = self.sink.?;
        const bytes: []u8 = if (self.count == 0 and !self.lost) &.{} else self.piece() catch bytes: {
            self.lost = true;
            break :bytes &.{};
        };
        self.empty();
        // (Where there was no memory for the piece, the next one says so.)
        if (bytes.len != 0) self.lost = false;
        if (bytes.len != 0 or is_last) sink.take(sink.context, self.whose.thread, bytes, is_last);
    }

    fn piece(self: *Recorder) Allocator.Error![]u8 {
        const head: Head = .{ .whose = self.whose, .records = self.count, .texts = self.places.count(), .lost = self.lost };
        const bytes = try self.allocator.alloc(u8, Head.size + self.texts.items.len + self.records.items.len);
        head.write(bytes[0..Head.size]);
        @memcpy(bytes[Head.size..][0..self.texts.items.len], self.texts.items);
        @memcpy(bytes[Head.size + self.texts.items.len ..], self.records.items);
        return bytes;
    }

    fn empty(self: *Recorder) void {
        dropping.all(&self.records);
        dropping.all(&self.texts);
        dropping.all(&self.places);
        var arena = self.keys.promote(self.allocator);
        _ = arena.reset(.retain_capacity);
        self.keys = arena.state;
        self.count = 0;
    }

    fn free(self: *Recorder) void {
        self.records.clearAndFree(self.allocator);
        self.texts.clearAndFree(self.allocator);
        self.places.clearAndFree(self.allocator);
        self.keys.promote(self.allocator).deinit();
        self.keys = .{};
        self.count = 0;
        self.lost = false;
    }
};

/// `kinds` as one number, which goes to another process as it is.
pub fn bitsOf(kinds: Kinds) u64 {
    comptime std.debug.assert(std.enums.values(Kind).len <= 64);
    var bits: u64 = 0;
    var each = kinds.iterator();
    while (each.next()) |kind| bits |= @as(u64, 1) << @backingInt(kind);
    return bits;
}

/// The recorder of the Browser of `scope`, if a client wants `kind` now.
// inline: a page's every task, script and style asks it, and as a rule nobody records.
pub inline fn on(scope: *const runtime.BrowserScope, kind: Kind) ?*Recorder {
    const recorder = scope.trace.load(.acquire) orelse return null;
    return wantedOf(recorder, kind);
}

noinline fn wantedOf(pointer: *anyopaque, kind: Kind) ?*Recorder {
    @branchHint(.cold);
    const recorder: *Recorder = @ptrCast(@alignCast(pointer));
    return if (recorder.wants(kind)) recorder else null;
}

/// `on`, for what script of `realm` asks for: of a window alone. (What a worker does is of its own thread, which no trace has yet.)
// inline: as `on`: every timer that a page sets asks it.
pub inline fn onIn(realm: runtime.Context, kind: Kind) ?*Recorder {
    const scope = realm.browser_scope orelse return null;
    if (scope.trace.load(.acquire) == null) return null;
    return wantedIn(realm, scope, kind);
}

noinline fn wantedIn(realm: runtime.Context, scope: *const runtime.BrowserScope, kind: Kind) ?*Recorder {
    @branchHint(.cold);
    return if (realm.isWindow()) on(scope, kind) else null;
}

/// Now, on the Browser's clock.
pub fn nowNs() i64 {
    return @intCast(@import("platform").monotonicNow().ns);
}

/// The id of the navigable whose window's `realm` is; 0 for none.
pub fn frameIn(realm: runtime.Context) u64 {
    const record = realm.getRealm() orelse return 0;
    const window: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return 0));
    return (@import("browser_state.zig").browsingContextOf(window) orelse return 0).id;
}

/// The moment, on the Browser's clock, that is `ms` after the time origin of `realm`'s global, as its page reads it; null for a
/// global without a `performance`.
pub fn momentOf(realm: runtime.Context, ms: f64) ?i64 {
    const timeline = @import("performance_timeline.zig");
    const now = timeline.momentNow(realm) orelse return null;
    const own = realm.relative_clock.?;
    const origin: i64 = if (own.on_process_clock) |origin| @truncate(origin.*) else @as(i64, @intCast(@import("update_the_rendering.zig").loopClock(realm).monotonicNow().ns)) - now.since_origin;
    // (A page marks at any number that it likes: as far as 64 bits go.)
    return origin +| std.math.lossyCast(i64, @round(ms * std.time.ns_per_ms));
}

/// The id of the navigable whose document `document` is; 0 for none.
pub fn frameOf(document: *runtime.Instance) u64 {
    const window = (@import("interfaces").Document.get_defaultView(document) catch null) orelse return 0;
    const navigable = @import("browser_state.zig").browsingContextOf(window) orelse return 0;
    return navigable.id;
}

/// What stands ahead of a piece's texts and records.
const Head = struct {
    whose: Whose,
    records: u32,
    texts: u32,
    lost: bool,

    const size = 4 * 8 + 2 * 4 + 1;

    fn write(self: *const Head, out: *[size]u8) void {
        inline for (.{ self.whose.process, self.whose.thread, self.whose.frames, self.whose.others }, 0..) |value, i| std.mem.writeInt(u64, out[i * 8 ..][0..8], value, .little);
        std.mem.writeInt(u32, out[32..36], self.records, .little);
        std.mem.writeInt(u32, out[36..40], self.texts, .little);
        out[40] = @intFromBool(self.lost);
    }

    fn read(from: *const [size]u8) Head {
        return .{
            .whose = .{ .process = std.mem.readInt(u64, from[0..8], .little), .thread = std.mem.readInt(u64, from[8..16], .little), .frames = std.mem.readInt(u64, from[16..24], .little), .others = std.mem.readInt(u64, from[24..32], .little) },
            .records = std.mem.readInt(u32, from[32..36], .little),
            .texts = std.mem.readInt(u32, from[36..40], .little),
            .lost = from[40] != 0,
        };
    }
};

/// Reads a piece. It may be a page's process's, which is not trusted: what is no piece is `error.Malformed`.
pub const Piece = struct {
    whose: Whose,
    /// How many records it has.
    records: u32,
    lost: bool,
    bytes: []const u8,
    at: usize = 0,
    texts: []const []const u8,

    pub const Error = error{ OutOfMemory, Malformed };

    pub const Record = struct { event: Event, start_ns: i64, duration_ns: i64 };

    /// Its head alone: how many records it says that it has, and whether something was lost.
    pub fn countOf(bytes: []const u8) struct { records: u32, lost: bool } {
        if (bytes.len < Head.size) return .{ .records = 0, .lost = bytes.len != 0 };
        const head: Head = .read(bytes[0..Head.size]);
        return .{ .records = head.records, .lost = head.lost };
    }

    /// Whose it says that it is; null for what is no piece.
    pub fn whoseOf(bytes: []const u8) ?Whose {
        return if (bytes.len < Head.size) null else Head.read(bytes[0..Head.size]).whose;
    }

    /// `bytes` are read where they stand, for as long as the piece is read; the list of its texts is in `arena`.
    pub fn open(bytes: []const u8, arena: Allocator) Error!Piece {
        if (bytes.len < Head.size) return error.Malformed;
        const head: Head = .read(bytes[0..Head.size]);
        var self: Piece = .{ .whose = head.whose, .records = head.records, .lost = head.lost, .bytes = bytes, .at = Head.size, .texts = &.{} };
        if (head.texts > bytes.len / @sizeOf(u32)) return error.Malformed;
        const texts = try arena.alloc([]const u8, head.texts);
        for (texts) |*text| text.* = try self.raw(try self.number(u32));
        self.texts = texts;
        return self;
    }

    /// The next record; null behind the last.
    pub fn next(self: *Piece) Error!?Record {
        if (self.at == self.bytes.len) return null;
        const kind = std.enums.fromInt(Kind, try self.number(u8)) orelse return error.Malformed;
        const start_ns = try self.number(i64);
        const duration_ns = try self.number(i64);
        switch (kind) {
            inline else => |tag| {
                const Of = @FieldType(Event, @tagName(tag));
                var of: Of = undefined;
                if (comptime Of != void) inline for (@typeInfo(Of).@"struct".field_names) |name| {
                    @field(of, name) = try self.take(@FieldType(Of, name));
                };
                return .{ .event = @unionInit(Event, @tagName(tag), of), .start_ns = start_ns, .duration_ns = duration_ns };
            },
        }
    }

    fn take(self: *Piece, comptime T: type) Error!T {
        return switch (@typeInfo(T)) {
            .int => self.number(T),
            .float => @bitCast(try self.number(u64)),
            .bool => try self.number(u8) != 0,
            .@"enum" => std.enums.fromInt(T, try self.number(u8)) orelse error.Malformed,
            .pointer => {
                const place = try self.number(u32);
                return if (place < self.texts.len) self.texts[place] else error.Malformed;
            },
            else => comptime unreachable,
        };
    }

    fn number(self: *Piece, comptime N: type) Error!N {
        return std.mem.readInt(N, (try self.raw(@sizeOf(N)))[0..@sizeOf(N)], .little);
    }

    fn raw(self: *Piece, length: usize) Error![]const u8 {
        if (length > self.bytes.len - self.at) return error.Malformed;
        defer self.at += length;
        return self.bytes[self.at..][0..length];
    }
};

const testing = std.testing;

const Kept = struct {
    pieces: std.ArrayList([]u8) = .empty,
    last: u32 = 0,

    fn sink(self: *Kept) Sink {
        return .{ .context = self, .take = take };
    }

    fn take(context: *anyopaque, _: u64, bytes: []u8, is_last: bool) void {
        const self: *Kept = @ptrCast(@alignCast(context));
        if (is_last) self.last += 1;
        if (bytes.len == 0) return;
        self.pieces.append(testing.allocator, bytes) catch testing.allocator.free(bytes);
    }

    fn deinit(self: *Kept) void {
        for (self.pieces.items) |bytes| testing.allocator.free(bytes);
        self.pieces.deinit(testing.allocator);
    }
};

test "what is recorded is read again, and a text that comes often is there once" {
    var kept: Kept = .{};
    defer kept.deinit();
    var recorder: Recorder = .{ .allocator = testing.allocator };
    defer recorder.deinit();
    // Nobody records yet.
    recorder.mark(.{ .frame_deleted = .{ .frame = 1 } }, 5);
    recorder.start(.{ .process = 7, .thread = 2, .frames = 3, .others = 4 }, bitsOf(.initMany(&.{ .run_task, .function_call, .resource_finish })), kept.sink());
    try testing.expect(recorder.wants(.run_task) and !recorder.wants(.layout));
    const call: Event = .{ .function_call = .{ .frame = 9, .name = "a function of the page", .url = "https://page.test/script.js", .line = 3, .column = -1 } };
    for (0..3) |i| recorder.span(call, @intCast(100 * i), @intCast(100 * i + 50));
    recorder.span(.run_task, 0, 400);
    // Not asked for.
    recorder.mark(.{ .layout = .{ .frame = 1 } }, 5);
    recorder.stop();
    recorder.mark(.run_task, 500);
    recorder.stop();

    try testing.expectEqual(1, kept.last);
    try testing.expectEqual(1, kept.pieces.items.len);
    const bytes = kept.pieces.items[0];
    try testing.expectEqual(1, std.mem.count(u8, bytes, "https://page.test/script.js"));
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var piece = try Piece.open(bytes, arena.allocator());
    try testing.expectEqual(Whose{ .process = 7, .thread = 2, .frames = 3, .others = 4 }, piece.whose);
    try testing.expectEqual(4, piece.records);
    for (0..3) |i| try testing.expectEqualDeep(Piece.Record{ .event = call, .start_ns = @intCast(100 * i), .duration_ns = 50 }, (try piece.next()).?);
    try testing.expectEqualDeep(Piece.Record{ .event = .run_task, .start_ns = 0, .duration_ns = 400 }, (try piece.next()).?);
    try testing.expectEqual(null, try piece.next());
    // What a process says that is none of these.
    for ([_][]const u8{ "", "short", bytes[0..60], bytes[0 .. bytes.len - 3] }) |wrong| try testing.expectError(error.Malformed, readAll(wrong, arena.allocator()));
}

fn readAll(bytes: []const u8, arena: Allocator) Piece.Error!void {
    var piece = try Piece.open(bytes, arena);
    while (try piece.next()) |_| {}
}

test "a recorder holds a piece and no more" {
    var kept: Kept = .{};
    defer kept.deinit();
    var recorder: Recorder = .{ .allocator = testing.allocator };
    defer recorder.deinit();
    recorder.start(.{ .process = 1, .thread = 1, .frames = 0, .others = 0 }, std.math.maxInt(u64), kept.sink());
    for (0..10_000) |i| recorder.mark(.{ .resource_data = .{ .request = i, .frame = 1, .length = i } }, @intCast(i));
    try testing.expect(recorder.records.items.len < piece_size);
    recorder.stop();
    var records: usize = 0;
    for (kept.pieces.items) |bytes| {
        try testing.expect(bytes.len < 2 * piece_size);
        records += Piece.countOf(bytes).records;
    }
    try testing.expectEqual(10_000, records);
    try testing.expectEqual(0, recorder.records.capacity);
}
