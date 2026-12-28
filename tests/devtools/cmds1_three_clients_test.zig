//! Three clients of one MCP server, over HTTP, call tools at random on the two pages of one browser, and one of them may go away in the middle of
//! a call (GitHub #1847). A tool of one client's waits while another client's changes what the server knows: the pages, a page's documents, its
//! messages, its elements, a dialog. Whatever comes of that, each call has its answer, no memory is read that is gone or kept that nobody has
//! (the allocator's part, and the thread checker's), and the server has nothing of a client that has left.
//!
//! The order is chance; what is called is the seed's. For an hour of it the test launcher runs this file again and again, each time with
//! another `--seed`. (chrome-devtools-mcp has one client. Chrome, Firefox and Safari have no MCP server.)

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const browser_mod = @import("browser");
const devtools = @import("devtools");
const HttpServer = devtools.mcp.http.HttpServer;
const LoopbackListener = @import("loopback_listener").LoopbackListener;
const give_up = @import("give_up");

const LeakChecked = @import("root").poisoning.DebugAllocator(.{ .thread_safe = true });
const io = testing.io;

/// The pages, what they load, and what they have in them.
const Site = struct {
    listener: LoopbackListener,
    thread: std.Thread = undefined,
    /// Its connections' threads.
    active: std.atomic.Value(u32) = .init(0),

    const page =
        \\<!doctype html><title>a page</title><script src=/page.js></script><link rel=stylesheet href=/page.css>
        \\<h1>it is there</h1><button id=b onclick="count(1)">more</button><button onclick="alert('so')">says</button><button onclick="open('/b')">opens</button>
        \\<a href=/b>elsewhere</a><form><input id=i value=v><input type=checkbox><select><option>one<option>two</select><input type=file><textarea></textarea></form>
        \\<div id=d></div><iframe src=/frame></iframe>
        \\<script>
        \\  addEventListener('devtoolstooldiscovery', e => e.respondWith?.({ name: 'group', description: 'its tools', tools: [{ name: 'its', description: 'one', inputSchema: { type: 'object', properties: {} }, execute: () => 1 }] }));
        \\  let turns = 0; const its = setInterval(() => { console.log('turn', ++turns, { a: turns }); d.textContent = 'turn ' + turns; if (turns == 9) clearInterval(its); }, 20);
        \\  fetch('/data').then(r => r.text()).then(t => console.info(t));
        \\  setTimeout(() => { throw new Error('one', { cause: new TypeError('why') }) }, 10);
        \\</script>
    ;
    const script = "function count(n) {\n  let sum = n;\n  sum += 1;\n  console.log('sum', sum);\n  return sum;\n}\n";

    fn start(self: *Site) !void {
        self.* = .{ .listener = try .open(.{}) };
        errdefer self.listener.close();
        self.thread = try .spawn(.{}, serve, .{self});
    }

    fn stop(self: *Site) void {
        self.listener.stop();
        self.thread.join();
        self.listener.close();
        while (self.active.load(.acquire) != 0) std.Thread.yield() catch {};
    }

    fn serve(self: *Site) void {
        while (self.listener.accept()) |stream| {
            _ = self.active.fetchAdd(1, .acq_rel);
            const thread = std.Thread.spawn(.{}, answer, .{ self, stream }) catch {
                _ = self.active.fetchSub(1, .acq_rel);
                stream.close(io);
                continue;
            };
            thread.detach();
        }
    }

    fn answer(self: *Site, stream: std.Io.net.Stream) void {
        defer _ = self.active.fetchSub(1, .acq_rel);
        defer stream.close(io);
        answerTo(stream) catch {};
    }

    fn answerTo(stream: std.Io.net.Stream) !void {
        var input: [8192]u8 = undefined;
        var reader = stream.reader(io, &input);
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        var words = std.mem.tokenizeScalar(u8, reader.interface.buffered(), ' ');
        _ = words.next();
        const path = words.next() orelse return;
        const Kind = struct { []const u8, []const u8, []const u8 };
        const kinds = [_]Kind{
            .{ "/a", "text/html", page },
            .{ "/b", "text/html", page },
            .{ "/frame", "text/html", "<!doctype html><title>in it</title><p>in the frame<button>its own</button>" },
            .{ "/page.js", "text/javascript", script },
            .{ "/page.css", "text/css", "button { color: green } @media (min-width: 1px) { a { color: blue } }" },
            .{ "/data", "text/plain", "data" },
        };
        const kind = for (kinds) |one| {
            if (std.mem.eql(u8, one[0], path)) break one;
        } else Kind{ path, "text/plain", "nothing" };
        var output: [512]u8 = undefined;
        var writer = stream.writer(io, &output);
        try writer.interface.print("HTTP/1.1 200 OK\r\nContent-Type: {s}\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ kind[1], kind[2].len, kind[2] });
        try writer.interface.flush();
    }
};

const Fixture = struct {
    gpa: LeakChecked = .init,
    site: Site = undefined,
    host: *browser_mod.BrowserHost = undefined,
    server: *devtools.Server = undefined,
    http: *HttpServer = undefined,
    files: std.testing.TmpDir = undefined,
    /// The absolute path of `files`.
    folder: []const u8 = undefined,
    folder_buffer: [std.fs.max_path_bytes]u8 = undefined,

    fn start(self: *Fixture) !void {
        const allocator = self.gpa.allocator();
        try self.site.start();
        self.files = testing.tmpDir(.{});
        self.folder = self.folder_buffer[0..try self.files.dir.realPathFile(io, ".", &self.folder_buffer)];
        try self.files.dir.writeFile(io, .{ .sub_path = "mock.txt", .data = "mocked" });
        self.host = try .start(allocator, .{});
        self.server = try .start(allocator, .{ .default_host = self.host });
        self.http = try .start(allocator, self.server, .{
            .max_requests_per_connection = 0,
            .max_requests_per_token = 0,
            .mcp = .{ .allow_unrestricted_paths = true, .memory_debugging = true, .category_network_mocks = true, .category_experimental_third_party = true, .experimental_vision = true, .category_webauthn = true, .experimental_structured_content = true },
        });
    }

    fn stop(self: *Fixture) void {
        self.http.stop();
        self.server.stop();
        self.host.stop();
        self.site.stop();
        self.files.cleanup();
        testing.expect(self.gpa.deinit() == .ok) catch @panic("leak");
    }

    /// A request of `session`'s, or of nobody's yet, that has no answer yet.
    fn ask(self: *Fixture, method: []const u8, session: ?[]const u8, body: []const u8, takes_stream: bool) !std.Io.net.Stream {
        const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(self.http.boundPort()) };
        const stream = try address.connect(io, .{ .mode = .stream });
        errdefer stream.close(io);
        var output: [4096]u8 = undefined;
        var writer = stream.writer(io, &output);
        const out = &writer.interface;
        try out.print("{s} /mcp HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\nAuthorization: Bearer {s}\r\nContent-Type: application/json\r\nAccept: application/json{s}\r\nContent-Length: {d}\r\nConnection: close\r\n", .{ method, self.http.boundPort(), self.http.bearerToken(), if (takes_stream) ", text/event-stream" else "", body.len });
        if (session) |id| try out.print("Mcp-Session-Id: {s}\r\nMCP-Protocol-Version: 2025-11-25\r\n", .{id});
        try out.print("\r\n{s}", .{body});
        try out.flush();
        return stream;
    }

    fn read(stream: std.Io.net.Stream, arena: Allocator) ![]const u8 {
        defer stream.close(io);
        var input: [4096]u8 = undefined;
        var reader = stream.reader(io, &input);
        return reader.interface.allocRemaining(arena, .unlimited);
    }

    /// How the pages are, for who reads of a failure.
    fn where(self: *Fixture, arena: Allocator) ![]const u8 {
        const watcher = &self.http.mcp_server.watcher;
        watcher.acquire();
        defer watcher.release();
        const session = self.http.mcp_server.session;
        var out: std.ArrayList(u8) = .empty;
        try out.print(arena, "{d} tools at work, {d} answers waited for\n", .{ session.at_work.items.len, session.client.expected.items.len });
        for (session.pages.items) |page| {
            try out.print(arena, "page {d} {s}, {t}, {t}", .{ page.id, page.url, page.start, page.new_document });
            for ([_]bool{ page.closed, page.closing, page.in_use, page.crashed }, [_][]const u8{ "closed", "closing", "in use", "crashed" }) |is, name| if (is) try out.print(arena, ", {s}", .{name});
            if (page.dialog) |dialog| try out.print(arena, ", asks {s}", .{dialog.message});
            if (page.held_by) |other| try out.print(arena, ", held by {d}", .{other.id});
            try out.append(arena, '\n');
        }
        return out.items;
    }

    /// Whether nobody has anything of the server's session: no tool is at work or waits for an answer, and no page is held.
    fn isIdle(self: *Fixture) bool {
        const watcher = &self.http.mcp_server.watcher;
        watcher.acquire();
        defer watcher.release();
        const session = self.http.mcp_server.session;
        if (session.at_work.items.len != 0 or session.client.expected.items.len != 0 or session.makes_context) return false;
        for (session.pages.items) |page| {
            if (page.held != 0 or page.in_use or page.closing or page.start == .asked or page.watch != null or page.watching_changes != 0 or page.heap_capture != null or page.file_chooser != null) return false;
        }
        return !session.attached;
    }
};

const functions = [_][]const u8{
    "() => document.title",
    "() => count(1)",
    "() => { throw new Error('no') }",
    "() => { location.reload(); return 1 }",
    "() => { location.href = '/b' }",
    "() => { history.pushState(1, '', '/a#there'); return location.href }",
    "() => history.back()",
    "() => alert('it asks')",
    "() => { setTimeout(() => confirm('later'), 5); return 1 }",
    "() => { document.querySelector('iframe')?.remove() }",
    "async () => { await new Promise(d => setTimeout(d, 30)); return 'waited' }",
    "() => fetch('/data').then(r => r.text())",
    "() => { document.body.append('it is there', document.createElement('iframe')) }",
    "() => ({ a: [1, 2, document.body] })",
    "() => { const w = open('/b'); setTimeout(() => w.close(), 30); return 1 }",
};

const Call = struct { u8, []const u8, []const u8 };

/// What a client calls: how likely, the tool, and its arguments, in which @P is a page, @U an element, @N a number, @F a function, @S the site,
/// @D the folder of files and @B yes or no.
const calls = [_]Call{
    .{ 6, "list_pages", "" },
    .{ 3, "select_page", "\"pageId\":@P" },
    .{ 3, "new_page", "\"url\":\"@S/a\",\"timeout\":1000" },
    .{ 1, "new_page", "\"url\":\"@S/b\",\"isolatedContext\":\"its own\",\"timeout\":1000" },
    .{ 1, "new_page", "\"url\":\"http://127.0.0.1:1/\",\"timeout\":1000" },
    .{ 4, "close_page", "\"pageId\":@P" },
    .{ 8, "navigate_page", "\"pageId\":@P,\"url\":\"@S/a\",\"timeout\":1000" },
    .{ 4, "navigate_page", "\"pageId\":@P,\"type\":\"reload\",\"timeout\":1000" },
    .{ 3, "navigate_page", "\"pageId\":@P,\"type\":\"back\",\"timeout\":1000" },
    .{ 1, "resize_page", "\"pageId\":@P,\"width\":400,\"height\":300" },
    .{ 8, "handle_dialog", "\"pageId\":@P,\"action\":\"accept\"" },
    .{ 12, "take_snapshot", "\"pageId\":@P,\"verbose\":@B" },
    .{ 4, "wait_for", "\"pageId\":@P,\"text\":[\"it is there\"],\"timeout\":500" },
    .{ 2, "wait_for", "\"pageId\":@P,\"text\":[\"never\"],\"timeout\":200" },
    .{ 3, "wait_for_event", "\"pageId\":@P,\"timeout\":300,\"events\":[{\"type\":\"console\"}]" },
    .{ 3, "wait_for_event", "\"pageId\":@P,\"timeout\":300,\"events\":[{\"type\":\"element\",\"selector\":\"#never\"},{\"type\":\"text\",\"text\":\"turn 9\"},{\"type\":\"navigation\"}]" },
    .{ 14, "evaluate_script", "\"pageId\":@P,\"timeout\":1000,\"function\":\"@F\"" },
    .{ 3, "evaluate_script", "\"pageId\":@P,\"timeout\":1000,\"args\":[\"@U\"],\"function\":\"e => e.tagName\"" },
    .{ 8, "click", "\"pageId\":@P,\"uid\":\"@U\",\"includeSnapshot\":@B" },
    .{ 1, "click_at", "\"pageId\":@P,\"x\":20,\"y\":20" },
    .{ 3, "hover", "\"pageId\":@P,\"uid\":\"@U\"" },
    .{ 1, "drag", "\"pageId\":@P,\"from_uid\":\"@U\",\"to_uid\":\"@U\"" },
    .{ 2, "fill", "\"pageId\":@P,\"uid\":\"@U\",\"value\":\"one\"" },
    .{ 1, "fill_form", "\"pageId\":@P,\"elements\":[{\"uid\":\"@U\",\"value\":\"one\"},{\"uid\":\"@U\",\"value\":\"two\"}]" },
    .{ 2, "press_key", "\"pageId\":@P,\"key\":\"Tab\"" },
    .{ 2, "type_text", "\"pageId\":@P,\"text\":\"typed\",\"submitKey\":\"Enter\"" },
    .{ 1, "upload_file", "\"pageId\":@P,\"uid\":\"@U\",\"filePaths\":[\"@D/mock.txt\"]" },
    .{ 5, "list_console_messages", "\"pageId\":@P,\"includeStackTraces\":@B,\"includePreservedMessages\":@B" },
    .{ 4, "get_console_message", "\"pageId\":@P,\"msgid\":@N" },
    .{ 3, "list_network_requests", "\"pageId\":@P,\"includePreservedRequests\":@B" },
    .{ 4, "get_network_request", "\"pageId\":@P,\"reqid\":@N" },
    .{ 1, "get_network_request", "\"pageId\":@P,\"reqid\":@N,\"responseFilePath\":\"@D/body-@N\"" },
    .{ 2, "emulate", "\"pageId\":@P,\"colorScheme\":\"dark\",\"viewport\":\"400x300x2,mobile\"" },
    .{ 1, "emulate", "\"pageId\":@P" },
    .{ 4, "set_logpoints", "\"pageId\":@P,\"logpoints\":[\"page.js:4 'at', sum\"]" },
    .{ 1, "set_logpoints", "\"pageId\":@P,\"logpoints\":[]" },
    .{ 3, "get_css_styles", "\"pageId\":@P,\"uid\":\"@U\"" },
    .{ 1, "mock_network", "\"pageId\":@P,\"route\":\"*://*/data\",\"body\":\"@D/mock.txt\"" },
    .{ 1, "remove_network_mock", "\"pageId\":@P" },
    .{ 1, "configure_webauthn", "\"pageId\":@P,\"enabled\":@B" },
    .{ 1, "list_3p_developer_tools", "\"pageId\":@P" },
    .{ 1, "take_heapsnapshot", "\"pageId\":@P,\"filePath\":\"@D/its.heapsnapshot\"" },
    .{ 1, "get_heapsnapshot_summary", "\"filePath\":\"@D/its.heapsnapshot\"" },
    .{ 1, "close_heapsnapshot", "\"filePath\":\"@D/its.heapsnapshot\"" },
    .{ 3, "get_page_markdown", "\"pageId\":@P,\"includeFrames\":@B" },
    .{ 1, "list_page_links", "\"pageId\":@P" },
    .{ 1, "list_downloads", "" },
    // Resources, by their address.
    .{ 2, "crane://pages", "" },
    .{ 2, "crane://pages/@P/document", "" },
    .{ 1, "crane://pages/@P/console", "" },
};

const Client = struct {
    fx: *Fixture,
    random: std.Random.DefaultPrng,
    /// Whether it goes away in the middle of a call, now and then, and comes again as another one.
    leaves: bool,
    count: u32,
    /// Its session's id, while it has one.
    session: ?[32]u8 = null,
    arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    /// The last answer that had elements' ids in it.
    elements: []const u8 = "",
    pages: std.ArrayList(u32) = .empty,
    /// What it asked last, and was told.
    asked: []const u8 = "",
    told: []const u8 = "",
    /// All that it asked, each with the beginning of the answer.
    said: std.ArrayList(u8) = .empty,
    failure: ?anyerror = null,
    /// How the pages were then.
    where: []const u8 = "",

    fn run(self: *Client) void {
        self.play() catch |err| {
            self.failure = err;
        };
    }

    fn play(self: *Client) !void {
        const arena = self.arena.allocator();
        const r = self.random.random();
        for (0..self.count) |_| {
            const session = if (self.session) |id| id else try self.comes();
            self.asked = try self.message(try self.pick());
            const takes_stream = r.boolean();
            const stream = try self.fx.ask("POST", &session, self.asked, takes_stream);
            if (self.leaves and r.uintLessThan(u8, 5) == 0) {
                try io.sleep(.fromMilliseconds(r.uintLessThan(u8, 30)), .awake);
                switch (r.uintLessThan(u8, 3)) {
                    // It reads nothing more. Its session is there still.
                    0 => stream.close(io),
                    // It ends its session, and reads the answer, or does not.
                    1 => {
                        try self.goes();
                        _ = try Fixture.read(stream, arena);
                    },
                    else => {
                        stream.close(io);
                        try self.goes();
                    },
                }
                continue;
            }
            self.told = try Fixture.read(stream, arena);
            const body = if (std.mem.indexOf(u8, self.told, "\r\n\r\n")) |at| self.told[at + 4 ..] else self.told;
            try self.said.print(arena, "  {s}\n    {s}\n", .{ self.asked[@min(self.asked.len, 59)..], body[0..@min(body.len, 160)] });
            try self.look();
        }
        if (self.session != null) try self.goes();
    }

    fn comes(self: *Client) ![32]u8 {
        self.told = try Fixture.read(try self.fx.ask("POST", null, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{}}}", false), self.arena.allocator());
        const name = "mcp-session-id: ";
        const at = (std.ascii.findIgnoreCase(self.told, name) orelse return error.NoSession) + name.len;
        self.session = self.told[at..][0..32].*;
        return self.session.?;
    }

    fn goes(self: *Client) !void {
        const said = try Fixture.read(try self.fx.ask("DELETE", &self.session.?, "", false), self.arena.allocator());
        self.session = null;
        if (std.mem.indexOf(u8, said, " 200 OK") == null) return error.NotLetGo;
    }

    fn pick(self: *Client) !Call {
        const total = comptime blk: {
            var sum: u32 = 0;
            for (calls) |one| sum += one[0];
            break :blk sum;
        };
        var left = self.random.random().uintLessThan(u32, total);
        for (calls) |one| {
            if (left < one[0]) return one;
            left -= one[0];
        }
        return error.NoCall;
    }

    fn message(self: *Client, call: Call) ![]const u8 {
        const arena = self.arena.allocator();
        if (std.mem.startsWith(u8, call[1], "crane:")) return std.fmt.allocPrint(arena, "{{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"resources/read\",\"params\":{{\"uri\":\"{s}\"}}}}", .{try self.fill(call[1])});
        return std.fmt.allocPrint(arena, "{{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{{\"name\":\"{s}\",\"arguments\":{{{s}}}}}}}", .{ call[1], try self.fill(call[2]) });
    }

    /// `text` with something at each @.
    fn fill(self: *Client, text: []const u8) ![]const u8 {
        const arena = self.arena.allocator();
        const r = self.random.random();
        var out: std.Io.Writer.Allocating = .init(arena);
        var i: usize = 0;
        while (i < text.len) : (i += 1) {
            if (text[i] != '@') {
                try out.writer.writeByte(text[i]);
                continue;
            }
            i += 1;
            switch (text[i]) {
                // Mostly one of the two that everybody works on.
                'P' => try out.writer.print("{d}", .{if (self.pages.items.len != 0 and r.uintLessThan(u8, 3) == 0) self.pages.items[r.uintLessThan(usize, self.pages.items.len)] else r.intRangeAtMost(u32, 1, 2)}),
                'U' => try out.writer.writeAll(self.element()),
                'N' => try out.writer.print("{d}", .{r.intRangeAtMost(u32, 1, 12)}),
                'F' => try out.writer.writeAll(functions[r.uintLessThan(usize, functions.len)]),
                'S' => try out.writer.print("http://127.0.0.1:{d}", .{self.fx.site.listener.port()}),
                'D' => try out.writer.writeAll(self.fx.folder),
                'B' => try out.writer.print("{}", .{r.boolean()}),
                else => return error.UnknownPlace,
            }
        }
        return out.written();
    }

    /// One of the elements of its last snapshot.
    fn element(self: *Client) []const u8 {
        const mark = "uid=";
        const many = std.mem.count(u8, self.elements, mark);
        if (many == 0) return "1_1";
        var at: usize = 0;
        for (0..self.random.random().uintLessThan(usize, many) + 1) |_| at = std.mem.indexOfPos(u8, self.elements, at, mark).? + mark.len;
        const end = std.mem.indexOfAnyPos(u8, self.elements, at, " \\\"") orelse self.elements.len;
        return self.elements[at..end];
    }

    /// An answer: it is one, and what it says of pages and elements is for the next calls.
    fn look(self: *Client) !void {
        if (std.mem.indexOf(u8, self.told, "\"jsonrpc\"") == null) return error.NoAnswer;
        // Nothing here takes as long as a tool may wait for a page at most.
        for ([_][]const u8{ "Error: Timeout", "Error: Closed", "Internal error" }) |never| if (std.mem.indexOf(u8, self.told, never) != null) {
            self.where = try self.fx.where(self.arena.allocator());
            return error.WrongAnswer;
        };
        if (std.mem.indexOf(u8, self.told, "uid=") != null) self.elements = self.told;
        const pages = std.mem.indexOf(u8, self.told, "## Pages") orelse return;
        self.pages.clearRetainingCapacity();
        var lines = std.mem.splitSequence(u8, self.told[pages..], "\\n");
        while (lines.next()) |line| {
            const end = std.mem.indexOf(u8, line, ": ") orelse continue;
            try self.pages.append(self.arena.allocator(), std.fmt.parseInt(u32, line[0..end], 10) catch continue);
        }
    }
};

fn play(leaves: bool) !void {
    var fx: Fixture = .{};
    try fx.start();
    defer fx.stop();
    var seeds: std.Random.DefaultPrng = .init(testing.random_seed);
    // The two pages.
    var first: Client = .{ .fx = &fx, .random = .init(0), .leaves = false, .count = 0 };
    defer first.arena.deinit();
    const session = try first.comes();
    for ([_]Call{ .{ 1, "navigate_page", "\"pageId\":1,\"url\":\"@S/a\"" }, .{ 1, "new_page", "\"url\":\"@S/a\"" } }) |call| {
        first.told = try Fixture.read(try fx.ask("POST", &session, try first.message(call), false), first.arena.allocator());
        try first.look();
    }
    try testing.expectEqual(2, first.pages.items.len);
    var clients: [3]Client = undefined;
    for (&clients) |*client| client.* = .{ .fx = &fx, .random = .init(seeds.random().int(u64)), .leaves = leaves, .count = 12 };
    defer for (&clients) |*client| client.arena.deinit();
    var threads: [clients.len]std.Thread = undefined;
    for (&clients, &threads) |*client, *thread| thread.* = try .spawn(.{}, Client.run, .{client});
    for (threads) |thread| thread.join();
    for (&clients, 0..) |*client, i| if (client.failure) |err| {
        for (&clients, 0..) |*each, k| std.debug.print("client {d} asked\n{s}", .{ k, each.said.items });
        std.debug.print("client {d}: {t}\n{s}asked\n{s}\nand was told\n{s}\n", .{ i, err, client.where, client.asked, client.told });
        return err;
    };
    // Another client's tools find the pages as they are.
    first.asked = try first.message(calls[0]);
    first.told = try Fixture.read(try fx.ask("POST", &session, first.asked, false), first.arena.allocator());
    try first.look();
    try testing.expect(first.pages.items.len != 0);
    // The last one has gone: what the others had begun ends, and nothing is left of them.
    try first.goes();
    const waiting: give_up.Deadline = .default();
    while (!fx.isIdle()) {
        try waiting.check("the end of what the clients had begun");
        try io.sleep(.fromMilliseconds(1), .awake);
    }
}

test "three clients that call tools at random on two pages have an answer to each" {
    try play(false);
}

test "three clients that go away in the middle of their calls leave nothing behind" {
    try play(true);
}
