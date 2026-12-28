//! The first tools of an MCP client of `crane --mcp <url>` (GitHub #2067): the client is answered at once, and the page is still on its way. A tool
//! ran in the empty document that every tab begins with then; it waits for the page, as `navigate_page` does for the one that it goes to.

const std = @import("std");
const testing = std.testing;
const Client = @import("cmds1_first_page_site.zig").Client;

test "a tool waits for the page of the command line, whether the server started before it or behind it" {
    for ([_]bool{ false, true }) |server_first| {
        errdefer std.debug.print("the server first: {}\n", .{server_first});
        var client: Client = undefined;
        try client.start("/first", true, server_first);
        defer client.stop();
        const said = try client.where("");
        try client.expectIn(said, "{s}/first complete", .{client.here});
        try client.expectNoLimit();
    }
}

test "a list of the pages names the page of the command line that is on its way" {
    for ([_]bool{ false, true }) |server_first| {
        errdefer std.debug.print("the server first: {}\n", .{server_first});
        var client: Client = undefined;
        try client.start("/first", true, server_first);
        defer client.stop();
        const said = try client.h.tool("list_pages", "{}");
        try client.expectIn(said.text, "{s}/first", .{client.here});
        try testing.expectEqual(0, client.h.mcp_server.session.given_up_waits);
    }
}

test "navigate_page waits for no page of the command line that never comes, and a tool says that it has not" {
    for ([_]bool{ false, true }) |server_first| {
        errdefer std.debug.print("the server first: {}\n", .{server_first});
        var client: Client = undefined;
        try client.start("/first", false, server_first);
        defer client.stop();
        const none = try client.where(",\"timeout\":50");
        try client.expectIn(none, "The page that the browser was started with has not come after 50 ms", .{});
        const session = client.h.mcp_server.session;
        session.given_up_waits = 0;
        const went = try client.h.tool("navigate_page", try std.fmt.allocPrint(client.h.arena.allocator(), "{{\"pageId\":1,\"url\":\"{s}/other\"}}", .{client.here}));
        try client.expectIn(went.text, "Successfully navigated to {s}/other.", .{client.here});
        try testing.expectEqual(0, session.given_up_waits);
        const said = try client.where("");
        try client.expectIn(said, "{s}/other complete", .{client.here});
    }
}

test "where the address of the command line gives no page, a tool has the empty one at once" {
    for ([_]bool{ false, true }) |server_first| {
        errdefer std.debug.print("the server first: {}\n", .{server_first});
        var client: Client = undefined;
        try client.start("/nothing", true, server_first);
        defer client.stop();
        const said = try client.where("");
        try client.expectIn(said, "about:blank complete", .{});
        try client.expectNoLimit();
    }
}
