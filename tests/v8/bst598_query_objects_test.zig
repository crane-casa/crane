//! Lane bst598 (GitHub #822): a debugger's heap query (Runtime.queryObjects) answers the objects a page made of an
//! interface, and no other.
//!
//! A realm copies every wrapper from one prepared object of its interface, and V8 keeps an instance of each template it
//! made one from. The page never sees either, and the inspector's client leaves them out (src/runtime/engines/v8/
//! v8_wrapper.cpp, isInspectableHeapObject). They are told apart by the template they were made with, and the question that
//! is cheapest to ask, FunctionTemplate::IsLeafTemplateForApiObject, is false for every object whose interface has an
//! indexed or a named getter: V8 treats those as special objects.
//!
//! An object with no instance (src/runtime/engines/v8/held_objects.zig) is the page's all the same, though no anchor tells
//! the query whose it is.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const fixture = @import("evt657_page.zig");

const has_inspector = engine.capabilities.inspector_protocol != .unsupported;

/// The last message a session's channel received.
const Channel = struct {
    last: []u8 = &.{},

    fn send(host: ?*anyopaque, message: []const u8) void {
        const self: *Channel = @ptrCast(@alignCast(host.?));
        const copy = testing.allocator.dupe(u8, message) catch return;
        testing.allocator.free(self.last);
        self.last = copy;
    }
};

/// An interface, the objects of it a page keeps, and how many they are.
const Queried = struct { interface: []const u8, kept: []const u8, count: u8 };

/// The first two have an indexed getter, the first and the last a named one.
const queried = [_]Queried{
    // Two with no instance, and one with: a pseudo-element's.
    .{ .interface = "CSSStyleProperties", .kept = "[getComputedStyle(document.body), getComputedStyle(document.body), getComputedStyle(document.body, '::before')]", .count = 3 },
    .{ .interface = "DOMTokenList", .kept = "[document.body.classList, document.createElement('p').classList]", .count = 2 },
    .{ .interface = "DOMStringMap", .kept = "[document.body.dataset, document.createElement('p').dataset]", .count = 2 },
};

/// A page, a debugger's session on it, and the last message it received.
const Debugged = struct {
    page: fixture.Page,
    session: *engine.InspectorSession,
    context: i64,
    channel: *Channel,

    fn open(channel: *Channel) !Debugged {
        var page = try fixture.Page.make();
        errdefer page.end();
        const session = try engine.inspectorConnect(page.agent, 1, .{ .context = channel, .send = Channel.send });
        errdefer engine.inspectorDisconnect(session);
        return .{
            .page = page,
            .session = session,
            .context = try engine.inspectorContextCreated(&.{ .realm = page.realm, .group = 1, .origin = "https://evt657.test", .aux_data = "{\"isDefault\":true}", .is_default = true }),
            .channel = channel,
        };
    }

    fn close(self: *Debugged) void {
        engine.inspectorDisconnect(self.session);
        self.page.end();
    }

    fn send(self: Debugged, comptime command: []const u8, args: anytype) !void {
        var buffer: [1024]u8 = undefined;
        engine.inspectorDispatch(self.session, try std.fmt.bufPrint(&buffer, command, args));
    }

    /// The object id the last message named, in `into`.
    fn objectId(self: Debugged, into: []u8) ![]const u8 {
        const marker = "\"objectId\":\"";
        const start = (std.mem.indexOf(u8, self.channel.last, marker) orelse return error.NoObjectId) + marker.len;
        const end = std.mem.indexOfScalarPos(u8, self.channel.last, start, '"') orelse return error.NoObjectId;
        return std.fmt.bufPrint(into, "{s}", .{self.channel.last[start..end]});
    }

    /// The query for the objects of `interface`: the message is its answer.
    fn query(self: Debugged, interface: []const u8) !void {
        var id: [128]u8 = undefined;
        try self.send("{{\"id\":1,\"method\":\"Runtime.evaluate\",\"params\":{{\"expression\":\"{s}.prototype\",\"contextId\":{d}}}}}", .{ interface, self.context });
        try self.send("{{\"id\":2,\"method\":\"Runtime.queryObjects\",\"params\":{{\"prototypeObjectId\":\"{s}\"}}}}", .{try self.objectId(&id)});
    }

    fn expectReceived(self: Debugged, comptime text: []const u8, args: anytype) !void {
        var buffer: [128]u8 = undefined;
        if (std.mem.indexOf(u8, self.channel.last, try std.fmt.bufPrint(&buffer, text, args)) == null) return error.TestUnexpectedResult;
    }
};

fn queryAnswersThePagesOwn() !void {
    var channel: Channel = .{};
    defer testing.allocator.free(channel.last);
    var debugged = try Debugged.open(&channel);
    defer debugged.close();
    for (queried) |each| {
        errdefer std.debug.print("{s}: received {s}\n", .{ each.interface, channel.last });
        var buffer: [256]u8 = undefined;
        try fixture.ok(debugged.page.realm, try std.fmt.bufPrint(&buffer, "globalThis.kept = {s}; 'ok'", .{each.kept}));
        try debugged.query(each.interface);
        try debugged.expectReceived("\"description\":\"Array({d})\"", .{each.count});
        // And one is described by its interface, as any platform object.
        try debugged.send("{{\"id\":3,\"method\":\"Runtime.evaluate\",\"params\":{{\"expression\":\"kept[0]\",\"contextId\":{d}}}}}", .{debugged.context});
        try debugged.expectReceived("\"className\":\"{s}\"", .{each.interface});
    }
}

test "bst598: a debugger's query for the objects of an interface with an indexed or a named getter answers the page's, those with no instance too, and no prepared one (GitHub #822)" {
    if (has_inspector) try queryAnswersThePagesOwn() else return error.SkipZigTest;
}

/// Objects a page only ever constructed: the realm prepared none of them, and
/// V8 keeps one all the same. So it does of the template a window's named
/// properties object is made from, whose instances inherit
/// EventTarget.prototype. And a realm's global inherits EventTarget, so it is
/// an instance of that template: what leaves V8's own out must not leave out
/// the page's window (Chrome 159 answers it).
fn queryAnswersTheWindow() !void {
    var channel: Channel = .{};
    defer testing.allocator.free(channel.last);
    var debugged = try Debugged.open(&channel);
    defer debugged.close();
    errdefer std.debug.print("received {s}\n", .{channel.last});
    try fixture.ok(debugged.page.realm, "globalThis.kept = [new EventTarget(), new EventTarget()]; 'ok'");
    try debugged.query("EventTarget");
    var id: [128]u8 = undefined;
    const tag = "Object.prototype.toString.call(o)";
    try debugged.send("{{\"id\":3,\"method\":\"Runtime.callFunctionOn\",\"params\":{{\"objectId\":\"{s}\",\"returnByValue\":true,\"functionDeclaration\":\"function() {{ return this.filter((o) => " ++ tag ++ " === '[object EventTarget]').length + ' made, a window ' + this.some((o) => o !== Window.prototype && " ++ tag ++ " === '[object Window]'); }}\"}}}}", .{try debugged.objectId(&id)});
    try debugged.expectReceived("\"value\":\"2 made, a window true\"", .{});
}

test "bst598: a debugger's query for the event targets a page constructed answers those and its window, and none of V8's own (GitHub #822)" {
    if (has_inspector) try queryAnswersTheWindow() else return error.SkipZigTest;
}
