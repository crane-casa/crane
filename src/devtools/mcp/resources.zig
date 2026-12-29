//! What a client reads and subscribes to beside the tools (GitHub #1494): the open pages, and of each page its console, its requests and its
//! document. The text of each is what the tool for it says: list_pages, list_console_messages, list_network_requests, get_page_markdown.
//!
//! - `crane://pages`
//! - `crane://pages/{pageId}/console`, `crane://pages/{pageId}/network`: `?after={id}` leaves out what the client has read (msgid, reqid)
//! - `crane://pages/{pageId}/document`
//!
//! The names are Crane's own scheme: "servers SHOULD use [https://] only when the client is able to fetch and load the resource directly from
//! the web on its own" (2026-07-28 server/resources). No other server for a browser has such resources: Chrome DevTools MCP and Playwright's
//! have tools alone. A category that is switched off takes its resource with it, and `--slim` has none.

const std = @import("std");
const pages_tools = @import("tools/pages.zig");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;
const json = std.json;
const session_mod = @import("session.zig");
const Session = session_mod.Session;
const Page = session_mod.Page;
const response = @import("response.zig");
const console = @import("console.zig");
const network = @import("network.zig");
const content = @import("tools/content.zig");

pub const Kind = enum {
    pages,
    console,
    network,
    document,

    /// Of the tools' categories (tools.zig Categories), the one that its tool is in. The pages are always there.
    fn category(self: Kind) ?[]const u8 {
        return switch (self) {
            .pages => null,
            .console => "debugging",
            .network => "network",
            .document => "content",
        };
    }

    fn mimeType(self: Kind) []const u8 {
        return if (self == .document) "text/markdown" else "text/plain";
    }

    fn says(self: Kind) []const u8 {
        return switch (self) {
            .pages => "The open pages, each with its id, its title and its URL.",
            .console => "The page's console since the last navigation, as list_console_messages has it. ?after=<msgid> leaves out what is known.",
            .network => "The page's requests since the last navigation, as list_network_requests has them. ?after=<reqid> leaves out what is known.",
            .document => "The page's content as Markdown, as get_page_markdown has it.",
        };
    }
};

/// The kinds that each page has.
const of_a_page = [_]Kind{ .console, .network, .document };

/// What an address names.
pub const Name = struct {
    kind: Kind,
    page: u32 = 0,
    after: u32 = 0,

    const scheme = "crane://pages";

    /// Null: it is none of these.
    pub fn parse(uri: []const u8) ?Name {
        if (!std.mem.startsWith(u8, uri, scheme)) return null;
        const rest = uri[scheme.len..];
        if (rest.len == 0) return .{ .kind = .pages };
        if (rest[0] != '/') return null;
        const slash = std.mem.indexOfScalarPos(u8, rest, 1, '/') orelse return null;
        const page = whole(rest[1..slash]) orelse return null;
        const query = std.mem.indexOfScalarPos(u8, rest, slash, '?') orelse rest.len;
        const kind = std.meta.stringToEnum(Kind, rest[slash + 1 .. query]) orelse return null;
        if (kind == .pages) return null;
        var name: Name = .{ .kind = kind, .page = page };
        if (query == rest.len) return name;
        const key = "?after=";
        if (kind == .document or !std.mem.startsWith(u8, rest[query..], key)) return null;
        name.after = whole(rest[query + key.len ..]) orelse return null;
        return name;
    }

    /// Digits and nothing else.
    fn whole(text: []const u8) ?u32 {
        for (text) |c| if (!std.ascii.isDigit(c)) return null;
        return std.fmt.parseUnsigned(u32, text, 10) catch null;
    }

    pub fn write(self: Name, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.writeAll(scheme);
        if (self.kind != .pages) try w.print("/{d}/{t}", .{ self.page, self.kind });
    }
};

/// Whether the server's flags leave anything of this to a client.
pub fn offered(session: *const Session) bool {
    return !session.slim;
}

fn offers(session: *const Session, kind: Kind) bool {
    return offered(session) and session.categories.allows(kind.category() orelse return true);
}

/// resources/list's array.
pub fn list(arena: Allocator, session: *Session) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    try w.writeAll("[");
    try writeOne(arena, w, .{ .kind = .pages }, "pages", "The open pages");
    for (session.pages.items) |page| if (!page.closed) for (of_a_page) |kind| if (offers(session, kind)) {
        try w.writeAll(",");
        const its = try response.pageLabel(arena, page);
        try writeOne(arena, w, .{ .kind = kind, .page = page.id }, try std.fmt.allocPrint(arena, "page-{d}-{t}", .{ page.id, kind }), try std.fmt.allocPrint(arena, "{s} of page {s}", .{
            switch (kind) {
                .pages => invariant.fail(@src(), "no page has the list of the pages"),
                .console => "Console",
                .network => "Requests",
                .document => "Content",
            },
            its,
        }));
    };
    try w.writeAll("]");
    return out.written();
}

fn writeOne(arena: Allocator, w: *std.Io.Writer, name: Name, short: []const u8, title: []const u8) !void {
    var uri: std.Io.Writer.Allocating = .init(arena);
    try name.write(&uri.writer);
    try json.Stringify.value(.{ .uri = uri.written(), .name = short, .title = title, .description = name.kind.says(), .mimeType = name.kind.mimeType() }, .{}, w);
}

/// resources/templates/list's array.
pub fn templates(arena: Allocator, session: *const Session) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    try w.writeAll("[");
    var first = true;
    for (of_a_page) |kind| if (offers(session, kind)) {
        if (!first) try w.writeAll(",");
        first = false;
        const template = try std.fmt.allocPrint(arena, "{s}/{{pageId}}/{t}{s}", .{ Name.scheme, kind, if (kind == .document) "" else "{?after}" });
        try json.Stringify.value(.{ .uriTemplate = template, .name = try std.fmt.allocPrint(arena, "page-{t}", .{kind}), .description = kind.says(), .mimeType = kind.mimeType() }, .{}, w);
    };
    try w.writeAll("]");
    return out.written();
}

/// The page of `name`, or null: there is no such resource.
fn pageOf(session: *Session, name: Name) ?*Page {
    return session.pageById(name.page);
}

pub fn exists(session: *Session, name: Name) bool {
    return offers(session, name.kind) and (name.kind == .pages or pageOf(session, name) != null);
}

/// resources/read's `contents`, or null: there is no such resource.
pub fn read(arena: Allocator, session: *Session, uri: []const u8) !?[]const u8 {
    session.dropClosed();
    const work = try session.beginWork();
    defer session.endWork(work);
    try session.client.hear();
    try session.initPages();
    const name = Name.parse(uri) orelse return null;
    if (!exists(session, name)) return null;
    // As the tools that list the pages and read one wait for what is on its way.
    switch (name.kind) {
        .pages => try pages_tools.awaitAddresses(session, arena),
        .document => _ = try pages_tools.awaitStart(session, arena, pageOf(session, name).?, null),
        .console, .network => {},
    }
    if (!exists(session, name)) return null;
    const text = switch (name.kind) {
        .pages => try pagesText(arena, session),
        .console => try consoleText(arena, pageOf(session, name).?, name.after),
        .network => try networkText(arena, pageOf(session, name).?, name.after),
        .document => try content.markdownOf(arena, session, pageOf(session, name).?),
    };
    return try json.Stringify.valueAlloc(arena, &.{.{ .uri = uri, .mimeType = name.kind.mimeType(), .text = text }}, .{});
}

fn pagesText(arena: Allocator, session: *Session) ![]const u8 {
    session.refreshTitles();
    var lines: std.ArrayList([]const u8) = .empty;
    for (session.pages.items) |page| if (!page.closed) try lines.append(arena, try response.pageLabel(arena, page));
    return std.mem.join(arena, "\n", lines.items);
}

fn consoleText(arena: Allocator, page: *Page, after: u32) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    for (page.console.currentItems()) |message| if (message.id > after) {
        if (out.written().len != 0) try out.writer.writeByte('\n');
        try console.writeConcise(&out.writer, message, 1, null);
    };
    return out.written();
}

fn networkText(arena: Allocator, page: *Page, after: u32) ![]const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    for (page.network.requests.currentItems()) |request| if (request.id > after) {
        try lines.append(arena, try network.concise(arena, request.id, request.method, request.url, try request.statusText(arena)));
    };
    return std.mem.join(arena, "\n", lines.items);
}

/// A number that is another one whenever a read of `name` may give something else. Null: it is there no more.
pub fn state(session: *Session, name: Name) ?u64 {
    if (name.kind == .pages) return session.pages_state;
    const page = pageOf(session, name) orelse return null;
    return switch (name.kind) {
        .pages => invariant.fail(@src(), "the list of the pages is of no page"),
        .console => page.console_state,
        .network => page.network_state,
        .document => page.content_state,
    };
}

test "a resource's address: what each names, and what names none" {
    const expect = std.testing.expect;
    try expect(Name.parse("crane://pages").?.kind == .pages);
    const all = Name.parse("crane://pages/12/console").?;
    try expect(all.kind == .console and all.page == 12 and all.after == 0);
    const some = Name.parse("crane://pages/3/network?after=41").?;
    try expect(some.kind == .network and some.page == 3 and some.after == 41);
    for ([_][]const u8{ "", "crane://", "crane://page/1/console", "crane://pages/", "crane://pages/1", "crane://pages/1/", "crane://pages/1/pages", "crane://pages/x/console", "crane://pages/+1/console", "crane://pages//console", "crane://pages/1/console?", "crane://pages/1/console?after=", "crane://pages/1/document?after=1", "crane://pages/1/console/x", "crane://pages/99999999999/console" }) |none| {
        if (Name.parse(none) != null) std.debug.print("{s}\n", .{none});
        try expect(Name.parse(none) == null);
    }
}
