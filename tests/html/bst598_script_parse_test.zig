//! Lane bst598 (GitHub #1369): a large external classic script is parsed by another thread, and the page's own thread only finishes it.
//!
//! Every external script was parsed and compiled as a whole on the page's thread when it was run: 653 M instructions for the 42 scripts of a recorded page,
//! and nothing else happened there meanwhile. A script of 30 KB or more has its text parsed by a thread of the engine's as soon as it is there
//! (engine.scriptStreamBegin), and is ready when that parse has ended.
//!
//! - Counted: the instructions of the page's thread alone for a page with such a script, against the same page with a comment of the same length in its place.
//!   And what the Browser holds of the texts of scripts that have run: nothing.
//! - Said: which scripts are handed over. One that a parser waits for is not: it is compiled at once, in as many turns of the loop as a small one. But one that
//!   the speculative parser has fetched is parsed while the parser waits for a script before it, once, and the element that it is for takes that; and what is
//!   parsed for an element that never comes, or that comes with another encoding, integrity or type, is let go of.
//! - Guarded: what a script does and says is the same whether another thread parsed it or not - its place among the page's other scripts, its errors with
//!   their places, what `import()` in it resolves against - and a page or a Browser that goes while a parse runs leaves nothing behind.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const engine = @import("engine");
const give_up = @import("give_up");
const instruction_count = @import("instruction_count");
const runtime = @import("runtime");
const loop_settle = @import("loop_settle.zig");
const http = @import("module1_http_server.zig");

const page_url = "http://own.test/page.html";

/// A script of at least `size` bytes that does nothing: a library's shapes, whose functions nobody calls. It may run twice in a page.
fn library(size: usize) ![]u8 {
    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(testing.allocator);
    var i: usize = 0;
    while (text.items.len < size) : (i += 1) {
        try text.print(testing.allocator,
            \\var v{d} = {{ a: [1, 2, {d}], b: `t${{{d}}}`, c: /x{d}+/g }};
            \\function f{d}(x, y = {d}) {{ if (x > y) {{ return x - y; }} return f{d}(x + 1, y); }}
            \\var C{d} = class {{ #p = {d}; get p() {{ return this.#p; }} static s() {{ return new C{d}().p; }} }};
            \\
        , .{ i, i, i, i, i, i, i, i, i, i });
    }
    return text.toOwnedSlice(testing.allocator);
}

/// The same in functions, which nobody calls: to run it is to have them, and what it costs besides is its parse.
fn functions(size: usize) ![]u8 {
    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(testing.allocator);
    var i: usize = 0;
    while (text.items.len < size) : (i += 1) {
        try text.print(testing.allocator,
            \\function f{d}(x, y = {d}) {{
            \\  if (x > y) {{ return x - y; }}
            \\  const v = {{ a: [1, 2, {d}], b: `t${{x}}`, c: /x{d}+/g, d: (e) => e + v.a.length }};
            \\  class C {{ #p = {d}; get p() {{ return this.#p; }} static s() {{ return new C().p; }} }}
            \\  for (const k in v) {{ if (k !== 'b') {{ y += v[k].length ?? C.s(); }} }}
            \\  return f{d}(x + 1, y);
            \\}}
            \\
        , .{ i, i, i, i, i, i });
    }
    return text.toOwnedSlice(testing.allocator);
}

/// `library(size)` with `end` after it.
fn libraryThen(size: usize, end: []const u8) ![]u8 {
    const text = try library(size);
    defer testing.allocator.free(text);
    return std.mem.concat(testing.allocator, u8, &.{ text, end });
}

/// A page at `page_url` and what it asks for, from a server that is the Browser's proxy: no real network.
const Page = struct {
    server: *http.Server,
    browser: *browser_mod.Browser,
    routes: []http.Route,

    fn open(allocator: std.mem.Allocator, routes: []const http.Route, text: []const u8) !Page {
        const all = try std.mem.concat(testing.allocator, http.Route, &.{ routes, &.{.{ .path = "/page.html", .body = text, .content_type = "text/html" }} });
        errdefer testing.allocator.free(all);
        const server = try http.Server.start(testing.allocator, all);
        errdefer server.stop();
        var buffer: [64]u8 = undefined;
        const browser = try browser_mod.Browser.init(allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = try server.proxyUrl(&buffer), .no_proxy = "" } } });
        errdefer browser.deinit();
        try browser.navigate(page_url, .window);
        return .{ .server = server, .browser = browser, .routes = all };
    }

    fn close(self: Page) void {
        self.browser.deinit();
        self.server.stop();
        testing.allocator.free(self.routes);
    }

    fn said(self: Page) ![]u8 {
        return (self.browser.current_context orelse return error.NoPage).evaluateScriptToString("seen.join('\\n')", testing.allocator);
    }
};

const listening =
    \\<!doctype html><body><script>
    \\globalThis.seen = [];
    \\addEventListener('error', (e) => { seen.push(e.message + ' at ' + e.filename + ':' + e.lineno + ':' + e.colno); e.preventDefault(); });
    \\addEventListener('DOMContentLoaded', () => seen.push('DOMContentLoaded'));
    \\addEventListener('load', () => seen.push('load'));
    \\globalThis.ran = (what) => seen.push(what + ' ' + document.currentScript?.getAttribute('src') + ' ' + document.readyState);
    \\</script>
;

fn loadAndSettle(routes: []const http.Route, text: []const u8) !void {
    const page = try Page.open(testing.allocator, routes, text);
    defer page.close();
    try loop_settle.settle(page.browser);
}

/// The instructions of this thread for the engine's parse of `text` alone.
fn parseHere(text: []const u8) !u64 {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const loop = browser.event_loop orelse return error.NoEventLoop;
    return instruction_count.ofThisThread(parse, .{ loop.agent, text });
}

fn parse(agent: *engine.Agent, text: []const u8) !void {
    try testing.expect(try engine.parseTextAsScript(agent, text));
}

test "the page's thread does not compile a large script" {
    // Alike but for what there is to parse: a comment of the same length is fetched, decoded and handed to the engine as the script is.
    const code = try functions(1 << 20);
    defer testing.allocator.free(code);
    const comment = try testing.allocator.dupe(u8, code);
    defer testing.allocator.free(comment);
    for (comment) |*c| if (c.* == '*') {
        c.* = '+';
    };
    @memcpy(comment[0..2], "/*");
    @memcpy(comment[comment.len - 2 ..], "*/");

    const parsed_here = try parseHere(code);
    const text = listening ++ "<script src='/big.js' async></script><script>seen.push('after');</script>";
    var counts: [2]u64 = undefined;
    for ([_][]const u8{ comment, code }, &counts) |body, *count| {
        const routes = [_]http.Route{.{ .path = "/big.js", .body = body }};
        count.* = try instruction_count.ofThisThread(loadAndSettle, .{ &routes, text });
    }
    std.debug.print("a page with 1 MB of script: {d} K instructions of its thread, with a comment as long {d} K; the parse alone {d} K\n", .{ counts[1] / 1000, counts[0] / 1000, parsed_here / 1000 });
    // It makes some thousands of functions, and the engine takes over what the other thread has made of them.
    try testing.expect(counts[1] -| counts[0] < parsed_here / 2);
}

test "large scripts run each in its place" {
    const blocking = try libraryThen(200_000, "ran('blocking');");
    defer testing.allocator.free(blocking);
    const deferred = try libraryThen(400_000, "ran('deferred');");
    defer testing.allocator.free(deferred);
    const second = try libraryThen(40_000, "ran('deferred');");
    defer testing.allocator.free(second);
    const ordered = try libraryThen(300_000, "ran('in order');");
    defer testing.allocator.free(ordered);
    const routes = [_]http.Route{
        .{ .path = "/blocking.js", .body = blocking },
        .{ .path = "/deferred.js", .body = deferred },
        .{ .path = "/second.js", .body = second },
        .{ .path = "/small.js", .body = "ran('small');" },
        .{ .path = "/ordered.js", .body = ordered },
        .{ .path = "/last.js", .body = "ran('in order');" },
    };
    const page = try Page.open(testing.allocator, &routes, listening ++
        \\<script src="/deferred.js" defer></script><script src="/second.js" defer></script><script src="/small.js" defer></script>
        \\<script src="/blocking.js"></script><script>seen.push('after it, ' + typeof f0 + ' ' + new C3().p);</script>
        \\<script src="/blocking.js?again"></script>
    );
    defer page.close();
    try loop_settle.settle(page.browser);
    try page.browser.current_context.?.runScript(
        \\seen.push('added');
        \\for (const src of ['/ordered.js', '/last.js']) { const s = document.createElement('script'); s.async = false; s.src = src; document.head.append(s); }
    );
    try loop_settle.settle(page.browser);
    const said = try page.said();
    defer testing.allocator.free(said);
    // The one that is not there is told of to its element alone.
    try testing.expectEqualStrings(
        \\blocking /blocking.js loading
        \\after it, function 3
        \\deferred /deferred.js interactive
        \\deferred /second.js interactive
        \\small /small.js interactive
        \\DOMContentLoaded
        \\load
        \\added
        \\in order /ordered.js complete
        \\in order /last.js complete
    , said);
}

test "the errors of a large script are those of a small one, at their places" {
    const Case = struct { name: []const u8, end: []const u8, says: []const u8 };
    const cases = [_]Case{
        .{ .name = "it throws", .end = "\n  throw new Error('thrown');\n", .says = "Error: thrown at " },
        .{ .name = "a function that it calls throws", .end = "\nfunction late() {\n    null.x;\n}\nlate();", .says = "TypeError: Cannot read properties of null (reading 'x') at " },
        .{ .name = "it does not end", .end = "\nfunction unfinished() {", .says = "SyntaxError: Unexpected end of input at " },
        .{ .name = "it has an error in the middle", .end = "\nvar a = ;\nvar b = 1;\n", .says = "SyntaxError: Unexpected token ';' at " },
        .{ .name = "a name is declared twice", .end = "\nlet twice = 1; let twice = 2;", .says = "SyntaxError: Identifier 'twice' has already been declared at " },
        .{ .name = "letters that take several bytes come before it", .end = "\nvar s = '\u{e9}\u{4e2d}\u{1f600}'; throw new Error(s.length);", .says = "Error: 4 at " },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.name});
        var said: [2][]u8 = undefined;
        var lines: [2]usize = undefined;
        for ([_]usize{ 1_000, 120_000 }, &said, &lines) |size, *got, *count| {
            const text = try libraryThen(size, case.end);
            defer testing.allocator.free(text);
            count.* = std.mem.count(u8, text, "\n");
            const routes = [_]http.Route{.{ .path = "/script.js", .body = text, .content_type = "text/javascript; charset=utf-8" }};
            const page = try Page.open(testing.allocator, &routes, listening ++ "<script src='/script.js' async></script>");
            defer page.close();
            try loop_settle.settle(page.browser);
            got.* = try page.said();
        }
        defer for (said) |got| testing.allocator.free(got);
        try testing.expect(std.mem.indexOf(u8, said[0], case.says) != null);
        // The same, as many lines further down as there are more before it.
        const url = "http://own.test/script.js:";
        const at = (std.mem.indexOf(u8, said[0], url) orelse return error.NoPlace) + url.len;
        const end = std.mem.indexOfScalarPos(u8, said[0], at, ':') orelse return error.NoPlace;
        const line = try std.fmt.parseInt(usize, said[0][at..end], 10);
        const wanted = try std.fmt.allocPrint(testing.allocator, "{s}{d}{s}", .{ said[0][0..at], line + lines[1] - lines[0], said[0][end..] });
        defer testing.allocator.free(wanted);
        try testing.expectEqualStrings(wanted, said[1]);
    }
}

test "import() in a large script resolves against the script" {
    const script = try libraryThen(100_000, "import('./beside.js').then((m) => seen.push(m.default)); function later() { return import('./beside.js'); }");
    defer testing.allocator.free(script);
    const routes = [_]http.Route{
        .{ .path = "/scripts/large.js", .body = script },
        .{ .path = "/scripts/beside.js", .body = "export default 'the one beside the script';" },
    };
    const page = try Page.open(testing.allocator, &routes, listening ++ "<script src='/scripts/large.js' async></script>");
    defer page.close();
    try loop_settle.settle(page.browser);
    try page.browser.current_context.?.runScript("later().then((m) => seen.push('later, ' + m.default));");
    try loop_settle.settle(page.browser);
    const said = try page.said();
    defer testing.allocator.free(said);
    try testing.expect(std.mem.indexOf(u8, said, "\nlater, the one beside the script") != null);
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, said, "the one beside the script"));
}

extern fn crane_test_hold_script_streams(agent: *anyopaque, hold: ?*const runtime.task_sink.Hold) void;
/// How many texts the process's threads parse at a time.
extern fn crane_test_script_stream_slots() usize;
/// How many parses the agent keeps: those that run, and those that somebody has still to take or to let go.
extern fn crane_test_live_script_streams(agent: *anyopaque) usize;

/// Keeps the parses of a Browser's agent back, each on its own thread, until the test lets them go or the page's loop goes to sleep.
const Gate = struct {
    is_open: std.atomic.Value(bool) = .init(false),
    reached: std.atomic.Value(u32) = .init(0),
    hold: runtime.task_sink.Hold = undefined,

    fn close(self: *Gate, browser: *browser_mod.Browser) void {
        self.hold = .{ .context = self, .call = wait };
        crane_test_hold_script_streams(browser.getAgent().?, &self.hold);
    }

    fn open(self: *Gate) void {
        self.is_open.store(true, .release);
    }

    fn wait(context: *anyopaque) void {
        const self: *Gate = @ptrCast(@alignCast(context));
        _ = self.reached.fetchAdd(1, .acq_rel);
        const waiting: give_up.Deadline = .default();
        while (!self.is_open.load(.acquire)) {
            if (!waiting.on("the test to let a parse run")) return;
            std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
        }
    }

    /// EventLoop.before_wait: opened by the first wait that is long, when a parse has been reached.
    fn openForSleep(context: *anyopaque, wait_ns: u64) void {
        const self: *Gate = @ptrCast(@alignCast(context));
        if (wait_ns >= 200 * std.time.ns_per_ms and self.reached.load(.acquire) != 0) self.open();
    }

    /// The loop turns until `count` parses have been reached.
    fn turnUntilReached(self: *Gate, browser: *browser_mod.Browser, count: u32) !void {
        const waiting: give_up.Deadline = .default();
        while (self.reached.load(.acquire) < count) {
            if (!waiting.on("a script to be handed to a parse")) return error.TestUnexpectedResult;
            _ = try browser.runEventLoopBlocking(5);
        }
    }
};

test "a script that a parser waits for is compiled at once, and any other large one is handed over" {
    const script = try libraryThen(60_000, "ran('large');");
    defer testing.allocator.free(script);
    const Case = struct { what: []const u8, page: []const u8, handed_over: u32 };
    const cases = [_]Case{
        .{ .what = "the parser waits for it", .page = "<script src='/large.js'></script>", .handed_over = 0 },
        .{ .what = "and for a second one", .page = "<script src='/large.js'></script><script src='/large2.js'></script>", .handed_over = 0 },
        .{ .what = "the end of the parse waits for it", .page = "<script src='/large.js' defer></script>", .handed_over = 0 },
        .{ .what = "nobody waits for it", .page = "<script src='/large.js' async></script>", .handed_over = 1 },
        .{ .what = "it waits for its turn at the end of the parse", .page = "<script src='/held.js' defer></script><script src='/large.js' defer></script>", .handed_over = 1 },
        .{ .what = "a script adds it", .page = "<script>const s = document.createElement('script'); s.src = '/large.js'; document.head.append(s);</script>", .handed_over = 1 },
        .{ .what = "a small one", .page = "<script src='/small.js' async></script>", .handed_over = 0 },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.what});
        const inner = try std.fmt.allocPrint(testing.allocator, "<!doctype html><body><script>globalThis.seen = []; globalThis.ran = (what) => seen.push(what);</script>{s}", .{case.page});
        defer testing.allocator.free(inner);
        const routes = [_]http.Route{
            .{ .path = "/large.js", .body = script },
            .{ .path = "/large2.js", .body = script, .held = true },
            .{ .path = "/small.js", .body = "ran('small');" },
            .{ .path = "/held.js", .body = "ran('held');", .held = true },
            .{ .path = "/frame.html", .body = inner, .content_type = "text/html" },
        };
        const page = try Page.open(testing.allocator, &routes, listening);
        defer page.close();
        try loop_settle.settle(page.browser);
        var gate: Gate = .{};
        gate.close(page.browser);
        defer crane_test_hold_script_streams(page.browser.getAgent().?, null);
        defer gate.open();
        try page.browser.current_context.?.runScript("const f = document.createElement('iframe'); f.src = '/frame.html'; document.body.append(f);");
        if (case.handed_over != 0) try gate.turnUntilReached(page.browser, case.handed_over);
        if (std.mem.indexOf(u8, case.page, "large2") != null) {
            // The bytes of the second one come once its element has: those that come before are the speculative parser's to hand over (below).
            const turning: give_up.Deadline = .default();
            while (true) {
                const come = try page.browser.current_context.?.evaluateScriptToString("frames[0].document.scripts.length", testing.allocator);
                defer testing.allocator.free(come);
                if (std.mem.eql(u8, come, "3")) break;
                if (!turning.on("the parser to come to the second script")) return error.TestUnexpectedResult;
                _ = try page.browser.runEventLoopBlocking(5);
            }
            page.server.release("/large2.js");
        }
        // No parse of another thread's goes on until here: those that a parser waits for have run without one.
        if (case.handed_over == 0) try loop_settle.settle(page.browser);
        gate.open();
        page.server.release("/held.js");
        try loop_settle.settle(page.browser);
        try testing.expectEqual(case.handed_over, gate.reached.load(.acquire));
        const said = try page.browser.current_context.?.evaluateScriptToString("frames[0].seen.join()", testing.allocator);
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(if (std.mem.indexOf(u8, case.page, "large2") != null) "large,large" else if (std.mem.indexOf(u8, case.page, "held") != null) "held,large" else if (std.mem.indexOf(u8, case.page, "small") != null) "small" else "large", said);
    }
}

/// A frame's page whose parser waits for a script that the server holds back, while the speculative parser goes on.
const Waiting = struct {
    page: Page,
    gate: *Gate,

    fn agent(self: Waiting) *anyopaque {
        return self.page.browser.getAgent().?;
    }

    /// Turns the loop until `count` scripts have been handed to a parse.
    fn turnUntilHandedOver(self: Waiting, count: u32) !void {
        try self.gate.turnUntilReached(self.page.browser, count);
    }

    /// Turns the loop until the parses that the agent keeps have ended.
    fn turnUntilEnded(self: Waiting) !void {
        self.gate.open();
        const waiting: give_up.Deadline = .default();
        const loop = self.page.browser.event_loop.?;
        while (loop.sink.sourceCount() != 0) {
            if (!waiting.on("the end of a parse")) return error.TestUnexpectedResult;
            _ = try self.page.browser.runEventLoopBlocking(5);
        }
    }

    fn goOn(self: Waiting) !void {
        self.page.server.release("/first.js");
        try loop_settle.settle(self.page.browser);
    }

    /// Turns the loop until the agent keeps no parse. The loop does not wait for one that was let go of while it ran, and which goes when its thread is through.
    fn turnUntilNoneIsKept(self: Waiting) !void {
        const waiting: give_up.Deadline = .default();
        while (crane_test_live_script_streams(self.agent()) != 0) {
            if (!waiting.on("the last parse to be let go of")) return error.TestUnexpectedResult;
            _ = try self.page.browser.runEventLoopBlocking(5);
        }
    }

    fn said(self: Waiting, expression: []const u8) ![]u8 {
        return self.page.browser.current_context.?.evaluateScriptToString(expression, testing.allocator);
    }
};

test "a script that the speculative parser fetched is parsed before the parser comes to it, once" {
    const script = try libraryThen(60_000, "ran('large');");
    defer testing.allocator.free(script);
    const Case = struct { what: []const u8, before: []const u8 = "", behind: []const u8, held: bool = false, begun: u32 = 1, says: []const u8 = "first,large,after" };
    const cases = [_]Case{
        .{ .what = "the parser waits for it when it comes", .behind = "<script src='/large.js'></script>" },
        .{ .what = "it is another origin's", .behind = "<script src='http://other.test/large.js'></script>" },
        // Needed at once: the parse that has not ended is let go of, and the script is compiled where it runs.
        .{ .what = "and its parse has not ended", .behind = "<script src='/large.js'></script>", .held = true },
        .{ .what = "nobody waits for it", .behind = "<script src='/large.js' async></script>", .says = "first,after,large" },
        .{ .what = "nor has its parse ended", .behind = "<script src='/large.js' async></script>", .held = true, .says = "first,after,large" },
        .{ .what = "two of them", .behind = "<script src='/large.js'></script><script src='/large2.js'></script>", .begun = 2, .says = "first,large,large,after" },
        .{ .what = "a link preloads it, which the parser has come to", .before = "<link rel=preload as=script href='/large.js'>", .behind = "<script src='/large.js'></script>" },
        .{ .what = "a link preloads it, which the speculative parser finds", .behind = "<link rel=preload as=script href='/large.js'><script src='/large.js'></script>" },
        .{ .what = "a link preloads another origin's, asked for as its script is", .before = "<link rel=preload as=script href='http://other.test/large.js' crossorigin>", .behind = "<script src='http://other.test/large.js' crossorigin></script>" },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.what});
        const inner = try std.fmt.allocPrint(testing.allocator, "<!doctype html>{s}<body><script>globalThis.seen = []; globalThis.ran = (what) => seen.push(what);</script><script src='/first.js'></script>{s}<script>seen.push('after');</script>", .{ case.before, case.behind });
        defer testing.allocator.free(inner);
        const routes = [_]http.Route{
            .{ .path = "/first.js", .body = "ran('first');", .held = true },
            .{ .path = "/large.js", .body = script },
            .{ .path = "/large2.js", .body = script },
            .{ .path = "/frame.html", .body = inner, .content_type = "text/html" },
        };
        const page = try Page.open(testing.allocator, &routes, listening);
        defer page.close();
        try loop_settle.settle(page.browser);
        var gate: Gate = .{};
        gate.close(page.browser);
        defer crane_test_hold_script_streams(page.browser.getAgent().?, null);
        defer gate.open();
        const waiting: Waiting = .{ .page = page, .gate = &gate };
        try page.browser.current_context.?.runScript("const f = document.createElement('iframe'); f.src = '/frame.html'; document.body.append(f);");
        try waiting.turnUntilHandedOver(case.begun);
        if (!case.held) try waiting.turnUntilEnded();
        if (case.held and std.mem.indexOf(u8, case.behind, "async") != null) {
            page.server.release("/first.js");
            // The element has come, and waits for the parse.
            const turning: give_up.Deadline = .default();
            while (true) {
                const come = try waiting.said("frames[0].seen.join()");
                defer testing.allocator.free(come);
                if (std.mem.eql(u8, come, "first,after")) break;
                if (!turning.on("the parser to go on")) return error.TestUnexpectedResult;
                _ = try page.browser.runEventLoopBlocking(5);
            }
            gate.open();
        }
        try waiting.goOn();
        const said = try waiting.said("frames[0].seen.join()");
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(case.says, said);
        gate.open();
        try loop_settle.settle(page.browser);
        // No second parse, and none that is kept.
        try testing.expectEqual(case.begun, gate.reached.load(.acquire));
        try waiting.turnUntilNoneIsKept();
    }
}

test "a script that is preloaded once the page has been parsed is not parsed before somebody has a script element for it" {
    const script = try libraryThen(60_000, "ran('large');");
    defer testing.allocator.free(script);
    const routes = [_]http.Route{.{ .path = "/large.js", .body = script }};
    const page = try Page.open(testing.allocator, &routes, listening);
    defer page.close();
    try loop_settle.settle(page.browser);
    var gate: Gate = .{};
    gate.close(page.browser);
    defer crane_test_hold_script_streams(page.browser.getAgent().?, null);
    defer gate.open();
    const context = page.browser.current_context orelse return error.NoPage;
    // Nothing would say when to let go of one that never comes.
    try context.runScript("const link = document.createElement('link'); link.rel = 'preload'; link.as = 'script'; link.href = '/large.js'; link.onload = () => seen.push('preloaded'); document.head.append(link);");
    try loop_settle.settle(page.browser);
    try testing.expectEqual(@as(u32, 0), gate.reached.load(.acquire));
    gate.open();
    try context.runScript("const script = document.createElement('script'); script.src = '/large.js'; document.head.append(script);");
    try loop_settle.settle(page.browser);
    try testing.expectEqual(@as(u32, 1), gate.reached.load(.acquire));
    const said = try page.said();
    defer testing.allocator.free(said);
    try testing.expect(std.mem.endsWith(u8, said, "preloaded\nlarge /large.js complete"));
}

/// A frame whose script `text`, in windows-1252, another thread parses: once its element has come, or `ahead` of that, while the parser waits for a script before it.
fn loadInWindows1252(text: []const u8, ahead: bool) !void {
    const routes = [_]http.Route{
        .{ .path = "/first.js", .body = "ran('first');", .held = true },
        .{ .path = "/large.js", .body = text, .content_type = "text/javascript; charset=windows-1252" },
        .{ .path = "/ahead.html", .body = "<!doctype html><script>globalThis.ran = (what) => parent.seen.push(what);</script><script src='/first.js'></script><script src='/large.js'></script>", .content_type = "text/html" },
        .{ .path = "/after.html", .body = "<!doctype html><script>globalThis.ran = (what) => parent.seen.push(what);</script><script src='/large.js' async></script>", .content_type = "text/html" },
    };
    const page = try Page.open(testing.allocator, &routes, listening);
    defer page.close();
    try loop_settle.settle(page.browser);
    var gate: Gate = .{};
    gate.close(page.browser);
    defer crane_test_hold_script_streams(page.browser.getAgent().?, null);
    defer gate.open();
    const waiting: Waiting = .{ .page = page, .gate = &gate };
    try page.browser.current_context.?.runScript(if (ahead) "const f = document.createElement('iframe'); f.src = '/ahead.html'; document.body.append(f);" else "const f = document.createElement('iframe'); f.src = '/after.html'; document.body.append(f);");
    try waiting.turnUntilHandedOver(1);
    try waiting.turnUntilEnded();
    try waiting.goOn();
    const said = try page.said();
    defer testing.allocator.free(said);
    try testing.expect(std.mem.indexOf(u8, said, "large \u{e9}") != null);
    try testing.expectEqual(@as(u32, 1), gate.reached.load(.acquire));
}

/// A process parses the browser's own style sheet once, for the first page that is laid out: 90 M instructions of a Debug build. Of the two pages above only
/// `ahead`'s has a part that asks for a layout, the speculative parser, which wants to know how wide the frame is (GitHub #2218).
fn layOutOnce() !void {
    const page = try Page.open(testing.allocator, &.{}, listening ++ "<script>seen.push(getComputedStyle(document.body).display, innerWidth > 0);</script>");
    defer page.close();
    try loop_settle.settle(page.browser);
    const said = try page.said();
    defer testing.allocator.free(said);
    try testing.expect(std.mem.indexOf(u8, said, "block\ntrue") != null);
}

fn decodeWindows1252(text: []const u8) !void {
    const encoding_sniffing = @import("html_core").parser.encoding_sniffing;
    testing.allocator.free(try encoding_sniffing.decode(testing.allocator, text, encoding_sniffing.windows_1252));
}

test "a script that is parsed ahead of its element is decoded once" {
    const size = 1 << 20;
    const text = try testing.allocator.alloc(u8, size);
    defer testing.allocator.free(text);
    @memset(text, 0xe9);
    text[0..2].* = "/*".*;
    const end = "*/ran('large \xe9');";
    @memcpy(text[size - end.len ..], end);

    try layOutOnce();
    const decode = try instruction_count.ofThisThread(decodeWindows1252, .{text});
    const at_its_element = try instruction_count.ofThisThread(loadInWindows1252, .{ text, false });
    const ahead = try instruction_count.ofThisThread(loadInWindows1252, .{ text, true });
    std.debug.print("a page with 1 MB of script in windows-1252: {d} K instructions of its thread when it is parsed once its element has come, {d} K when before; to decode it takes {d} K\n", .{ at_its_element / 1000, ahead / 1000, decode / 1000 });
    try testing.expect(ahead < at_its_element + decode / 2);
}

test "of more scripts than may be parsed at a time each has its turn, before the parser comes to it" {
    const script = try libraryThen(60_000, "ran('large');");
    defer testing.allocator.free(script);
    // (Sixteen at most: V8's platform has no more threads.)
    const count = 24;
    const at_a_time = crane_test_script_stream_slots();
    try testing.expect(at_a_time >= 4 and at_a_time < count);
    var routes: [count + 2]http.Route = undefined;
    var paths: [count][16]u8 = undefined;
    var behind: std.ArrayList(u8) = .empty;
    defer behind.deinit(testing.allocator);
    try behind.appendSlice(testing.allocator, "<!doctype html><body><script>globalThis.seen = []; globalThis.ran = (what) => seen.push(what);</script><script src='/first.js'></script>");
    for (&paths, routes[0..count], 0..) |*path, *route, index| {
        route.* = .{ .path = try std.fmt.bufPrint(path, "/large{d}.js", .{index}), .body = script };
        try behind.print(testing.allocator, "<script src='{s}'></script>", .{route.path});
    }
    routes[count] = .{ .path = "/first.js", .body = "ran('first');", .held = true };
    routes[count + 1] = .{ .path = "/frame.html", .body = behind.items, .content_type = "text/html" };
    const page = try Page.open(testing.allocator, &routes, listening);
    defer page.close();
    try loop_settle.settle(page.browser);
    var gate: Gate = .{};
    gate.close(page.browser);
    defer crane_test_hold_script_streams(page.browser.getAgent().?, null);
    defer gate.open();
    const waiting: Waiting = .{ .page = page, .gate = &gate };
    try page.browser.current_context.?.runScript("const f = document.createElement('iframe'); f.src = '/frame.html'; document.body.append(f);");
    // As many run as there may be in a process. All the others are there too, but for the script that the parser waits for.
    try waiting.turnUntilHandedOver(@intCast(at_a_time));
    const fetching: give_up.Deadline = .default();
    while (page.browser.event_loop.?.fetches.?.inFlight() > 1) {
        if (!fetching.on("the scripts")) return error.TestUnexpectedResult;
        _ = try page.browser.runEventLoopBlocking(5);
    }
    gate.open();
    try waiting.turnUntilHandedOver(count);
    try waiting.turnUntilEnded();
    try waiting.goOn();
    const said = try waiting.said("frames[0].seen.join()");
    defer testing.allocator.free(said);
    try testing.expectStringStartsWith(said, "first,large,");
    try testing.expectEqual(@as(usize, count), std.mem.count(u8, said, ",large"));
    try testing.expectEqual(@as(u32, count), gate.reached.load(.acquire));
    try waiting.turnUntilNoneIsKept();
}

test "large modules that come together are parsed at a time, as many as the process has threads for" {
    // A page's modules are there within a few milliseconds of each other, and no more than four of them were parsed by other threads: the page's own parsed the rest.
    const count = 10;
    const at_a_time = crane_test_script_stream_slots();
    if (at_a_time < count) {
        std.debug.print("SKIPPED: this machine has threads for {d} parses alone\n", .{at_a_time});
        return error.SkipZigTest;
    }
    const module = try libraryThen(60_000, "seen.push('module');");
    defer testing.allocator.free(module);
    var routes: [count + 1]http.Route = undefined;
    var paths: [count][16]u8 = undefined;
    var importing: std.ArrayList(u8) = .empty;
    defer importing.deinit(testing.allocator);
    for (&paths, routes[0..count], 0..) |*path, *route, index| {
        route.* = .{ .path = try std.fmt.bufPrint(path, "/large{d}.js", .{index}), .body = module };
        try importing.print(testing.allocator, "import '{s}';", .{route.path});
    }
    routes[count] = .{ .path = "/all.js", .body = importing.items };
    const page = try Page.open(testing.allocator, &routes, listening);
    defer page.close();
    try loop_settle.settle(page.browser);
    var gate: Gate = .{};
    gate.close(page.browser);
    defer crane_test_hold_script_streams(page.browser.getAgent().?, null);
    defer gate.open();
    try page.browser.current_context.?.runScript("seen.length = 0; import('/all.js').then(() => seen.push('all'));");
    try gate.turnUntilReached(page.browser, count);
    gate.open();
    try loop_settle.settle(page.browser);
    const said = try page.said();
    defer testing.allocator.free(said);
    try testing.expectEqual(@as(usize, count), std.mem.count(u8, said, "module\n"));
    try testing.expectStringEndsWith(said, "module\nall");
}

test "what was parsed for a script that never comes, or that comes otherwise, is let go of" {
    const script = try libraryThen(60_000, "ran('large \u{e9}');");
    defer testing.allocator.free(script);
    const add = "const s = document.createElement('script'); s.src = '/large.js'; ";
    // `first`: what the script does that the parser waits for; `above`: and what the page above does before that.
    const Case = struct { what: []const u8, first: []const u8, above: []const u8 = "", says: []const u8, begun: u32 };
    const cases = [_]Case{
        .{ .what = "it never comes", .first = "document.write('<plaintext>');", .says = "", .begun = 1 },
        .{ .what = "it comes in another encoding", .first = "document.write('<plaintext>'); " ++ add ++ "s.charset = 'windows-1252'; document.head.append(s);", .says = "large \u{c3}\u{a9}", .begun = 2 },
        .{ .what = "with an integrity that it has not", .first = "document.write('<plaintext>'); " ++ add ++ "s.integrity = 'sha256-47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU='; document.head.append(s);", .says = "", .begun = 1 },
        // A module's text is parsed as one, by another thread too (sites2_module_parse_test.zig).
        .{ .what = "as a module", .first = "document.write('<plaintext>'); " ++ add ++ "s.type = 'module'; document.head.append(s);", .says = "large \u{e9}", .begun = 2 },
        .{ .what = "the frame goes", .first = "frameElement.remove();", .says = "gone", .begun = 1 },
        .{ .what = "the document is opened again", .first = "ran('first');", .above = "const d = frames[0].document; d.open(); d.write('<p>x</p>'); d.close();", .says = "", .begun = 1 },
    };
    for (cases) |case| for ([_]bool{ false, true }) |held| {
        errdefer std.debug.print("{s}, {s}\n", .{ case.what, if (held) "while it is being parsed" else "once it has been" });
        const routes = [_]http.Route{
            .{ .path = "/first.js", .body = case.first, .held = true },
            .{ .path = "/large.js", .body = script, .content_type = "text/javascript" },
            .{ .path = "/frame.html", .body = "<!doctype html><meta charset=utf-8><body><script>globalThis.seen = []; globalThis.ran = (what) => seen.push(what);</script><script src='/first.js'></script><script src='/large.js'></script>", .content_type = "text/html" },
        };
        const page = try Page.open(testing.allocator, &routes, listening);
        defer page.close();
        try loop_settle.settle(page.browser);
        var gate: Gate = .{};
        gate.close(page.browser);
        defer crane_test_hold_script_streams(page.browser.getAgent().?, null);
        defer gate.open();
        const waiting: Waiting = .{ .page = page, .gate = &gate };
        try page.browser.current_context.?.runScript("const f = document.createElement('iframe'); f.src = '/frame.html'; document.body.append(f);");
        try waiting.turnUntilHandedOver(1);
        if (!held) try waiting.turnUntilEnded();
        if (case.above.len != 0) try page.browser.current_context.?.runScript(case.above);
        page.server.release("/first.js");
        if (held) {
            // As far as the page goes while the parse is held.
            for (0..40) |_| _ = try page.browser.runEventLoopBlocking(5);
            gate.open();
        }
        try loop_settle.settle(page.browser);
        const said = try waiting.said("frames.length ? frames[0].seen.join() : 'gone'");
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(case.says, said);
        try testing.expectEqual(case.begun, gate.reached.load(.acquire));
        try waiting.turnUntilNoneIsKept();
    };
}

test "the parse of a script that the page's policy refuses when its element comes is let go of at once" {
    const script = try libraryThen(60_000, "ran('large');");
    defer testing.allocator.free(script);
    const routes = [_]http.Route{
        .{ .path = "/first.js", .body = "const m = document.createElement('meta'); m.httpEquiv = 'Content-Security-Policy'; m.content = \"script-src 'unsafe-inline'\"; document.head.append(m); ran('first');", .held = true },
        .{ .path = "/large.js", .body = script },
        .{ .path = "/frame.html", .body = "<!doctype html><body><script>globalThis.seen = []; globalThis.ran = (what) => seen.push(what);</script><script src='/first.js'></script><script src='/large.js' onerror=\"ran('refused')\"></script><script>ran('after');</script>", .content_type = "text/html" },
    };
    const page = try Page.open(testing.allocator, &routes, listening);
    defer page.close();
    try loop_settle.settle(page.browser);
    const loop = page.browser.event_loop.?;
    var gate: Gate = .{};
    gate.close(page.browser);
    defer crane_test_hold_script_streams(page.browser.getAgent().?, null);
    defer gate.open();
    const waiting: Waiting = .{ .page = page, .gate = &gate };
    try page.browser.current_context.?.runScript("const f = document.createElement('iframe'); f.src = '/frame.html'; document.body.append(f);");
    try waiting.turnUntilHandedOver(1);
    page.server.release("/first.js");
    // The element has come and its fetch is over, but the task that tells of it has had no turn.
    const turning: give_up.Deadline = .default();
    while (true) {
        const come = try waiting.said("frames[0].document.scripts.length + ' ' + frames[0].seen.join()");
        defer testing.allocator.free(come);
        if (std.mem.eql(u8, come, "3 first") and loop.fetches.?.inFlight() == 0) break;
        if (!turning.on("the page's policy to refuse the script")) return error.TestUnexpectedResult;
        _ = try page.browser.runEventLoopBlocking(0);
    }
    // The parse ends there.
    gate.open();
    const ending: give_up.Deadline = .default();
    while (loop.sink.sourceCount() != 0 or crane_test_live_script_streams(waiting.agent()) != 0) {
        if (!ending.on("the parse to be let go of")) return error.TestUnexpectedResult;
        if (!engine.runEngineTasks(loop.agent)) std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
    }
    try loop_settle.settle(page.browser);
    const said = try waiting.said("frames[0].seen.join()");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("first,refused,after", said);
}

test "a parse that ends while the page's loop sleeps has its script run" {
    const script = try libraryThen(60_000, "ran('large');");
    defer testing.allocator.free(script);
    const routes = [_]http.Route{
        .{ .path = "/large.js", .body = script },
        .{ .path = "/frame.html", .body = "<!doctype html><script src='/large.js'></script>", .content_type = "text/html" },
    };
    const page = try Page.open(testing.allocator, &routes, listening);
    defer page.close();
    try loop_settle.settle(page.browser);
    const loop = page.browser.event_loop.?;
    for ([_][]const u8{
        "const s = document.createElement('script'); s.src = '/large.js'; document.head.append(s);",
        "for (const n of [1, 2]) { const s = document.createElement('script'); s.async = false; s.src = '/large.js'; document.head.append(s); }",
    }, [_]usize{ 1, 2 }) |steps, count| {
        var gate: Gate = .{};
        gate.close(page.browser);
        defer crane_test_hold_script_streams(page.browser.getAgent().?, null);
        loop.before_wait = .{ .context = &gate, .run = Gate.openForSleep };
        defer loop.before_wait = null;
        const script_of_page = try std.fmt.allocPrint(testing.allocator, "seen.length = 0; {{ {s} }}", .{steps});
        defer testing.allocator.free(script_of_page);
        try page.browser.current_context.?.runScript(script_of_page);
        // The loop has work until the script has run: it does not come back from this without it.
        try loop_settle.settle(page.browser);
        try testing.expect(gate.is_open.load(.acquire));
        const said = try page.said();
        defer testing.allocator.free(said);
        try testing.expectEqual(count, std.mem.count(u8, said, "large /large.js complete"));
    }
}

test "a page or a Browser that goes while its script is being parsed leaves nothing" {
    const script = try libraryThen(200_000, "ran('large');");
    defer testing.allocator.free(script);
    const routes = [_]http.Route{
        .{ .path = "/large.js", .body = script },
        .{ .path = "/held.js", .held = true },
        .{ .path = "/other.html", .body = "<!doctype html><script>globalThis.seen = ['the other page'];</script>", .content_type = "text/html" },
    };
    const Way = enum { closes, navigates, removes_the_frame, opens_the_document, moves_the_script };
    const When = enum { it_is_being_parsed, its_parse_has_ended, it_waits_for_its_place };
    for (std.enums.values(Way)) |way| for (std.enums.values(When)) |when| {
        errdefer std.debug.print("{t}, {t}\n", .{ way, when });
        const page = try Page.open(testing.allocator, &routes, listening);
        defer page.close();
        try loop_settle.settle(page.browser);
        var gate: Gate = .{};
        gate.close(page.browser);
        defer gate.open();
        // In order: the second runs after the first, which the server holds back or does not have.
        const in_order = "for (const src of ['{s}', '/large.js']) {{ const s = document.createElement('script'); s.async = false; s.src = src; if (src === '/large.js') s.id = 'large'; document.head.append(s); }}";
        const text = if (way == .removes_the_frame)
            "const f = document.createElement('iframe'); f.srcdoc = '<script async src=\"http://own.test/large.js\"></' + 'script>'; document.body.append(f);"
        else if (when == .it_waits_for_its_place)
            std.fmt.comptimePrint(in_order, .{"/held.js"})
        else
            std.fmt.comptimePrint(in_order, .{"/none.js"});
        try page.browser.current_context.?.runScript(text);
        try gate.turnUntilReached(page.browser, 1);
        if (when != .it_is_being_parsed) {
            gate.open();
            // Told of, queued, delivered: a turn or two each.
            for (0..if (when == .its_parse_has_ended) 1 else 6) |_| _ = try page.browser.runEventLoopBlocking(5);
        }
        const context = page.browser.current_context.?;
        switch (way) {
            .closes => {},
            .navigates => try page.browser.navigate("http://own.test/other.html", .window),
            .removes_the_frame => try context.runScript("document.querySelector('iframe').remove(); seen.push('gone');"),
            .opens_the_document => try context.runScript("const own = seen; document.open(); document.write('<p>written</p>'); document.close(); globalThis.seen = own; seen.push('written ' + document.querySelector('p').textContent);"),
            .moves_the_script => try context.runScript("new Document().append(document.getElementById('large')); seen.push('moved');"),
        }
        // The parse that was held goes on once the page has gone, or as its agent ends.
        gate.open();
        if (way == .closes) continue;
        page.server.release("/held.js");
        try loop_settle.settle(page.browser);
        const said = try page.said();
        defer testing.allocator.free(said);
        const wanted = switch (way) {
            .navigates => "the other page",
            .removes_the_frame => "gone",
            .opens_the_document => "written written",
            .moves_the_script => "moved",
            .closes => unreachable,
        };
        try testing.expect(std.mem.indexOf(u8, said, wanted) != null);
        // A script that left its document before it ran does not run.
        if (way == .moves_the_script and when != .its_parse_has_ended) try testing.expect(std.mem.indexOf(u8, said, "large ") == null);
    };
}

/// The bytes that live through an allocator. Atomic: a Browser's threads share it.
const Counting = struct {
    child: std.mem.Allocator,
    live: std.atomic.Value(isize) = .init(0),

    fn allocator(self: *Counting) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }
    fn note(self: *Counting, before: usize, after: usize) void {
        _ = self.live.fetchAdd(@as(isize, @intCast(after)) - @as(isize, @intCast(before)), .monotonic);
    }
    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        const result = self.child.rawAlloc(len, alignment, ra) orelse return null;
        self.note(0, len);
        return result;
    }
    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) bool {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        if (!self.child.rawResize(memory, alignment, new_len, ra)) return false;
        self.note(memory.len, new_len);
        return true;
    }
    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        const result = self.child.rawRemap(memory, alignment, new_len, ra) orelse return null;
        self.note(memory.len, new_len);
        return result;
    }
    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        self.child.rawFree(memory, alignment, ra);
        self.note(memory.len, 0);
    }
};

test "a script that has run is not kept as text beside the engine's" {
    // Six scripts whose elements stay in the page, small ones and then large ones.
    const of_each = 200_000;
    var held: [2]isize = undefined;
    for ([_]usize{ 1_000, of_each }, &held) |size, *live| {
        const script = try library(size);
        defer testing.allocator.free(script);
        const routes = [_]http.Route{.{ .path = "/script.js", .body = script }};
        var counting: Counting = .{ .child = testing.allocator };
        const page = try Page.open(counting.allocator(), &routes, listening ++
            "<script src='/script.js'></script><script src='/script.js'></script><script src='/script.js'></script><script src='/script.js'></script>" ++
            "<script src='/script.js' defer></script><script src='/script.js' async></script>");
        defer page.close();
        try loop_settle.settle(page.browser);
        live.* = counting.live.load(.monotonic);
    }
    std.debug.print("six scripts of 1 KB: {d} bytes held; of 200 KB: {d}\n", .{ held[0], held[1] });
    try testing.expect(held[1] - held[0] < of_each);
}
