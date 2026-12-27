//! A large module is parsed by another thread, as a large classic script is (bst598_script_parse_test.zig, GitHub #1369): the page's own thread
//! only finishes it. Until then every module was parsed and compiled as a whole on the page's thread, which on the recorded start page of a
//! forum is 23 of 100 of all that this thread does until `load`.
//!
//! - Counted: the instructions of the page's thread for a page with such a module, against the same page with a comment of the same length.
//! - Guarded: a module does and says what it did - its imports and exports, its place among the others, `import.meta`, its errors with their
//!   places, `import()` of it - whether another thread parsed it or not; and a page that goes while a parse runs leaves nothing behind.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const engine = @import("engine");
const instruction_count = @import("instruction_count");
const loop_settle = @import("loop_settle.zig");
const http = @import("module1_http_server.zig");

const page_url = "http://own.test/page.html";

/// At least `size` bytes of functions that nobody calls: what they cost is their parse.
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

/// `functions(size)` between `beginning` and `end`.
fn module(beginning: []const u8, size: usize, end: []const u8) ![]u8 {
    const text = try functions(size);
    defer testing.allocator.free(text);
    return std.mem.concat(testing.allocator, u8, &.{ beginning, text, end });
}

/// A page at `page_url` and what it asks for, from a server that is the Browser's proxy: no real network.
const Page = struct {
    server: *http.Server,
    browser: *browser_mod.Browser,
    routes: []http.Route,

    fn open(routes: []const http.Route, text: []const u8) !Page {
        const all = try std.mem.concat(testing.allocator, http.Route, &.{ routes, &.{.{ .path = "/page.html", .body = text, .content_type = "text/html" }} });
        errdefer testing.allocator.free(all);
        const server = try http.Server.start(testing.allocator, all);
        errdefer server.stop();
        var buffer: [64]u8 = undefined;
        const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = try server.proxyUrl(&buffer), .no_proxy = "" } } });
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
    \\</script>
;

fn loadAndSettle(routes: []const http.Route, text: []const u8) !void {
    const page = try Page.open(routes, text);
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

test "the page's thread does not compile a large module" {
    // Alike but for what there is to parse: a comment of the same length is fetched and handed to the engine as the module is.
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
    const text = listening ++ "<script type=module src='/big.js'></script><script>seen.push('after');</script>";
    var counts: [2]u64 = undefined;
    for ([_][]const u8{ comment, code }, &counts) |body, *count| {
        const routes = [_]http.Route{.{ .path = "/big.js", .body = body }};
        count.* = try instruction_count.ofThisThread(loadAndSettle, .{ &routes, text });
    }
    std.debug.print("a page with 1 MB of module: {d} K instructions of its thread, with a comment as long {d} K; the parse alone {d} K\n", .{ counts[1] / 1000, counts[0] / 1000, parsed_here / 1000 });
    try testing.expect(counts[1] -| counts[0] < parsed_here / 2);
}

test "large modules do what small ones do, each in its place" {
    var said: [2][]u8 = undefined;
    for ([_]usize{ 0, 60_000 }, &said) |size, *got| {
        const main = try module("import { shared, count } from '/dep.js'; import data from '/data.json' with { type: 'json' };\n", size, "seen.push('main ' + shared + ' ' + data.a + ' ' + import.meta.url); count(); export const late = 1;");
        defer testing.allocator.free(main);
        const dep = try module("export let shared = 'before';\n", size, "shared = 'after'; let n = 0; export function count() { seen.push('counted ' + ++n); } seen.push('dep'); await 0;");
        defer testing.allocator.free(dep);
        const lazy = try module("", size, "export default 42; seen.push('lazy \u{e9}\u{4e2d}\u{1f600}'.length);");
        defer testing.allocator.free(lazy);
        const routes = [_]http.Route{
            .{ .path = "/main.js", .body = main },
            .{ .path = "/dep.js", .body = dep },
            .{ .path = "/lazy.js", .body = lazy, .content_type = "text/javascript; charset=utf-8" },
            .{ .path = "/data.json", .body = "{\"a\":7}", .content_type = "application/json" },
            .{ .path = "/other.js", .body = "import { count } from '/dep.js'; count();" },
        };
        const page = try Page.open(&routes, listening ++
            \\<link rel=modulepreload href="/lazy.js"><script type=module src="/main.js"></script><script type=module src="/other.js"></script><script>seen.push('classic');</script>
        );
        defer page.close();
        try loop_settle.settle(page.browser);
        try page.browser.current_context.?.runScript("import('/lazy.js').then((m) => { seen.push('import() ' + m.default); return import('/main.js'); }).then((m) => seen.push('again ' + m.late));");
        try loop_settle.settle(page.browser);
        got.* = try page.said();
    }
    defer for (said) |text| testing.allocator.free(text);
    try testing.expectEqualStrings(said[0], said[1]);
    try testing.expectEqualStrings(
        \\classic
        \\dep
        \\main after 7 http://own.test/main.js
        \\counted 1
        \\counted 2
        \\DOMContentLoaded
        \\load
        \\9
        \\import() 42
        \\again 1
    , said[1]);
}

test "the errors of a large module are those of a small one, at their places" {
    const ends = [_][]const u8{
        "\n  throw new Error('thrown');\n",
        "\nfunction late() {\n    null.x;\n}\nlate();",
        "\nfunction unfinished() {",
        "\nvar a = ;\nvar b = 1;\n",
        "\nlet twice = 1; let twice = 2;",
        "\nimport { missing } from '/dep.js';",
        "\nvar s = '\u{e9}\u{4e2d}\u{1f600}'; throw new Error(s.length);",
        "\nexport { nobody };",
    };
    for (ends) |end| {
        errdefer std.debug.print("{s}\n", .{end});
        var said: [2][]u8 = undefined;
        var lines: [2]usize = undefined;
        for ([_]usize{ 1_000, 60_000 }, &said, &lines) |size, *got, *count| {
            const text = try module("", size, end);
            defer testing.allocator.free(text);
            count.* = std.mem.count(u8, text, "\n");
            const routes = [_]http.Route{ .{ .path = "/script.js", .body = text, .content_type = "text/javascript; charset=utf-8" }, .{ .path = "/dep.js", .body = "export const there = 1;" } };
            const page = try Page.open(&routes, listening ++ "<script type=module src='/script.js' onerror=\"seen.push('not loaded')\"></script>");
            defer page.close();
            try loop_settle.settle(page.browser);
            got.* = try page.said();
        }
        defer for (said) |text| testing.allocator.free(text);
        // The line of the one is that of the other but for the lines that the other has more.
        try testing.expect(std.mem.find(u8, said[0], " at http://own.test/script.js:") != null);
        const small = try atEnd(said[0], lines[0]);
        defer testing.allocator.free(small);
        const large = try atEnd(said[1], lines[1]);
        defer testing.allocator.free(large);
        try testing.expectEqualStrings(small, large);
    }
}

/// `said` with the line of its error counted from the text's last, `count`.
fn atEnd(said: []const u8, count: usize) ![]u8 {
    const mark = "/script.js:";
    const at = (std.mem.find(u8, said, mark) orelse return testing.allocator.dupe(u8, said)) + mark.len;
    const end = std.mem.findScalarPos(u8, said, at, ':') orelse return error.NoPlace;
    const line = try std.fmt.parseInt(usize, said[at..end], 10);
    return std.fmt.allocPrint(testing.allocator, "{s}{d} from the end{s}", .{ said[0..at], count + 1 - line, said[end..] });
}

test "a page that goes while its module is being parsed leaves nothing" {
    const text = try functions(4 << 20);
    defer testing.allocator.free(text);
    const routes = [_]http.Route{.{ .path = "/big.js", .body = text }};
    // As soon as the server has sent it, and some turns later.
    for ([_]usize{ 0, 1, 2, 5, 20 }) |turns| {
        const page = try Page.open(&routes, listening ++ "<script type=module src='/big.js'></script>");
        defer page.close();
        for (0..turns) |_| _ = try page.browser.runEventLoopBlocking(1);
        if (turns % 2 == 1) try page.browser.navigate("about:blank", .window);
    }
}
