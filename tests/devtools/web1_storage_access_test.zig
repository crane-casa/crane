//! Storage Access: a Browser can keep the cookies of another site's frame from it, and the frame asks for them (`document.requestStorageAccess()`; GitHub #1380). Each way a cookie goes is asked of a
//! frame whose cookie was set while its site was the page itself. In both forms: where each page has a process, its cookies are in another one.
const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const allowed = "third=1 | third=1 | third=1 | third=1 | third=1 | true";
const blocked = "none | none | none | none | none | false";

const frame =
    \\<!doctype html><title>frame</title><body><script>
    \\onmessage = async (e) => { let said; try { said = String(await (0, eval)(e.data)); } catch (error) { said = error.name; } e.source.postMessage(said, '*'); };
    \\const cookie = (head) => (/^cookie: (.*)$/im.exec(head) || [])[1] || 'none';
    \\const socket = () => new Promise((done) => { const s = new WebSocket(location.origin.replace('http', 'ws') + '/socket'); s.onmessage = (e) => { s.close(); done(e.data); }; s.onerror = () => done('no socket'); });
    \\const worker = () => new Promise((done) => { const w = new Worker('/worker.js'); w.onmessage = (e) => { w.terminate(); done(e.data); }; });
    \\// document.cookie, the Cookie Store, fetch(), a WebSocket, a worker's fetch(), and hasStorageAccess().
    \\globalThis.seen = async () => [document.cookie || 'none', (await cookieStore.getAll()).map((one) => `${one.name}=${one.value}`).join('; ') || 'none', cookie(await (await fetch('/echo')).text()), cookie(await socket()), cookie(await worker()), await document.hasStorageAccess()].join(' | ');
    \\</script>
;

const site_pages = [_]events.Page{
    .{
        "/top",
        \\<!doctype html><title>top</title><body><script>
        \\globalThis.add = (url) => new Promise((done) => { const f = document.createElement('iframe'); f.onload = () => done(''); f.src = url; document.body.append(f); });
        \\globalThis.ask = (what, n = 0) => new Promise((done) => { onmessage = (e) => done(e.data); frames[n].postMessage(what, '*'); });
        \\globalThis.loads = (act, n = 0) => new Promise((done) => { document.querySelectorAll('iframe')[n].onload = () => done(''); act(); });
        \\</script>
        ,
        "",
    },
    .{ "/frame", frame, "" },
    .{ "/sets", "<!doctype html><title>sets</title>", "Set-Cookie: third=1; SameSite=None; Secure\r\n" },
    .{ "/answers", "", "Set-Cookie: answered=1; SameSite=None; Secure\r\n" },
    .{ "/worker.js", "fetch('/echo').then((its) => its.text()).then(postMessage)", "" },
    .{ "/echo", events.echo, "" },
    .{ "/socket", events.socket, "" },
};

const Sites = struct {
    fx: events.Fixture,
    tab: Tab,
    port: u16,

    /// `b.localhost` and `c.localhost` have a cookie, and `a.localhost` shows a frame of `b.localhost`.
    fn start(self: *Sites, own_processes: bool) !void {
        self.fx = .{ .own_processes = own_processes };
        try self.fx.start(.{}, &site_pages);
        errdefer self.fx.stop();
        self.fx.site.tells = &.{"Cookie"};
        self.tab = .first(&self.fx);
        self.port = self.fx.site.listener.port();
        // Two that lead to another site.
        const arena = self.fx.arena_state.allocator();
        self.fx.site.pages = try std.mem.concat(arena, events.Page, &.{ &site_pages, &.{
            .{ "/away", "", try std.fmt.allocPrint(arena, "Location: http://c.localhost:{d}/echo\r\n", .{self.port}) },
            .{ "/back", "", try std.fmt.allocPrint(arena, "Location: http://b.localhost:{d}/echo\r\n", .{self.port}) },
        } });
        for ([_][]const u8{ "b", "c" }) |name| try self.tab.go(try self.at(name, "/sets"));
    }

    fn at(self: *Sites, name: []const u8, path: []const u8) ![]const u8 {
        return self.tab.format("http://{s}.localhost:{d}{s}", .{ name, self.port, path });
    }

    fn show(self: *Sites) !void {
        try self.tab.go(try self.at("a", "/top"));
        _ = try self.tab.says(try self.tab.format("add('{s}')", .{try self.at("b", "/frame")}));
    }

    fn expect(self: *Sites, want: []const u8, expression: []const u8) !void {
        errdefer std.debug.print("{s}\n", .{expression});
        try testing.expectEqualStrings(want, try self.tab.says(expression));
    }

    fn block(self: *Sites, is_blocked: bool) !void {
        _ = try self.tab.ok("Network.setCookieControls", .{ .enableThirdPartyCookieRestriction = is_blocked });
    }

    fn grant(self: *Sites, setting: []const u8) !void {
        _ = try Tab.browser(&self.fx).ok("Browser.setPermission", .{ .permission = .{ .name = "storage-access" }, .setting = setting });
    }

    /// The `Cookie` that the site got with the last request for `path`.
    fn expectSent(self: *Sites, path: []const u8, want: []const u8) !void {
        const asked = try self.fx.site.takeAsked(testing.allocator);
        defer testing.allocator.free(asked);
        errdefer std.debug.print("{s}", .{asked});
        var last: []const u8 = "never asked for";
        var lines = std.mem.tokenizeScalar(u8, asked, '\n');
        while (lines.next()) |line| if (std.mem.startsWith(u8, line, path) and line[path.len] == ' ') {
            last = if (std.mem.indexOf(u8, line, "Cookie: ")) |begins| line[begins + "Cookie: ".len ..] else "none";
        };
        try testing.expectEqualStrings(want, last);
    }
};

test "the cookies of another site's frame are kept from it where the Browser says so, whichever way they go, until it may have them (GitHub #1380)" {
    for (events.forms) |own_processes| {
        errdefer std.debug.print("a process for each page: {}\n", .{own_processes});
        var sites: Sites = undefined;
        try sites.start(own_processes);
        defer sites.fx.stop();
        // As it is without a word: they are there.
        try sites.show();
        try sites.expect(allowed, "ask('seen()')");
        try sites.expect("undefined", "ask('document.requestStorageAccess()')");
        // And kept from it.
        try sites.block(true);
        try sites.show();
        try sites.expect(blocked, "ask('seen()')");
        try sites.expect("NotAllowedError", "ask('document.requestStorageAccess()')");
        // What it sets is not kept, but for what is its own below this page.
        try sites.expect("own=1", "ask(\"document.cookie = 'one=1; SameSite=None; Secure'; document.cookie = 'own=1; SameSite=None; Secure; Partitioned'; fetch('/answers').then(() => document.cookie)\")");
        // The page itself has its own, and its frame's site has them where that is the page.
        try sites.expect("true", "document.hasStorageAccess()");
        try sites.expect("undefined", "document.requestStorageAccess()");
        // With the permission it has to ask still, and another frame of its site too.
        try sites.grant("granted");
        _ = try sites.tab.says(try sites.tab.format("add('{s}')", .{try sites.at("b", "/frame")}));
        try sites.expect("none | none | none | none | none | false", "ask(\"document.cookie = 'own=; Max-Age=0; SameSite=None; Secure; Partitioned'; seen()\")");
        try sites.expect("undefined", "ask('document.requestStorageAccess()')");
        try sites.expect(allowed, "ask('seen()')");
        try sites.expect(blocked, "ask('seen()', 1)");
        // Another site's are another question, whether it is asked itself or led to; and its own are where another led to them.
        try sites.expect("undefined", try sites.tab.format("ask(\"fetch('{s}', {{ mode: 'no-cors', credentials: 'include' }}).then(() => {{}})\")", .{try sites.at("c", "/echo")}));
        try sites.expectSent("/echo", "none");
        try sites.expect("undefined", "ask(\"fetch('/away', { mode: 'no-cors' }).then(() => {})\")");
        try sites.expectSent("/echo", "none");
        try sites.expect("undefined", try sites.tab.format("ask(\"fetch('{s}', {{ mode: 'no-cors', credentials: 'include' }}).then(() => {{}})\")", .{try sites.at("c", "/back")}));
        try sites.expectSent("/echo", "none");
        // Taken back, it has none.
        try sites.grant("denied");
        try sites.expect("false", "ask('document.hasStorageAccess()')");
        try sites.expect("NotAllowedError", "ask('document.requestStorageAccess()', 1)");
        // And let go.
        try sites.block(false);
        try sites.show();
        try sites.expect(allowed, "ask('seen()')");
    }
}

test "a frame that loads its own next page takes its storage access with it, and nobody else gives it that (GitHub #1380)" {
    for (events.forms) |own_processes| {
        errdefer std.debug.print("a process for each page: {}\n", .{own_processes});
        var sites: Sites = undefined;
        try sites.start(own_processes);
        defer sites.fx.stop();
        try sites.block(true);
        try sites.grant("granted");
        try sites.show();
        try sites.expectSent("/frame", "none");
        try sites.expect("undefined", "ask('document.requestStorageAccess()')");
        _ = try sites.tab.says("loads(() => frames[0].postMessage('location.reload()', '*'))");
        try sites.expectSent("/frame", "third=1");
        try sites.expect(allowed, "ask('seen()')");
        _ = try sites.tab.says("loads(() => frames[0].postMessage(\"location.href = '/frame?2'\", '*'))");
        try sites.expectSent("/frame?2", "third=1");
        try sites.expect(allowed, "ask('seen()')");
        // The page around it loads it.
        _ = try sites.tab.says(try sites.tab.format("loads(() => {{ document.querySelector('iframe').src = '{s}'; }})", .{try sites.at("b", "/frame?3")}));
        try sites.expectSent("/frame?3", "none");
        try sites.expect(blocked, "ask('seen()')");
        // It goes to another origin itself.
        try sites.expect("undefined", "ask('document.requestStorageAccess()')");
        _ = try sites.tab.says(try sites.tab.format("loads(() => frames[0].postMessage(\"location.href = '{s}'\", '*'))", .{try sites.at("shop.b", "/frame?4")}));
        try sites.expectSent("/frame?4", "none");
        try sites.expect("false", "ask('document.hasStorageAccess()')");
    }
}

test "a frame's first document is answered although the next one has its window by then (GitHub #1380)" {
    for (events.forms) |own_processes| {
        errdefer std.debug.print("a process for each page: {}\n", .{own_processes});
        var sites: Sites = undefined;
        try sites.start(own_processes);
        defer sites.fx.stop();
        try sites.show();
        // (The first document may be gone when the first answer comes, or when the second does: both come.)
        try sites.expect("undefined true undefined", "(async () => { const f = document.createElement('iframe'); f.srcdoc = 'text'; const loaded = new Promise(done => f.onload = done); document.body.append(f); const first = f.contentDocument; const one = first.requestStorageAccess(); const two = first.hasStorageAccess(); const three = first.requestStorageAccess(); await loaded; return [await one, await two, await three].join(' ') })().then(said => said.replace(/^ /, 'undefined ').replace(/ $/, ' undefined'))");
    }
}
