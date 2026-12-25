//! Lane bst598 (GitHub #1369): a large external classic script is parsed by another thread, and the page's own thread only finishes it.
//!
//! Every external script was parsed and compiled as a whole on the page's thread when it was run: 653 M instructions for the 42 scripts of a recorded page,
//! and nothing else happened there meanwhile. A script of 30 KB or more has its text parsed by a thread of the engine's as soon as it is there
//! (engine.scriptStreamBegin), and is ready when that parse has ended.
//!
//! - Counted: the instructions of the page's thread alone for a page with such a script, against the same page with a comment of the same length in its place.
//!   And what the Browser holds of the texts of scripts that have run: nothing.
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

/// A script of at least `size` bytes that does nothing: a library's shapes, whose functions nobody calls.
fn library(size: usize) ![]u8 {
    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(testing.allocator);
    var i: usize = 0;
    while (text.items.len < size) : (i += 1) {
        try text.print(testing.allocator,
            \\var v{d} = {{ a: [1, 2, {d}], b: `t${{{d}}}`, c: /x{d}+/g }};
            \\function f{d}(x, y = {d}) {{ if (x > y) {{ return x - y; }} return f{d}(x + 1, y); }}
            \\class C{d} {{ #p = {d}; get p() {{ return this.#p; }} static s() {{ return new C{d}().p; }} }}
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
    const text = listening ++ "<script src='/big.js'></script><script>seen.push('after');</script>";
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

/// Where `needle` is in `text`, as "line:column".
fn placeOf(buffer: []u8, text: []const u8, needle: []const u8) ![]const u8 {
    const at = std.mem.lastIndexOf(u8, text, needle) orelse return error.NotThere;
    const line_start = if (std.mem.lastIndexOfScalar(u8, text[0..at], '\n')) |newline| newline + 1 else 0;
    return std.fmt.bufPrint(buffer, "{d}:{d}", .{ std.mem.count(u8, text[0..at], "\n") + 1, at - line_start + 1 });
}

test "the errors of a large script are those of a small one, at their places" {
    const Case = struct { name: []const u8, end: []const u8, at: []const u8, message: []const u8 };
    const cases = [_]Case{
        .{ .name = "it throws", .end = "\n  throw new Error('thrown');\n", .at = "new Error", .message = "Uncaught Error: thrown" },
        .{ .name = "a function that it calls throws", .end = "\nfunction late() {\n    null.x;\n}\nlate();", .at = ".x;", .message = "Uncaught TypeError: Cannot read properties of null (reading 'x')" },
        .{ .name = "it does not end", .end = "\nfunction unfinished() {", .at = "", .message = "Uncaught SyntaxError: Unexpected end of input" },
        .{ .name = "it has an error in the middle", .end = "\nvar a = ;\nvar b = 1;\n", .at = ";\nvar b", .message = "Uncaught SyntaxError: Unexpected token ';'" },
        .{ .name = "a name is declared twice", .end = "\nlet twice = 1; let twice = 2;", .at = "twice = 2", .message = "Uncaught SyntaxError: Identifier 'twice' has already been declared" },
        .{ .name = "letters that take several bytes come before it", .end = "\nvar s = '\u{e9}\u{4e2d}\u{1f600}'; throw new Error(s.length);", .at = "", .message = "Uncaught Error: 4" },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.name});
        var said: [2][]u8 = undefined;
        var texts: [2][]u8 = undefined;
        for ([_]usize{ 1_000, 120_000 }, 0..) |size, i| {
            texts[i] = try libraryThen(size, case.end);
            errdefer testing.allocator.free(texts[i]);
            const routes = [_]http.Route{.{ .path = "/script.js", .body = texts[i] }};
            const page = try Page.open(testing.allocator, &routes, listening ++ "<script src='/script.js'></script>");
            defer page.close();
            try loop_settle.settle(page.browser);
            said[i] = try page.said();
        }
        defer for (texts, said) |text, got| {
            testing.allocator.free(text);
            testing.allocator.free(got);
        };
        for (texts, said) |text, got| {
            var buffer: [64]u8 = undefined;
            // Where the place is not the needle's, the small script's column is the one that is wanted, on the last line of the large one.
            const place = if (case.at.len != 0) try placeOf(&buffer, text, case.at) else blk: {
                const column = std.mem.lastIndexOfScalar(u8, std.mem.sliceTo(said[0], '\n'), ':').?;
                break :blk try std.fmt.bufPrint(&buffer, "{d}{s}", .{ std.mem.count(u8, text, "\n") + 1, std.mem.sliceTo(said[0][column..], '\n') });
            };
            const wanted = try std.fmt.allocPrint(testing.allocator, "{s} at http://own.test/script.js:{s}\nDOMContentLoaded\nload", .{ case.message, place });
            defer testing.allocator.free(wanted);
            try testing.expectEqualStrings(wanted, got);
        }
    }
}

test "import() in a large script resolves against the script" {
    const script = try libraryThen(100_000, "import('./beside.js').then((m) => seen.push(m.default)); function later() { return import('./beside.js'); }");
    defer testing.allocator.free(script);
    const routes = [_]http.Route{
        .{ .path = "/scripts/large.js", .body = script },
        .{ .path = "/scripts/beside.js", .body = "export default 'the one beside the script';" },
    };
    const page = try Page.open(testing.allocator, &routes, listening ++ "<script src='/scripts/large.js'></script>");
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
            "const f = document.createElement('iframe'); f.srcdoc = '<script src=\"http://own.test/large.js\"></' + 'script>'; document.body.append(f);"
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
