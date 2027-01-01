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
//!
//! A read behind a write of the page's own asks, for the page's process does not know what
//! becomes of a line: it applies none of the rules for cookies, and learns of no cookie that
//! script may not see. But where the browser has taken a line, and nothing else has changed since,
//! it takes the same line with another value too. So a line that repeats one of the last in all but
//! the value (`shapeOf`) changes the copy, at the place that the browser gave with its answer
//! (`Place`), and nothing is asked. The browser applies its rules to that line as to any other, and
//! says that the copy is not true if it did anything else with it (`CookieRelay.store`).
//!
//! (Firefox's CookieServiceChild and Safari's WebCookieCache keep the cookies in the page's process
//! and apply the rules there too, so the first of them knows the names of those that script may not
//! see. Chrome's cookie_jar.cc asks behind each write, and is spared the other questions by a number
//! in memory that both processes see. Read December 28, 2026.)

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
    /// Of who asks (`PartitionKey.has_storage_access`).
    has_storage_access: bool = false,

    fn of(key: ?PartitionKey) ?Partition {
        const its = key orelse return null;
        return .{ .top_level_site = its.top_level_site, .has_cross_site_ancestor = its.has_cross_site_ancestor, .has_storage_access = its.has_storage_access };
    }

    fn keyOf(self: ?Partition) ?PartitionKey {
        const its = self orelse return null;
        return .{ .top_level_site = its.top_level_site, .has_cross_site_ancestor = its.has_cross_site_ancestor, .has_storage_access = its.has_storage_access };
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
        return of_a.has_cross_site_ancestor == of_b.has_cross_site_ancestor and of_a.has_storage_access == of_b.has_storage_access and std.mem.eql(u8, of_a.top_level_site, of_b.top_level_site);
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

/// What "Parse and Store a Cookie" is given.
const Line = struct {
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

    fn of(line: []const u8, request_path: []const u8, given: StoreOptions) Line {
        return .{
            .line = line,
            .request_path = request_path,
            .host = given.host,
            .http_only_allowed = given.http_only_allowed,
            .is_secure = given.is_secure,
            .allow_non_host_only_cookie_for_public_suffix = given.allow_non_host_only_cookie_for_public_suffix,
            .same_site_strict_or_lax_allowed = given.same_site_strict_or_lax_allowed,
            .partition = .of(given.partition),
            .source = given.source,
        };
    }

    /// `is_granted`: `CookieRelay.takeGrant`.
    fn options(self: *const Line, is_granted: bool) StoreOptions {
        return .{
            .host = self.host,
            .is_secure = self.is_secure,
            .http_only_allowed = self.http_only_allowed and is_granted,
            .allow_non_host_only_cookie_for_public_suffix = self.allow_non_host_only_cookie_for_public_suffix,
            .same_site_strict_or_lax_allowed = self.same_site_strict_or_lax_allowed,
            .partition = Partition.keyOf(self.partition),
            .source = self.source,
        };
    }

    /// All of it that the browser decides by, but the value; null for a cookie without a name, whose value
    /// decides too ("Store a Cookie" step 17). A hash: for two lines with one the browser would find that the
    /// second made another cookie, and say so.
    fn shapeOf(self: *const Line, parts: http_integration.Parts) ?u64 {
        if (parts.name.len == 0) return null;
        var rest = self.*;
        rest.line = "";
        var hash: std.hash.Wyhash = .init(0);
        std.hash.autoHashStrat(&hash, .{ parts.name, parts.attributes, rest }, .Deep);
        return hash.final();
    }
};

/// So many of a page's last lines are remembered at both ends: as many cookies can it set by turns, and ask for
/// each once.
const most_lines = 16;

/// Which of the page's lines has made one of the cookies in a text, whose value is `len` bytes from `start`.
const Place = struct { line: u64, start: u32, len: u32 };

const FromPage = union(enum) {
    /// "Retrieve Cookies", then "Serialize Cookies": `Answer.text`.
    header: Retrieval,
    /// The same as a list: `Answer.items`.
    query: Retrieval,
    /// "Parse and Store a Cookie". Not answered: document.cookie has no answer for a script.
    line: struct {
        said: Line,
        /// The first line has 1, and each new one the next.
        number: u64,
        /// It is no new one: `number` was the same but for the value, and the page has put this value into the
        /// text with this number, the only one that it has. Null: it has none.
        copy: ?u64,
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
    /// `CookieJar.blocks`: `Answer.blocked`.
    blocks: struct { user: Partition, host: []const u8 },
    /// Nothing is asked: its answer, `Answer.set`, comes behind whatever was said before it
    /// (`CookieChannel.catchUp`).
    catch_up,
};

const Answer = union(enum) {
    text: Text,
    items: []const Item,
    set: Set,
    blocked: bool,

    /// `number`: this answer's, one more than the last one's (`FromBrowser.stale`). `until_ms`:
    /// when the first of its cookies expires. `places`: which of them are the page's own, as it left them.
    const Text = struct { text: []const u8, number: u64, until_ms: ?i64, places: []const Place };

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
    /// The number of the last new line, and the last ones, each at its number's place.
    lines: u64 = 0,
    said: [most_lines]Said = @splat(.{}),

    const Said = struct { number: u64 = 0, shape: ?u64 = null };

    const Kept = struct {
        question: Retrieval,
        /// What the browser said, and what this process has set since by lines that it had said before.
        text: std.ArrayListUnmanaged(u8),
        number: u64,
        /// The end of the first of its cookies that has one. A line that is repeated gives its cookie another end, which
        /// is no earlier: `Max-Age` counts from now, and `Expires` is the same. So at worst it is asked for too early.
        /// (With a clock that was set back it is earlier, and the browser says so.)
        until_ms: ?i64,
        /// The places in `text` of cookies that the lines of `shapes` have made.
        places: []Place,
        shapes: []u64,
        /// Of all but `text`.
        arena: std.heap.ArenaAllocator,

        fn holds(self: *const Kept, question: *const Retrieval) bool {
            return self.question.eql(question) and self.isTrue();
        }

        fn isTrue(self: *const Kept) bool {
            const until = self.until_ms orelse return true;
            return platform.wallMillis() < until;
        }

        /// The cookie that a line of `shape` has made has `value` now: the number of that line, or null: none has.
        fn put(self: *Kept, allocator: Allocator, shape: u64, value: []const u8) Allocator.Error!?u64 {
            const place = &self.places[std.mem.indexOfScalar(u64, self.shapes, shape) orelse return null];
            try self.text.replaceRange(allocator, place.start, place.len, value);
            const len = std.math.lossyCast(u32, value.len);
            for (self.places) |*other| if (other.start > place.start) {
                other.start = other.start - place.len + len;
            };
            place.len = len;
            return place.line;
        }

        fn deinit(self: *Kept, allocator: Allocator) void {
            self.text.deinit(allocator);
            self.arena.deinit();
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
        for (&self.kept) |*slot| if (slot.*) |*kept| if (kept.number <= last) {
            kept.deinit(self.allocator);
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

    /// CookieJar.blocks.
    pub fn blocks(self: *CookieChannel, user: PartitionKey, host: []const u8) Error!bool {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        return switch (try self.ask(.{ .blocks = .{ .user = Partition.of(user).?, .host = host } }, arena.allocator())) {
            .blocked => |is_blocked| is_blocked,
            else => error.BrowserGone,
        };
    }

    /// http_integration.generateCookieHeader for script. OWNED.
    pub fn header(self: *CookieChannel, allocator: Allocator, options: RetrieveOptions) Error![]u8 {
        invariant.assert(!options.is_http and options.name == null, @src());
        const question: Retrieval = .of(options);
        const writes = writes: {
            std.Io.Threaded.mutexLockUncancelable(&self.lock);
            defer std.Io.Threaded.mutexUnlock(&self.lock);
            for (&self.kept) |*slot| if (slot.*) |*kept| if (kept.holds(&question)) return allocator.dupe(u8, kept.text.items);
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
        var kept: Kept = .{
            .question = question.*,
            .text = .empty,
            .number = answer.number,
            .until_ms = answer.until_ms,
            .places = try own.dupe(Place, answer.places),
            .shapes = try own.alloc(u64, answer.places.len),
            .arena = undefined,
        };
        kept.question.host = try own.dupe(u8, question.host);
        kept.question.path = try own.dupe(u8, question.path);
        if (kept.question.partition) |*partition| partition.top_level_site = try own.dupe(u8, partition.top_level_site);
        try kept.text.appendSlice(self.allocator, answer.text);
        kept.arena = arena;
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        // Something changed since it was asked for.
        if (answer.number <= self.stale_to or writes != self.writes) return kept.deinit(self.allocator);
        // (All that the browser has not forgotten has not been forgotten here: no line was said since.)
        var known: usize = 0;
        for (answer.places) |place| {
            const line = self.said[place.line % most_lines];
            if (line.number != place.line) continue;
            kept.shapes[known] = line.shape orelse continue;
            kept.places[known] = place;
            known += 1;
        }
        kept.shapes.len = known;
        kept.places.len = known;
        // One that is asked for again has expired: its place is free.
        const place = for (&self.kept, 0..) |*slot, i| {
            if (slot.*) |*old| if (old.question.eql(question)) break i;
        } else self.next;
        if (place == self.next) self.next = (self.next + 1) % self.kept.len;
        if (self.kept[place]) |*old| old.deinit(self.allocator);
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

    /// http_integration.parseAndStoreCookie: said, and nobody waits for what becomes of it. `parts` are the line's.
    pub fn storeLine(self: *CookieChannel, line: []const u8, parts: http_integration.Parts, request_path: []const u8, options: StoreOptions) error{BrowserGone}!void {
        const said: Line = .of(line, request_path, options);
        const shape = said.shapeOf(parts);
        const noted: Noted = noted: {
            std.Io.Threaded.mutexLockUncancelable(&self.lock);
            defer std.Io.Threaded.mutexUnlock(&self.lock);
            self.writes += 1;
            if (shape) |known| if (self.repeat(known, parts.value)) |repeated| break :noted repeated;
            self.dropKept(std.math.maxInt(u64));
            self.lines += 1;
            self.said[self.lines % most_lines] = .{ .number = self.lines, .shape = shape };
            break :noted .{ .number = self.lines, .copy = null };
        };
        if (!self.channel.tell(.cookies, FromPage, .{ .line = .{ .said = said, .number = noted.number, .copy = noted.copy } })) return error.BrowserGone;
    }

    /// `FromPage.line` has what the two are.
    const Noted = struct { number: u64, copy: ?u64 };

    /// Locked: a line of `shape` is said with `value`. Where one was said before and its cookie is in the last answer, that
    /// has the value now, and is the only answer that stays. Null: it is a new line.
    fn repeat(self: *CookieChannel, shape: u64, value: []const u8) ?Noted {
        var last: ?*Kept = null;
        for (&self.kept) |*slot| if (slot.*) |*kept| if (last == null or kept.number > last.?.number) {
            last = kept;
        };
        const kept = last orelse return null;
        if (!kept.isTrue()) return null;
        const line = (kept.put(self.allocator, shape, value) catch null) orelse return null;
        self.dropKept(kept.number - 1);
        return .{ .number = line, .copy = kept.number };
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
    /// The number of the last `Answer.Text`. The reading thread's, as the next three.
    number: u64 = 0,
    /// Its `until_ms`.
    until_ms: ?i64 = null,
    /// Those of the page's last new lines that the jar has taken, and would take again with another value: each at its
    /// number's place. OWNED.
    taken: [most_lines]?Taken = @splat(null),
    /// A line on its way into the jar.
    storing: ?Storing = null,
    /// That thread.
    reader: std.atomic.Value(std.Thread.Id) = .init(0),
    /// A cookie has changed by something else than a line of the page's, so that the jar might decide otherwise about
    /// `taken`.
    forgets: std.atomic.Value(bool) = .init(false),
    /// The same, until a cookie has changed since and the page was told so (`FromBrowser.stale`): a
    /// jar that changes a thousand times is one message for a page that does not ask between.
    /// 0: it was.
    true_yet: std.atomic.Value(u64) = .init(0),
    /// How many cookies of responses the page's process may store yet (`grant`).
    granted: std.atomic.Value(u32) = .init(0),

    const Taken = struct {
        number: u64,
        cookie: Cookie,
        /// The document's (StoreOptions.is_secure).
        is_secure: bool,
    };

    const Storing = struct {
        cookie: *const Cookie,
        /// The page has put it into its copy.
        is_copied: bool,
        /// Another cookie has changed with it.
        others: bool = false,
    };

    /// Before `channel` runs. It is let go (`destroy`) once that runs no more.
    pub fn create(allocator: Allocator, jar: *CookieJar, channel: *ipc.Channel) Allocator.Error!*CookieRelay {
        const self = try allocator.create(CookieRelay);
        self.* = .{ .allocator = allocator, .jar = jar, .channel = channel.retain(), .hearer = .{ .hook = .{ .callback = changed, .context = self }, .controlled = controlled } };
        channel.listen(.cookies, .{ .context = self, .heard = heard });
        jar.hear(&self.hearer);
        return self;
    }

    pub fn destroy(self: *CookieRelay) void {
        self.jar.stopHearing(&self.hearer);
        self.forget();
        self.channel.release();
        self.allocator.destroy(self);
    }

    fn forget(self: *CookieRelay) void {
        for (&self.taken) |*slot| if (slot.*) |*line| {
            line.cookie.deinit();
            slot.* = null;
        };
    }

    /// A line of the page's.
    fn store(self: *CookieRelay, said: *const Line, number: u64, copy: ?u64, arena: Allocator) !void {
        // Whether the page's copy is what the jar has once this is over.
        var is_true = false;
        defer if (copy != null and !is_true) self.sayStale();
        var parsed = (try http_integration.parseCookie(arena, said.line, said.request_path)) orelse return;
        const cookie = &parsed.cookie;
        self.storing = .{ .cookie = cookie, .is_copied = copy != null };
        defer self.storing = null;
        const result = result: {
            self.jar.lock();
            defer self.jar.unlock();
            break :result try http_integration.storeCookie(arena, self.jar, &parsed, said.options(self.takeGrant(said)));
        };
        if (result == .ignored) return;
        if (copy) |its| {
            const before = self.taken[number % most_lines] orelse return;
            is_true = before.number == number and before.cookie.hasSameIdentity(cookie.*) and its == self.true_yet.load(.acquire) and !self.storing.?.others and
                (cookie.expiry_time orelse std.math.maxInt(i64)) >= (self.until_ms orelse std.math.minInt(i64));
            return;
        }
        // What the jar has decided about the lines before this one holds, but for the same cookie, and but for a document that is not
        // secure: a Secure cookie keeps it from setting others ("Store a Cookie" step 10).
        for (&self.taken) |*slot| if (slot.*) |*line| if (line.cookie.hasSameIdentity(cookie.*) or (cookie.secure and !line.is_secure)) {
            line.cookie.deinit();
            slot.* = null;
        };
        const slot = &self.taken[number % most_lines];
        if (slot.*) |*old| old.cookie.deinit();
        slot.* = null;
        slot.* = .{ .number = number, .cookie = try cookie.clone(self.allocator), .is_secure = said.is_secure };
    }

    /// No text that the page has is true any more.
    fn sayStale(self: *CookieRelay) void {
        const last = self.true_yet.swap(0, .acq_rel);
        if (last != 0) _ = self.channel.tell(.cookies, FromBrowser, .{ .stale = last });
    }

    /// A client answers a request of the page's in its server's place, with `count` `Set-Cookie`
    /// headers: those are the page's process's to say. All others of responses are stored where they
    /// come in (fetch/network/relay.zig), and one that a page says by itself is a script's. Any
    /// thread, before the answer goes to the page.
    pub fn grant(self: *CookieRelay, count: u32) void {
        _ = self.granted.fetchAdd(count, .acq_rel);
    }

    fn takeGrant(self: *CookieRelay, said: *const Line) bool {
        if (!said.http_only_allowed) return false;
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
        self.reader.store(std.Thread.getCurrentId(), .monotonic);
        if (self.forgets.swap(false, .acq_rel)) self.forget();
        const call = message.call orelse return switch (question) {
            .hear => |hears| self.hears.store(hears, .release),
            // (What is refused is refused in silence, as document.cookie's setter has it.)
            .line => |line| self.store(&line.said, line.number, line.copy, arena) catch |err| log.warn("a page's cookie was not kept: {t}", .{err}),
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
                if (self.forgets.swap(false, .acq_rel)) self.forget();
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
                self.until_ms = until;
                const starts = try arena.alloc(usize, cookies.items.len);
                const text = try http_integration.serializeNoting(arena, cookies.items, starts);
                var places: std.ArrayListUnmanaged(Place) = .empty;
                for (&self.taken) |*slot| if (slot.*) |*line| for (cookies.items, starts) |cookie, start| if (cookie.hasSameIdentity(line.cookie)) {
                    try places.append(arena, .{ .line = line.number, .start = std.math.cast(u32, start) orelse continue, .len = std.math.cast(u32, cookie.value.len) orelse continue });
                };
                return .{ .text = .{ .text = text, .number = self.number, .until_ms = until, .places = places.items } };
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
            .blocks => |b| return .{ .blocked = try self.jar.blocks(Partition.keyOf(b.user), b.host) },
            // These ask nothing.
            .hear, .line => return error.Unexpected,
        }
    }

    /// What the calling thread is putting into the jar for the page (`store`).
    fn lineOfThisThread(self: *CookieRelay) ?*Storing {
        if (std.Thread.getCurrentId() != self.reader.load(.monotonic)) return null;
        return if (self.storing) |*line| line else null;
    }

    /// The jar's word that other documents have its cookies now, on the thread that said so.
    fn controlled(context: ?*anyopaque) void {
        const self: *CookieRelay = @ptrCast(@alignCast(context.?));
        _ = self.forgets.swap(true, .acq_rel);
        self.sayStale();
    }

    /// The jar's word of a change, on the thread that made it.
    fn changed(context: ?*anyopaque, change_type: ChangeType, cookie: *const Cookie) void {
        const self: *CookieRelay = @ptrCast(@alignCast(context.?));
        if (self.lineOfThisThread()) |its| {
            const is_the_line = change_type == .changed and cookie.hasSameIdentity(its.cookie.*);
            if (!is_the_line) its.others = true;
            if (!is_the_line or !its.is_copied) self.sayStale();
        } else {
            // (In this order: `answerTo` has it the other way round.)
            _ = self.forgets.swap(true, .acq_rel);
            self.sayStale();
        }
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
