//! Emulation.setLocaleOverride (GitHub #1306): the locale that Playwright's
//! `newContext({ locale })` gives each page of its context
//! (packages/playwright-core/src/server/chromium/crPage.ts `emulateLocale`), for what
//! script does in no locale of its own: `Intl` without one, `toLocaleString()` and its
//! kin, `localeCompare()`, `toLocaleLowerCase()`. `navigator.language` and the
//! Accept-Language header are another command's, setUserAgentOverride, which a client
//! sends to a worker's session too (crPage.ts `_onAttachedToTarget`): the last test.
//!
//! What the page says is what Chrome for Testing 160.0.8195.19 said when it was asked
//! the same, and so do Firefox 162.0.1 and WebKit 27.2 as Playwright drives them
//! (wpt-results/lanes/cmds1/evidence/locale/). The override is the tab's, as the time
//! zone's is and as Firefox's is; Chrome's is the renderer process's, WebKit's the web
//! process's (docs/deviations.md).

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const of_a_tab = @import("cmds1_of_a_tab.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const set = "Emulation.setLocaleOverride";
const taken = "Another locale override is already in effect";

/// What an optimized function says of the locale, and one that is new.
const warm = "() => [(1.5).toLocaleString(), 'I'.toLocaleLowerCase(), ['h', 'ch'].sort((x, y) => x.localeCompare(y)).join('')].join(' ')";

const Locale = of_a_tab.Of(struct {
    pub const command = set;
    pub fn params(value: []const u8) struct { locale: []const u8 } {
        return .{ .locale = value };
    }
    pub const taken_words = taken;
    pub const same_is_taken = true;

    /// One line of what script does in no locale of its own: a number, the names of
    /// `Intl`'s own locales, a date in figures and in words, a letter's case, an order,
    /// a BigInt and an array; and a number in a locale of its own, which it keeps.
    pub const js =
        \\globalThis.said = () => {
        \\  const at = new Date(1719835200000), plain = text => text.replace(/[\u00a0\u202f]/g, '_'), utc = { timeZone: 'UTC' };
        \\  return [plain((1234567.5).toLocaleString()), Intl.NumberFormat().resolvedOptions().locale, new Intl.DateTimeFormat().resolvedOptions().locale, plain(at.toLocaleDateString(undefined, utc)), at.toLocaleDateString(undefined, { month: 'long', ...utc }), 'I'.toLocaleLowerCase(), ['h', 'ch', 'cz'].sort((a, b) => a.localeCompare(b)).join(' '), [2n, 'i'].map(one => one.toLocaleString()).join(' '), (1.5).toLocaleString('de')].join(' | ');
        \\};
    ;
    pub const one: of_a_tab.Value = .{ .value = "cs-CZ", .line = "1_234_567,5 | cs-CZ | cs-CZ | 1. 7. 2024 | červenec | i | cz h ch | 2 i | 1,5" };
    pub const two: of_a_tab.Value = .{ .value = "tr-TR", .line = "1.234.567,5 | tr-TR | tr-TR | 01.07.2024 | Temmuz | ı | ch cz h | 2 i | 1,5" };

    /// A format, which is made with a locale for good, and a function that V8 has
    /// optimized for the locale of then.
    pub const made = "made = Intl.NumberFormat(); hot = " ++ warm ++ "; for (let i = 0; i < 20000; i++) hot()";

    pub fn keeps(page: Tab, machine: []const u8) !void {
        try testing.expect(std.mem.indexOf(u8, machine, try page.format("| {s} |", .{try page.says("made.resolvedOptions().locale")})) != null);
        try testing.expectEqualStrings(try page.says("(" ++ warm ++ ")()"), try page.says("hot()"));
    }
});

test "a client's locale is that of Intl, toLocaleString() and localeCompare() in every realm of the page, and an empty one gives the machine's back" {
    try Locale.inEveryRealm();
}

test "no locale at all gives the machine's back too" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &Locale.pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const machine = try page.says("said()");
    try Locale.give(page, "cs-CZ");
    _ = try page.ok(set, .{});
    try page.expect(machine, "said()");
}

test "a name of a locale is read as ICU and as BCP 47 write it, and what names none is refused and changes nothing" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &Locale.pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const machine = try page.says("said()");
    // Chrome 160's words, and what it refuses.
    const wrong = [_][]const u8{ "deutsch", "x-foo", "e", "i-klingon", " de", "de-", "de--DE", "C", "de-DE\x00", "d\u{e9}", "root", "aaaaaaaaa", "de-DE;", "@calendar=buddhist" };
    for (wrong) |name| {
        try page.refused(set, .{ .locale = name }, -32000, "Invalid locale name");
        try page.expect(machine, "said()");
    }
    // Each with what `Intl.NumberFormat` and `Intl.DateTimeFormat` then call it.
    const known = [_][3][]const u8{
        .{ "de-DE", "de-DE", "de-DE" },
        .{ "de_DE", "de-DE", "de-DE" },
        .{ "DE-de", "de-DE", "de-DE" },
        .{ "fr", "fr", "fr" },
        // Structure alone is asked for: nobody has data for these two.
        .{ "zz-ZZ", "zz-ZZ", "zz-ZZ" },
        .{ "qaa", "qaa", "qaa" },
        // Old names have their new ones.
        .{ "iw", "he", "he" },
        .{ "cmn-Hans-CN", "zh-Hans-CN", "zh-Hans-CN" },
        .{ "no", "no", "no" },
        .{ "sr-Latn-RS", "sr-Latn-RS", "sr-Latn-RS" },
        .{ "de-DE-1996", "de-DE-1996", "de-DE-1996" },
        // What it says of numbers and calendars holds for them.
        .{ "ar-EG", "ar-EG", "ar-EG" },
        .{ "en-US-u-ca-buddhist-nu-latn", "en-US-u-nu-latn", "en-US-u-ca-buddhist-nu-latn" },
        .{ "en_US@calendar=buddhist", "en-US", "en-US-u-ca-buddhist" },
        .{ "en_US_POSIX", "en-US", "en-US" },
        .{ "de-DE-x-a", "de-DE", "de-DE" },
        .{ "und", "und", "und" },
    };
    for (known) |one| {
        _ = try page.ok(set, .{ .locale = one[0] });
        page.expect(try page.format("{s} {s}", .{ one[1], one[2] }), "[Intl.NumberFormat().resolvedOptions().locale, Intl.DateTimeFormat().resolvedOptions().locale].join(' ')") catch |err| {
            std.debug.print("for {s}\n", .{one[0]});
            return err;
        };
    }
    try page.refused(set, .{ .locale = "deutsch" }, -32000, "Invalid locale name");
    try page.expect("und", "Intl.NumberFormat().resolvedOptions().locale");
}

test "the locale ends with the session that set it, and a second session hears that one is in force" {
    try Locale.endsWithItsSession();
}

test "two tabs of one Browser have two locales, each its own through messages, timers, frames and promises" {
    try Locale.twoTabs();
}

test "a page and the window that it opened, which have one agent, each have their own locale when one calls the other" {
    try Locale.anOpenedWindow();
}

test "the pages of another Browser of the process hear nothing of the locale" {
    try Locale.anotherBrowser();
}

test "a worker at work hears of the locale when its task is over, and one that starts has it from its first line" {
    try Locale.aWorkerAtWork();
}

test "the locale outlives a navigation, a reload and a page's stay in the back/forward cache" {
    try Locale.outlivesThePage();
}

test "a tab that crashed has the locale again in its new page" {
    try Locale.afterACrash();
}

test "a tab has the time zone and the locale that a client gives it, each without the other" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &Locale.pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const machine = try page.says("said()");
    const zone = "[new Date(1719835200000).getTimezoneOffset(), Intl.DateTimeFormat().resolvedOptions().timeZone].join(' ')";
    const own_zone = try page.says(zone);
    const worker = "ask(new Worker('/worker.js'))";
    _ = try page.ok("Emulation.setTimezoneOverride", .{ .timezoneId = "Asia/Tokyo" });
    try page.expect(machine, "said()");
    try Locale.give(page, "cs-CZ");
    try page.expect("-540 Asia/Tokyo", zone);
    try page.expect(Locale.lineOf("cs-CZ", ""), "said()");
    try page.expect(Locale.lineOf("cs-CZ", ""), worker);
    _ = try page.ok("Emulation.setTimezoneOverride", .{ .timezoneId = "" });
    try page.expect(own_zone, zone);
    try page.expect(Locale.lineOf("cs-CZ", ""), "said()");
    _ = try page.ok("Emulation.setTimezoneOverride", .{ .timezoneId = "Asia/Tokyo" });
    try Locale.give(page, "");
    try page.expect("-540 Asia/Tokyo", zone);
    try page.expect(machine, "said()");
    try page.expect(machine, worker);
}

test "the languages that a client gives a worker's own session are its navigator's and its requests' from its first line on, and go with the session" {
    // As Chrome 160 has it (wpt-results/lanes/cmds1/evidence/locale/worker-languages-chrome160.txt), but
    // for `navigator.languages` once the session has gone, which stays there as it was.
    var fx: events.Fixture = .{};
    try fx.start(.{}, &.{
        .{ "/page", "<!doctype html><title>page</title><script>const ask = (worker, what) => new Promise(said => { worker.onmessage = e => said(e.data); worker.postMessage(what) })</script>", "" },
        .{ "/speaks.js", "const seen = async () => [navigator.language, navigator.languages, (await (await fetch('/echo')).text()).match(/\\naccept-language: (.*)/i)[1].trim()].join(' | '), first = seen(); onmessage = async e => postMessage(await (e.data == 'first' ? first : seen()))", "" },
        .{ "/echo", events.echo, "Cache-Control: no-store\r\n" },
    });
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const machine = try page.says("ask(new Worker('/speaks.js'), 'first')");
    _ = try page.ok("Target.setAutoAttach", .{ .autoAttach = true, .waitForDebuggerOnStart = true, .flatten = true });
    const from = fx.rec.log.items.len;
    try page.run("speaks = new Worker('/speaks.js'); 0");
    const worker: Tab = .{ .fx = &fx, .session = cdp.stringAt(fx.rec.at(try page.hears("Target.attachedToTarget", from, &.{})), "params.sessionId").? };
    _ = try worker.ok("Emulation.setUserAgentOverride", .{ .userAgent = "", .acceptLanguage = "ru-RU" });
    _ = try worker.ok("Runtime.runIfWaitingForDebugger", .{});
    try page.expect("ru-RU | ru-RU | ru-RU", "ask(speaks, 'first')");
    _ = try worker.ok("Network.setUserAgentOverride", .{ .userAgent = "", .acceptLanguage = "de-DE,de" });
    try page.expect("de-DE | de-DE,de | de-DE,de;q=0.9", "ask(speaks)");
    // The page has its own, and a user agent alone leaves the languages.
    try testing.expect(std.mem.startsWith(u8, machine, try page.says("[navigator.language, navigator.languages].join(' | ')")));
    _ = try worker.ok("Emulation.setUserAgentOverride", .{ .userAgent = "Mine/1", .acceptLanguage = "" });
    try page.expect(machine, "ask(speaks)");
    _ = try worker.ok("Emulation.setUserAgentOverride", .{ .userAgent = "", .acceptLanguage = "ru-RU" });
    try page.expect("ru-RU | ru-RU | ru-RU", "ask(speaks)");
    try worker.detach();
    try page.expect(machine, "ask(speaks)");
}
