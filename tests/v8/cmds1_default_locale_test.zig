//! engine.setDefaultLocale [default_locale] (GitHub #1306): the locale that script of a
//! tab, or of a worker, has where it names none. V8 has one for an isolate, and its
//! public API can empty it and not set it: the adapter calls V8's own setter, which it
//! declares by itself (v8_wrapper.cpp v8::internal::Isolate::set_default_locale; asked
//! for in https://issues.chromium.org/issues/589285004). A V8 without that symbol does
//! not link; one whose setter does something else fails here, so this file is what a new
//! V8 is asked first. What holds for a tab is asked in cmds1_tab_region.zig.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const runtime = @import("runtime");
const region = @import("cmds1_tab_region.zig");

const Locale = struct {
    pub const wrong = error.InvalidLocale;
    pub const unknown = "deutsch";
    pub const ask = "[(1234.5).toLocaleString().replace('\\u00a0', '_'), Intl.NumberFormat().resolvedOptions().locale, 'I'.toLocaleLowerCase(), ['h', 'ch', 'cz'].sort((x, y) => x.localeCompare(y)).join('-'), new Date(1719835200000).toLocaleDateString(undefined, { month: 'long', timeZone: 'UTC' }), (1.5).toLocaleString('de')].join()";
    pub const one: region.Value = .{ .name = "cs-CZ", .line = "1_234,5,cs-CZ,i,cz-h-ch,červenec,1,5" };
    pub const two: region.Value = .{ .name = "tr-TR", .line = "1.234,5,tr-TR,ı,ch-cz-h,Temmuz,1,5" };

    pub fn set(agent: *engine.Agent, tab: ?*runtime.TabScope, name: ?[]const u8) !void {
        return engine.setDefaultLocale(agent, tab, name);
    }
};
const ask = Locale.ask;
const czech = Locale.one.line;
const turkish = Locale.two.line;
const OfATab = region.Of(Locale);

test "V8's own setter of one isolate's default locale gives that isolate its locale, and no other isolate of the process" {
    try region.onThread(struct {
        fn body() !void {
            const page = try region.Page.open();
            defer page.close();
            const realm = try page.realm(null, 1, null);
            defer engine.destroyWindowRealm(realm, .global_detached);
            const machine = try region.say(realm, ask);
            defer testing.allocator.free(machine);
            try engine.setDefaultLocale(page.agent, null, "cs-CZ");
            try region.expect(czech, realm, ask);

            // Another Browser of the process, which asks for its locale while this one has its own.
            const Other = struct {
                machine: []const u8,
                result: anyerror!void = {},

                fn thread(self: *@This()) void {
                    self.result = self.live();
                }

                fn live(self: *@This()) !void {
                    const theirs = try region.Page.open();
                    defer theirs.close();
                    const window = try theirs.realm(null, 1, null);
                    defer engine.destroyWindowRealm(window, .global_detached);
                    try region.expect(self.machine, window, ask);
                    try engine.setDefaultLocale(theirs.agent, null, "tr-TR");
                    try region.expect(turkish, window, ask);
                }
            };
            var other: Other = .{ .machine = machine };
            const thread = try std.Thread.spawn(.{}, Other.thread, .{&other});
            thread.join();
            try other.result;
            try region.expect(czech, realm, ask);
            try engine.setDefaultLocale(page.agent, null, null);
            try region.expect(machine, realm, ask);
        }
    }.body);
}

test "every realm of an agent has the locale that the agent is given, as a worker's has, and what V8 kept of the old one goes" {
    try region.onThread(struct {
        fn body() !void {
            const page = try region.Page.open();
            defer page.close();
            const early = try page.realm(null, 1, null);
            defer engine.destroyWindowRealm(early, .global_detached);
            const machine = try region.say(early, ask);
            defer testing.allocator.free(machine);
            // An object keeps the locale that it was made with. V8 keeps formats and a
            // collator for script that names no locale, and optimizes `localeCompare()` for
            // the locale of then: each call after a change is the new one's.
            try region.run(early, "made = Intl.NumberFormat(); own = new Intl.NumberFormat('de')");
            try region.run(early, "hot = () => " ++ ask ++ "; for (let i = 0; i < 3000; i++) hot()");
            for ([_]?[]const u8{ "cs-CZ", "tr-TR", "cs-CZ", null }) |name| {
                try engine.setDefaultLocale(page.agent, null, name);
                const line = if (name) |given| (if (given[0] == 'c') czech else turkish) else machine;
                try region.expect(line, early, ask);
                try region.expect(line, early, "hot()");
                try region.run(early, "for (let i = 0; i < 3000; i++) hot()");
                try region.expect(line, early, "hot()");
                try region.expect("1.5 1,5", early, "[made.format(1.5), own.format(1.5)].join(' ')");
                const late = try page.realm(null, 2, null);
                defer engine.destroyWindowRealm(late, .global_detached);
                try region.expect(line, late, ask);
            }
            // The agent as a whole: nothing asks which realm it is.
            try testing.expectEqual(@as(u64, 0), page.asks());
        }
    }.body);
}

test "a name of a locale is read as BCP 47 and as ICU write it, and what has not the structure of one is refused" {
    try region.onThread(struct {
        fn body() !void {
            const page = try region.Page.open();
            defer page.close();
            const realm = try page.realm(null, 1, null);
            defer engine.destroyWindowRealm(realm, .global_detached);
            const says = "[Intl.NumberFormat().resolvedOptions().locale, Intl.DateTimeFormat().resolvedOptions().locale].join(' ')";
            // As Chrome 160 reads them (wpt-results/lanes/cmds1/evidence/locale/names-chrome160.txt).
            const known = [_][2][]const u8{
                .{ "de-DE", "de-DE de-DE" },                               .{ "de_DE", "de-DE de-DE" },
                .{ "DE-de", "de-DE de-DE" },                               .{ "fr", "fr fr" },
                .{ "zz-ZZ", "zz-ZZ zz-ZZ" },                               .{ "qaa", "qaa qaa" },
                .{ "iw", "he he" },                                        .{ "no", "no no" },
                .{ "cmn-Hans-CN", "zh-Hans-CN zh-Hans-CN" },               .{ "sr-Latn-RS", "sr-Latn-RS sr-Latn-RS" },
                .{ "de-DE-1996", "de-DE-1996 de-DE-1996" },                .{ "en_US_POSIX", "en-US en-US" },
                .{ "en-US-u-nu-arab", "en-US-u-nu-arab en-US-u-nu-arab" }, .{ "en_US@calendar=buddhist", "en-US en-US-u-ca-buddhist" },
                .{ "de-DE-x-a", "de-DE de-DE" },                           .{ "und", "und und" },
            };
            for (known) |one| {
                try engine.setDefaultLocale(page.agent, null, one[0]);
                region.expect(one[1], realm, says) catch |err| {
                    std.debug.print("for {s}\n", .{one[0]});
                    return err;
                };
            }
            for ([_][]const u8{ "", "deutsch", "x-foo", "e", "i-klingon", " de", "de-", "de--DE", "C", "de-DE\x00", "d\xc3\xa9", "root", "aaaaaaaaa", "de-aaaaaaaaa", "@calendar=buddhist", "\xff" }) |name| {
                testing.expectError(error.InvalidLocale, engine.setDefaultLocale(page.agent, null, name)) catch |err| {
                    std.debug.print("for {s}\n", .{name});
                    return err;
                };
                try region.expect("und und", realm, says);
            }
        }
    }.body);
}

test "each tab of an agent has its own locale, in its frames, isolated worlds and worklets" {
    try region.onThread(OfATab.eachTabHasItsOwn);
}

test "script that called into another tab's realm goes on in its own tab's locale" {
    try region.onThread(OfATab.afterACallIntoAnotherTab);
}

test "a promise job has the locale of its own realm, where a page and the window that it opened have one queue" {
    try region.onThread(OfATab.inAPromiseJob);
}

test "an agent is asked for no locale while no tab of it has one, whatever another agent's have" {
    try region.onThread(OfATab.askedForOnlyWhileThereIsOne);
}

test "a tab's locale ends with the tab, and with its agent" {
    try region.onThread(OfATab.endsWithTheTab);
}

test "a tab has a time zone and a locale, each without the other" {
    try region.onThread(struct {
        fn body() !void {
            const page = try region.Page.open();
            defer page.close();
            const tabs = [_]*runtime.TabScope{ try runtime.TabScope.create(testing.allocator, 1), try runtime.TabScope.create(testing.allocator, 2) };
            defer for (tabs) |tab| tab.release();
            const one = try page.realm(tabs[0], 1, null);
            defer engine.destroyWindowRealm(one, .global_detached);
            const two = try page.realm(tabs[1], 1, null);
            defer engine.destroyWindowRealm(two, .global_detached);
            const zone = "Intl.DateTimeFormat().resolvedOptions().timeZone";
            const machine = try region.say(two, ask);
            defer testing.allocator.free(machine);
            const own_zone = try region.say(two, zone);
            defer testing.allocator.free(own_zone);
            try engine.setSystemTimeZone(page.agent, tabs[0], "Asia/Tokyo");
            try engine.setDefaultLocale(page.agent, tabs[1], "cs-CZ");
            for (0..3) |_| {
                try region.expect(machine, one, ask);
                try region.expect("Asia/Tokyo", one, zone);
                try region.expect(czech, two, ask);
                try region.expect(own_zone, two, zone);
            }
            try engine.setDefaultLocale(page.agent, tabs[0], "tr-TR");
            try engine.setSystemTimeZone(page.agent, tabs[0], null);
            try region.expect(turkish, one, ask);
            try region.expect(own_zone, one, zone);
            // The last that a tab of the agent has goes, and V8 asks before no call any more.
            try engine.setDefaultLocale(page.agent, tabs[0], null);
            try engine.setDefaultLocale(page.agent, tabs[1], null);
            const then = page.asks();
            try region.expect(machine, one, ask);
            try region.expect(machine, two, ask);
            try testing.expectEqual(then, page.asks());
        }
    }.body);
}
