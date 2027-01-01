//! The navigation tools: list_pages, select_page, close_page, new_page,
//! navigate_page - chrome-devtools-mcp's src/tools/pages.ts
//! (chrome-devtools-mcp-v1.13.0), with Puppeteer's page operations as the
//! CDP commands they send: goto is Page.navigate then the load event
//! (Puppeteer's default waitUntil 'load'), reload Page.reload, a new page
//! Target.createTarget(about:blank) then goto, close Target.closeTarget.

const std = @import("std");
const registry = @import("../tools.zig");
const Context = registry.Context;
const Tool = registry.Tool;
const session_mod = @import("../session.zig");
const Session = session_mod.Session;
const Page = session_mod.Page;
const Response = @import("../response.zig").Response;
const client_mod = @import("../client.zig");
const Deadline = client_mod.Deadline;
const wait = @import("../wait.zig");
const url_check = @import("../url_check.zig");

pub const list = [_]Tool{
    .{ .name = "close_page", .page_tool = false, .run = closePage },
    .{ .name = "handle_dialog", .page_tool = true, .before_load = true, .run = handleDialog },
    .{ .name = "list_pages", .page_tool = false, .run = listPages },
    .{ .name = "navigate_page", .page_tool = true, .before_load = true, .run = navigatePage },
    .{ .name = "new_page", .page_tool = false, .run = newPage },
    .{ .name = "resize_page", .page_tool = true, .run = resizePage },
    .{ .name = "select_page", .page_tool = false, .run = selectPage },
};

/// McpContext's CLOSE_PAGE_ERROR.
const close_page_error = "The last open page cannot be closed. It is fine to keep it open.";
/// McpPage's NAVIGATION_TIMEOUT: the pages' default navigation timeout
/// (Page.setDefaultNavigationTimeout).
const default_navigation_timeout_ms: u32 = 10_000;

/// resize_page (src/tools/pages.ts resizePage): the page's window back to
/// its normal state when it is not (Browser.getWindowBounds, then
/// setWindowBounds - twice from fullscreen, "on Ubuntu"; any failure there
/// ignored: "Window APIs are not supported on all platforms"), then
/// Puppeteer's page.resize - Browser.setContentsSize of the page's window
/// (Browser.getWindowForTarget on the page's session); the answer is the
/// pages.
fn resizePage(ctx: *Context, args: std.json.ObjectMap, page: ?*Page, response: *Response) anyerror!void {
    const target = page.?;
    // The schema made both positive integers.
    const width = registry.wholeArg(i64, args, "width") orelse 0;
    const height = registry.wholeArg(i64, args, "height") orelse 0;
    const window_id = windowIdOf(ctx, target) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => null,
    };
    if (window_id) |id| restoreWindow(ctx, target, id) catch |err| if (err == error.OutOfMemory) return err;
    // page.resize: its own windowId(), whose failure is the tool's.
    const id = windowIdOf(ctx, target) catch |err| switch (err) {
        error.OutOfMemory => return err,
        error.ToolFailed => return err,
        else => return ctx.fail("Protocol error (Browser.getWindowForTarget): {t}", .{err}),
    };
    const params = try std.fmt.allocPrint(ctx.arena, "{{\"windowId\":{d},\"width\":{d},\"height\":{d}}}", .{ id, width, height });
    response.include_pages = true;
    // A page in a dialog has its new size once that is answered, as in Chrome,
    // and nobody waits for it here.
    if (target.standsIn() != null) return ctx.session.client.post("Browser.setContentsSize", params, target.session_id);
    var r = try ctx.session.client.call("Browser.setContentsSize", params, target.session_id, session_mod.command_timeout_ms);
    defer r.deinit();
    if (r.errorMessage()) |message| return ctx.fail("Protocol error (Browser.setContentsSize): {s}", .{message});
}

/// Puppeteer's page.windowId(): Browser.getWindowForTarget on the page's
/// session.
fn windowIdOf(ctx: *Context, page: *Page) !i64 {
    var r = try ctx.session.client.call("Browser.getWindowForTarget", "{}", page.session_id, session_mod.command_timeout_ms);
    defer r.deinit();
    if (r.errorMessage()) |message| return ctx.fail("Protocol error (Browser.getWindowForTarget): {s}", .{message});
    const id = (r.result() orelse return error.NoResult).object.get("windowId") orelse return error.NoResult;
    if (id != .integer) return error.NoResult;
    return id.integer;
}

/// resizePage's restore: Browser.getWindowBounds, then setWindowBounds to
/// "normal" - twice for fullscreen - when the window is not normal.
fn restoreWindow(ctx: *Context, page: *Page, window_id: i64) !void {
    const params = try std.fmt.allocPrint(ctx.arena, "{{\"windowId\":{d}}}", .{window_id});
    var r = try ctx.session.client.call("Browser.getWindowBounds", params, "", session_mod.command_timeout_ms);
    defer r.deinit();
    if (r.errorMessage() != null) return error.ProtocolError;
    const bounds = (r.result() orelse return error.ProtocolError).object.get("bounds") orelse return error.ProtocolError;
    const state = session_mod.str(bounds.object.get("windowState"));
    if (std.mem.eql(u8, state, "normal")) return;
    const restore = try std.fmt.allocPrint(ctx.arena, "{{\"windowId\":{d},\"bounds\":{{\"windowState\":\"normal\"}}}}", .{window_id});
    const times: usize = if (std.mem.eql(u8, state, "fullscreen")) 2 else 1;
    for (0..times) |_| {
        if (page.standsIn() != null) {
            try ctx.session.client.post("Browser.setWindowBounds", restore, "");
            continue;
        }
        var s = try ctx.session.client.call("Browser.setWindowBounds", restore, "", session_mod.command_timeout_ms);
        s.deinit();
    }
}

fn listPages(ctx: *Context, args: std.json.ObjectMap, page: ?*Page, response: *Response) anyerror!void {
    _ = .{ args, page };
    try awaitAddresses(ctx.session, ctx.arena);
    response.include_pages = true;
    // src/tools/pages.ts: response.setListThirdPartyDeveloperTools().
    response.list_third_party_tools = true;
}

fn selectPage(ctx: *Context, args: std.json.ObjectMap, page: ?*Page, response: *Response) anyerror!void {
    _ = page;
    const id = registry.wholeArg(i64, args, "pageId") orelse return ctx.fail("Input validation error: Invalid arguments for tool select_page: pageId: Invalid input: expected number, received undefined", .{});
    const target = ctx.session.pageById(id) orelse return ctx.fail("No page found", .{});
    try emulateFocus(ctx, target);
    // Another client may have closed it meanwhile.
    if (target.closed) return ctx.fail("No page found", .{});
    ctx.session.select(target);
    response.include_pages = true;
    // src/tools/pages.ts: response.setListThirdPartyDeveloperTools().
    response.list_third_party_tools = true;
    response.page = target;
    if (registry.boolArg(args, "bringToFront") orelse false) try command(ctx, target, "Page.bringToFront", "{}");
}

fn closePage(ctx: *Context, args: std.json.ObjectMap, page: ?*Page, response: *Response) anyerror!void {
    _ = page;
    const id = registry.wholeArg(i64, args, "pageId") orelse return ctx.fail("Input validation error: Invalid arguments for tool close_page: pageId: Invalid input: expected number, received undefined", .{});
    const target = ctx.session.pageById(id) orelse return ctx.fail("No page found", .{});
    try ctx.use(target);
    if (target.closed) return ctx.fail("No page found", .{});
    if (!ctx.session.staysWithout(target)) {
        try response.line("{s}", .{close_page_error});
    } else {
        target.closing = true;
        defer target.closing = false;
        try @import("performance.zig").pageCloses(ctx.session, target);
        const params = try std.fmt.allocPrint(ctx.arena, "{{\"targetId\":{f}}}", .{std.json.fmt(target.target_id, .{})});
        var r = try ctx.session.client.call("Target.closeTarget", params, "", session_mod.command_timeout_ms);
        defer r.deinit();
        if (r.errorMessage()) |message| return ctx.fail("{s}", .{message});
        ctx.session.pageClosed(target);
    }
    response.include_pages = true;
    // src/tools/pages.ts: response.setListThirdPartyDeveloperTools().
    response.list_third_party_tools = true;
}

/// The session has the browser context `id` under `name` from here on, which its next page of that name is made in. The list is last: what it has is freed with
/// it, and by nothing here (GitHub #1594).
fn keepContext(session: *Session, name: []const u8, id: []const u8) !void {
    const key = try session.allocator.dupe(u8, name);
    errdefer session.allocator.free(key);
    const value = try session.allocator.dupe(u8, id);
    errdefer session.allocator.free(value);
    try session.isolated_contexts.put(session.allocator, key, value);
}

/// Closes a browser context that the session does not keep. Nobody waits for the answer: the browser may be why there is none.
fn closeContext(ctx: *Context, id: []const u8) void {
    const params = std.fmt.allocPrint(ctx.arena, "{{\"browserContextId\":{f}}}", .{std.json.fmt(id, .{})}) catch return;
    ctx.session.client.post("Target.disposeBrowserContext", params, "") catch {};
}

fn newPage(ctx: *Context, args: std.json.ObjectMap, page: ?*Page, response: *Response) anyerror!void {
    _ = page;
    const url = registry.stringArg(args, "url") orelse return ctx.fail("Input validation error: Invalid arguments for tool new_page: url: Invalid input: expected string, received undefined", .{});
    if (try url_check.validate(ctx.arena, url, ctx.url_options)) |message| return ctx.fail("{s}", .{message});
    const background = registry.boolArg(args, "background") orelse false;
    const session = ctx.session;
    var context_id: ?[]const u8 = null;
    var context_name: ?[]const u8 = null;
    // The context that this call makes, until the session has it: closed again where a step before that fails.
    var made: ?[]const u8 = null;
    var makes = false;
    defer if (makes) {
        session.makes_context = false;
    };
    errdefer if (made) |id| closeContext(ctx, id);
    if (registry.stringArg(args, "isolatedContext")) |name| {
        context_name = name;
        while (session.makes_context) try session.pause(std.math.maxInt(u64));
        if (session.isolated_contexts.get(name)) |existing| {
            context_id = existing;
        } else {
            session.makes_context = true;
            makes = true;
            var created = try session.client.call("Target.createBrowserContext", "{}", "", session_mod.command_timeout_ms);
            defer created.deinit();
            if (created.errorMessage()) |message| return ctx.fail("Protocol error (Target.createBrowserContext): {s}", .{message});
            made = try ctx.arena.dupe(u8, session_mod.str(created.result().?.object.get("browserContextId")));
            context_id = made;
            session.saveDownloads(made) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => return ctx.fail("The downloads of the isolated context \"{s}\" could not be set: {t}", .{ name, err }),
            };
        }
    }
    var params: std.Io.Writer.Allocating = .init(ctx.arena);
    try params.writer.writeAll("{\"url\":\"about:blank\"");
    if (context_id) |id| try params.writer.print(",\"browserContextId\":{f}", .{std.json.fmt(id, .{})});
    if (background) try params.writer.writeAll(",\"background\":true");
    try params.writer.writeAll("}");
    var created = try session.client.call("Target.createTarget", params.written(), "", session_mod.command_timeout_ms);
    defer created.deinit();
    if (created.errorMessage()) |message| return ctx.fail("Protocol error (Target.createTarget): {s}", .{message});
    if (made) |id| {
        try keepContext(session, context_name.?, id);
        made = null;
        makes = false;
        session.makes_context = false;
    }
    const target_id = session_mod.str(created.result().?.object.get("targetId"));
    // The auto-attach announces it (Puppeteer waits for the page's target).
    const Waiter = struct {
        session: *Session,
        target_id: []const u8,
        fn found(self: @This()) bool {
            return self.session.pageByTarget(self.target_id) != null;
        }
    };
    if (!try session.waitUntil(session_mod.command_timeout_ms, Waiter{ .session = session, .target_id = target_id }, Waiter.found)) return ctx.fail("Timed out waiting for the new page", .{});
    try session.initPages();
    const new = session.pageByTarget(target_id) orelse return error.PageClosed;
    try ctx.use(new);
    if (new.closed) return error.PageClosed;
    if (context_name) |name| new.isolated_context = try session.allocator.dupe(u8, name);
    try emulateFocus(ctx, new);
    const previous = if (session.selected) |selected| selected.id else null;
    session.select(new);
    session.snapshot();
    response.page = new;
    const timeout = registry.timeoutArg(args);
    const Goto = struct {
        page: *Page,
        url: []const u8,
        timeout: ?u32,
        pub fn run(self: @This(), c: *Context) !void {
            try goto(c, self.page, self.url, self.timeout orelse default_navigation_timeout_ms);
        }
    };
    _ = wait.afterAction(ctx, new, .{ .timeout = timeout }, Goto{ .page = new, .url = url, .timeout = timeout }) catch |err| {
        if (err != error.ToolFailed and err != error.DialogOpen) return err;
        // A load that its own dialog holds up stays, for handle_dialog (the
        // pages are listed); otherwise the previous selection comes back and
        // the new tab is closed.
        if (new.dialog != null) {
            response.include_pages = true;
            return if (err == error.DialogOpen) ctx.fail("{s}", .{(try new.dialogText(ctx.arena)).?}) else err;
        }
        // Of another page on the same thread, which has to be answered first: that thread makes no page before that.
        const holds = if (new.standsIn()) |by| try std.fmt.allocPrint(ctx.arena, "{s} Call handle_dialog with pageId {d} to handle it, and then new_page again.", .{ (try new.dialogText(ctx.arena)).?, by.id }) else null;
        // Unless another client has selected one meanwhile.
        if (session.selected == new) if (previous) |id| if (session.pageById(id)) |p| session.select(p);
        if (session.staysWithout(new)) {
            new.closing = true;
            defer new.closing = false;
            const close_params = try std.fmt.allocPrint(ctx.arena, "{{\"targetId\":{f}}}", .{std.json.fmt(new.target_id, .{})});
            if (session.client.call("Target.closeTarget", close_params, "", session_mod.command_timeout_ms)) |r| {
                var closed = r;
                closed.deinit();
                session.pageClosed(new);
            } else |_| {}
        }
        if (holds) |words| return ctx.fail("{s}", .{words});
        // It is answered by now.
        if (err == error.DialogOpen) return ctx.fail("A dialog was open: call new_page again.", .{});
        return err;
    };
    response.include_pages = true;
    // src/tools/pages.ts: response.setListThirdPartyDeveloperTools().
    response.list_third_party_tools = true;
}

/// handle_dialog: Dialog.accept(promptText) / dismiss() - awaited; an
/// answer that fails (the dialog already closed) is not an error.
fn handleDialog(ctx: *Context, args: std.json.ObjectMap, page: ?*Page, response: *Response) anyerror!void {
    const target = page.?;
    const action = registry.stringArg(args, "action") orelse return ctx.fail("Input validation error: Invalid arguments for tool handle_dialog: action: Invalid option: expected one of \"accept\"|\"dismiss\"", .{});
    if (target.dialog == null) return ctx.fail("No open dialog found", .{});
    const which = target.dialogs;
    const accept = std.mem.eql(u8, action, "accept");
    var params: std.Io.Writer.Allocating = .init(ctx.arena);
    try params.writer.print("{{\"accept\":{}", .{accept});
    if (accept) if (registry.stringArg(args, "promptText")) |text| try params.writer.print(",\"promptText\":{f}", .{std.json.fmt(text, .{})});
    try params.writer.writeAll("}");
    if (ctx.session.client.call("Page.handleJavaScriptDialog", params.written(), target.session_id, session_mod.command_timeout_ms)) |r| {
        var answered = r;
        answered.deinit();
    } else |err| if (err == error.OutOfMemory) return err;
    try response.line("Successfully {s} the dialog", .{if (accept) "accepted" else "dismissed"});
    // The page may have opened its next one.
    if (target.dialogs == which) target.clearDialog(ctx.session.allocator);
    response.include_pages = true;
}

/// McpPage.init({emulateFocus: true}): focused-page emulation, asked once
/// per page; a failure is retried by the next page tool. So is a page that
/// stands in a dialog, which would answer once that is gone, and one that has
/// not come yet (`awaitStart`).
pub fn emulateFocus(ctx: *Context, page: *Page) !void {
    if (page.focus_emulated or page.standsIn() != null or try starts(ctx.session, page)) return;
    page.focus_emulated = true;
    var r = ctx.session.client.call("Emulation.setFocusEmulationEnabled", "{\"enabled\":true}", page.session_id, session_mod.command_timeout_ms) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            page.focus_emulated = false;
            return;
        },
    };
    defer r.deinit();
    if (r.errorMessage() != null) page.focus_emulated = false;
}

/// navigate_page (src/tools/pages.ts navigatePage). On a page whose load
/// never completes it replies after about TWICE its timeout, as the
/// reference does: goto rejects at the timeout (one deadline, `goto`), and
/// then WaitForHelper.waitForEventsAfterAction waits again, up to the same
/// timeout, for the navigation it saw start - a timer it starts after the
/// action (wait.zig afterAction) - and then for a stable DOM. new_page has
/// no second wait: goto's rejection ends its action, so it replies after
/// the timeout. Measured against chrome-devtools-mcp 1.13.0 and Chrome for
/// Testing 157 with a 3000 ms timeout (GH #120; tmp/probes/cdp2/probe120.mjs):
/// navigate_page 6105-6114 ms (9005-9010 ms when the stable-DOM evaluation
/// itself times out), new_page 3048-3539 ms.
fn navigatePage(ctx: *Context, args: std.json.ObjectMap, page: ?*Page, response: *Response) anyerror!void {
    const target = page.?;
    const url = registry.stringArg(args, "url");
    var kind = registry.stringArg(args, "type");
    if (kind == null and url == null) return ctx.fail("Either URL or a type is required.", .{});
    if (kind == null) kind = "url";
    if (url) |u| if (try url_check.validate(ctx.arena, u, ctx.url_options)) |message| return ctx.fail("{s}", .{message});
    const timeout = registry.timeoutArg(args);
    var init_script_id: ?[]const u8 = null;
    if (registry.stringArg(args, "initScript")) |source| {
        const params = try std.fmt.allocPrint(ctx.arena, "{{\"source\":{f}}}", .{std.json.fmt(source, .{})});
        var r = try ctx.session.client.call("Page.addScriptToEvaluateOnNewDocument", params, target.session_id, session_mod.command_timeout_ms);
        defer r.deinit();
        if (r.errorMessage()) |message| return ctx.fail("Protocol error (Page.addScriptToEvaluateOnNewDocument): {s}", .{message});
        if (r.result()) |result| init_script_id = try ctx.arena.dupe(u8, session_mod.str(result.object.get("identifier")));
    }
    defer if (init_script_id) |id| {
        const params = std.fmt.allocPrint(ctx.arena, "{{\"identifier\":{f}}}", .{std.json.fmt(id, .{})}) catch null;
        if (params) |p| {
            if (ctx.session.client.call("Page.removeScriptToEvaluateOnNewDocument", p, target.session_id, session_mod.command_timeout_ms)) |r| {
                var owned = r;
                owned.deinit();
            } else |_| {}
        }
    };
    const action = registry.stringArg(args, "handleBeforeUnload") orelse "accept";
    const Navigate = struct {
        page: *Page,
        kind: []const u8,
        url: ?[]const u8,
        timeout: ?u32,
        ignore_cache: bool,
        response: *Response,

        pub fn run(self: @This(), c: *Context) !void {
            const t = self.timeout orelse session_mod.Emulation.defaultNavigationTimeoutMs(self.page.emulation.network_conditions, self.page.emulation.cpu_throttling_rate);
            if (std.mem.eql(u8, self.kind, "url")) {
                const to = self.url orelse return c.fail("A URL is required for navigation of type=url.", .{});
                if (goto(c, self.page, to, t)) {
                    try self.response.line("Successfully navigated to {s}.", .{to});
                } else |err| {
                    if (err != error.ToolFailed) return err;
                    try self.response.line("Unable to navigate in the selected page: {s}.", .{c.failure.?});
                    c.failure = null;
                }
            } else if (std.mem.eql(u8, self.kind, "reload")) {
                if (reload(c, self.page, self.ignore_cache, t)) {
                    try self.response.line("Successfully reloaded the page.", .{});
                } else |err| {
                    if (err != error.ToolFailed) return err;
                    try self.response.line("Unable to reload the selected page: {s}.", .{c.failure.?});
                    c.failure = null;
                }
            } else {
                const back = std.mem.eql(u8, self.kind, "back");
                if (history(c, self.page, back, t)) {
                    try self.response.line("Successfully navigated {s} to {s}.", .{ if (back) "back" else "forward", self.page.url });
                } else |err| {
                    if (err != error.ToolFailed) return err;
                    try self.response.line("Unable to navigate {s} in the selected page: {s}.", .{ if (back) "back" else "forward", c.failure.? });
                    c.failure = null;
                }
            }
        }
    };
    const result = try wait.afterAction(ctx, target, .{ .timeout = timeout, .dialog_action = .{ .beforeunload = action } }, Navigate{
        .page = target,
        .kind = kind.?,
        .url = url,
        .timeout = timeout,
        .ignore_cache = registry.boolArg(args, "ignoreCache") orelse false,
        .response = response,
    });
    // (One that is open now is another one: that which the wait answered was never the page's, `Session.event`.)
    if (result.dialog_handled) try response.line("{s} a beforeunload dialog.", .{if (std.mem.eql(u8, action, "dismiss")) "Dismissed" else "Accepted"});
    response.include_pages = true;
    // src/tools/pages.ts: response.setListThirdPartyDeveloperTools().
    response.list_third_party_tools = true;
}

/// A command on `page`'s session; its error fails the tool.
fn command(ctx: *Context, page: *Page, method: []const u8, params: []const u8) !void {
    var r = try ctx.session.client.call(method, params, page.session_id, session_mod.command_timeout_ms);
    defer r.deinit();
    if (r.errorMessage()) |message| return ctx.fail("Protocol error ({s}): {s}", .{ method, message });
}

/// Puppeteer's page.goto(url, {timeout}): Page.navigate, then the load
/// event, under ONE deadline started before Page.navigate (its
/// LifecycleWatcher's timeout, which the navigation's answer and the load
/// race): past it, "Navigation timeout of <timeout> ms exceeded"; a
/// navigation error is "<errorText> at <url>".
pub fn goto(ctx: *Context, page: *Page, url: []const u8, timeout: u32) !void {
    // Puppeteer's Frame.goto, first: `if (!this.page()._isUrlAllowed(url))
    // throw new Error(`Navigation to ${url} is blocked by blocklist/allowlist
    // rules`)` (out/Default/gen/src/third_party/index.js:68681,
    // TargetManager.isUrlAllowed; --blockedUrlPattern / --allowedUrlPattern).
    if (!try ctx.session.url_policy.isUrlAllowed(ctx.arena, url)) return ctx.fail("Navigation to {s} is blocked by blocklist/allowlist rules", .{url});
    const deadline = Deadline.after(timeout);
    const never_came = neverCame(page);
    const params = try std.fmt.allocPrint(ctx.arena, "{{\"url\":{f}}}", .{std.json.fmt(url, .{})});
    var r = ctx.session.client.call("Page.navigate", params, page.session_id, deadline.leftMs()) catch |err| switch (err) {
        error.Timeout => return navigationTimeout(ctx, timeout),
        else => return err,
    };
    defer r.deinit();
    if (r.errorMessage()) |message| return ctx.fail("Protocol error (Page.navigate): {s}", .{message});
    const result = r.result().?.object;
    const error_text = session_mod.str(result.get("errorText"));
    if (error_text.len != 0) return ctx.fail("{s} at {s}", .{ error_text, url });
    // A same-document navigation (no loaderId) has no load to wait for.
    const loader_id = result.get("loaderId") orelse return;
    expectDocument(page, session_mod.str(loader_id));
    try waitForNext(ctx, page, never_came, deadline, timeout);
}

/// Page.navigate was answered: from now on the page's newest document is the one
/// of `loader_id`, or one that comes after it. The answer comes when that document
/// is ready to be shown (domains/page.zig `navigate`), so what was shown and what
/// loaded until then was the page before, which goes on loading while the new one
/// is on its way (GitHub #831).
pub fn expectDocument(page: *Page, loader_id: []const u8) void {
    if (page.loader_id) |shown| if (std.mem.eql(u8, shown, loader_id)) return;
    page.new_document = .none;
}

/// Puppeteer's page.reload: waitForNavigation({timeout}) beside
/// Page.reload (Promise.all) - one deadline over both.
fn reload(ctx: *Context, page: *Page, ignore_cache: bool, timeout: u32) !void {
    const deadline = Deadline.after(timeout);
    const never_came = neverCame(page);
    page.new_document = .none;
    const params = if (ignore_cache) "{\"ignoreCache\":true}" else "{}";
    var r = ctx.session.client.call("Page.reload", params, page.session_id, deadline.leftMs()) catch |err| switch (err) {
        error.Timeout => return navigationTimeout(ctx, timeout),
        else => return err,
    };
    defer r.deinit();
    if (r.errorMessage()) |message| return ctx.fail("Protocol error (Page.reload): {s}", .{message});
    try waitForNext(ctx, page, never_came, deadline, timeout);
}

/// Puppeteer's goBack/goForward: Page.getNavigationHistory, then
/// Page.navigateToHistoryEntry and its navigation (waitForNavigation: the
/// load of a new document, or a same-document navigation) under one
/// deadline (Promise.all of the two). The time begins with the step, as
/// there: a client that hears that it is over knows that the step was
/// asked for, and the page may still take it (GitHub #2348).
fn history(ctx: *Context, page: *Page, back: bool, timeout: u32) !void {
    var h = try ctx.session.client.call("Page.getNavigationHistory", "{}", page.session_id, session_mod.command_timeout_ms);
    defer h.deinit();
    if (h.errorMessage()) |message| return ctx.fail("Protocol error (Page.getNavigationHistory): {s}", .{message});
    const result = h.result().?.object;
    const index: i64 = result.get("currentIndex").?.integer;
    const entries = result.get("entries").?.array.items;
    const next = if (back) index - 1 else index + 1;
    if (next < 0 or next >= entries.len) return ctx.fail("History entry to navigate to not found.", .{});
    const entry_id = entries[@intCast(next)].object.get("id").?.integer;
    page.same_document_navigated = false;
    page.new_document = .none;
    const params = try std.fmt.allocPrint(ctx.arena, "{{\"entryId\":{d}}}", .{entry_id});
    const deadline = Deadline.after(timeout);
    var r = ctx.session.client.call("Page.navigateToHistoryEntry", params, page.session_id, deadline.leftMs()) catch |err| switch (err) {
        error.Timeout => return navigationTimeout(ctx, timeout),
        else => return err,
    };
    defer r.deinit();
    if (r.errorMessage()) |message| return ctx.fail("Protocol error (Page.navigateToHistoryEntry): {s}", .{message});
    try waitForNavigation(ctx, page, deadline, timeout);
}

/// LifecycleWatcher's timeout error.
fn navigationTimeout(ctx: *Context, timeout: u32) error{ToolFailed} {
    return ctx.fail("Navigation timeout of {d} ms exceeded", .{timeout});
}

/// Puppeteer's waitForNavigation (LifecycleWatcher, waitUntil "load"): a
/// same-document navigation of the main frame, a new document that has
/// reached "load", or a page that the back/forward cache shows again
/// (Page.new_document).
fn waitForNavigation(ctx: *Context, page: *Page, deadline: Deadline, timeout: u32) !void {
    const Navigated = struct {
        page: *Page,
        fn done(self: @This()) bool {
            return self.page.same_document_navigated or self.page.new_document == .loaded or self.page.closed or self.page.crashed or self.page.standsIn() != null;
        }
    };
    if (!try ctx.session.waitUntil(deadline.leftMs(), Navigated{ .page = page }, Navigated.done)) return navigationTimeout(ctx, timeout);
    if (page.crashed) return error.PageCrashed;
}

/// Whether `page`, which was there before this client, loads still (Page.start).
fn starts(session: *Session, page: *Page) !bool {
    // Another client's tool asks: its answer is this one's too.
    while (page.start == .asked) try session.pause(std.math.maxInt(u64));
    if (page.start == .unknown) {
        page.start = .asked;
        defer if (page.start == .asked) {
            page.start = .over;
        };
        var answer = session.client.call(tell_loaded, "{}", page.session_id, session_mod.command_timeout_ms) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            // It has gone, or it is busy: the tool finds out.
            else => false,
        };
        defer answer.deinit();
        const result = answer.result() orelse return false;
        if (result.object.get("loading")) |loading| if (page.start == .asked and loading == .bool and loading.bool) {
            page.start = .loads;
        };
    }
    return page.start == .loads;
}

const tell_loaded = @import("../../domains/document_watch.zig").tell_loaded;

/// A client's first tools may come while the page of the command line is on its way, and it
/// stands in the empty document that every tab begins with: a tool waits for the page then, as
/// `navigate_page` waits for the one that it goes to, for `limit_ms` or for as long as that waits.
/// Null: the tool goes on. Else what it says instead, the page not having come (GitHub #2067).
pub fn awaitStart(session: *Session, arena: std.mem.Allocator, page: *Page, limit_ms: ?u32) !?[]const u8 {
    if (!try starts(session, page)) return null;
    const limit = limit_ms orelse session_mod.Emulation.defaultNavigationTimeoutMs(page.emulation.network_conditions, page.emulation.cpu_throttling_rate);
    const Started = struct {
        page: *Page,
        fn done(self: @This()) bool {
            // A dialog of its script's is the tool's to speak of.
            return self.page.start != .loads or self.page.closed or self.page.crashed or self.page.standsIn() != null;
        }
    };
    if (try session.waitUntil(limit, Started{ .page = page }, Started.done)) return null;
    if (isBlank(page)) return try std.fmt.allocPrint(arena, "The page that the browser was started with has not come after {d} ms. navigate_page goes to another one.", .{limit});
    // It is there, and loads for longer: the tool has what there is.
    page.start = .over;
    return null;
}

/// The addresses of the pages that are on their way as this client comes, for a list of them.
pub fn awaitAddresses(session: *Session, arena: std.mem.Allocator) !void {
    const deadline: Deadline = .after(session_mod.Emulation.defaultNavigationTimeoutMs(null, 1));
    const Named = struct {
        page: *Page,
        fn done(self: @This()) bool {
            return self.page.start != .loads or self.page.closed or self.page.crashed or !isBlank(self.page);
        }
    };
    for (try session.livePages(arena)) |page| {
        if (isBlank(page) and try starts(session, page)) _ = try session.waitUntil(deadline.leftMs(), Named{ .page = page }, Named.done);
    }
}

/// It stands in the document that every tab begins with, or in one like it.
fn isBlank(page: *const Page) bool {
    return page.url.len == 0 or std.mem.eql(u8, page.url, "about:blank");
}

/// Whether nothing has come yet to `page`, which was on its way when this client came, for
/// `waitForNext` behind the navigation that ends that.
pub fn neverCame(page: *const Page) bool {
    return page.start == .loads and isBlank(page);
}

/// The load of the page that Page.navigate or Page.reload has gone to. Behind a page that never came
/// (`neverCame`) what the session enables is answered with this one, too late for its events
/// (held_commands.zig): the browser is asked instead.
pub fn waitForNext(ctx: *Context, page: *Page, never_came: bool, deadline: Deadline, timeout: u32) !void {
    if (page.start == .loads) page.start = .over;
    if (!never_came) return waitForLoad(ctx, page, deadline, timeout);
    page.start = .unknown;
    const Over = struct {
        page: *Page,
        fn done(self: @This()) bool {
            return self.page.start != .loads or self.page.closed or self.page.crashed or self.page.standsIn() != null;
        }
    };
    if (try starts(ctx.session, page)) if (!try ctx.session.waitUntil(deadline.leftMs(), Over{ .page = page }, Over.done)) return navigationTimeout(ctx, timeout);
    if (page.crashed) return error.PageCrashed;
    // Who looks for the navigation of this tool (wait.zig) has not heard of it either.
    if (page.watch) |watch| {
        watch.navigation_started = true;
        watch.loaded_new_document = true;
        watch.navigation_finished = true;
    }
}

/// The load of a new document (Page.new_document, which the caller set back), by
/// `deadline` (the navigation's: `timeout` names it).
pub fn waitForLoad(ctx: *Context, page: *Page, deadline: Deadline, timeout: u32) !void {
    const Loaded = struct {
        page: *Page,
        fn done(self: @This()) bool {
            // A page that opens a dialog before it has loaded loads no
            // further until that is answered, by who waits here: the answer
            // names it (GitHub #1848). Puppeteer's LifecycleWatcher waits its
            // time out.
            return self.page.new_document == .loaded or self.page.closed or self.page.crashed or self.page.standsIn() != null;
        }
    };
    if (!try ctx.session.waitUntil(deadline.leftMs(), Loaded{ .page = page }, Loaded.done)) return navigationTimeout(ctx, timeout);
    if (page.crashed) return error.PageCrashed;
}
