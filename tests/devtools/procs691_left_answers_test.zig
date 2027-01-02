//! What a client asks of a page that its tab leaves meanwhile is answered by that page, and then the next one has what the command left, or it is asked of the next one.
//! Not both, and not neither: a script for the next documents was missing where it was answered as the tab was left, and was there twice where the browser had heard of the
//! script and not of the answer.
//!
//! No other browser has a page that is left while it runs a script and a client that goes on with the next one by the same session (Chrome 160, Firefox 162.0.2 and Safari
//! 27.3: procs691_left_busy_test.zig).

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const ipc = @import("ipc");
const devtools = @import("devtools");
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const Gate = @import("page_gate.zig").Gate;
const page_ways = @import("page_ways.zig");

const has_processes = platform.capabilities.page_processes != .unsupported;
const patience = give_up.default_ms;

const pages = [_]events.Page{
    .{ "/busy", "<!doctype html><title>busy</title><script>function held() { const ask = new XMLHttpRequest(); ask.open('GET', '/held', false); ask.send() }</script>", "" },
    .{ "/next", "<!doctype html><title>next</title>", "" },
    .{ "/held", "", "" },
};

const counts_itself = "window.given = (window.given ?? 0) + 1";

/// The page's answer to the script above, and what its process says ahead of it: what the browser is to keep for the next page.
const behind_the_state: Gate.Rule = .{ .keeps_from = isAnswer, .closes_at = isAnswer };
const with_the_state: Gate.Rule = .{ .keeps_from = isState, .closes_at = isAnswer };

fn isState(_: std.mem.Allocator, all: []const u8) bool {
    return Gate.isFor(all, .devtools) and std.mem.indexOf(u8, all, counts_itself) != null;
}

fn isAnswer(_: std.mem.Allocator, all: []const u8) bool {
    return Gate.isFor(all, .devtools) and std.mem.indexOf(u8, all, "\"result\":{\"identifier\":") != null;
}

/// The first page, which stands in a script from here on, and has been asked to run one in each document that comes: it has answered, and its answer is held.
const Busy = struct {
    gate: Gate,
    fx: events.Fixture,
    tab: Tab,
    asked: i64,

    fn start(self: *Busy, rule: Gate.Rule, script: []const u8) !void {
        self.gate = .{ .rule = rule };
        self.fx = .{ .own_processes = true, .close_wait_ms = patience, .between = .{ .context = &self.gate, .stand = Gate.stand } };
        try self.fx.start(.{}, &pages);
        errdefer self.stop();
        self.tab = try self.gate.tab(&self.fx);
        try self.tab.go("/busy");
        self.fx.site.hold("/held");
        _ = try self.tab.tell("Runtime.evaluate", .{ .expression = script });
        if (!self.fx.site.awaitAsked("/held")) return error.NeverStood;
        self.gate.holds.store(true, .release);
        self.asked = try self.tab.tell("Page.addScriptToEvaluateOnNewDocument", .{ .source = counts_itself });
        self.gate.closed.waitUncancelable(testing.io);
    }

    fn stop(self: *Busy) void {
        // (The server's end reads all that the page has said.)
        self.gate.openAll();
        self.fx.site.letGo();
        self.fx.stop();
        self.gate.join();
    }
};

test "a script for the next documents whose answer the browser has not heard, as the tab goes on without the page, is there once" {
    if (comptime !has_processes) return error.SkipZigTest;
    var busy: Busy = undefined;
    try busy.start(behind_the_state, "held()");
    defer busy.stop();
    const tab = busy.tab;
    page_ways.setLimits(busy.fx.server, .{ .leave_ms = 1 });
    try tab.goOn(try tab.format("http://localhost:{d}/next", .{busy.fx.site.listener.port()}));
    try tab.expect("1", "window.given");
    // And is taken back by the name that the client has for it.
    const identifier = cdp.stringAt(busy.fx.rec.at(try tab.answerAt(busy.asked)), "result.identifier").?;
    _ = try tab.ok("Page.removeScriptToEvaluateOnNewDocument", .{ .identifier = identifier });
    try tab.goOn("/next");
    try tab.expect("undefined", "window.given");
}

test "what a page answers once its tab is left is heard by nobody" {
    if (comptime !has_processes) return error.SkipZigTest;
    var busy: Busy = undefined;
    try busy.start(with_the_state, "held(); document.title = 'over'");
    defer busy.stop();
    try testing.expect(try isLeft(&busy.fx, busy.tab.target));
    busy.gate.openAll();
    busy.fx.site.letGo();
    // The page says this behind it, to the browser itself.
    const waiting: give_up.Deadline = .default();
    while (!try hasTitle(busy.tab, "over")) {
        try waiting.check("the title that the page's script gives it");
        std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
    }
    try testing.expectEqual(null, busy.fx.rec.responseIndex(busy.asked));
}

fn hasTitle(tab: Tab, title: []const u8) !bool {
    const listed = try Tab.browser(tab.fx).ok("Target.getTargets", .{});
    for (cdp.at(listed, "targetInfos").?.array.items) |info| if (std.mem.eql(u8, cdp.stringAt(info, "targetId").?, tab.target)) return std.mem.eql(u8, cdp.stringAt(info, "title").?, title);
    return error.NoSuchTab;
}

/// The tab's page is left, by the first of the steps by which the server does it: whether it is.
fn isLeft(fx: *events.Fixture, target: []const u8) !bool {
    const Ask = struct {
        target: []const u8,
        is_left: bool = false,
        is_over: std.Io.Event = .unset,

        const Self = @This();
        const Task = struct {
            ask: *Self,

            pub fn run(task: *const Task, server: *devtools.Server) void {
                for (server.target_list.items) |t| if (t.type == .page and t.id.eql(task.ask.target)) {
                    const marker: devtools.renderer_messages.Passed = .{};
                    const keep = t.context.side.remote.?.beLeft(&marker) orelse continue;
                    keep.destroy();
                    task.ask.is_left = true;
                };
                task.ask.is_over.set(testing.io);
            }
        };
    };
    var ask: Ask = .{ .target = target };
    if (!fx.server.postTask(Ask.Task, .{ .ask = &ask })) return error.OutOfMemory;
    ask.is_over.waitUncancelable(testing.io);
    return ask.is_left;
}
