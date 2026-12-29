//! The MCP server's heap tools read a file that the client names (GitHub #1870). One that is damaged, or made, whose numbers do not fit what is
//! in it, is refused as one that cannot be read; what is read of one costs no more than the file is long; and a tool that has not the memory
//! for what it was asked says so, and the server goes on.
//!
//! chrome-devtools-mcp 1.17.0 beside Chrome 160 answers such a file with "RangeError: Invalid typed array length", or not at all. Firefox and
//! Safari have other files, and no such server.

const std = @import("std");
const testing = std.testing;
const devtools = @import("devtools");
const HeapSnapshot = devtools.mcp.heap_snapshot.HeapSnapshot;
const Harness = @import("mcp1_harness.zig").Harness;

const fixture = "tools/mcp_diff/fixtures/sample_v2.heapsnapshot";

/// A file in which numbers are changed.
const File = struct {
    arena: std.mem.Allocator,
    root: std.json.Value,

    fn read(arena: std.mem.Allocator) !File {
        const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, fixture, arena, .limited(1 << 20));
        return .{ .arena = arena, .root = try std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{ .parse_numbers = false }) };
    }

    fn list(self: *const File, name: []const u8) *std.json.Array {
        return &self.root.object.getPtr(name).?.array;
    }

    /// The file's "snapshot".
    fn header(self: *const File) *std.json.ObjectMap {
        return &self.root.object.getPtr("snapshot").?.object;
    }

    /// How many numbers a node, an edge or a scope is.
    fn fieldsOf(self: *const File, name: []const u8) usize {
        const fields = if (std.mem.eql(u8, name, "nodes")) "node_fields" else if (std.mem.eql(u8, name, "edges")) "edge_fields" else if (std.mem.eql(u8, name, "scopes")) "scope_fields" else return 1;
        return self.header().getPtr("meta").?.object.getPtr(fields).?.array.items.len;
    }

    fn number(self: *const File, value: i128) !std.json.Value {
        return .{ .number_string = try std.fmt.allocPrint(self.arena, "{d}", .{value}) };
    }

    /// One number of the list `name` is `value`.
    fn set(self: *const File, name: []const u8, at: usize, value: i128) !void {
        self.list(name).items[at] = try self.number(value);
    }

    fn written(self: *const File) ![]const u8 {
        return std.fmt.allocPrint(self.arena, "{f}", .{std.json.fmt(self.root, .{})});
    }
};

/// Files that the MCP server may read, and its harness.
const Reader = struct {
    arena: std.heap.ArenaAllocator = .init(testing.allocator),
    tmp: testing.TmpDir = undefined,
    folder: []const u8 = "",
    roots: [1][]const u8 = undefined,
    h: Harness = .{},

    fn start(self: *Reader) !void {
        self.tmp = testing.tmpDir(.{});
        self.folder = try self.tmp.dir.realPathFileAlloc(testing.io, ".", self.arena.allocator());
        self.roots = .{self.folder};
        self.h.options = .{ .memory_debugging = true, .filesystem_roots = &self.roots };
        try self.h.start();
    }

    fn stop(self: *Reader) void {
        self.h.stop();
        self.tmp.cleanup();
        self.arena.deinit();
    }

    /// `text` is the file `name` from now on, for tools that have not heard of it: its arguments, and `more`.
    fn asFile(self: *Reader, name: []const u8, text: []const u8, more: []const u8) ![]const u8 {
        const a = self.arena.allocator();
        const file = try std.fmt.allocPrint(a, "{s}.heapsnapshot", .{name});
        try self.tmp.dir.writeFile(testing.io, .{ .sub_path = file, .data = text });
        return std.fmt.allocPrint(a, "{{\"filePath\":\"{s}/{s}\"{s}}}", .{ self.folder, file, more });
    }

    fn isRefused(self: *Reader, name: []const u8, text: []const u8) !void {
        const arguments = try self.asFile(name, text, "");
        for ([_][]const u8{ "get_heapsnapshot_summary", "analyze_heapsnapshot_contexts" }) |tool| {
            const said = try self.h.tool(tool, arguments);
            errdefer std.debug.print("{s}: {s}\n", .{ tool, said.text });
            try testing.expect(said.is_error and std.mem.indexOf(u8, said.text, "Failed to parse heap snapshot") != null);
        }
    }
};

test "a heap snapshot file with a number that does not fit it is refused, and the server goes on" {
    var reader: Reader = .{};
    try reader.start();
    defer reader.stop();
    const arena = reader.arena.allocator();
    const Change = struct { []const u8, usize, i128 };
    for ([_]Change{
        // More edges than there are, and fewer; a name, a kind and a state that there are not.
        .{ "nodes", 4, 1 << 31 },
        .{ "nodes", 4, 2 },
        .{ "nodes", 1, 1 << 20 },
        .{ "nodes", 0, 200 },
        .{ "nodes", 6, 3 },
        // An edge to nowhere, into the middle of a node, and of no kind.
        .{ "edges", 2, (1 << 32) - 1 },
        .{ "edges", 2, 1 },
        .{ "edges", 0, 7 },
        // A scope of a script that is none, in more scopes than came before it, with more variables, and with more uses.
        .{ "scopes", 0, 1 },
        .{ "scopes", 2, (1 << 31) - 1 },
        .{ "scopes", 3, (1 << 31) - 1 },
        .{ "scopes", 4, (1 << 31) - 1 },
    }, 0..) |change, i| {
        errdefer std.debug.print("{s}[{d}] = {d}\n", change);
        const file: File = try .read(arena);
        try file.set(change[0], change[1], change[2]);
        try reader.isRefused(try std.fmt.allocPrint(arena, "{d}", .{i}), try file.written());
    }
    // The bytes outside of the heap are added to its sizes.
    const file: File = try .read(arena);
    try file.header().put(arena, "extra_native_bytes", try file.number((1 << 64) - 1));
    try reader.isRefused("outside", try file.written());
    // The file as it was is read.
    const whole = try reader.h.tool("get_heapsnapshot_summary", try reader.asFile("whole", try (try File.read(arena)).written(), ""));
    try testing.expect(!whole.is_error);
}

/// Gives no more than `most` bytes at a time.
const Limited = struct {
    most: usize,
    live: usize = 0,

    fn allocator(self: *Limited) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *Limited = @ptrCast(@alignCast(context));
        if (len > self.most -| self.live) return null;
        const memory = testing.allocator.rawAlloc(len, alignment, ret_addr) orelse return null;
        self.live += len;
        return memory;
    }

    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *Limited = @ptrCast(@alignCast(context));
        self.live -= memory.len;
        testing.allocator.rawFree(memory, alignment, ret_addr);
    }
};

test "a string that a file joins from itself has a name with an end" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const file: File = try .read(arena_state.allocator());
    // The node of the id 61 has three edges, "truncated", "length" and "hash". It is a string of two parts now, the first of which it is itself.
    const node = 19 * file.fieldsOf("nodes");
    for (file.list("strings").items) |*text| {
        if (std.mem.eql(u8, text.string, "truncated")) text.* = .{ .string = "first" };
        if (std.mem.eql(u8, text.string, "length")) text.* = .{ .string = "second" };
    }
    try file.set("nodes", node, 10);
    var edges: usize = 0;
    for (0..19) |i| edges += try std.fmt.parseInt(usize, file.list("nodes").items[i * file.fieldsOf("nodes") + 4].number_string, 10);
    try file.set("edges", edges * file.fieldsOf("edges") + 2, node);
    const text = try file.written();

    var limited: Limited = .{ .most = 4 * 1024 * 1024 };
    defer testing.expectEqual(0, limited.live) catch @panic("leak");
    const snap = try HeapSnapshot.loadFromBytes(limited.allocator(), text);
    defer snap.deinit();
    var answers: std.heap.ArenaAllocator = .init(limited.allocator());
    defer answers.deinit();
    try testing.expectEqualStrings("concatenated string", (try snap.getObjectInfo(answers.allocator(), 61)).type_name);
}

test "a tool that has not the memory for what it was asked says so, and the server goes on" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    var limited: Limited = .{ .most = 1024 * 1024 };
    const ask = "{\"jsonrpc\":\"2.0\",\"id\":100,\"method\":\"tools/call\",\"params\":{\"name\":\"evaluate_script\",\"arguments\":{\"pageId\":1,\"function\":\"() => 'x'.repeat(4e6)\"}}}";
    {
        var its: std.heap.ArenaAllocator = .init(limited.allocator());
        defer its.deinit();
        const said = (try h.mcp_server.handle(its.allocator(), ask)).?;
        errdefer std.debug.print("{s}\n", .{said[0..@min(300, said.len)]});
        try testing.expect(std.mem.indexOf(u8, said, "\"id\":100") != null and std.mem.indexOf(u8, said, "There is not enough memory for this.") != null and std.mem.indexOf(u8, said, "\"isError\":true") != null);
    }
    const after = try h.tool("evaluate_script", "{\"pageId\":1,\"function\":\"() => 6 * 7\"}");
    try testing.expect(std.mem.indexOf(u8, after.text, "42") != null);
}

/// Values at which a number of a file ends, or its reader's does.
const odd = [_]i128{ 0, 1, 2, 3, 6, 7, 12, 1 << 20, 1 << 31, (1 << 32) - 1, 1 << 32, (1 << 63) - 1, (1 << 64) - 1, 1 << 64, -1, -(1 << 31) };

fn changed(random: std.Random, file: *const File) !void {
    for (0..([_]usize{ 1, 1, 2, 5, 40 })[random.uintLessThan(usize, 5)]) |_| {
        const name = ([_][]const u8{ "nodes", "nodes", "edges", "edges", "scopes", "scope_context_vars", "scope_uses", "strings" })[random.uintLessThan(usize, 8)];
        const items = file.list(name).items;
        const fields = file.fieldsOf(name);
        switch (random.uintLessThan(u8, 10)) {
            0 => file.list(name).shrinkRetainingCapacity(random.uintAtMost(usize, items.len) / fields * fields),
            1 => try file.header().put(file.arena, ([_][]const u8{ "node_count", "edge_count", "root_index", "extra_native_bytes" })[random.uintLessThan(usize, 4)], try file.number(odd[random.uintLessThan(usize, odd.len)])),
            // An edge goes to another node: a file that fits, of a heap that no engine had.
            2, 3, 4 => {
                const edges = file.list("edges").items.len / file.fieldsOf("edges");
                const nodes = file.list("nodes").items.len / file.fieldsOf("nodes");
                if (edges > 0 and nodes > 0) try file.set("edges", random.uintLessThan(usize, edges) * file.fieldsOf("edges") + 2, random.uintLessThan(usize, nodes) * file.fieldsOf("nodes"));
            },
            // A node is of another kind.
            5 => if (file.list("nodes").items.len > 0) try file.set("nodes", random.uintLessThan(usize, file.list("nodes").items.len / file.fieldsOf("nodes")) * file.fieldsOf("nodes"), random.uintLessThan(u8, 14)),
            else => if (items.len > 0 and !std.mem.eql(u8, name, "strings")) try file.set(name, random.uintLessThan(usize, items.len), odd[random.uintLessThan(usize, odd.len)]),
        }
    }
}

/// All that the tools ask a snapshot for.
fn askAll(snap: *const HeapSnapshot, whole: *const HeapSnapshot, arena: std.mem.Allocator) !void {
    _ = try snap.getRetainedByContextSummary();
    for ([_]?[]const u8{ null, "objectsRetainedByContexts", "objectsRetainedByDetachedDomNodes", "objectsRetainedByConsole", "objectsRetainedByEventHandlers", "sharedNativeContext", "noNativeContext" }) |filter| {
        const classes = try snap.getAggregates(arena, filter, null);
        for (classes.aggregates) |class| _ = try snap.getClassNodes(arena, class.id, filter, null);
    }
    for (try snap.queryObjects(arena, .{})) |node| {
        _ = try snap.getObjectInfo(arena, node.id);
        _ = try snap.getEdges(arena, node.id, .{ .sort_by = .name, .exclude_primitives = false });
        _ = try snap.getRetainers(arena, node.id);
        _ = try snap.getDominatorsOf(arena, node.id);
        _ = try snap.getRetainingPaths(arena, node.id, null, 200, null);
    }
    _ = try snap.getDuplicateStrings(arena);
    _ = try HeapSnapshot.compareSnapshots(arena, whole, snap);
    _ = try HeapSnapshot.compareSnapshots(arena, snap, whole);
    _ = try HeapSnapshot.getDetailedClassDiff(arena, whole, snap, 0);
    _ = try snap.analyzeContexts(arena);
}

test "two thousand files with numbers changed are read or refused, with no more memory than a file of that length has need of" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, fixture, arena_state.allocator(), .limited(1 << 20));
    const whole = try HeapSnapshot.loadFromBytes(testing.allocator, text);
    defer whole.deinit();
    var read: usize = 0;
    for (0..2000) |seed| {
        errdefer std.debug.print("seed {d}\n", .{seed});
        var its: std.heap.ArenaAllocator = .init(testing.allocator);
        defer its.deinit();
        var prng: std.Random.DefaultPrng = .init(seed);
        const file: File = try .read(its.allocator());
        try changed(prng.random(), &file);
        var limited: Limited = .{ .most = 4 * 1024 * 1024 };
        defer testing.expectEqual(0, limited.live) catch @panic("leak");
        const snap = HeapSnapshot.loadFromBytes(limited.allocator(), try file.written()) catch |err| switch (err) {
            error.InvalidSnapshot => continue,
            else => return err,
        };
        defer snap.deinit();
        var answers: std.heap.ArenaAllocator = .init(limited.allocator());
        defer answers.deinit();
        try askAll(snap, whole, answers.allocator());
        read += 1;
    }
    // Neither all nor none of them.
    try testing.expect(read > 200 and read < 1800);
}
