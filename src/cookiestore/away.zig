//! The cookies of a page's process (GitHub #691, docs/research/a-process-for-each-page.md):
//! it has none. Its jar asks the browser's process, which has the jar of the page's browser
//! context (`CookieJar.away`), and what that jar tells of its changes comes back.
//!
//! What crosses are whole steps of the standards, not cookies: the line that a
//! `Set-Cookie` header or document.cookie was, with what is known of its request; what
//! cookieStore.set() was given; the URL whose cookies are asked for. So what a page may set
//! or see is decided where the jar is, by the one code that decides it in one process,
//! and a cookie that script may not see is never sent to a page's process because its
//! script asked.
//!
//! TODO(#691, the network's cookies): a page's process still makes its requests' `Cookie`
//! headers, so it may ask for those cookies too (`Retrieval.is_http`), and says what its
//! responses set. Both end when the browser's process makes and reads those headers.
//!
//! A read and a write each cost the way there and back, which the page's thread waits
//! for. Firefox (CookieServiceChild) and Safari (WebCookieCache) keep a copy in the
//! page's process, Chrome asks (RestrictedCookieManager) and is spared most questions by a version
//! number in memory that both processes see.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ipc = @import("ipc");
const algorithms = @import("algorithms.zig");
const http_integration = @import("http_integration.zig");
const jar_mod = @import("jar.zig");
const cookie_mod = @import("cookie.zig");
const ChangeType = @import("change_observer.zig").ChangeType;
const Cookie = cookie_mod.Cookie;
const CookieJar = jar_mod.CookieJar;
const CookieListItem = cookie_mod.CookieListItem;
const PartitionKey = cookie_mod.PartitionKey;
const RetrieveOptions = jar_mod.RetrieveOptions;
const SetCookieOptions = algorithms.SetCookieOptions;
const StoreOptions = http_integration.StoreOptions;
const StoreResult = http_integration.StoreResult;

const log = std.log.scoped(.cookie_jar);

const Partition = struct {
    top_level_site: []const u8,
    has_cross_site_ancestor: bool,

    fn of(key: ?PartitionKey) ?Partition {
        const its = key orelse return null;
        return .{ .top_level_site = its.top_level_site, .has_cross_site_ancestor = its.has_cross_site_ancestor };
    }

    fn keyOf(self: ?Partition) ?PartitionKey {
        const its = self orelse return null;
        return .{ .top_level_site = its.top_level_site, .has_cross_site_ancestor = its.has_cross_site_ancestor };
    }
};

/// RetrieveOptions, but for who has the memory.
const Retrieval = struct {
    host: []const u8,
    path: []const u8,
    is_http: bool,
    is_secure: bool,
    same_site: jar_mod.SameSiteMode,
    partition: ?Partition,
    name: ?[]const u8,

    fn of(given: RetrieveOptions) Retrieval {
        return .{
            .host = given.host,
            .path = given.path,
            .is_http = given.is_http,
            .is_secure = given.is_secure,
            .same_site = given.same_site,
            .partition = .of(given.partition_key),
            .name = given.name,
        };
    }

    fn options(self: Retrieval) RetrieveOptions {
        return .{
            .host = self.host,
            .path = self.path,
            .is_http = self.is_http,
            .is_secure = self.is_secure,
            .same_site = self.same_site,
            .partition_key = Partition.keyOf(self.partition),
            .name = self.name,
        };
    }
};

const FromPage = union(enum) {
    /// "Retrieve Cookies", then "Serialize Cookies": `Answer.text`.
    header: Retrieval,
    /// The same as a list: `Answer.items`.
    query: Retrieval,
    /// "Parse and Store a Cookie": `Answer.stored`.
    line: struct {
        line: []const u8,
        request_path: []const u8,
        host: []const u8,
        is_secure: bool,
        http_only_allowed: bool,
        allow_non_host_only_cookie_for_public_suffix: bool,
        same_site_strict_or_lax_allowed: bool,
        partition: ?Partition,
        source: ?http_integration.CookieSource,
    },
    /// The Cookie Store API's "set a cookie": `Answer.set`.
    set: struct {
        host: []const u8,
        name: []const u8,
        value: []const u8,
        expires: ?i64,
        max_age: ?i64,
        domain: ?[]const u8,
        path: []const u8,
        url_path: []const u8,
        same_site: cookie_mod.SameSite,
        partitioned: bool,
        partition: ?Partition,
        cross_site: bool,
        replaces_only: ?cookie_mod.SameSite,
        source: ?http_integration.CookieSource,
    },
    /// "Clear cookies for origin": `Answer.cleared`.
    clear_site: struct { url: []const u8, partition: ?Partition },
    /// Whether what changes is to be said (`Changed`). Not answered.
    hear: bool,
};

const Answer = union(enum) {
    text: []const u8,
    items: []const Item,
    stored: StoreResult,
    set: Set,
    cleared: u64,

    const Item = struct { name: []const u8, value: []const u8 };
    const Set = enum { done, no_such_value, no_such_domain, no_such_path, not_secure };
};

/// A cookie that changed, as script may know of it.
const Changed = struct {
    deleted: bool,
    name: []const u8,
    value: []const u8,
    domain: ?[]const u8,
    path: []const u8,
    expiry_time: ?i64,
    creation_time: i64,
    secure: bool,
    same_site: cookie_mod.SameSite,
    host_only: bool,
    partition: ?Partition,
};

/// The page's end: what the jar of its process has in place of cookies. Any thread but the
/// channel's own.
pub const CookieChannel = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// BORROWED: the process's.
    channel: *ipc.Channel,
    /// Whose hearers are told of what changed, once a Browser has it (`serve`). BORROWED:
    /// it is there as long as the channel runs.
    jar: std.atomic.Value(?*CookieJar) = .init(null),

    /// Before `channel` runs.
    pub fn create(allocator: Allocator, channel: *ipc.Channel) Allocator.Error!*CookieChannel {
        const self = try allocator.create(CookieChannel);
        self.* = .{ .allocator = allocator, .channel = channel };
        channel.listen(.cookies, .{ .context = self, .heard = heard });
        return self;
    }

    /// `channel` runs no more, and nobody has the jar.
    pub fn destroy(self: *CookieChannel) void {
        self.allocator.destroy(self);
    }

    /// `jar` asks here from now on. Before anything reads or writes it.
    pub fn serve(self: *CookieChannel, jar: *CookieJar) void {
        jar.away = self;
        self.jar.store(jar, .release);
    }

    pub const Error = error{ OutOfMemory, BrowserGone };

    /// What the browser's process says to `question`. Its parts stand in `arena`.
    fn ask(self: *CookieChannel, question: FromPage, arena: Allocator) Error!Answer {
        return self.channel.ask(.cookies, FromPage, question, Answer, arena) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            // The process ends now.
            else => error.BrowserGone,
        };
    }

    /// http_integration.generateCookieHeader. OWNED.
    pub fn header(self: *CookieChannel, allocator: Allocator, options: RetrieveOptions) Error![]u8 {
        var arena: std.heap.ArenaAllocator = .init(allocator);
        defer arena.deinit();
        return switch (try self.ask(.{ .header = .of(options) }, arena.allocator())) {
            .text => |text| allocator.dupe(u8, text),
            else => error.BrowserGone,
        };
    }

    /// algorithms.queryCookies, whose `options` these are. OWNED, each item too.
    pub fn query(self: *CookieChannel, allocator: Allocator, options: RetrieveOptions) !std.ArrayListUnmanaged(CookieListItem) {
        var arena: std.heap.ArenaAllocator = .init(allocator);
        defer arena.deinit();
        const items = switch (try self.ask(.{ .query = .of(options) }, arena.allocator())) {
            .items => |items| items,
            else => return error.BrowserGone,
        };
        var result: std.ArrayListUnmanaged(CookieListItem) = .empty;
        errdefer {
            for (result.items) |*item| item.deinit();
            result.deinit(allocator);
        }
        try result.ensureTotalCapacityPrecise(allocator, items.len);
        for (items) |item| result.appendAssumeCapacity(try .init(allocator, item.name, item.value));
        return result;
    }

    /// http_integration.parseAndStoreCookie.
    pub fn storeLine(self: *CookieChannel, allocator: Allocator, line: []const u8, request_path: []const u8, options: StoreOptions) Error!StoreResult {
        var arena: std.heap.ArenaAllocator = .init(allocator);
        defer arena.deinit();
        return switch (try self.ask(.{ .line = .{
            .line = line,
            .request_path = request_path,
            .host = options.host,
            .is_secure = options.is_secure,
            .http_only_allowed = options.http_only_allowed,
            .allow_non_host_only_cookie_for_public_suffix = options.allow_non_host_only_cookie_for_public_suffix,
            .same_site_strict_or_lax_allowed = options.same_site_strict_or_lax_allowed,
            .partition = .of(options.partition),
            .source = options.source,
        } }, arena.allocator())) {
            .stored => |result| result,
            else => error.BrowserGone,
        };
    }

    /// algorithms.setCookie.
    pub fn set(self: *CookieChannel, allocator: Allocator, host: []const u8, options: SetCookieOptions) (algorithms.CookieError || Error)!void {
        var arena: std.heap.ArenaAllocator = .init(allocator);
        defer arena.deinit();
        const answer = switch (try self.ask(.{ .set = .{
            .host = host,
            .name = options.name,
            .value = options.value,
            .expires = options.expires,
            .max_age = options.max_age,
            .domain = options.domain,
            .path = options.path,
            .url_path = options.url_path,
            .same_site = options.same_site,
            .partitioned = options.partitioned,
            .partition = .of(options.partition_key),
            .cross_site = options.cross_site,
            .replaces_only = options.replaces_only,
            .source = options.source,
        } }, arena.allocator())) {
            .set => |answer| answer,
            else => return error.BrowserGone,
        };
        return switch (answer) {
            .done => {},
            .no_such_value => error.ValidationError,
            .no_such_domain => error.DomainError,
            .no_such_path => error.PathError,
            .not_secure => error.SecurityError,
        };
    }

    /// http_integration.clearSiteCookies.
    pub fn clearSite(self: *CookieChannel, allocator: Allocator, url: []const u8, partition: ?PartitionKey) Error!usize {
        var arena: std.heap.ArenaAllocator = .init(allocator);
        defer arena.deinit();
        return switch (try self.ask(.{ .clear_site = .{ .url = url, .partition = .of(partition) } }, arena.allocator())) {
            .cleared => |count| std.math.cast(usize, count) orelse std.math.maxInt(usize),
            else => error.BrowserGone,
        };
    }

    /// Whether somebody in this process hears the jar.
    pub fn hear(self: *CookieChannel, somebody: bool) void {
        _ = self.channel.tell(.cookies, FromPage, .{ .hear = somebody });
    }

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *CookieChannel = @ptrCast(@alignCast(context));
        const jar = self.jar.load(.acquire) orelse return;
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const said = try ipc.wire.decode(message.bytes, arena.allocator(), Changed);
        jar.tellOf(if (said.deleted) .deleted else .changed, &.{
            .name = said.name,
            .value = said.value,
            .domain = said.domain,
            .path = said.path,
            .expiry_time = said.expiry_time,
            .creation_time = said.creation_time,
            .last_access_time = said.creation_time,
            .secure = said.secure,
            .same_site = said.same_site,
            .host_only = said.host_only,
            .partition_key = Partition.keyOf(said.partition),
        });
    }
};

/// The browser's end, on the thread that reads the channel of a page's process: it answers from
/// `jar`, that of the page's browser context.
pub const CookieRelay = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// BORROWED: there after every relay.
    jar: *CookieJar,
    channel: *ipc.Channel,
    hearer: jar_mod.Hearer,
    /// The reading thread's: `hearer` is among the jar's.
    hears: bool = false,

    /// Before `channel` runs. It is let go (`destroy`) once that runs no more.
    pub fn create(allocator: Allocator, jar: *CookieJar, channel: *ipc.Channel) Allocator.Error!*CookieRelay {
        const self = try allocator.create(CookieRelay);
        self.* = .{ .allocator = allocator, .jar = jar, .channel = channel.retain(), .hearer = .{ .hook = .{ .callback = changed, .context = self } } };
        channel.listen(.cookies, .{ .context = self, .heard = heard });
        return self;
    }

    pub fn destroy(self: *CookieRelay) void {
        if (self.hears) self.jar.stopHearing(&self.hearer);
        self.channel.release();
        self.allocator.destroy(self);
    }

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *CookieRelay = @ptrCast(@alignCast(context));
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const question = try ipc.wire.decode(message.bytes, arena, FromPage);
        if (question == .hear) {
            if (message.call != null) return error.Malformed;
            return self.hearChanges(question.hear);
        }
        const call = message.call orelse return error.Malformed;
        const answer = self.answerTo(question, arena) catch |err| {
            log.warn("a page's process was not told of its cookies: {t}", .{err});
            return self.channel.refuse(.cookies, call);
        };
        self.channel.answerWith(.cookies, call, Answer, answer);
    }

    fn answerTo(self: *CookieRelay, question: FromPage, arena: Allocator) !Answer {
        switch (question) {
            .header => |retrieval| return .{ .text = try http_integration.generateCookieHeader(arena, self.jar, retrieval.options()) },
            .query => |q| {
                // The Cookie Store API's: script sees no HttpOnly cookie, whoever says so.
                const cookies = try algorithms.queryCookies(arena, self.jar, q.host, q.path, q.name, q.same_site, Partition.keyOf(q.partition));
                const items = try arena.alloc(Answer.Item, cookies.items.len);
                for (cookies.items, items) |cookie, *item| item.* = .{ .name = cookie.name, .value = cookie.value };
                return .{ .items = items };
            },
            .line => |l| return .{ .stored = try http_integration.parseAndStoreCookie(arena, self.jar, l.line, l.request_path, .{
                .host = l.host,
                .is_secure = l.is_secure,
                .http_only_allowed = l.http_only_allowed,
                .allow_non_host_only_cookie_for_public_suffix = l.allow_non_host_only_cookie_for_public_suffix,
                .same_site_strict_or_lax_allowed = l.same_site_strict_or_lax_allowed,
                .partition = Partition.keyOf(l.partition),
                .source = l.source,
            }) },
            .set => |s| return .{ .set = if (algorithms.setCookie(arena, self.jar, s.host, .{
                .name = s.name,
                .value = s.value,
                .expires = s.expires,
                .max_age = s.max_age,
                .domain = s.domain,
                .path = s.path,
                .url_path = s.url_path,
                .same_site = s.same_site,
                .partitioned = s.partitioned,
                .partition_key = Partition.keyOf(s.partition),
                .cross_site = s.cross_site,
                .replaces_only = s.replaces_only,
                .source = s.source,
            })) .done else |err| switch (err) {
                error.ValidationError => .no_such_value,
                error.DomainError => .no_such_domain,
                error.PathError => .no_such_path,
                error.SecurityError => .not_secure,
                else => |other| return other,
            } },
            .clear_site => |c| return .{ .cleared = try http_integration.clearSiteCookies(arena, self.jar, c.url, Partition.keyOf(c.partition)) },
            .hear => unreachable,
        }
    }

    fn hearChanges(self: *CookieRelay, hears: bool) void {
        if (hears == self.hears) return;
        self.hears = hears;
        if (hears) self.jar.hear(&self.hearer) else self.jar.stopHearing(&self.hearer);
    }

    /// The jar's word of a change, on the thread that made it.
    fn changed(context: ?*anyopaque, change_type: ChangeType, cookie: *const Cookie) void {
        const self: *CookieRelay = @ptrCast(@alignCast(context.?));
        // Nobody in a page's process may see it: no event is told of it.
        if (cookie.http_only) return;
        _ = self.channel.tell(.cookies, Changed, .{
            .deleted = change_type == .deleted,
            .name = cookie.name,
            .value = cookie.value,
            .domain = cookie.domain,
            .path = cookie.path,
            .expiry_time = cookie.expiry_time,
            .creation_time = cookie.creation_time,
            .secure = cookie.secure,
            .same_site = cookie.same_site,
            .host_only = cookie.host_only,
            .partition = .of(cookie.partition_key),
        });
    }
};
