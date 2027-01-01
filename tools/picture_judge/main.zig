//! picture_judge: how far Crane's picture of a page is from what Chrome, Firefox and Safari draw (GitHub #717).
//!
//!   picture_judge pages --out=<folder> [--fonts=<folder>]
//!       the made pages (pages.zig): one feature of CSS or HTML each
//!   picture_judge references --pages=<folder> --out=<folder> --browser=<name>=<program>... [--size=800x600] [--only=<start>] [--jobs=4]
//!       each page of the folder as each browser draws it: <out>/<page>/<name>.png
//!   picture_judge score --references=<folder> (--crane=<program> | --lists) [--only=<start>] [--jobs=8] [--out=<folder>]
//!       the same pages in Crane beside those, or display lists alone (<page>/list.cdl), which need no browser: a line for each page, the worst first, and one for all;
//!       with --out, <page>.png there for each that is off: ours, the nearest browser's, and what is off between them
//!   picture_judge compare <ours.png> <theirs.png> [--out=<file.png>]
//!   picture_judge draw <list.cdl> --out=<file.png> [--scale=1]
//!   picture_judge pdf [<list.cdl>...] --out=<file.pdf> [--pictures=<folder>]
//!       the lists as a document, a page for each, or the lists made by hand; with --pictures, each as the plain drawer has it, <name>.png there: for readers of other people's, which
//!       have to show the same
//!
//! THE SCORE of a page is its distance (compare.zig) from the nearest browser. Where the browsers are not one of a mind the page says so, and by how much: a picture that is
//! as near to one of them as they are to one another is as good as theirs.
//!
//! A `<program>` is `chrome:<path>` or `firefox:<path>`, whose own command lines take a picture, or the path of a program that is called with an address, a file to write, a width
//! and a height. (Safari takes no picture by a command line; a program with a WebKit view does.)
//!
//! The references are kept outside the repository: they are large, and are made once for a version of the browsers.

const std = @import("std");
const dl = @import("display_list");
const plain = @import("plain");
const raster = @import("raster");
const pdf = @import("pdf");
const compare = @import("compare.zig");
const pages = @import("pages.zig");
const Picture = @import("picture.zig").Picture;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Dir = std.Io.Dir;

const usage =
    \\usage: picture_judge pages --out=<folder> [--fonts=<folder>]
    \\       picture_judge references --pages=<folder> --out=<folder> --browser=<name>=<program>... [--size=800x600] [--only=<start>] [--jobs=4]
    \\       picture_judge score --references=<folder> (--crane=<program> | --lists) [--only=<start>] [--jobs=8] [--out=<folder>]
    \\       picture_judge compare <ours.png> <theirs.png> [--out=<file.png>]
    \\       picture_judge draw <list.cdl> --out=<file.png> [--scale=1]
    \\       picture_judge pdf [<list.cdl>...] --out=<file.pdf> [--pictures=<folder>]
    \\       (<program>: chrome:<path>, firefox:<path>, or a program that is called with <address> <file.png> <width> <height>)
    \\
;

const browsers = [_][]const u8{ "chrome", "firefox", "safari" };

const Size = struct { width: u32 = 800, height: u32 = 600 };

/// What takes a picture of a page.
const Program = struct {
    kind: enum { chrome, firefox, other },
    path: []const u8,

    fn of(text: []const u8) Program {
        inline for (.{ "chrome", "firefox" }) |name| if (std.mem.startsWith(u8, text, name ++ ":")) return .{ .kind = @field(@FieldType(Program, "kind"), name), .path = text[name.len + 1 ..] };
        return .{ .kind = .other, .path = text };
    }

    /// Its command line. `own` is an empty folder of this picture's.
    fn arguments(self: Program, arena: Allocator, address: []const u8, file: []const u8, own: []const u8, size: Size) Allocator.Error![]const []const u8 {
        const width = try std.fmt.allocPrint(arena, "{d}", .{size.width});
        const height = try std.fmt.allocPrint(arena, "{d}", .{size.height});
        return arena.dupe([]const u8, switch (self.kind) {
            .chrome => &.{
                self.path,                                                                  "--headless",
                "--no-sandbox",                                                             "--hide-scrollbars",
                "--no-first-run",                                                           "--disable-background-networking",
                "--force-device-scale-factor=1",                                            "--force-color-profile=srgb",
                try std.fmt.allocPrint(arena, "--window-size={s},{s}", .{ width, height }), try std.fmt.allocPrint(arena, "--user-data-dir={s}", .{own}),
                try std.fmt.allocPrint(arena, "--screenshot={s}", .{file}),                 "--virtual-time-budget=5000",
                address,
            },
            .firefox => &.{ self.path, "--headless", "--no-remote", "--profile", own, try std.fmt.allocPrint(arena, "--window-size={s},{s}", .{ width, height }), "--screenshot", file, address },
            .other => &.{ self.path, address, file, width, height },
        });
    }

    /// The picture of the page at `address`, or null where there is none in a minute.
    fn take(self: Program, arena: Allocator, io: Io, address: []const u8, file: []const u8, size: Size) !?Picture {
        const own = try std.fmt.allocPrint(arena, "{s}.own", .{file});
        try Dir.cwd().createDirPath(io, own);
        defer Dir.cwd().deleteTree(io, own) catch {};
        Dir.cwd().deleteFile(io, file) catch {};
        const argv = try self.arguments(arena, address, file, own, size);
        const said = std.process.run(arena, io, .{ .argv = argv, .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } } }) catch |err| {
            std.debug.print("{s}: {t}\n", .{ self.path, err });
            return null;
        };
        const bytes = Dir.cwd().readFileAlloc(io, file, arena, .limited(256 << 20)) catch {
            std.debug.print("{s} took no picture of {s}: {s}\n", .{ self.path, address, said.stderr[0..@min(said.stderr.len, 300)] });
            return null;
        };
        return Picture.read(arena, bytes) catch null;
    }
};

const Named = struct { name: []const u8, program: Program };

/// `work(context, i)` for every i under `n`, `jobs` at a time.
fn each(gpa: Allocator, jobs: usize, n: usize, context: anytype, comptime work: fn (@TypeOf(context), usize) void) !void {
    const Shared = struct {
        next: std.atomic.Value(usize) = .init(0),
        n: usize,
        context: @TypeOf(context),

        fn run(self: *@This()) void {
            while (true) {
                const i = self.next.fetchAdd(1, .monotonic);
                if (i >= self.n) return;
                work(self.context, i);
            }
        }
    };
    var shared: Shared = .{ .n = n, .context = context };
    const threads = try gpa.alloc(std.Thread, @min(@max(jobs, 1), @max(n, 1)));
    defer gpa.free(threads);
    var begun: usize = 0;
    defer for (threads[0..begun]) |thread| thread.join();
    for (threads) |*thread| {
        thread.* = try std.Thread.spawn(.{}, Shared.run, .{&shared});
        begun += 1;
    }
}

const Options = struct {
    arguments: []const []const u8,

    fn value(self: Options, name: []const u8) ?[]const u8 {
        for (self.arguments) |a| if (a.len > name.len + 2 and std.mem.startsWith(u8, a, "--") and std.mem.startsWith(u8, a[2..], name) and a[name.len + 2] == '=') return a[name.len + 3 ..];
        return null;
    }

    fn need(self: Options, name: []const u8) []const u8 {
        return self.value(name) orelse end("--{s}=<value> is missing\n{s}", .{ name, usage });
    }

    fn has(self: Options, name: []const u8) bool {
        for (self.arguments) |a| if (a.len == name.len + 2 and std.mem.startsWith(u8, a, "--") and std.mem.eql(u8, a[2..], name)) return true;
        return false;
    }

    fn number(self: Options, name: []const u8, other: usize) usize {
        const text = self.value(name) orelse return other;
        return std.fmt.parseInt(usize, text, 10) catch end("--{s}={s} is no number\n", .{ name, text });
    }

    /// What stands for itself: the files of `compare` and `draw`.
    fn plainOnes(self: Options, arena: Allocator) ![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        for (self.arguments) |a| if (!std.mem.startsWith(u8, a, "--")) try out.append(arena, a);
        return out.items;
    }
};

fn end(comptime text: []const u8, arguments: anytype) noreturn {
    std.debug.print("picture_judge: " ++ text, arguments);
    std.process.exit(2);
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 2) end("{s}", .{usage});
    const options: Options = .{ .arguments = @ptrCast(args[2..]) };
    const io = init.io;
    var buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writer(io, &buffer);
    const out = &stdout.interface;
    defer out.flush() catch {};
    const what = args[1];
    if (std.mem.eql(u8, what, "pages")) return writePages(arena, io, options);
    if (std.mem.eql(u8, what, "references")) return references(init.gpa, arena, io, options, out);
    if (std.mem.eql(u8, what, "score")) return score(init.gpa, arena, io, options, out);
    if (std.mem.eql(u8, what, "compare")) return compareTwo(arena, io, options, out);
    if (std.mem.eql(u8, what, "draw")) return drawList(arena, io, options);
    if (std.mem.eql(u8, what, "pdf")) return writeDocument(arena, io, options);
    end("{s}", .{usage});
}

fn writeFile(io: Io, path: []const u8, bytes: []const u8) !void {
    return Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes });
}

fn readPicture(arena: Allocator, io: Io, path: []const u8) !Picture {
    const bytes = Dir.cwd().readFileAlloc(io, path, arena, .limited(256 << 20)) catch |err| end("{s}: {t}\n", .{ path, err });
    return Picture.read(arena, bytes) catch end("{s} is no picture\n", .{path});
}

fn writePages(arena: Allocator, io: Io, options: Options) !void {
    const folder = options.need("out");
    try Dir.cwd().createDirPath(io, folder);
    for (try pages.all(arena)) |page| try writeFile(io, try std.fmt.allocPrint(arena, "{s}/{s}.html", .{ folder, page.name }), page.text);
    try writeFile(io, try std.fmt.allocPrint(arena, "{s}/picture.png", .{folder}), try pages.picture(arena));
    // The same letters in every browser, on every system.
    if (options.value("fonts")) |from| for (pages.fonts) |name| {
        const bytes = Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(arena, "{s}/{s}", .{ from, name }), arena, .limited(16 << 20)) catch |err| end("{s}/{s}: {t}\n", .{ from, name, err });
        try writeFile(io, try std.fmt.allocPrint(arena, "{s}/{s}", .{ folder, name }), bytes);
    };
}

/// The names of what is in `folder` and ends so, in their order.
fn namesIn(arena: Allocator, io: Io, folder: []const u8, ending: []const u8, only: []const u8) ![][]const u8 {
    var dir = Dir.cwd().openDir(io, folder, .{ .iterate = true }) catch |err| end("{s}: {t}\n", .{ folder, err });
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |entry| if (std.mem.endsWith(u8, entry.name, ending) and std.mem.startsWith(u8, entry.name, only)) try names.append(arena, try arena.dupe(u8, entry.name[0 .. entry.name.len - ending.len]));
    std.mem.sort([]const u8, names.items, {}, struct {
        fn before(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.before);
    return names.items;
}

const Making = struct {
    gpa: Allocator,
    io: Io,
    pages: []const u8,
    out: []const u8,
    names: []const []const u8,
    named: []const Named,
    size: Size,
    failed: std.atomic.Value(usize) = .init(0),

    fn one(self: *Making, i: usize) void {
        self.tryOne(i) catch |err| {
            std.debug.print("{t}\n", .{err});
            _ = self.failed.fetchAdd(1, .monotonic);
        };
    }

    fn tryOne(self: *Making, i: usize) !void {
        var arena_state: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const name = self.names[i / self.named.len];
        const browser = &self.named[i % self.named.len];
        const folder = try std.fmt.allocPrint(arena, "{s}/{s}", .{ self.out, name });
        try Dir.cwd().createDirPath(self.io, folder);
        const address = try std.fmt.allocPrint(arena, "{s}{s}/{s}.html", .{ if (std.mem.indexOf(u8, self.pages, "://") == null) "file://" else "", self.pages, name });
        const file = try std.fmt.allocPrint(arena, "{s}/{s}.png", .{ folder, browser.name });
        if (try browser.program.take(arena, self.io, address, file, self.size) == null) _ = self.failed.fetchAdd(1, .monotonic);
    }
};

fn sizeOf(options: Options) Size {
    const text = options.value("size") orelse return .{};
    const x = std.mem.indexOfScalar(u8, text, 'x') orelse end("--size={s}: as 800x600\n", .{text});
    return .{
        .width = std.fmt.parseInt(u32, text[0..x], 10) catch end("--size={s}: as 800x600\n", .{text}),
        .height = std.fmt.parseInt(u32, text[x + 1 ..], 10) catch end("--size={s}: as 800x600\n", .{text}),
    };
}

/// A path as every program has it, whatever folder it stands in.
fn whole(arena: Allocator, io: Io, path: []const u8) ![]const u8 {
    return Dir.cwd().realPathFileAlloc(io, path, arena) catch |err| end("{s}: {t}\n", .{ path, err });
}

fn references(gpa: Allocator, arena: Allocator, io: Io, options: Options, out: *Io.Writer) !void {
    const folder = try whole(arena, io, options.need("pages"));
    try Dir.cwd().createDirPath(io, options.need("out"));
    var named: std.ArrayList(Named) = .empty;
    for (options.arguments) |a| if (std.mem.startsWith(u8, a, "--browser=")) {
        const text = a["--browser=".len..];
        const is = std.mem.indexOfScalar(u8, text, '=') orelse end("--browser=<name>=<program>\n", .{});
        try named.append(arena, .{ .name = text[0..is], .program = .of(text[is + 1 ..]) });
    };
    if (named.items.len == 0) end("--browser=<name>=<program> is missing\n{s}", .{usage});
    var making: Making = .{
        .gpa = gpa,
        .io = io,
        .pages = folder,
        .out = try whole(arena, io, options.need("out")),
        .names = try namesIn(arena, io, folder, ".html", options.value("only") orelse ""),
        .named = named.items,
        .size = sizeOf(options),
    };
    // What the score asks Crane for, with the size and the place of the pages.
    try writeFile(io, try std.fmt.allocPrint(arena, "{s}/made-from.txt", .{making.out}), try std.fmt.allocPrint(arena, "{s}\n{d}x{d}\n", .{ folder, making.size.width, making.size.height }));
    try each(gpa, options.number("jobs", 4), making.names.len * named.items.len, &making, Making.one);
    try out.print("{d} pages in {d} browsers, {d} pictures missing\n", .{ making.names.len, named.items.len, making.failed.load(.monotonic) });
}

const Row = struct {
    name: []const u8,
    /// Null: there is no picture of Crane's.
    ours: ?compare.Distance = null,
    nearest: []const u8 = "",
    /// How far the two browsers are from one another that are nearest, in a hundred; null: there are not two.
    theirs: ?f64 = null,

    fn worse(_: void, a: Row, b: Row) bool {
        const x = if (a.ours) |d| d.share() else 101;
        const y = if (b.ours) |d| d.share() else 101;
        return if (x != y) x > y else std.mem.lessThan(u8, a.name, b.name);
    }

    /// As near to a browser as they are to one another, or a pixel in a thousand of what is there.
    fn isGood(self: *const Row) bool {
        const ours = self.ours orelse return false;
        return ours.share() <= @max(self.theirs orelse 0, 0.1);
    }
};

const Scoring = struct {
    gpa: Allocator,
    io: Io,
    folder: []const u8,
    pages: []const u8,
    size: Size,
    crane: ?Program,
    out: ?[]const u8,
    rows: []Row,

    fn one(self: *Scoring, i: usize) void {
        self.tryOne(&self.rows[i]) catch |err| std.debug.print("{s}: {t}\n", .{ self.rows[i].name, err });
    }

    fn tryOne(self: *Scoring, row: *Row) !void {
        var arena_state: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const own = try std.fmt.allocPrint(arena, "{s}/{s}", .{ self.folder, row.name });
        var theirs: [browsers.len]?Picture = @splat(null);
        for (browsers, &theirs) |name, *to| {
            const bytes = Dir.cwd().readFileAlloc(self.io, try std.fmt.allocPrint(arena, "{s}/{s}.png", .{ own, name }), arena, .limited(256 << 20)) catch continue;
            to.* = Picture.read(arena, bytes) catch null;
        }
        for (0..browsers.len) |a| for (a + 1..browsers.len) |b| if (theirs[a] != null and theirs[b] != null) {
            const between = compare.distance(&theirs[a].?, &theirs[b].?, null).share();
            row.theirs = @min(row.theirs orelse 100, between);
        };
        const ours = (try self.picture(arena, own, row.name)) orelse return;
        var nearest: ?usize = null;
        for (&theirs, 0..) |*their, k| if (their.*) |*one_of_them| {
            const found = compare.distance(&ours, one_of_them, null);
            if (row.ours == null or found.share() < row.ours.?.share()) {
                row.ours = found;
                row.nearest = browsers[k];
                nearest = k;
            }
        };
        const folder = self.out orelse return;
        const at = nearest orelse return;
        if (row.ours.?.off == 0) return;
        const beside = try compare.beside(arena, &ours, &theirs[at].?);
        try writeFile(self.io, try std.fmt.allocPrint(arena, "{s}/{s}.png", .{ folder, row.name }), try beside.encode(arena));
    }

    /// Crane's picture: the browser's, or that of the page's display list.
    fn picture(self: *Scoring, arena: Allocator, own: []const u8, name: []const u8) !?Picture {
        if (self.crane) |program| {
            const address = try std.fmt.allocPrint(arena, "{s}{s}/{s}.html", .{ if (std.mem.indexOf(u8, self.pages, "://") == null) "file://" else "", self.pages, name });
            return program.take(arena, self.io, address, try std.fmt.allocPrint(arena, "{s}/crane.png", .{own}), self.size);
        }
        return ofList(arena, self.io, try std.fmt.allocPrint(arena, "{s}/list.cdl", .{own}), self.size, 1);
    }
};

/// What a display list's file shows. (Drawn the plain way until there is the raster.)
fn ofList(arena: Allocator, io: Io, path: []const u8, size: ?Size, scale: f64) !?Picture {
    const bytes = Dir.cwd().readFileAllocOptions(io, path, arena, .limited(1 << 30), .@"8", null) catch return null;
    const owned = dl.file.read(arena, bytes) catch {
        std.debug.print("{s} is no display list\n", .{path});
        return null;
    };
    const list = &owned.list;
    const width: u32 = if (size) |s| s.width else @intFromFloat(@min(16384, @ceil(list.size.x * scale)));
    const height: u32 = if (size) |s| s.height else @intFromFloat(@min(65535, @ceil(list.size.y * scale)));
    return .{ .width = width, .height = height, .pixels = try plain.draw(arena, list, width, height, .{ .scale = scale }) };
}

fn score(gpa: Allocator, arena: Allocator, io: Io, options: Options, out: *Io.Writer) !void {
    const folder = try whole(arena, io, options.need("references"));
    const from = Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(arena, "{s}/made-from.txt", .{folder}), arena, .limited(4096)) catch |err| end("{s}/made-from.txt: {t}\n", .{ folder, err });
    var lines = std.mem.tokenizeScalar(u8, from, '\n');
    const made_from = lines.next() orelse end("{s}/made-from.txt is empty\n", .{folder});
    const size = sizeOf(.{ .arguments = &.{try std.fmt.allocPrint(arena, "--size={s}", .{lines.next() orelse "800x600"})} });
    const names = try foldersIn(arena, io, folder, options.value("only") orelse "");
    const crane = options.value("crane");
    if ((crane == null) == !options.has("lists")) end("one of --crane=<program> and --lists\n{s}", .{usage});
    if (options.value("out")) |to| try Dir.cwd().createDirPath(io, to);
    var scoring: Scoring = .{
        .gpa = gpa,
        .io = io,
        .folder = folder,
        .pages = made_from,
        .size = size,
        .crane = if (crane) |text| .of(text) else null,
        .out = options.value("out"),
        .rows = try arena.alloc(Row, names.len),
    };
    for (scoring.rows, names) |*row, name| row.* = .{ .name = name };
    try each(gpa, options.number("jobs", 8), names.len, &scoring, Scoring.one);
    try tell(scoring.rows, out);
}

fn tell(rows: []Row, out: *Io.Writer) !void {
    std.mem.sort(Row, rows, {}, Row.worse);
    var good: usize = 0;
    var missing: usize = 0;
    var sum: f64 = 0;
    for (rows) |*row| {
        if (row.isGood()) good += 1;
        const ours = row.ours orelse {
            missing += 1;
            sum += 100;
            try out.print("   none  {s}\n", .{row.name});
            continue;
        };
        sum += ours.share();
        if (ours.off == 0) continue;
        try out.print("{d:7.2}  {s}: {d} px off, nearest {s}", .{ ours.share(), row.name, ours.off, row.nearest });
        if (ours.where) |box| try out.print(", in {d},{d} to {d},{d}", .{ box.left, box.top, box.right, box.bottom });
        if (row.theirs) |theirs| if (theirs > 0) try out.print("; the browsers {d:.2} from one another", .{theirs});
        try out.writeByte('\n');
    }
    try out.print("{d} pages: {d} as near to a browser as the browsers are to one another, {d} without a picture; {d:.2} off of 100 on average\n", .{ rows.len, good, missing, sum / @as(f64, @floatFromInt(@max(rows.len, 1))) });
}

fn foldersIn(arena: Allocator, io: Io, folder: []const u8, only: []const u8) ![][]const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (try namesIn(arena, io, folder, "", only)) |name| if (std.mem.indexOfScalar(u8, name, '.') == null) try out.append(arena, name);
    return out.items;
}

fn compareTwo(arena: Allocator, io: Io, options: Options, out: *Io.Writer) !void {
    const files = try options.plainOnes(arena);
    if (files.len != 2) end("{s}", .{usage});
    const ours = try readPicture(arena, io, files[0]);
    const theirs = try readPicture(arena, io, files[1]);
    const found = compare.distance(&ours, &theirs, null);
    try out.print("{d:.2} off of 100: {d} px of the {d} that something is on; {d} have another colour at all\n", .{ found.share(), found.off, found.seen, found.another });
    if (options.value("out")) |to| {
        const beside = try compare.beside(arena, &ours, &theirs);
        try writeFile(io, to, try beside.encode(arena));
    }
}

fn drawList(arena: Allocator, io: Io, options: Options) !void {
    const files = try options.plainOnes(arena);
    if (files.len != 1) end("{s}", .{usage});
    const scale = std.fmt.parseFloat(f64, options.value("scale") orelse "1") catch end("--scale is no number\n", .{});
    const drawn = (try ofList(arena, io, files[0], null, scale)) orelse end("{s} is no display list\n", .{files[0]});
    try writeFile(io, options.need("out"), try drawn.encode(arena));
}

/// `raster.draw`, as the document asks for a picture of what PDF cannot say.
fn drawPart(allocator: Allocator, list: *const dl.List, of: pdf.Drawing) Allocator.Error![]u8 {
    return raster.draw(allocator, list, .{ .x = of.x, .y = of.y, .width = of.width, .height = of.height, .scale = of.scale, .background = null });
}

fn writeDocument(arena: Allocator, io: Io, options: Options) !void {
    const files = try options.plainOnes(arena);
    var lists: std.ArrayList(dl.List) = .empty;
    var names: std.ArrayList([]const u8) = .empty;
    if (files.len == 0) for (dl.samples.all) |sample| {
        try lists.append(arena, (try sample.make(arena)).list);
        try names.append(arena, sample.name);
    };
    for (files) |file| {
        const bytes = try Dir.cwd().readFileAllocOptions(io, file, arena, .limited(1 << 30), .@"8", null);
        const owned = dl.file.read(arena, bytes) catch end("{s} is no display list\n", .{file});
        try lists.append(arena, owned.list);
        try names.append(arena, std.fs.path.stem(file));
    }
    var out: Io.Writer.Allocating = .init(arena);
    try pdf.writeLists(arena, &out.writer, lists.items, .{ .draw = drawPart });
    try writeFile(io, options.need("out"), out.written());
    const folder = options.value("pictures") orelse return;
    try Dir.cwd().createDirPath(io, folder);
    for (lists.items, names.items) |*list, name| {
        const size: Size = .{ .width = @intFromFloat(@ceil(list.size.x)), .height = @intFromFloat(@ceil(list.size.y)) };
        const picture: Picture = .{ .width = size.width, .height = size.height, .pixels = try plain.draw(arena, list, size.width, size.height, .{}) };
        try writeFile(io, try std.fmt.allocPrint(arena, "{s}/{s}.png", .{ folder, name }), try picture.encode(arena));
    }
}

test {
    _ = compare;
    _ = pages;
    _ = @import("picture.zig");
}

test "what a browser is called with" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const chrome: Program = .of("chrome:/opt/chrome");
    try std.testing.expectEqualStrings("/opt/chrome", chrome.path);
    const line = try chrome.arguments(arena, "file:///a.html", "/out.png", "/own", .{ .width = 640, .height = 480 });
    try std.testing.expectEqualStrings("--window-size=640,480", line[8]);
    try std.testing.expectEqualStrings("file:///a.html", line[line.len - 1]);
    const other: Program = .of("/usr/bin/webkit");
    try std.testing.expectEqual(@as(usize, 5), (try other.arguments(arena, "a", "b", "c", .{})).len);
}

test "the worst page is first, one without a picture before all, and as near as the browsers are to one another is good" {
    const testing = std.testing;
    var rows = [_]Row{
        .{ .name = "a", .ours = .{ .pixels = 100, .off = 1, .seen = 50 }, .nearest = "chrome", .theirs = 3 },
        .{ .name = "b" },
        .{ .name = "c", .ours = .{ .pixels = 100, .off = 10, .seen = 50 }, .nearest = "firefox", .theirs = 0 },
        .{ .name = "d", .ours = .{ .pixels = 100, .seen = 50 }, .nearest = "safari", .theirs = 0 },
    };
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try tell(&rows, &out.writer);
    try testing.expectEqualStrings(
        \\   none  b
        \\  20.00  c: 10 px off, nearest firefox
        \\   2.00  a: 1 px off, nearest chrome; the browsers 3.00 from one another
        \\4 pages: 2 as near to a browser as the browsers are to one another, 1 without a picture; 30.50 off of 100 on average
        \\
    , out.written());
}
