//! An import map (HTML 8.1.5.2; GitHub #1517): an entry whose name ends in "/" stands for every module below it, the scopes are asked from the
//! narrowest to the widest, an entry without an address blocks its name, and a further map changes no name that the page has resolved. Every answer
//! is that of Chrome 160 and Firefox 162 (December 25, 2026).

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");
const helpers = @import("edges_node_holders_helpers.zig");
const give_up = @import("give_up");

/// A name, and what import.meta.resolve() answers: an address below the page's origin, or the exception.
const Row = struct { []const u8, []const u8 };

const site = "https://parse2-maps.test";

/// The page, and its functions: `map` adds an import map and says what the window heard of it, `ask` puts the answers for names into `answers`.
const page_text =
    \\<!doctype html><body><script>
    \\const heard = []; addEventListener('error', (e) => heard.push(e.message));
    \\globalThis.map = (text) => { heard.length = 0; document.body.append(Object.assign(document.createElement('script'), { type: 'importmap', textContent: text })); return heard.join(', ') || 'nothing'; };
    \\globalThis.said = (f) => { try { return f().replace(location.origin, ''); } catch (e) { return e.name + ': ' + e.message; } };
    \\globalThis.ask = (names) => { globalThis.answers = null; document.body.append(Object.assign(document.createElement('script'), { type: 'module', textContent: 'answers = ' + JSON.stringify(names) + '.map((name) => said(() => import.meta.resolve(name)))' })); };
    \\</script></body>
;

const Page = struct {
    browser: *browser_mod.Browser,

    fn init() !Page {
        return load(page_text);
    }

    fn load(html: []const u8) !Page {
        const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        const url = site ++ "/app/page.html";
        try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
        const page = browser.current_context orelse return error.NoPage;
        try page.loadHTML(html, .{ .base_url = url });
        try loop_settle.settle(browser);
        return .{ .browser = browser };
    }

    fn deinit(self: *Page) void {
        self.browser.deinit();
    }

    fn text(self: *Page, comptime format: []const u8, args: anytype) ![]const u8 {
        const page = self.browser.current_context orelse return error.NoPage;
        const source = try std.fmt.allocPrint(testing.allocator, format, args);
        defer testing.allocator.free(source);
        return page.evaluateScriptToString(source, testing.allocator);
    }

    /// Adds the import map `map`, and expects the window to hear `heard` of it.
    fn addMap(self: *Page, map: []const u8, heard: []const u8) !void {
        const said = try self.text("map({f})", .{std.json.fmt(map, .{})});
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(heard, said);
    }

    /// Expects each row's name to have its answer, asked by one module of the page.
    fn expect(self: *Page, rows: []const Row) !void {
        var names: std.ArrayList([]const u8) = .empty;
        defer names.deinit(testing.allocator);
        for (rows) |row| try names.append(testing.allocator, row[0]);
        const asked = try self.text("ask({f}); ''", .{std.json.fmt(names.items, .{})});
        testing.allocator.free(asked);
        try self.expectAnswers(rows);
    }

    /// Expects `answers`, once a script of the page has set them, to be those of `rows`.
    fn expectAnswers(self: *Page, rows: []const Row) !void {
        const waiting = give_up.Deadline.default();
        while (true) {
            const done = try self.text("String(answers !== null)", .{});
            defer testing.allocator.free(done);
            if (std.mem.eql(u8, done, "true") or waiting.expired()) break;
            _ = try self.browser.runEventLoopBlocking(20);
        }
        var wrong: usize = 0;
        for (rows, 0..) |row, index| {
            const said = try self.text("String(answers && answers[{d}])", .{index});
            defer testing.allocator.free(said);
            if (std.mem.eql(u8, row[1], said)) continue;
            wrong += 1;
            std.debug.print("{s}\n   wanted {s}\n   got    {s}\n", .{ row[0], row[1], said });
        }
        try testing.expectEqual(0, wrong);
    }
};

fn unresolved(comptime name: []const u8, comptime why: []const u8) []const u8 {
    return "TypeError: Failed to resolve module specifier '" ++ name ++ "'. " ++ why;
}

const bare = "A relative one starts with '/', './' or '../'.";

fn whatANameStandsFor() !void {
    var page: Page = try .init();
    defer page.deinit();
    try page.addMap(
        \\{ "imports": {
        \\    "exact": "/lib/exact.js", "dir/": "/lib/dir/", "dir/inner/": "/lib/other/", "dir/one.js": "/lib/one.js",
        \\    "/old/": "/new/", "https://far.test/a/": "./b/", "nulled": null, "nulled/": null, "gone/": "/lib/gone/", "gone/in/": null,
        \\    "nowhere": "other", "noslash/": "/lib/noslash", "number": 5, "twice": "/one.js", "twice": "/two.js", "data:text/": "/lib/data/" },
        \\  "scopes": {
        \\    "/": { "exact": "/root/exact.js", "wide": "/root/wide.js", "closed": "/root/closed.js", "both/": "/root/both/" },
        \\    "/app/": { "exact": "/app/exact.js", "closed": null, "both/deep/": "/app/deep/" },
        \\    "/app": { "exact": "/no/slash.js" },
        \\    "/other/": { "exact": "/other/exact.js" } } }
    , "nothing");
    try page.expect(&.{
        .{ "exact", "/app/exact.js" },
        .{ "wide", "/root/wide.js" },
        .{ "both/x.js", "/root/both/x.js" },
        .{ "both/deep/x.js", "/app/deep/x.js" },
        .{ "dir/x.js", "/lib/dir/x.js" },
        .{ "dir/", "/lib/dir/" },
        .{ "dir/inner/x.js", "/lib/other/x.js" },
        .{ "dir/one.js", "/lib/one.js" },
        .{ "dir/one.js?a=1", "/lib/dir/one.js?a=1" },
        .{ "dir/a/../b.js", "/lib/dir/b.js" },
        .{ "/old/x.js", "/new/x.js" },
        .{ "../old/x.js", "/new/x.js" },
        .{ "./near.js", "/app/near.js" },
        .{ "https://far.test/a/x.js", "/app/b/x.js" },
        .{ "https://far.test/b/x.js", "https://far.test/b/x.js" },
        .{ "data:text/javascript,1", "data:text/javascript,1" },
        .{ "gone/x.js", "/lib/gone/x.js" },
        .{ "twice", "/two.js" },
    });
}

fn whyANameHasNoAddress() !void {
    var page: Page = try .init();
    defer page.deinit();
    try page.addMap(
        \\{ "imports": { "dir/": "/lib/dir/", "nulled": null, "nulled/": null, "gone/": "/lib/gone/", "gone/in/": null, "nowhere": "other", "noslash/": "/lib/noslash", "number": 5 },
        \\  "scopes": { "/": { "closed": "/root/closed.js" }, "/app/": { "closed": null } } }
    , "nothing");
    try page.expect(&.{
        .{ "nulled", comptime unresolved("nulled", "The import map has no address for 'nulled'.") },
        .{ "nulled/x.js", comptime unresolved("nulled/x.js", "The import map has no address for 'nulled/'.") },
        .{ "gone/in/x.js", comptime unresolved("gone/in/x.js", "The import map has no address for 'gone/in/'.") },
        // The narrower scope's entry is the answer: no wider one is asked.
        .{ "closed", comptime unresolved("closed", "The import map has no address for 'closed'.") },
        // An address is one that a module could be asked for with, and a folder's ends in "/".
        .{ "nowhere", comptime unresolved("nowhere", "The import map has no address for 'nowhere'.") },
        .{ "noslash/x.js", comptime unresolved("noslash/x.js", "The import map has no address for 'noslash/'.") },
        .{ "number", comptime unresolved("number", "The import map has no address for 'number'.") },
        .{ "dir/../x.js", comptime unresolved("dir/../x.js", "It leaves the folder that the import map gives for 'dir/'.") },
        .{ "dir///[", comptime unresolved("dir///[", "What follows 'dir/' makes no address in the folder that the import map gives for it.") },
        .{ "none", comptime unresolved("none", bare) },
        .{ "none/x.js", comptime unresolved("none/x.js", bare) },
    });
    // import() and an `import` in a module say the same; around the name of the latter stands ", as in Chrome.
    const said = try page.text(
        \\answers = null; heard.length = 0;
        \\document.body.append(Object.assign(document.createElement('script'), {{ type: 'module', textContent: 'import "nulled/x.js"' }}));
        \\addEventListener('error', () => import('dir/../x.js').catch((e) => import('nulled').catch((f) => answers = [heard[0], e.message, f.message])), {{ once: true }}); ''
    , .{});
    testing.allocator.free(said);
    try page.expectAnswers(&.{
        .{ "import \"nulled/x.js\"", "TypeError: Failed to resolve module specifier \"nulled/x.js\". The import map has no address for 'nulled/'." },
        .{ "import('dir/../x.js')", "Failed to resolve module specifier 'dir/../x.js'. It leaves the folder that the import map gives for 'dir/'." },
        .{ "import('nulled')", "Failed to resolve module specifier 'nulled'. The import map has no address for 'nulled'." },
    });
}

/// "Merge existing and new import maps". Its step 6.1.1 drops a new name that BEGINS WITH a resolved one; the example below it, and Chrome and
/// Firefox, drop the name itself and the folders that it is in (docs/deviations.md).
fn aFurtherMap() !void {
    var page: Page = try .init();
    defer page.deinit();
    try page.addMap(
        \\{ "imports": { "a": "/1/a.js", "shared": "/1/shared.js" }, "scopes": { "/app/": { "s": "/1/s.js" } } }
    , "nothing");
    try page.expect(&.{
        .{ "a", "/1/a.js" },
        .{ "foo/bar", comptime unresolved("foo/bar", bare) },
        .{ "/x/helper", "/x/helper" },
        .{ "s", "/1/s.js" },
    });
    try page.addMap(
        \\{ "imports": { "a": "/2/a.js", "a/": "/2/a/", "ab": "/2/ab.js", "b": "/2/b.js", "shared": "/2/shared.js", "foo/": "/2/foo/", "/x/": "/2/x/", "/x/helper": "/2/helper.js", "/x/helper2": "/2/helper2.js", "/x/hel": "/2/hel.js" },
        \\  "scopes": { "/app/": { "s": "/2/s.js", "t": "/2/t.js", "/x/": "/2/scoped/" }, "/else/": { "/x/": "/2/else/" }, "/": { "a": "/2/wide.js", "u": "/2/u.js" } } }
    , "nothing");
    try page.expect(&.{
        // Asked for already: the new map's entries for it, and for a folder that it is in, are dropped.
        .{ "a", "/1/a.js" },
        .{ "s", "/1/s.js" },
        .{ "/x/helper", "/x/helper" },
        .{ "/x/other", "/x/other" },
        // In both maps and not asked for: the first map's.
        .{ "shared", "/1/shared.js" },
        // What only the new map has, what failed before with it.
        .{ "b", "/2/b.js" },
        .{ "a/x.js", "/2/a/x.js" },
        .{ "ab", "/2/ab.js" },
        .{ "foo/bar", "/2/foo/bar" },
        .{ "/x/helper2", "/2/helper2.js" },
        // No folder, so it never stood for "/x/helper": kept, as in Chrome. Firefox drops it.
        .{ "/x/hel", "/2/hel.js" },
        .{ "t", "/2/t.js" },
        .{ "u", "/2/u.js" },
    });
}

/// "Parse an import map string": what cannot be read is reported as an exception of the page, and the next map is read as if it were the first.
fn aMapThatCannotBeRead() !void {
    var page: Page = try .init();
    defer page.deinit();
    try page.addMap("{bad", "SyntaxError: Failed to parse import map: it is no JSON.");
    try page.addMap("[]", "TypeError: Failed to parse import map: it is no JSON object.");
    try page.addMap("null", "TypeError: Failed to parse import map: it is no JSON object.");
    try page.addMap("{\"imports\": []}", "TypeError: Failed to parse import map: its \"imports\" are no JSON object.");
    try page.addMap("{\"scopes\": 1}", "TypeError: Failed to parse import map: its \"scopes\" are no JSON object.");
    try page.addMap("{\"scopes\": {\"/\": 5}}", "TypeError: Failed to parse import map: its scope \"/\" is no JSON object.");
    try page.addMap("{\"integrity\": []}", "TypeError: Failed to parse import map: its \"integrity\" is no JSON object.");
    try page.addMap("{\"import\": {}}", "nothing");
    try page.addMap("{\"imports\": {\"a\": \"/a.js\"}}", "nothing");
    try page.expect(&.{.{ "a", "/a.js" }});
}

/// A page with two maps, as a server puts one beside each part of it: a module imports a name of each.
fn twoMapsOfAPage() !void {
    var page: Page = try .load(
        \\<!doctype html><script>globalThis.answers = null; addEventListener('error', (e) => { answers = [e.message]; });</script>
        \\<script type="importmap">{"imports": {"a": "data:text/javascript,export default 'of the first'"}}</script>
        \\<script type="importmap">{"imports": {"b": "data:text/javascript,export default 'of the second'"}}</script>
        \\<script type="module">import a from "a"; import b from "b"; answers = [a, b];</script>
    );
    defer page.deinit();
    try page.expectAnswers(&.{ .{ "a", "of the first" }, .{ "b", "of the second" } });
}

test "parse2_import_map: a module imports the names of both maps of its page" {
    try helpers.onFreshThread(twoMapsOfAPage);
}

test "parse2_import_map: an entry for a folder stands for what is in it, and the narrowest scope is asked first" {
    try helpers.onFreshThread(whatANameStandsFor);
}

test "parse2_import_map: a name that a map blocks says so" {
    try helpers.onFreshThread(whyANameHasNoAddress);
}

test "parse2_import_map: a further map changes no name that the page has resolved" {
    try helpers.onFreshThread(aFurtherMap);
}

test "parse2_import_map: a map that cannot be read is an exception of the page, and the next one is read" {
    try helpers.onFreshThread(aMapThatCannotBeRead);
}
