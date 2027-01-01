//! The remote end's commands that read or set a browsing context's state:
//! the window commands (11.8), the cookie commands (14), computed role and
//! label (12.4.9-12.4.10), the Permissions specification's Set Permission
//! extension command (Permissions B.1.1) and WebAuthn's (11.3-11.10).
//!
//! Moved from the WPT runner's test driver (tests/wpt_runner/test_driver.zig)
//! into Crane's shipped remote end (lane vendor1, GH #283). Each reads its
//! window and document through the browsing context, never through script's
//! getters, which check the accessor's origin (lesson testing-the-webdriver-
//! remote-end-reads-the-browsing-context-not-script-getters).

const std = @import("std");
const engine = @import("engine");
const runtime = @import("runtime");
const dom = @import("dom");
const interfaces = @import("interfaces");
const html = @import("html");
const platform = @import("platform");
const cookiestore = @import("cookiestore");
const permissions = @import("permissions");
const credentials = @import("credentials");
const browser_mod = @import("browser");
const remote_end = @import("remote_end.zig");

const Instance = runtime.Instance;
const RemoteEnd = remote_end.RemoteEnd;
const Completion = remote_end.Completion;
const Failure = remote_end.Failure;
const BrowsingContext = dom.browser_state.BrowsingContext;

const no_such_window: Failure = .{ .code = .no_such_window, .message = "the current browsing context is no longer open" };
const out_of_memory: Failure = .{ .code = .unknown_error, .message = "out of memory" };

fn invalid(message: []const u8) Failure {
    return .{ .code = .invalid_argument, .message = message };
}

// ============================================================================
// 11.8: the window commands
// ============================================================================

pub const WindowCommand = enum { get_rect, set_rect, maximize, minimize, fullscreen };

/// The window commands (11.8), on the current top-level browsing context, whose window is the one that a DevTools client moves too
/// (browser.viewport): it has no frame, so its rect is its viewport, and there is no other window it could be behind. Minimize Window
/// "iconifies" it: its system visibility becomes hidden, and every other command "restores" it.
pub fn window(remote: *RemoteEnd, command: WindowCommand, parameters: std.json.Value, completion: Completion) void {
    // 11.8.2 steps 1 to 6.
    var change: viewport.WindowChange = switch (if (command == .set_rect) wantedRect(parameters) else Wanted{ .change = .{} }) {
        .change => |its| its,
        .failure => |failure| return remote_end.failWith(completion, failure),
    };
    const top = remote.openContextById(remote.top orelse return remote_end.failWith(completion, no_such_window)) orelse
        return remote_end.failWith(completion, no_such_window);
    if (command != .get_rect) {
        // Each of them leaves fullscreen first, and restores or iconifies the window.
        const document: *Instance = @ptrCast(@alignCast(top.getActiveDocument() orelse return remote_end.failWith(completion, no_such_window)));
        html.fullscreen.exitFromOutside(document);
        setSystemVisibility(remote.allocator, top, if (command == .minimize) .hidden else .visible) catch return remote_end.failWith(completion, out_of_memory);
        const scope = remote.browser.scope;
        change.state = .normal;
        viewport.setWindowBounds(scope, top.id, change) catch return remote_end.failWith(completion, no_such_window);
        const state: ?viewport.WindowState = switch (command) {
            .get_rect, .set_rect => null,
            .maximize => .maximized,
            .minimize => .minimized,
            .fullscreen => .fullscreen,
        };
        if (state) |its| viewport.setWindowBounds(scope, top.id, .{ .state = its }) catch return remote_end.failWith(completion, no_such_window);
        if (command == .fullscreen) {
            const root = interfaces.Document.get_documentElement(document) catch null;
            html.fullscreen.fullscreenFromOutside(root orelse return remote_end.failWith(completion, .{ .code = .unsupported_operation, .message = "the document has no element" })) catch return remote_end.failWith(completion, out_of_memory);
        }
    }
    const window_instance: *Instance = @ptrCast(@alignCast(top.getActiveWindow() orelse return remote_end.failWith(completion, no_such_window)));
    var buffer: [160]u8 = undefined;
    const json = std.fmt.bufPrint(&buffer, "{{\"x\":{d},\"y\":{d},\"width\":{d},\"height\":{d}}}", .{
        interfaces.Window.get_screenX(window_instance) catch 0,
        interfaces.Window.get_screenY(window_instance) catch 0,
        interfaces.Window.get_outerWidth(window_instance) catch 0,
        interfaces.Window.get_outerHeight(window_instance) catch 0,
    }) catch return remote_end.failWith(completion, out_of_memory);
    remote_end.succeedWith(completion, json);
}

const viewport = @import("browser").viewport;

const Wanted = union(enum) { change: viewport.WindowChange, failure: Failure };

/// Set Window Rect's parameters (11.8.2 steps 1 to 6): each edge a number in its range, or null, or not there, for one that stays.
fn wantedRect(parameters: std.json.Value) Wanted {
    if (parameters != .object) return .{ .failure = invalid("the parameters are no object") };
    var change: viewport.WindowChange = .{};
    inline for (.{ "x", "y", "width", "height" }) |name| {
        const least: f64 = if (name.len == 1) std.math.minInt(i32) else 0;
        const number: ?f64 = switch (parameters.object.get(name) orelse .null) {
            .null => null,
            .integer => |n| @floatFromInt(n),
            .float => |n| n,
            else => return .{ .failure = invalid(name ++ " is neither a number nor null") },
        };
        if (number) |n| {
            if (!(n >= least and n <= std.math.maxInt(i32))) return .{ .failure = invalid(name ++ " is out of its range") };
            @field(change, name) = std.math.lossyCast(i32, n);
        }
    }
    return .{ .change = change };
}

// ============================================================================
// 17: screen capture
// ============================================================================

/// Take Screenshot (17.1) of what the window shows, and Take Element Screenshot (17.2) of what is in the box of `element`: a PNG file in base64. "When the user agent is next to run the animation frame
/// callbacks": where a frame is coming, the picture is that frame's.
pub fn screenshot(remote: *RemoteEnd, element: ?*Instance, completion: Completion) void {
    // Step 1: the current top-level browsing context no longer open: no such window.
    const top = remote.openContextById(remote.top orelse return remote_end.failWith(completion, no_such_window)) orelse
        return remote_end.failWith(completion, no_such_window);
    const allocator = remote.allocator;
    if (element) |node| {
        // 17.2 step 5: "Scroll into view the element", whose steps (12.5) say "behavior: instant".
        if (interfaces.Element.call_scrollIntoView(node, .passed(.{ .scroll_into_view_options = .{ .base = .{ .behavior = ._instant_ } } }))) |result| {
            (engine.Owned{ .value = result }).release();
        } else |_| {}
    }
    const wait = allocator.create(PictureWait) catch return remote_end.failWith(completion, out_of_memory);
    wait.* = .{ .remote = remote, .completion = completion, .top = top.id, .element = if (element) |node| .to(node) else null, .coming = null };
    remote.picture_waits.append(allocator, wait) catch {
        allocator.destroy(wait);
        return remote_end.failWith(completion, out_of_memory);
    };
    wait.coming = browser_mod.page_picture.Coming.of(remote.browser, top.id, allocator, wait, PictureWait.over) catch null;
    if (wait.coming == null) PictureWait.over(wait);
}

/// A screenshot that waits for the page's next frame.
pub const PictureWait = struct {
    remote: *RemoteEnd,
    completion: Completion,
    top: u64,
    element: ?dom.same_object.Link,
    coming: ?*browser_mod.page_picture.Coming,

    fn over(context: *anyopaque) void {
        const self: *PictureWait = @ptrCast(@alignCast(context));
        const remote, const completion, const top, const element = .{ self.remote, self.completion, self.top, self.element };
        self.end();
        if (element) |link| if (!link.isLive()) return remote_end.failWith(completion, .{ .code = .stale_element_reference, .message = "the element is no longer there" });
        takePicture(remote, top, if (element) |link| link.instance else null, completion);
    }

    /// The remote end ends: the wait stops, answered.
    pub fn cancel(self: *PictureWait) void {
        const completion = self.completion;
        if (self.coming) |coming| coming.drop();
        self.end();
        remote_end.failWith(completion, .{ .code = .unknown_error, .message = "the session ended" });
    }

    fn end(self: *PictureWait) void {
        const waits = &self.remote.picture_waits;
        _ = waits.swapRemove(std.mem.indexOfScalar(*PictureWait, waits.items, self).?);
        self.remote.allocator.destroy(self);
    }
};

fn takePicture(remote: *RemoteEnd, top: u64, element: ?*Instance, completion: Completion) void {
    const allocator = remote.allocator;
    var request: browser_mod.page_picture.Request = .{};
    if (element) |node| {
        // 17.2 step 5.1: "element rect", where the page has the frame that the element is in.
        const rects = html.layout_reads.clientRects(node, allocator) catch return remote_end.failWith(completion, out_of_memory);
        defer allocator.free(rects);
        const rect = dom.client_rects.boundingRect(rects);
        if (rects.len == 0 or !(rect.width > 0 and rect.height > 0)) return remote_end.failWith(completion, .{ .code = .unable_to_capture_screen, .message = "the element has no box" });
        const seen = seenOf(remote.browser, top, html.pointer_point.rectToPage(html.pointer_point.ownerDocument(node) orelse node, .{ .x = rect.x, .y = rect.y, .width = rect.width, .height = rect.height })) orelse
            return remote_end.failWith(completion, .{ .code = .unable_to_capture_screen, .message = "the window shows nothing of the element" });
        request.area = seen;
    }
    const file = browser_mod.page_picture.ofTraversable(remote.browser, top, allocator, request) catch |err|
        return remote_end.failWith(completion, if (err == error.OutOfMemory) out_of_memory else .{ .code = .unable_to_capture_screen, .message = "the page cannot be drawn" });
    defer allocator.free(file);
    const encoder = std.base64.standard.Encoder;
    const text = allocator.alloc(u8, encoder.calcSize(file.len) + 2) catch return remote_end.failWith(completion, out_of_memory);
    defer allocator.free(text);
    text[0] = '"';
    text[text.len - 1] = '"';
    _ = encoder.encode(text[1 .. text.len - 1], file);
    remote_end.succeedWith(completion, text);
}

/// Of `rect`, a part of the page of the traversable `top`, what its window shows; null for nothing.
///
/// (17, "draw a bounding box from the framebuffer", steps 2 and 3, have the picture go on to the right and the lower edge of the window, whatever the element's size is: nobody does
/// that. Chrome 159, Firefox 162 and Safari 27.3 have the element, cut off where the window ends; the web platform's tests ask for it.)
fn seenOf(browser: *browser_mod.Browser, top: u64, rect: platform.Rect) ?platform.Rect {
    const document = interfaces.Window.get_document(browser.traversableWindow(top) orelse return null) catch return null;
    const width, const height = html.visible_area.viewportOf(document) orelse return null;
    const left = @max(rect.x, 0);
    const upper = @max(rect.y, 0);
    const right = @min(rect.x + rect.width, width);
    const lower = @min(rect.y + rect.height, height);
    return if (right > left and lower > upper) .{ .x = left, .y = upper, .width = right - left, .height = lower - upper } else null;
}

const visibility = dom.visibility_state;

/// "Iconify the window" (hidden) or "restore the window" (visible): the
/// top-level traversable's system visibility state changes, and HTML 6.2
/// updates the visibility state of the active document of each of its
/// inclusive descendant navigables.
fn setSystemVisibility(allocator: std.mem.Allocator, top: *BrowsingContext, state: visibility.State) error{OutOfMemory}!void {
    var navigables: std.ArrayListUnmanaged(*BrowsingContext) = .empty;
    defer navigables.deinit(allocator);
    try top.getTop().collectDescendants(allocator, &navigables);
    for (navigables.items) |navigable| {
        if (navigable.orphaned) continue;
        const document = navigable.getActiveDocument() orelse continue;
        visibility.update(@ptrCast(@alignCast(document)), state);
    }
}

// ============================================================================
// 14: cookies - "all associated cookies" of the current browsing context's
// active document, in the Browser's cookie store (the jar its browsing
// context shares)
// ============================================================================

pub const CookieCommand = union(enum) {
    get_all,
    /// Its name, as in `delete_named`.
    get_named: []const u8,
    delete_all,
    delete_named: []const u8,
    /// The parameters of the request.
    add: std.json.Value,
    /// Set Storage Access (Storage Access API 8.1), whose setting the store has. The parameters of the request.
    set_access: std.json.Value,

    /// Whether the store may be another one behind it.
    pub fn changes(self: CookieCommand) bool {
        return switch (self) {
            .get_all, .get_named => false,
            .delete_all, .delete_named, .add, .set_access => true,
        };
    }
};

/// The document that a cookie command is about: its URL, and its own partition of the store. A
/// partitioned cookie of the page is one of the page's, as in Chrome and Firefox (WPT
/// cookies/partitioned-cookies/partitioned-cookies-samesite-attribute).
pub const CookieScope = struct {
    url: []const u8,
    partition: ?struct { top_level_site: []const u8, has_cross_site_ancestor: bool } = null,
    is_top: bool = true,

    fn key(self: *const CookieScope) ?cookiestore.PartitionKey {
        const its = self.partition orelse return null;
        return .{ .top_level_site = its.top_level_site, .has_cross_site_ancestor = its.has_cross_site_ancestor };
    }
};

/// The scope of the current browsing context's active document, and that context. The strings stand
/// in `arena`.
fn scopeOf(remote: *RemoteEnd, arena: std.mem.Allocator) union(enum) { scope: struct { CookieScope, *BrowsingContext }, failure: Failure } {
    // Step 1: the current browsing context no longer open: no such window.
    const context = remote.currentBrowsingContext() orelse return .{ .failure = no_such_window };
    // "The current browsing context's active document": the browsing
    // context's, not Window.document's.
    const document: *Instance = @ptrCast(@alignCast(context.getActiveDocument() orelse return .{ .failure = no_such_window }));
    const url = interfaces.Document.get_URL(document) catch return .{ .failure = out_of_memory };
    defer document.ctx.allocator.free(url);
    var scope: CookieScope = .{ .url = arena.dupe(u8, url) catch return .{ .failure = out_of_memory } };
    const global = interfaces.Document.get_defaultView(document) catch null;
    if (if (global) |its| dom.global_settings.cookiePartitionOf(its) catch null else null) |partition| {
        scope.partition = .{ .top_level_site = arena.dupe(u8, partition.top_level_site) catch return .{ .failure = out_of_memory }, .has_cross_site_ancestor = partition.has_cross_site_ancestor };
    }
    scope.is_top = context.parent == null;
    return .{ .scope = .{ scope, context } };
}

/// The commands of 14.
pub fn cookies(remote: *RemoteEnd, command: CookieCommand, completion: Completion) void {
    var arena_state: std.heap.ArenaAllocator = .init(remote.allocator);
    defer arena_state.deinit();
    const scope, const context = switch (scopeOf(remote, arena_state.allocator())) {
        .scope => |its| its,
        .failure => |failure| return remote_end.failWith(completion, failure),
    };
    // The user agent's store as this context reaches it: a frame's is its
    // top-level context's (`cookie_jar` is set on top-level contexts only).
    // None: a document no cookie can be associated with.
    const its_jar = context.cookieJar();
    const jar = if (its_jar) |its| remote.cookies orelse its else null;
    // (A page's process says what its script sets, and hears what others change: `remote.cookies`
    // is the browser's own jar.)
    const away = if (its_jar != null and remote.cookies != null) its_jar.?.away else null;
    if (away) |its| its.catchUp();
    const answer = cookiesIn(arena_state.allocator(), jar, command, &scope) catch return remote_end.failWith(completion, out_of_memory);
    if (command.changes()) if (away) |its| its.catchUp();
    completion.done(completion.context, answer);
}

/// `cookies` in the store `jar`, for a document of `scope`. The answer stands in `arena`.
pub fn cookiesIn(arena: std.mem.Allocator, in: ?*cookiestore.CookieJar, command: CookieCommand, scope: *const CookieScope) std.mem.Allocator.Error!remote_end.Answer {
    const none: remote_end.Answer = .{ .failure = .{ .code = .no_such_cookie, .message = "no cookie has that name" } };
    const jar = in orelse return switch (command) {
        .get_all => .{ .success = "[]" },
        .get_named => none,
        .delete_all, .delete_named, .set_access => .{ .success = "null" },
        .add => |parameters| switch (NewCookie.of(parameters)) {
            .cookie => .{ .failure = no_cookies_here },
            .failure => |failure| .{ .failure = failure },
        },
    };
    const name: ?[]const u8 = switch (command) {
        .get_all, .delete_all => null,
        .get_named, .delete_named => |its| its,
        .add => |parameters| return addCookie(arena, jar, parameters, scope),
        .set_access => |parameters| return setAccess(arena, jar, parameters, scope),
    };
    // 14.4 and 14.5 step 3: delete cookies, of that name alone where there is one.
    if (command == .delete_all or command == .delete_named) {
        _ = cookiestore.webdriverDeleteCookies(jar, scope.url, name, scope.key());
        return .{ .success = "null" };
    }
    var found = cookiestore.webdriverAssociatedCookies(jar, scope.url, name, scope.key()) catch return error.OutOfMemory;
    defer {
        for (found.items) |*c| c.deinit();
        found.deinit(jar.allocator);
    }
    // 14.2 step 3: the serialized cookie, or no such cookie.
    if (command == .get_named and found.items.len == 0) return none;
    var out: std.Io.Writer.Allocating = .init(arena);
    writeCookies(&out.writer, found.items, command == .get_named) catch return error.OutOfMemory;
    return .{ .success = out.written() };
}

/// Storage Access API 8.1, "Set Storage Access": whether what is below the page's site has the cookies of its own.
fn setAccess(arena: std.mem.Allocator, jar: *cookiestore.CookieJar, parameters: std.json.Value, scope: *const CookieScope) std.mem.Allocator.Error!remote_end.Answer {
    const object = switch (parameters) {
        .object => |its| its,
        else => return .{ .failure = invalid("the parameters are not an object") },
    };
    // 1, 2.
    const access: cookiestore.CookieAccess = switch (object.get("blocked") orelse .null) {
        .bool => |is_blocked| if (is_blocked) .block else .allow,
        else => return .{ .failure = invalid("blocked is not a boolean") },
    };
    // 3, 4.
    const named = switch (object.get("origin") orelse .null) {
        .string => |text| text,
        else => return .{ .failure = invalid("origin is not a string") },
    };
    const domain: ?[]const u8 = if (std.mem.eql(u8, named, "*")) null else try cookiestore.siteDomain(arena, (cookiestore.RequestUrl.of(named) orelse return .{ .failure = invalid("origin is no URL of a site") }).host);
    // 5.
    if (!scope.is_top) return .{ .failure = .{ .code = .unsupported_operation, .message = "the current browsing context is not at the top" } };
    // 6-10. (A page without a site has nobody below it whose cookies go by it.)
    const top = (scope.partition orelse return .{ .success = "null" }).top_level_site;
    if (domain != null and (cookiestore.sameSite(arena, top, named) catch return error.OutOfMemory)) return .{ .failure = .{ .code = .unsupported_operation, .message = "the origin is of the page's own site" } };
    try jar.control(top, domain, access);
    return .{ .success = "null" };
}

const no_cookies_here: Failure = .{ .code = .invalid_cookie_domain, .message = "the document has no cookies" };

/// The cookie that Add Cookie's parameters describe (14.3 steps 1, 2 and 5).
const NewCookie = struct {
    name: []const u8,
    value: []const u8,
    path: []const u8 = "/",
    domain: ?[]const u8 = null,
    secure: bool = false,
    http_only: bool = false,
    /// In seconds since the epoch.
    expiry: ?i64 = null,
    same_site: ?[]const u8 = null,

    const max_safe_integer = (1 << 53) - 1;

    fn of(parameters: std.json.Value) union(enum) { cookie: NewCookie, failure: Failure } {
        const its = (if (parameters == .object) parameters.object.get("cookie") else null) orelse return .{ .failure = invalid("cookie is missing") };
        if (its != .object) return .{ .failure = invalid("cookie is not an object") };
        const data = its.object;
        var made: NewCookie = .{
            .name = (textOf(data, "name") catch null) orelse return .{ .failure = invalid("the cookie's name is not a string") },
            .value = (textOf(data, "value") catch null) orelse return .{ .failure = invalid("the cookie's value is not a string") },
        };
        if (textOf(data, "path") catch return .{ .failure = invalid("the cookie's path is not a string") }) |path| made.path = path;
        made.domain = textOf(data, "domain") catch return .{ .failure = invalid("the cookie's domain is not a string") };
        made.same_site = textOf(data, "sameSite") catch return .{ .failure = invalid("the cookie's sameSite is not a string") };
        if (made.same_site) |same_site| for ([_][]const u8{ "None", "Lax", "Strict" }) |one| {
            if (std.mem.eql(u8, one, same_site)) break;
        } else return .{ .failure = invalid("the cookie's sameSite is none of None, Lax and Strict") };
        for ([_]struct { []const u8, *bool }{ .{ "secure", &made.secure }, .{ "httpOnly", &made.http_only } }) |flag| {
            const value = present(data, flag[0]) orelse continue;
            if (value != .bool) return .{ .failure = invalid("the cookie's secure and httpOnly are true or false") };
            flag[1].* = value.bool;
        }
        if (present(data, "expiry")) |value| {
            // (Another end's JSON may write a whole number as 1e9.)
            made.expiry = switch (value) {
                .integer => |n| n,
                .float => |n| if (n == @floor(n)) std.math.lossyCast(i64, n) else -1,
                else => -1,
            };
            if (made.expiry.? < 0 or made.expiry.? > max_safe_integer) return .{ .failure = invalid("the cookie's expiry is no whole number of seconds since 1970") };
        }
        return .{ .cookie = made };
    }

    /// A member that is null is not there: Selenium writes those that it has no value for.
    fn present(data: std.json.ObjectMap, name: []const u8) ?std.json.Value {
        const value = data.get(name) orelse return null;
        return if (value == .null) null else value;
    }

    fn textOf(data: std.json.ObjectMap, name: []const u8) error{NotText}!?[]const u8 {
        const value = present(data, name) orelse return null;
        return if (value == .string) value.string else error.NotText;
    }

    /// As a server writes it (RFC 6265 4.1.1), which "create a cookie" reads. Null: something in it
    /// would be read as something else.
    fn header(self: *const NewCookie, arena: std.mem.Allocator) std.mem.Allocator.Error!?[]const u8 {
        for ([_][]const u8{ self.name, self.value, self.path, self.domain orelse "" }) |text| for (text) |byte| {
            if (byte == ';' or byte < 0x20 or byte == 0x7F) return null;
        };
        if (std.mem.indexOfScalar(u8, self.name, '=') != null) return null;
        var out: std.ArrayList(u8) = .empty;
        try out.print(arena, "{s}={s}; Path={s}", .{ self.name, self.value, self.path });
        if (self.domain) |domain| try out.print(arena, "; Domain={s}", .{domain});
        if (self.secure) try out.appendSlice(arena, "; Secure");
        if (self.http_only) try out.appendSlice(arena, "; HttpOnly");
        if (self.same_site) |same_site| try out.print(arena, "; SameSite={s}", .{same_site});
        return out.items;
    }
};

/// Add Cookie (14.3), on a document of `scope`. A secure cookie is one on an insecure page too, as a
/// client sets it and no server.
fn addCookie(arena: std.mem.Allocator, jar: *cookiestore.CookieJar, parameters: std.json.Value, scope: *const CookieScope) std.mem.Allocator.Error!remote_end.Answer {
    const cookie = switch (NewCookie.of(parameters)) {
        .cookie => |its| its,
        .failure => |failure| return .{ .failure = failure },
    };
    // Step 6: a document that has no cookies, or whose domain is not in the cookie's.
    const document = cookiestore.RequestUrl.of(scope.url) orelse return .{ .failure = no_cookies_here };
    if (cookie.domain) |named| {
        const domain = std.mem.trimStart(u8, named, ".");
        const host = document.host;
        const is_its = domain.len != 0 and std.ascii.endsWithIgnoreCase(host, domain) and (host.len == domain.len or host[host.len - domain.len - 1] == '.');
        if (!is_its) return .{ .failure = .{ .code = .invalid_cookie_domain, .message = "the document is not of the cookie's domain" } };
    }
    // Step 7.
    const refused: remote_end.Answer = .{ .failure = .{ .code = .unable_to_set_cookie, .message = "the cookie store does not take the cookie" } };
    const text = try cookie.header(arena) orelse return refused;
    var parsed = (cookiestore.http_integration.parseCookie(jar.allocator, text, document.path) catch return error.OutOfMemory) orelse return refused;
    defer parsed.deinit();
    if (cookie.expiry) |seconds| parsed.cookie.expiry_time = @min(seconds * std.time.ms_per_s, @import("clock").wallMillis() +| cookiestore.http_integration.cookie_age_limit_ms);
    jar.lock();
    defer jar.unlock();
    const result = cookiestore.storeCookie(arena, jar, &parsed, .{
        .is_secure = true,
        .host = document.host,
        .http_only_allowed = true,
        .same_site_strict_or_lax_allowed = true,
    }) catch return error.OutOfMemory;
    return if (result == .ignored) refused else .{ .success = "null" };
}

/// What `cookiesIn` needs of a page that has a process of its own: the browser's process has the
/// cookies, and those that no script may see never leave it.
pub fn cookieScope(remote: *RemoteEnd, completion: Completion) void {
    var arena_state: std.heap.ArenaAllocator = .init(remote.allocator);
    defer arena_state.deinit();
    switch (scopeOf(remote, arena_state.allocator())) {
        .failure => |failure| remote_end.failWith(completion, failure),
        .scope => |its| {
            // What its script has set is there once this is answered, and what others changed is here.
            if (its[1].cookieJar()) |jar| if (jar.away) |away| away.catchUp();
            remote_end.succeedWith(completion, std.json.Stringify.valueAlloc(arena_state.allocator(), its[0], .{}) catch return remote_end.failWith(completion, out_of_memory));
        },
    }
}

fn writeCookies(w: *std.Io.Writer, list: []const cookiestore.Cookie, single: bool) !void {
    if (single) return writeCookie(w, &list[0]);
    try w.writeByte('[');
    for (list, 0..) |*cookie, i| {
        if (i > 0) try w.writeByte(',');
        try writeCookie(w, cookie);
    }
    try w.writeByte(']');
}

/// 14 "serialized cookie": the table for cookie conversion's JSON keys.
/// `expiry` (seconds since the epoch) only for a cookie that has one; a
/// cookie with no SameSite attribute reads as "Lax" - RFC 6265bis enforces it
/// as Lax by default, and browsers report it so (cookies/samesite/
/// get_named_cookie-default-samesite.html).
fn writeCookie(w: *std.Io.Writer, cookie: *const cookiestore.Cookie) !void {
    try w.writeAll("{\"name\":");
    try std.json.Stringify.encodeJsonString(cookie.name, .{}, w);
    try w.writeAll(",\"value\":");
    try std.json.Stringify.encodeJsonString(cookie.value, .{}, w);
    try w.writeAll(",\"path\":");
    try std.json.Stringify.encodeJsonString(cookie.path, .{}, w);
    try w.writeAll(",\"domain\":");
    try std.json.Stringify.encodeJsonString(cookie.domain orelse "", .{}, w);
    try w.print(",\"secure\":{},\"httpOnly\":{}", .{ cookie.secure, cookie.http_only });
    if (cookie.expiry_time) |ms| try w.print(",\"expiry\":{d}", .{@divFloor(ms, 1000)});
    try w.print(",\"sameSite\":\"{s}\"}}", .{switch (cookie.same_site) {
        .strict => "Strict",
        .lax, .unset => "Lax",
        .none => "None",
    }});
}

// ============================================================================
// 12.4.9-12.4.10: computed role and label
// ============================================================================

/// Get Computed Role and Get Computed Label: the role is the accessibility
/// tree's, as the Accessibility domain answers getPartialAXTree
/// (chromedriver's source); the label is AccName, the browser majority's
/// (accessibility_tree.webdriverLabel) - both with HTML's answers for focus,
/// inertness and disabledness (lane a11y1).
pub fn computedAccessibility(remote: *RemoteEnd, role: bool, reference: []const u8, completion: Completion) void {
    // Step 1.
    _ = remote.currentBrowsingContext() orelse return remote_end.failWith(completion, no_such_window);
    // Step 3: "get a known element".
    const element = switch (remote.knownElement(reference)) {
        .node => |node| node,
        .failure => |f| return remote_end.failWith(completion, f),
    };
    var arena_state = std.heap.ArenaAllocator.init(remote.allocator);
    defer arena_state.deinit();
    const tree = dom.accessibility_tree;
    const options = html.accessibility_host.options;
    const answer = (if (role)
        tree.webdriverRole(arena_state.allocator(), element, options)
    else
        tree.webdriverLabel(arena_state.allocator(), element, options)) catch return remote_end.failWith(completion, out_of_memory);
    var out: std.Io.Writer.Allocating = .init(remote.allocator);
    defer out.deinit();
    std.json.Stringify.encodeJsonString(answer, .{}, &out.writer) catch return remote_end.failWith(completion, out_of_memory);
    remote_end.succeedWith(completion, out.written());
}

// ============================================================================
// Permissions B.1.1: Set Permission
// ============================================================================

/// The Set Permission extension command (POST /session/{session id}/
/// permissions), on the current browsing context: steps 1-6 now, step 7's
/// wait - every target's change notification task has run or been dropped -
/// on a timer (`PermissionWait`).
pub fn setPermission(remote: *RemoteEnd, parameters: std.json.Value, completion: Completion) void {
    const wanted = switch (WantedPermission.of(parameters)) {
        .wanted => |its| its,
        .failure => |failure| return remote_end.failWith(completion, failure),
    };
    switch (keyOf(remote, wanted.descriptor)) {
        .failure => |failure| remote_end.failWith(completion, failure),
        .key => |key| {
            defer key.allocator.free(key.text);
            setPermissionOf(remote, key.text, wanted.descriptor, wanted.state, completion);
        },
    }
}

/// Generate Test Report (Reporting 7.1).
pub fn generateTestReport(remote: *RemoteEnd, parameters: std.json.Value, completion: Completion) void {
    // Step 1.
    const object = switch (parameters) {
        .object => |o| o,
        else => return remote_end.failWith(completion, invalid("the parameters are not an object")),
    };
    // Steps 2 and 3, and step 6: both are a DOMString.
    const message = switch (object.get("message") orelse return remote_end.failWith(completion, invalid("message is missing"))) {
        .string => |s| s,
        else => return remote_end.failWith(completion, invalid("message is not a string")),
    };
    const group: ?[]const u8 = if (object.get("group")) |value| switch (value) {
        .string => |s| s,
        else => return remote_end.failWith(completion, invalid("group is not a string")),
    } else null;
    // Step 4. (Step 5, the user prompts, is before every command of a page: commands.zig.)
    const context = remote.currentBrowsingContext() orelse return remote_end.failWith(completion, no_such_window);
    const window_instance: *Instance = @ptrCast(@alignCast(context.getActiveWindow() orelse return remote_end.failWith(completion, no_such_window)));
    // Steps 7 to 11.
    dom.reporting.generateTest(window_instance, message, group) catch return remote_end.failWith(completion, out_of_memory);
    remote_end.succeedWith(completion, "null");
}

/// Set Permission's steps 1-4: the parameters, the descriptor of the matching type, the state.
pub const WantedPermission = struct {
    descriptor: permissions.PermissionDescriptor,
    state: permissions.PermissionState,

    pub fn of(parameters: std.json.Value) union(enum) { wanted: WantedPermission, failure: Failure } {
        const object = switch (parameters) {
            .object => |o| o,
            else => return .{ .failure = invalid("the parameters are not an object") },
        };
        const descriptor = parseDescriptorValue(object.get("descriptor")) orelse return .{ .failure = invalid("invalid permission descriptor") };
        const state = switch (object.get("state") orelse return .{ .failure = invalid("state is missing") }) {
            .string => |s| permissions.PermissionState.fromString(s) orelse return .{ .failure = invalid("state is no permission state") },
            else => return .{ .failure = invalid("state is not a string") },
        };
        return .{ .wanted = .{ .descriptor = descriptor, .state = state } };
    }
};

/// Steps 5-6: the current browsing context's settings, whose top-level origin keys the Browser's
/// store. The text is OWNED by `allocator`.
fn keyOf(remote: *RemoteEnd, descriptor: permissions.PermissionDescriptor) union(enum) { key: struct { text: []u8, allocator: std.mem.Allocator }, failure: Failure } {
    const context = remote.currentBrowsingContext() orelse return .{ .failure = no_such_window };
    const window_instance: *Instance = @ptrCast(@alignCast(context.getActiveWindow() orelse return .{ .failure = no_such_window }));
    const key = permissionKeyForWindow(window_instance, descriptor) catch return .{ .failure = out_of_memory };
    return if (key) |text| .{ .key = .{ .text = text, .allocator = window_instance.ctx.allocator } } else .{ .failure = invalid("the current browsing context has no permission key") };
}

/// Set Permission on a page that has a process of its own, whose permissions the browser's process
/// has: the key, as a JSON string, for it to set (`permissionHeard`).
pub fn permissionKey(remote: *RemoteEnd, parameters: std.json.Value, completion: Completion) void {
    const wanted = switch (WantedPermission.of(parameters)) {
        .wanted => |its| its,
        .failure => |failure| return remote_end.failWith(completion, failure),
    };
    switch (keyOf(remote, wanted.descriptor)) {
        .failure => |failure| remote_end.failWith(completion, failure),
        .key => |key| {
            defer key.allocator.free(key.text);
            const json = std.json.Stringify.valueAlloc(remote.allocator, key.text, .{}) catch return remote_end.failWith(completion, out_of_memory);
            defer remote.allocator.free(json);
            remote_end.succeedWith(completion, json);
        },
    }
}

/// The browser's process has set what it was given `key` for: the page has heard so once this is
/// answered, and its PermissionStatus objects have fired (step 7).
pub fn permissionHeard(remote: *RemoteEnd, key: []const u8, completion: Completion) void {
    const store = remote.browser.scope.of(permissions.BrowserStore) catch return remote_end.failWith(completion, out_of_memory);
    if (store.away) |away| away.catchUp(key);
    const context = remote.currentBrowsingContext() orelse return remote_end.failWith(completion, no_such_window);
    const window_instance: *Instance = @ptrCast(@alignCast(context.getActiveWindow() orelse return remote_end.failWith(completion, no_such_window)));
    const sink = window_instance.ctx.task_sink orelse return remote_end.succeedWith(completion, "null");
    // Behind the tasks that tell them.
    const Behind = struct {
        allocator: std.mem.Allocator,
        completion: Completion,

        fn run(data: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(data.?));
            defer self.allocator.destroy(self);
            remote_end.succeedWith(self.completion, "null");
        }
    };
    const behind = remote.allocator.create(Behind) catch return remote_end.failWith(completion, out_of_memory);
    behind.* = .{ .allocator = remote.allocator, .completion = completion };
    _ = sink.post(.{ .run = Behind.run, .drop = Behind.run, .data = behind, .source = .permissions });
}

/// What the command before had the page queue - a click on `javascript:window.close()` does - has run
/// once this is answered: the windows' commands are the browser's side's, which hears of it by then.
pub fn settle(remote: *RemoteEnd, completion: Completion) void {
    const context = remote.currentBrowsingContext() orelse return remote_end.failWith(completion, no_such_window);
    const top: *Instance = @ptrCast(@alignCast(context.getTop().getActiveWindow() orelse return remote_end.failWith(completion, no_such_window)));
    const sink = top.ctx.task_sink orelse return remote_end.succeedWith(completion, "null");
    const Settling = struct {
        allocator: std.mem.Allocator,
        completion: Completion,
        sink: *runtime.TaskSink,
        top: *Instance,
        generation: u64,
        /// The task that this one came behind may have queued another, and that one a third.
        turns: u8 = 2,
        /// A window that is closing goes a task or two later. (One whose page asks its user first stays.)
        closing_turns: u8 = 100,

        fn run(data: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(data.?));
            const is_closing = runtime.SlabAllocator.generationOf(self.top) == self.generation and (interfaces.Window.get_closed(self.top) catch false);
            if (is_closing and self.closing_turns != 0) {
                self.closing_turns -= 1;
                return self.post();
            }
            if (!is_closing and self.turns != 0) {
                self.turns -= 1;
                return self.post();
            }
            answer(data);
        }

        fn post(self: *@This()) void {
            _ = self.sink.post(.{ .run = run, .drop = answer, .data = self, .source = .internal });
        }

        fn answer(data: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(data.?));
            defer {
                self.sink.release();
                self.allocator.destroy(self);
            }
            remote_end.succeedWith(self.completion, "null");
        }
    };
    const settling = remote.allocator.create(Settling) catch return remote_end.failWith(completion, out_of_memory);
    settling.* = .{ .allocator = remote.allocator, .completion = completion, .sink = sink.retain(), .top = top, .generation = runtime.SlabAllocator.generationOf(top) };
    settling.post();
}

/// The permission of `key` is `state` for `remote`'s browser, and `completion` hears of it once
/// the page has.
pub fn setPermissionOf(remote: *RemoteEnd, key: []const u8, descriptor: permissions.PermissionDescriptor, state: permissions.PermissionState, completion: Completion) void {
    const its_store = remote.browser.scope.of(permissions.BrowserStore) catch return remote_end.failWith(completion, out_of_memory);
    const away = its_store.away orelse {
        const batch = (remote.permissions orelse its_store).set(key, descriptor, state) catch return remote_end.failWith(completion, out_of_memory);
        return PermissionWait.start(remote, batch, completion);
    };
    // The browser's process says it to this one, whose copy tells the page: its tasks are the ones to wait for.
    const batch = its_store.gather() catch return remote_end.failWith(completion, out_of_memory);
    const said = (remote.permissions orelse its_store).set(key, descriptor, state);
    if (said) |its| its.release() else |_| {}
    away.catchUp(key);
    its_store.gathered();
    if (std.meta.isError(said)) {
        batch.release();
        return remote_end.failWith(completion, out_of_memory);
    }
    PermissionWait.start(remote, batch, completion);
}

/// Permissions B.1.1 step 4: the descriptor converted to the "permission
/// descriptor type matching" its name - the names a WebDriver remote end
/// sets (permissions.automation.setPermissionName, GH #205), with the
/// members of the types that have them.
pub fn parseDescriptorValue(value: ?std.json.Value) ?permissions.PermissionDescriptor {
    const object = switch (value orelse return null) {
        .object => |o| o,
        else => return null,
    };
    const name_text = switch (object.get("name") orelse return null) {
        .string => |s| s,
        else => return null,
    };
    const name = permissions.automation.setPermissionName(name_text) orelse return null;
    const flag = struct {
        fn get(o: std.json.ObjectMap, member: []const u8) bool {
            return switch (o.get(member) orelse return false) {
                .bool => |b| b,
                else => false,
            };
        }
    }.get;
    return switch (name) {
        .midi => permissions.PermissionDescriptor.midi(flag(object, "sysex")),
        .camera => permissions.PermissionDescriptor.camera(flag(object, "panTiltZoom")),
        .push => permissions.PermissionDescriptor.push(flag(object, "userVisibleOnly")),
        else => permissions.PermissionDescriptor.simple(name),
    };
}

/// The permission key of `window`'s settings: its top-level origin, and for
/// storage-access (Storage Access 4) the pair of the top-level and requester
/// sites. OWNED by the window's realm's allocator.
fn permissionKeyForWindow(window_instance: *Instance, descriptor: permissions.PermissionDescriptor) error{OutOfMemory}!?[]u8 {
    const global_settings = dom.global_settings;
    const allocator = window_instance.ctx.allocator;
    const top = (try global_settings.topLevelOriginOf(window_instance)) orelse return null;
    if (descriptor.name != .storage_access) return top;
    defer allocator.free(top);
    const settings = global_settings.of(window_instance) orelse return null;
    const origin = settings.origin(window_instance) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else null;
    defer allocator.free(origin);
    const top_site = html.agent_clusters.siteOf(allocator, top) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else null;
    defer allocator.free(top_site);
    const requester_site = html.agent_clusters.siteOf(allocator, origin) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else null;
    defer allocator.free(requester_site);
    return try std.mem.concat(allocator, u8, &.{ top_site, "\x00", requester_site });
}

/// Set Permission's step 7: the command answers once every target task of
/// the change has run or been dropped (the batch is done), looked at again
/// each millisecond.
pub const PermissionWait = struct {
    remote: *RemoteEnd,
    completion: Completion,
    batch: *permissions.ChangeBatch,
    timer: runtime.TimerInterface,
    timer_id: ?runtime.TimerId = null,

    pub fn start(remote: *RemoteEnd, batch: *permissions.ChangeBatch, completion: Completion) void {
        if (batch.isDone()) {
            batch.release();
            return remote_end.succeedWith(completion, "null");
        }
        const timer = remote.timers() orelse {
            batch.release();
            return remote_end.succeedWith(completion, "null");
        };
        const self = remote.allocator.create(PermissionWait) catch {
            batch.release();
            return remote_end.failWith(completion, out_of_memory);
        };
        self.* = .{ .remote = remote, .completion = completion, .batch = batch, .timer = timer };
        remote.permission_waits.append(remote.allocator, self) catch {
            batch.release();
            remote.allocator.destroy(self);
            return remote_end.failWith(completion, out_of_memory);
        };
        self.timer_id = timer.setTimeout(1, &fire, self);
    }

    fn fire(data: ?*anyopaque) void {
        const self: *PermissionWait = @ptrCast(@alignCast(data.?));
        self.timer_id = null;
        if (!self.batch.isDone()) {
            self.timer_id = self.timer.setTimeout(1, &fire, self);
            return;
        }
        const completion = self.completion;
        self.end();
        remote_end.succeedWith(completion, "null");
    }

    /// The remote end ends: the wait stops, answered. A worker's queued
    /// delivery owns its own share of the batch and may end after this.
    pub fn cancel(self: *PermissionWait) void {
        const completion = self.completion;
        self.end();
        remote_end.failWith(completion, .{ .code = .unknown_error, .message = "the session ended" });
    }

    fn end(self: *PermissionWait) void {
        const remote = self.remote;
        if (self.timer_id) |id| _ = self.timer.clearTimeout(id);
        self.timer_id = null;
        for (remote.permission_waits.items, 0..) |item, i| {
            if (item != self) continue;
            _ = remote.permission_waits.swapRemove(i);
            break;
        }
        self.batch.release();
        remote.allocator.destroy(self);
    }
};

// ============================================================================
// WebAuthn 11.3-11.10: the WebDriver extension commands
// ============================================================================

pub const WebAuthnCommand = enum {
    add_virtual_authenticator,
    remove_virtual_authenticator,
    add_credential,
    get_credentials,
    remove_credential,
    remove_all_credentials,
    set_user_verified,
    set_credential_properties,
};

/// Run WebAuthn extension command `command` on the current top-level
/// browsing context's tab - its virtual authenticator environment, enabled
/// first as chromedriver's ExecuteWebAuthnCommand enables it
/// (credentials.automation).
pub fn webauthn(remote: *RemoteEnd, command: WebAuthnCommand, authenticator_id: []const u8, credential_id: []const u8, parameters: std.json.Value, completion: Completion) void {
    const allocator = remote.allocator;
    const top = remote.openContextById(remote.top orelse return remote_end.failWith(completion, no_such_window)) orelse
        return remote_end.failWith(completion, no_such_window);
    const state = (credentials.client.tabStateOfTab(remote.browser.scope, top.id) catch return remote_end.failWith(completion, out_of_memory)) orelse
        return remote_end.failWith(completion, no_such_window);
    switch (command) {
        .add_virtual_authenticator, .add_credential, .set_user_verified, .set_credential_properties => switch (parameters) {
            .object => {},
            else => return remote_end.failWith(completion, invalid("the request body is not a JSON object")),
        },
        else => {},
    }
    const random = credentials.client.random;
    const automation = credentials.automation;
    const outcome = switch (command) {
        .add_virtual_authenticator => automation.addVirtualAuthenticator(allocator, state, random, parameters),
        .remove_virtual_authenticator => automation.removeVirtualAuthenticator(allocator, state, random, authenticator_id),
        .add_credential => automation.addCredential(allocator, state, random, authenticator_id, parameters),
        .get_credentials => automation.getCredentials(allocator, state, random, authenticator_id),
        .remove_credential => automation.removeCredential(allocator, state, random, authenticator_id, credential_id),
        .remove_all_credentials => automation.removeAllCredentials(allocator, state, random, authenticator_id),
        .set_user_verified => automation.setUserVerified(allocator, state, random, authenticator_id, parameters),
        .set_credential_properties => automation.setCredentialProperties(allocator, state, random, authenticator_id, credential_id, parameters),
    } catch return remote_end.failWith(completion, out_of_memory);
    defer outcome.deinit(allocator);
    switch (outcome) {
        .failure => |f| remote_end.failWith(completion, .{ .code = switch (f.code) {
            .invalid_argument => .invalid_argument,
            .unsupported_operation => .unsupported_operation,
        }, .message = f.message }),
        .success => |data| remote_end.succeedWith(completion, data),
    }
}
