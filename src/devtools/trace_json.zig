//! A trace as the text that its readers know: the Trace Event Format's JSON, which Chrome's DevTools, Perfetto and Lighthouse
//! open (GitHub #415). Each record's shape is the one that Chrome 160.0.8195.19 gives it (evidence: trace/ in
//! wpt-results/lanes/cmds1/t65-client/evidence/), and what Crane has not is left out: how long a thread had the processor, a number for each call
//! that made something happen.
//!
//! The times are microseconds of the machine's monotonic clock.

const std = @import("std");
const trace = @import("dom").trace;
const categories = @import("trace_categories.zig");
const fetch_observer = @import("fetch_observer.zig");
const frames = @import("frames.zig");
const ids = @import("ids.zig");
const Compiled = @import("json_rpc.zig").Compiled;

const invariant = @import("invariant");

const Allocator = std.mem.Allocator;
const Named = categories.Named;

/// Writes the records of one piece after another, each behind a comma but the first.
pub const Writer = struct {
    json: Compiled,
    /// The browser's own thread, which some records are told from whoever wrote them.
    browser: Thread,
    count: usize = 0,
    pairs: u64 = 0,

    pub const Thread = struct { process: u64, thread: u64 };

    pub fn init(allocator: Allocator, browser: Thread) Writer {
        return .{ .json = .{ .allocator = allocator }, .browser = browser };
    }

    pub fn deinit(self: *Writer) void {
        self.json.deinit();
    }

    /// The records of `piece`. What is no record ends it: `error.Malformed`, with those before it written.
    pub fn records(self: *Writer, piece: *trace.Piece) trace.Piece.Error!void {
        while (try piece.next()) |record| try self.one(&piece.whose, &record);
    }

    /// The name of a process or of one of its threads, which the readers show.
    ///
    /// "CrBrowserMain" and "CrRendererMain" are words of the format, like the names of a protocol's headers: it is by them that
    /// DevTools, Perfetto and Lighthouse know which thread runs the pages. They say what the thread does, and nothing of whose
    /// browser it is.
    pub fn name(self: *Writer, of: Thread, what: enum { process_name, thread_name }, text: []const u8) Allocator.Error!void {
        try self.next();
        try self.json.write(.{ .args = .{ .name = text }, .cat = "__metadata", .name = @tagName(what), .ph = "M", .pid = of.process, .tid = if (what == .process_name) 0 else of.thread, .ts = 0 });
    }

    /// The first record of a trace: `list` has the page's frames, or is null for a trace of the whole browser.
    pub fn started(self: *Writer, at_ns: i64, list: ?[]const Frame) Allocator.Error!void {
        const at: At = .{ .whose = self.browser, .start_ns = at_ns, .duration_ns = 0 };
        if (list) |all| try self.write(at, categories.started, .{ .data = .{ .persistentIds = true, .frames = all } }) else try self.write(at, categories.started, Nothing{});
    }

    fn next(self: *Writer) Allocator.Error!void {
        if (self.count != 0) try self.json.byte(',');
        self.count += 1;
    }

    const At = struct { whose: Thread, start_ns: i64, duration_ns: i64 };

    fn write(self: *Writer, at: At, named: Named, args: anytype) Allocator.Error!void {
        const ts = @divFloor(at.start_ns, std.time.ns_per_us);
        try self.next();
        switch (named.phase) {
            .complete => try self.json.write(.{ .args = args, .cat = named.categories, .dur = @divFloor(at.start_ns + at.duration_ns, std.time.ns_per_us) - ts, .name = named.name, .ph = "X", .pid = at.whose.process, .tid = at.whose.thread, .ts = ts }),
            .instant, .mark => try self.json.write(.{ .args = args, .cat = named.categories, .name = named.name, .ph = if (named.phase == .instant) "I" else "R", .pid = at.whose.process, .s = "t", .tid = at.whose.thread, .ts = ts }),
            // (It is written with the profile that it is of: `samples`.)
            .sample => invariant.fail(@src(), "a sample is not written as one record"),
            .pair => {
                self.pairs += 1;
                var buffer: [24]u8 = undefined;
                const id = std.fmt.bufPrint(&buffer, "0x{x}", .{self.pairs}) catch |err| invariant.unexpected(err, @src());
                try self.json.write(.{ .args = args, .cat = named.categories, .id2 = .{ .local = id }, .name = named.name, .ph = "b", .pid = at.whose.process, .tid = at.whose.thread, .ts = ts });
                try self.next();
                try self.json.write(.{ .args = Nothing{}, .cat = named.categories, .id2 = .{ .local = id }, .name = named.name, .ph = "e", .pid = at.whose.process, .tid = at.whose.thread, .ts = @divFloor(at.start_ns + at.duration_ns, std.time.ns_per_us) });
            },
        }
    }

    /// Null: there is none, or it is no JSON, whatever a page's process says that it is.
    fn raw(self: *Writer, text: []const u8) Allocator.Error!?Raw {
        if (text.len == 0) return null;
        return if (std.json.validate(self.json.allocator, text)) |is_json| (if (is_json) .{ .text = text } else null) else |_| error.OutOfMemory;
    }

    fn one(self: *Writer, whose: *const trace.Whose, record: *const trace.Piece.Record) Allocator.Error!void {
        var names: Names = .{ .whose = whose };
        const page: At = .{ .whose = .{ .process = whose.process, .thread = whose.thread }, .start_ns = record.start_ns, .duration_ns = record.duration_ns };
        // What Chrome's browser process tells: the page does not know of its own frames' commits, nor who asks for its document.
        const browser: At = .{ .whose = self.browser, .start_ns = record.start_ns, .duration_ns = record.duration_ns };
        var named = categories.named(record.event);
        switch (record.event) {
            .run_task => try self.write(page, named, Nothing{}),
            .parse_html => |e| try self.write(page, named, .{ .beginData = .{ .frame = names.frame(e.frame), .startLine = e.start_line, .url = e.url }, .endData = .{ .endLine = e.end_line } }),
            .evaluate_script => |e| try self.write(page, named, .{ .data = .{ .columnNumber = e.column, .frame = names.frame(e.frame), .lineNumber = e.line, .url = e.url } }),
            .evaluate_module => |e| try self.write(page, named, .{ .data = .{ .frame = names.frame(e.frame), .url = e.url }, .fileName = e.url }),
            .function_call => |e| try self.write(page, named, .{ .data = .{ .columnNumber = e.column, .frame = names.frame(e.frame), .functionName = e.name, .lineNumber = e.line, .url = e.url } }),
            .compile_script, .compile_module => |e| try self.write(page, named, .{ .data = .{ .columnNumber = e.column, .lineNumber = e.line, .url = e.url }, .fileName = e.url }),
            .timer_install => |e| try self.write(page, named, .{ .data = .{ .frame = names.frame(e.frame), .singleShot = e.single_shot, .timeout = e.timeout_ms, .timerId = e.timer } }),
            .timer_remove, .timer_fire => |e| try self.write(page, named, .{ .data = .{ .frame = names.frame(e.frame), .timerId = e.timer } }),
            .request_animation_frame, .cancel_animation_frame, .fire_animation_frame, .cancel_idle_callback => |e| try self.write(page, named, .{ .data = .{ .frame = names.frame(e.frame), .id = e.id } }),
            .request_idle_callback => |e| try self.write(page, named, .{ .data = .{ .frame = names.frame(e.frame), .id = e.id, .timeout = e.timeout_ms } }),
            .fire_idle_callback => |e| try self.write(page, named, .{ .data = .{ .allottedMilliseconds = e.allotted_ms, .frame = names.frame(e.frame), .id = e.id, .timedOut = e.timed_out } }),
            .event_dispatch => |e| try self.write(page, named, .{ .data = .{ .type = e.type } }),
            .console_time => |e| {
                named.name = e.name;
                try self.write(page, named, Nothing{});
            },
            .time_stamp => |e| try self.write(page, named, .{ .data = .{ .frame = names.frame(e.frame), .message = e.message, .name = e.message } }),
            .minor_gc, .major_gc => |e| try self.write(page, named, .{ .usedHeapSizeAfter = e.after, .usedHeapSizeBefore = e.before }),
            .profile, .profile_chunk => |e| if (try self.raw(e.data)) |data| {
                var buffer: [24]u8 = undefined;
                const id = std.fmt.bufPrint(&buffer, "0x{x}", .{e.id}) catch |err| invariant.unexpected(err, @src());
                try self.next();
                try self.json.write(.{ .args = .{ .data = data }, .cat = named.categories, .id = id, .name = named.name, .ph = "P", .pid = page.whose.process, .tid = page.whose.thread, .ts = @divFloor(page.start_ns, std.time.ns_per_us) });
            },
            .update_style, .layout => |e| try self.write(page, named, .{ .beginData = .{ .frame = names.frame(e.frame) } }),
            .user_measure => |e| {
                named.name = e.name;
                try self.write(page, named, .{ .startTime = e.start_ms });
            },
            .user_mark => |e| {
                named.name = e.name;
                try self.write(page, named, .{ .data = .{ .startTime = e.start_ms } });
            },
            .screenshot => |e| {
                const encoder = std.base64.standard.Encoder;
                const text = try self.json.allocator.alloc(u8, encoder.calcSize(e.file.len));
                defer self.json.allocator.free(text);
                try self.write(browser, named, .{ .expected_display_time = @divFloor(record.start_ns, std.time.ns_per_us), .frame_sequence = e.number, .snapshot = encoder.encode(text, e.file), .source_id = 1 });
            },
            .navigation_start => |e| try self.write(page, named, .{ .data = .{ .documentLoaderURL = e.url, .isLoadingMainFrame = e.is_main, .isOutermostMainFrame = e.is_main, .navigationId = names.navigation(e.navigation) }, .frame = names.frame(e.frame) }),
            .first_paint, .first_contentful_paint => |e| try self.write(page, named, .{ .data = .{ .navigationId = names.navigation(e.navigation) }, .frame = names.frame(e.frame) }),
            .largest_contentful_paint => |e| try self.write(page, named, .{ .data = .{ .candidateIndex = e.index, .isMainFrame = e.is_main, .isOutermostMainFrame = e.is_main, .navigationId = names.navigation(e.navigation), .nodeId = e.node, .nodeName = e.name, .size = e.size, .type = if (e.is_picture) "image" else "text" }, .frame = names.frame(e.frame) }),
            .load_moment => |e| try self.write(page, categories.momentNamed(e.what), .{ .frame = names.frame(e.frame) }),
            .frame_started_loading => |e| try self.write(page, named, .{ .frame = names.frame(e.frame) }),
            .commit_load => |e| try self.write(page, named, .{ .data = .{ .frame = names.frame(e.frame), .isMainFrame = e.frame == e.page, .isOutermostMainFrame = e.frame == e.page, .name = e.name, .page = names.page(e.page), .url = e.url } }),
            .mark_dom_content => |e| try self.write(page, named, .{ .data = .{ .frame = names.frame(e.frame), .isMainFrame = e.frame == e.page, .isOutermostMainFrame = e.frame == e.page, .page = names.page(e.page) } }),
            .mark_load => |e| try self.write(page, named, .{ .data = .{ .frame = names.frame(e.frame), .isMainFrame = e.frame == e.page, .isOutermostMainFrame = e.frame == e.page, .page = names.page(e.page) } }),
            .frame_committed => |e| try self.write(browser, named, .{ .data = Frame{
                .frame = names.frame(e.frame),
                .isInPrimaryMainFrame = e.parent == 0,
                .isOpaqueOrigin = e.is_opaque,
                .isOutermostMainFrame = e.parent == 0,
                .name = e.name,
                .parent = if (e.parent == 0) null else names.page(e.parent),
                .processId = whose.process,
                .url = withoutFragment(e.url),
            } }),
            .frame_deleted => |e| try self.write(browser, named, .{ .data = .{ .frame = names.frame(e.frame) } }),
            .resource_will_send => |e| try self.write(browser, named, .{ .data = .{ .requestId = names.request(e.request) } }),
            .resource_send => |e| try self.write(page, named, .{ .data = .{ .frame = names.frame(e.frame), .priority = e.priority, .requestId = names.request(e.request), .requestMethod = e.method, .resourceType = e.type, .url = e.url } }),
            .resource_response => |e| try self.write(page, named, .{ .data = .{
                .connectionId = e.connection,
                .connectionReused = e.reused,
                .encodedDataLength = e.head_size,
                .frame = names.frame(e.frame),
                .fromCache = e.from_cache,
                .fromServiceWorker = e.from_worker,
                .headers = try self.raw(e.headers),
                .mimeType = e.mime_type,
                .protocol = e.protocol,
                .requestId = names.request(e.request),
                .responseTime = e.received_ms,
                .statusCode = e.status,
                .timing = try self.raw(e.timing),
            } }),
            .resource_data => |e| try self.write(page, named, .{ .data = .{ .encodedDataLength = e.length, .frame = names.frame(e.frame), .requestId = names.request(e.request) } }),
            .resource_finish => |e| {
                const finished: ?f64 = if (e.failed) null else @as(f64, @floatFromInt(record.start_ns)) / std.time.ns_per_s;
                try self.write(page, named, .{ .data = .{ .decodedBodyLength = e.decoded, .didFail = e.failed, .encodedDataLength = e.encoded, .finishTime = finished, .requestId = names.request(e.request) } });
            },
        }
    }
};

/// `.{}` would be an empty list.
const Nothing = struct {};

/// Text that is JSON already.
const Raw = struct {
    text: []const u8,

    /// pub: it is how Compiled and std's Stringify know a type that writes itself.
    pub fn jsonStringify(self: Raw, out: anytype) !void {
        try out.print("{s}", .{self.text});
    }
};

/// A frame that a page has, as the trace names it.
pub const Frame = struct {
    frame: []const u8,
    isInPrimaryMainFrame: bool,
    isOpaqueOrigin: bool,
    isOutermostMainFrame: bool,
    name: []const u8,
    parent: ?[]const u8 = null,
    processId: u64,
    url: []const u8,
};

pub fn withoutFragment(url: []const u8) []const u8 {
    return url[0 .. std.mem.indexOfScalar(u8, url, '#') orelse url.len];
}

/// The ids of a record as clients know them.
const Names = struct {
    whose: *const trace.Whose,
    of_frame: ids.Token = undefined,
    of_page: ids.Token = undefined,
    of_navigation: ids.Token = undefined,
    of_request: [48]u8 = undefined,

    fn frame(self: *Names, id: u64) []const u8 {
        self.of_frame = ids.frameId(self.whose.frames, id);
        return self.of_frame.slice();
    }

    /// Beside `frame`: another one.
    fn page(self: *Names, id: u64) []const u8 {
        self.of_page = ids.frameId(self.whose.frames, id);
        return self.of_page.slice();
    }

    fn navigation(self: *Names, id: u64) []const u8 {
        self.of_navigation = frames.loaderTokenOf(self.whose.others, id);
        return self.of_navigation.slice();
    }

    fn request(self: *Names, id: u64) []const u8 {
        return fetch_observer.requestIdTextFor(self.whose.others, id, &self.of_request);
    }
};
