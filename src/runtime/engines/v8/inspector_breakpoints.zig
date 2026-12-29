//! The breakpoints by URL of an inspector session (GitHub #900): what its
//! client set with Debugger.setBreakpointByUrl, for the URL of a script, a
//! regular expression for it, or a script's hash.
//!
//! V8 does not put them into the state that it saves of a session
//! (V8InspectorSession::state()). It leaves them to its embedder, which hands
//! them to the next session as it connects (v8-inspector.h, V8EmbedderState,
//! at 15.7.112.43): V8DebuggerAgentImpl then sets each one in every script of
//! the session's that it fits, and tells the client where, in
//! Debugger.scriptParsed and Debugger.breakpointResolved. In Chrome the browser
//! process has them, which notes each command on its way to the renderer
//! (content/browser/devtools/protocol/debugger_handler.cc, at 160.0.8195.19;
//! BSD-3, reproduced, not copied). Here the adapter has, and
//! engine.inspectorSessionState gives them with V8's state.
//!
//! One is noted when V8 has answered with its id: a second at the same place
//! is refused, and is none. Debugger.disable takes them away for good, as in
//! V8's own agent; Chrome's browser process keeps them, and they are set again
//! in the next page ([ruling str652-56]; docs/deviations.md).

const std = @import("std");
const Allocator = std.mem.Allocator;
const ffi = @import("ffi.zig");

pub const Breakpoint = struct {
    /// V8's, by which the client removes it.
    id: []const u8,
    by: By,
    selector: []const u8,
    line: c_int,
    column: ?c_int = null,
    condition: []const u8 = "",

    /// v8_inspector::V8URLBreakpoint::SelectorType.
    pub const By = enum(c_int) { url = 0, url_regex = 1, script_hash = 2 };

    fn native(self: *const Breakpoint) ffi.InspectorBreakpoint {
        return .{
            .id = self.id.ptr,
            .id_length = self.id.len,
            .selector = self.selector.ptr,
            .selector_length = self.selector.len,
            .condition = self.condition.ptr,
            .condition_length = self.condition.len,
            .line = self.line,
            .column = self.column orelse -1,
            .by = @backingInt(self.by),
        };
    }
};

/// A session's, in the order they were set. Their text is OWNED.
pub const Breakpoints = struct {
    items: std.ArrayListUnmanaged(Breakpoint) = .empty,

    pub fn deinit(self: *Breakpoints, allocator: Allocator) void {
        self.clear(allocator);
        self.items.deinit(allocator);
    }

    pub fn clear(self: *Breakpoints, allocator: Allocator) void {
        for (self.items.items) |one| free(allocator, one);
        self.items.clearRetainingCapacity();
    }

    fn free(allocator: Allocator, one: Breakpoint) void {
        allocator.free(one.id);
        allocator.free(one.selector);
        allocator.free(one.condition);
    }

    /// `one`'s text is copied.
    pub fn add(self: *Breakpoints, allocator: Allocator, one: Breakpoint) Allocator.Error!void {
        try self.items.ensureUnusedCapacity(allocator, 1);
        var copy = one;
        copy.id = try allocator.dupe(u8, one.id);
        errdefer allocator.free(copy.id);
        copy.selector = try allocator.dupe(u8, one.selector);
        errdefer allocator.free(copy.selector);
        copy.condition = try allocator.dupe(u8, one.condition);
        self.items.appendAssumeCapacity(copy);
    }

    pub fn remove(self: *Breakpoints, allocator: Allocator, id: []const u8) void {
        for (self.items.items, 0..) |one, i| {
            if (std.mem.eql(u8, one.id, id)) return free(allocator, self.items.orderedRemove(i));
        }
    }

    /// What v8_InspectorSession_New takes. OWNED; it borrows their text.
    pub fn natives(self: *const Breakpoints, allocator: Allocator) Allocator.Error![]ffi.InspectorBreakpoint {
        const out = try allocator.alloc(ffi.InspectorBreakpoint, self.items.items.len);
        for (self.items.items, out) |*one, *native| native.* = one.native();
        return out;
    }

    // ---- A saved session: V8's state's length, that state, and these as JSON ----

    const Length = u32;

    /// What `split` takes apart: V8's `state`, and these. OWNED.
    pub fn join(self: *const Breakpoints, allocator: Allocator, state: []const u8) Allocator.Error![]u8 {
        var out: std.Io.Writer.Allocating = .init(allocator);
        errdefer out.deinit();
        self.writeTo(&out.writer, state) catch return error.OutOfMemory;
        return out.toOwnedSlice();
    }

    fn writeTo(self: *const Breakpoints, out: *std.Io.Writer, state: []const u8) std.Io.Writer.Error!void {
        try out.writeInt(Length, @intCast(state.len), .little);
        try out.writeAll(state);
        try std.json.Stringify.value(self.items.items, .{}, out);
    }

    pub const Saved = struct {
        /// V8's, BORROWED from what was split.
        state: []const u8,
        /// OWNED.
        breakpoints: Breakpoints,
    };

    pub fn split(allocator: Allocator, saved: []const u8) error{ OutOfMemory, Malformed }!Saved {
        if (saved.len < @sizeOf(Length)) return error.Malformed;
        const length = std.mem.readInt(Length, saved[0..@sizeOf(Length)], .little);
        const rest = saved[@sizeOf(Length)..];
        if (rest.len < length) return error.Malformed;
        const parsed = std.json.parseFromSlice([]Breakpoint, allocator, rest[length..], .{}) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.Malformed,
        };
        defer parsed.deinit();
        var breakpoints: Breakpoints = .{};
        errdefer breakpoints.deinit(allocator);
        for (parsed.value) |one| try breakpoints.add(allocator, one);
        return .{ .state = rest[0..length], .breakpoints = breakpoints };
    }
};

/// A command that changes a session's breakpoints by URL.
pub const Command = struct {
    parsed: std.json.Parsed(Message),
    does: Does,
    /// The id of the breakpoint that V8 answered it with, for `.set`. OWNED.
    answered: ?[]u8 = null,

    const Does = enum { set, remove, disable };

    const Message = struct {
        id: i64,
        method: []const u8,
        params: Params = .{},

        const Params = struct {
            breakpointId: []const u8 = "",
            lineNumber: c_int = 0,
            columnNumber: ?c_int = null,
            url: ?[]const u8 = null,
            urlRegex: ?[]const u8 = null,
            scriptHash: ?[]const u8 = null,
            condition: ?[]const u8 = null,
        };
    };

    /// `message`, a session's request in JSON, if it is one.
    pub fn of(allocator: Allocator, message: []const u8) ?Command {
        for (std.enums.values(Does)) |does| {
            const method = methodOf(does);
            const at = std.mem.indexOf(u8, message, method) orelse continue;
            if (at == 0 or message[at - 1] != '"') continue;
            const parsed = std.json.parseFromSlice(Message, allocator, message, .{ .ignore_unknown_fields = true }) catch continue;
            if (std.mem.eql(u8, parsed.value.method, method)) return .{ .parsed = parsed, .does = does };
            parsed.deinit();
        }
        return null;
    }

    fn methodOf(does: Does) []const u8 {
        return switch (does) {
            .set => "Debugger.setBreakpointByUrl",
            .remove => "Debugger.removeBreakpoint",
            .disable => "Debugger.disable",
        };
    }

    pub fn deinit(self: *Command, allocator: Allocator) void {
        if (self.answered) |id| allocator.free(id);
        self.parsed.deinit();
    }

    /// The session said `message`, in JSON, while it had the command: whether V8 answers with that that it
    /// has done it.
    pub fn hear(self: *Command, allocator: Allocator, message: []const u8) bool {
        const Answer = struct {
            id: ?i64 = null,
            result: ?struct { breakpointId: []const u8 = "" } = null,
        };
        const parsed = std.json.parseFromSlice(Answer, allocator, message, .{ .ignore_unknown_fields = true }) catch return false;
        defer parsed.deinit();
        const answer = parsed.value;
        const result = answer.result orelse return false;
        if (answer.id != self.parsed.value.id) return false;
        if (self.does != .set) return true;
        if (result.breakpointId.len == 0) return false;
        self.answered = allocator.dupe(u8, result.breakpointId) catch null;
        return true;
    }

    /// V8 has done it.
    pub fn apply(self: *const Command, allocator: Allocator, breakpoints: *Breakpoints) Allocator.Error!void {
        const params = self.parsed.value.params;
        switch (self.does) {
            .disable => breakpoints.clear(allocator),
            .remove => breakpoints.remove(allocator, params.breakpointId),
            .set => {
                const id = self.answered orelse return;
                // One of the three alone, or V8 had refused it.
                const Selector = struct { Breakpoint.By, []const u8 };
                const by, const selector = @as(Selector, if (params.url) |url| .{ .url, url } else if (params.urlRegex) |regex| .{ .url_regex, regex } else if (params.scriptHash) |hash| .{ .script_hash, hash } else return);
                try breakpoints.add(allocator, .{ .id = id, .by = by, .selector = selector, .line = params.lineNumber, .column = params.columnNumber, .condition = params.condition orelse "" });
            },
        }
    }
};
