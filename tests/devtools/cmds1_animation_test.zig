//! CDP's Animation domain (GitHub #2489): what a client hears of the animations of its page, and what it does with them. Lighthouse enables it before it records a page; it was refused.
//!
//! Names, members and the order of the events are those that Chrome 160.0.8195.19 gave for the same page (January 1, 2027), but for what a paused animation is told as
//! (src/devtools/domains/animation.zig). Firefox and Safari have no such protocol.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const Value = std.json.Value;

const pages = [_]events.Page{
    .{
        "/page",
        "<!doctype html><title>page</title><style>@keyframes moves { from { opacity: 0 } 30% { opacity: .5; animation-timing-function: linear } to { opacity: 1 } } @keyframes fades { to { opacity: .2 } }" ++
            "#a { animation: moves 200s ease-in .1s 3 alternate both } #b::before { content: 'x'; animation: fades 300s infinite } #t { opacity: 1; transition: opacity 400s ease-out 50ms } #t.x { opacity: 0 }" ++
            "#s { overflow: auto; height: 100px } #in { height: 900px; animation: fades linear; animation-timeline: scroll() }</style><p id=a>a</p><p id=b>b</p><p id=t>t</p><p id=w>w</p>",
        "",
    },
    .{ "/other", "<!doctype html><title>other</title><style>@keyframes fades { to { opacity: .2 } } p { animation: fades 300s }</style><p>p</p>", "" },
};

const no_such = "Could not find animation with given id";

/// A client with the domain on, and how much of what it was told is read.
const Watch = struct {
    page: Tab,
    from: usize,

    fn on(page: Tab) !Watch {
        const from = page.fx.rec.log.items.len;
        _ = try page.ok("Animation.enable", .{});
        return .{ .page = page, .from = from };
    }

    /// The next event `name` of the animation whose name is `of`, or whose id, where the event says no more.
    fn next(self: *Watch, name: []const u8, path: []const u8, of: []const u8) !Value {
        const at = try self.page.hears(name, self.from, &.{.{ .path = path, .equals = of }});
        self.from = at + 1;
        return self.page.fx.rec.at(at);
    }

    /// It began: the animation, as it is told.
    fn started(self: *Watch, name: []const u8) !Value {
        const told = cdp.at(try self.next("Animation.animationStarted", "params.animation.name", name), "params.animation").?;
        // It was told of as one that is made before that.
        try testing.expect(self.page.fx.rec.eventIndex("Animation.animationCreated", self.page.session, 0, &.{.{ .path = "params.id", .equals = id(told) }}).? < self.from);
        return told;
    }

    fn updated(self: *Watch, name: []const u8) !Value {
        return cdp.at(try self.next("Animation.animationUpdated", "params.animation.name", name), "params.animation").?;
    }

    fn canceled(self: *Watch, animation: Value) !void {
        _ = try self.next("Animation.animationCanceled", "params.id", id(animation));
    }

    /// The page has come two frames further, and the client was told nothing of the domain's since.
    fn nothing(self: *Watch) !void {
        try self.page.expect("true", frames_pass);
        for (self.page.fx.rec.log.items[self.from..], self.from..) |_, i| {
            const event = self.page.fx.rec.at(i);
            const method = cdp.stringAt(event, "method") orelse continue;
            if (!std.mem.startsWith(u8, method, "Animation.")) continue;
            std.debug.print("{f}\n", .{std.json.fmt(event, .{})});
            return error.Told;
        }
    }
};

const frames_pass = "new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(() => setTimeout(() => done(true), 20))))";

fn id(animation: Value) []const u8 {
    return cdp.stringAt(animation, "id").?;
}

fn expectNumber(expected: f64, value: Value, path: []const u8) !void {
    const found: f64 = switch (cdp.at(value, path) orelse return error.NoNumber) {
        .integer => |number| @floatFromInt(number),
        .float => |number| number,
        else => return error.NoNumber,
    };
    errdefer std.debug.print("{s} of {f}\n", .{ path, std.json.fmt(value, .{}) });
    try testing.expectApproxEqAbs(expected, found, 0.001);
}

fn expectText(expected: []const u8, value: Value, path: []const u8) !void {
    errdefer std.debug.print("{s} of {f}\n", .{ path, std.json.fmt(value, .{}) });
    try testing.expectEqualStrings(expected, cdp.stringAt(value, path) orelse return error.NoText);
}

/// The backend id of the element that `selector` finds.
fn backendIdOf(page: Tab, selector: []const u8) !f64 {
    const found = try page.ok("Runtime.evaluate", .{ .expression = try page.format("document.querySelector('{s}')", .{selector}) });
    const node = try page.ok("DOM.describeNode", .{ .objectId = cdp.stringAt(found, "result.objectId").? });
    return @floatFromInt(cdp.at(node, "node.backendNodeId").?.integer);
}

test "cmds1: a client hears of the animations of its page, those that run already and those that come" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        try page.go("/page");
        var watch: Watch = try .on(page);

        // Of a style, with all that it says.
        const moves = try watch.started("moves");
        try expectText("CSSAnimation", moves, "type");
        try expectText("running", moves, "playState");
        try testing.expect(!cdp.at(moves, "pausedState").?.bool);
        try expectNumber(1, moves, "playbackRate");
        for ([_]struct { f64, []const u8 }{ .{ 200_000, "source.duration" }, .{ 100, "source.delay" }, .{ 0, "source.endDelay" }, .{ 3, "source.iterations" }, .{ 0, "source.iterationStart" } }) |one| try expectNumber(one[0], moves, one[1]);
        for ([_][2][]const u8{ .{ "alternate", "source.direction" }, .{ "both", "source.fill" }, .{ "linear", "source.easing" }, .{ "moves", "source.keyframesRule.name" } }) |one| try expectText(one[0], moves, one[1]);
        try expectNumber(try backendIdOf(page, "#a"), moves, "source.backendNodeId");
        const keyframes = cdp.at(moves, "source.keyframesRule.keyframes").?.array.items;
        try testing.expectEqual(3, keyframes.len);
        for (keyframes, [_][2][]const u8{ .{ "0%", "ease-in" }, .{ "30%", "linear" }, .{ "100%", "ease-in" } }) |keyframe, one| {
            try expectText(one[0], keyframe, "offset");
            try expectText(one[1], keyframe, "easing");
        }
        // One without an end has no number of iterations; it is the pseudo-element's, which is a node of its own.
        const fades = try watch.started("fades");
        try testing.expect(cdp.at(fades, "source.iterations") == null);
        try testing.expect(cdp.at(fades, "source.backendNodeId").?.integer != @as(i64, @intFromFloat(try backendIdOf(page, "#b"))));
        // Again is no news.
        _ = try page.ok("Animation.enable", .{});
        try watch.nothing();

        // A transition has no keyframes that anybody wrote.
        try page.run("t.className = 'x'");
        const transition = try watch.started("opacity");
        try expectText("CSSTransition", transition, "type");
        try expectText("backwards", transition, "source.fill");
        try expectText("ease-out", transition, "source.easing");
        try testing.expect(cdp.at(transition, "source.keyframesRule") == null);
        try page.run("t.remove()");
        try watch.canceled(transition);

        // Of a script, and each change that is another animation for who looks at it.
        try page.run("globalThis.its = w.animate({ opacity: [0, 1] }, { duration: 300000, id: 'script', direction: 'alternate-reverse', easing: 'steps(2)' })");
        const script = try watch.started("script");
        try expectText("WebAnimation", script, "type");
        try expectText("alternate-reverse", script, "source.direction");
        try page.run("its.effect.updateTiming({ duration: 500000 })");
        try expectNumber(500_000, try watch.updated("script"), "source.duration");
        try page.run("its.updatePlaybackRate(2)");
        try expectNumber(2, try watch.updated("script"), "playbackRate");
        try page.run("its.pause()");
        const paused = try watch.updated("script");
        try expectText("paused", paused, "playState");
        try testing.expect(cdp.at(paused, "pausedState").?.bool);
        try page.run("its.play()");
        try expectText("running", try watch.updated("script"), "playState");
        try page.run("its.finish()");
        try expectText("finished", try watch.updated("script"), "playState");
        try page.run("its.cancel()");
        try watch.canceled(script);

        // One that the scrolling drives.
        try page.run("document.body.insertAdjacentHTML('beforeend', '<div id=s><div id=in>in</div></div>')");
        const scrolled = try watch.started("fades");
        try expectNumber(try backendIdOf(page, "#s"), scrolled, "viewOrScrollTimeline.sourceNodeId");
        try expectText("vertical", scrolled, "viewOrScrollTimeline.axis");
        try expectNumber(0, scrolled, "viewOrScrollTimeline.startOffset");
        try expectNumber(800, scrolled, "viewOrScrollTimeline.endOffset");

        // Another page, with no other word of the client's.
        try watch.nothing();
        try page.go("/other");
        const other = try watch.started("fades");
        try expectNumber(300_000, other, "source.duration");
        try page.refused("Animation.getCurrentTime", .{ .id = id(moves) }, -32000, no_such);
        _ = try page.ok("Animation.disable", .{});
        watch.from = fx.rec.log.items.len;
        try page.run("document.body.animate({ opacity: [0, 1] }, 1000)");
        try watch.nothing();
    }
}

test "cmds1: a client stops, sets and asks an animation" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        try page.go("/page");
        try page.refused("Animation.getCurrentTime", .{ .id = "1" }, -32000, no_such);
        var watch: Watch = try .on(page);
        const its = id(try watch.started("moves"));
        const all = &[_][]const u8{its};
        const state = "(([it]) => `${it.playState} ${it.currentTime} ${it.effect.getTiming().duration} ${it.effect.getTiming().delay}`)(a.getAnimations())";

        _ = try page.ok("Animation.setPaused", .{ .animations = all, .paused = true });
        try testing.expect(cdp.at(try watch.updated("moves"), "pausedState").?.bool);
        _ = try page.ok("Animation.seekAnimations", .{ .animations = all, .currentTime = 250 });
        try page.expect("paused 250 200000 100", state);
        try expectNumber(250, try page.ok("Animation.getCurrentTime", .{ .id = its }), "currentTime");
        _ = try page.ok("Animation.seekAnimations", .{ .animations = all, .currentTimes = &[_]f64{350} });
        _ = try page.ok("Animation.setTiming", .{ .animationId = its, .duration = 700_000, .delay = 30 });
        try page.expect("paused 350 700000 30", state);
        _ = try page.ok("Animation.setPaused", .{ .animations = all, .paused = false });
        try page.expect("running", "a.getAnimations()[0].playState");
        const object = try page.ok("Animation.resolveAnimation", .{ .animationId = its });
        try expectText("CSSAnimation", object, "remoteObject.className");

        // What there is none of, and what says nothing or two things.
        for ([_][]const u8{ "0", "x" }) |none| {
            try page.refused("Animation.setPaused", .{ .animations = &[_][]const u8{none}, .paused = true }, -32000, no_such);
            try page.refused("Animation.seekAnimations", .{ .animations = &[_][]const u8{none}, .currentTime = 1 }, -32000, no_such);
            try page.refused("Animation.setTiming", .{ .animationId = none, .duration = 1, .delay = 1 }, -32000, no_such);
            try page.refused("Animation.resolveAnimation", .{ .animationId = none }, -32000, no_such);
            _ = try page.ok("Animation.releaseAnimations", .{ .animations = &[_][]const u8{none} });
        }
        try page.refused("Animation.seekAnimations", .{ .animations = all }, -32600, "Only one of current_time or current_times may be set.");
        // One that the client has let go of goes on.
        _ = try page.ok("Animation.releaseAnimations", .{ .animations = all });
        try page.refused("Animation.getCurrentTime", .{ .id = its }, -32000, no_such);
        try page.expect("running", "a.getAnimations()[0].playState");

        // The time of the page's timeline, which the next page's has too, and none when the client is done.
        const stands = "(async () => { const was = document.timeline.currentTime; await " ++ frames_pass ++ "; return document.timeline.currentTime === was; })()";
        try page.expect("false", stands);
        _ = try page.ok("Animation.setPlaybackRate", .{ .playbackRate = 0 });
        try expectNumber(0, try page.ok("Animation.getPlaybackRate", .{}), "playbackRate");
        try page.expect("true", stands);
        try page.go("/other");
        try page.expect("true", stands);
        try expectNumber(0, try page.ok("Animation.getPlaybackRate", .{}), "playbackRate");
        _ = try page.ok("Animation.disable", .{});
        try expectNumber(1, try page.ok("Animation.getPlaybackRate", .{}), "playbackRate");
        try page.expect("false", stands);
    }
}

test "a client has the transition that it was told of, which no script had asked for" {
    // A transition has no object before somebody gets it (GitHub #1543). A client that was told of one may name it for as long as a script could have it.
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        try page.go("/page");
        var watch: Watch = try .on(page);
        try page.run("t.offsetHeight; t.className = 'x'");
        const its = id(try watch.started("opacity"));
        // The client has it and lets it go, and no script of the page has asked: it runs on.
        for (0..2) |_| {
            const held = cdp.stringAt(try page.ok("Animation.resolveAnimation", .{ .animationId = its }), "remoteObject.objectId").?;
            _ = try page.ok("Runtime.releaseObject", .{ .objectId = held });
            _ = try page.ok("HeapProfiler.collectGarbage", .{});
            try page.expect("true", frames_pass);
        }
        _ = try page.ok("Animation.getCurrentTime", .{ .id = its });

        const object = cdp.stringAt(try page.ok("Animation.resolveAnimation", .{ .animationId = its }), "remoteObject.objectId").?;
        const found = try page.ok("Runtime.callFunctionOn", .{
            .objectId = object,
            .functionDeclaration = "function () { this.mark = 7; const [one] = t.getAnimations(); return [this === one, this.effect.target === t, this.timeline === document.timeline, this.effect.getKeyframes().map((k) => k.opacity)].join(); }",
            .returnByValue = true,
        });
        try expectText("true,true,true,1,0", found, "result.value");

        // It is set as one of a script is, and ends; and is there still, with what was put on it.
        _ = try page.ok("Animation.setTiming", .{ .animationId = its, .duration = 700_000, .delay = 0 });
        try expectNumber(700_000, try watch.updated("opacity"), "source.duration");
        _ = try page.ok("Runtime.callFunctionOn", .{ .objectId = object, .functionDeclaration = "function () { this.finish(); }" });
        try page.expect("true", frames_pass);
        _ = try page.ok("HeapProfiler.collectGarbage", .{});
        try expectNumber(700_000, try page.ok("Animation.getCurrentTime", .{ .id = its }), "currentTime");
        const again = cdp.stringAt(try page.ok("Animation.resolveAnimation", .{ .animationId = its }), "remoteObject.objectId").?;
        try expectText("7 finished", try page.ok("Runtime.callFunctionOn", .{ .objectId = again, .functionDeclaration = "function () { return this.mark + ' ' + this.playState; }", .returnByValue = true }), "result.value");
    }
}
