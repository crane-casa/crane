//! list_downloads, one of Crane's own tools (schemas/crane.json; GitHub #707):
//! chrome-devtools-mcp has none, whose browser saves what a page downloads where its user
//! finds it. The records are downloads.zig's.

const std = @import("std");
const registry = @import("../tools.zig");
const session_mod = @import("../session.zig");
const Context = registry.Context;
const Page = session_mod.Page;
const Response = @import("../response.zig").Response;

pub const list = [_]registry.Tool{
    .{ .name = "list_downloads", .page_tool = false, .crane = true, .always_structured = true, .tells_downloads = false, .run = listDownloads },
};

fn listDownloads(ctx: *Context, _: std.json.ObjectMap, _: ?*Page, response: *Response) anyerror!void {
    const a = ctx.arena;
    const downloads = &ctx.session.downloads;
    if (downloads.list.items.len == 0) try response.lines.append(a, "No page has downloaded anything.");
    var listed: std.json.Array = .init(a);
    for (downloads.list.items) |*one| {
        // Said here: the answer has no line of news for it.
        one.told = one.state;
        const size = if (one.total == 0) "" else try std.fmt.allocPrint(a, " of {d}", .{one.total});
        try response.lines.append(a, switch (one.state) {
            .in_progress => try std.fmt.allocPrint(a, "{s}: {d}{s} bytes so far, from {s}", .{ one.name, one.received, size, one.url }),
            .completed => try std.fmt.allocPrint(a, "{s}: {s} ({d} bytes), from {s}", .{ one.name, one.path.?, one.received, one.url }),
            .canceled => try std.fmt.allocPrint(a, "{s}: {s}, from {s}", .{ one.name, try downloads.reason(a, one), one.url }),
        });
        var item: std.json.ObjectMap = .empty;
        try item.put(a, "name", .{ .string = one.name });
        try item.put(a, "url", .{ .string = one.url });
        try item.put(a, "state", .{ .string = switch (one.state) {
            .in_progress => "inProgress",
            .completed => "completed",
            .canceled => "canceled",
        } });
        try item.put(a, "receivedBytes", .{ .integer = @intCast(one.received) });
        if (one.total != 0) try item.put(a, "totalBytes", .{ .integer = @intCast(one.total) });
        if (one.path) |path| try item.put(a, "path", .{ .string = path });
        if (one.limit) |limit| try item.put(a, "limit", .{ .string = @tagName(limit) });
        if (one.state == .canceled) try item.put(a, "reason", .{ .string = try downloads.reason(a, one) });
        try listed.append(.{ .object = item });
    }
    var structured: std.json.ObjectMap = .empty;
    try structured.put(a, "downloads", .{ .array = listed });
    response.own_members = structured;
}
