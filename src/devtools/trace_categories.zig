//! What a trace calls each of its records - a name, the categories that it is in, and how it is told - and which of them a client
//! has asked for (GitHub #415).
//!
//! The names and the categories are Chrome 160's, for they are what its DevTools, Perfetto and Lighthouse look for (asked of
//! 160.0.8195.19 on Linux; evidence: trace/ in wpt-results/lanes/cmds1/t65-client/evidence/). How categories are chosen follows Chromium's
//! TraceConfigCategoryFilter (base/trace_event/trace_config_category_filter.cc at 8b6a04becbc8, BSD-3-Clause;
//! THIRD_PARTY_NOTICES.md).

const std = @import("std");
const sorting = @import("sorting");
const trace = @import("dom").trace;

const Kind = trace.Kind;

/// How the format tells a record: "X", with how long it took; "I", at a moment; "R", at a moment that was noted earlier; "b" and
/// "e", the two ends of what lies across others; "P", some of the samples of a thread.
pub const Phase = enum { complete, instant, mark, pair, sample };

pub const Named = struct { name: []const u8, categories: []const u8, phase: Phase };

const by_default = "disabled-by-default-";
const timeline = "devtools.timeline";
const hidden_timeline = by_default ++ timeline;

/// A record of `kind`. The name of what a page has marked is the page's, and that of a moment of a load the moment's.
pub fn named(kind: Kind) Named {
    return switch (kind) {
        .run_task => .{ .name = "RunTask", .categories = hidden_timeline, .phase = .complete },
        .parse_html => .{ .name = "ParseHTML", .categories = timeline, .phase = .complete },
        .evaluate_script => .{ .name = "EvaluateScript", .categories = timeline, .phase = .complete },
        .evaluate_module => .{ .name = "v8.evaluateModule", .categories = "v8," ++ timeline, .phase = .complete },
        .function_call => .{ .name = "FunctionCall", .categories = timeline, .phase = .complete },
        .update_style => .{ .name = "UpdateLayoutTree", .categories = "blink," ++ timeline, .phase = .complete },
        .layout => .{ .name = "Layout", .categories = timeline, .phase = .complete },
        .compile_script => .{ .name = "v8.compile", .categories = "v8," ++ timeline, .phase = .complete },
        .compile_module => .{ .name = "v8.compileModule", .categories = "v8," ++ timeline, .phase = .complete },
        .timer_install => .{ .name = "TimerInstall", .categories = timeline, .phase = .instant },
        .timer_remove => .{ .name = "TimerRemove", .categories = timeline, .phase = .instant },
        .timer_fire => .{ .name = "TimerFire", .categories = timeline, .phase = .complete },
        .request_animation_frame => .{ .name = "RequestAnimationFrame", .categories = timeline, .phase = .instant },
        .cancel_animation_frame => .{ .name = "CancelAnimationFrame", .categories = timeline, .phase = .instant },
        .fire_animation_frame => .{ .name = "FireAnimationFrame", .categories = timeline, .phase = .complete },
        .request_idle_callback => .{ .name = "RequestIdleCallback", .categories = timeline, .phase = .instant },
        .cancel_idle_callback => .{ .name = "CancelIdleCallback", .categories = timeline, .phase = .instant },
        .fire_idle_callback => .{ .name = "FireIdleCallback", .categories = timeline, .phase = .complete },
        .event_dispatch => .{ .name = "EventDispatch", .categories = timeline, .phase = .complete },
        .console_time => .{ .name = "", .categories = "blink.console", .phase = .pair },
        .time_stamp => .{ .name = "TimeStamp", .categories = timeline, .phase = .instant },
        .minor_gc => .{ .name = "MinorGC", .categories = timeline ++ ",v8", .phase = .complete },
        .major_gc => .{ .name = "MajorGC", .categories = timeline ++ ",v8", .phase = .complete },
        .profile => .{ .name = "Profile", .categories = by_default ++ "v8.cpu_profiler", .phase = .sample },
        .profile_chunk => .{ .name = "ProfileChunk", .categories = by_default ++ "v8.cpu_profiler", .phase = .sample },
        .user_measure => .{ .name = "", .categories = "blink.user_timing", .phase = .pair },
        .screenshot => .{ .name = "Screenshot", .categories = by_default ++ "devtools.screenshot", .phase = .instant },
        .user_mark => .{ .name = "", .categories = "blink.user_timing", .phase = .instant },
        .navigation_start => .{ .name = "navigationStart", .categories = "blink.user_timing", .phase = .mark },
        .load_moment => .{ .name = "", .categories = "blink.user_timing,rail", .phase = .mark },
        .first_paint => .{ .name = "firstPaint", .categories = "loading,rail," ++ timeline, .phase = .mark },
        .first_contentful_paint => .{ .name = "firstContentfulPaint", .categories = "loading,rail," ++ timeline, .phase = .mark },
        .largest_contentful_paint => .{ .name = "largestContentfulPaint::Candidate", .categories = "loading,rail," ++ timeline, .phase = .mark },
        .frame_started_loading => .{ .name = "FrameStartedLoading", .categories = timeline, .phase = .instant },
        .commit_load => .{ .name = "CommitLoad", .categories = timeline, .phase = .complete },
        .mark_dom_content => .{ .name = "MarkDOMContent", .categories = timeline, .phase = .instant },
        .mark_load => .{ .name = "MarkLoad", .categories = timeline, .phase = .instant },
        .frame_committed => .{ .name = "FrameCommittedInBrowser", .categories = hidden_timeline, .phase = .instant },
        .frame_deleted => .{ .name = "FrameDeletedInBrowser", .categories = hidden_timeline, .phase = .instant },
        .resource_will_send => .{ .name = "ResourceWillSendRequest", .categories = timeline, .phase = .instant },
        .resource_send => .{ .name = "ResourceSendRequest", .categories = timeline, .phase = .instant },
        .resource_response => .{ .name = "ResourceReceiveResponse", .categories = timeline, .phase = .instant },
        .resource_data => .{ .name = "ResourceReceivedData", .categories = timeline, .phase = .instant },
        .resource_finish => .{ .name = "ResourceFinish", .categories = timeline, .phase = .instant },
    };
}

/// The record that names the page's frames as the trace begins, which the browser's own thread writes.
pub const started: Named = .{ .name = "TracingStartedInBrowser", .categories = hidden_timeline, .phase = .instant };

/// A moment of a load. Those that `rail` has too are the ones of the document's parser.
pub fn momentNamed(what: trace.LoadMoment) Named {
    const plain = "blink.user_timing";
    const of_parser = plain ++ ",rail";
    return switch (what) {
        .fetch_start => .{ .name = "fetchStart", .categories = plain, .phase = .mark },
        .response_end => .{ .name = "responseEnd", .categories = plain, .phase = .mark },
        .unload_event_start => .{ .name = "unloadEventStart", .categories = plain, .phase = .mark },
        .unload_event_end => .{ .name = "unloadEventEnd", .categories = plain, .phase = .mark },
        .dom_loading => .{ .name = "domLoading", .categories = of_parser, .phase = .mark },
        .dom_interactive => .{ .name = "domInteractive", .categories = of_parser, .phase = .mark },
        .dom_content_loaded_event_start => .{ .name = "domContentLoadedEventStart", .categories = of_parser, .phase = .mark },
        .dom_content_loaded_event_end => .{ .name = "domContentLoadedEventEnd", .categories = of_parser, .phase = .mark },
        .dom_complete => .{ .name = "domComplete", .categories = of_parser, .phase = .mark },
        .load_event_start => .{ .name = "loadEventStart", .categories = plain, .phase = .mark },
        .load_event_end => .{ .name = "loadEventEnd", .categories = plain, .phase = .mark },
    };
}

/// Every category that a record of Crane's is in, by name (Tracing.getCategories).
pub fn all(arena: std.mem.Allocator) std.mem.Allocator.Error![]const []const u8 {
    var found: std.ArrayList([]const u8) = .empty;
    for (std.enums.values(Kind)) |kind| try note(arena, &found, named(kind).categories);
    for (std.enums.values(trace.LoadMoment)) |what| try note(arena, &found, momentNamed(what).categories);
    sorting.unstable([]const u8, found.items, {}, lessThan);
    return found.items;
}

fn note(arena: std.mem.Allocator, found: *std.ArrayList([]const u8), categories: []const u8) std.mem.Allocator.Error!void {
    var each = std.mem.splitScalar(u8, categories, ',');
    next: while (each.next()) |category| {
        for (found.items) |known| if (std.mem.eql(u8, known, category)) continue :next;
        try found.append(arena, category);
    }
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// What a client has asked for: the categories that it wants, and those that it does not, each with "*" and "?" in it.
pub const Filter = struct {
    included: []const []const u8 = &.{},
    excluded: []const []const u8 = &.{},

    /// The older form: one text, with what is not wanted behind a "-".
    pub fn parse(arena: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error!Filter {
        var included: std.ArrayList([]const u8) = .empty;
        var excluded: std.ArrayList([]const u8) = .empty;
        var each = std.mem.splitScalar(u8, text, ',');
        while (each.next()) |part| {
            const category = std.mem.trim(u8, part, " \t\r\n");
            if (category.len == 0) continue;
            if (category[0] == '-') try excluded.append(arena, category[1..]) else try included.append(arena, category);
        }
        return .{ .included = included.items, .excluded = excluded.items };
    }

    /// The kinds of records that it wants. (A load's moments are one kind: who wants one of them has them all.)
    pub fn kinds(self: *const Filter) trace.Kinds {
        var wanted: trace.Kinds = .empty;
        for (std.enums.values(Kind)) |kind| if (self.wants(named(kind).categories)) wanted.insert(kind);
        return wanted;
    }

    /// Whether a record of `categories` is wanted: one of them was asked for by name, or none was, and not each of them is one that
    /// has to be asked for or that was not wanted.
    pub fn wants(self: *const Filter, categories: []const u8) bool {
        var each = std.mem.splitScalar(u8, categories, ',');
        while (each.next()) |category| if (self.names(category)) return true;
        for (self.included) |asked| if (!std.mem.startsWith(u8, asked, by_default)) return false;
        each.reset();
        while (each.next()) |category| {
            if (std.mem.startsWith(u8, category, by_default)) continue;
            for (self.excluded) |unwanted| {
                if (matches(unwanted, category)) break;
            } else return true;
        }
        return false;
    }

    /// "*" is no name of a category that has to be asked for.
    fn names(self: *const Filter, category: []const u8) bool {
        const is_hidden = std.mem.startsWith(u8, category, by_default);
        for (self.included) |asked| {
            if (is_hidden and !std.mem.startsWith(u8, asked, by_default)) continue;
            if (matches(asked, category)) return true;
        }
        return false;
    }
};

/// "*" is any text, "?" one character or none.
fn matches(pattern: []const u8, text: []const u8) bool {
    if (pattern.len == 0) return text.len == 0;
    return switch (pattern[0]) {
        '*' => for (0..text.len + 1) |from| {
            if (matches(pattern[1..], text[from..])) break true;
        } else false,
        '?' => matches(pattern[1..], text) or (text.len != 0 and matches(pattern[1..], text[1..])),
        else => text.len != 0 and pattern[0] == text[0] and matches(pattern[1..], text[1..]),
    };
}

test "what a client asks for by its categories" {
    const testing = std.testing;
    // Nothing said: all but what has to be asked for.
    const plain: Filter = .{};
    try testing.expect(plain.wants("devtools.timeline") and plain.wants("blink,devtools.timeline") and !plain.wants(hidden_timeline));
    // What DevTools, Puppeteer and Playwright say: these, and no more.
    const these: Filter = .{ .included = &.{ "toplevel", "blink.user_timing", hidden_timeline }, .excluded = &.{"*"} };
    try testing.expect(these.wants(hidden_timeline) and these.wants("blink.user_timing,rail") and !these.wants("devtools.timeline"));
    try testing.expect(these.kinds().contains(.run_task) and these.kinds().contains(.user_mark) and !these.kinds().contains(.layout));
    // Everything is not what has to be asked for.
    try testing.expect(!(Filter{ .included = &.{"*"} }).wants(hidden_timeline));
    try testing.expect((Filter{ .included = &.{by_default ++ "*"} }).wants(hidden_timeline));
    // One that has to be asked for leaves the others as they are.
    try testing.expect((Filter{ .included = &.{hidden_timeline} }).wants("devtools.timeline"));
    try testing.expect(!(Filter{ .excluded = &.{"devtools.*"} }).wants("devtools.timeline"));
    try testing.expect((Filter{ .excluded = &.{"devtools.*"} }).wants("blink,devtools.timeline"));
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const older: Filter = try .parse(arena.allocator(), " blink*,-devtools.timeline ,,");
    try testing.expect(older.wants("blink.user_timing") and older.wants("blink,devtools.timeline") and !older.wants("devtools.timeline"));
    const known = try all(arena.allocator());
    try testing.expectEqualStrings("blink", known[0]);
    for (known[1..], known[0 .. known.len - 1]) |after, before| try testing.expect(std.mem.lessThan(u8, before, after));
}
