//! The browser of a WebDriver session, as the session has it (session.zig): a link to its DevTools server, where that listens, and its end. Where the
//! browser is, is for who starts it to say: a program of its own, which crane-webdriver starts for each session (child.zig), or this very program
//! (in_process.zig), as where no second process may be started.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Wanted = @import("capabilities.zig").Wanted;

/// One connection to the browser's DevTools server. `send` and `receive` are one thread's at a time; the others are any thread's.
pub const Link = struct {
    context: *anyopaque,
    vtable: *const VTable,
    /// Nothing more comes, and nothing is heard.
    closed: bool = false,

    pub const VTable = struct {
        /// `text` is BORROWED.
        send: *const fn (context: *anyopaque, text: []const u8) error{ OutOfMemory, Closed }!void,
        /// The next message, OWNED by the session's allocator, for which it waits so long at most. Null: none has come. error.Closed: none will.
        receive: *const fn (context: *anyopaque, wait_ns: u64) error{Closed}!?[]u8,
        /// Who is told of each message that comes, from any thread: it rings a bell and nothing else.
        listen: *const fn (context: *anyopaque, listener: ?Listener) void,
        /// How many messages `receive` has at hand.
        taken: *const fn (context: *anyopaque) usize,
        /// `send` for a command that only the page of its session answers, where there is a shorter way to it.
        send_to_page: ?*const fn (context: *anyopaque, session: []const u8, id: i64, text: []const u8) error{ OutOfMemory, Closed }!void = null,
    };

    pub const Listener = struct {
        context: *anyopaque,
        pushed: *const fn (context: *anyopaque) void,
    };

    pub fn send(self: *Link, text: []const u8) error{ OutOfMemory, Closed }!void {
        return self.vtable.send(self.context, text);
    }

    pub fn sendToPage(self: *Link, session: []const u8, id: i64, text: []const u8) error{ OutOfMemory, Closed }!void {
        return (self.vtable.send_to_page orelse return self.send(text))(self.context, session, id, text);
    }

    pub fn receive(self: *Link, wait_ns: u64) ?[]u8 {
        return self.vtable.receive(self.context, wait_ns) catch {
            self.closed = true;
            return null;
        };
    }

    pub fn listen(self: *Link, listener: ?Listener) void {
        self.vtable.listen(self.context, listener);
    }

    pub fn taken(self: *const Link) usize {
        return self.vtable.taken(self.context);
    }

    /// (Nobody waits beside the one who receives.)
    pub fn wake(_: *Link) void {}
};

pub const Browser = struct {
    context: *anyopaque,
    link: Link,
    /// Where its DevTools server listens, "ws://127.0.0.1:<port>/devtools/browser/<id>": the session's `se:cdp`. BORROWED until the end.
    address: []const u8,
    /// The browser ends, with every window, and what is BORROWED from it.
    end: *const fn (context: *anyopaque) void,

    /// "127.0.0.1:<port>", as chromedriver says it.
    pub fn listensAt(self: *const Browser) []const u8 {
        const scheme = "ws://";
        if (!std.mem.startsWith(u8, self.address, scheme)) return "";
        const rest = self.address[scheme.len..];
        return rest[0 .. std.mem.indexOfScalar(u8, rest, '/') orelse rest.len];
    }
};

/// Why there is no session, in words for its client.
pub const Why = struct {
    buffer: [1024]u8 = undefined,
    text: []const u8 = "Failed to create browser session",

    /// What does not fit is cut off.
    pub fn say(self: *Why, comptime format: []const u8, args: anytype) void {
        var out: std.Io.Writer = .fixed(&self.buffer);
        out.print(format, args) catch {};
        var said = out.buffered();
        while (!std.unicode.utf8ValidateSlice(said)) said = said[0 .. said.len - 1];
        self.text = said;
    }
};

/// Who starts a session's browser.
pub const Starter = struct {
    context: *const anyopaque,
    start: *const fn (context: *const anyopaque, allocator: Allocator, wanted: *const Wanted, why: *Why) anyerror!Browser,
};

test "the address of a browser's port" {
    var browser: Browser = .{ .context = undefined, .link = undefined, .address = "ws://127.0.0.1:9222/devtools/browser/AB", .end = undefined };
    try std.testing.expectEqualStrings("127.0.0.1:9222", browser.listensAt());
    browser.address = "";
    try std.testing.expectEqualStrings("", browser.listensAt());
}
