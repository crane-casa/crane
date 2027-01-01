//! Each option of `crane --help` that prints or writes something of a page does so where every page is in one process and where each has one of its own
//! (GitHub #691): the two make their output by ways of their own (tools/browser_cli.zig `runDump`, tools/dump_client.zig), and one that was written for the first
//! alone said nothing in the second, wrote nothing, and ended as if it had (`--screenshot`, GitHub #2404).
//!
//! An option that the help names has a line here: a run that shows it, or a place among those that change nothing of what is printed.

const std = @import("std");
const testing = std.testing;
const crane = @import("crane");
const platform = @import("platform");
const dump_run = @import("dump_run.zig");
const md1_site = @import("md1_site.zig");

const Run = struct {
    option: []const u8,
    /// The rest of the command line. `*` in the option's own place: a file, which it writes.
    args: []const []const u8,
    path: []const u8 = "/",
    /// In the address, in the place of the site's own.
    host: ?[]const u8 = null,
    code: u8 = 0,
    /// Something that is printed, on either stream, because of it.
    prints: []const u8 = "",
    needs_pictures: bool = false,
    needs_layout: bool = false,
    /// What time it is stands in the file, among what is packed.
    has_clock: bool = false,
};

const runs = [_]Run{
    .{ .option = "--html-dump", .args = &.{"--html-dump=links,markdown,html"}, .prints = "crane html-dump: markdown" },
    .{ .option = "--dump-dom", .args = &.{"--dump-dom"}, .prints = "<h1>A page</h1>" },
    .{ .option = "--screenshot", .args = &.{ "--screenshot=*.png", "--window-size=80,60" }, .needs_pictures = true },
    .{ .option = "--screenshot", .args = &.{ "--screenshot=*.jpg", "--window-size=80,60" }, .needs_pictures = true },
    .{ .option = "--screenshot", .args = &.{ "--screenshot=*.webp", "--window-size=80,60" }, .needs_pictures = true },
    .{ .option = "--print-to-pdf", .args = &.{"--print-to-pdf=*.pdf"}, .needs_layout = true },
    .{ .option = "--pdf-header-footer", .args = &.{ "--print-to-pdf=*.pdf", "--pdf-header-footer" }, .needs_layout = true, .has_clock = true },
    .{ .option = "--html-dump-selector", .args = &.{ "--html-dump=html", "--html-dump-selector=h1" }, .prints = "<h1>A page</h1>" },
    .{ .option = "--html-dump-selector", .args = &.{ "--html-dump=html", "--html-dump-selector=h6" }, .code = 1, .prints = "no element matches" },
    .{ .option = "--html-dump-max-bytes", .args = &.{ "--html-dump=markdown", "--html-dump-max-bytes=20" }, .prints = "[truncated]" },
    .{ .option = "--html-markdown-mode", .args = &.{ "--html-dump=markdown", "--html-markdown-mode=fit" }, .prints = "A page" },
    .{ .option = "--html-markdown-links", .args = &.{ "--html-dump=markdown", "--html-markdown-links=references" }, .prints = "[1]: " },
    .{ .option = "--html-markdown-images", .args = &.{ "--html-dump=markdown", "--html-markdown-images=alt" }, .prints = "a dot" },
    .{ .option = "--html-markdown-front-matter", .args = &.{ "--html-dump=markdown", "--html-markdown-front-matter" }, .prints = "title: " },
    .{ .option = "--html-with-frames", .args = &.{ "--html-dump=markdown", "--html-with-frames" }, .prints = "In the frame." },
    .{ .option = "--html-markdown-alternate", .args = &.{ "--html-dump=markdown", "--html-markdown-alternate" }, .prints = "As its author wrote it" },
    .{ .option = "--html-markdown-negotiate", .args = &.{ "--html-dump=markdown", "--html-markdown-negotiate" }, .path = "/negotiates", .prints = "As the server gives it" },
    .{ .option = "--wait-until", .args = &.{ "--dump-dom", "--wait-until=domcontentloaded" }, .path = "/never-loads", .prints = "never loads" },
    .{ .option = "--wait-selector", .args = &.{ "--dump-dom", "--wait-selector=#late" }, .path = "/late", .prints = "id=\"late\"" },
    .{ .option = "--timeout", .args = &.{ "--dump-dom", "--timeout=200" }, .path = "/never-loads", .prints = "not ready after 200 ms" },
    .{ .option = "--json", .args = &.{ "--html-dump=html,markdown,links", "--json" }, .prints = "\"links\":[" },
    .{ .option = "--fail-on-http-error", .args = &.{ "--dump-dom", "--fail-on-http-error" }, .path = "/is-not-there", .code = 1, .prints = "HTTP status 404" },
    .{ .option = "--host-resolver-rules", .args = &.{ "--dump-dom", "--host-resolver-rules=MAP has-no-address.test 127.0.0.1" }, .host = "has-no-address.test", .prints = "<h1>A page</h1>" },
    // What the page is told, or lies in.
    .{ .option = "--viewport", .args = &.{ "--dump-dom", "--viewport=321x234" }, .path = "/says", .prints = "[321,234," },
    .{ .option = "--window-size", .args = &.{ "--dump-dom", "--window-size=321,234" }, .path = "/says", .prints = "[321,234," },
    .{ .option = "--user-agent", .args = &.{ "--dump-dom", "--user-agent=Mine/1" }, .path = "/says", .prints = "\"Mine/1\"" },
    .{ .option = "--global-privacy-control", .args = &.{ "--dump-dom", "--global-privacy-control" }, .path = "/says", .prints = "\"asks\"" },
    .{ .option = "--enable-automation", .args = &.{ "--dump-dom", "--enable-automation" }, .path = "/says", .prints = "\"automated\"" },
    .{ .option = "--enable-test-utils", .args = &.{ "--dump-dom", "--enable-test-utils" }, .path = "/says", .prints = "\"has TestUtils\"" },
    .{ .option = "--third-party-cookies", .args = &.{ "--dump-dom", "--third-party-cookies=block", "--wait-selector=#said" }, .path = "/around-another-site", .prints = "has its cookies: false" },
    .{ .option = "--third-party-cookies", .args = &.{ "--dump-dom", "--third-party-cookies=allow", "--wait-selector=#said" }, .path = "/around-another-site", .prints = "has its cookies: true" },
    .{ .option = "--no-system-fonts", .args = &.{ "--screenshot=*.png", "--window-size=80,60", "--no-system-fonts" }, .needs_pictures = true },
};

/// Those by which nothing of a page is printed or written, or which have tests of their own that look at more than a page's document.
const others = [_][]const u8{
    // The servers, and what their clients may do.
    "--remote-debugging-port",
    "--remote-debugging-pipe",
    "--remote-allow-origins",
    "--mcp",
    "--mcp-port",
    "--mcp-host",
    "--mcp-tls",
    "--mcp-cert",
    "--mcp-key",
    "--mcp-token-file",
    "--workspace",
    "--allow-unrestricted-paths",
    "--memory-debugging",
    "--category-network-mocks",
    "--slim",
    "--categoryExperimentalThirdParty",
    "--experimentalVision",
    "--no-category-",
    "--no-javascript-evaluation",
    "--no-file-navigations",
    "--no-page-id-routing",
    "--no-source-maps",
    "--maxNavigationSaved",
    "--redactNetworkHeaders",
    "--blockedUrlPattern",
    "--allowedUrlPattern",
    // The profile, downloads (only where crane goes on running) and the network.
    "--user-data-dir",
    "--isolated",
    "--download-path",
    "--max-downloads",
    "--max-download-bytes",
    "--accept-insecure-certs",
    "--ca-bundle",
    "--proxy",
    "--proxy-server",
    "--proxy-bypass-list",
    "--disable-features",
    "--ip-address-space-overrides",
    // How crane runs.
    "--renderer-process-limit",
    "--no-startup-window",
    "--process-per-tab",
    "--disable-back-forward-cache",
    "--headless",
    "--check-leaks",
    "--version",
    "--help",
};

const pages = [_]md1_site.Route{
    .{ .path = "/", .body =
    \\<!doctype html><html lang="en"><head><title>A page</title><link rel="alternate" type="text/markdown" href="/page.md"></head>
    \\<body><nav><a href="/home">Home</a></nav><main><h1>A page</h1><p>With <a href="/there">a link</a> and <img src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" alt="a dot">.</p></main><iframe src="/frame"></iframe></body></html>
    },
    .{ .path = "/frame", .body = "<!doctype html><title>frame</title><p>In the frame.</p>" },
    .{ .path = "/page.md", .content_type = "text/markdown", .body = "As its author wrote it.\n" },
    .{ .path = "/negotiates", .body = "<!doctype html><title>x</title><p>As HTML</p>", .markdown_body = "As the server gives it.\n" },
    .{ .path = "/never-loads", .body = "<!doctype html><title>x</title><p>never loads</p><img src=/hangs>" },
    .{ .path = "/hangs", .hang = true },
    .{ .path = "/late", .body = "<!doctype html><title>x</title><script>setTimeout(() => document.body.append(Object.assign(document.createElement('p'), { id: 'late' })), 50)</script>" },
    .{ .path = "/is-not-there", .status = 404, .body = "<!doctype html><title>x</title><p>none</p>" },
    .{ .path = "/around-another-site", .body =
    \\<!doctype html><title>x</title><body><script>onmessage = (e) => document.body.append(Object.assign(document.createElement('p'), { id: 'said', textContent: e.data }));
    \\document.body.append(Object.assign(document.createElement('iframe'), { src: 'http://' + (location.hostname === 'localhost' ? '127.0.0.1' : 'localhost') + ':' + location.port + '/of-another-site' }))</script>
    },
    .{ .path = "/of-another-site", .body = "<!doctype html><title>x</title><script>document.hasStorageAccess().then((has) => parent.postMessage('has its cookies: ' + has, '*'))</script>" },
    .{ .path = "/says", .body =
    \\<!doctype html><title>x</title><body><script>document.body.textContent = JSON.stringify([innerWidth, innerHeight, navigator.userAgent, navigator.globalPrivacyControl ? 'asks' : 'asks nothing', navigator.webdriver ? 'automated' : 'by hand', typeof TestUtils === 'undefined' ? 'has none' : 'has TestUtils'])</script>
    },
};

/// The name of the option that a line of the help begins with; null: it begins with none.
fn optionOf(line: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, line, "  --") or std.mem.startsWith(u8, line, "  --<")) return null;
    const rest = line[2..];
    return rest[0 .. std.mem.indexOfAny(u8, rest, "=[ ,<") orelse rest.len];
}

test "each option that crane's help names has a line here" {
    var lines = std.mem.splitScalar(u8, crane.usage, '\n');
    var seen: usize = 0;
    while (lines.next()) |line| {
        const option = optionOf(line) orelse continue;
        seen += 1;
        for (runs) |run| {
            if (std.mem.eql(u8, run.option, option)) break;
        } else for (others) |other| {
            if (std.mem.eql(u8, other, option)) break;
        } else {
            std.debug.print("crane --help names {s}: give it a run in `runs`, in both forms, or a place in `others` if it prints and writes nothing of a page\n", .{option});
            return error.OptionWithoutALine;
        }
    }
    try testing.expect(seen > 60);
    // And none that is gone.
    for (runs) |run| try testing.expect(std.mem.indexOf(u8, crane.usage, run.option) != null);
    for (others) |other| {
        errdefer std.debug.print("crane --help names no {s}\n", .{other});
        try testing.expect(std.mem.indexOf(u8, crane.usage, other) != null);
    }
}

/// `file` without what the clock says in it, if it is a PDF file: its dates, and the number that is made of all of it. `has_clock`: and without what is packed, but how many things there are.
fn timeless(file: []u8, has_clock: bool) []const u8 {
    if (!std.mem.startsWith(u8, file, "%PDF-")) return file;
    for ([_][2][]const u8{ .{ "(D:", ")" }, .{ "Date>", "<" }, .{ "/ID[", "]" } }) |ends| {
        var at: usize = 0;
        while (std.mem.indexOfPos(u8, file, at, ends[0])) |from| {
            at = std.mem.indexOfPos(u8, file, from + ends[0].len, ends[1]) orelse break;
            @memset(file[from + ends[0].len .. at], '0');
        }
    }
    if (!has_clock) return file;
    const from = std.mem.lastIndexOf(u8, file, "/Size ") orelse return file;
    return file[from .. std.mem.indexOfPos(u8, file, from, "/Root") orelse file.len];
}

test "what an option prints or writes of a page is the same with every page in one process and with a process for each" {
    const allocator = testing.allocator;
    const site = try md1_site.Site.start(allocator, &pages);
    defer site.stop();
    for (runs) |run| {
        if (comptime platform.capabilities.layout == .unsupported or platform.capabilities.image_encoding == .unsupported) if (run.needs_pictures) continue;
        if (comptime platform.capabilities.layout == .unsupported) if (run.needs_layout) continue;
        var arena_state: std.heap.ArenaAllocator = .init(allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var first: ?[2][]const u8 = null;
        for (dump_run.both_ways) |processes| {
            var tmp = testing.tmpDir(.{});
            defer tmp.cleanup();
            const folder = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
            const args = try arena.alloc([]const u8, run.args.len + 1);
            var file: ?[]const u8 = null;
            for (run.args, args[0..run.args.len]) |arg, *out| {
                const at = std.mem.indexOfScalar(u8, arg, '*') orelse {
                    out.* = arg;
                    continue;
                };
                file = try std.fmt.allocPrint(arena, "file{s}", .{arg[at + 1 ..]});
                out.* = try std.fmt.allocPrint(arena, "{s}{s}/{s}", .{ arg[0..at], folder, file.? });
            }
            const url = try site.url(arena, run.path);
            args[run.args.len] = if (run.host) |host| try std.mem.replaceOwned(u8, arena, url, "127.0.0.1", host) else url;
            var its = try dump_run.runDump(processes, args);
            defer its.deinit();
            errdefer std.debug.print("{t}, {s}: {d}\n{s}\n{s}\n", .{ processes, run.option, its.code, its.out.written(), its.err.written() });
            try testing.expectEqual(run.code, its.code);
            const printed = try std.mem.concat(arena, u8, &.{ its.out.written(), its.err.written() });
            try testing.expect(std.mem.indexOf(u8, printed, run.prints) != null);
            const written = if (file) |name| timeless(try tmp.dir.readFileAlloc(testing.io, name, arena, .unlimited), run.has_clock) else "";
            try testing.expect(printed.len + written.len != 0);
            const before = first orelse {
                first = .{ printed, written };
                continue;
            };
            try testing.expectEqualStrings(before[0], printed);
            try testing.expect(std.mem.eql(u8, before[1], written));
        }
    }
}
