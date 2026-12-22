//! The text of the inspector's messages (GitHub #845; src/runtime/engines/v8/
//! inspector_json.zig).
//!
//! V8 answers a command in its protocol library's binary form, and writes the
//! JSON itself for a session that asks for it. That writer stops at 300 levels,
//! and V8 then ends the process, in a release too: a client that read a value of
//! 299 arrays in one another lost its browser. V8 makes a value by value of up
//! to 1,000 levels, and says so past that.
//!
//! The text itself must not change with who writes it: the second test holds an
//! answer with every kind of value in it as V8's own writer made it.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const rounds_lib = @import("handle_rounds.zig");

const supported = engine.capabilities.inspector_protocol != .unsupported;

/// A session of the inspector over one realm.
const Session = struct {
    page: rounds_lib.Page = undefined,
    inspector: *engine.InspectorSession = undefined,
    messages: std.ArrayList([]u8) = .empty,

    fn start(self: *Session) !void {
        try self.page.start("https://str652-inspector.test");
        errdefer self.page.end();
        self.inspector = try engine.inspectorConnect(self.page.agent, 1, .{ .context = self, .send = receive });
        errdefer engine.inspectorDisconnect(self.inspector);
        _ = try engine.inspectorContextCreated(&.{ .realm = self.page.realm, .group = 1, .origin = "https://str652-inspector.test", .aux_data = "{\"isDefault\":true}", .is_default = true });
    }

    fn end(self: *Session) void {
        engine.inspectorDisconnect(self.inspector);
        self.page.end();
        for (self.messages.items) |message| testing.allocator.free(message);
        self.messages.deinit(testing.allocator);
    }

    fn receive(context: ?*anyopaque, message: []const u8) void {
        const self: *Session = @ptrCast(@alignCast(context.?));
        const copy = testing.allocator.dupe(u8, message) catch @panic("out of memory");
        self.messages.append(testing.allocator, copy) catch @panic("out of memory");
    }

    /// The text of the answer to a command.
    fn ask(self: *Session, method: []const u8, params: []const u8) ![]const u8 {
        const command = try std.fmt.allocPrint(testing.allocator, "{{\"id\":7,\"method\":\"{s}\",\"params\":{s}}}", .{ method, params });
        defer testing.allocator.free(command);
        const before = self.messages.items.len;
        engine.inspectorDispatch(self.inspector, command);
        for (self.messages.items[before..]) |message| if (std.mem.startsWith(u8, message, "{\"id\":7,")) return message;
        return error.NoAnswer;
    }

    /// The text of the answer to Runtime.evaluate by value.
    fn read(self: *Session, expression: []const u8) ![]const u8 {
        const params = try std.fmt.allocPrint(testing.allocator, "{{\"expression\":{f},\"returnByValue\":true}}", .{std.json.fmt(expression, .{})});
        defer testing.allocator.free(params);
        return self.ask("Runtime.evaluate", params);
    }

    /// The text of the message that `needle` is in.
    fn having(self: *const Session, needle: []const u8) ![]const u8 {
        for (self.messages.items) |message| if (std.mem.find(u8, message, needle) != null) return message;
        return error.NoSuchMessage;
    }
};

test "a value is answered at every depth at which V8 makes one, and the session goes on" {
    if (!supported) return error.SkipZigTest;
    var session: Session = .{};
    try session.start();
    defer session.end();
    for ([_]usize{ 1, 298, 299, 300, 400, 1000 }) |depth| {
        const expression = try std.fmt.allocPrint(testing.allocator, "(n => {{ let a = []; for (let i = 1; i < n; i++) a = [a]; return a; }})({d})", .{depth});
        defer testing.allocator.free(expression);
        const expected = try testing.allocator.alloc(u8, 2 * depth);
        defer testing.allocator.free(expected);
        @memset(expected[0..depth], '[');
        @memset(expected[depth..], ']');
        const whole = try std.fmt.allocPrint(testing.allocator, "{{\"id\":7,\"result\":{{\"result\":{{\"type\":\"object\",\"value\":{s}}}}}}}", .{expected});
        defer testing.allocator.free(whole);
        try testing.expectEqualStrings(whole, try session.read(expression));
    }
    try testing.expectEqualStrings(
        "{\"id\":7,\"error\":{\"code\":-32000,\"message\":\"Object reference chain is too long\"}}",
        try session.read("(n => { let a = []; for (let i = 1; i < n; i++) a = [a]; return a; })(1001)"),
    );
    try testing.expectEqualStrings("{\"id\":7,\"result\":{\"result\":{\"type\":\"number\",\"value\":42,\"description\":\"42\"}}}", try session.read("6 * 7"));
}

const every_kind =
    \\({
    \\  ints: [0, -1, 23, 24, -24, -25, 255, 256, -256, -257, 65535, 65536, 2147483647, -2147483648],
    \\  doubles: [2147483648, -2147483649, 1e15, 2 ** 53, 1e18, 2 ** 63, -(2 ** 63), 1e19, 1e20, 123456789012345680000, 1e21, -1e21,
    \\    1.5, 0.1, -0.5, 1 / 3, 1e-6, 1e-7, 1.25e-10, 5e-324, 1.7976931348623157e308, 123456789.125, 4.35, 9007199254740993.5, -0, NaN, Infinity, -Infinity],
    \\  text: ['', 'plain', '"q" \\ /', '\b\f\n\r\t\v', '\0\x01\x1f', '\x7f', 'caf\u00e9', '\u4e2d\u6587', '\u{1F600}', '\ud800', '\udc00x',
    \\    'a"\u00e9\\\n\ud83d', '\u2028\u2029', '\u0080\u00ff\u0100', '<a href="x">&amp;</a>'],
    \\  'key "q" \\ \n \u00e9': true, '': 1, 'a\tb': [],
    \\  empty: [[], {}, [[]], { a: {} }, [[], []]],
    \\  other: [null, true, false, undefined, [null]],
    \\})
;

/// The answer to `every_kind`, recorded from V8 15.7.112.43's own JSON writer.
const every_kind_text = "{\"id\":7,\"result\":{\"result\":{\"type\":\"object\",\"value\":{" ++
    "\"ints\":[0,-1,23,24,-24,-25,255,256,-256,-257,65535,65536,2147483647,-2147483648]," ++
    "\"doubles\":[2147483648,-2147483649,1000000000000000,9007199254740992,1000000000000000000,9223372036854776000.0,-9223372036854775808," ++
    "10000000000000000000.0,100000000000000000000.0,123456789012345680000.0,1e+21,-1e+21," ++
    "1.5,0.1,-0.5,0.3333333333333333,0.000001,1e-7,1.25e-10,5e-324,1.7976931348623157e+308,123456789.125,4.35,9007199254740994,0,null,null,null]," ++
    "\"text\":[\"\",\"plain\",\"\\\"q\\\" \\\\ /\",\"\\b\\f\\n\\r\\t\\u000b\",\"\\u0000\\u0001\\u001f\",\"\x7f\",\"caf\\u00e9\",\"\\u4e2d\\u6587\",\"\\ud83d\\ude00\",\"\\ud800\",\"\\udc00x\"," ++
    "\"a\\\"\\u00e9\\\\\\n\\ud83d\",\"\\u2028\\u2029\",\"\\u0080\\u00ff\\u0100\",\"<a href=\\\"x\\\">&amp;</a>\"]," ++
    "\"key \\\"q\\\" \\\\ \\n \\u00e9\":true,\"\":1,\"a\\tb\":[]," ++
    "\"empty\":[[],{},[[]],{\"a\":{}},[[],[]]]," ++
    "\"other\":[null,true,false,null,[null]]}}}}";

test "an answer's text is the one V8's own writer made, for every kind of value" {
    if (!supported) return error.SkipZigTest;
    var session: Session = .{};
    try session.start();
    defer session.end();
    try testing.expectEqualStrings(every_kind_text, try session.read(every_kind));
}

test "bytes are base64, and an event is written like an answer" {
    if (!supported) return error.SkipZigTest;
    var session: Session = .{};
    try session.start();
    defer session.end();
    _ = try session.ask("Debugger.enable", "{}");
    // The smallest module there is: eight bytes, and one that is not a multiple
    // of three long pads its base64.
    _ = try session.read("new WebAssembly.Module(new Uint8Array([0, 0x61, 0x73, 0x6d, 1, 0, 0, 0])); 1");
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, try session.having("\"scriptLanguage\":\"WebAssembly\""), .{});
    defer parsed.deinit();
    try testing.expectEqualStrings("Debugger.scriptParsed", parsed.value.object.get("method").?.string);
    const script = parsed.value.object.get("params").?.object.get("scriptId").?.string;
    const params = try std.fmt.allocPrint(testing.allocator, "{{\"scriptId\":\"{s}\"}}", .{script});
    defer testing.allocator.free(params);
    try testing.expectEqualStrings("{\"id\":7,\"result\":{\"scriptSource\":\"\",\"bytecode\":\"AGFzbQEAAAA=\"}}", try session.ask("Debugger.getScriptSource", params));
}
