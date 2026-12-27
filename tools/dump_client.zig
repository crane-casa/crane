//! `--html-dump` (and `--dump-dom`) of pages that are processes of their own (GitHub
//! #691): the browser's process has no page to look at, so it is a DevTools client
//! of its own pages, over a link in this process - as headless Chrome dumps a page
//! (components/headless/command_handler/headless_command_handler.cc: a DevTools session that hears
//! Page.loadEventFired and evaluates the document's outerHTML).
//!
//! What it does is browser_cli.runDump's: each URL in a tab of its own, all at once; each
//! until it is ready or `--timeout` has passed; then their documents in order.
//!
//! TODO(#691): the two Markdown options are runDump's alone yet (`missing`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const platform = @import("platform");
const devtools = @import("devtools");
const browser_cli = @import("browser_cli.zig");
const Client = devtools.mcp.client.Client;
const Response = devtools.mcp.client.Response;
const Options = browser_cli.Options;
const Value = std.json.Value;

/// What `options` ask of the dump that a page of another process does not give yet.
pub fn missing(options: *const Options) ?[]const u8 {
    if (options.html_markdown_negotiate) return "--html-markdown-negotiate";
    if (options.html_markdown_alternate) return "--html-markdown-alternate";
    return null;
}

/// How long a command may take that waits for no page: its page may be at work, but only
/// so long (the devtools server ends the script of one that navigates).
const command_ms: u32 = 30_000;

const Page = struct {
    /// BORROWED from the options.
    requested: []const u8,
    /// OWNED; empty: none was made.
    session: []const u8 = "",
    target: []const u8 = "",
    /// Its navigation failed, by the network's name for it or DevTools', or its process
    /// ended. OWNED.
    failure: ?[]const u8 = null,
    crashed: bool = false,
    /// The answer to its last navigation: its status, whose loader.
    status: u16 = 0,
    /// The loader of the document that is there, and of one that is on its way. OWNED.
    loader: []const u8 = "",
    coming: []const u8 = "",
    /// What the document that is there has reached.
    reached: std.EnumSet(Milestone) = .empty,
    /// `--wait-selector` matches (or does not parse).
    matches: bool = false,
    timed_out: bool = false,
};

const Milestone = enum { load, DOMContentLoaded, networkIdle };

const Run = struct {
    arena: Allocator,
    client: Client,
    options: *const Options,
    pages: []Page,
    /// Every answer, for what is read of them: they go with the run.
    answers: std.ArrayListUnmanaged(Response) = .empty,

    fn pageOf(self: *const Run, session: []const u8) ?*Page {
        return for (self.pages) |*page| {
            if (page.session.len != 0 and std.mem.eql(u8, page.session, session)) break page;
        } else null;
    }

    fn onEvent(context: *anyopaque, method: []const u8, params: Value, session: []const u8) void {
        const self: *Run = @ptrCast(@alignCast(context));
        const page = self.pageOf(session) orelse return;
        self.heard(page, method, params) catch {};
    }

    /// A page whose process has gone answers nothing: nobody waits for it.
    fn fateOf(context: *anyopaque, session: []const u8) devtools.mcp.client.Fate {
        const self: *const Run = @ptrCast(@alignCast(context));
        const page = self.pageOf(session) orelse return .open;
        return if (page.crashed) .crashed else .open;
    }

    /// An event of `page`'s. The top frame's id is its target's.
    fn heard(self: *Run, page: *Page, method: []const u8, params: Value) Allocator.Error!void {
        const is = struct {
            fn is(a: []const u8, b: []const u8) bool {
                return std.mem.eql(u8, a, b);
            }
        }.is;
        if (is(method, "Page.lifecycleEvent")) {
            if (!is(textOf(params, "frameId"), page.target)) return;
            const loader = textOf(params, "loaderId");
            // "init" begins each document's; what comes late of the one before is not its.
            if (is(textOf(params, "name"), "init")) {
                page.loader = try self.arena.dupe(u8, loader);
                page.reached = .empty;
                page.matches = false;
                if (is(page.coming, loader)) page.coming = "";
                return;
            }
            const milestone = std.meta.stringToEnum(Milestone, textOf(params, "name")) orelse return;
            if (is(loader, page.loader)) page.reached.insert(milestone);
        } else if (is(method, "Page.frameStartedNavigating")) {
            if (!is(textOf(params, "frameId"), page.target)) return;
            const kind = textOf(params, "navigationType");
            if (is(kind, "sameDocument") or is(kind, "historySameDocument")) return;
            page.coming = try self.arena.dupe(u8, textOf(params, "loaderId"));
        } else if (is(method, "Network.responseReceived")) {
            if (!is(textOf(params, "type"), "Document") or !is(textOf(params, "frameId"), page.target)) return;
            const response = member(params, "response") orelse return;
            page.status = std.math.cast(u16, numberOf(response, "status")) orelse 0;
        } else if (is(method, "Network.loadingFailed")) {
            // A document that never comes: a download, a 204.
            if (is(textOf(params, "requestId"), page.coming)) page.coming = "";
        } else if (is(method, "Inspector.targetCrashed")) {
            page.crashed = true;
            page.failure = "its process ended (crashed or killed)";
        } else if (is(method, "Page.javascriptDialogOpening")) {
            // Nobody is there to answer: as headless Chrome's own handler does.
            var buffer: [40]u8 = undefined;
            const accept = is(textOf(params, "type"), "beforeunload");
            const answer = std.fmt.bufPrint(&buffer, "{{\"accept\":{}}}", .{accept}) catch unreachable;
            self.client.post("Page.handleJavaScriptDialog", answer, page.session) catch {};
        }
    }

    fn call(self: *Run, page: ?*const Page, method: []const u8, params: []const u8) !*const Response {
        try self.answers.ensureUnusedCapacity(self.arena, 1);
        self.answers.appendAssumeCapacity(try self.client.call(method, params, if (page) |p| p.session else "", command_ms));
        return &self.answers.items[self.answers.items.len - 1];
    }

    /// `method`'s answer, there as long as the run; an error answer is error.Refused.
    fn ask(self: *Run, page: ?*const Page, method: []const u8, params: []const u8) !Value {
        return (try self.call(page, method, params)).result() orelse error.Refused;
    }

    fn print(self: *Run, comptime format: []const u8, arguments: anytype) Allocator.Error![]const u8 {
        return std.fmt.allocPrint(self.arena, format, arguments);
    }

    fn quoted(self: *Run, text: []const u8) Allocator.Error![]const u8 {
        return self.print("{f}", .{std.json.fmt(text, .{})});
    }

    /// `page`'s tab: the first is the window's that the browser opened.
    fn open(self: *Run, page: *Page, is_first: bool) !void {
        const target = if (is_first) first: {
            const infos = member(try self.ask(null, "Target.getTargets", "{\"filter\":[{\"type\":\"page\"}]}"), "targetInfos") orelse return error.NoWindow;
            if (infos != .array or infos.array.items.len == 0) return error.NoWindow;
            break :first textOf(infos.array.items[0], "targetId");
        } else textOf(try self.ask(null, "Target.createTarget", "{\"url\":\"about:blank\"}"), "targetId");
        page.target = try self.arena.dupe(u8, target);
        page.session = try self.arena.dupe(u8, textOf(try self.ask(null, "Target.attachToTarget", try self.print("{{\"targetId\":\"{s}\",\"flatten\":true}}", .{target})), "sessionId"));
        for ([_][]const u8{ "Page.enable", "Network.enable", "Inspector.enable" }) |method| _ = try self.ask(page, method, "{}");
        _ = try self.ask(page, "Page.setLifecycleEventsEnabled", "{\"enabled\":true}");
    }

    fn navigate(self: *Run, page: *Page) !void {
        const response = self.call(page, "Page.navigate", try self.print("{{\"url\":{s}}}", .{try self.quoted(page.requested)})) catch |err| return switch (err) {
            // Said where the event was heard.
            error.PageCrashed => {},
            else => err,
        };
        // The one thing that it refuses: "Cannot navigate to invalid URL".
        const answer = response.result() orelse {
            page.failure = "net::ERR_INVALID_URL";
            return;
        };
        const failure = textOf(answer, "errorText");
        if (failure.len != 0) page.failure = try self.arena.dupe(u8, failure);
    }

    /// Whether `page` can be dumped (browser_cli.DumpRun.ready).
    fn ready(self: *Run, page: *Page) !bool {
        if (page.session.len == 0 or page.failure != null) return true;
        if (page.coming.len != 0) return false;
        const milestone: Milestone = switch (self.options.wait_until) {
            .load => .load,
            .domcontentloaded => .DOMContentLoaded,
            .networkidle => .networkIdle,
        };
        if (!page.reached.contains(milestone) and !page.reached.contains(.load)) return false;
        if (milestone == .networkIdle and !page.reached.contains(.networkIdle)) return false;
        const selector = self.options.wait_selector orelse return true;
        if (page.matches) return true;
        const answer = self.ask(page, "Runtime.evaluate", try self.print("{{\"returnByValue\":true,\"expression\":{s}}}", .{try self.quoted(try self.print("document.querySelector({s}) !== null", .{try self.quoted(selector)}))})) catch |err| return if (err == error.PageCrashed) true else err;
        // Its own error is the selector's.
        if (member(answer, "exceptionDetails") != null) return error.InvalidSelector;
        const value = member(member(answer, "result") orelse return false, "value") orelse return false;
        page.matches = value == .bool and value.bool;
        return page.matches;
    }

    fn allReady(self: *Run) !bool {
        var all = true;
        for (self.pages) |*page| if (!try self.ready(page)) {
            all = false;
        };
        return all;
    }

    /// Until every page is ready, or `--timeout` has passed.
    fn wait(self: *Run) !void {
        const end = platform.monotonicMillis() +| std.math.lossyCast(i64, self.options.timeout_ms);
        // A selector is asked for again as often as this; the rest comes by itself.
        const turn_ms: i64 = if (self.options.wait_selector == null) 1000 else 20;
        while (!try self.allReady()) {
            const left = end - platform.monotonicMillis();
            if (left <= 0) {
                for (self.pages) |*page| page.timed_out = !try self.ready(page);
                return;
            }
            _ = try self.client.pumpNext(@intCast(@min(left, turn_ms) * std.time.ns_per_ms));
        }
    }

    const Dump = struct { text: []const u8, fell_back_to_raw: bool, truncated: bool, url: []const u8 };

    fn dump(self: *Run, page: *const Page, format: browser_cli.DumpFormat) !Dumped {
        return self.dumpOf(page, format, self.options.html_dump_selector, self.options.html_dump_max_bytes);
    }

    const Dumped = union(enum) {
        dump: Dump,
        /// Why there is none (html.document_dump.Error).
        refused: anyerror,
    };

    fn dumpOf(self: *Run, page: *const Page, format: browser_cli.DumpFormat, selector: ?[]const u8, max_bytes: ?usize) !Dumped {
        const o = self.options;
        var text: std.Io.Writer.Allocating = .init(self.arena);
        var json: std.json.Stringify = .{ .writer = &text.writer };
        try json.write(.{
            .format = @tagName(format),
            .selector = selector,
            .maxBytes = max_bytes,
            .withFrames = o.html_with_frames,
            .mode = @tagName(o.html_markdown.mode),
            .links = @tagName(o.html_markdown.links),
            .images = @tagName(o.html_markdown.images),
        });
        const response = self.call(page, "Crane._craneDumpDocument", text.written()) catch |err| switch (err) {
            // It ended after it was ready.
            error.PageCrashed => return .{ .refused = err },
            else => return err,
        };
        const result = response.result() orelse return .{ .refused = refusalOf(response.errorMessage() orelse "") };
        return .{ .dump = .{ .text = textOf(result, "text"), .fell_back_to_raw = isTrue(result, "fellBackToRaw"), .truncated = isTrue(result, "truncated"), .url = textOf(result, "url") } };
    }

    /// `page`'s `--json` object. False: one of its dumps failed.
    fn writeJson(self: *Run, page: *const Page, out: *std.Io.Writer, err_out: *std.Io.Writer, program: []const u8) !bool {
        const formats = self.options.dumpFormats();
        var texts: [browser_cli.max_dump_formats]?[]const u8 = @splat(null);
        var json: browser_cli.JsonPage = .{ .url = page.requested, .requested = page.requested, .status = page.status, .dump_error = null, .timed_out = page.timed_out, .record = null, .texts = &texts, .truncated = false, .fell_back = false };
        for (formats, 0..) |format, i| switch (try self.dump(page, format)) {
            .refused => |why| {
                json.dump_error = browser_cli.dumpErrorName(why);
                break;
            },
            .dump => |dumped| {
                texts[i] = dumped.text;
                json.url = dumped.url;
                json.truncated = json.truncated or dumped.truncated;
                json.fell_back = json.fell_back or dumped.fell_back_to_raw;
            },
        };
        if (json.fell_back) try err_out.print("{s}: {s}: --html-markdown-mode=fit would remove most of the page's text; it is printed raw\n", .{ program, page.requested });
        // The page's crawl signals, whatever the formats: the first line of its links.
        switch (try self.dumpOf(page, .links, null, null)) {
            .refused => {},
            .dump => |links| {
                json.url = links.url;
                var lines = std.mem.splitScalar(u8, links.text, '\n');
                while (lines.next()) |line| {
                    const record = std.json.parseFromSliceLeaky(Value, self.arena, line, .{}) catch continue;
                    if (!std.mem.eql(u8, textOf(record, "kind"), "page")) continue;
                    json.record = record;
                    break;
                }
            },
        }
        try browser_cli.writeJsonObject(self.arena, out, formats, &json);
        return json.dump_error == null;
    }
};

/// The dump's own error by what DevTools says of it (domains/crane_content.zig).
fn refusalOf(message: []const u8) anyerror {
    if (std.mem.eql(u8, message, "No element matches the selector")) return error.NoMatch;
    if (std.mem.eql(u8, message, "The selector is not a valid CSS selector")) return error.InvalidSelector;
    if (std.mem.eql(u8, message, "Document is not available")) return error.NoDocument;
    return error.Refused;
}

fn member(value: Value, name: []const u8) ?Value {
    return if (value == .object) value.object.get(name) else null;
}

fn textOf(value: Value, name: []const u8) []const u8 {
    const found = member(value, name) orelse return "";
    return if (found == .string) found.string else "";
}

fn isTrue(value: Value, name: []const u8) bool {
    const found = member(value, name) orelse return false;
    return found == .bool and found.bool;
}

fn numberOf(value: Value, name: []const u8) i64 {
    const found = member(value, name) orelse return 0;
    return switch (found) {
        .integer => |n| n,
        .float => |n| std.math.lossyCast(i64, n),
        else => 0,
    };
}

/// The dump's exit status, as runDump's: 1 when a page failed.
pub fn run(allocator: Allocator, program: []const u8, options: *const Options, server: *devtools.Server, out: *std.Io.Writer, err_out: *std.Io.Writer) !u8 {
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const link = try server.openLocal();
    defer link.close();
    const urls: []const []const u8 = if (options.url_count == 0) &.{"about:blank"} else options.dumpUrls();
    const pages = try arena.alloc(Page, urls.len);
    for (pages, urls) |*page, url| page.* = .{ .requested = url };
    var self: Run = .{ .arena = arena, .client = .{ .allocator = allocator, .link = link }, .options = options, .pages = pages };
    self.client.sink = .{ .context = &self, .on_event = Run.onEvent, .fate = Run.fateOf };
    defer for (self.answers.items) |*answer| answer.deinit();

    for (pages, 0..) |*page, i| try self.open(page, i == 0);
    for (pages) |*page| if (!std.mem.eql(u8, page.requested, "about:blank")) try self.navigate(page);
    self.wait() catch |err| switch (err) {
        error.InvalidSelector => {
            try err_out.print("{s}: --wait-selector={s}: not a valid CSS selector\n", .{ program, options.wait_selector.? });
            try err_out.flush();
            return 1;
        },
        else => return err,
    };

    var code: u8 = 0;
    const formats = options.dumpFormats();
    for (pages) |*page| {
        if (page.timed_out) try err_out.print("{s}: {s}: not ready after {d} ms; dumping what is there\n", .{ program, page.requested, options.timeout_ms });
        if (page.failure) |name| {
            code = 1;
            if (options.json) try browser_cli.writeJsonFailureOf(out, page.requested, page.timed_out, name) else try err_out.print("{s}: {s}: {s}\n", .{ program, page.requested, name });
            continue;
        }
        if (options.fail_on_http_error and page.status >= 400) {
            code = 1;
            try err_out.print("{s}: {s}: HTTP status {d}\n", .{ program, page.requested, page.status });
        }
        if (options.json) {
            if (!try self.writeJson(page, out, err_out, program)) code = 1;
            continue;
        }
        for (formats) |format| switch (try self.dump(page, format)) {
            .refused => |why| {
                code = 1;
                try browser_cli.writeDumpError(err_out, program, options, page.requested, format, why);
                break;
            },
            .dump => |dumped| {
                if (urls.len > 1) {
                    try out.print("<!-- crane html-dump: {t} {s} -->\n", .{ format, page.requested });
                } else if (formats.len > 1) {
                    try out.print("<!-- crane html-dump: {t} -->\n", .{format});
                }
                try out.writeAll(dumped.text);
                if (dumped.fell_back_to_raw) try err_out.print("{s}: --html-markdown-mode=fit would remove most of the page's text; it is printed raw\n", .{program});
            },
        };
    }
    try out.flush();
    try err_out.flush();
    return code;
}
