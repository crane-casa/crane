//! InstallEvent.addRoutes() between two processes (GitHub #691; away.zig): the rules as the home of the worker says them, and as the browser's process has
//! them, which asks them of each fetch (Manager.decideFetch), with no engine (add_routes.patternMatches).

const std = @import("std");
const Allocator = std.mem.Allocator;
const urlpattern = @import("urlpattern");
const router = @import("router.zig");
const pattern_ops = @import("add_routes.zig").pattern_ops;

pub const WireRule = struct {
    condition: WireCondition,
    source: WireSource,

    /// The arena's, and borrowed of `rules`.
    pub fn allOf(arena: Allocator, rules: []const router.Rule) Allocator.Error![]const WireRule {
        const said = try arena.alloc(WireRule, rules.len);
        for (said, rules) |*out, *rule| out.* = .{
            .condition = try .of(arena, &rule.condition),
            .source = switch (rule.source) {
                .network => .network,
                .fetch_event => .fetch_event,
                .race_network_and_fetch_handler => .race_network_and_fetch_handler,
                .cache => |name| .{ .cache = name },
            },
        };
        return said;
    }

    /// The rules, each and the slice OWNED (`router.freeRules` with `pattern_ops`). Malformed: addRoutes() has refused such rules in the home (Verify Router
    /// Condition; `handles_fetch`: its step 3.2).
    pub fn makeAll(allocator: Allocator, said: []const WireRule, handles_fetch: bool) error{ OutOfMemory, Malformed }![]router.Rule {
        const rules = try allocator.alloc(router.Rule, said.len);
        var made: usize = 0;
        errdefer {
            for (rules[0..made]) |*rule| rule.deinit(allocator, pattern_ops);
            allocator.free(rules);
        }
        for (rules, said) |*rule, *its| {
            var condition = try its.condition.make(allocator);
            errdefer condition.deinit(allocator, pattern_ops);
            if (!router.verifyCondition(&condition)) return error.Malformed;
            if (!handles_fetch) switch (its.source) {
                .fetch_event, .race_network_and_fetch_handler => return error.Malformed,
                .network, .cache => {},
            };
            rule.* = .{ .condition = condition, .source = switch (its.source) {
                .network => .network,
                .fetch_event => .fetch_event,
                .race_network_and_fetch_handler => .race_network_and_fetch_handler,
                .cache => |name| .{ .cache = if (name) |text| try allocator.dupe(u8, text) else null },
            } };
            made += 1;
        }
        return rules;
    }
};

const WireSource = union(enum) {
    network,
    fetch_event,
    cache: ?[]const u8,
    race_network_and_fetch_handler,
};

const WireCondition = struct {
    url_pattern: ?WirePattern,
    method: ?[]const u8,
    mode: ?router.RequestMode,
    destination: ?[]const u8,
    running_status: ?router.RunningStatus,
    any_of: ?[]const WireCondition,
    not: ?*const WireCondition,

    fn of(arena: Allocator, condition: *const router.Condition) Allocator.Error!WireCondition {
        return .{
            .url_pattern = if (condition.url_pattern) |pattern| .of(@ptrCast(@alignCast(pattern))) else null,
            .method = condition.method,
            .mode = condition.mode,
            .destination = condition.destination,
            .running_status = condition.running_status,
            .any_of = if (condition.any_of) |all| any: {
                const said = try arena.alloc(WireCondition, all.len);
                for (said, all) |*out, *one| out.* = try .of(arena, one);
                break :any said;
            } else null,
            .not = if (condition.not) |one| not: {
                const said = try arena.create(WireCondition);
                said.* = try .of(arena, one);
                break :not said;
            } else null,
        };
    }

    fn make(self: *const WireCondition, allocator: Allocator) error{ OutOfMemory, Malformed }!router.Condition {
        var condition: router.Condition = .{ .mode = self.mode, .running_status = self.running_status };
        errdefer condition.deinit(allocator, pattern_ops);
        if (self.url_pattern) |*pattern| condition.url_pattern = try pattern.make(allocator);
        if (self.method) |text| condition.method = try allocator.dupe(u8, text);
        if (self.destination) |text| condition.destination = try allocator.dupe(u8, text);
        if (self.any_of) |all| {
            const own = try allocator.alloc(router.Condition, all.len);
            var made: usize = 0;
            errdefer {
                for (own[0..made]) |*one| one.deinit(allocator, pattern_ops);
                allocator.free(own);
            }
            for (own, all) |*one, *its| {
                one.* = try its.make(allocator);
                made += 1;
            }
            condition.any_of = own;
        }
        if (self.not) |its| {
            const one = try allocator.create(router.Condition);
            errdefer allocator.destroy(one);
            one.* = try its.make(allocator);
            condition.not = one;
        }
        return condition;
    }
};

/// What a rule's match reads of its pattern: each component's regular expression, which has no group of the script's own.
const WirePattern = struct {
    expressions: [urlpattern.URLPattern.component_names.len][]const u8,
    ignore_case: bool,

    fn of(pattern: *const urlpattern.URLPattern) WirePattern {
        return .{ .expressions = pattern.expressions(), .ignore_case = pattern.ignore_case };
    }

    fn make(self: *const WirePattern, allocator: Allocator) error{ OutOfMemory, Malformed }!*anyopaque {
        const own = try allocator.create(urlpattern.URLPattern);
        errdefer allocator.destroy(own);
        own.* = urlpattern.URLPattern.ofExpressions(allocator, &self.expressions, self.ignore_case) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.NotSupported => error.Malformed,
        };
        return own;
    }
};
