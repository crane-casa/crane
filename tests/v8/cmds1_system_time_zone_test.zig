//! engine.setSystemTimeZone [system_time_zone] (GitHub #718): the time zone that a
//! client gives a tab, or a worker's agent. V8 has one for the process - ICU's
//! default - and an isolate has many tabs: what holds for a tab is asked in
//! cmds1_tab_region.zig, with Date's offset, Intl.DateTimeFormat with no `timeZone` and
//! with one, and Temporal.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const runtime = @import("runtime");
const region = @import("cmds1_tab_region.zig");

const Zone = struct {
    pub const wrong = error.InvalidTimeZone;
    pub const unknown = "Foo/Bar";
    pub const ask = "[new Date(1719835200000).getTimezoneOffset(), Intl.DateTimeFormat().resolvedOptions().timeZone, Intl.DateTimeFormat('en', { timeZone: 'Europe/Berlin' }).resolvedOptions().timeZone, Temporal.Now.timeZoneId()].join()";
    pub const one: region.Value = .{ .name = "Asia/Tokyo", .line = "-540,Asia/Tokyo,Europe/Berlin,Asia/Tokyo" };
    pub const two: region.Value = .{ .name = "America/St_Johns", .line = "150,America/St_Johns,Europe/Berlin,America/St_Johns" };

    pub fn set(agent: *engine.Agent, tab: ?*runtime.TabScope, name: ?[]const u8) !void {
        return engine.setSystemTimeZone(agent, tab, name);
    }
};
const ask = Zone.ask;
const tokyo = Zone.one.line;
const st_johns = Zone.two.line;
const OfATab = region.Of(Zone);

test "every realm of an agent has the time zone that the agent is given, as a worker's has, until it is given the machine's back" {
    try region.onThread(struct {
        fn body() !void {
            const page = try region.Page.open();
            defer page.close();
            const early = try page.realm(null, 1, null);
            defer engine.destroyWindowRealm(early, .global_detached);
            const machine = try region.say(early, ask);
            defer testing.allocator.free(machine);
            // A Date keeps the fields that were read off it, for the zone of then.
            try region.run(early, "kept = new Date(1719835200000); kept.getHours(); made = Intl.DateTimeFormat()");
            try engine.setSystemTimeZone(page.agent, null, "Asia/Tokyo");
            try region.expect(tokyo, early, ask);
            try region.expect("21,true", early, "[kept.getHours(), made.resolvedOptions().timeZone != 'Asia/Tokyo'].join()");
            const late = try page.realm(null, 2, null);
            defer engine.destroyWindowRealm(late, .global_detached);
            try region.expect(tokyo, late, ask);
            for ([_][]const u8{ "Foo/Bar", "", "asia/tokyo", "Asia/Tokyo\x00", "\xff" }) |name| {
                try testing.expectError(error.InvalidTimeZone, engine.setSystemTimeZone(page.agent, null, name));
                try region.expect(tokyo, late, ask);
            }
            try engine.setSystemTimeZone(page.agent, null, "America/St_Johns");
            try region.expect(st_johns, early, ask);
            try region.expect("9", early, "kept.getHours()");
            try engine.setSystemTimeZone(page.agent, null, null);
            try region.expect(machine, early, ask);
            try region.expect(machine, late, ask);
            // Each Date hears of every change that comes after it was made: V8 takes the
            // fields of one of the first zone for the second's (putTimeZoneInForce).
            try region.run(early, "dates = []");
            for (0..3) |_| for ([_]?[]const u8{ "Asia/Tokyo", "America/St_Johns", "Europe/Berlin", null }) |name| {
                try engine.setSystemTimeZone(page.agent, null, name);
                try region.run(early, "dates.push(new Date(1719835200000))");
                try region.expect("", early, "dates.map(date => date.getHours() - new Date(1719835200000).getHours()).filter(wrong => wrong)");
            };
            // The agent as a whole: nothing asks which realm it is.
            try testing.expectEqual(@as(u64, 0), page.asks());
        }
    }.body);
}

test "each tab of an agent has its own time zone, in its frames, isolated worlds and worklets" {
    try region.onThread(OfATab.eachTabHasItsOwn);
}

test "script that called into another tab's realm goes on in its own tab's time zone" {
    try region.onThread(OfATab.afterACallIntoAnotherTab);
}

test "a promise job has the time zone of its own realm, where a page and the window that it opened have one queue" {
    try region.onThread(OfATab.inAPromiseJob);
}

test "an agent is asked for no time zone while no tab of it has one, whatever another agent's have" {
    try region.onThread(OfATab.askedForOnlyWhileThereIsOne);
}

test "a tab's time zone ends with the tab, and with its agent" {
    try region.onThread(OfATab.endsWithTheTab);
}
