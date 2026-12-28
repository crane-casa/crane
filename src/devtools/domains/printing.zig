//! Page.printToPDF (GitHub #717): the page on paper as a PDF file. PrintHandler of Chrome 160, whose words and limits these are, each asked of it; Firefox 162 and Safari 27.3 have no such protocol, and
//! print with their own defaults (WebDriver's Print Page, 17.3).
//!
//! What the page loads only where it comes near the window is loaded first, as Chrome does, and the answer waits for that, and for the frame that the page has coming. A document has no tags yet, whatever `generateTaggedPDF` says.

const std = @import("std");
const invariant = @import("invariant");
const runtime = @import("runtime");
const page_print = @import("browser").page_print;
const PageSession = @import("../page_session.zig").PageSession;
const Reply = @import("../dispatch.zig").Reply;
const P = @import("../protocol/root.zig").Page;

const Allocator = std.mem.Allocator;
const Range = page_print.Request.Range;
const log = std.log.scoped(.devtools);

pub const Waiting = std.ArrayListUnmanaged(*Wait);

/// A command that waits.
const Wait = struct {
    session: *PageSession,
    reply: Reply(P.printToPDF),
    /// Its ranges and its templates are its own.
    request: page_print.Request,
    arena: std.heap.ArenaAllocator,
    as_stream: bool,
    timer: runtime.TimerId = 0,
    /// How often it looked, and how often in a row the page was at rest.
    looks: u32 = 0,
    quiet: u32 = 0,

    fn end(self: *Wait) void {
        const allocator = self.session.allocator;
        self.arena.deinit();
        allocator.destroy(self);
    }
};

/// Nobody hears an answer any more.
pub fn sessionEnded(session: *PageSession, waiting: *Waiting) void {
    for (waiting.items) |wait| {
        if (timersOf(session)) |timers| _ = timers.clearTimeout(wait.timer);
        wait.reply.drop();
        wait.end();
    }
    waiting.deinit(session.allocator);
}

fn timersOf(session: *PageSession) ?runtime.TimerInterface {
    const browser = session.browser orelse return null;
    return (browser.event_loop orelse return null).timerInterface();
}

pub fn printToPDF(session: *PageSession, params: P.printToPDF.Params, reply: Reply(P.printToPDF)) !void {
    const browser = session.browser orelse return session.fail("Printing is not available");
    const request = try read(session, params);
    const as_stream = (params.transferMode orelse .ReturnAsBase64) == .ReturnAsStream;
    if (page_print.loadAll(browser, session.tab) or page_print.hasFrameComing(browser, session.tab)) wait: {
        const allocator = session.allocator;
        const prints = &session.states.Page.prints;
        try prints.ensureUnusedCapacity(allocator, 1);
        const wait = try allocator.create(Wait);
        wait.* = .{ .session = session, .reply = reply, .request = request, .as_stream = as_stream, .arena = .init(allocator) };
        errdefer wait.end();
        const arena = wait.arena.allocator();
        wait.request.ranges = try arena.dupe(Range, request.ranges);
        if (wait.request.margins_have) |*templates| inline for (.{ &templates.header, &templates.footer }) |template| if (template.*) |text| {
            template.* = try arena.dupe(u8, text);
        };
        if (!arm(wait)) {
            wait.end();
            break :wait;
        }
        prints.appendAssumeCapacity(wait);
        return;
    }
    return answer(session, request, as_stream, reply);
}

fn arm(wait: *Wait) bool {
    const timers = timersOf(wait.session) orelse return false;
    wait.timer = timers.setTimeout(page_print.look_ms, look, wait);
    return wait.timer != 0;
}

fn look(data: ?*anyopaque) void {
    const wait: *Wait = @ptrCast(@alignCast(data.?));
    const session = wait.session;
    wait.looks += 1;
    wait.quiet = if (page_print.isAtRest(session.browser.?, session.tab)) wait.quiet + 1 else 0;
    if (wait.quiet < 2 and wait.looks < page_print.most_wait_ms / page_print.look_ms and arm(wait)) return;
    const prints = &session.states.Page.prints;
    _ = prints.swapRemove(std.mem.indexOfScalar(*Wait, prints.items, wait).?);
    defer wait.end();
    answer(session, wait.request, wait.as_stream, wait.reply) catch |err| switch (err) {
        error.Protocol => wait.reply.fail(@fromBackingInt(session.failure.code), session.failure.message()),
        else => wait.reply.fail(.server_error, @errorName(err)),
    };
}

fn answer(session: *PageSession, request: page_print.Request, as_stream: bool, reply: Reply(P.printToPDF)) !void {
    const allocator = session.allocator;
    const file = page_print.ofTraversable(session.browser.?, session.tab, allocator, request) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NoSheet => return session.fail("Page range exceeds page count"),
        error.NoRoom => return session.failWithCode(.invalid_params, "invalid print parameters: content area is empty"),
        else => {
            log.warn("not printed: {t}", .{err});
            return session.fail("Printing failed");
        },
    };
    defer allocator.free(file);
    if (as_stream) {
        const side = session.side orelse return session.fail("Printing failed");
        const handle = try side.streams.add(side.allocator, session.tab, try side.allocator.dupe(u8, file));
        var buffer: [20]u8 = undefined;
        return reply.ok(.{ .data = "", .stream = std.fmt.bufPrint(&buffer, "{d}", .{handle}) catch |err| invariant.unexpected(err, @src()) });
    }
    const encoder = std.base64.standard.Encoder;
    const text = try allocator.alloc(u8, encoder.calcSize(file.len));
    defer allocator.free(text);
    reply.ok(.{ .data = encoder.encode(text, file) });
}

/// What `params` ask for; its ranges are the session's arena's.
fn read(session: *PageSession, params: P.printToPDF.Params) !page_print.Request {
    var request: page_print.Request = .{ .has_backgrounds = params.printBackground orelse false, .has_outline = params.generateDocumentOutline orelse false, .is_of_page = params.preferCSSPageSize orelse false };
    if (params.scale) |scale| {
        if (!(scale >= 0.1 and scale <= 2)) return session.failWithCode(.invalid_params, "scale is outside of [0.1 - 2] range");
        request.scale = scale;
    }
    if (params.paperWidth) |width| {
        if (!(width > 0)) return session.failWithCode(.invalid_params, "paper width is zero or negative");
        request.width = width;
    }
    if (params.paperHeight) |height| {
        if (!(height > 0)) return session.failWithCode(.invalid_params, "paper height is zero or negative");
        request.height = height;
    }
    inline for (.{ params.marginTop, params.marginRight, params.marginBottom, params.marginLeft }, .{ "top", "right", "bottom", "left" }, 0..) |asked, side, i| if (asked) |own| {
        if (!(own >= 0)) return session.failWithCode(.invalid_params, side ++ " margin is negative");
        request.margins[i] = own;
    };
    if (params.landscape orelse false) std.mem.swap(f64, &request.width, &request.height);
    if (params.displayHeaderFooter orelse false) request.margins_have = .{ .header = params.headerTemplate, .footer = params.footerTemplate };
    // (PDF's own limit, at 72 units to the inch: ISO 32000-2, Annex C.)
    const most = 200;
    if (request.width > most or request.height > most) return session.fail("Printing failed");
    if (!request.hasRoom()) return session.failWithCode(.invalid_params, "invalid print parameters: content area is empty");
    request.ranges = try ranges(session, session.arena orelse return error.OutOfMemory, params.pageRanges orelse "");
    return request;
}

/// `text`, "1-5, 8, 11-13": `-3` begins with the first sheet, and `10-` ends with the last.
fn ranges(session: *PageSession, arena: Allocator, text: []const u8) ![]const Range {
    const wrong = "Page range syntax error";
    var out: std.ArrayList(Range) = .empty;
    var parts = std.mem.splitScalar(u8, text, ',');
    while (parts.next()) |part| {
        const own = std.mem.trim(u8, part, " ");
        if (own.len == 0) continue;
        const dash = std.mem.indexOfScalar(u8, own, '-');
        const first = std.mem.trim(u8, own[0 .. dash orelse own.len], " ");
        const from: u32 = if (first.len == 0) 1 else std.fmt.parseInt(u32, first, 10) catch return session.fail(wrong);
        const to: u32 = if (dash) |at| to: {
            const last = std.mem.trim(u8, own[at + 1 ..], " ");
            if (last.len == 0) break :to std.math.maxInt(u32);
            break :to std.fmt.parseInt(u32, last, 10) catch return session.fail(wrong);
        } else from;
        if (from == 0 or from > to) return session.fail("Page range is invalid (start > end)");
        try out.append(arena, .{ .from = from, .to = to });
    }
    return out.items;
}
