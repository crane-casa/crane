//! What the Network domain's request overrides share between page sessions
//! (network.zig) and worker sessions (worker_network.zig; CDP worker
//! targets, GH #87): the rules of emulateNetworkConditionsByRule and
//! emulateNetworkConditions compiled as Chrome's network service compiles
//! them, and setExtraHTTPHeaders' headers validated as Chrome's
//! NetworkHandler validates them. Chrome has one NetworkHandler for every
//! target type (content/browser/devtools/protocol/network_handler.cc at Chrome
//! 157.0.8103.78, BSD-3-Clause; THIRD_PARTY_NOTICES.md), which the rules and
//! the checks here follow: a worker session's commands take the same checks and
//! answers as a page's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const protocol = @import("../protocol/root.zig");
const host_overrides = @import("html").window.host_overrides;
const urlpattern = @import("urlpattern");
const fetch_request = @import("fetch").internal.request;

const N = protocol.Network;

pub const NetworkRule = host_overrides.NetworkRule;
pub const NetworkConditions = host_overrides.NetworkConditions;
pub const ExtraHeader = host_overrides.ExtraHeader;

/// Chrome's NetworkHandler::EmulateNetworkConditionsByRule, its rules
/// (Chromium 157.0.8103.78, BSD-3-Clause; lane mcp4's
/// probe, tmp/probes/mcp4-netrules): each non-empty urlPattern a URLPattern
/// constructor string (`PatternMatcher`); a top-level `offline` replacing
/// each rule's own flag; latency not checked; a rule with default
/// conditions still matching. The rules, their matchers OWNED by
/// `allocator` (`freeRules`), or the first pattern that does not parse -
/// Chrome's InvalidParams `Pattern "<p>" failed to parse as a URLPattern.`,
/// before any rule is installed.
pub const Compiled = union(enum) {
    rules: []NetworkRule,
    bad_pattern: []const u8,
};

pub fn compileRules(allocator: Allocator, params: N.emulateNetworkConditionsByRule.Params) Allocator.Error!Compiled {
    const rules = try allocator.alloc(NetworkRule, params.matchedNetworkConditions.len);
    @memset(rules, .{});
    errdefer freeRules(allocator, rules);
    for (params.matchedNetworkConditions, rules) |c, *out| {
        if (c.urlPattern.len > 0) {
            out.matcher = PatternMatcher.create(allocator, c.urlPattern) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.ParseFailed => {
                    freeRules(allocator, rules);
                    return .{ .bad_pattern = c.urlPattern };
                },
            };
        }
        out.url_pattern = c.urlPattern;
        out.conditions = .{
            .offline = params.offline orelse c.offline orelse false,
            .latency_ms = latencyMs(c.latency),
            .download_bps = throughputBps(c.downloadThroughput),
            .upload_bps = throughputBps(c.uploadThroughput),
        };
    }
    return .{ .rules = rules };
}

/// Whether `rules` are about addresses. One rule for every address is none of
/// them: it is its page's connection.
pub fn nameAddresses(rules: []const NetworkRule) bool {
    for (rules) |rule| if (rule.url_pattern.len != 0) return true;
    return false;
}

/// Free what `compileRules` made: the matchers and the list (the patterns'
/// text is the params', borrowed).
pub fn freeRules(allocator: Allocator, rules: []NetworkRule) void {
    for (rules) |r| if (r.matcher) |m| m.destroy(allocator);
    allocator.free(rules);
}

/// Network.setBlockedURLs' list, one a session (GitHub #706): which requests
/// are refused before they go out. As Blink's InspectorNetworkAgent keeps
/// and reads it (third_party/blink/renderer/core/inspector/
/// inspector_network_agent.cc setBlockedURLs, ShouldBlockRequest, Matches;
/// probed in Chrome for Testing 160.0.8195.19): the patterns first, in their
/// order, and the first that matches decides - refused or let through -, then
/// the texts, any of which refuses.
pub const BlockedUrls = struct {
    /// OWNED, both lists and what they hold, by the allocator that made them.
    patterns: []Pattern = &.{},
    texts: [][]const u8 = &.{},

    /// `text` is what the client gave, which `matcher` was made of.
    pub const Pattern = struct { text: []const u8, matcher: fetch_request.UrlMatcher, block: bool };

    /// The list a command asks for, or its first pattern that is no
    /// URLPattern (Chrome's InvalidParams, `badPattern`).
    pub const Read = union(enum) { list: BlockedUrls, bad_pattern: []const u8 };

    pub fn read(allocator: Allocator, params: N.setBlockedURLs.Params) Allocator.Error!Read {
        var patterns: std.ArrayList(Pattern) = .empty;
        defer patterns.deinit(allocator);
        errdefer for (patterns.items) |p| freePattern(allocator, p);
        for (params.urlPatterns orelse &.{}) |given| {
            const matcher = PatternMatcher.create(allocator, given.urlPattern) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.ParseFailed => {
                    for (patterns.items) |p| freePattern(allocator, p);
                    patterns.clearRetainingCapacity();
                    return .{ .bad_pattern = given.urlPattern };
                },
            };
            errdefer matcher.destroy(allocator);
            const text = try allocator.dupe(u8, given.urlPattern);
            errdefer allocator.free(text);
            try patterns.append(allocator, .{ .text = text, .matcher = matcher, .block = given.block });
        }
        var texts: std.ArrayList([]const u8) = .empty;
        defer texts.deinit(allocator);
        errdefer for (texts.items) |t| allocator.free(t);
        for (params.urls orelse &.{}) |text| {
            const owned = try allocator.dupe(u8, text);
            texts.append(allocator, owned) catch |err| {
                allocator.free(owned);
                return err;
            };
        }
        const owned_texts = try texts.toOwnedSlice(allocator);
        errdefer {
            for (owned_texts) |t| allocator.free(t);
            allocator.free(owned_texts);
        }
        return .{ .list = .{ .patterns = try patterns.toOwnedSlice(allocator), .texts = owned_texts } };
    }

    /// Whether a request for `url`, serialized with its fragment, is refused.
    /// A pattern that cannot be asked for lack of memory refuses.
    pub fn refuses(self: *const BlockedUrls, allocator: Allocator, url: []const u8) bool {
        for (self.patterns) |p| {
            if (p.matcher.matches(allocator, url) catch return true) return p.block;
        }
        for (self.texts) |text| if (containsInOrder(url, text)) return true;
        return false;
    }

    /// The command that makes this list: BORROWED from it, its own list in `arena`.
    pub fn asGiven(self: *const BlockedUrls, arena: Allocator) Allocator.Error!N.setBlockedURLs.Params {
        const patterns = try arena.alloc(N.BlockPattern, self.patterns.len);
        for (self.patterns, patterns) |p, *out| out.* = .{ .urlPattern = p.text, .block = p.block };
        return .{ .urlPatterns = patterns, .urls = self.texts };
    }

    fn freePattern(allocator: Allocator, pattern: Pattern) void {
        pattern.matcher.destroy(allocator);
        allocator.free(pattern.text);
    }

    pub fn deinit(self: *BlockedUrls, allocator: Allocator) void {
        for (self.patterns) |p| freePattern(allocator, p);
        allocator.free(self.patterns);
        for (self.texts) |t| allocator.free(t);
        allocator.free(self.texts);
        self.* = .{};
    }
};

/// Whether `url` contains the parts of `text` between its `*`s, one after the
/// other; a text with no part is contained in every URL.
fn containsInOrder(url: []const u8, text: []const u8) bool {
    var from: usize = 0;
    var parts = std.mem.tokenizeScalar(u8, text, '*');
    while (parts.next()) |part| {
        const at = std.mem.indexOfPos(u8, url, from, part) orelse return false;
        from = at + part.len;
    }
    return true;
}

/// Chrome's message for a text that is no URLPattern constructor string with
/// its whole URL and no regexp group.
pub fn badPattern(arena: Allocator, pattern: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(arena, "Pattern \"{s}\" failed to parse as a URLPattern.", .{pattern});
}

/// One 32-uppercase-hex rule id per rule, as Chrome returns them.
pub fn ruleIds(arena: Allocator, count: usize) Allocator.Error![]const []const u8 {
    const ids = try arena.alloc([]const u8, count);
    for (ids) |*id| {
        var bytes: [16]u8 = undefined;
        @import("platform").fillRandom(&bytes);
        const hex = std.fmt.bytesToHex(bytes, .upper);
        id.* = try arena.dupe(u8, &hex);
    }
    return ids;
}

/// Network.emulateNetworkConditions' one rule for every request, or none
/// when its conditions are the default.
pub fn conditionsOf(params: N.emulateNetworkConditions.Params) NetworkConditions {
    return .{
        .offline = params.offline,
        .latency_ms = latencyMs(params.latency),
        .download_bps = throughputBps(params.downloadThroughput),
        .upload_bps = throughputBps(params.uploadThroughput),
    };
}

pub fn latencyMs(latency: f64) u32 {
    if (!std.math.isFinite(latency) or latency <= 0) return 0;
    return std.math.lossyCast(u32, @round(latency));
}

pub fn throughputBps(throughput: f64) u64 {
    if (!std.math.isFinite(throughput) or throughput <= 0) return 0;
    return std.math.lossyCast(u64, @min(@round(throughput), 1e15));
}

/// Network.setExtraHTTPHeaders' headers, as Chrome's NetworkHandler takes
/// them: an object of string values, each name a token
/// (net::HttpUtil::IsValidHeaderName: "Invalid header name"), each value
/// free of NUL, CR and LF (IsValidHeaderValue: "Invalid header value").
/// The headers, names and values OWNED by `allocator` (`freeHeaders`), or
/// the refusal's message.
pub const Headers = union(enum) {
    headers: []ExtraHeader,
    refused: []const u8,
};

pub fn parseHeaders(allocator: Allocator, headers: std.json.Value) Allocator.Error!Headers {
    if (headers != .object) return .{ .refused = "Invalid parameters" };
    var it = headers.object.iterator();
    while (it.next()) |entry| {
        const value = entry.value_ptr.*;
        if (value != .string) return .{ .refused = "Invalid header value, string expected" };
        if (!validHeaderName(entry.key_ptr.*)) return .{ .refused = "Invalid header name" };
        if (!validHeaderValue(value.string)) return .{ .refused = "Invalid header value" };
    }
    const copy = try allocator.alloc(ExtraHeader, headers.object.count());
    @memset(copy, .{ .name = "", .value = "" });
    errdefer freeHeaders(allocator, copy);
    it = headers.object.iterator();
    var i: usize = 0;
    while (it.next()) |entry| : (i += 1) {
        copy[i].name = try allocator.dupe(u8, entry.key_ptr.*);
        copy[i].value = try allocator.dupe(u8, entry.value_ptr.string);
    }
    return .{ .headers = copy };
}

pub fn freeHeaders(allocator: Allocator, headers: []ExtraHeader) void {
    for (headers) |header| {
        allocator.free(header.name);
        allocator.free(header.value);
    }
    if (headers.len > 0) allocator.free(headers);
}

/// net::HttpUtil::IsValidHeaderName: a non-empty RFC 7230 token.
pub fn validHeaderName(name: []const u8) bool {
    if (name.len == 0) return false;
    for (name) |c| switch (c) {
        '!', '#', '$', '%', '&', '\'', '*', '+', '-', '.', '^', '_', '`', '|', '~' => {},
        else => if (!std.ascii.isAlphanumeric(c)) return false,
    };
    return true;
}

/// net::HttpUtil::IsValidHeaderValue: no NUL, CR or LF.
pub fn validHeaderValue(value: []const u8) bool {
    for (value) |c| if (c == 0 or c == '\r' or c == '\n') return false;
    return true;
}

/// A rule's urlPattern compiled as Chrome's network service compiles it -
/// url_pattern::SimpleUrlPatternMatcher::Create(pattern, base_url=nullptr)
/// (components/url_pattern/simple_url_pattern_matcher.h): a URLPattern
/// constructor string with no base URL, matched with no engine
/// (urlpattern's null realm: no regexp group, no ignoreCase, `test`
/// only) - so on any thread. Behind fetch's UrlMatcher (fetch does not
/// import URLPattern).
pub const PatternMatcher = struct {
    pattern: urlpattern.URLPattern,

    const vtable: fetch_request.UrlMatcher.VTable = .{ .matches = matches, .clone = clone, .destroy = destroy };

    pub fn create(allocator: Allocator, text: []const u8) error{ ParseFailed, OutOfMemory }!fetch_request.UrlMatcher {
        var pattern = urlpattern.URLPattern.create(allocator, null, .{ .string = text }, .{}) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.ParseFailed,
        };
        errdefer pattern.deinit(allocator);
        const self = try allocator.create(PatternMatcher);
        self.* = .{ .pattern = pattern };
        return .{ .ptr = self, .vtable = &vtable };
    }

    fn matches(ptr: *anyopaque, allocator: Allocator, url: []const u8) Allocator.Error!bool {
        const self: *PatternMatcher = @ptrCast(@alignCast(ptr));
        return urlpattern.testMatch(allocator, null, &self.pattern, url, null) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            // Not a URL (SimpleUrlPatternMatcher::Match takes a GURL), or a
            // component the engine-free matcher cannot run: no match.
            else => false,
        };
    }

    fn clone(ptr: *anyopaque, allocator: Allocator) Allocator.Error!fetch_request.UrlMatcher {
        const self: *PatternMatcher = @ptrCast(@alignCast(ptr));
        var pattern = try self.pattern.clone(allocator);
        errdefer pattern.deinit(allocator);
        const copy = try allocator.create(PatternMatcher);
        copy.* = .{ .pattern = pattern };
        return .{ .ptr = copy, .vtable = &vtable };
    }

    fn destroy(ptr: *anyopaque, allocator: Allocator) void {
        const self: *PatternMatcher = @ptrCast(@alignCast(ptr));
        self.pattern.deinit(allocator);
        allocator.destroy(self);
    }
};
