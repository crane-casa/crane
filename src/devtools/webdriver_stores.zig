//! WebDriver's cookie commands, Set Storage Access and Set Permission (`Crane.webDriverCommand`) where the page is a process of its own (GitHub #691, #2610): the page says
//! which document the command is about, and the browser's process, which has the cookies and the permissions, does it. What no script may see of a cookie so
//! never goes to the page's process.
//!
//! One command of the client's is two questions to the page then, by the same id: what it is about (`begin`), and, where the browser has changed something, whether the
//! page has heard of that (`next`), which the client's next command may ask the page for. The client hears the last answer alone.
//!
//! WebDriver BiDi's permissions.setPermission (`Crane.bidiCommand`) is Set Permission for an origin that it names itself.

const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;
const cookiestore = @import("cookiestore");
const permissions = @import("permissions");
const browser = @import("browser");
const json_rpc = @import("json_rpc.zig");
const params_reader = @import("params.zig");
const state_commands = @import("webdriver_remote").state_commands;
const Command = @import("webdriver_remote").Command;
const bidi = @import("webdriver_remote").bidi;
const method = @import("domains/crane_webdriver.zig").method;
const bidi_method = @import("domains/crane_webdriver.zig").bidi_method;

/// A command of a session, `id`, that has begun.
pub const Begun = struct {
    id: i64,
    command: Command,
    /// A cookie's name, or the origin of a permission that the client has named, and the body of the request. OWNED.
    name: []u8,
    body: []u8,
    /// What the client hears once the page has heard of what has changed. OWNED. Null: the page has not said yet what it is about.
    answer: ?[]u8 = null,

    pub fn deinit(self: Begun, allocator: Allocator) void {
        for ([_][]u8{ self.name, self.body, self.answer orelse &.{} }) |text| allocator.free(text);
    }
};

/// Whether the browser has to do with `said`, a command that the page of `session_id` is to answer. Then it is OWNED, and `message`, in `arena`, is what the page is
/// asked first.
pub fn begin(allocator: Allocator, arena: Allocator, said: *const json_rpc.Command, message: *[]const u8) Allocator.Error!?Begun {
    if (said.params != .object) return null;
    const params = said.params.object;
    if (std.mem.eql(u8, said.method, bidi_method)) {
        if (!std.mem.eql(u8, textOf(params, "method"), "permissions.setPermission")) return null;
        const body = params.get("params") orelse return null;
        // (One without an origin is the page's to refuse.)
        const origin = if (body == .object) bidi.originOf(textOf(body.object, "origin")) else "";
        if (origin.len == 0) return null;
        // What the page has queued by now it does first, as with Set Permission.
        message.* = try asking(arena, said.id, said.session_id, .settle, "", false, .null);
        const name = try allocator.dupe(u8, origin);
        errdefer allocator.free(name);
        return .{ .id = said.id, .command = .set_permission, .name = name, .body = try json.Stringify.valueAlloc(allocator, body, .{}) };
    }
    if (!std.mem.eql(u8, said.method, method)) return null;
    const command = std.meta.stringToEnum(Command, textOf(params, "command")) orelse return null;
    const question: Command = switch (command) {
        .get_all_cookies, .get_named_cookie, .add_cookie, .delete_cookie, .delete_all_cookies, .set_storage_access => .cookie_scope,
        .set_permission => .permission_key,
        else => return null,
    };
    const parameters = params.get("parameters") orelse json.Value.null;
    const top = params.get("top") orelse json.Value{ .bool = false };
    message.* = try asking(arena, said.id, said.session_id, question, "", top == .bool and top.bool, if (question == .permission_key) parameters else .null);
    const name = try allocator.dupe(u8, textOf(params, "id"));
    errdefer allocator.free(name);
    return .{ .id = said.id, .command = command, .name = name, .body = try json.Stringify.valueAlloc(allocator, parameters, .{}) };
}

pub const Next = union(enum) {
    /// The client hears what the page has said.
    as_said,
    /// The client hears this, a result. In the arena.
    result: []const u8,
    /// The page is asked this, by the same id. In the arena.
    ask: []const u8,
};

/// `text` is the page's answer to what it was asked of `begun`.
pub fn next(begun: *Begun, allocator: Allocator, arena: Allocator, profile: *browser.Profile, session_id: []const u8, text: []const u8) Allocator.Error!Next {
    // (Whatever it says now: it has heard. One that has crashed says nothing.)
    if (begun.answer) |answer| return .{ .result = answer };
    const said = json_rpc.messageValue(arena, text) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else .as_said;
    const result = if (said == .object) said.object.get("result") orelse return .as_said else return .as_said;
    const value = if (result == .object) result.object.get("value") orelse return .as_said else return .as_said;
    const body = json.parseFromSliceLeaky(json.Value, arena, begun.body, .{}) catch return .as_said;
    if (begun.command == .set_permission) {
        const key = if (begun.name.len != 0) begun.name else if (value == .string) value.string else return .as_said;
        const wanted = switch (state_commands.WantedPermission.of(body)) {
            .wanted => |its| its,
            .failure => |failure| return .{ .result = try failed(arena, failure) },
        };
        const store = profile.scope.of(permissions.BrowserStore) catch return error.OutOfMemory;
        (store.set(key, wanted.descriptor, wanted.state) catch return error.OutOfMemory).release();
        begun.answer = try allocator.dupe(u8, "{\"value\":null}");
        return .{ .ask = try asking(arena, begun.id, session_id, .permission_heard, key, false, .null) };
    }
    const scope = params_reader.read(state_commands.CookieScope, arena, value) catch return .as_said;
    const which: state_commands.CookieCommand = switch (begun.command) {
        .get_all_cookies => .get_all,
        .get_named_cookie => .{ .get_named = begun.name },
        .delete_cookie => .{ .delete_named = begun.name },
        .delete_all_cookies => .delete_all,
        .set_storage_access => .{ .set_access = body },
        else => .{ .add = body },
    };
    const jar = profile.scope.of(cookiestore.CookieJar) catch return error.OutOfMemory;
    const answer = switch (try state_commands.cookiesIn(arena, jar, which, &scope)) {
        .success => |its| try std.fmt.allocPrint(arena, "{{\"value\":{s}}}", .{its}),
        .failure => |failure| return .{ .result = try failed(arena, failure) },
    };
    if (!which.changes()) return .{ .result = answer };
    begun.answer = try allocator.dupe(u8, answer);
    return .{ .ask = try asking(arena, begun.id, session_id, .cookie_scope, "", false, .null) };
}

fn failed(arena: Allocator, failure: @import("webdriver_remote").Failure) Allocator.Error![]const u8 {
    return json.Stringify.valueAlloc(arena, .{ .@"error" = @tagName(failure.code), .message = failure.message }, .{});
}

/// `command` as the domain takes it.
fn asking(arena: Allocator, id: i64, session_id: []const u8, command: Command, variable: []const u8, top: bool, parameters: json.Value) Allocator.Error![]const u8 {
    return json.Stringify.valueAlloc(arena, .{
        .id = id,
        .method = method,
        .params = .{ .command = @tagName(command), .id = variable, .top = top, .parameters = parameters },
        .sessionId = @as(?[]const u8, if (session_id.len == 0) null else session_id),
    }, .{ .emit_null_optional_fields = false });
}

fn textOf(object: json.ObjectMap, name: []const u8) []const u8 {
    const value = object.get(name) orelse return "";
    return if (value == .string) value.string else "";
}

test "the commands that the browser has to do with, and what the page is asked first" {
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const Case = struct { []const u8, ?[]const u8 };
    for ([_]Case{
        .{ "{\"command\":\"get_title\"}", null },
        .{ "{\"command\":\"get_named_cookie\",\"id\":\"a\",\"top\":true}", "{\"id\":7,\"method\":\"Crane.webDriverCommand\",\"params\":{\"command\":\"cookie_scope\",\"id\":\"\",\"top\":true,\"parameters\":null},\"sessionId\":\"S\"}" },
        .{ "{\"command\":\"set_permission\",\"parameters\":{\"state\":\"x\"}}", "{\"id\":7,\"method\":\"Crane.webDriverCommand\",\"params\":{\"command\":\"permission_key\",\"id\":\"\",\"top\":false,\"parameters\":{\"state\":\"x\"}},\"sessionId\":\"S\"}" },
    }) |case| {
        const command: json_rpc.Command = .{ .id = 7, .method = method, .params = try json.parseFromSliceLeaky(json.Value, arena, case[0], .{}), .session_id = "S", .raw = "" };
        var message: []const u8 = "";
        const begun = try begin(testing.allocator, arena, &command, &message) orelse {
            try testing.expectEqual(null, case[1]);
            continue;
        };
        defer begun.deinit(testing.allocator);
        try testing.expectEqualStrings(case[1].?, message);
    }
}
