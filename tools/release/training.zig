//! The training pages of the counted profile, and how they are run (GitHub
//! #790; counted_profile.zig has the why, tests/profile/README.md the pages).
//!
//! What a counted profile knows of is fast; what it does not know of is
//! compiled as ever. So the pages have to use what pages use, each area of the
//! browser in the ways that applications, tests and agents do. And none of them
//! is a page that Crane's speed is measured with (tests/perf): a published
//! figure is then what a page gets that nobody trained on.
//!
//! Four groups of pages, each of which counts for as much as any other whatever
//! it runs:
//!
//! - `own`: tests/profile/*.html, small programs written for this, and long
//!   documents made here (`writeDocuments`), read as HTML and as Markdown;
//! - `agent`: the documents again in sessions over MCP, as an agent holds one:
//!   open, look, read, ask, fill, click;
//! - `todomvc`: the TodoMVC apps of the framework matrix, each driven through
//!   TodoMVC's own specification (tools/fw_matrix, which starts them over CDP);
//! - `wpt`: the files of the web platform tests that tests/profile/wpt.txt
//!   names, a few from every area.
//!
//! The files of `own` may be kept, as a site's may (server.zig `may_be_kept`),
//! so that what keeps them runs as well.
//!
//! Every process that a group starts leaves its counters in the group's
//! directory (counted_runtime.zig), in one of its page's name.
//!
//! Beside them the program runs for the list of what runs when (by_use.zig),
//! `lists`: once with nothing; with a first small page, in a window and printed,
//! from a server and from the disk; for a client over DevTools, with an empty
//! page of its own, with that small one and to its end (`client`); once with each
//! page of `own`; and each session of `agent` is held once more.
//!
//! The first of them, those that are no training page's, are a fifth group,
//! `start`, with a quarter of another's share. No page of the four waits for a
//! client, or comes to one that has two ports open. What the counts say never ran
//! stands apart from the rest of its function (counted_profile.zig
//! `apart_with_counts`), so each start read a dozen such parts from all over the
//! program (GitHub #1868).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;
const Server = @import("static_server").Server;
const cdp = @import("cdp_ws");
const by_use = @import("by_use.zig");
const first_calls = @import("first_calls.zig");

pub const Options = struct {
    /// The recording program, the commit of its tree, and the matrix's tool.
    program: []const u8,
    commit: []const u8,
    fw_matrix: []const u8,
    /// Where the matrix keeps the trees that it fetches (its --frameworks-dir).
    frameworks_dir: []const u8,
    /// tests/profile and tests/wpt.
    pages: []const u8,
    wpt: []const u8,
    /// A directory of this run's own: `<work>/<group>/` gets the counters.
    work: []const u8,
    at_once: usize,
    environ: *const std.process.Environ.Map,
    /// The program that runs another one and writes the names of the functions
    /// that ran (`counted_profile calls`); null where there is no such thing.
    calls: ?[]const u8 = null,
};

/// The directory in `work` that gets those names, a file for each run.
pub const lists = "calls";

/// What the names of the files begin with that are for the first uses
/// (by_use.zig `Use`, `start` to `leave`). Any other is a training page's.
const front_files = [by_use.Use.fronts][]const u8{ "at-rest", "first-", "client-", "visit-", "leave-" };

/// Which of the first uses the run is for whose names are in the file `name`;
/// null: a training page's.
pub fn frontOf(name: []const u8) ?usize {
    for (front_files, 0..) |begins, i| if (std.mem.startsWith(u8, name, begins)) return i;
    return null;
}

/// A group's directory, and what each of its counts weighs beside another
/// group's.
pub const Group = struct { name: []const u8, weight: f64 = 1 };

const start_group = "start";
pub const groups = [_]Group{ .{ .name = "own" }, .{ .name = "agent" }, .{ .name = "todomvc" }, .{ .name = "wpt" } } ++
    // Its runs are the lists', which there are none of elsewhere.
    if (first_calls.supported) [_]Group{.{ .name = start_group, .weight = 0.25 }} else [_]Group{};

/// Runs every training page. A page that fails is named, and fails the
/// recording: its area would be missing from the profile, and nothing else
/// would say so.
pub fn run(gpa: Allocator, arena: Allocator, io: Io, options: Options) !void {
    const made = try std.fs.path.join(arena, &.{ options.work, "made" });
    try Io.Dir.cwd().createDirPath(io, made);
    for (groups) |group| try Io.Dir.cwd().createDirPath(io, try std.fs.path.join(arena, &.{ options.work, group.name }));
    var made_dir = try Io.Dir.cwd().openDir(io, made, .{});
    defer made_dir.close(io);
    try writeDocuments(arena, io, made_dir);

    var runner: Runner = .{ .gpa = gpa, .io = io, .options = options };
    const own = try Server.start(gpa, io, .{ .root = options.pages, .also = made, .may_be_kept = true });
    defer own.stop();
    for (try htmlFiles(arena, io, options.pages)) |name| try runner.jobs.append(arena, .{ .group = "own", .what = name, .kind = .{ .page = .{
        .urls = try urls(arena, own.port(), &.{name}),
        .done = "#done",
    } } });
    for (documents) |document| {
        const url = try urls(arena, own.port(), &.{document.name});
        for ([_][]const []const u8{ &.{"--html-dump=html,links"}, &.{"--html-dump=markdown"}, &.{ "--html-dump=markdown", "--html-markdown-mode=fit" } }) |dump|
            try runner.jobs.append(arena, .{ .group = "own", .what = document.name, .kind = .{ .page = .{ .urls = url, .dump = dump } } });
        try runner.jobs.append(arena, .{ .group = "agent", .what = document.name, .kind = .{ .session = url[0] } });
    }
    if (options.calls != null) try addLists(&runner, arena, own.port());

    const list = try Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(arena, &.{ options.pages, "wpt.txt" }), arena, .limited(1 << 20));
    const files = try writeWptPages(arena, io, options.wpt, made_dir, list);
    const wpt = try Server.start(gpa, io, .{ .root = options.wpt, .also = made });
    defer wpt.stop();
    var from: usize = 0;
    while (from < files.len) : (from += tabs) {
        const some = files[from..@min(from + tabs, files.len)];
        // Whether a test passes is no matter here; that it ends is.
        try runner.jobs.append(arena, .{ .group = "wpt", .what = some[0], .kind = .{ .page = .{ .urls = try urls(arena, wpt.port(), some), .done = "#summary", .give_up_ms = 10_000 } } });
    }
    try runner.runAll(arena);

    // The matrix starts its own cranes, and says itself what went wrong. It
    // fails when an app fails its specification, which is no matter here.
    const trees = try std.fmt.allocPrint(arena, "--frameworks-dir={s}", .{options.frameworks_dir});
    if (try runner.start("fw_matrix fetch", &.{ options.fw_matrix, "fetch", trees, "--suite=todomvc" }, null) != 0) return error.TodoMvcNotFetched;
    const matrix = [_][]const u8{
        options.fw_matrix,
        "run",
        trees,
        "--suite=todomvc",
        "--label=training",
        "--no-exclusions",
        try std.fmt.allocPrint(arena, "--crane={s}", .{options.program}),
        try std.fmt.allocPrint(arena, "--crane-commit={s}", .{options.commit}),
        try std.fmt.allocPrint(arena, "--out={s}", .{try std.fs.path.join(arena, &.{ options.work, "todomvc-report" })}),
        // An app is a suite of one page.
        "--parallel=1",
        try std.fmt.allocPrint(arena, "--suites-at-once={d}", .{options.at_once}),
    };
    _ = try runner.start("fw_matrix run", &matrix, "todomvc");
}

/// Runs only what the list of what runs when is made from: the names go into
/// `<work>/calls`.
pub fn runLists(gpa: Allocator, arena: Allocator, io: Io, options: Options) !void {
    const made = try std.fs.path.join(arena, &.{ options.work, "made" });
    try Io.Dir.cwd().createDirPath(io, made);
    var made_dir = try Io.Dir.cwd().openDir(io, made, .{});
    defer made_dir.close(io);
    try writeDocuments(arena, io, made_dir);
    try Io.Dir.cwd().createDirPath(io, try std.fs.path.join(arena, &.{ options.work, start_group }));
    var runner: Runner = .{ .gpa = gpa, .io = io, .options = options };
    const own = try Server.start(gpa, io, .{ .root = options.pages, .also = made, .may_be_kept = true });
    defer own.stop();
    try addLists(&runner, arena, own.port());
    try runner.runAll(arena);
}

fn addLists(runner: *Runner, arena: Allocator, port: u16) !void {
    const io = runner.io;
    try Io.Dir.cwd().createDirPath(io, try std.fs.path.join(arena, &.{ runner.options.work, lists }));
    const first = (try urls(arena, port, &.{first_page}))[0];
    const jobs = &runner.jobs;
    try jobs.append(arena, .{ .group = lists, .what = "at-rest", .kind = .{ .open = "about:blank" } });
    try jobs.append(arena, .{ .group = lists, .what = "first-open", .kind = .{ .open = first } });
    for ([_][]const u8{ "html,links", "markdown" }) |form| for ([_][2][]const u8{ .{ "first", first }, .{ "dump", (try urls(arena, port, &.{documents[0].name}))[0] } }) |read|
        try jobs.append(arena, .{ .group = lists, .what = try std.fmt.allocPrint(arena, "{s}-{s}", .{ read[0], form }), .kind = .{ .page = .{
            .urls = try arena.dupe([]const u8, &.{read[1]}),
            .dump = try arena.dupe([]const u8, &.{try std.fmt.allocPrint(arena, "--html-dump={s}", .{form})}),
        } } });
    // The same page from the disk. What reads a file and says when it was written ran in no other run,
    // and lay all over the program (GitHub #1868).
    const work = try Io.Dir.cwd().realPathFileAlloc(io, runner.options.work, arena);
    try jobs.append(arena, .{ .group = lists, .what = "first-file", .kind = .{ .page = .{
        .urls = try arena.dupe([]const u8, &.{try std.fmt.allocPrint(arena, "file://{s}/made/" ++ first_page, .{work})}),
        .dump = &.{"--html-dump=html"},
    } } });
    try jobs.append(arena, .{ .group = lists, .what = "client-blank", .kind = .{ .client = .{} } });
    try jobs.append(arena, .{ .group = lists, .what = "visit-first", .kind = .{ .client = .{ .url = first } } });
    try jobs.append(arena, .{ .group = lists, .what = "leave-first", .kind = .{ .client = .{ .url = first, .leaves = true } } });
    for (try htmlFiles(arena, io, runner.options.pages)) |name| try jobs.append(arena, .{ .group = lists, .what = name, .kind = .{ .open = (try urls(arena, port, &.{name}))[0] } });
    for (documents) |document| {
        const url = (try urls(arena, port, &.{document.name}))[0];
        try jobs.append(arena, .{ .group = lists, .what = document.name, .kind = .{ .open = url } });
        try jobs.append(arena, .{ .group = lists, .what = try std.fmt.allocPrint(arena, "session-{s}", .{document.name}), .kind = .{ .session = url } });
    }
}

/// How many web platform tests one process opens, each in a tab of its own.
const tabs = 8;

fn urls(arena: Allocator, port: u16, paths: []const []const u8) ![]const []const u8 {
    const out = try arena.alloc([]const u8, paths.len);
    for (out, paths) |*url, path| url.* = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}/{s}", .{ port, path });
    return out;
}

fn htmlFiles(arena: Allocator, io: Io, path: []const u8) ![]const []const u8 {
    var dir = try Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |entry| if (std.mem.endsWith(u8, entry.name, ".html")) try names.append(arena, try arena.dupe(u8, entry.name));
    std.mem.sortUnstable([]const u8, names.items, {}, struct {
        fn before(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.before);
    return names.items;
}

// ----------------------------------------------------------------------------
// Running them.

const Job = struct {
    group: []const u8,
    what: []const u8,
    kind: union(enum) {
        page: struct {
            urls: []const []const u8,
            dump: []const []const u8 = &.{"--html-dump=html"},
            /// What the page has once it is done; null: its load event is.
            done: ?[]const u8 = null,
            give_up_ms: u32 = 60_000,
        },
        /// An agent's session on this page.
        session: []const u8,
        /// The program with this page in it, until it rests.
        open: []const u8,
        /// A client over DevTools (`client`).
        client: Visit,
    },
};

/// What a client does with the page that it opened.
const Visit = struct {
    /// Where it goes. Null: nowhere, the page stays empty.
    url: ?[]const u8 = null,
    /// It closes the page when it has seen it.
    leaves: bool = false,
};

/// Where the counters of a job's process go, in the group's directory one of the page's own, so
/// that they say whose they are; null: they are not kept. A page's are its group's already when the list has it run again.
fn countedIn(arena: Allocator, job: Job) Allocator.Error!?[]const u8 {
    const group = if (!std.mem.eql(u8, job.group, lists)) job.group else if (frontOf(job.what) != null) start_group else return null;
    return try std.fmt.allocPrint(arena, "{s}/{s}", .{ group, job.what });
}

const Runner = struct {
    gpa: Allocator,
    io: Io,
    options: Options,
    jobs: std.ArrayList(Job) = .empty,
    next: std.atomic.Value(usize) = .init(0),
    failed: std.atomic.Value(usize) = .init(0),

    fn runAll(self: *Runner, arena: Allocator) !void {
        const threads = try arena.alloc(std.Thread, @min(self.options.at_once, self.jobs.items.len));
        for (threads) |*thread| thread.* = try std.Thread.spawn(.{}, work, .{self});
        for (threads) |thread| thread.join();
        if (self.failed.load(.acquire) != 0) return error.TrainingPageFailed;
    }

    fn work(self: *Runner) void {
        while (true) {
            const i = self.next.fetchAdd(1, .monotonic);
            if (i >= self.jobs.items.len) return;
            const job = self.jobs.items[i];
            var state: std.heap.ArenaAllocator = .init(self.gpa);
            defer state.deinit();
            const problem: ?[]const u8 = self.runOne(state.allocator(), job, i) catch |err| @errorName(err);
            if (problem) |text| {
                std.debug.print("training: {s} {s}: {s}\n", .{ job.group, job.what, text });
                _ = self.failed.fetchAdd(1, .acq_rel);
            }
        }
    }

    /// What went wrong with `job`, the `i`th, or null.
    fn runOne(self: *Runner, arena: Allocator, job: Job, i: usize) !?[]const u8 {
        // What starts the program: for a list what sees which functions are
        // called.
        const listed = std.mem.eql(u8, job.group, lists);
        const starts: []const []const u8 = if (listed) try self.callsOf(arena, job.what, if (job.kind == .session) 60_000 else 3_000) else &.{self.options.program};
        const group = try countedIn(arena, job);
        const err_path = try std.fmt.allocPrint(arena, "{s}/{d}.err", .{ self.options.work, i });
        defer Io.Dir.cwd().deleteFile(self.io, err_path) catch {};
        switch (job.kind) {
            .session => |url| {
                var environ = try self.environOf(arena, group);
                return try session(arena, self.io, starts, &environ, url);
            },
            .open => |url| {
                const home = try std.fmt.allocPrint(arena, "{s}/{d}.home", .{ self.options.work, i });
                defer Io.Dir.cwd().deleteTree(self.io, home) catch {};
                var argv: std.ArrayList([]const u8) = .empty;
                try argv.appendSlice(arena, starts);
                try argv.appendSlice(arena, &.{ "--remote-debugging-port=0", "--mcp-port=0", try std.fmt.allocPrint(arena, "--user-data-dir={s}", .{home}), url });
                const code = try self.finish(arena, argv.items, group, null, err_path);
                return if (code == 0) null else try self.lastWordsOf(arena, code, err_path);
            },
            .client => |visit| {
                const home = try std.fmt.allocPrint(arena, "{s}/{d}.home", .{ self.options.work, i });
                defer Io.Dir.cwd().deleteTree(self.io, home) catch {};
                var environ = try self.environOf(arena, group);
                return try client(self.gpa, arena, self.io, starts, &environ, home, visit);
            },
            .page => |page| {
                var argv: std.ArrayList([]const u8) = .empty;
                try argv.appendSlice(arena, starts);
                try argv.append(arena, "--isolated");
                try argv.appendSlice(arena, page.dump);
                if (page.done) |selector| try argv.append(arena, try std.fmt.allocPrint(arena, "--wait-selector={s}", .{selector}));
                try argv.append(arena, try std.fmt.allocPrint(arena, "--timeout={d}", .{page.give_up_ms}));
                try argv.appendSlice(arena, page.urls);
                // What the program prints is part of what it does, and only a
                // page of our own says there how it went.
                const out_path = try std.fmt.allocPrint(arena, "{s}/{d}.out", .{ self.options.work, i });
                defer Io.Dir.cwd().deleteFile(self.io, out_path) catch {};
                const says = std.mem.eql(u8, job.group, "own") and page.done != null;
                const code = try self.finish(arena, argv.items, group, if (says) out_path else null, err_path);
                if (code != 0) return try self.lastWordsOf(arena, code, err_path);
                return if (says) try saidByPage(arena, try Io.Dir.cwd().readFileAlloc(self.io, out_path, arena, .limited(1 << 30))) else null;
            },
        }
    }

    fn lastWordsOf(self: *Runner, arena: Allocator, code: u8, err_path: []const u8) ![]const u8 {
        return std.fmt.allocPrint(arena, "exit {d}: {s}", .{ code, lastOf(try Io.Dir.cwd().readFileAlloc(self.io, err_path, arena, .limited(1 << 30))) });
    }

    /// The words before the program's arguments that have the names of what
    /// ran in it written to the file `what`. It is ended when it has been at
    /// rest for so long: an agent may take its time.
    fn callsOf(self: *Runner, arena: Allocator, what: []const u8, quiet_ms: u32) ![]const []const u8 {
        return try arena.dupe([]const u8, &.{
            self.options.calls.?,
            "calls",
            try std.fmt.allocPrint(arena, "--program={s}", .{self.options.program}),
            try std.fmt.allocPrint(arena, "--out={s}/{s}/{s}", .{ self.options.work, lists, what }),
            try std.fmt.allocPrint(arena, "--quiet-ms={d}", .{quiet_ms}),
            "--",
        });
    }

    fn environOf(self: *Runner, arena: Allocator, group: ?[]const u8) !std.process.Environ.Map {
        var environ = try self.options.environ.clone(arena);
        if (group) |name| {
            const directory = try std.fs.path.resolve(arena, &.{ self.options.work, name });
            try Io.Dir.cwd().createDirPath(self.io, directory);
            try environ.put("CRANE_COUNTERS", directory);
        }
        return environ;
    }

    /// Runs `argv` to its end, its output on ours, its cranes' counters in
    /// `group` below the directory of this run. Its exit code.
    fn start(self: *Runner, what: []const u8, argv: []const []const u8, group: ?[]const u8) !u8 {
        var state: std.heap.ArenaAllocator = .init(self.gpa);
        defer state.deinit();
        return self.finish(state.allocator(), argv, group, "", "") catch |err| {
            std.debug.print("training: {s}: {t}\n", .{ what, err });
            return err;
        };
    }

    /// The exit code of `argv`, 255 when it ended abnormally. Its output goes
    /// into the files named, "" being our own output and null nowhere.
    fn finish(self: *Runner, arena: Allocator, argv: []const []const u8, group: ?[]const u8, out: ?[]const u8, err: ?[]const u8) !u8 {
        var environ = try self.environOf(arena, group);
        var files: [2]?Io.File = .{ null, null };
        defer for (files) |file| if (file) |f| f.close(self.io);
        var stdio: [2]std.process.SpawnOptions.StdIo = undefined;
        for (&stdio, &files, [_]?[]const u8{ out, err }) |*to, *file, name| {
            const path = name orelse {
                to.* = .ignore;
                continue;
            };
            if (path.len == 0) {
                to.* = .inherit;
                continue;
            }
            file.* = try Io.Dir.cwd().createFile(self.io, path, .{});
            to.* = .{ .file = file.*.? };
        }
        var child = try std.process.spawn(self.io, .{ .argv = argv, .stdin = .ignore, .stdout = stdio[0], .stderr = stdio[1], .environ_map = &environ });
        return switch (try child.wait(self.io)) {
            .exited => |code| code,
            else => 255,
        };
    }
};

fn lastOf(text: []const u8) []const u8 {
    const trimmed = std.mem.trimEnd(u8, text, "\n");
    return trimmed[trimmed.len -| 400..];
}

/// What a page of tests/profile says at its end (_page.js): nothing, or what
/// failed in it.
fn saidByPage(arena: Allocator, html: []const u8) !?[]const u8 {
    if (std.mem.indexOf(u8, html, "<div class=\"fine\" id=\"done\">") != null) return null;
    const opening = "<div class=\"failed\" id=\"done\">";
    const at = std.mem.indexOf(u8, html, opening) orelse return "it did not come to its end";
    const rest = html[at + opening.len ..];
    return try arena.dupe(u8, rest[0 .. std.mem.indexOf(u8, rest, "</div>") orelse rest.len]);
}

/// A session over MCP on standard input and output, as an agent holds one with
/// `url`: what went wrong, or null. `program` is what starts the program.
fn session(arena: Allocator, io: Io, program: []const []const u8, environ: *std.process.Environ.Map, url: []const u8) !?[]const u8 {
    var child = try std.process.spawn(io, .{
        .argv = try std.mem.concat(arena, []const u8, &.{ program, &.{ "--mcp", "--isolated", "--no-startup-window", "--no-page-id-routing" } }),
        .environ_map = environ,
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .ignore,
    });
    defer child.kill(io);
    const in_buffer = try arena.alloc(u8, 16 << 20);
    var out_buffer: [64 << 10]u8 = undefined;
    var reader = child.stdout.?.reader(io, in_buffer);
    var writer = child.stdin.?.writer(io, &out_buffer);
    var talk: Talk = .{ .arena = arena, .reader = &reader.interface, .writer = &writer.interface };
    _ = try talk.ask("initialize", .{ .protocolVersion = "2025-06-18", .capabilities = nothing, .clientInfo = .{ .name = "training", .version = "1" } });
    try talk.tell("notifications/initialized");
    _ = try talk.ask("tools/list", nothing);
    _ = try talk.tool("new_page", .{ .url = url });
    for (0..3) |round| {
        const seen = try talk.tool("take_snapshot", nothing);
        _ = try talk.tool("get_page_markdown", nothing);
        _ = try talk.tool("list_page_links", nothing);
        _ = try talk.tool("evaluate_script", .{ .function = "() => ({ title: document.title, links: [...document.links].slice(0, 50).map((a) => a.href), text: document.body.innerText.length })" });
        if (uidOf(seen, " searchbox ")) |uid| _ = try talk.tool("fill", .{ .uid = uid, .value = "time and people" });
        if (round > 0) if (uidOf(seen, " button ")) |uid| {
            _ = try talk.tool("click", .{ .uid = uid });
        };
    }
    _ = try talk.tool("list_console_messages", nothing);
    _ = try talk.tool("list_network_requests", nothing);
    if (talk.problem) |problem| return problem;
    child.stdin.?.close(io);
    child.stdin = null;
    return switch (try child.wait(io)) {
        .exited => |code| if (code == 0) null else try std.fmt.allocPrint(arena, "exit {d}", .{code}),
        else => "ended abnormally",
    };
}

/// A client of the program over DevTools, as Puppeteer and Playwright are: it
/// makes a browser context and a page in it, goes where `visit` says, looks at
/// the page, asks it and clicks in it. Then it leaves everything open, or closed
/// if `visit` says so, until the program is ended, which must be what starts it
/// (`program`) when it is at rest. What went wrong, or null.
fn client(gpa: Allocator, arena: Allocator, io: Io, program: []const []const u8, environ: *std.process.Environ.Map, home: []const u8, visit: Visit) !?[]const u8 {
    var child = try std.process.spawn(io, .{
        .argv = try std.mem.concat(arena, []const u8, &.{ program, &.{ "--remote-debugging-port=0", "--mcp-port=0", try std.fmt.allocPrint(arena, "--user-data-dir={s}", .{home}), "about:blank" } }),
        .environ_map = environ,
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    });
    errdefer child.kill(io);
    const port = try portIn(arena, io, try std.fs.path.join(arena, &.{ home, "DevToolsActivePort" }));
    const ws = try arena.create(cdp.WebSocket);
    try ws.connect(io, port, try cdp.browserPath(arena, io, port));
    defer ws.close();
    var talk: Client = .{ .arena = arena, .io = io, .session = .{ .ws = ws, .gpa = gpa } };
    _ = try talk.ask("Target.setDiscoverTargets", "{\"discover\":true}");
    const context = try talk.string("Target.createBrowserContext", "{}", "browserContextId");
    const page = try talk.string("Target.createTarget", try std.fmt.allocPrint(arena, "{{\"url\":\"about:blank\",\"browserContextId\":\"{s}\"}}", .{context}), "targetId");
    talk.page = try talk.string("Target.attachToTarget", try std.fmt.allocPrint(arena, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{page}), "sessionId");
    for ([_][2][]const u8{
        .{ "Network.enable", "{}" },
        .{ "Page.enable", "{}" },
        .{ "Page.getFrameTree", "{}" },
        .{ "Page.setLifecycleEventsEnabled", "{\"enabled\":true}" },
        .{ "Runtime.enable", "{}" },
        .{ "Performance.enable", "{}" },
        .{ "Log.enable", "{}" },
        .{ "Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":true,\"flatten\":true}" },
        .{ "Page.addScriptToEvaluateOnNewDocument", "{\"source\":\"//# sourceURL=training\",\"worldName\":\"training\"}" },
        .{ "Emulation.setDeviceMetricsOverride", "{\"width\":800,\"height\":600,\"deviceScaleFactor\":1,\"mobile\":false}" },
    }) |asked| _ = try talk.ask(asked[0], asked[1]);
    if (visit.url) |url| {
        _ = try talk.ask("Page.navigate", try std.fmt.allocPrint(arena, "{{\"url\":\"{s}\"}}", .{url}));
        for (0..500) |_| {
            if (try talk.says("location.protocol === 'http:' && document.readyState === 'complete'", "true")) break;
            try io.sleep(.fromMilliseconds(20), .awake);
        } else return "the page did not load";
        for ([_][2][]const u8{
            .{ "document.title", "\"A first page\"" },
            .{ "document.querySelectorAll('#list > li').length", "3" },
            .{ "Promise.resolve([...document.querySelectorAll('li')].map((item) => item.textContent).join(' '))", "\"one two three\"" },
        }) |asked| if (!try talk.says(asked[0], asked[1])) return try std.fmt.allocPrint(arena, "{s} is not {s}", .{ asked[0], asked[1] });
        const box = try talk.ask("Runtime.evaluate", "{\"expression\":\"(({x, y, width, height}) => [x + width / 2, y + height / 2])(document.querySelector('button').getBoundingClientRect())\",\"returnByValue\":true}");
        const at = box.object.get("result").?.object.get("value").?.array.items;
        for ([_][]const u8{ "mousePressed", "mouseReleased" }) |kind| _ = try talk.ask("Input.dispatchMouseEvent", try std.fmt.allocPrint(arena, "{{\"type\":\"{s}\",\"x\":{f},\"y\":{f},\"button\":\"left\",\"clickCount\":1}}", .{ kind, std.json.fmt(at[0], .{}), std.json.fmt(at[1], .{}) }));
        if (!try talk.says("document.querySelectorAll('#list > li').length", "4")) return "the click added no line";
    }
    if (visit.leaves) {
        talk.page = null;
        _ = try talk.ask("Target.closeTarget", try std.fmt.allocPrint(arena, "{{\"targetId\":\"{s}\"}}", .{page}));
        _ = try talk.ask("Target.disposeBrowserContext", try std.fmt.allocPrint(arena, "{{\"browserContextId\":\"{s}\"}}", .{context}));
    }
    return switch (try child.wait(io)) {
        .exited => |code| if (code == 0) null else try std.fmt.allocPrint(arena, "exit {d}", .{code}),
        else => "ended abnormally",
    };
}

/// The port that the program wrote into `path` once it listened.
fn portIn(arena: Allocator, io: Io, path: []const u8) !u16 {
    for (0..3_000) |_| {
        if (Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(4096))) |text| {
            if (std.mem.indexOfScalar(u8, text, '\n')) |end| return std.fmt.parseInt(u16, text[0..end], 10);
        } else |_| {}
        try io.sleep(.fromMilliseconds(20), .awake);
    }
    return error.DoesNotListen;
}

/// `client`'s side of its connection.
const Client = struct {
    arena: Allocator,
    io: Io,
    session: cdp.Session,
    /// The session of its page. Null: what it asks the browser.
    page: ?[]const u8 = null,

    /// The result of `method`.
    fn ask(self: *Client, method: []const u8, params: []const u8) !std.json.Value {
        const text = try self.session.call(method, params, self.page);
        defer self.session.gpa.free(text);
        const answer = try std.json.parseFromSliceLeaky(std.json.Value, self.arena, text, .{ .allocate = .alloc_always });
        return if (answer == .object) answer.object.get("result") orelse error.Refused else error.Refused;
    }

    fn string(self: *Client, method: []const u8, params: []const u8, field: []const u8) ![]const u8 {
        const result = try self.ask(method, params);
        const value = if (result == .object) result.object.get(field) orelse return error.Refused else return error.Refused;
        return if (value == .string) value.string else error.Refused;
    }

    /// Whether `expression` is in the page what `value` is in JSON.
    fn says(self: *Client, expression: []const u8, value: []const u8) !bool {
        const result = try self.ask("Runtime.evaluate", try std.fmt.allocPrint(self.arena, "{{\"expression\":{f},\"returnByValue\":true,\"awaitPromise\":true}}", .{std.json.fmt(expression, .{})}));
        const said = if (result.object.get("result")) |of| of.object.get("value") orelse return false else return false;
        return std.mem.eql(u8, value, try std.fmt.allocPrint(self.arena, "{f}", .{std.json.fmt(said, .{})}));
    }
};

/// The uid that a snapshot (take_snapshot's text) gives the first element of
/// the role `role`, which stands between spaces: "uid=1_12 button \"Search\"".
fn uidOf(snapshot: []const u8, role: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, snapshot, '\n');
    while (lines.next()) |line| {
        const at = std.mem.indexOf(u8, line, "uid=") orelse continue;
        const said = line[at + "uid=".len ..];
        const end = std.mem.indexOfScalar(u8, said, ' ') orelse continue;
        if (std.mem.startsWith(u8, said[end..], role)) return said[0..end];
    }
    return null;
}

/// An object of JSON with nothing in it. (`.{}` is a list with nothing in it.)
const nothing: struct {} = .{};

/// JSON-RPC, a message a line.
const Talk = struct {
    arena: Allocator,
    reader: *Io.Reader,
    writer: *Io.Writer,
    id: u32 = 0,
    problem: ?[]const u8 = null,

    fn say(self: *Talk, message: anytype) !void {
        try std.json.Stringify.value(message, .{}, self.writer);
        try self.writer.writeByte('\n');
        try self.writer.flush();
    }

    fn tell(self: *Talk, method: []const u8) !void {
        try self.say(.{ .jsonrpc = "2.0", .method = method, .params = nothing });
    }

    fn ask(self: *Talk, method: []const u8, params: anytype) !std.json.Value {
        self.id += 1;
        try self.say(.{ .jsonrpc = "2.0", .id = self.id, .method = method, .params = params });
        while (true) {
            const line = try self.reader.takeDelimiter('\n') orelse return error.SessionEnded;
            const answer = std.json.parseFromSliceLeaky(std.json.Value, self.arena, line, .{ .allocate = .alloc_always }) catch continue;
            if (answer != .object) continue;
            const id = answer.object.get("id") orelse continue;
            if (id == .integer and id.integer == self.id) return answer.object.get("result") orelse error.Refused;
        }
    }

    /// The text of a tool's answer. A tool that fails is the session's problem.
    fn tool(self: *Talk, name: []const u8, arguments: anytype) ![]const u8 {
        const result = try self.ask("tools/call", .{ .name = name, .arguments = arguments });
        var text: std.ArrayList(u8) = .empty;
        if (result == .object) if (result.object.get("content")) |content| if (content == .array) for (content.array.items) |part| {
            if (part == .object) if (part.object.get("text")) |said| if (said == .string) try text.appendSlice(self.arena, said.string);
        };
        const failed = result == .object and if (result.object.get("isError")) |flag| flag == .bool and flag.bool else false;
        if (failed and self.problem == null) self.problem = try std.fmt.allocPrint(self.arena, "{s}: {s}", .{ name, text.items[0..@min(text.items.len, 200)] });
        return text.items;
    }
};

// ----------------------------------------------------------------------------
// The web platform tests.

/// The pages of the files that `list` names, one a line (`#` begins a comment).
/// A file of the tree that is a page is that page. A script (`x.any.js`,
/// `x.window.js`) gets the page that WPT's own server makes of it
/// (tests/wpt/tools/serve/serve.py `WindowHandler`, `AnyHtmlHandler`), written
/// into `made`.
fn writeWptPages(arena: Allocator, io: Io, wpt: []const u8, made: Io.Dir, list: []const u8) ![]const []const u8 {
    var tree = try Io.Dir.cwd().openDir(io, wpt, .{});
    defer tree.close(io);
    var pages: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, list, '\n');
    while (lines.next()) |line| {
        const path = std.mem.trim(u8, line[0 .. std.mem.indexOfScalar(u8, line, '#') orelse line.len], " \t\r");
        if (path.len == 0) continue;
        if (!std.mem.endsWith(u8, path, ".js")) {
            tree.access(io, path, .{}) catch |err| return missing(path, err);
            try pages.append(arena, path);
            continue;
        }
        const script = tree.readFileAlloc(io, path, arena, .limited(16 << 20)) catch |err| return missing(path, err);
        const page = try std.fmt.allocPrint(arena, "{s}.html", .{path[0 .. path.len - ".js".len]});
        if (std.fs.path.dirname(page)) |dir| try made.createDirPath(io, dir);
        try made.writeFile(io, .{ .sub_path = page, .data = try pageOfScript(arena, script, path) });
        try pages.append(arena, page);
    }
    return pages.items;
}

fn missing(path: []const u8, err: anyerror) anyerror {
    std.debug.print("training: tests/profile/wpt.txt names {s}: {t}\n", .{ path, err });
    return error.NoSuchTest;
}

fn pageOfScript(arena: Allocator, script: []const u8, path: []const u8) Allocator.Error![]const u8 {
    var page: std.ArrayList(u8) = .empty;
    try page.appendSlice(arena,
        \\<!doctype html>
        \\<meta charset=utf-8>
        \\<script>self.GLOBAL = { isWindow: () => true, isWorker: () => false, isShadowRealm: () => false };</script>
        \\<script src="/resources/testharness.js"></script>
        \\<script src="/resources/testharnessreport.js"></script>
        \\
    );
    var lines = std.mem.splitScalar(u8, script, '\n');
    while (lines.next()) |line| if (std.mem.cutPrefix(u8, line, "// META: script=")) |src| {
        try page.print(arena, "<script src=\"{s}\"></script>\n", .{std.mem.trimEnd(u8, src, " \r")});
    };
    try page.print(arena, "<div id=log></div>\n<script src=\"/{s}\"></script>\n", .{path});
    return page.items;
}

// ----------------------------------------------------------------------------
// The long documents.

const Document = struct { name: []const u8, title: []const u8, write: *const fn (*Text) Allocator.Error!void };

const documents = [_]Document{
    .{ .name = "article.html", .title = "A long article", .write = writeArticle },
    .{ .name = "shop.html", .title = "A shop", .write = writeShop },
    .{ .name = "forum.html", .title = "A forum", .write = writeForum },
};

const words = "time year people way day man thing woman life child world school state family student group country problem hand part place case week company system program question work government number night point home water room mother area money story fact month lot right study book eye job word business issue side kind head house service friend father power hour game line end member law car city community name president team minute idea kid body information back parent face others level office door health person art war history party result change morning reason research moment air teacher force education foot boy age policy process music market sense nation plan college interest death experience effect use class control field development role effort rate heart drug show leader light voice wife police mind price report decision son view relationship town road arm difference value building action season society tax director position player record paper space ground form event official matter center couple site project activity star table need court";

/// Words and markup in the order that one seed gives: the same bytes on every
/// machine and every day.
const Text = struct {
    arena: Allocator,
    out: std.ArrayList(u8) = .empty,
    random: std.Random.DefaultPrng = .init(790),

    fn put(self: *Text, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
        try self.out.print(self.arena, fmt, args);
    }
    fn below(self: *Text, n: u32) u32 {
        return self.random.random().uintLessThan(u32, n);
    }
    fn word(self: *Text) []const u8 {
        const all = comptime list: {
            @setEvalBranchQuota(20_000);
            var it = std.mem.splitScalar(u8, words, ' ');
            var found: []const []const u8 = &.{};
            while (it.next()) |w| found = found ++ &[_][]const u8{w};
            break :list found;
        };
        return all[self.below(all.len)];
    }
    /// `n` words, the first with a capital letter.
    fn phrase(self: *Text, n: usize) Allocator.Error![]const u8 {
        var text: std.ArrayList(u8) = .empty;
        for (0..n) |i| try text.print(self.arena, "{s}{s}", .{ if (i == 0) "" else " ", self.word() });
        text.items[0] = std.ascii.toUpper(text.items[0]);
        return text.items;
    }
    /// About `n` words of prose, with the links and emphasis that prose has.
    fn prose(self: *Text, n: usize) Allocator.Error!void {
        var left = n;
        while (left > 0) {
            const len = 6 + self.below(12);
            left -|= len;
            switch (self.below(8)) {
                0, 1 => try self.put("{s} <a href=\"/{s}/{d}\">{s}</a>", .{ try self.phrase(len / 2), self.word(), self.below(900), try self.phrase(len - len / 2) }),
                2 => try self.put("{s} <em>{s}</em>", .{ try self.phrase(len - 1), self.word() }),
                3 => try self.put("{s} &mdash; <code>{s}()</code>", .{ try self.phrase(len), self.word() }),
                else => try self.put("{s}", .{try self.phrase(len)}),
            }
            try self.put("{s} ", .{([_][]const u8{ ".", ".", ".", "?", "!" })[self.below(5)]});
        }
    }
};

/// The first small page of `lists`: a style, a script, a few lines.
const first_page = "first.html";
const first_page_text =
    \\<!DOCTYPE html>
    \\<html lang="en">
    \\<head>
    \\<meta charset="utf-8">
    \\<title>A first page</title>
    \\<style>body { font-family: sans-serif; margin: 2em } .note { color: #555 }</style>
    \\</head>
    \\<body>
    \\<h1>A first page</h1>
    \\<p class="note">It has <a href="/article.html">one link</a> and <span id="count">no</span> lines.</p>
    \\<ul id="list"></ul>
    \\<button id="more">More</button>
    \\<script>
    \\const list = document.getElementById('list');
    \\function add(text) {
    \\  const item = document.createElement('li');
    \\  item.textContent = text;
    \\  list.appendChild(item);
    \\  document.getElementById('count').textContent = list.children.length;
    \\}
    \\['one', 'two', 'three'].forEach(add);
    \\document.getElementById('more').addEventListener('click', () => add('more'));
    \\</script>
    \\</body>
    \\</html>
    \\
;

fn writeDocuments(arena: Allocator, io: Io, dir: Io.Dir) !void {
    try dir.writeFile(io, .{ .sub_path = first_page, .data = first_page_text });
    for (documents) |document| {
        var text: Text = .{ .arena = arena };
        try text.put(
            \\<!DOCTYPE html>
            \\<html lang="en">
            \\<head>
            \\<meta charset="utf-8">
            \\<title>{s}</title>
            \\<meta name="description" content="{s}">
            \\<link rel="canonical" href="https://example.com/{s}">
            \\<link rel="stylesheet" href="_page.css">
            \\<style>.lead {{ font-size: 1.2em }} .side {{ float: right; width: 30% }} @media print {{ nav {{ display: none }} }}</style>
            \\</head>
            \\<body>
            \\<header class="bar"><a href="/" class="logo"><img src="data:," alt="Logo"></a><nav aria-label="Main"><ul>
        , .{ document.title, try text.phrase(14), document.name });
        for (0..9) |i| try text.put("<li><a href=\"/{d}\">{s}</a></li>", .{ i, try text.phrase(1) });
        try text.put("</ul></nav><form role=\"search\" action=\"/search\"><input type=\"search\" name=\"q\" aria-label=\"Search\"><button>Search</button></form></header>\n<main>\n", .{});
        try document.write(&text);
        try text.put("</main>\n<footer><p>&copy; 2026 Example. <a href=\"/legal\">Legal</a></p><ul>", .{});
        for (0..20) |i| try text.put("<li><a href=\"/f/{d}\">{s}</a></li>", .{ i, try text.phrase(2) });
        try text.put("</ul></footer>\n</body>\n</html>\n", .{});
        try dir.writeFile(io, .{ .sub_path = document.name, .data = text.out.items });
    }
    // What the pages fetch (tests/profile/net.html).
    var items: std.ArrayList(u8) = .empty;
    for (0..200) |i| try items.print(arena, "{s}{{\"id\":{d},\"name\":\"Item {d}\",\"tags\":[\"a{d}\",\"b{d}\"],\"done\":{},\"price\":{d}.25}}", .{ if (i == 0) "[" else ",", i, i, i % 7, i % 5, i % 3 == 0, i });
    try items.append(arena, ']');
    try dir.writeFile(io, .{ .sub_path = "items.json", .data = items.items });
    var plain: Text = .{ .arena = arena };
    while (plain.out.items.len < 200_000) try plain.put("{s}. ", .{try plain.phrase(11)});
    try dir.writeFile(io, .{ .sub_path = "text.txt", .data = plain.out.items });
}

fn writeArticle(text: *Text) Allocator.Error!void {
    try text.put("<article><h1>{s}</h1><p class=\"lead\">", .{try text.phrase(6)});
    try text.prose(30);
    try text.put("</p>\n", .{});
    for (0..26) |i| {
        try text.put("<h2 id=\"s{d}\">{s}</h2>\n", .{ i, try text.phrase(4) });
        for (0..4) |_| {
            try text.put("<p>", .{});
            try text.prose(30 + text.below(80));
            try text.put("</p>\n", .{});
        }
        if (i % 4 == 1) {
            try text.put("<ul>", .{});
            for (0..7) |k| {
                try text.put("<li>", .{});
                try text.prose(12);
                if (k % 3 == 0) try text.put("<ul><li>{s}</li><li>{s}</li></ul>", .{ try text.phrase(5), try text.phrase(4) });
                try text.put("</li>", .{});
            }
            try text.put("</ul>\n", .{});
        }
        if (i % 5 == 2) {
            try text.put("<table><caption>{s}</caption><thead><tr>", .{try text.phrase(4)});
            for (0..5) |_| try text.put("<th scope=\"col\">{s}</th>", .{try text.phrase(1)});
            try text.put("</tr></thead><tbody>", .{});
            for (0..12) |_| {
                try text.put("<tr><td>{s}</td>", .{try text.phrase(2)});
                for (0..4) |_| try text.put("<td>{d}</td>", .{text.below(9999)});
                try text.put("</tr>", .{});
            }
            try text.put("</tbody></table>\n", .{});
        }
        if (i % 6 == 3) {
            try text.put("<pre><code class=\"language-js\">", .{});
            for (0..12) |k| try text.put("const {s} = ({s}) =&gt; {s} &amp;&amp; {d} &lt; 3;\n", .{ text.word(), text.word(), text.word(), k });
            try text.put("</code></pre>\n", .{});
        }
        if (i % 7 == 4) {
            try text.put("<blockquote><p>", .{});
            try text.prose(25);
            try text.put("</p><cite>{s}</cite></blockquote><figure><img src=\"data:,\" alt=\"{s}\" width=\"600\" height=\"400\"><figcaption>{s}</figcaption></figure>\n", .{ try text.phrase(2), try text.phrase(5), try text.phrase(8) });
        }
    }
    try text.put("</article><aside class=\"side\"><h2>Related</h2><ol>", .{});
    for (0..15) |i| try text.put("<li><a href=\"/r/{d}\">{s}</a></li>", .{ i, try text.phrase(6) });
    try text.put("</ol></aside>\n", .{});
}

fn writeShop(text: *Text) Allocator.Error!void {
    try text.put("<h1>Shop</h1><div class=\"grid\">\n", .{});
    for (0..180) |i| {
        try text.put("<div class=\"card{s}\" data-id=\"{d}\" itemscope itemtype=\"https://schema.org/Product\"><a href=\"/p/{d}\"><img src=\"data:,\" alt=\"{s}\">", .{ if (i % 9 == 0) " paid" else "", i, i, try text.phrase(2) });
        try text.put("<h3 itemprop=\"name\">{s}</h3></a><p class=\"price\"><span itemprop=\"price\">{d}.99</span> EUR</p><div role=\"img\" aria-label=\"{d} of 5 stars\"></div>", .{ try text.phrase(3), 1 + text.below(200), 1 + text.below(5) });
        try text.put("<button type=\"button\" class=\"btn\" aria-describedby=\"d{d}\">Add to cart</button><p id=\"d{d}\" class=\"hidden\">{s}</p></div>\n", .{ i, i, try text.phrase(12) });
    }
    try text.put("</div>\n", .{});
}

fn writeForum(text: *Text) Allocator.Error!void {
    try text.put("<h1>{s}</h1><table class=\"threads\"><tbody>\n", .{try text.phrase(5)});
    for (0..150) |i| {
        try text.put("<tr class=\"thread\" id=\"{d}\"><td align=\"right\" class=\"title\"><span class=\"rank\">{d}.</span></td><td class=\"vote\"><center><a id=\"up_{d}\" href=\"vote?id={d}\"><div class=\"arrow\" title=\"upvote\"></div></a></center></td>", .{ i, i, i, i });
        try text.put("<td class=\"title\"><a href=\"https://{s}.example/{d}\">{s}</a><span class=\"from\"> (<a href=\"from?site=x\">x.example</a>)</span></td></tr>", .{ text.word(), i, try text.phrase(8) });
        const who = text.word();
        try text.put("<tr><td colspan=\"2\"></td><td class=\"below\"><span class=\"score\">{d} points</span> by <a href=\"user?id={s}\" class=\"user\">{s}</a> <span class=\"age\"><a href=\"item?id={d}\">{d} hours ago</a></span> | <a href=\"hide?id={d}\">hide</a> | <a href=\"item?id={d}\">{d}&nbsp;comments</a></td></tr><tr class=\"gap\" style=\"height:5px\"></tr>\n", .{ text.below(900), who, who, i, 1 + text.below(23), i, i, text.below(300) });
    }
    try text.put("</tbody></table>\n", .{});
}

// ----------------------------------------------------------------------------
// Tests.

test "a page says whether it came to its end, and what failed on the way" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    try testing.expectEqual(null, try saidByPage(arena, "<body><p>x</p><div class=\"fine\" id=\"done\"></div></body>"));
    try testing.expectEqualStrings("events: TypeError: x", (try saidByPage(arena, "<div class=\"failed\" id=\"done\">events: TypeError: x</div></body>")).?);
    try testing.expectEqualStrings("it did not come to its end", (try saidByPage(arena, "<body></body>")).?);
}

test "a session says JSON-RPC, a message a line, and a tool that fails is what went wrong with it" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var answers: Io.Reader = .fixed(
        \\{"jsonrpc":"2.0","method":"notifications/message","params":{}}
        \\{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18"}}
        \\{"jsonrpc":"2.0","id":2,"result":{"content":[{"type":"text","text":"uid=1_0 "},{"type":"text","text":"button"}]}}
        \\{"jsonrpc":"2.0","id":3,"result":{"content":[{"type":"text","text":"no such element"}],"isError":true}}
        \\{"jsonrpc":"2.0","id":4,"error":{"code":-32602,"message":"Invalid params"}}
        \\
    );
    var said: Io.Writer.Allocating = .init(arena);
    var talk: Talk = .{ .arena = arena, .reader = &answers, .writer = &said.writer };
    _ = try talk.ask("initialize", .{ .capabilities = nothing });
    try talk.tell("notifications/initialized");
    try testing.expectEqualStrings(
        \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"capabilities":{}}}
        \\{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}
        \\
    , said.written());
    try testing.expectEqualStrings("uid=1_0 button", try talk.tool("take_snapshot", nothing));
    try testing.expectEqual(null, talk.problem);
    try testing.expectEqualStrings("no such element", try talk.tool("click", .{ .uid = "1_2" }));
    try testing.expectEqualStrings("click: no such element", talk.problem.?);
    try testing.expectError(error.Refused, talk.ask("tools/list", nothing));
    try testing.expectError(error.SessionEnded, talk.ask("tools/list", nothing));
}

test "a page of any length, and one that ends with an error" {
    // The shell of a POSIX system stands for a crane.
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var dir = testing.tmpDir(.{});
    defer dir.cleanup();
    var environ: std.process.Environ.Map = .init(arena);
    const path = try dir.dir.realPathFileAlloc(testing.io, ".", arena);
    var runner: Runner = .{ .gpa = testing.allocator, .io = testing.io, .options = .{ .program = "", .commit = "", .fw_matrix = "", .frameworks_dir = "", .pages = "", .wpt = "", .work = path, .at_once = 1, .environ = &environ } };
    const out = try std.fs.path.join(arena, &.{ path, "out" });
    const err = try std.fs.path.join(arena, &.{ path, "err" });
    try testing.expectEqual(0, try runner.finish(arena, &.{ "/bin/sh", "-c", "i=0; while [ $i -lt 5000 ]; do echo \"line $i of what a long page prints on its standard output\"; i=$((i+1)); done; echo \"$CRANE_COUNTERS\" >&2" }, "wpt/dom/a b.html", out, err));
    try testing.expect((try dir.dir.readFileAlloc(testing.io, "out", arena, .unlimited)).len > 200_000);
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "{s}/wpt/dom/a b.html\n", .{path}), try dir.dir.readFileAlloc(testing.io, "err", arena, .unlimited));
    // It is there before the program is.
    try dir.dir.access(testing.io, "wpt/dom/a b.html", .{});
    try testing.expectEqual(7, try runner.finish(arena, &.{ "/bin/sh", "-c", "echo x; exit 7" }, null, null, err));
    try testing.expectEqual(255, try runner.finish(arena, &.{ "/bin/sh", "-c", "kill -9 $$" }, null, null, err));
}

test "the list has a run for each of the first uses, and one for each training page" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var dir = testing.tmpDir(.{});
    defer dir.cleanup();
    for ([_][]const u8{ "forms.html", "net.html", "net.js" }) |name| try dir.dir.writeFile(testing.io, .{ .sub_path = name, .data = "" });
    var environ: std.process.Environ.Map = .init(arena);
    const path = try dir.dir.realPathFileAlloc(testing.io, ".", arena);
    var runner: Runner = .{ .gpa = testing.allocator, .io = testing.io, .options = .{ .program = "", .commit = "", .fw_matrix = "", .frameworks_dir = "", .pages = path, .wpt = "", .work = path, .at_once = 1, .environ = &environ, .calls = "" } };
    try addLists(&runner, arena, 80);
    var fronts: [by_use.Use.fronts]usize = @splat(0);
    var names: std.StringHashMapUnmanaged(void) = .empty;
    var pages: usize = 0;
    var files: usize = 0;
    for (runner.jobs.items) |job| {
        try testing.expectEqualStrings(lists, job.group);
        switch (job.kind) {
            .page => |page| for (page.urls) |url| if (std.mem.startsWith(u8, url, "file:///")) {
                files += 1;
            },
            else => {},
        }
        // Two runs of one name would write one file.
        try testing.expect(!(try names.getOrPut(arena, job.what)).found_existing);
        if (frontOf(job.what)) |front| fronts[front] += 1 else pages += 1;
    }
    try testing.expectEqualSlices(usize, &.{ 1, 4, 1, 1, 1 }, &fronts);
    // A first page is one from the disk as well: a command that prints a file.
    try testing.expectEqual(1, files);
    // The two of tests/profile; each document opened, read by an agent, and one of them printed twice.
    try testing.expectEqual(2 + 2 * documents.len + 2, pages);
    try testing.expectEqual(0, frontOf("at-rest"));
    try testing.expectEqual(null, frontOf("net.html"));
}

test "what a program does before its first page is in the counts too, and no page is there twice" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const open: @FieldType(Job, "kind") = .{ .open = "about:blank" };
    for ([_][]const u8{ "at-rest", "first-open", "first-markdown", "client-blank", "visit-first", "leave-first" }) |what|
        try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "start/{s}", .{what}), (try countedIn(arena, .{ .group = lists, .what = what, .kind = open })).?);
    for ([_][]const u8{ "net.html", "session-shop.html", "dump-markdown" }) |what|
        try testing.expectEqual(null, try countedIn(arena, .{ .group = lists, .what = what, .kind = open }));
    try testing.expectEqualStrings("own/net.html", (try countedIn(arena, .{ .group = "own", .what = "net.html", .kind = open })).?);
    // A name that leads out of the group's directory is its own file's, whatever a list says.
    try testing.expectEqualStrings("wpt/dom/x.html?a=b", (try countedIn(arena, .{ .group = "wpt", .what = "dom/x.html?a=b", .kind = open })).?);
}

test "a snapshot's first element of a role" {
    const snapshot = "uid=1_0 RootWebArea \"A shop\"\n  uid=1_4 link \"Logo\"\n  uid=1_12 searchbox \"Search\"\n  uid=1_13 button \"Search\"\n  uid=1_20 button \"Add\"\n";
    try testing.expectEqualStrings("1_13", uidOf(snapshot, " button ").?);
    try testing.expectEqualStrings("1_12", uidOf(snapshot, " searchbox ").?);
    try testing.expectEqual(null, uidOf(snapshot, " slider "));
}

test "a list's scripts get a page that runs them, and a name that is not there is an error" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const io = testing.io;
    var tree = testing.tmpDir(.{});
    defer tree.cleanup();
    try tree.dir.createDirPath(io, "streams");
    try tree.dir.writeFile(io, .{ .sub_path = "streams/tee.any.js", .data = "// META: global=window,worker\n// META: script=../resources/rs-utils.js\ntest(() => {});\n" });
    try tree.dir.writeFile(io, .{ .sub_path = "streams/idl.html", .data = "<!doctype html>" });
    var made = testing.tmpDir(.{});
    defer made.cleanup();
    const wpt = try tree.dir.realPathFileAlloc(io, ".", arena);
    const pages = try writeWptPages(arena, io, wpt, made.dir, "# streams\nstreams/idl.html\nstreams/tee.any.js  # split in two\n\n");
    try testing.expectEqual(2, pages.len);
    try testing.expectEqualStrings("streams/idl.html", pages[0]);
    try testing.expectEqualStrings("streams/tee.any.html", pages[1]);
    const page = try made.dir.readFileAlloc(io, "streams/tee.any.html", arena, .limited(4096));
    try testing.expect(std.mem.indexOf(u8, page, "<script src=\"../resources/rs-utils.js\"></script>\n<div id=log></div>\n<script src=\"/streams/tee.any.js\"></script>\n") != null);
}

test "the documents are the same bytes each time, and long" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var twice: [2]testing.TmpDir = .{ testing.tmpDir(.{}), testing.tmpDir(.{}) };
    defer for (&twice) |*dir| dir.cleanup();
    for (&twice) |*dir| try writeDocuments(arena, testing.io, dir.dir);
    for (documents) |document| {
        const first = try twice[0].dir.readFileAlloc(testing.io, document.name, arena, .limited(1 << 20));
        try testing.expectEqualStrings(first, try twice[1].dir.readFileAlloc(testing.io, document.name, arena, .limited(1 << 20)));
        try testing.expect(first.len > 40_000);
        try testing.expect(std.mem.endsWith(u8, first, "</html>\n"));
    }
}
