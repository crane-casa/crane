//! Which impl functions are whole-body NotImplemented stubs (GH #216).
//!
//! A member is exposed if and only if it is implemented (src/webidl/AGENTS.md,
//! "Names are the binding map"). An impl function whose whole body is
//! `return error.NotImplemented;` is not an implementation: the member would
//! be on the object, feature detection would say "supported", and every call
//! would throw - which no browser does (Blink [RuntimeEnabled], Gecko [Pref]
//! and WebKit [EnabledBySetting] leave such a member off the object). The
//! stub stays in the source (the user, 2026-12-08): codegen reads the impls,
//! and its `implemented` tables say `false` for a stub, so the member is not
//! exposed until its body is written and the tree regenerated - which
//! `zig build codegen-check` holds (drift.zig).
//!
//! A whole-body stub: a container-level `pub fn` whose name the binding map
//! reads (`call_`, `get_`, `set_`, static ones included) and whose body is
//! only `_ = <expr>;` discards and one `return error.NotImplemented;`.
//! Comments are not statements. A placeholder value or an empty body is not a
//! stub here: `zig build lint-impls` has each say whose answer it is (GitHub
//! #223).
//!
//! A NotImplemented on one branch is refused (`Partial`; GitHub #222): the
//! member would be on the object, and answer with an error that no
//! specification has. The function does its steps, or is a whole-body stub.

const std = @import("std");
const Ast = std.zig.Ast;

/// Whether `name` is one the binding map reads (src/webidl/AGENTS.md).
pub fn isApiName(name: []const u8) bool {
    return std.mem.startsWith(u8, name, "call_") or
        std.mem.startsWith(u8, name, "get_") or
        std.mem.startsWith(u8, name, "set_");
}

/// An `error.NotImplemented` in any other declaration than a whole-body stub,
/// a helper's too.
pub const Partial = struct {
    line: usize,
    /// The declaration's name, OWNED.
    name: []const u8,
};

/// The whole-body stubs of one impl source, by function name.
pub const Stubs = struct {
    names: std.StringHashMapUnmanaged(void) = .empty,
    /// The first one, or null.
    partial: ?Partial = null,
    /// False where the impl has no file: a model made without the impls beside it, as the tests' are.
    has_file: bool = true,

    pub fn deinit(self: *Stubs, gpa: std.mem.Allocator) void {
        if (self.partial) |partial| gpa.free(partial.name);
        var it = self.names.keyIterator();
        while (it.next()) |key| gpa.free(key.*);
        self.names.deinit(gpa);
    }

    pub fn contains(self: *const Stubs, name: []const u8) bool {
        return self.names.contains(name);
    }

    pub fn count(self: *const Stubs) usize {
        return self.names.count();
    }
};

/// `_ = <expr>;`
fn isDiscard(tree: *const Ast, node: Ast.Node.Index) bool {
    if (tree.nodeTag(node) != .assign) return false;
    const lhs, _ = tree.nodeData(node).node_and_node;
    if (tree.nodeTag(lhs) != .identifier) return false;
    return std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(lhs)), "_");
}

/// `return error.NotImplemented;`
fn isNotImplementedReturn(tree: *const Ast, node: Ast.Node.Index) bool {
    if (tree.nodeTag(node) != .@"return") return false;
    const operand = tree.nodeData(node).opt_node.unwrap() orelse return false;
    if (tree.nodeTag(operand) != .error_value) return false;
    // `error` `.` `NotImplemented`: the name is the last token.
    return std.mem.eql(u8, tree.tokenSlice(tree.lastToken(operand)), "NotImplemented");
}

/// Whether the function declaration `decl` is a public whole-body stub with
/// an API name; its name when it is.
fn stubName(tree: *const Ast, decl: Ast.Node.Index) ?[]const u8 {
    if (tree.nodeTag(decl) != .fn_decl) return null;
    var proto_buf: [1]Ast.Node.Index = undefined;
    const proto = tree.fullFnProto(&proto_buf, decl) orelse return null;
    const visib = proto.visib_token orelse return null;
    if (!std.mem.eql(u8, tree.tokenSlice(visib), "pub")) return null;
    const name_token = proto.name_token orelse return null;
    const name = tree.tokenSlice(name_token);
    if (!isApiName(name)) return null;
    _, const body = tree.nodeData(decl).node_and_node;
    var stmt_buf: [2]Ast.Node.Index = undefined;
    const statements = tree.blockStatements(&stmt_buf, body) orelse return null;
    var returns: usize = 0;
    for (statements) |statement| {
        if (isDiscard(tree, statement)) continue;
        if (isNotImplementedReturn(tree, statement)) {
            returns += 1;
            continue;
        }
        return null;
    }
    return if (returns == 1) name else null;
}

/// `Stubs.partial`: the tokens `error` `.` `NotImplemented`, in the declaration
/// that `fn`, `const` or `var` names.
fn partialOf(gpa: std.mem.Allocator, tree: *const Ast) error{OutOfMemory}!?Partial {
    for (tree.rootDecls()) |decl| {
        if (stubName(tree, decl) != null) continue;
        const first = tree.firstToken(decl);
        for (first + 2..tree.lastToken(decl) + 1) |at| {
            const token: Ast.TokenIndex = @intCast(at);
            if (tree.tokenTag(token) != .identifier or tree.tokenTag(token - 1) != .period or tree.tokenTag(token - 2) != .keyword_error) continue;
            if (!std.mem.eql(u8, tree.tokenSlice(token), "NotImplemented")) continue;
            var named = first;
            while (tree.tokenTag(named) != .identifier) named += 1;
            return .{ .line = tree.tokenLocation(0, token).line + 1, .name = try gpa.dupe(u8, tree.tokenSlice(named)) };
        }
    }
    return null;
}

/// The whole-body stubs of `source`. A source that does not parse has none:
/// it does not compile either, and the build says why.
pub fn classify(gpa: std.mem.Allocator, source: [:0]const u8) !Stubs {
    var tree = try Ast.parse(gpa, source, .{ .mode = .zig });
    defer tree.deinit(gpa);
    var found: Stubs = .{};
    errdefer found.deinit(gpa);
    if (tree.errors.len != 0) return found;
    for (tree.rootDecls()) |decl| {
        const name = stubName(&tree, decl) orelse continue;
        const owned = try gpa.dupe(u8, name);
        errdefer gpa.free(owned);
        const entry = try found.names.getOrPut(gpa, owned);
        if (entry.found_existing) gpa.free(owned);
    }
    found.partial = try partialOf(gpa, &tree);
    return found;
}

/// The impl named by a generated file's alias for it: `GadgetImpl` (an
/// interface's or a mixin's) or `Gadget_impl` (a namespace's) -> `Gadget`.
pub fn implOfAlias(alias: []const u8) []const u8 {
    if (std.mem.endsWith(u8, alias, "_impl")) return alias[0 .. alias.len - "_impl".len];
    if (std.mem.endsWith(u8, alias, "Impl")) return alias[0 .. alias.len - "Impl".len];
    return alias;
}

/// The stubs of every impl under one directory (src/webidl/impls/), each
/// file read once, when codegen first asks about it.
pub const Index = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    /// The hand-written impls: `<dir>/<Name>.zig`; null: no impls, so no
    /// stubs.
    dir: ?[]const u8,
    by_impl: std.StringHashMapUnmanaged(Stubs) = .empty,

    pub fn init(gpa: std.mem.Allocator, io: std.Io, dir: ?[]const u8) Index {
        return .{ .gpa = gpa, .io = io, .dir = dir };
    }

    pub fn deinit(self: *Index) void {
        var it = self.by_impl.iterator();
        while (it.next()) |entry| {
            self.gpa.free(entry.key_ptr.*);
            entry.value_ptr.deinit(self.gpa);
        }
        self.by_impl.deinit(self.gpa);
    }

    /// Whether the impl the generated alias `alias` names declares
    /// `function` as a whole-body stub. An impl with no file has none.
    pub fn isStub(self: *Index, alias: []const u8, function: []const u8) !bool {
        const dir = self.dir orelse return false;
        const impl = implOfAlias(alias);
        if (self.by_impl.getPtr(impl)) |stubs| return stubs.contains(function);
        const path = try std.fmt.allocPrint(self.gpa, "{s}/{s}.zig", .{ dir, impl });
        defer self.gpa.free(path);
        var stubs: Stubs = if (std.Io.Dir.cwd().readFileAllocOptions(self.io, path, self.gpa, .limited(64 << 20), .of(u8), 0)) |source| blk: {
            defer self.gpa.free(source);
            break :blk try classify(self.gpa, source);
        } else |err| switch (err) {
            error.FileNotFound => .{ .has_file = false },
            else => return err,
        };
        errdefer stubs.deinit(self.gpa);
        if (stubs.partial) |partial| {
            // Printed, not logged: the caller reports the error.
            std.debug.print(
                \\  error: {s}:{d}: {s} answers error.NotImplemented on one branch, which script would get as an error that no specification has.
                \\  Write the steps of {s}. A member that has none yet is a stub: `return error.NotImplemented;` is its whole body, and codegen keeps it off the object (GitHub #216, #222).
                \\
            , .{ path, partial.line, partial.name, partial.name });
            return error.PartialStub;
        }
        const key = try self.gpa.dupe(u8, impl);
        errdefer self.gpa.free(key);
        try self.by_impl.put(self.gpa, key, stubs);
        return stubs.contains(function);
    }

    /// Whether the impl has `function` with steps of its own: not where its file is missing, of which nothing can be said.
    pub fn hasSteps(self: *Index, alias: []const u8, function: []const u8) !bool {
        if (self.dir == null or try self.isStub(alias, function)) return false;
        return self.by_impl.getPtr(implOfAlias(alias)).?.has_file;
    }
};
