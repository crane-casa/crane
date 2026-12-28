//! The Network domain's seven events of a WebSocket (GitHub #1300), as Blink's InspectorNetworkAgent tells them (WillCreateWebSocket,
//! WillSendWebSocketHandshakeRequest, DidReceiveWebSocketHandshakeResponse, DidReceiveWebSocketMessage, DidSendWebSocketMessage,
//! DidReceiveWebSocketMessageError, DidCloseWebSocket): a message whole, however many frames it came in, a text as it is and any
//! other in base64; no ping, no pong and no Close frame. The page sessions' observer (fetch_observer.zig) and the worker sessions'
//! (worker_fetch_observer.zig) both tell theirs here.
//!
//! What the heads of a handshake say is read from their texts, as they were on the wire. Chrome puts a request line of its own
//! making in front of the request's (`GET ws://host/path HTTP/1.1`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const fetch = @import("fetch");
const events = @import("network_events.zig");
const N = @import("protocol/root.zig").Network;

const Event = fetch.network.observer.WebSocketEvent;

/// `event` of the socket `request_id`, to each of `sessions`: a page's (fetch_observer.SessionsWith), or a worker's (worker_fetch_observer.Hearing).
pub fn tell(allocator: Allocator, sessions: anytype, request_id: []const u8, event: Event) void {
    if (sessions.isEmpty()) return;
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    tellIn(arena_state.allocator(), sessions, request_id, event) catch {};
}

fn tellIn(arena: Allocator, sessions: anytype, request_id: []const u8, event: Event) Allocator.Error!void {
    const now = events.monotonicSeconds();
    switch (event) {
        .created => |url| emit(sessions, N.webSocketCreated, .{ .requestId = request_id, .url = url, .initiator = .{ .type = .script } }),
        .handshake_sent => |request| emit(sessions, N.webSocketWillSendHandshakeRequest, .{
            .requestId = request_id,
            .timestamp = now,
            .wallTime = events.wallSeconds(),
            .request = .{ .headers = .{ .object = (try Head.of(arena, request)).fields } },
        }),
        .handshake_answered => |answer| {
            const request = try Head.of(arena, answer.request);
            const response = try Head.of(arena, answer.response);
            emit(sessions, N.webSocketHandshakeResponseReceived, .{
                .requestId = request_id,
                .timestamp = now,
                .response = .{
                    .status = answer.status,
                    .statusText = response.reason(),
                    .headers = .{ .object = response.fields },
                    .headersText = if (response.line != null) answer.response else null,
                    .requestHeaders = .{ .object = request.fields },
                    .requestHeadersText = if (request.line != null) answer.request else null,
                },
            });
        },
        .sent => |message| emit(sessions, N.webSocketFrameSent, .{ .requestId = request_id, .timestamp = now, .response = try frameOf(arena, message, true) }),
        .received => |message| emit(sessions, N.webSocketFrameReceived, .{ .requestId = request_id, .timestamp = now, .response = try frameOf(arena, message, false) }),
        .failed => |why| emit(sessions, N.webSocketFrameError, .{ .requestId = request_id, .timestamp = now, .errorMessage = why }),
        .closed => emit(sessions, N.webSocketClosed, .{ .requestId = request_id, .timestamp = now }),
    }
}

fn emit(sessions: anytype, comptime E: type, params: E.Params) void {
    var each = sessions;
    while (each.next()) |session| session.emit(E, params);
}

/// The client masks what it sends, and the server nothing (RFC 6455 5.1).
fn frameOf(arena: Allocator, message: fetch.network.observer.WebSocketMessage, masked: bool) Allocator.Error!N.WebSocketFrame {
    if (!message.binary) return .{ .opcode = 1, .mask = masked, .payloadData = message.bytes };
    const encoder = std.base64.standard.Encoder;
    return .{ .opcode = 2, .mask = masked, .payloadData = encoder.encode(try arena.alloc(u8, encoder.calcSize(message.bytes.len)), message.bytes) };
}

/// A request's head or an answer's. One of HTTP/2 has fields alone.
const Head = struct {
    /// The request line or the status line.
    line: ?[]const u8 = null,
    fields: std.json.ObjectMap = .empty,

    fn of(arena: Allocator, text: []const u8) Allocator.Error!Head {
        var head: Head = .{};
        var lines = std.mem.splitSequence(u8, text, "\r\n");
        if (std.mem.startsWith(u8, text, "GET ") or std.mem.startsWith(u8, text, "HTTP/")) head.line = lines.next();
        while (lines.next()) |line| {
            const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
            try events.putHeader(arena, &head.fields, line[0..colon], std.mem.trim(u8, line[colon + 1 ..], " \t"));
        }
        events.sortHeaders(&head.fields);
        return head;
    }

    /// "Switching Protocols".
    fn reason(self: *const Head) []const u8 {
        const line = self.line orelse return "";
        const status = std.mem.indexOfScalar(u8, line, ' ') orelse return "";
        const after = std.mem.indexOfScalarPos(u8, line, status + 1, ' ') orelse return "";
        return line[after + 1 ..];
    }
};

test "a handshake's heads are read from their texts" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const answer = try Head.of(arena, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nX-Two: a\r\nX-Two:  b\r\n\r\n");
    try std.testing.expectEqualStrings("Switching Protocols", answer.reason());
    try std.testing.expectEqualStrings("websocket", events.headerOf(&answer.fields, "upgrade").?);
    // A colon in the request line names no field.
    const request = try Head.of(arena, "GET /s?at=12:30 HTTP/1.1\r\nHost: a.test:80\r\n\r\n");
    try std.testing.expectEqual(@as(usize, 1), request.fields.count());
    try std.testing.expectEqualStrings("a.test:80", events.headerOf(&request.fields, "Host").?);
    // HTTP/2's.
    const fields = try Head.of(arena, "user-agent: x\r\n");
    try std.testing.expectEqual(@as(?[]const u8, null), fields.line);
    try std.testing.expectEqualStrings("", fields.reason());
    try std.testing.expectEqual(@as(usize, 1), fields.fields.count());
}
