//! Whether an edit may have given a type another layout (GitHub #2036).
//!
//! A compiler that stays (stay.zig) writes a constant without a name of its own once, and knows it
//! from then on by its type and its value (Zig 0.17.1: `uav_map` in src/codegen/llvm.zig, `uavs` in
//! src/link/Elf2.zig). A type is the same one to it as long as it has as many members as before. So
//! when the largest member of a union becomes a smaller one, `.ended` of that union is still the
//! bytes that it was, and the code beside it, which is new, reads its tag where nothing is. Nothing
//! that the compiler says or writes tells of it. It has to begin from nothing then.
//!
//! So the program's sources are read here, and after an edit each text of which a layout can be made
//! is compared with what it was. That is the types of a container's members, and the constants
//! and functions that they name, and what those name in turn. A name is looked for in the whole
//! program, whoever declares it: what is found that way is too much rather than too little. What a
//! function does, a new declaration, the words of a text and another first value of a variable give
//! no type another layout, unless one of those names it. Of the functions that an edit may be in, that
//! is one of 250.
//!
//! A type with a member more or less is another one to the compiler, and so is each constant with one of
//! its values in it. Where no other type holds it, nothing that the compiler keeps is wrong, and it goes on.
//!
//! What it does not see: what a function does that is called by one that gives a number to a type, a
//! new declaration that `@hasDecl` asks for, and a file that is saved twice while the compiler reads the
//! program and is what it was the second time. For these there is the comparison with a program that was
//! made from nothing.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const Wyhash = std.hash.Wyhash;
const testing = std.testing;

/// An identifier, by the sum of its text.
const Name = u31;
const Names = std.AutoHashMapUnmanaged(Name, void);

/// Where a text names something: a declaration of its own file, or behind a point one of any file that
/// says `pub`.
const Mention = packed struct(u32) {
    name: Name,
    anywhere: bool,
};

const Kind = enum(u8) {
    /// A container's head and the types of its members, without the members' names and first values, and
    /// without what is behind a pointer. Of an enumeration its head and how large it is.
    members,
    /// A constant of a block that the members of a container in the same block name.
    local,
    /// How many members an enumeration has.
    count,
    /// A constant or a variable of a container's, and the first value of a member.
    value,
    /// A function's parameters and what it gives.
    head,
    /// What a function does that gives a type.
    type_body,
    /// What another one does that may be called while the program is compiled.
    body,
};

const Entry = struct {
    /// What it stands in and its own name, or its number among those there that have none: as the
    /// compiler finds a declaration of before in a changed file (Zcu.zig `mapOldZirToNew`).
    place: u64,
    kind: Kind,
    /// Whether another file can name it.
    is_public: bool,
    name: Name,
    /// Of its text without comments; a string is as long as it was.
    sum: u64,
    /// Where it begins in the file.
    at: u32,
    /// What it names, what it calls, and what it names among what it gives to a call: one behind the
    /// other in `File.names`. Nothing that its own block declares is among them.
    first: u32,
    ends: [3]u32,
    /// Of a container: how many members it has.
    members: u32 = 0,
    /// Of a container: whether every text that holds it says the name of its declaration, and whether that is `pub`.
    is_named: bool = false,
    is_declared_public: bool = false,

    fn before(_: void, a: Entry, b: Entry) bool {
        return if (a.place != b.place) a.place < b.place else if (a.kind != b.kind) @backingInt(a.kind) < @backingInt(b.kind) else a.at < b.at;
    }

    fn names(self: Entry, file: *const File) [3][]const Mention {
        const all = file.names;
        return .{ all[self.first..self.ends[0]], all[self.ends[0]..self.ends[1]], all[self.ends[1]..self.ends[2]] };
    }
};

/// How the compiler knows that a file was saved.
const Seen = struct { size: u64, inode: Io.File.INode, mtime: i96 };

const File = struct {
    seen: ?Seen = null,
    entries: []const Entry = &.{},
    names: []const Mention = &.{},

    fn deinit(self: *File, gpa: Allocator) void {
        gpa.free(self.entries);
        gpa.free(self.names);
        self.* = undefined;
    }
};

/// A declaration that is another now.
const Changed = struct {
    file: u32,
    kind: Kind,
    is_public: bool,
    name: Name,
    /// Which of those that were asked for led to it.
    from: u32,

    /// Whether `one`, in the list `which` of an entry of `file`, is this one.
    fn isNamedBy(self: Changed, file: u32, which: usize, one: Mention) bool {
        if (one.name != self.name or !(file == self.file or (one.anywhere and self.is_public))) return false;
        return switch (self.kind) {
            .members, .local => unreachable,
            .value => which < 2,
            // (Given to a call: `@TypeOf(made())`.)
            .head => which != 1,
            .type_body, .body => which == 1,
            .count => which == 2,
        };
    }
};

/// Why a compiler has to begin from nothing.
pub const Found = struct {
    path: []const u8,
    /// Where in that file something is another now that may give a type another layout, as far as can be
    /// told. Null for a file that was saved while the compiler read the program: nobody knows which of the
    /// two texts it has.
    line: ?usize,
};

/// The most that read files at a time.
const most_threads = 8;

pub const Layouts = struct {
    gpa: Allocator,
    /// By their paths.
    files: std.StringArrayHashMapUnmanaged(File) = .empty,

    pub fn deinit(self: *Layouts) void {
        for (self.files.keys(), self.files.values()) |path, *file| {
            self.gpa.free(path);
            file.deinit(self.gpa);
        }
        self.files.deinit(self.gpa);
    }

    /// Reads those of `paths` that it does not know. A compiler has read them since `since`, by the
    /// clock of the file system; what was saved since then is read again before the next answer, and
    /// counts as changed. Not so what is in `written`: nobody saves files there (`savedMeanwhile`).
    pub fn learn(self: *Layouts, io: Io, paths: []const []const u8, written: []const ?[]const u8, since: i96) !void {
        const before = self.files.count();
        try self.files.ensureUnusedCapacity(self.gpa, paths.len);
        for (paths) |path| if (!self.files.contains(path)) self.files.putAssumeCapacity(try self.gpa.dupe(u8, path), .{});
        const files = self.files.values()[before..];
        var next: std.atomic.Value(usize) = .init(0);
        var learners: [most_threads]Learner = @splat(.{ .layouts = self, .io = io, .paths = self.files.keys()[before..], .files = files, .written = written, .since = since, .next = &next });
        // The first answer has ten thousand files, one after an edit mostly none.
        const others: usize = @min(files.len / 64, std.Thread.getCpuCount() catch 1, most_threads - 1);
        for (learners[1..][0..others]) |*learner| learner.thread = std.Thread.spawn(.{}, Learner.run, .{learner}) catch null;
        learners[0].run();
        for (learners) |learner| if (learner.thread) |thread| thread.join();
        for (learners) |learner| if (learner.failed) |err| return err;
    }

    /// One of the threads of `learn`: it reads a file, and then the next one that nobody has.
    const Learner = struct {
        layouts: *const Layouts,
        io: Io,
        paths: []const []const u8,
        files: []File,
        written: []const ?[]const u8,
        since: i96,
        next: *std.atomic.Value(usize),
        thread: ?std.Thread = null,
        failed: ?anyerror = null,

        fn run(self: *Learner) void {
            self.readAll() catch |err| {
                self.failed = err;
            };
        }

        fn readAll(self: *Learner) !void {
            var arena_state: std.heap.ArenaAllocator = .init(self.layouts.gpa);
            defer arena_state.deinit();
            while (true) {
                const n = self.next.fetchAdd(1, .monotonic);
                if (n >= self.paths.len) return;
                const path = self.paths[n];
                const seen = seenOf(self.io, path) orelse continue;
                const is_read = seen.mtime < self.since or for (self.written) |directory| {
                    if (std.mem.startsWith(u8, path, directory orelse continue)) break true;
                } else false;
                if (!is_read) continue;
                _ = arena_state.reset(.{ .retain_with_limit = 16 << 20 });
                self.files[n] = try self.layouts.read(self.io, arena_state.allocator(), path) orelse .{};
                self.files[n].seen = seen;
            }
        }
    };

    /// Reads the files that were saved since they were read last. One of them that may have given a type
    /// another layout, or null.
    pub fn changed(self: *Layouts, io: Io) !?Found {
        var arena_state: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const Pair = struct { path: []const u8, was: File, is: *File };
        var pairs: std.ArrayList(Pair) = .empty;
        defer for (pairs.items) |*pair| pair.was.deinit(self.gpa);
        // Each file's tree takes the memory of the one before.
        var trees: std.heap.ArenaAllocator = .init(self.gpa);
        defer trees.deinit();
        var found: ?Found = null;
        for (self.files.keys(), self.files.values()) |path, *file| {
            const seen = seenOf(io, path) orelse continue;
            if (std.meta.eql(file.seen, seen)) continue;
            const known = file.seen != null;
            file.seen = seen;
            const is_source = std.mem.endsWith(u8, path, ".zig");
            if (!known or !is_source) {
                found = found orelse .{ .path = path, .line = if (known) 1 else null };
                if (!is_source) continue;
            }
            try pairs.ensureUnusedCapacity(arena, 1);
            // One that does not parse is none to the compiler either: it goes on with the last one that did.
            _ = trees.reset(.{ .retain_with_limit = 64 << 20 });
            const is = try self.read(io, trees.allocator(), path) orelse continue;
            pairs.appendAssumeCapacity(.{ .path = path, .was = file.*, .is = file });
            file.* = is;
            file.seen = seen;
        }
        if (found != null) return found;
        var others: std.ArrayList(Changed) = .empty;
        var places: std.ArrayList(struct { path: []const u8, at: u32 }) = .empty;
        const at = for (pairs.items) |pair| {
            const number: u32 = @intCast(pair.is - self.files.values().ptr);
            const first = others.items.len;
            if (try compare(arena, &pair.was, pair.is, number, &others)) |at| {
                try places.append(arena, .{ .path = pair.path, .at = at });
                break places.items.len - 1;
            }
            for (others.items[first..]) |*other| {
                try places.append(arena, .{ .path = pair.path, .at = other.from });
                other.from = @intCast(places.items.len - 1);
            }
        } else try self.leadsTo(arena, others.items) orelse return null;
        const text = Io.Dir.cwd().readFileAlloc(io, places.items[at].path, arena, .unlimited) catch "";
        return .{ .path = places.items[at].path, .line = 1 + std.mem.countScalar(u8, text[0..@min(text.len, places.items[at].at)], '\n') };
    }

    /// Where in `is` stands a container with other members than in `was`; null for none. What else is
    /// other comes to `others`, with its place as `from`.
    fn compare(arena: Allocator, was: *const File, is: *const File, number: u32, others: *std.ArrayList(Changed)) !?u32 {
        var i: usize = 0;
        for (was.entries) |old| {
            while (i < is.entries.len and lessThan(is.entries[i], old)) i += 1;
            const new: ?Entry = if (i < is.entries.len and is.entries[i].place == old.place and is.entries[i].kind == old.kind) is.entries[i] else null;
            if (new != null) i += 1;
            if (new) |same| if (same.sum == old.sum) continue;
            // A container that is gone is no type any more, and what named it is another text.
            if (new == null and (old.kind == .members or old.kind == .count)) continue;
            const at = if (new) |same| same.at else 0;
            // With more members or fewer it is another type to the compiler, and so is each constant with one in it. What it
            // keeps then are those of a type that holds this one, and is the same type itself: `.ended` of a
            // union, null of an optional. So it is looked for, as a constant that is another is.
            if (old.kind == .members and old.members != new.?.members and old.is_named and new.?.is_named) {
                try others.append(arena, .{ .file = number, .kind = .value, .is_public = old.is_declared_public or new.?.is_declared_public, .name = old.name, .from = at });
                continue;
            }
            if (old.kind == .members or old.kind == .local) return at;
            try others.append(arena, .{ .file = number, .kind = old.kind, .is_public = old.is_public, .name = old.name, .from = at });
        }
        return null;
    }

    fn lessThan(a: Entry, b: Entry) bool {
        return if (a.place != b.place) a.place < b.place else @backingInt(a.kind) < @backingInt(b.kind);
    }

    /// `from` of the first of `asked` that the types of a container's members name, or something that they
    /// name; null for none. Few names lead anywhere, so the texts are searched for them, and then for what
    /// was found, until nothing is new.
    fn leadsTo(self: *const Layouts, arena: Allocator, asked: []const Changed) !?u32 {
        var known: std.ArrayList(Changed) = .empty;
        try known.appendSlice(arena, asked);
        var seen: std.AutoHashMapUnmanaged(struct { file: u32, entry: u32 }, void) = .empty;
        var done: usize = 0;
        while (done < known.items.len) {
            const round = known.items.len;
            var searched: Round = .{ .known = known.items };
            for (known.items[done..round], done..) |one, n| {
                const gop = try searched.named.getOrPutValue(arena, one.name, .empty);
                try gop.value_ptr.append(arena, @intCast(n));
                searched.some[one.name & 0xffff] = true;
            }
            for (self.files.values(), 0..) |*file, f| for (file.entries, 0..) |entry, e| {
                // What a function does that gives a number is not followed further.
                if (entry.kind == .count or entry.kind == .body) continue;
                searched.known = known.items;
                const led = searched.namedBy(@intCast(f), entry.names(file)) orelse continue;
                if (entry.kind == .members or entry.kind == .local) return led;
                if ((try seen.getOrPut(arena, .{ .file = @intCast(f), .entry = @intCast(e) })).found_existing) continue;
                try known.append(arena, .{ .file = @intCast(f), .kind = entry.kind, .is_public = entry.is_public, .name = entry.name, .from = led });
            };
            done = round;
        }
        return null;
    }

    /// What the texts are searched for at one time.
    const Round = struct {
        known: []const Changed,
        /// Their numbers by their names.
        named: std.AutoHashMapUnmanaged(Name, std.ArrayList(u32)) = .empty,
        /// What a name looks like that is one of them.
        some: [1 << 16]bool = @splat(false),

        /// `from` of the first that a text of `file` names.
        fn namedBy(self: *const Round, file: u32, lists: [3][]const Mention) ?u32 {
            for (lists, 0..) |list, which| for (list) |one| {
                if (!self.some[one.name & 0xffff]) continue;
                const numbers = self.named.get(one.name) orelse continue;
                for (numbers.items) |n| if (self.known[n].isNamedBy(file, which, one)) return self.known[n].from;
            };
            return null;
        }
    };

    /// What is in the file; null for one that does not parse.
    fn read(self: *const Layouts, io: Io, arena: Allocator, path: []const u8) !?File {
        if (!std.mem.endsWith(u8, path, ".zig")) return .{};
        const source = Io.Dir.cwd().readFileAllocOptions(io, path, arena, .unlimited, .of(u8), 0) catch |err| return if (err == error.FileNotFound) null else err;
        return readSource(self.gpa, arena, source);
    }
};

fn seenOf(io: Io, path: []const u8) ?Seen {
    const stat = Io.Dir.cwd().statFile(io, path, .{}) catch return null;
    return .{ .size = stat.size, .inode = stat.inode, .mtime = stat.mtime.nanoseconds };
}

fn nameOf(text: []const u8) Name {
    // @"type"
    const plain = if (text.len > 3 and text[0] == '@' and text[1] == '"') text[2 .. text.len - 1] else text;
    return @truncate(Wyhash.hash(0, plain));
}

fn below(place: u64, what: []const u8, name: []const u8) u64 {
    var sum: Wyhash = .init(place);
    sum.update(what);
    sum.update(name);
    return sum.final();
}

fn readSource(gpa: Allocator, arena: Allocator, source: [:0]const u8) !?File {
    const tree = try Ast.parse(arena, source, .{ .mode = .zig });
    if (tree.errors.len > 0) return null;
    var reader: Reader = .{ .arena = arena, .tree = &tree, .given = try givenToCalls(arena, &tree) };
    var containers: std.ArrayList(Span) = .empty;
    var variables: std.ArrayList(Span) = .empty;
    var pointed: std.ArrayList(Span) = .empty;
    for (tree.nodes.items(.tag), 0..) |tag, n| {
        const list = switch (tag) {
            .container_decl, .container_decl_trailing, .container_decl_two, .container_decl_two_trailing, .container_decl_arg, .container_decl_arg_trailing => &containers,
            .tagged_union, .tagged_union_trailing, .tagged_union_two, .tagged_union_two_trailing, .tagged_union_enum_tag, .tagged_union_enum_tag_trailing => &containers,
            .global_var_decl, .local_var_decl, .simple_var_decl, .aligned_var_decl => &variables,
            .ptr_type_aligned, .ptr_type_sentinel, .ptr_type, .ptr_type_bit_range => &pointed,
            else => continue,
        };
        var node: Ast.Node.Index = @fromBackingInt(@intCast(n));
        if (list == &pointed) node = tree.fullPtrType(node).?.ast.child_type;
        try list.append(arena, .{ .first = tree.firstToken(node), .last = tree.lastToken(node), .node = node });
    }
    std.mem.sortUnstable(Span, containers.items, {}, Span.before);
    std.mem.sortUnstable(Span, variables.items, {}, Span.before);
    std.mem.sortUnstable(Span, pointed.items, {}, Span.before);
    reader.containers = containers.items;
    reader.variables = variables.items;
    reader.pointed = pointed.items;
    try reader.container(.root, 0, 0);
    std.mem.sortUnstable(Entry, reader.entries.items, {}, Entry.before);
    const entries = try gpa.dupe(Entry, reader.entries.items);
    errdefer gpa.free(entries);
    return .{ .entries = entries, .names = try gpa.dupe(Mention, reader.names.items) };
}

/// For each token, whether it stands between the brackets of a call.
fn givenToCalls(arena: Allocator, tree: *const Ast) ![]const bool {
    const tags = tree.tokens.items(.tag);
    const given = try arena.alloc(bool, tags.len);
    var open: std.ArrayList(bool) = .empty;
    var in = false;
    for (tags, given, 0..) |tag, *one, t| {
        if (tag == .r_paren) in = open.pop() orelse false;
        one.* = in;
        if (tag == .l_paren) {
            try open.append(arena, in);
            in = in or (t > 0 and tags[t - 1] == .builtin) or (t > 1 and tags[t - 1] == .identifier and tags[t - 2] != .keyword_fn);
        }
    }
    return given;
}

const Span = struct {
    first: Ast.TokenIndex,
    last: Ast.TokenIndex,
    node: Ast.Node.Index,

    fn before(_: void, a: Span, b: Span) bool {
        return if (a.first != b.first) a.first < b.first else a.last > b.last;
    }

    /// The first of `spans` that begins at `token` or later.
    fn from(spans: []const Span, token: Ast.TokenIndex) usize {
        return std.sort.lowerBound(Span, spans, token, struct {
            fn order(at: Ast.TokenIndex, span: Span) std.math.Order {
                return std.math.order(at, span.first);
            }
        }.order);
    }
};

const Reader = struct {
    arena: Allocator,
    tree: *const Ast,
    given: []const bool,
    /// The container that the declaration which is read is, and nothing else.
    declared: Ast.Node.OptionalIndex = .none,
    declared_public: bool = false,
    /// By where they begin, the outer one first.
    containers: []const Span = &.{},
    variables: []const Span = &.{},
    /// What is behind each pointer: another text there is no other layout.
    pointed: []const Span = &.{},
    entries: std.ArrayList(Entry) = .empty,
    names: std.ArrayList(Mention) = .empty,
    /// Those that are read, the inner one last.
    blocks: std.ArrayList(Block) = .empty,

    /// A function, a test, or the text of a constant.
    const Block = struct {
        /// What it declares: nothing outside can name it.
        declares: Names = .empty,
        /// What of it the members of a container in the block name.
        wanted: Names = .empty,
    };

    /// The text of one entry while it is read.
    const Text = struct {
        sum: Wyhash = .init(0),
        lists: [3]std.ArrayList(Mention) = @splat(.empty),
        /// Whether a layout is made of it in any case.
        counts: bool,
    };

    /// `name`: what it is a type of (`containersIn`).
    fn container(self: *Reader, node: Ast.Node.Index, place: u64, name: Name) Allocator.Error!void {
        const tree = self.tree;
        var buffer: [2]Ast.Node.Index = undefined;
        const decl = tree.fullContainerDecl(&buffer, node).?;
        const is_enum = node != .root and tree.tokenTag(decl.ast.main_token) == .keyword_enum;
        const is_struct = node == .root or tree.tokenTag(decl.ast.main_token) == .keyword_struct;
        const is_named = self.declared == node.toOptional();
        const is_declared_public = self.declared_public;
        self.declared = .none;
        var text: Text = .{ .counts = true };
        if (node != .root) try self.add(&text, tree.firstToken(node), headEnd(tree, decl.ast.main_token));
        var members: usize = 0;
        var unnamed: usize = 0;
        for (decl.ast.members) |member| {
            var field = tree.fullContainerField(member) orelse {
                try self.declaration(member, place, &unnamed);
                continue;
            };
            members += 1;
            if (!is_struct) field.convertToNonTupleLike(tree);
            const own = below(place, "member", if (field.ast.tuple_like) &std.mem.toBytes(members) else tree.tokenSlice(field.ast.main_token));
            const called = if (field.ast.tuple_like) 0 else nameOf(tree.tokenSlice(field.ast.main_token));
            if (!is_enum) text.sum.update(",");
            for ([_]Ast.Node.OptionalIndex{ field.ast.type_expr, field.ast.align_expr }) |part| if (part.unwrap()) |expression| {
                try self.add(&text, tree.firstToken(expression), tree.lastToken(expression));
                try self.containersIn(tree.firstToken(expression), tree.lastToken(expression), own, called);
            };
            if (field.ast.value_expr.unwrap()) |expression| try self.whole(.value, tree.firstToken(expression), tree.lastToken(expression), below(own, "value", ""), called, true);
        }
        if (is_enum) {
            // An enumeration without a type of its own is as large as its number of members makes it.
            text.sum.update(if (members <= 1) "0" else if (members <= 1 << 8) "1" else "2");
            var counted: Text = .{ .counts = false };
            counted.sum.update(&std.mem.toBytes(members));
            try self.finish(counted, .count, place, name, true, decl.ast.main_token);
        }
        try self.finish(text, .members, place, name, true, decl.ast.main_token);
        const entry = &self.entries.items[self.entries.items.len - 1];
        entry.members = @intCast(members);
        entry.is_declared_public = is_declared_public;
        entry.is_named = is_named and !(self.hasContainer(node) and self.saysThis(node));
    }

    /// Whether another container stands in the one that is `node`.
    fn hasContainer(self: *const Reader, node: Ast.Node.Index) bool {
        const next = Span.from(self.containers, self.tree.firstToken(node) + 1);
        return next < self.containers.len and self.containers[next].first < self.tree.lastToken(node);
    }

    /// Whether `@This()` stands in the container that is `node`: that is a name of it too.
    fn saysThis(self: *const Reader, node: Ast.Node.Index) bool {
        const tree = self.tree;
        var t = tree.firstToken(node);
        while (t < tree.lastToken(node)) : (t += 1) if (tree.tokenTag(t) == .builtin and std.mem.eql(u8, tree.tokenSlice(t), "@This")) return true;
        return false;
    }

    /// The last token before the brace of a container that begins with `main`.
    fn headEnd(tree: *const Ast, main: Ast.TokenIndex) Ast.TokenIndex {
        var open: usize = 0;
        var t = main;
        while (true) : (t += 1) switch (tree.tokenTag(t + 1)) {
            .l_paren => open += 1,
            .r_paren => open -= 1,
            .l_brace => if (open == 0) return t,
            else => {},
        };
    }

    fn declaration(self: *Reader, node: Ast.Node.Index, place: u64, unnamed: *usize) Allocator.Error!void {
        const tree = self.tree;
        const first = tree.firstToken(node);
        const last = tree.lastToken(node);
        if (tree.fullVarDecl(node)) |variable| {
            const token = variable.ast.mut_token;
            const text = tree.tokenSlice(token + 1);
            try self.openBlock(token + 1, last, null);
            const outer = self.declared;
            defer self.declared = outer;
            self.declared_public = variable.visib_token != null;
            self.declared = if (tree.tokenTag(token) == .keyword_const) variable.ast.init_node else .none;
            try self.whole(.value, token, last, below(place, "", text), nameOf(text), variable.visib_token != null);
            return self.closeBlock(token + 1, last, below(place, "", text));
        }
        var buffer: [1]Ast.Node.Index = undefined;
        if (tree.fullFnProto(&buffer, node)) |proto| {
            const text = if (proto.name_token) |token| tree.tokenSlice(token) else "";
            const own = below(place, "", text);
            try self.openBlock(first, last, &proto);
            const body: ?Ast.TokenIndex = if (tree.nodeTag(node) == .fn_decl) tree.firstToken(tree.nodeData(node).node_and_node[1]) else null;
            const is_public = proto.visib_token != null;
            try self.whole(.head, proto.ast.fn_token, if (body) |token| token - 1 else last, own, nameOf(text), is_public);
            if (body) |token| if (kindOf(tree, &proto)) |kind| {
                try self.whole(kind, token, last, own, nameOf(text), is_public);
            } else try self.containersIn(token, last, own, 0);
            return self.closeBlock(first, last, own);
        }
        // A test or a block for the compiler: nothing names it, but it may declare a type.
        const own = if (tree.nodeTag(node) == .test_decl and tree.tokenTag(first + 1) != .l_brace) below(place, "test", tree.tokenSlice(first + 1)) else blk: {
            unnamed.* += 1;
            break :blk below(place, "unnamed", &std.mem.toBytes(unnamed.*));
        };
        try self.openBlock(first, last, null);
        try self.containersIn(first, last, own, 0);
        try self.closeBlock(first, last, own);
    }

    /// What a function's body is; null for one that no layout calls: it gives nothing, or a pointer or an
    /// error, or it asks for memory.
    fn kindOf(tree: *const Ast, proto: *const Ast.full.FnProto) ?Kind {
        const given = proto.ast.return_type.unwrap() orelse return null;
        if (tree.tokenTag(tree.firstToken(given) - 1) == .bang) return null;
        switch (tree.nodeTag(given)) {
            .error_union, .optional_type, .ptr_type_aligned, .ptr_type_sentinel, .ptr_type, .ptr_type_bit_range => if (tree.tokenTag(tree.nodeMainToken(given)) != .l_bracket) return null,
            .identifier => {
                const text = tree.tokenSlice(tree.nodeMainToken(given));
                if (std.mem.eql(u8, text, "type")) return .type_body;
                if (std.mem.eql(u8, text, "void") or std.mem.eql(u8, text, "noreturn")) return null;
            },
            else => {},
        }
        for (proto.ast.params) |parameter| if (std.mem.eql(u8, tree.tokenSlice(tree.lastToken(parameter)), "Allocator")) return null;
        return .body;
    }

    /// One entry, and those of the containers in it.
    fn whole(self: *Reader, kind: Kind, first: Ast.TokenIndex, last: Ast.TokenIndex, place: u64, name: Name, is_public: bool) Allocator.Error!void {
        var text: Text = .{ .counts = false };
        try self.add(&text, first, last);
        try self.finish(text, kind, place, name, is_public, first);
        try self.containersIn(first, last, if (kind == .head) below(place, "head", "") else place, if (kind == .value or kind == .type_body) name else 0);
    }

    /// A block from `first` to `last`, and what it declares there and in `head`.
    fn openBlock(self: *Reader, first: Ast.TokenIndex, last: Ast.TokenIndex, head: ?*const Ast.full.FnProto) Allocator.Error!void {
        const tree = self.tree;
        var block: Block = .{};
        if (head) |proto| {
            var it = proto.iterate(tree);
            while (it.next()) |parameter| if (parameter.name_token) |token| try block.declares.put(self.arena, nameOf(tree.tokenSlice(token)), {});
        }
        var it: Variables = .init(self, first, last);
        while (it.next()) |span| try block.declares.put(self.arena, self.nameOfVariable(span), {});
        try self.blocks.append(self.arena, block);
    }

    /// Its end: each of its constants that a layout in it is made of has an entry.
    fn closeBlock(self: *Reader, first: Ast.TokenIndex, last: Ast.TokenIndex, place: u64) Allocator.Error!void {
        const wanted = &self.blocks.items[self.blocks.items.len - 1].wanted;
        var done: Names = .empty;
        while (done.count() < wanted.count()) {
            var names = wanted.keyIterator();
            const name = while (names.next()) |name| {
                if (!done.contains(name.*)) break name.*;
            } else unreachable;
            try done.put(self.arena, name, {});
            var it: Variables = .init(self, first, last);
            while (it.next()) |span| {
                if (self.nameOfVariable(span) != name) continue;
                var text: Text = .{ .counts = true };
                try self.add(&text, span.first, span.last);
                try self.finish(text, .local, below(place, "local", &std.mem.toBytes(name)), name, false, span.first);
            }
        }
        _ = self.blocks.pop();
    }

    fn nameOfVariable(self: *const Reader, span: Span) Name {
        return nameOf(self.tree.tokenSlice(self.tree.nodeMainToken(span.node) + 1));
    }

    /// The constants and variables between two tokens, without those of the containers there.
    const Variables = struct {
        reader: *const Reader,
        at: usize,
        container: usize,
        last: Ast.TokenIndex,

        fn init(reader: *const Reader, first: Ast.TokenIndex, last: Ast.TokenIndex) Variables {
            return .{ .reader = reader, .at = Span.from(reader.variables, first), .container = Span.from(reader.containers, first), .last = last };
        }

        fn next(self: *Variables) ?Span {
            const variables = self.reader.variables;
            const containers = self.reader.containers;
            while (self.at < variables.len and variables[self.at].first <= self.last) {
                const span = variables[self.at];
                while (self.container < containers.len and containers[self.container].last < span.first) self.container += 1;
                if (self.container < containers.len and containers[self.container].first <= span.first) {
                    self.at = Span.from(variables, containers[self.container].last + 1);
                    continue;
                }
                self.at += 1;
                return span;
            }
            return null;
        }
    };

    /// `name`: what each of them is a type of; 0 when that is not known.
    fn containersIn(self: *Reader, first: Ast.TokenIndex, last: Ast.TokenIndex, place: u64, name: Name) Allocator.Error!void {
        var i = Span.from(self.containers, first);
        var number: usize = 0;
        var end = first;
        while (i < self.containers.len and self.containers[i].first <= last) : (i += 1) {
            const span = self.containers[i];
            if (span.first < end) continue;
            end = span.last + 1;
            number += 1;
            try self.container(span.node, below(place, "container", &std.mem.toBytes(number)), name);
        }
    }

    /// The tokens from `first` to `last`, without those of the containers there and without what is
    /// behind a pointer.
    fn add(self: *Reader, text: *Text, first: Ast.TokenIndex, last: Ast.TokenIndex) Allocator.Error!void {
        const tree = self.tree;
        var c = Span.from(self.containers, first);
        // Its own head is not in it.
        const own = c < self.containers.len and self.containers[c].first == first and last < self.containers[c].last;
        if (own) c += 1;
        var p = Span.from(self.pointed, first);
        var t = first;
        while (t <= last) : (t += 1) {
            while (c < self.containers.len and self.containers[c].first < t) c += 1;
            if (c < self.containers.len and self.containers[c].first == t) {
                text.sum.update("{}");
                t = self.containers[c].last;
                continue;
            }
            while (p < self.pointed.len and self.pointed[p].first < t) p += 1;
            if (p < self.pointed.len and self.pointed[p].first == t and self.pointed[p].last <= last) {
                text.sum.update("behind");
                t = self.pointed[p].last;
                continue;
            }
            const tag = tree.tokenTag(t);
            switch (tag) {
                .doc_comment, .container_doc_comment => continue,
                .string_literal, .multiline_string_literal_line => {
                    const said = tree.tokenSlice(t);
                    text.sum.update(&std.mem.toBytes(said.len));
                    // `@field(limits, "most")`
                    if (tag == .string_literal and said.len > 2 and std.zig.isValidId(said[1 .. said.len - 1])) try self.mention(text, 0, .{ .name = nameOf(said[1 .. said.len - 1]), .anywhere = true });
                },
                .identifier => {
                    const said = tree.tokenSlice(t);
                    text.sum.update(said);
                    const one: Mention = .{ .name = nameOf(said), .anywhere = t > 0 and tree.tokenTag(t - 1) == .period };
                    // `.none`, `.{ .name = 1 }`: a member of something.
                    if (one.anywhere and !(t > 1 and isValue(tree.tokenTag(t - 2)))) continue;
                    try self.mention(text, if (tree.tokenTag(t + 1) == .l_paren and !(t > 0 and tree.tokenTag(t - 1) == .keyword_fn)) 1 else 0, one);
                    if (self.given[t]) try self.mention(text, 2, one);
                },
                else => text.sum.update(tree.tokenSlice(t)),
            }
            text.sum.update(" ");
        }
    }

    /// Whether a point behind it is one for a member.
    fn isValue(tag: std.zig.Token.Tag) bool {
        return switch (tag) {
            .identifier, .builtin, .r_paren, .r_bracket, .r_brace, .period_asterisk, .question_mark, .string_literal => true,
            else => false,
        };
    }

    fn mention(self: *Reader, text: *Text, list: usize, one: Mention) Allocator.Error!void {
        var b = self.blocks.items.len;
        while (b > 0 and !one.anywhere) {
            b -= 1;
            const block = &self.blocks.items[b];
            if (!block.declares.contains(one.name)) continue;
            if (text.counts) try block.wanted.put(self.arena, one.name, {});
            return;
        }
        try text.lists[list].append(self.arena, one);
    }

    fn finish(self: *Reader, given: Text, kind: Kind, place: u64, name: Name, is_public: bool, at: Ast.TokenIndex) Allocator.Error!void {
        var text = given;
        var entry: Entry = .{ .place = place, .kind = kind, .is_public = is_public, .name = name, .sum = text.sum.final(), .at = self.tree.tokenStart(at), .first = @intCast(self.names.items.len), .ends = undefined };
        for (&text.lists, &entry.ends) |*list, *end| {
            std.mem.sortUnstable(u32, @ptrCast(list.items), {}, std.sort.asc(u32));
            for (list.items, 0..) |one, i| if (i == 0 or one != list.items[i - 1]) try self.names.append(self.arena, one);
            end.* = @intCast(self.names.items.len);
        }
        try self.entries.append(self.arena, entry);
    }
};

/// Whether `is` in place of `was`, in a program of nothing else, may give a type another layout.
fn may(was: [:0]const u8, is: [:0]const u8) !bool {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var old = (try readSource(testing.allocator, arena_state.allocator(), was)).?;
    defer old.deinit(testing.allocator);
    var layouts: Layouts = .{ .gpa = testing.allocator };
    defer layouts.deinit();
    const path = try testing.allocator.dupe(u8, "one.zig");
    try layouts.files.put(testing.allocator, path, (try readSource(testing.allocator, arena_state.allocator(), is)).?);
    var others: std.ArrayList(Changed) = .empty;
    if (try Layouts.compare(arena_state.allocator(), &old, layouts.files.getPtr("one.zig").?, 0, &others) != null) return true;
    return try layouts.leadsTo(arena_state.allocator(), others.items) != null;
}

const source_of_tests =
    \\const std = @import("std");
    \\const limits = struct {
    \\    const room = 4;
    \\    const words = 9;
    \\};
    \\pub const Item = struct { a: u64 = 1, b: u32 };
    \\const Kind = enum { low, high };
    \\const Way = enum { up, down };
    \\pub const Next = union(enum) { item: Item, few: [limits.room]u8, ended };
    \\const Alone = struct { a: u64, b: ?*Item };
    \\const Kept = struct { a: u8 };
    \\const Self = struct { a: u8, const Same = @This(); const In = union { same: Same, other: u32 }; };
    \\const Given = struct { a: u8 };
    \\fn give(a: *Alone) Given {
    \\    return .{ .a = @intCast(a.a) };
    \\}
    \\kept: ?Kept,
    \\given: @TypeOf(give(undefined)),
    \\lone: struct { a: u8 },
    \\counts: std.EnumArray(Kind, u32),
    \\way: Way,
    \\text: Text(most(3)),
    \\cells: [config.wide]u8,
    \\const config: Config = .{};
    \\const Config = struct { wide: usize = 2, high: usize = 3 };
    \\fn Text(comptime n: usize) type {
    \\    const size = n + 1;
    \\    return struct { bytes: [size]u8, len: usize = 0 };
    \\}
    \\fn most(n: usize) usize {
    \\    return n + 1;
    \\}
    \\fn says(n: usize) usize {
    \\    return n + 2;
    \\}
    \\const page =
    \\    \\<p>one</p>
    \\;
    \\var first: Item = .{ .b = 3 };
    \\test "one" {
    \\    const Own = struct { x: u8 };
    \\    const n: Own = .{ .x = 1 };
    \\    _ = n;
    \\}
    \\
;

fn mayAfter(comptime from: []const u8, comptime to: []const u8) !bool {
    std.debug.assert(std.mem.count(u8, source_of_tests, from) == 1);
    const is = try std.mem.replaceOwned(u8, testing.allocator, source_of_tests, from, to);
    defer testing.allocator.free(is);
    const text = try testing.allocator.dupeSentinel(u8, is, 0);
    defer testing.allocator.free(text);
    return may(source_of_tests, text);
}

test "what a layout is made of was changed" {
    // The types of the members, in every container.
    try testing.expect(try mayAfter("item: Item", "item: *Item"));
    try testing.expect(try mayAfter("a: u64, b", "a: u32, b"));
    try testing.expect(try mayAfter("b: u32 }", "b: u64 }"));
    try testing.expect(try mayAfter("b: u32 }", "b: u32, c: u8 }"));
    try testing.expect(try mayAfter("Item = struct", "Item = extern struct"));
    try testing.expect(try mayAfter("Next = union(enum)", "Next = union(enum(u32))"));
    try testing.expect(try mayAfter("Way = enum {", "Way = enum(u16) {"));
    try testing.expect(try mayAfter("way: Way", "way: u32"));
    try testing.expect(try mayAfter("Own = struct { x: u8 }", "Own = struct { x: u16 }"));
    // A constant that a member's type names, one that names it by a function, and what the function does.
    try testing.expect(try mayAfter("room = 4", "room = 5"));
    try testing.expect(try mayAfter("size = n + 1", "size = n + 2"));
    try testing.expect(try mayAfter("return n + 1", "return n + 3"));
    try testing.expect(try mayAfter("most(3)", "most(4)"));
    // The first value of a member that a type names.
    try testing.expect(try mayAfter("wide: usize = 2", "wide: usize = 4"));
    // How many members an enumeration has that is given to a type.
    try testing.expect(try mayAfter("low, high", "low, high, higher"));
    // A type with a member more that another one holds: by its name, by one that is `@This()`, by a function
    // that gives one, and as a member's type without a name.
    try testing.expect(try mayAfter("Kept = struct { a: u8 }", "Kept = struct { a: u8, b: u8 }"));
    try testing.expect(try mayAfter("Self = struct { a: u8,", "Self = struct { a: u8, b: u8,"));
    try testing.expect(try mayAfter("Given = struct { a: u8 }", "Given = struct { a: u8, b: u8 }"));
    try testing.expect(try mayAfter("lone: struct { a: u8 }", "lone: struct { a: u8, b: u8 }"));
    // A constant of the block in which a type is, and one that is gone.
    try testing.expect(try mayAfter("    const room = 4;\n", ""));
}

test "what no layout is made of was changed" {
    try testing.expect(!try mayAfter("return n + 2", "return n + 5"));
    try testing.expect(!try mayAfter("words = 9", "words = 10"));
    try testing.expect(!try mayAfter("a: u64 = 1", "a: u64 = 2"));
    try testing.expect(!try mayAfter("high: usize = 3", "high: usize = 4"));
    // A type with a member more that no other one holds.
    try testing.expect(!try mayAfter("Alone = struct { a: u64,", "Alone = struct { a: u64, c: u8,"));
    try testing.expect(!try mayAfter("Alone = struct { a: u64, b: ?*Item }", "Alone = struct { b: ?*Item }"));
    // What is behind a pointer.
    try testing.expect(!try mayAfter("?*Item", "?*Alone"));
    try testing.expect(!try mayAfter("b: u32 }", "c: u32 }"));
    try testing.expect(!try mayAfter("up, down", "up, down, left"));
    try testing.expect(!try mayAfter("<p>one</p>", "<p>one, two</p>"));
    try testing.expect(!try mayAfter(".b = 3", ".b = 4"));
    try testing.expect(!try mayAfter(".x = 1", ".x = 2"));
    try testing.expect(!try mayAfter("test \"one\"", "// A line more.\nfn more() void {}\nconst Other = struct { y: u8 };\ntest \"one\""));
    try testing.expect(!try mayAfter("Way = enum", "Way = // said\n    enum"));
}

test "a file is read when it was saved, and what is no source counts as changed" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try tmp.dir.realPathFileAlloc(io, ".", testing.allocator);
    defer testing.allocator.free(work);
    const paths = [_][]const u8{
        try std.fs.path.join(testing.allocator, &.{ work, "one.zig" }),
        try std.fs.path.join(testing.allocator, &.{ work, "two.zig" }),
        try std.fs.path.join(testing.allocator, &.{ work, "three.txt" }),
    };
    defer for (paths) |path| testing.allocator.free(path);
    try tmp.dir.writeFile(io, .{ .sub_path = "one.zig", .data = "const two = @import(\"two.zig\");\npub const One = struct {\n    x: [two.size]u8,\n};\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "two.zig", .data = "pub const size = 3;\npub const other = 4;\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "three.txt", .data = "three" });
    var layouts: Layouts = .{ .gpa = testing.allocator };
    defer layouts.deinit();
    try layouts.learn(io, &paths, &.{}, std.math.maxInt(i96));
    try testing.expectEqual(null, try layouts.changed(io));
    // Written as an editor does, so that it is another file.
    const save = struct {
        fn save(dir: Io.Dir, name: []const u8, text: []const u8) !void {
            try dir.writeFile(testing.io, .{ .sub_path = "new", .data = text });
            try Io.Dir.rename(dir, "new", dir, name, testing.io);
        }
    }.save;
    try save(tmp.dir, "two.zig", "pub const size = 3;\npub const other = 5;\n");
    try testing.expectEqual(null, try layouts.changed(io));
    try save(tmp.dir, "two.zig", "// Below.\npub const size = 33;\npub const other = 5;\n");
    const found = (try layouts.changed(io)).?;
    try testing.expectEqualStrings(paths[1], found.path);
    try testing.expectEqual(2, found.line.?);
    try testing.expectEqual(null, try layouts.changed(io));
    // One that does not parse is compared when it does again, with the last one that did.
    try save(tmp.dir, "two.zig", "pub const size = ;\npub const other = 5;\n");
    try testing.expectEqual(null, try layouts.changed(io));
    try save(tmp.dir, "two.zig", "pub const size = 34;\npub const other = 5;\n");
    try testing.expect(try layouts.changed(io) != null);
    try save(tmp.dir, "three.txt", "four");
    try testing.expectEqualDeep(Found{ .path = paths[2], .line = 1 }, (try layouts.changed(io)).?);
    // What was saved while the compiler read the program counts as changed.
    var late: Layouts = .{ .gpa = testing.allocator };
    defer late.deinit();
    try late.learn(io, &paths, &.{ null, "nowhere" }, 0);
    try testing.expectEqualDeep(Found{ .path = paths[0], .line = null }, (try late.changed(io)).?);
    try testing.expectEqual(null, try late.changed(io));
    var made: Layouts = .{ .gpa = testing.allocator };
    defer made.deinit();
    try made.learn(io, &paths, &.{work}, 0);
    try testing.expectEqual(null, try made.changed(io));
}

test "many files are read by several threads, each of them once" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const work = try tmp.dir.realPathFileAlloc(io, ".", arena);
    var paths: [most_threads * 64][]const u8 = undefined;
    for (&paths, 0..) |*path, n| {
        const name = try std.fmt.allocPrint(arena, "{d}.zig", .{n});
        path.* = try std.fs.path.join(arena, &.{ work, name });
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = try std.fmt.allocPrint(arena, "pub const size = {d};\npub const One = struct {{ x: [size]u8 }};\n", .{n}) });
    }
    var layouts: Layouts = .{ .gpa = testing.allocator };
    defer layouts.deinit();
    // The compiler names a file twice when two modules have it.
    try layouts.learn(io, &(paths ++ paths), &.{}, std.math.maxInt(i96));
    try testing.expectEqual(paths.len, layouts.files.count());
    for (paths) |path| try testing.expect(layouts.files.get(path).?.entries.len > 0);
    try testing.expectEqual(null, try layouts.changed(io));
    try tmp.dir.writeFile(io, .{ .sub_path = "77.zig", .data = "pub const size = 7;\npub const One = struct { x: [size]u8 };\n" });
    try testing.expectEqualDeep(Found{ .path = paths[77], .line = 1 }, (try layouts.changed(io)).?);
}
