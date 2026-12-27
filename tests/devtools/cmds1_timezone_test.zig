//! Emulation.setTimezoneOverride (GitHub #718): the time zone that Playwright's
//! `newContext({ timezoneId })` and Puppeteer's `page.emulateTimezone()` give a
//! page, which send one command for it
//! (packages/playwright-core/src/server/chromium/crPage.ts `emulateTimezone`,
//! packages/puppeteer-core/src/cdp/EmulationManager.ts `#emulateTimezone`).
//!
//! What the page says is what Chrome for Testing 160.0.8195.19 said when it was
//! asked the same (`Zone` below; wpt-results/lanes/cmds1/evidence/timezone/). The
//! override is the tab's, as in Firefox; in Chrome it is the renderer process's, and
//! an invalid id that comes after a valid one is answered with success there
//! (docs/deviations.md, [ruling cmds1-1]).

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const of_a_tab = @import("cmds1_of_a_tab.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const set = "Emulation.setTimezoneOverride";

const Zone = of_a_tab.Of(struct {
    pub const command = set;
    pub fn params(value: []const u8) struct { timezoneId: []const u8 } {
        return .{ .timezoneId = value };
    }
    pub const taken_words = "Timezone override is already in effect";
    pub const same_is_taken = false;

    /// One line of all that asks for the time zone - Date's offset, its text and
    /// a local time taken back to an instant; Intl.DateTimeFormat with no `timeZone` and
    /// with one, which stays its own; Temporal; and `toLocaleString()`, whose format V8
    /// keeps.
    pub const js =
        \\globalThis.said = () => {
        \\  const at = new Date(1719835200000), style = { dateStyle: 'short', timeStyle: 'short', hourCycle: 'h23' };
        \\  const own = new Intl.DateTimeFormat('en-US', style), berlin = new Intl.DateTimeFormat('en-US', { ...style, timeZone: 'Europe/Berlin' });
        \\  return [at.getTimezoneOffset(), at, new Date(2024, 0, 15).getTime(), own.format(at), own.resolvedOptions().timeZone, berlin.format(at), Temporal.Now.timeZoneId(), at.toLocaleString('en-US', { hourCycle: 'h23' })].join(' | ');
        \\};
    ;
    pub const one: of_a_tab.Value = .{ .value = "Asia/Tokyo", .line = "-540 | Mon Jul 01 2024 21:00:00 GMT+0900 (Japan Standard Time) | 1705244400000 | 7/1/24, 21:00 | Asia/Tokyo | 7/1/24, 14:00 | Asia/Tokyo | 7/1/2024, 21:00:00" };
    pub const two: of_a_tab.Value = .{ .value = "America/St_Johns", .line = "150 | Mon Jul 01 2024 09:30:00 GMT-0230 (Newfoundland Daylight Time) | 1705289400000 | 7/1/24, 09:30 | America/St_Johns | 7/1/24, 14:00 | America/St_Johns | 7/1/2024, 09:30:00" };

    /// A Date whose fields were read, and a format, which is made with a zone for good.
    pub const made = "kept = new Date(1719835200000); kept.getHours(); made = new Intl.DateTimeFormat()";

    pub fn keeps(page: Tab, machine: []const u8) !void {
        try testing.expectEqualStrings(try page.says("new Date(1719835200000).getHours()"), try page.says("kept.getHours()"));
        try testing.expectEqualStrings(try page.says("String(new Date(1719835200000))"), try page.says("kept"));
        try testing.expect(std.mem.indexOf(u8, machine, try page.says("made.resolvedOptions().timeZone")) != null);
    }
});
const tokyo = Zone.lineOf("Asia/Tokyo", "");

test "a client's time zone is that of Date, Intl and Temporal in every realm of the page, and an empty id gives the machine's back" {
    try Zone.inEveryRealm();
}

test "an id that names no time zone is refused, and what was in force stays" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &Zone.pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const machine = try page.says("said()");
    // Chrome's words and its list: its ICU's, by the letter - and without "Foo/Bar",
    // which Playwright's and Puppeteer's own tests send.
    const wrong = [_][]const u8{ "Foo/Bar", "Baz/Qux", "utc", "america/new_york", " Asia/Tokyo", "Asia/Tokyo ", "+05:30", "Z", "UTC+3", "GMT-3:7:9", "\u{c1}sia/Tokyo" };
    for (wrong) |id| {
        try page.refused(set, .{ .timezoneId = id }, -32602, "Invalid timezone id");
        try page.expect(machine, "said()");
    }
    _ = try page.ok(set, .{ .timezoneId = "Asia/Tokyo" });
    for (wrong) |id| {
        try page.refused(set, .{ .timezoneId = id }, -32602, "Invalid timezone id");
        try page.expect(tokyo, "said()");
    }
    try page.refused(set, .{}, -32602, "Invalid parameters");
    // Zones by other names, and offsets, which ICU knows.
    const known = [_][2][]const u8{
        .{ "UTC", "Mon Jul 01 2024 12:00:00 GMT+0000 (Coordinated Universal Time) UTC UTC" },
        .{ "GMT+05:30", "Mon Jul 01 2024 17:30:00 GMT+0530 (GMT+05:30) +05:30 +05:30" },
        .{ "US/Pacific", "Mon Jul 01 2024 05:00:00 GMT-0700 (Pacific Daylight Time) America/Los_Angeles America/Los_Angeles" },
        .{ "Asia/Kolkata", "Mon Jul 01 2024 17:30:00 GMT+0530 (India Standard Time) Asia/Calcutta Asia/Calcutta" },
        .{ "Etc/GMT+12", "Mon Jul 01 2024 00:00:00 GMT-1200 (GMT-12:00) Etc/GMT+12 Etc/GMT+12" },
        .{ "EST", "Mon Jul 01 2024 07:00:00 GMT-0500 (Eastern Standard Time) America/Panama America/Panama" },
    };
    for (known) |one| {
        _ = try page.ok(set, .{ .timezoneId = one[0] });
        try page.expect(one[1], "[new Date(1719835200000), new Intl.DateTimeFormat().resolvedOptions().timeZone, Temporal.Now.timeZoneId()].join(' ')");
    }
}

test "the time zone ends with the session that set it, and a second session hears that one is in force" {
    try Zone.endsWithItsSession();
}

test "the time zone is a page's: the connection's own session has no command for it" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &Zone.pages);
    defer fx.stop();
    try Tab.browser(&fx).refused(set, .{ .timezoneId = "Asia/Tokyo" }, -32601, "'Emulation.setTimezoneOverride' wasn't found");
}

test "two tabs of one Browser have two time zones, each its own through messages, timers, frames and promises" {
    try Zone.twoTabs();
}

test "a page and the window that it opened, which have one agent, each have their own time zone when one calls the other" {
    try Zone.anOpenedWindow();
}

test "the pages of another Browser of the process hear nothing of it" {
    try Zone.anotherBrowser();
}

test "a worker at work hears of it when its task is over, and one that starts has it from its first line" {
    try Zone.aWorkerAtWork();
}

test "the time zone outlives a navigation, a reload and a page's stay in the back/forward cache" {
    try Zone.outlivesThePage();
}

test "a tab that crashed has the time zone again in its new page" {
    try Zone.afterACrash();
}
