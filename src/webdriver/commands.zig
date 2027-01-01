//! WebDriver Command Handlers
//!
//! Maps WebDriver HTTP endpoints to browser actions.

const std = @import("std");
const Allocator = std.mem.Allocator;
const platform = @import("platform");
const capabilities = @import("capabilities.zig");
const protocol = @import("webdriver_wire").protocol;
const Session = @import("session.zig").Session;
const Command = @import("webdriver_wire").Command;
const SessionManager = @import("session.zig").SessionManager;
const SessionError = @import("session.zig").Error;

/// Command result
pub const CommandResult = struct {
    status: std.http.Status,
    body: []const u8,
};

/// Command handler context
pub const CommandContext = struct {
    allocator: Allocator,
    sessions: *SessionManager,
    method: std.http.Method,
    path: []const u8,
    body: []const u8,
};

/// Route a WebDriver command to its handler
pub fn handleCommand(ctx: CommandContext) !CommandResult {
    // Parse path components (use fixed-size buffer)
    var parts_buf: [16][]const u8 = undefined;
    var parts_count: usize = 0;

    var path_iter = std.mem.splitScalar(u8, ctx.path, '/');
    while (path_iter.next()) |part| {
        if (part.len > 0 and parts_count < parts_buf.len) {
            parts_buf[parts_count] = part;
            parts_count += 1;
        }
    }

    const parts = parts_buf[0..parts_count];

    // Route based on path
    if (parts.len == 0) {
        return errorResponse(ctx.allocator, .unknown_command, "Empty path");
    }

    // GET /status
    if (parts.len == 1 and std.mem.eql(u8, parts[0], "status")) {
        if (ctx.method == .GET) {
            return handleStatus(ctx.allocator);
        }
        return errorResponse(ctx.allocator, .unknown_method, "Method not allowed");
    }

    // POST /session - New session
    if (parts.len == 1 and std.mem.eql(u8, parts[0], "session")) {
        if (ctx.method == .POST) {
            return handleNewSession(ctx);
        }
        return errorResponse(ctx.allocator, .unknown_method, "Method not allowed");
    }

    // /session/{sessionId}/...
    if (parts.len >= 2 and std.mem.eql(u8, parts[0], "session")) {
        const session_id = parts[1];
        // The session is there until this command is done, and the command has its turn after those
        // that came before it.
        const session = ctx.sessions.hold(session_id) orelse {
            return errorResponse(ctx.allocator, .invalid_session_id, "Session not found");
        };
        defer ctx.sessions.letGo(session);
        session.beginTurn();
        defer session.endTurn();
        if (session.is_over) return errorResponse(ctx.allocator, .invalid_session_id, "Session not found");

        // DELETE /session/{sessionId} - Delete session
        if (parts.len == 2 and ctx.method == .DELETE) {
            ctx.sessions.endSession(session);
            return .{ .status = .ok, .body = try protocol.Response.successNull(ctx.allocator) };
        }

        // /session/{sessionId}/alert/... - the user prompt commands (W3C
        // WebDriver 16.3-16.6), which work on an open prompt.
        if (parts.len == 4 and std.mem.eql(u8, parts[2], "alert")) {
            return handleAlert(ctx, session, parts[3]);
        }

        // Every other session command first "handles any user prompts" (W3C
        // WebDriver 16.2): an open prompt is dismissed and the command fails
        // with "unexpected alert open" (the default unhandled prompt
        // behaviour, "dismiss and notify"). Not those that ask no page: the
        // timeouts, Get Window Handle and Handles, Switch To Window and Global
        // Privacy Control's two.
        const asks_a_page = !(parts.len == 3 and (std.mem.eql(u8, parts[2], "timeouts") or std.mem.eql(u8, parts[2], "privacy"))) and
            !(parts.len == 3 and std.mem.eql(u8, parts[2], "window") and ctx.method != .DELETE) and
            !(parts.len == 4 and std.mem.eql(u8, parts[2], "window") and std.mem.eql(u8, parts[3], "handles"));
        if (asks_a_page) {
            session.handleUserPrompts() catch |err| return refusal(ctx.allocator, session, err);
        }

        // /session/{sessionId}/url
        if (parts.len == 3 and std.mem.eql(u8, parts[2], "url")) {
            if (ctx.method == .POST) {
                return handleNavigate(ctx, session);
            }
            if (ctx.method == .GET) {
                return handleGetUrl(ctx.allocator, session);
            }
            return errorResponse(ctx.allocator, .unknown_method, "Method not allowed");
        }

        // GET /session/{sessionId}/title
        if (parts.len == 3 and std.mem.eql(u8, parts[2], "title") and ctx.method == .GET) {
            return handleRemote(ctx, session, .get_title, "");
        }

        // POST /session/{sessionId}/back, /forward, /refresh (W3C WebDriver
        // 10.3-10.5)
        if (parts.len == 3 and ctx.method == .POST) {
            if (std.mem.eql(u8, parts[2], "back")) return handleHistory(ctx.allocator, session, .back);
            if (std.mem.eql(u8, parts[2], "forward")) return handleHistory(ctx.allocator, session, .forward);
            if (std.mem.eql(u8, parts[2], "refresh")) return handleHistory(ctx.allocator, session, .refresh);
        }

        // /session/{sessionId}/window (W3C WebDriver 11.1-11.5)
        if (parts.len >= 3 and std.mem.eql(u8, parts[2], "window")) {
            if (parts.len == 3) switch (ctx.method) {
                .GET => return handleGetWindowHandle(ctx.allocator, session),
                .POST => return handleSwitchToWindow(ctx, session),
                .DELETE => return handleCloseWindow(ctx, session),
                else => return errorResponse(ctx.allocator, .unknown_method, "Method not allowed"),
            };
            if (parts.len == 4 and std.mem.eql(u8, parts[3], "handles") and ctx.method == .GET) return handleGetWindowHandles(ctx.allocator, session);
            if (parts.len == 4 and std.mem.eql(u8, parts[3], "new") and ctx.method == .POST) return handleNewWindow(ctx, session);
        }

        // /session/{sessionId}/timeouts
        if (parts.len == 3 and std.mem.eql(u8, parts[2], "timeouts")) {
            if (ctx.method == .GET) {
                return handleGetTimeouts(ctx.allocator, session);
            }
            if (ctx.method == .POST) {
                return handleSetTimeouts(ctx, session);
            }
            return errorResponse(ctx.allocator, .unknown_method, "Method not allowed");
        }

        // /session/{sessionId}/privacy - Global Privacy Control's extension commands (8).
        if (parts.len == 3 and std.mem.eql(u8, parts[2], "privacy")) return switch (ctx.method) {
            .GET => privacyAnswer(ctx.allocator, session, session.globalPrivacyControl(null)),
            .POST => handleSetPrivacyControl(ctx, session),
            else => errorResponse(ctx.allocator, .unknown_method, "Method not allowed"),
        };

        // /session/{sessionId}/webauthn/authenticator... - the WebAuthn
        // WebDriver extension commands (WebAuthn 11.3-11.10).
        if (parts.len >= 4 and std.mem.eql(u8, parts[2], "webauthn") and std.mem.eql(u8, parts[3], "authenticator")) {
            return handleWebAuthn(ctx, session, parts[4..]);
        }

        // The commands the remote end runs on the Browser's thread
        // (remote_end.zig): their URI templates.
        if (routeRemote(ctx.method, parts[2..])) |route| {
            // The variables of a URL are percent-encoded: a cookie's name, an attribute's.
            var arena_state: std.heap.ArenaAllocator = .init(ctx.allocator);
            defer arena_state.deinit();
            const arena = arena_state.allocator();
            return handleRemoteWith(ctx, session, route.command, std.Uri.percentDecodeInPlace(try arena.dupe(u8, route.id)), std.Uri.percentDecodeInPlace(try arena.dupe(u8, route.id2)));
        }

        return errorResponse(ctx.allocator, .unknown_command, "Unknown session command");
    }

    return errorResponse(ctx.allocator, .unknown_command, "Unknown command");
}

/// WebAuthn 11.3-11.10's URI templates under
/// /session/{session id}/webauthn/authenticator:
///   POST   (none)                                  Add Virtual Authenticator
///   DELETE {authenticatorId}                       Remove Virtual Authenticator
///   POST   {authenticatorId}/credential            Add Credential
///   GET    {authenticatorId}/credentials           Get Credentials
///   DELETE {authenticatorId}/credentials/{credentialId}  Remove Credential
///   DELETE {authenticatorId}/credentials           Remove All Credentials
///   POST   {authenticatorId}/uv                    Set User Verified
///   POST   {authenticatorId}/credentials/{credentialId}/props  Set Credential Properties
fn handleWebAuthn(ctx: CommandContext, session: *Session, rest: []const []const u8) !CommandResult {
    const route = routeWebAuthn(ctx.method, rest) orelse return errorResponse(ctx.allocator, .unknown_command, "Unknown WebAuthn command");
    const which = route.command;
    const authenticator_id = route.authenticator_id;
    const credential_id = route.credential_id;
    return handleRemoteWith(ctx, session, switch (which) {
        inline else => |tag| @field(Command, @tagName(tag)),
    }, authenticator_id, credential_id);
}

const WebAuthnRoute = struct {
    command: WebAuthnCommand,
    authenticator_id: []const u8 = "",
    credential_id: []const u8 = "",
};

/// The WebAuthn command a method and the path after
/// /session/{id}/webauthn/authenticator name, with its URI variables.
fn routeWebAuthn(method: std.http.Method, rest: []const []const u8) ?WebAuthnRoute {
    switch (rest.len) {
        0 => if (method == .POST) return .{ .command = .add_virtual_authenticator },
        1 => if (method == .DELETE) return .{ .command = .remove_virtual_authenticator, .authenticator_id = rest[0] },
        2 => {
            const id = rest[0];
            if (std.mem.eql(u8, rest[1], "credential") and method == .POST) return .{ .command = .add_credential, .authenticator_id = id };
            if (std.mem.eql(u8, rest[1], "credentials") and method == .GET) return .{ .command = .get_credentials, .authenticator_id = id };
            if (std.mem.eql(u8, rest[1], "credentials") and method == .DELETE) return .{ .command = .remove_all_credentials, .authenticator_id = id };
            if (std.mem.eql(u8, rest[1], "uv") and method == .POST) return .{ .command = .set_user_verified, .authenticator_id = id };
        },
        3 => if (std.mem.eql(u8, rest[1], "credentials") and method == .DELETE) {
            return .{ .command = .remove_credential, .authenticator_id = rest[0], .credential_id = rest[2] };
        },
        4 => if (std.mem.eql(u8, rest[1], "credentials") and std.mem.eql(u8, rest[3], "props") and method == .POST) {
            return .{ .command = .set_credential_properties, .authenticator_id = rest[0], .credential_id = rest[2] };
        },
        else => {},
    }
    return null;
}

test "the WebAuthn extension commands' URI templates route (WebAuthn 11.3-11.10)" {
    const Case = struct { method: std.http.Method, rest: []const []const u8, command: ?WebAuthnCommand, auth: []const u8 = "", cred: []const u8 = "" };
    const cases = [_]Case{
        .{ .method = .POST, .rest = &.{}, .command = .add_virtual_authenticator },
        .{ .method = .GET, .rest = &.{}, .command = null },
        .{ .method = .DELETE, .rest = &.{"a1"}, .command = .remove_virtual_authenticator, .auth = "a1" },
        .{ .method = .POST, .rest = &.{ "a1", "credential" }, .command = .add_credential, .auth = "a1" },
        .{ .method = .GET, .rest = &.{ "a1", "credentials" }, .command = .get_credentials, .auth = "a1" },
        .{ .method = .DELETE, .rest = &.{ "a1", "credentials" }, .command = .remove_all_credentials, .auth = "a1" },
        .{ .method = .DELETE, .rest = &.{ "a1", "credentials", "AQID" }, .command = .remove_credential, .auth = "a1", .cred = "AQID" },
        .{ .method = .POST, .rest = &.{ "a1", "uv" }, .command = .set_user_verified, .auth = "a1" },
        .{ .method = .POST, .rest = &.{ "a1", "credentials", "AQID", "props" }, .command = .set_credential_properties, .auth = "a1", .cred = "AQID" },
        .{ .method = .POST, .rest = &.{ "a1", "credentials", "AQID", "other" }, .command = null },
    };
    for (cases) |case| {
        const route = routeWebAuthn(case.method, case.rest);
        if (case.command) |want| {
            try std.testing.expectEqual(want, route.?.command);
            try std.testing.expectEqualStrings(case.auth, route.?.authenticator_id);
            try std.testing.expectEqualStrings(case.cred, route.?.credential_id);
        } else try std.testing.expect(route == null);
    }
}

/// GET /status
fn handleStatus(allocator: Allocator) !CommandResult {
    const status = .{
        .ready = true,
        .message = "Crane WebDriver ready",
    };
    return .{
        .status = .ok,
        .body = try protocol.Response.success(allocator, status),
    };
}

/// POST /session (8.2)
fn handleNewSession(ctx: CommandContext) !CommandResult {
    var arena_state: std.heap.ArenaAllocator = .init(ctx.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // (A client may ask for a version: the browser's, which this knows once it has started one. They are made together, and are one.)
    var version: [64]u8 = undefined;
    var itself: capabilities.Itself = .{ .version = ctx.sessions.browserVersion(&version), .platform = platformName() };
    const matched = switch (try capabilities.process(arena, ctx.body, itself)) {
        .matched => |its| its,
        .not_matched => |why| return errorResponse(ctx.allocator, .session_not_created, why),
        .invalid => |why| return errorResponse(ctx.allocator, .invalid_argument, why),
    };
    var why: @import("browser.zig").Why = .{};
    const session = ctx.sessions.createSessionWith(matched.wanted, &why) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        return errorResponse(ctx.allocator, .session_not_created, why.text);
    };
    if (!std.mem.eql(u8, itself.version, session.version)) {
        itself.version = try arena.dupe(u8, session.version);
        switch (try capabilities.process(arena, ctx.body, itself)) {
            .matched => {},
            .not_matched, .invalid => |words| {
                ctx.sessions.endSession(session);
                return errorResponse(ctx.allocator, .session_not_created, words);
            },
        }
    }
    var out: std.Io.Writer.Allocating = .init(ctx.allocator);
    errdefer out.deinit();
    var json: std.json.Stringify = .{ .writer = &out.writer };
    writeSession(&json, session, itself, matched.wanted, matched.said) catch return error.OutOfMemory;
    return .{ .status = .ok, .body = try out.toOwnedSlice() };
}

/// The ASCII lowercase name of the platform, as chromedriver and geckodriver say it.
fn platformName() []const u8 {
    const token = platform.identity.ua_os_token.slice();
    return if (std.mem.startsWith(u8, token, "Macintosh")) "mac" else if (std.mem.startsWith(u8, token, "Windows")) "windows" else "linux";
}

/// New Session's answer: the session's id and its capabilities (7.2, "match capabilities"), `said` with
/// those that the client has said itself.
fn writeSession(json: *std.json.Stringify, session: *Session, itself: capabilities.Itself, wanted: capabilities.Wanted, said: std.json.ObjectMap) !void {
    try json.beginObject();
    try json.objectField("value");
    try json.beginObject();
    try json.objectField("sessionId");
    try json.write(session.id);
    try json.objectField("capabilities");
    try json.beginObject();
    inline for (.{
        .{ "browserName", "crane" },
        .{ "browserVersion", itself.version },
        .{ "platformName", itself.platform },
        .{ "acceptInsecureCerts", wanted.accept_insecure_certs },
        .{ "strictFileInteractability", wanted.strict_file_interactability },
        .{ "pageLoadStrategy", @tagName(wanted.page_load_strategy) },
        .{ "setWindowRect", true },
        .{ "timeouts", wanted.timeouts },
        .{ "proxy", said.get("proxy") orelse std.json.Value{ .object = .empty } },
        .{ "unhandledPromptBehavior", said.get("unhandledPromptBehavior") orelse std.json.Value{ .string = "dismiss and notify" } },
        .{ "userAgent", session.user_agent },
    }) |its| {
        try json.objectField(its[0]);
        try json.write(its[1]);
    }
    // se:cdp (Selenium 4) and goog:chromeOptions.debuggerAddress
    // (chromedriver): the session's pages over the Chrome DevTools Protocol, as
    // Playwright's SELENIUM_REMOTE_URL route takes them (playwright-core
    // chromium.ts launchWithSeleniumHub).
    try json.objectField("se:cdp");
    try json.write(session.browser.address);
    try json.objectField("goog:chromeOptions");
    try json.write(.{ .debuggerAddress = session.browser.listensAt() });
    // WebAuthn 11.1: the endpoint node supports every Virtual
    // Authenticators command.
    try json.objectField("webauthn:virtualAuthenticators");
    try json.write(true);
    // 11.1.1: the authenticator extensions its virtual
    // authenticators carry out (credentials.automation's
    // supported_extensions).
    inline for (.{ "credBlob", "largeBlob", "prf" }) |extension| {
        try json.objectField("webauthn:extension:" ++ extension);
        try json.write(true);
    }
    try json.endObject();
    try json.endObject();
    try json.endObject();
}

/// POST /session/{sessionId}/url
fn handleNavigate(ctx: CommandContext, session: *Session) !CommandResult {
    const parsed = protocol.NavigateRequest.parse(ctx.allocator, ctx.body) catch {
        return errorResponse(ctx.allocator, .invalid_argument, "Invalid navigate request");
    };
    defer parsed.deinit();
    const req = parsed.value;

    session.navigate(req.url) catch |err| return refusal(ctx.allocator, session, err);

    return .{
        .status = .ok,
        .body = try protocol.Response.successNull(ctx.allocator),
    };
}

/// /session/{sessionId}/alert/dismiss, /accept (POST), /text (GET, POST).
fn handleAlert(ctx: CommandContext, session: *Session, action: []const u8) !CommandResult {
    const allocator = ctx.allocator;
    const result: SessionError!?[]u8 = if (std.mem.eql(u8, action, "dismiss") and ctx.method == .POST)
        if (session.dismissAlert()) null else |err| err
    else if (std.mem.eql(u8, action, "accept") and ctx.method == .POST)
        if (session.acceptAlert()) null else |err| err
    else if (std.mem.eql(u8, action, "text") and ctx.method == .GET)
        if (session.alertText(allocator)) |text| text else |err| err
    else if (std.mem.eql(u8, action, "text") and ctx.method == .POST) blk: {
        const message = "Send Alert Text needs a string 'text'";
        const parsed = std.json.parseFromSlice(std.json.Value, allocator, ctx.body, .{}) catch return errorResponse(allocator, .invalid_argument, message);
        defer parsed.deinit();
        const its = (if (parsed.value == .object) parsed.value.object.get("text") else null) orelse return errorResponse(allocator, .invalid_argument, message);
        if (its != .string) return errorResponse(allocator, .invalid_argument, message);
        break :blk if (session.sendAlertText(its.string)) null else |err| err;
    } else return errorResponse(allocator, .unknown_command, "Unknown alert command");
    const text = result catch |err| return refusal(allocator, session, err);
    if (text) |t| {
        defer allocator.free(t);
        return .{ .status = .ok, .body = try protocol.Response.success(allocator, t) };
    }
    return .{ .status = .ok, .body = try protocol.Response.successNull(allocator) };
}

/// POST /session/{sessionId}/back, /forward, /refresh: the browser's own
/// back, forward and reload (HTML traverse the history by a delta, reload),
/// then the wait for the navigation to complete.
fn handleHistory(allocator: Allocator, session: *Session, action: enum { back, forward, refresh }) !CommandResult {
    const result = switch (action) {
        .back => session.traverse(-1),
        .forward => session.traverse(1),
        .refresh => session.refresh(),
    };
    result catch |err| return refusal(allocator, session, err);
    return .{ .status = .ok, .body = try protocol.Response.successNull(allocator) };
}

/// GET /session/{sessionId}/window
fn handleGetWindowHandle(allocator: Allocator, session: *Session) !CommandResult {
    const handle = session.windowHandle(allocator) catch |err| return refusal(allocator, session, err);
    defer allocator.free(handle);
    return .{ .status = .ok, .body = try protocol.Response.success(allocator, handle) };
}

/// GET /session/{sessionId}/window/handles
fn handleGetWindowHandles(allocator: Allocator, session: *Session) !CommandResult {
    const handles = session.windowHandles(allocator) catch |err| return refusal(allocator, session, err);
    defer {
        for (handles) |h| allocator.free(h);
        allocator.free(handles);
    }
    return .{ .status = .ok, .body = try protocol.Response.success(allocator, handles) };
}

/// POST /session/{sessionId}/window {handle}
fn handleSwitchToWindow(ctx: CommandContext, session: *Session) !CommandResult {
    const parsed = std.json.parseFromSlice(struct { handle: []const u8 }, ctx.allocator, ctx.body, .{ .ignore_unknown_fields = true }) catch
        return errorResponse(ctx.allocator, .invalid_argument, "Invalid handle");
    defer parsed.deinit();
    session.switchToWindow(parsed.value.handle) catch |err| return refusal(ctx.allocator, session, err);
    return .{ .status = .ok, .body = try protocol.Response.successNull(ctx.allocator) };
}

/// DELETE /session/{sessionId}/window: the remaining handles; with none
/// left the session ends (W3C WebDriver 11.2 step 5).
fn handleCloseWindow(ctx: CommandContext, session: *Session) !CommandResult {
    const left = session.closeWindow(ctx.allocator) catch |err| return refusal(ctx.allocator, session, err);
    defer {
        for (left) |handle| ctx.allocator.free(handle);
        ctx.allocator.free(left);
    }
    const body = try protocol.Response.success(ctx.allocator, left);
    if (left.len == 0) ctx.sessions.endSession(session);
    return .{ .status = .ok, .body = body };
}

/// POST /session/{sessionId}/window/new
fn handleNewWindow(ctx: CommandContext, session: *Session) !CommandResult {
    const allocator = ctx.allocator;
    const message = "New Window takes a type, a string or null";
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, ctx.body, .{}) catch return errorResponse(allocator, .invalid_argument, message);
    defer parsed.deinit();
    if (parsed.value != .object) return errorResponse(allocator, .invalid_argument, message);
    const asked = parsed.value.object.get("type") orelse .null;
    if (asked != .null and asked != .string) return errorResponse(allocator, .invalid_argument, message);
    // Nothing is around a tab here, so it is a window as well.
    const kind = if (asked == .string and std.mem.eql(u8, asked.string, "window")) "window" else "tab";
    const handle = session.newWindow(allocator) catch |err| return refusal(allocator, session, err);
    defer allocator.free(handle);
    return .{ .status = .ok, .body = try protocol.Response.success(allocator, .{ .handle = handle, .type = kind }) };
}

/// GET /session/{sessionId}/url
fn handleGetUrl(allocator: Allocator, session: *Session) !CommandResult {
    const url = session.currentUrl(allocator) catch |err| return refusal(allocator, session, err);
    defer allocator.free(url);

    return .{
        .status = .ok,
        .body = try protocol.Response.success(allocator, url),
    };
}

/// GET /session/{sessionId}/timeouts
fn handleGetTimeouts(allocator: Allocator, session: *Session) !CommandResult {
    return .{
        .status = .ok,
        .body = try protocol.Response.success(allocator, session.timeouts),
    };
}

/// POST /session/{sessionId}/timeouts
fn handleSetTimeouts(ctx: CommandContext, session: *Session) !CommandResult {
    const message = "A timeout is null or a whole number of milliseconds";
    const parsed = std.json.parseFromSlice(std.json.Value, ctx.allocator, ctx.body, .{}) catch return errorResponse(ctx.allocator, .invalid_argument, message);
    defer parsed.deinit();
    // (Those that are not named stay, as the web platform tests have it and every driver does.)
    session.timeouts = capabilities.readTimeouts(parsed.value, session.timeouts) orelse return errorResponse(ctx.allocator, .invalid_argument, message);
    return .{ .status = .ok, .body = try protocol.Response.successNull(ctx.allocator) };
}

/// Set Global Privacy Control (specs/w3c/gpc.md, 8.1).
fn handleSetPrivacyControl(ctx: CommandContext, session: *Session) !CommandResult {
    const message = "gpc is to be true or false";
    // Step 1: "Let gpc be the property gpc of parameters."
    const parsed = std.json.parseFromSlice(std.json.Value, ctx.allocator, ctx.body, .{}) catch return errorResponse(ctx.allocator, .invalid_argument, message);
    defer parsed.deinit();
    const gpc = if (parsed.value == .object) parsed.value.object.get("gpc") else null;
    // Step 2: "If gpc is undefined or is not a boolean, return error with error code invalid argument."
    if (gpc == null or gpc.? != .bool) return errorResponse(ctx.allocator, .invalid_argument, message);
    // Steps 3 to 5: recorded for this session, and given back.
    return privacyAnswer(ctx.allocator, session, session.globalPrivacyControl(gpc.?.bool));
}

fn privacyAnswer(allocator: Allocator, session: *Session, said: SessionError!bool) !CommandResult {
    const gpc = said catch |err| return refusal(allocator, session, err);
    return .{ .status = .ok, .body = try protocol.Response.success(allocator, .{ .gpc = gpc }) };
}

/// The WebAuthn extension commands, as the remote end names them.
const WebAuthnCommand = @import("webdriver_wire").WebAuthnCommand;

/// A remote end command (remote_end.zig): run on the session's Browser
/// thread, its answer as the response - success data as "value", or the
/// error.
fn handleRemote(ctx: CommandContext, session: *Session, command: Command, id: []const u8) !CommandResult {
    return handleRemoteWith(ctx, session, command, id, "");
}

fn handleRemoteWith(ctx: CommandContext, session: *Session, command: Command, id: []const u8, id2: []const u8) !CommandResult {
    const answer = session.run(ctx.allocator, command, id, id2, ctx.body) catch |err| return refusal(ctx.allocator, session, err);
    defer answer.deinit(ctx.allocator);
    return switch (answer) {
        .success => |json| .{ .status = .ok, .body = try std.fmt.allocPrint(ctx.allocator, "{{\"value\":{s}}}", .{json}) },
        .failure => |f| errorResponse(ctx.allocator, f.code, f.message),
    };
}

const RemoteRoute = struct {
    command: Command,
    /// The template's URL variable: an element id, a shadow id or a cookie's name.
    id: []const u8 = "",
    /// The name of an attribute, a property or a style's.
    id2: []const u8 = "",
};

/// The remote end command a method and the path after /session/{session id}
/// name (W3C WebDriver's table of endpoints), with its URL variable.
fn routeRemote(method: std.http.Method, rest: []const []const u8) ?RemoteRoute {
    const is = std.mem.eql;
    switch (rest.len) {
        1 => {
            if (method == .POST and is(u8, rest[0], "frame")) return .{ .command = .switch_to_frame };
            if (method == .GET and is(u8, rest[0], "screenshot")) return .{ .command = .take_screenshot };
            if (method == .POST and is(u8, rest[0], "print")) return .{ .command = .print_page };
            if (method == .POST and is(u8, rest[0], "element")) return .{ .command = .find_element };
            if (method == .POST and is(u8, rest[0], "elements")) return .{ .command = .find_elements };
            if (method == .GET and is(u8, rest[0], "source")) return .{ .command = .get_page_source };
            if (is(u8, rest[0], "cookie")) {
                if (method == .GET) return .{ .command = .get_all_cookies };
                if (method == .POST) return .{ .command = .add_cookie };
                if (method == .DELETE) return .{ .command = .delete_all_cookies };
            }
            if (is(u8, rest[0], "actions")) {
                if (method == .POST) return .{ .command = .perform_actions };
                if (method == .DELETE) return .{ .command = .release_actions };
            }
            // The Permissions specification's extension command (B.1.1).
            if (method == .POST and is(u8, rest[0], "permissions")) return .{ .command = .set_permission };
            // The Storage Access API's (8.1).
            if (method == .POST and is(u8, rest[0], "storageaccess")) return .{ .command = .set_storage_access };
        },
        2 => {
            // The Reporting API's extension command (7.1).
            if (method == .POST and is(u8, rest[0], "reporting") and is(u8, rest[1], "generate_test_report")) return .{ .command = .generate_test_report };
            if (method == .POST and is(u8, rest[0], "frame") and is(u8, rest[1], "parent")) return .{ .command = .switch_to_parent_frame };
            if (method == .GET and is(u8, rest[0], "element") and is(u8, rest[1], "active")) return .{ .command = .get_active_element };
            if (method == .POST and is(u8, rest[0], "execute") and is(u8, rest[1], "sync")) return .{ .command = .execute_script };
            if (method == .POST and is(u8, rest[0], "execute") and is(u8, rest[1], "async")) return .{ .command = .execute_async_script };
            if (is(u8, rest[0], "window") and is(u8, rest[1], "rect")) {
                if (method == .GET) return .{ .command = .get_window_rect };
                if (method == .POST) return .{ .command = .set_window_rect };
            }
            if (method == .POST and is(u8, rest[0], "window")) {
                if (is(u8, rest[1], "maximize")) return .{ .command = .maximize_window };
                if (is(u8, rest[1], "minimize")) return .{ .command = .minimize_window };
                if (is(u8, rest[1], "fullscreen")) return .{ .command = .fullscreen_window };
            }
            if (method == .GET and is(u8, rest[0], "cookie")) return .{ .command = .get_named_cookie, .id = rest[1] };
            if (method == .DELETE and is(u8, rest[0], "cookie")) return .{ .command = .delete_cookie, .id = rest[1] };
        },
        3 => {
            const id = rest[1];
            if (is(u8, rest[0], "element")) {
                if (method == .POST and is(u8, rest[2], "element")) return .{ .command = .find_element_from_element, .id = id };
                if (method == .POST and is(u8, rest[2], "elements")) return .{ .command = .find_elements_from_element, .id = id };
                if (method == .GET and is(u8, rest[2], "shadow")) return .{ .command = .get_element_shadow_root, .id = id };
                if (method == .POST and is(u8, rest[2], "click")) return .{ .command = .element_click, .id = id };
                if (method == .POST and is(u8, rest[2], "clear")) return .{ .command = .element_clear, .id = id };
                if (method == .POST and is(u8, rest[2], "value")) return .{ .command = .element_send_keys, .id = id };
                if (method == .GET and is(u8, rest[2], "screenshot")) return .{ .command = .take_element_screenshot, .id = id };
                const states: std.StaticStringMap(Command) = comptime .initComptime(.{
                    .{ "selected", .is_element_selected },
                    .{ "enabled", .is_element_enabled },
                    .{ "text", .get_element_text },
                    .{ "name", .get_element_tag_name },
                    .{ "rect", .get_element_rect },
                });
                if (method == .GET) if (states.get(rest[2])) |command| return .{ .command = command, .id = id };
                if (method == .GET and is(u8, rest[2], "computedrole")) return .{ .command = .get_computed_role, .id = id };
                if (method == .GET and is(u8, rest[2], "computedlabel")) return .{ .command = .get_computed_label, .id = id };
            }
            if (is(u8, rest[0], "shadow") and method == .POST) {
                if (is(u8, rest[2], "element")) return .{ .command = .find_element_from_shadow_root, .id = id };
                if (is(u8, rest[2], "elements")) return .{ .command = .find_elements_from_shadow_root, .id = id };
            }
        },
        4 => if (method == .GET and is(u8, rest[0], "element")) {
            if (is(u8, rest[2], "attribute")) return .{ .command = .get_element_attribute, .id = rest[1], .id2 = rest[3] };
            if (is(u8, rest[2], "property")) return .{ .command = .get_element_property, .id = rest[1], .id2 = rest[3] };
            if (is(u8, rest[2], "css")) return .{ .command = .get_element_css_value, .id = rest[1], .id2 = rest[3] };
        },
        else => {},
    }
    return null;
}

test "the remote end commands' URI templates route (W3C WebDriver 11.6-11.7, 12.3, 13.2)" {
    const Case = struct { method: std.http.Method, rest: []const []const u8, command: ?Command, id: []const u8 = "", id2: []const u8 = "" };
    const cases = [_]Case{
        .{ .method = .POST, .rest = &.{"frame"}, .command = .switch_to_frame },
        .{ .method = .POST, .rest = &.{ "frame", "parent" }, .command = .switch_to_parent_frame },
        .{ .method = .POST, .rest = &.{"element"}, .command = .find_element },
        .{ .method = .POST, .rest = &.{"elements"}, .command = .find_elements },
        .{ .method = .GET, .rest = &.{ "element", "active" }, .command = .get_active_element },
        .{ .method = .POST, .rest = &.{ "element", "e1", "element" }, .command = .find_element_from_element, .id = "e1" },
        .{ .method = .POST, .rest = &.{ "element", "e1", "elements" }, .command = .find_elements_from_element, .id = "e1" },
        .{ .method = .GET, .rest = &.{ "element", "e1", "shadow" }, .command = .get_element_shadow_root, .id = "e1" },
        .{ .method = .POST, .rest = &.{ "shadow", "s1", "element" }, .command = .find_element_from_shadow_root, .id = "s1" },
        .{ .method = .POST, .rest = &.{ "shadow", "s1", "elements" }, .command = .find_elements_from_shadow_root, .id = "s1" },
        .{ .method = .POST, .rest = &.{ "execute", "sync" }, .command = .execute_script },
        .{ .method = .POST, .rest = &.{ "execute", "async" }, .command = .execute_async_script },
        .{ .method = .POST, .rest = &.{ "element", "e1", "click" }, .command = .element_click, .id = "e1" },
        .{ .method = .POST, .rest = &.{ "element", "e1", "value" }, .command = .element_send_keys, .id = "e1" },
        .{ .method = .GET, .rest = &.{ "element", "e1", "computedrole" }, .command = .get_computed_role, .id = "e1" },
        .{ .method = .GET, .rest = &.{ "element", "e1", "computedlabel" }, .command = .get_computed_label, .id = "e1" },
        .{ .method = .GET, .rest = &.{"screenshot"}, .command = .take_screenshot },
        .{ .method = .POST, .rest = &.{"print"}, .command = .print_page },
        .{ .method = .GET, .rest = &.{ "element", "e1", "screenshot" }, .command = .take_element_screenshot, .id = "e1" },
        .{ .method = .GET, .rest = &.{ "window", "rect" }, .command = .get_window_rect },
        .{ .method = .POST, .rest = &.{ "window", "rect" }, .command = .set_window_rect },
        .{ .method = .POST, .rest = &.{ "window", "minimize" }, .command = .minimize_window },
        .{ .method = .GET, .rest = &.{"cookie"}, .command = .get_all_cookies },
        .{ .method = .GET, .rest = &.{ "cookie", "c1" }, .command = .get_named_cookie, .id = "c1" },
        .{ .method = .DELETE, .rest = &.{"cookie"}, .command = .delete_all_cookies },
        .{ .method = .POST, .rest = &.{"cookie"}, .command = .add_cookie },
        .{ .method = .DELETE, .rest = &.{ "cookie", "c1" }, .command = .delete_cookie, .id = "c1" },
        .{ .method = .GET, .rest = &.{"source"}, .command = .get_page_source },
        .{ .method = .GET, .rest = &.{ "element", "e1", "text" }, .command = .get_element_text, .id = "e1" },
        .{ .method = .GET, .rest = &.{ "element", "e1", "attribute", "href" }, .command = .get_element_attribute, .id = "e1", .id2 = "href" },
        .{ .method = .POST, .rest = &.{ "element", "e1", "clear" }, .command = .element_clear, .id = "e1" },
        .{ .method = .POST, .rest = &.{ "window", "maximize" }, .command = .maximize_window },
        .{ .method = .POST, .rest = &.{ "element", "e1", "text" }, .command = null },
        .{ .method = .POST, .rest = &.{"actions"}, .command = .perform_actions },
        .{ .method = .DELETE, .rest = &.{"actions"}, .command = .release_actions },
        .{ .method = .POST, .rest = &.{"permissions"}, .command = .set_permission },
        .{ .method = .POST, .rest = &.{ "reporting", "generate_test_report" }, .command = .generate_test_report },
        .{ .method = .GET, .rest = &.{ "reporting", "generate_test_report" }, .command = null },
        .{ .method = .POST, .rest = &.{"storageaccess"}, .command = .set_storage_access },
        .{ .method = .GET, .rest = &.{"element"}, .command = null },
        .{ .method = .POST, .rest = &.{ "element", "active" }, .command = null },
        .{ .method = .POST, .rest = &.{ "shadow", "s1", "shadow" }, .command = null },
    };
    for (cases) |case| {
        const route = routeRemote(case.method, case.rest);
        if (case.command) |want| {
            try std.testing.expectEqual(want, route.?.command);
            try std.testing.expectEqualStrings(case.id, route.?.id);
            try std.testing.expectEqualStrings(case.id2, route.?.id2);
        } else try std.testing.expect(route == null);
    }
}

/// Why the session did not do what it was asked, as WebDriver's error.
fn refusal(allocator: Allocator, session: *const Session, err: SessionError) !CommandResult {
    return switch (err) {
        error.NoSuchWindow => errorResponse(allocator, .no_such_window, "No window"),
        // chromedriver's words for it.
        error.TabCrashed => errorResponse(allocator, .unknown_error, "tab crashed"),
        error.Timeout => errorResponse(allocator, .timeout, "The browser did not do it in time"),
        error.NoPage => errorResponse(allocator, .unknown_error, session.failure orelse "no page came"),
        error.InsecureCertificate => errorResponse(allocator, .insecure_certificate, session.failure orelse "the certificate is not trusted"),
        error.InvalidUrl => errorResponse(allocator, .invalid_argument, "Invalid URL"),
        error.NoSuchAlert => errorResponse(allocator, .no_such_alert, "No user prompt is open"),
        error.ElementNotInteractable => errorResponse(allocator, .element_not_interactable, "The open prompt takes no text"),
        // 16.1, "annotated unexpected alert open error".
        error.UnexpectedAlertOpen => .{
            .status = protocol.ErrorCode.unexpected_alert_open.httpStatus(),
            .body = try std.json.Stringify.valueAlloc(allocator, .{ .value = .{
                .@"error" = protocol.ErrorCode.unexpected_alert_open.toString(),
                .message = "A user prompt is open, or was",
                .stacktrace = "",
                .data = .{ .text = session.refusedFor() },
            } }, .{}),
        },
        error.InvalidJson => errorResponse(allocator, .invalid_argument, "The request body is not JSON"),
        error.BrowserGone => errorResponse(allocator, .unknown_error, "The browser did not do it"),
        error.OutOfMemory => error.OutOfMemory,
    };
}

/// Create error response
fn errorResponse(allocator: Allocator, code: protocol.ErrorCode, message: []const u8) !CommandResult {
    return .{
        .status = code.httpStatus(),
        .body = try protocol.Response.err(allocator, code, message),
    };
}
