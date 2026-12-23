//! lint-realm-global: what is a realm's own is asked of the realm's record,
//! not of its context's global object.
//!
//! A browsing context has one WindowProxy, and a context's global object is
//! that WindowProxy: when a frame goes on to another document, the next
//! realm takes it over, and from then on it stands for the next Window, for
//! whoever asks (docs/lessons/architecture-after-detachglobal-the-old-context-
//! s-global-is-the-new-window-s-proxy.md).
//!
//! What a realm keeps for itself is in its record (the realm registry's
//! entry), in its context's embedder data (v8_wrapper.cpp `valueInSlot`) or
//! behind its global's anchor. The global object is asked where it is itself
//! what is meant - a callback's `this`, an identity - or where it can only be
//! the realm's own: while the realm is made, for a worker, or after asking
//! whether it was handed on.
//!
//! What is flagged, in src/runtime/engines/: a call of `v8_Context_Global` in
//! a Zig file (through std.zig.Tokenizer), and a call of a context's
//! `Global()` in a C++ one (comments and literals blanked first). Exempt: a
//! use whose line has a `// realm-global: <why>` line directly above it.
//!
//! Not a ratchet: there is no baseline, and any unmarked use fails.
//!
//!   zig build lint-realm-global      (part of `zig build test`)

const std = @import("std");
const stdout_stream = @import("stdout_stream.zig");

/// The adapters of the JavaScript engines.
const scanned_root = "src/runtime/engines";

/// The marker that exempts the use on the line below it.
pub const marker = "// realm-global:";

const native_extensions = [_][]const u8{ ".cpp", ".cc", ".mm", ".h" };

fn isNative(path: []const u8) bool {
    return for (native_extensions) |extension| {
        if (std.mem.endsWith(u8, path, extension)) break true;
    } else false;
}

/// Whether `path` (from the repo root, `/`-separated) is held to the rule.
pub fn isScanned(path: []const u8) bool {
    if (!std.mem.startsWith(u8, path, scanned_root ++ "/")) return false;
    return std.mem.endsWith(u8, path, ".zig") or isNative(path);
}

/// One use of a context's global object: its 1-based line, and whether a
/// marker line says why.
pub const Use = struct { line: usize, marked: bool };

/// Every use in `source`, the contents of the file `path`.
pub fn uses(gpa: std.mem.Allocator, path: []const u8, source: [:0]const u8) !std.ArrayList(Use) {
    var found: std.ArrayList(Use) = .empty;
    errdefer found.deinit(gpa);
    if (isNative(path)) {
        const code = try codeOf(gpa, source);
        defer gpa.free(code);
        var at: usize = 0;
        while (std.mem.indexOfPos(u8, code, at, "Global()")) |name| : (at = name + 1) {
            const before = std.mem.trimEnd(u8, code[0..name], " \t\r\n");
            if (std.mem.endsWith(u8, before, "->") or std.mem.endsWith(u8, before, ".")) try found.append(gpa, useAt(source, name));
        }
        return found;
    }
    var tokenizer = std.zig.Tokenizer.init(source);
    var before: std.zig.Token.Tag = .eof;
    var name: ?usize = null;
    while (true) {
        const token = tokenizer.next();
        if (token.tag == .eof) return found;
        if (name) |start| if (token.tag == .l_paren) try found.append(gpa, useAt(source, start));
        name = if (token.tag == .identifier and before != .keyword_fn and std.mem.eql(u8, source[token.loc.start..token.loc.end], "v8_Context_Global")) token.loc.start else null;
        before = token.tag;
    }
}

fn useAt(source: []const u8, at: usize) Use {
    const line_start = if (std.mem.lastIndexOfScalar(u8, source[0..at], '\n')) |nl| nl + 1 else 0;
    return .{ .line = std.mem.count(u8, source[0..line_start], "\n") + 1, .marked = markedAbove(source, line_start) };
}

/// Whether the line before the one starting at `line_start` is a marker
/// with a reason.
fn markedAbove(source: []const u8, line_start: usize) bool {
    if (line_start == 0) return false;
    const above_end = line_start - 1;
    const above_start = if (std.mem.lastIndexOfScalar(u8, source[0..above_end], '\n')) |nl| nl + 1 else 0;
    const above = std.mem.trim(u8, source[above_start..above_end], " \t\r");
    if (!std.mem.startsWith(u8, above, marker)) return false;
    return std.mem.trim(u8, above[marker.len..], " \t").len > 0;
}

/// C++ `source` with its comments and its string and character literals
/// blanked, every byte at its place: what is left is code.
fn codeOf(gpa: std.mem.Allocator, source: []const u8) ![]u8 {
    const code = try gpa.dupe(u8, source);
    var i: usize = 0;
    while (i < source.len) {
        const end = literalEnd(source, i) orelse {
            i += 1;
            continue;
        };
        for (code[i..end]) |*byte| if (byte.* != '\n') {
            byte.* = ' ';
        };
        i = end;
    }
    return code;
}

/// The end of the comment or literal that starts at `at`, or null.
fn literalEnd(source: []const u8, at: usize) ?usize {
    const rest = source[at..];
    if (std.mem.startsWith(u8, rest, "//")) return std.mem.indexOfScalarPos(u8, source, at, '\n') orelse source.len;
    if (std.mem.startsWith(u8, rest, "/*")) return if (std.mem.indexOfPos(u8, source, at + 2, "*/")) |close| close + 2 else source.len;
    if (std.mem.startsWith(u8, rest, "R\"") and (at == 0 or !isWord(source[at - 1]))) {
        const open = std.mem.indexOfScalarPos(u8, source, at + 2, '(') orelse return source.len;
        var from = open;
        while (std.mem.indexOfScalarPos(u8, source, from, ')')) |close| : (from = close + 1) {
            const tail = source[close + 1 ..];
            const delimiter = source[at + 2 .. open];
            if (std.mem.startsWith(u8, tail, delimiter) and tail.len > delimiter.len and tail[delimiter.len] == '"') return close + 1 + delimiter.len + 1;
        }
        return source.len;
    }
    const quote = rest[0];
    // A ' between two digits separates them: 1'000.
    if (quote != '"' and (quote != '\'' or (at > 0 and isWord(source[at - 1])))) return null;
    var i = at + 1;
    while (i < source.len) : (i += 1) switch (source[i]) {
        '\\' => i += 1,
        '\n' => return i,
        else => |byte| if (byte == quote) return i + 1,
    };
    return source.len;
}

fn isWord(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_';
}

/// Check every scanned file under `dir`; print each unmarked use to `out`.
pub fn checkTree(io: std.Io, gpa: std.mem.Allocator, dir: std.Io.Dir, out: *std.Io.Writer) !struct { unmarked: usize, marked: usize } {
    var unmarked: usize = 0;
    var marked: usize = 0;
    var root = try dir.openDir(io, scanned_root, .{ .iterate = true });
    defer root.close(io);
    var walker = try root.walk(gpa);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        if (entry.kind != .file) continue;
        const path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ scanned_root, entry.path });
        defer gpa.free(path);
        std.mem.replaceScalar(u8, path, '\\', '/');
        if (!isScanned(path)) continue;
        const source = try dir.readFileAllocOptions(io, path, gpa, .limited(64 << 20), .of(u8), 0);
        defer gpa.free(source);
        var found = try uses(gpa, path, source);
        defer found.deinit(gpa);
        for (found.items) |use| {
            if (use.marked) {
                marked += 1;
                continue;
            }
            unmarked += 1;
            try out.print("{s}:{d}: error: a context's global object is the WindowProxy, which the next document's realm takes over: ask the realm's record, or its context's embedder data, for what is the realm's own; where the global object itself is meant, or can only be the realm's own, say why on the line directly above: \"{s} <why>\" (tools/lint_realm_global.zig)\n", .{ path, use.line, marker });
        }
    }
    return .{ .unmarked = unmarked, .marked = marked };
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var stdout_buf: [4096]u8 = undefined;
    var stdout_writer = stdout_stream.writer(io, &stdout_buf);
    const out = &stdout_writer.interface;
    defer out.flush() catch {};

    const result = try checkTree(io, init.gpa, std.Io.Dir.cwd(), out);
    if (result.unmarked > 0) {
        try out.print("\nlint-realm-global: {d} use(s) of a context's global object with no reason; {d} reviewed.\n", .{ result.unmarked, result.marked });
        try out.flush();
        std.process.exit(1);
    }
    try out.print("lint-realm-global: every use of a context's global object says why, {d} reviewed site(s).\n", .{result.marked});
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

fn expectUses(path: []const u8, source: [:0]const u8, expected: []const Use) !void {
    var found = try uses(testing.allocator, path, source);
    defer found.deinit(testing.allocator);
    try testing.expectEqualSlices(Use, expected, found.items);
}

test "a Zig file's call is found, and one with a reason directly above is marked" {
    try expectUses("src/runtime/engines/x/a.zig",
        \\pub extern fn v8_Context_Global(context: *Context) ?*Object;
        \\// v8_Context_Global(context) in a comment
        \\fn a(context: *ffi.Context) void {
        \\    const global = ffi.v8_Context_Global(context) orelse return;
        \\    // realm-global: compared, not read
        \\    const same = ffi.v8_Context_Global(context) == object;
        \\    // realm-global:
        \\    const none = ffi.v8_Context_Global(context);
        \\    const reader = &ffi.v8_Context_Global;
        \\    const text = "v8_Context_Global(context)";
        \\}
    , &.{ .{ .line = 4, .marked = false }, .{ .line = 6, .marked = true }, .{ .line = 8, .marked = false } });
}

test "a C++ file's call is found through an arrow or a dot, not in a comment, a string, a raw string or a definition" {
    try expectUses("src/runtime/engines/x/a.cpp",
        \\// context->Global() in a comment
        \\/* and context->Global()
        \\   here */ Local<Object> a = context->Global();
        \\const char* text = "context->Global()";
        \\const char* source = R"js(context->Global(); ")js";
        \\const int many = 1'000; char quote = '"'; Local<Object> b = held.Get(isolate)
        \\    ->Global();
        \\// realm-global: the realm is being made
        \\Local<Object> c = context.Global();
        \\Local<Object> Context::Global() { return {}; }
    , &.{ .{ .line = 3, .marked = false }, .{ .line = 7, .marked = false }, .{ .line = 9, .marked = true } });
}

test "the engines' adapters are scanned, and nothing else" {
    try testing.expect(isScanned("src/runtime/engines/v8/realm_global.zig"));
    try testing.expect(isScanned("src/runtime/engines/v8/v8_wrapper.cpp"));
    try testing.expect(isScanned("src/runtime/engines/v8/v8_layout.h"));
    try testing.expect(!isScanned("src/runtime/engines/v8/AGENTS.md"));
    try testing.expect(!isScanned("src/runtime/realm.zig"));
    try testing.expect(!isScanned("tests/v8/v8up_old_realm_members_test.zig"));
    try testing.expect(!isScanned("tools/lint_realm_global.zig"));
}
