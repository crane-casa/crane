//! Lane mcp1: Crane's MCP server driven as an MCP client drives it -
//! initialize, then tools/list and tools/call - against a Browser on its own
//! thread, with one page (the host's first), every allocation leak-checked.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const devtools = @import("devtools");
const mcp = devtools.mcp;
const give_up = @import("give_up");
const page_ways = @import("page_ways.zig");

const LeakChecked = @import("root").poisoning.DebugAllocator(.{ .thread_safe = true });

pub const Harness = struct {
    gpa: LeakChecked = .init,
    host: *browser_mod.BrowserHost = undefined,
    server: *devtools.Server = undefined,
    mcp_server: *mcp.server.McpServer = undefined,
    arena: std.heap.ArenaAllocator = undefined,
    next_id: u32 = 1,
    /// The server's flags (chrome-devtools-mcp's command line).
    options: mcp.server.Options = .{},
    /// The browser the server drives.
    config: browser_mod.BrowserConfig = .{},
    /// With `.processes` there is no `host` (`browserHost`), and `profile` is the browser context's. Null: as the run has them.
    way: ?page_ways.Way = null,
    /// The test ends those processes itself, by signals (tests/test_runner/runner.zig).
    ends_on_purpose: bool = false,
    profile: *browser_mod.Profile = undefined,
    /// The address of the command line, which the first page goes to: before the server starts, as `crane --mcp` has it, or behind it, as
    /// `crane --mcp-port` has it. With `.processes` the server itself opens it as it starts, for both.
    first: ?struct { url: []const u8, goes: enum { before_server, behind_server } } = null,

    fn goToFirst(self: *Harness) !void {
        const Go = struct {
            url: []const u8,
            err: ?anyerror = null,

            fn run(context: ?*anyopaque, browser: *browser_mod.Browser) void {
                const go: *@This() = @ptrCast(@alignCast(context.?));
                browser.navigateTraversable(browser.hostTraversableId().?, go.url) catch |err| {
                    go.err = err;
                };
            }
        };
        var go: Go = .{ .url = self.first.?.url };
        try self.host.call(&go, Go.run);
        if (go.err) |err| return err;
    }

    pub fn start(self: *Harness) !void {
        const allocator = self.gpa.allocator();
        self.arena = .init(allocator);
        // (The address of the command line is this process's page's.)
        if (self.way == null) self.way = if (self.first != null) .threads else page_ways.ofFixtures();
        // The host's first page is the one page there is.
        switch (self.way.?) {
            .threads => {
                self.host = try browser_mod.BrowserHost.start(allocator, self.config);
                if (self.first) |first| if (first.goes == .before_server) try self.goToFirst();
                self.server = try devtools.Server.start(allocator, .{ .default_host = self.host, .stop_wait_ms = 1, .context_config = self.config });
                if (self.first) |first| if (first.goes == .behind_server) try self.goToFirst();
            },
            .processes => {
                self.profile = try browser_mod.Profile.create(allocator, .{});
                self.server = try devtools.Server.start(allocator, page_ways.patient(.{ .page_processes = page_ways.program(true, .{ .arguments = if (self.ends_on_purpose) &.{ "--type=page", "--ends-on-purpose" } else &.{"--type=page"} }), .first_window = if (self.first) |first| .{ .url = first.url } else .{}, .default_profile = self.profile, .context_config = self.config }));
            },
        }
        self.mcp_server = try mcp.server.McpServer.createWith(allocator, self.server, self.options);
        _ = try self.send("initialize", "{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"test\",\"version\":\"1\"}}");
    }

    pub fn stop(self: *Harness) void {
        self.mcp_server.destroy();
        self.server.stop();
        switch (self.way.?) {
            .threads => self.host.stop(),
            .processes => self.profile.release(),
        }
        self.arena.deinit();
        testing.expect(self.gpa.deinit() == .ok) catch @panic("leak");
    }

    /// The Browser that the pages are in, for a test that looks into it.
    pub fn browserHost(self: *const Harness) !*browser_mod.BrowserHost {
        return page_ways.inside(browser_mod.BrowserHost, if (self.way == .processes) null else self.host);
    }

    /// The server's session, for this thread alone until `letGo`: the server
    /// reads what the browser says on a thread of its own.
    pub fn hold(self: *Harness) *mcp.session.Session {
        self.mcp_server.watcher.acquire();
        return self.mcp_server.session;
    }

    pub fn letGo(self: *Harness) void {
        self.mcp_server.watcher.release();
    }

    /// A request's parsed answer.
    pub fn send(self: *Harness, method: []const u8, params: []const u8) !std.json.Value {
        const a = self.arena.allocator();
        const id = self.next_id;
        self.next_id += 1;
        const message = try std.fmt.allocPrint(a, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"{s}\",\"params\":{s}}}", .{ id, method, params });
        const answer = (try self.mcp_server.handle(a, message)) orelse return error.NoAnswer;
        return std.json.parseFromSliceLeaky(std.json.Value, a, answer, .{});
    }

    /// tools/list's `tools` array, parsed.
    pub fn listed(self: *Harness) ![]const std.json.Value {
        const answer = try self.send("tools/list", "{}");
        return answer.object.get("result").?.object.get("tools").?.array.items;
    }

    /// The listed definition of tool `name`, if listed.
    pub fn definition(self: *Harness, name: []const u8) !?std.json.Value {
        for (try self.listed()) |d| if (std.mem.eql(u8, d.object.get("name").?.string, name)) return d;
        return null;
    }

    /// A tools/call's JSON-RPC error message, if it was answered with one.
    pub fn callError(self: *Harness, name: []const u8, arguments: []const u8) !?[]const u8 {
        const a = self.arena.allocator();
        const answer = try self.send("tools/call", try std.fmt.allocPrint(a, "{{\"name\":\"{s}\",\"arguments\":{s}}}", .{ name, arguments }));
        const err = answer.object.get("error") orelse return null;
        return err.object.get("message").?.string;
    }

    /// Let the browser's events reach the MCP server for `ms` (what comes
    /// between two calls).
    pub fn settle(self: *Harness, ms: u32) !void {
        var waited: u32 = 0;
        while (waited < ms) : (waited += 10) {
            defer self.letGo();
            _ = try self.hold().client.pump(10 * std.time.ns_per_ms);
        }
    }

    /// Evaluate `expression` in the first page's main world over the MCP
    /// server's own CDP session, outside any tool: what a page's own task
    /// does between two calls, with no tool's wait watching it (a dialog it
    /// opens stays open), at a point the test orders after the last call
    /// rather than at a wall-clock delay that bets the call's waits are over.
    pub fn evaluateBetweenCalls(self: *Harness, expression: []const u8) !void {
        const session = self.hold();
        defer self.letGo();
        const page = session.pages.items[0];
        const params = try std.fmt.allocPrint(self.arena.allocator(), "{{\"expression\":{f}}}", .{std.json.fmt(expression, .{})});
        var response = try session.client.call("Runtime.evaluate", params, page.session_id, give_up.default_ms);
        defer response.deinit();
        if (response.result() == null) return error.EvaluateFailed;
    }

    /// tools/call `name`: its text, and whether it is an error.
    pub fn tool(self: *Harness, name: []const u8, arguments: []const u8) !struct { text: []const u8, is_error: bool } {
        const a = self.arena.allocator();
        const answer = try self.send("tools/call", try std.fmt.allocPrint(a, "{{\"name\":\"{s}\",\"arguments\":{s}}}", .{ name, arguments }));
        const result = answer.object.get("result") orelse return error.NoResult;
        const content = result.object.get("content").?.array.items;
        const is_error = if (result.object.get("isError")) |e| e.bool else false;
        return .{ .text = content[0].object.get("text").?.string, .is_error = is_error };
    }
};
