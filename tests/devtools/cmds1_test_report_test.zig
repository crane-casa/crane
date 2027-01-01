//! `Page.generateTestReport` (GitHub #2579): the page's observers hear a report of the type "test", as Reporting 7.1 has it. Firefox has no such protocol, and Safari's
//! inspector has one of its own.

const std = @import("std");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><script>const heard = new Promise((done) => new ReportingObserver(done).observe());</script>", "" },
};

test "a client has a page make a test report" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        try page.go("/page");
        _ = try page.ok("Page.generateTestReport", .{ .message = "One.", .group = "there" });
        try page.expect("1 test /page One.", "heard.then((all) => [all.length, all[0].type, new URL(all[0].url).pathname, all[0].body.message].join(' '))");
    }
}
