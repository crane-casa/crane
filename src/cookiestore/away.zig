//! The cookies of a page's process (GitHub #691, docs/research/a-process-for-each-page.md):
//! it has none. Its jar asks the browser's process, which has the jar of the page's browser
//! context (`CookieJar.away`), and what that jar tells of its changes comes back.
//!
//! What crosses are whole steps of the standards, not cookies: what document.cookie was
//! set to, what cookieStore.set() was given, the URL whose cookies are asked for. So what a
//! page may set or see is decided where the jar is, by the one code that decides it in one
//! process; and all of it is what script may do - the network's `Cookie` and
//! `Set-Cookie` headers are the browser's process's own (fetch/network/relay.zig) - so a
//! cookie that script may not see never comes to a page's process.
//!
//! What document.cookie said last is kept in the page's process, and said again without a
//! question as long as it is true (`CookieChannel.Kept`): the browser says when it is no longer,
//! on the same stream that everything else comes by which a page could know of the change. So a
//! page never sees older cookies than what has reached it. A write is said and not waited for.
//! (Firefox's CookieServiceChild and Safari's WebCookieCache keep a copy of the cookies in the
//! page's process; Chrome's RestrictedCookieManager is asked, and spared most questions by a
//! version number in memory that both processes see.)

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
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
const platform = @import("platform");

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

/// RetrieveOptions as script has them (`is_http` is false), but for who has the memory.
const Retrieval = struct {
    host: []const u8,
    path: []const u8,
    is_secure: bool,
    same_site: jar_mod.SameSiteMode,
    partition: ?Partition,
    name: ?[]const u8,

    fn of(given: RetrieveOptions) Retrieval {
        return .{
            .host = given.host,
            .path = given.path,
            .is_secure = given.is_secure,
            .same_site = given.same_site,
            .partition = .of(given.partition_key),
            .name = given.name,
        };
    }

    /// Whether the two have one answer. (A name is asked for by the Cookie Store API alone.)
    fn eql(a: *const Retrieval, b: *const Retrieval) bool {
        if (a.is_secure != b.is_secure or a.same_site != b.same_site) return false;
        if (!std.mem.eql(u8, a.host, b.host) or !std.mem.eql(u8, a.path, b.path)) return false;
        const of_a = a.partition orelse return b.partition == null;
        const of_b = b.partition orelse return false;
        return of_a.has_cross_site_ancestor == of_b.has_cross_site_ancestor and std.mem.eql(u8, of_a.top_level_site, of_b.top_level_site);
    }

    fn options(self: Retrieval) RetrieveOptions {
        return .{
            .host = self.host,
            .path = self.path,
            .is_http = false,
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
    /// "Parse and Store a Cookie". Not answered: document.cookie has no answer for a script.
    line: struct {
        line: []const u8,
        request_path: []const u8,
        host: []const u8,
        /// It is of a response that a client has made (`CookieRelay.grant`): no other is the page's
        /// process's to store.
        http_only_allowed: bool,
        is_secure: bool,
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
    /// Whether what changes is to be said (`Changed`). Not answered.
    hear: bool,
    /// Nothing is asked: its answer, `Answer.set`, comes behind whatever was said before it
    /// (`CookieChannel.catchUp`).
    catch_up,
};

const Answer = union(enum) {
    text: Text,
    items: []const Item,
    set: Set,

    /// `number`: this answer's, one more than the last one's (`FromBrowser.stale`). `until_ms`:
    /// when the first of its cookies expires.
    const Text = struct { text: []const u8, number: u64, until_ms: ?i64 };

    const Item = struct { name: []const u8, value: []const u8 };
    const Set = enum { done, no_such_value, no_such_domain, no_such_path, not_secure };
};

const FromBrowser = union(enum) {
    /// No `Answer.Text` up to that number is true any more.
    stale: u64,
    changed: Changed,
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

    lock: std.Io.Mutex = .init,
    /// Under `lock`, as all that follows: the last answers for as many documents as a page's
    /// process reads cookies for by turns, a page's and its frames'.
    kept: [4]?Kept = @splat(null),
    /// Which of them the next answer goes to.
    next: usize = 0,
    /// No answer up to this number is true (`FromBrowser.stale`).
    stale_to: u64 = 0,
    /// How often this process has said that a cookie is to be set: an answer to what was asked
    /// before is not kept, for whoever set one sees it.
    writes: u64 = 0,

    const Kept = struct {
        question: Retrieval,
        answer: Answer.Text,
        /// Of the texts of both.
        arena: std.heap.ArenaAllocator,

        fn holds(self: *const Kept, question: *const Retrieval) bool {
            if (!self.question.eql(question)) return false;
            const until = self.answer.until_ms orelse return true;
            return platform.wallMillis() < until;
        }
    };

    /// Before `channel` runs.
    pub fn create(allocator: Allocator, channel: *ipc.Channel) Allocator.Error!*CookieChannel {
        const self = try allocator.create(CookieChannel);
        self.* = .{ .allocator = allocator, .channel = channel };
        channel.listen(.cookies, .{ .context = self, .heard = heard });
        return self;
    }

    /// `channel` runs no more, and nobody has the jar.
    pub fn destroy(self: *CookieChannel) void {
        self.dropKept(std.math.maxInt(u64));
        self.allocator.destroy(self);
    }

    /// Locked: the answers up to number `last` go.
    fn dropKept(self: *CookieChannel, last: u64) void {
        for (&self.kept) |*slot| if (slot.*) |*kept| if (kept.answer.number <= last) {
            kept.arena.deinit();
            slot.* = null;
        };
    }

    /// This process sets a cookie: what it reads from now on is asked for again.
    fn noteWrite(self: *CookieChannel) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        self.writes += 1;
        self.dropKept(std.math.maxInt(u64));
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

    /// What this process has set is in the browser's jar, and what has changed in that by now is
    /// known here: for who reads or changes that jar himself, beside the channel.
    pub fn catchUp(self: *CookieChannel) void {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        _ = self.ask(.catch_up, arena.allocator()) catch return;
    }

    /// http_integration.generateCookieHeader for script. OWNED.
    pub fn header(self: *CookieChannel, allocator: Allocator, options: RetrieveOptions) Error![]u8 {
        invariant.assert(!options.is_http and options.name == null, @src());
        const question: Retrieval = .of(options);
        const writes = writes: {
            std.Io.Threaded.mutexLockUncancelable(&self.lock);
            defer std.Io.Threaded.mutexUnlock(&self.lock);
            for (&self.kept) |*slot| if (slot.*) |*kept| if (kept.holds(&question)) return allocator.dupe(u8, kept.answer.text);
            break :writes self.writes;
        };
        var arena: std.heap.ArenaAllocator = .init(allocator);
        defer arena.deinit();
        const answer = switch (try self.ask(.{ .header = question }, arena.allocator())) {
            .text => |text| text,
            else => return error.BrowserGone,
        };
        // (No memory: it is asked for again.)
        self.keep(&question, answer, writes) catch {};
        return allocator.dupe(u8, answer.text);
    }

    fn keep(self: *CookieChannel, question: *const Retrieval, answer: Answer.Text, writes: u64) Allocator.Error!void {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        errdefer arena.deinit();
        const own = arena.allocator();
        var kept: Kept = .{ .question = question.*, .answer = answer, .arena = undefined };
        kept.question.host = try own.dupe(u8, question.host);
        kept.question.path = try own.dupe(u8, question.path);
        if (kept.question.partition) |*partition| partition.top_level_site = try own.dupe(u8, partition.top_level_site);
        kept.answer.text = try own.dupe(u8, answer.text);
        kept.arena = arena;
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        // Something changed since it was asked for.
        if (answer.number <= self.stale_to or writes != self.writes) return kept.arena.deinit();
        // One that is asked for again has expired: its place is free.
        const place = for (&self.kept, 0..) |*slot, i| {
            if (slot.*) |*old| if (old.question.eql(question)) break i;
        } else self.next;
        if (place == self.next) self.next = (self.next + 1) % self.kept.len;
        if (self.kept[place]) |*old| old.arena.deinit();
        self.kept[place] = kept;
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

    /// http_integration.parseAndStoreCookie: said, and nobody waits for what becomes of it.
    pub fn storeLine(self: *CookieChannel, line: []const u8, request_path: []const u8, options: StoreOptions) error{BrowserGone}!void {
        self.noteWrite();
        if (!self.channel.tell(.cookies, FromPage, .{ .line = .{
            .line = line,
            .request_path = request_path,
            .host = options.host,
            .http_only_allowed = options.http_only_allowed,
            .is_secure = options.is_secure,
            .allow_non_host_only_cookie_for_public_suffix = options.allow_non_host_only_cookie_for_public_suffix,
            .same_site_strict_or_lax_allowed = options.same_site_strict_or_lax_allowed,
            .partition = .of(options.partition),
            .source = options.source,
        } })) return error.BrowserGone;
    }

    /// algorithms.setCookie.
    pub fn set(self: *CookieChannel, allocator: Allocator, host: []const u8, options: SetCookieOptions) (algorithms.CookieError || Error)!void {
        self.noteWrite();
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

    /// Whether a script of this process hears the jar (CookieJar.wantsChanges).
    pub fn hear(self: *CookieChannel, somebody: bool) void {
        _ = self.channel.tell(.cookies, FromPage, .{ .hear = somebody });
    }

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *CookieChannel = @ptrCast(@alignCast(context));
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const said = switch (try ipc.wire.decode(message.bytes, arena.allocator(), FromBrowser)) {
            .stale => |number| {
                std.Io.Threaded.mutexLockUncancelable(&self.lock);
                defer std.Io.Threaded.mutexUnlock(&self.lock);
                self.stale_to = @max(self.stale_to, number);
                return self.dropKept(number);
            },
            .changed => |said| said,
        };
        const jar = self.jar.load(.acquire) orelse return;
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
    /// A script of the page's process hears of each change (`FromPage.hear`).
    hears: std.atomic.Value(bool) = .init(false),
    /// The number of the last `Answer.Text`. The reading thread's.
    number: u64 = 0,
    /// The same, until a cookie has changed since and the page was told so (`FromBrowser.stale`): a
    /// jar that changes a thousand times is one message for a page that does not ask between.
    /// 0: it was.
    true_yet: std.atomic.Value(u64) = .init(0),
    /// How many cookies of responses the page's process may store yet (`grant`).
    granted: std.atomic.Value(u32) = .init(0),

    /// Before `channel` runs. It is let go (`destroy`) once that runs no more.
    pub fn create(allocator: Allocator, jar: *CookieJar, channel: *ipc.Channel) Allocator.Error!*CookieRelay {
        const self = try allocator.create(CookieRelay);
        self.* = .{ .allocator = allocator, .jar = jar, .channel = channel.retain(), .hearer = .{ .hook = .{ .callback = changed, .context = self } } };
        channel.listen(.cookies, .{ .context = self, .heard = heard });
        jar.hear(&self.hearer);
        return self;
    }

    pub fn destroy(self: *CookieRelay) void {
        self.jar.stopHearing(&self.hearer);
        self.channel.release();
        self.allocator.destroy(self);
    }

    /// A client answers a request of the page's in its server's place, with `count` `Set-Cookie`
    /// headers: those are the page's process's to say. All others of responses are stored where they
    /// come in (fetch/network/relay.zig), and one that a page says by itself is a script's. Any
    /// thread, before the answer goes to the page.
    pub fn grant(self: *CookieRelay, count: u32) void {
        _ = self.granted.fetchAdd(count, .acq_rel);
    }

    fn takeGrant(self: *CookieRelay) bool {
        var left = self.granted.load(.acquire);
        while (left != 0) left = self.granted.cmpxchgWeak(left, left - 1, .acq_rel, .acquire) orelse return true;
        return false;
    }

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *CookieRelay = @ptrCast(@alignCast(context));
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const question = try ipc.wire.decode(message.bytes, arena, FromPage);
        const call = message.call orelse return switch (question) {
            .hear => |hears| self.hears.store(hears, .release),
            .line => |l| {
                // (What is refused is refused in silence, as document.cookie's setter has it.)
                _ = http_integration.parseAndStoreCookie(arena, self.jar, l.line, l.request_path, .{
                    .host = l.host,
                    .is_secure = l.is_secure,
                    .http_only_allowed = l.http_only_allowed and self.takeGrant(),
                    .allow_non_host_only_cookie_for_public_suffix = l.allow_non_host_only_cookie_for_public_suffix,
                    .same_site_strict_or_lax_allowed = l.same_site_strict_or_lax_allowed,
                    .partition = Partition.keyOf(l.partition),
                    .source = l.source,
                }) catch |err| log.warn("a page's cookie was not kept: {t}", .{err});
            },
            else => error.Malformed,
        };
        const answer = self.answerTo(question, arena) catch |err| {
            log.warn("a page's process was not told of its cookies: {t}", .{err});
            return self.channel.refuse(.cookies, call);
        };
        self.channel.answerWith(.cookies, call, Answer, answer);
    }

    fn answerTo(self: *CookieRelay, question: FromPage, arena: Allocator) !Answer {
        switch (question) {
            .header => |retrieval| {
                self.number += 1;
                // First, so that whatever changes from here on is said (`changed`).
                self.true_yet.store(self.number, .release);
                var options = retrieval.options();
                options.memory = arena;
                const cookies = cookies: {
                    self.jar.lock();
                    defer self.jar.unlock();
                    break :cookies try self.jar.retrieve(options);
                };
                var until: ?i64 = null;
                for (cookies.items) |cookie| if (cookie.expiry_time) |at| {
                    until = @min(at, until orelse at);
                };
                return .{ .text = .{ .text = try http_integration.serializeCookies(arena, cookies.items), .number = self.number, .until_ms = until } };
            },
            .query => |q| {
                // The Cookie Store API's: script sees no HttpOnly cookie, whoever says so.
                const cookies = try algorithms.queryCookies(arena, self.jar, q.host, q.path, q.name, q.same_site, Partition.keyOf(q.partition));
                const items = try arena.alloc(Answer.Item, cookies.items.len);
                for (cookies.items, items) |cookie, *item| item.* = .{ .name = cookie.name, .value = cookie.value };
                return .{ .items = items };
            },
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
            .catch_up => return .{ .set = .done },
            // These ask nothing.
            .hear, .line => return error.Unexpected,
        }
    }

    /// The jar's word of a change, on the thread that made it.
    fn changed(context: ?*anyopaque, change_type: ChangeType, cookie: *const Cookie) void {
        const self: *CookieRelay = @ptrCast(@alignCast(context.?));
        const last = self.true_yet.swap(0, .acq_rel);
        if (last != 0) _ = self.channel.tell(.cookies, FromBrowser, .{ .stale = last });
        // One that nobody in a page's process may see: no event is told of it. (It may have
        // taken the place of one that script saw, so what was read before is not true.)
        if (cookie.http_only or !self.hears.load(.acquire)) return;
        _ = self.channel.tell(.cookies, FromBrowser, .{ .changed = .{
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
        } });
    }
};
