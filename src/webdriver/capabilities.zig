//! New Session's capabilities (W3C WebDriver 7): what a client's request says, read as "process capabilities" reads it, and what of it the session
//! then is. What the standard names and Crane cannot do makes no session, rather than one that is not as asked (GitHub #1857).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;
const protocol = @import("webdriver_wire").protocol;
const Timeouts = protocol.Timeouts;

pub const max_safe_integer = (1 << 53) - 1;

/// Where the session's requests go (7.1).
pub const Proxy = union(enum) {
    /// The system's settings.
    system,
    direct,
    /// A proxy for each scheme as a URL, and the hosts that have none, with commas between them. Null: none.
    manual: struct { http: ?[]const u8 = null, https: ?[]const u8 = null, no_proxy: ?[]const u8 = null },
};

/// What the navigation commands wait for (10): nothing, the page's DOMContentLoaded, its load.
pub const PageLoadStrategy = enum { none, eager, normal };

/// The user prompt handler (16.1).
pub const PromptHandlers = struct {
    all: std.EnumArray(Type, ?Configuration) = .initFill(null),

    pub const Type = enum { alert, beforeUnload, confirm, default, file, prompt, fallbackDefault };
    pub const Handler = enum { accept, dismiss, ignore };
    pub const Configuration = struct {
        handler: Handler,
        notify: bool,

        const known: std.StaticStringMap(Configuration) = .initComptime(.{
            .{ "dismiss", Configuration{ .handler = .dismiss, .notify = false } },
            .{ "accept", Configuration{ .handler = .accept, .notify = false } },
            .{ "dismiss and notify", Configuration{ .handler = .dismiss, .notify = true } },
            .{ "accept and notify", Configuration{ .handler = .accept, .notify = true } },
            .{ "ignore", Configuration{ .handler = .ignore, .notify = true } },
        });
    };

    /// "Get the prompt handler" for `kind`.
    pub fn of(self: *const PromptHandlers, kind: Type) Configuration {
        if (self.all.get(kind)) |its| return its;
        if (self.all.get(.default)) |its| return its;
        if (kind == .beforeUnload) return .{ .handler = .accept, .notify = false };
        return self.all.get(.fallbackDefault) orelse .{ .handler = .dismiss, .notify = true };
    }

    /// "Deserialize as an unhandled prompt behavior"; null where it is none.
    fn read(value: Value) ?PromptHandlers {
        var made: PromptHandlers = .{};
        switch (value) {
            .string => |text| made.all.set(.fallbackDefault, Configuration.known.get(text) orelse return null),
            .object => |types| for (types.keys(), types.values()) |name, handler| {
                const kind = std.meta.stringToEnum(Type, name) orelse return null;
                if (kind == .fallbackDefault or handler != .string) return null;
                made.all.set(kind, Configuration.known.get(handler.string) orelse return null);
            },
            else => return null,
        }
        return made;
    }
};

/// A session as its client wants it.
pub const Wanted = struct {
    accept_insecure_certs: bool = false,
    strict_file_interactability: bool = false,
    page_load_strategy: PageLoadStrategy = .normal,
    timeouts: Timeouts = .{},
    prompts: PromptHandlers = .{},
    proxy: Proxy = .system,
};

pub const Processed = union(enum) {
    /// The session, and its capabilities as the client gave them, for the answer.
    matched: struct { wanted: Wanted, said: ObjectMap },
    /// "Session not created": what cannot be had.
    not_matched: []const u8,
    /// "Invalid argument".
    invalid: []const u8,
};

/// The browser, as `browserName` and the others name it.
pub const Itself = struct {
    version: []const u8,
    /// "linux", "mac" or "windows".
    platform: []const u8,
};

/// "Process capabilities" (7.2) with the body of New Session. What is returned stands in `arena`.
pub fn process(arena: Allocator, body: []const u8, itself: Itself) Allocator.Error!Processed {
    const parameters = std.json.parseFromSliceLeaky(Value, arena, body, .{}) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else .{ .invalid = "The request body is not JSON" };
    // 1.
    const request = (if (parameters == .object) parameters.object.get("capabilities") else null) orelse return .{ .invalid = "capabilities is missing" };
    if (request != .object) return .{ .invalid = "capabilities is not an object" };
    // 2.
    const required = switch (try validate(arena, request.object.get("alwaysMatch") orelse .{ .object = .empty })) {
        .valid => |its| its,
        .invalid => |message| return .{ .invalid = message },
    };
    // 3 to 5.
    const empty = [_]Value{.{ .object = .empty }};
    const first_match: []const Value = if (request.object.get("firstMatch")) |list| if (list == .array and list.array.items.len != 0) list.array.items else return .{ .invalid = "firstMatch is not a list of capabilities" } else &empty;
    const merged = try arena.alloc(ObjectMap, first_match.len);
    for (first_match, merged) |one, *result| {
        const its = switch (try validate(arena, one)) {
            .valid => |valid| valid,
            .invalid => |message| return .{ .invalid = message },
        };
        // 6 and 7, "merge capabilities".
        result.* = try required.clone(arena);
        for (its.keys(), its.values()) |name, value| {
            const place = try result.getOrPut(arena, name);
            if (place.found_existing) return .{ .invalid = try std.fmt.allocPrint(arena, "{s} is in alwaysMatch and in firstMatch", .{name}) };
            place.value_ptr.* = value;
        }
    }
    // 8 and 9.
    var why: []const u8 = "";
    for (merged) |*one| switch (try match(arena, one, itself)) {
        .wanted => |wanted| return .{ .matched = .{ .wanted = wanted, .said = one.* } },
        .not => |reason| why = reason,
    };
    return .{ .not_matched = why };
}

/// "Validate capabilities".
fn validate(arena: Allocator, capabilities: Value) Allocator.Error!union(enum) { valid: ObjectMap, invalid: []const u8 } {
    // 1 and 2.
    if (capabilities != .object) return .{ .invalid = "capabilities are an object" };
    var result: ObjectMap = .empty;
    // 3.
    for (capabilities.object.keys(), capabilities.object.values()) |name, value| {
        // (What is null is not asked for, whatever its name.)
        if (value == .null) continue;
        const Standard = enum { acceptInsecureCerts, browserName, browserVersion, platformName, pageLoadStrategy, proxy, strictFileInteractability, timeouts, unhandledPromptBehavior, webSocketUrl };
        const is_valid = if (std.meta.stringToEnum(Standard, name)) |standard| switch (standard) {
            // (The last is WebDriver BiDi's, 4.2.1.)
            .acceptInsecureCerts, .strictFileInteractability, .webSocketUrl => value == .bool,
            .browserName, .browserVersion, .platformName => value == .string,
            .pageLoadStrategy => value == .string and std.meta.stringToEnum(PageLoadStrategy, value.string) != null,
            .proxy => isProxy(value),
            // (A name that is none of the three is an error here, as the web platform tests have it, and none
            // in Set Timeouts.)
            .timeouts => value == .object and for (value.object.keys()) |key| {
                if (std.meta.stringToEnum(TimeoutName, key) == null) break false;
            } else readTimeouts(value, .{}) != null,
            .unhandledPromptBehavior => PromptHandlers.read(value) != null,
        } else std.mem.indexOfScalar(u8, name, ':') != null;
        if (!is_valid) return .{ .invalid = try std.fmt.allocPrint(arena, "The capability {s} is not known, or not of its type", .{name}) };
        try result.put(arena, name, value);
    }
    return .{ .valid = result };
}

/// "Match capabilities".
fn match(arena: Allocator, capabilities: *const ObjectMap, itself: Itself) Allocator.Error!union(enum) { wanted: Wanted, not: []const u8 } {
    var wanted: Wanted = .{};
    for (capabilities.keys(), capabilities.values()) |name, value| {
        const Asked = enum { acceptInsecureCerts, browserName, browserVersion, platformName, pageLoadStrategy, proxy, strictFileInteractability, timeouts, unhandledPromptBehavior, webSocketUrl };
        // A vendor's own that is not Crane's: nothing here stands against it.
        switch (std.meta.stringToEnum(Asked, name) orelse continue) {
            .browserName => if (!std.mem.eql(u8, value.string, "crane")) return .{ .not = "This browser is crane" },
            .browserVersion => if (!isVersion(value.string, itself.version)) return .{ .not = try std.fmt.allocPrint(arena, "This browser's version is {s}", .{itself.version}) },
            .platformName => if (!std.mem.eql(u8, value.string, itself.platform)) return .{ .not = try std.fmt.allocPrint(arena, "This is {s}", .{itself.platform}) },
            .acceptInsecureCerts => wanted.accept_insecure_certs = value.bool,
            .strictFileInteractability => wanted.strict_file_interactability = value.bool,
            .webSocketUrl => if (value.bool) return .{ .not = "This browser has no WebSocket for WebDriver BiDi yet" },
            .pageLoadStrategy => wanted.page_load_strategy = std.meta.stringToEnum(PageLoadStrategy, value.string).?,
            .timeouts => wanted.timeouts = readTimeouts(value, wanted.timeouts).?,
            .unhandledPromptBehavior => wanted.prompts = PromptHandlers.read(value).?,
            .proxy => wanted.proxy = try proxyOf(arena, value.object) orelse return .{ .not = "This browser knows no such proxy configuration" },
        }
    }
    return .{ .wanted = wanted };
}

const TimeoutName = enum { script, pageLoad, implicit };

/// "Deserialize as timeouts configuration": `value`'s over `before`; null where one is no timeout.
pub fn readTimeouts(value: Value, before: Timeouts) ?Timeouts {
    if (value != .object) return null;
    var made = before;
    for (value.object.keys(), value.object.values()) |key, said| {
        const name = std.meta.stringToEnum(TimeoutName, key) orelse continue;
        const ms: ?u64 = switch (said) {
            .null => null,
            .integer => |n| if (n >= 0 and n <= max_safe_integer) @intCast(n) else return null,
            .float => |n| if (n >= 0 and n <= max_safe_integer and @floor(n) == n) std.math.lossyCast(u64, n) else return null,
            else => return null,
        };
        switch (name) {
            inline else => |its| @field(made, @tagName(its)) = ms,
        }
    }
    return made;
}

/// `wanted` with an operator before it, or the whole version, or its first parts.
fn isVersion(wanted: []const u8, version: []const u8) bool {
    inline for (.{ .{ "<=", .lte }, .{ ">=", .gte }, .{ "<", .lt }, .{ ">", .gt } }) |operator| {
        if (std.mem.startsWith(u8, wanted, operator[0])) return order(version, std.mem.trim(u8, wanted[operator[0].len..], " ")).compare(operator[1]);
    }
    return std.mem.startsWith(u8, version, wanted) and (wanted.len == version.len or (wanted.len != 0 and (version[wanted.len] == '.' or version[wanted.len] == '-')));
}

fn order(a: []const u8, b: []const u8) std.math.Order {
    var ours = std.mem.tokenizeAny(u8, a, ".-");
    var theirs = std.mem.tokenizeAny(u8, b, ".-");
    while (true) {
        const its = theirs.next();
        const one = ours.next() orelse return if (its == null) .eq else .lt;
        const by = std.math.order(std.fmt.parseInt(u32, one, 10) catch 0, std.fmt.parseInt(u32, its orelse return .eq, 10) catch 0);
        if (by != .eq) return by;
    }
}

/// "Deserialize as a proxy" (7.1), whether it is one.
fn isProxy(value: Value) bool {
    if (value != .object) return false;
    for (value.object.keys(), value.object.values()) |key, its| {
        const Key = enum { proxyType, proxyAutoconfigUrl, httpProxy, noProxy, sslProxy, socksProxy, socksVersion };
        const is_valid = switch (std.meta.stringToEnum(Key, key) orelse return false) {
            .proxyType => its == .string and std.meta.stringToEnum(ProxyType, its.string) != null,
            .proxyAutoconfigUrl => its == .string and std.mem.indexOfScalar(u8, its.string, ':') != null,
            .httpProxy, .sslProxy, .socksProxy => its == .string and isHostAndPort(its.string),
            .noProxy => its == .array and for (its.array.items) |one| {
                if (one != .string) break false;
            } else true,
            .socksVersion => its == .integer and its.integer >= 0 and its.integer <= 255,
        };
        if (!is_valid) return false;
    }
    const kind = value.object.get("proxyType") orelse return false;
    if (std.mem.eql(u8, kind.string, "pac") and value.object.get("proxyAutoconfigUrl") == null) return false;
    return value.object.get("socksProxy") == null or value.object.get("socksVersion") != null;
}

const ProxyType = enum { pac, direct, autodetect, system, manual };

fn isHostAndPort(text: []const u8) bool {
    if (text.len == 0 or std.mem.indexOfAny(u8, text, "/ ?#") != null) return false;
    const colon = std.mem.lastIndexOfScalar(u8, text, ':') orelse return true;
    if (std.mem.endsWith(u8, text, "]")) return true;
    if (colon == 0) return false;
    _ = std.fmt.parseInt(u16, text[colon + 1 ..], 10) catch return false;
    return true;
}

/// Null: one that Crane cannot do - an autoconfiguration file, a proxy of SOCKS.
fn proxyOf(arena: Allocator, said: ObjectMap) Allocator.Error!?Proxy {
    switch (std.meta.stringToEnum(ProxyType, said.get("proxyType").?.string).?) {
        .system, .autodetect => return .system,
        .direct => return .direct,
        .pac => return null,
        .manual => {},
    }
    if (said.get("socksProxy") != null) return null;
    var around: std.ArrayList(u8) = .empty;
    if (said.get("noProxy")) |list| for (list.array.items) |one| try around.print(arena, "{s}{s}", .{ if (around.items.len == 0) "" else ",", one.string });
    return .{ .manual = .{
        .http = if (said.get("httpProxy")) |address| try std.fmt.allocPrint(arena, "http://{s}", .{address.string}) else null,
        .https = if (said.get("sslProxy")) |address| try std.fmt.allocPrint(arena, "http://{s}", .{address.string}) else null,
        .no_proxy = if (around.items.len == 0) null else around.items,
    } };
}

// ------------------------------------------------------------------------------------------- tests

const testing = std.testing;
const crane: Itself = .{ .version = "0.2.0-dev", .platform = "linux" };

fn processed(arena: Allocator, comptime always: []const u8, comptime first: []const u8) !Processed {
    return process(arena, "{\"capabilities\":{\"alwaysMatch\":" ++ always ++ ",\"firstMatch\":" ++ first ++ "}}", crane);
}

test "capabilities are merged, and the first that match are the session's" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const its = (try processed(arena,
        \\{"acceptInsecureCerts":true,"timeouts":{"script":50,"pageLoad":null},"none:such":{"a":1},"proxy":null}
    ,
        \\[{"browserName":"chrome"},{"browserName":"crane","browserVersion":">=0.1","platformName":"linux","pageLoadStrategy":"eager","unhandledPromptBehavior":{"default":"accept","alert":"ignore"}},{}]
    )).matched;
    try testing.expect(its.wanted.accept_insecure_certs);
    try testing.expectEqual(.eager, its.wanted.page_load_strategy);
    try testing.expectEqual(Timeouts{ .script = 50, .pageLoad = null, .implicit = 0 }, its.wanted.timeouts);
    try testing.expectEqual(PromptHandlers.Configuration{ .handler = .ignore, .notify = true }, its.wanted.prompts.of(.alert));
    try testing.expectEqual(PromptHandlers.Configuration{ .handler = .accept, .notify = false }, its.wanted.prompts.of(.confirm));
    try testing.expect(its.said.get("none:such") != null and its.said.get("proxy") == null);
}

test "what is no capability is an invalid argument, and what cannot be had makes no session" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    inline for (.{
        "[]",                                                 "{\"acceptInsecureCerts\":1}",            "{\"browserName\":[]}",                "{\"pageLoadStrategy\":\"Eager\"}",
        "{\"timeouts\":{\"script\":-1}}",                     "{\"timeouts\":{\"any\":1}}",             "{\"timeouts\":{\"script\":2.5}}",     "{\"unhandledPromptBehavior\":\"Dismiss\"}",
        "{\"unhandledPromptBehavior\":{\"any\":\"accept\"}}", "{\"proxy\":{\"proxyType\":\"SYSTEM\"}}", "{\"proxy\":{\"proxyType\":\"pac\"}}", "{\"chromeOptions\":{}}",
        "{\"strictFileInteractability\":\"\"}",               "{\"webSocketUrl\":\"ws\"}",
    }) |always| try testing.expect(try processed(arena, always, "[{}]") == .invalid);
    try testing.expect(try processed(arena, "{}", "[]") == .invalid);
    try testing.expect(try processed(arena, "{\"browserName\":\"crane\"}", "[{\"browserName\":\"crane\"}]") == .invalid);
    for ([_][]const u8{ "", "{}", "{\"capabilities\":[]}", "[" }) |body| try testing.expect(try process(arena, body, crane) == .invalid);
    inline for (.{
        "{\"browserName\":\"firefox\"}",                                                 "{\"browserVersion\":\"160\"}", "{\"browserVersion\":\">0.2.0\"}", "{\"platformName\":\"mac\"}", "{\"platformName\":\"LINUX\"}", "{\"webSocketUrl\":true}",
        "{\"proxy\":{\"proxyType\":\"pac\",\"proxyAutoconfigUrl\":\"http://a/b.pac\"}}",
    }) |always| try testing.expect(try processed(arena, always, "[{}]") == .not_matched);
    inline for (.{ "{}", "{\"webSocketUrl\":false}", "{\"browserVersion\":\"0.2\"}", "{\"browserVersion\":\"0.2.0-dev\"}", "{\"browserVersion\":\"<1\"}" }) |always| try testing.expect(try processed(arena, always, "[{}]") == .matched);
}

test "a manual proxy is one for each scheme" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const its = (try processed(arena_state.allocator(),
        \\{"proxy":{"proxyType":"manual","httpProxy":"a:80","sslProxy":"b:443","noProxy":["c","d"]}}
    , "[{}]")).matched.wanted.proxy.manual;
    try testing.expectEqualStrings("http://a:80", its.http.?);
    try testing.expectEqualStrings("http://b:443", its.https.?);
    try testing.expectEqualStrings("c,d", its.no_proxy.?);
}
