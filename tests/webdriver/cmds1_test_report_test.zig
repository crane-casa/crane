//! Reporting 7.1, "Generate Test Report" (GitHub #2579): a client has the current page make a report, which the page's observers hear. Chrome 160, Firefox 162 and
//! Safari 27.3 pass the web tests in reporting/ that ask for one; what each says to parameters that are wrong was not asked.

const std = @import("std");
const Client = @import("session_site.zig").Client;
const Page = @import("session_site.zig").Page;

const pages = [_]Page{
    .{ "/page", "<!doctype html><title>page</title><iframe src=/frame></iframe>" ++ script, "" },
    .{ "/frame", "<!doctype html><title>frame</title>" ++ script, "" },
};
const script = "<script>const heard = []; new ReportingObserver((reports) => { for (const r of reports) heard.push(r.type + ' ' + new URL(r.url).pathname + ' ' + r.body.message); }).observe();</script>";
/// A report is told of in a task of its own: what a task that is queued behind it finds.
const all = "const done = arguments[arguments.length - 1]; const ask = () => heard.length ? done(heard.splice(0).join(', ')) : setTimeout(ask); ask();";

test "Generate Test Report: the observers of the current page hear it, and those of no other" {
    for (Client.forms) |form| {
        errdefer std.debug.print("{t}\n", .{form});
        var client: Client = undefined;
        try client.start(form, &pages);
        defer client.stop();
        try client.go("/page");
        const command = "/reporting/generate_test_report";
        try client.expect("null", .POST, command, "{\"message\":\"One \\\"two\\\".\"}");
        try client.expect("\"test /page One \\\"two\\\".\"", .POST, "/execute/async", "{\"script\":\"" ++ all ++ "\",\"args\":[]}");
        try client.expect("null", .POST, command, "{\"message\":\"\",\"group\":\"there\"}");
        try client.expect("\"test /page \"", .POST, "/execute/async", "{\"script\":\"" ++ all ++ "\",\"args\":[]}");
        // A frame is a page of its own here.
        try client.expect("null", .POST, "/frame", "{\"id\":0}");
        try client.expect("null", .POST, command, "{\"message\":\"in the frame\"}");
        try client.expect("\"test /frame in the frame\"", .POST, "/execute/async", "{\"script\":\"" ++ all ++ "\",\"args\":[]}");
        try client.expect("null", .POST, "/frame", "{\"id\":null}");
        try client.expectRun("0", "return heard.length");

        for ([_][]const u8{ "{}", "{\"message\":null}", "{\"message\":1}", "{\"message\":\"m\",\"group\":1}", "[\"m\"]", "" }) |given| {
            try client.expect("invalid argument", .POST, command, given);
        }
    }
}
