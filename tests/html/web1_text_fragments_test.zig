//! URL Fragment Text Directives: `#:~:text=` names a text, which the page shows in the middle and marks, and no script sees the directive (GitHub #2060).
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");
const loop_settle = @import("loop_settle.zig");
const LoopbackListener = @import("loopback_listener").LoopbackListener;

fn expectSays(page: helpers.Page, want: []const u8, source: []const u8) !void {
    const said = try page.evaluate(source);
    defer testing.allocator.free(said);
    errdefer std.debug.print("{s}\n", .{source});
    try testing.expectEqualStrings(want, said);
}

fn open(markup: []const u8) !helpers.Page {
    const page = try helpers.Page.open();
    errdefer page.close();
    const script = try std.fmt.allocPrint(testing.allocator, "document.body.innerHTML = `{s}`; globalThis.at = (fragment) => {{ location.hash = ''; scrollTo(0, 0); location.hash = fragment; return document.querySelector(':target')?.id ?? 'none'; }};", .{markup});
    defer testing.allocator.free(script);
    try page.run(script);
    return page;
}

const Row = struct { directive: []const u8, is: []const u8 };

fn expectRows(markup: []const u8, rows: []const Row) !void {
    const page = try open(markup);
    defer page.close();
    var wrong: usize = 0;
    for (rows) |row| {
        const script = try std.fmt.allocPrint(testing.allocator, "at('#:~:{s}')", .{row.directive});
        defer testing.allocator.free(script);
        const said = try page.evaluate(script);
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, said, row.is)) continue;
        wrong += 1;
        std.debug.print("{s}: {s}, not {s}\n", .{ row.directive, said, row.is });
    }
    try testing.expectEqual(0, wrong);
}

fn terms() !void {
    try expectRows("<p id=a>This is a test page !\\$&#39;()*+./:;=?@_~ &amp;,- &#x30cd;&#x30b3;<br>foo foo foo bar</p><p id=b>More test page text</p><div><p>prefix</p><p id=c>test page</p></div><div><p>suffix</p></div><p id=d>caf&eacute; <b id=bold>mo</b>untain range</p>", &.{
        // One term, in any case and without what is on its letters, in whole words.
        .{ .directive = "text=test", .is = "a" },
        .{ .directive = "text=TEST%20Page", .is = "a" },
        .{ .directive = "text=tes", .is = "none" },
        .{ .directive = "text=est", .is = "none" },
        .{ .directive = "text=cafe", .is = "d" },
        .{ .directive = "text=mountain", .is = "d" },
        .{ .directive = "text=mo", .is = "none" },
        .{ .directive = "text=%E3%83%8D%E3%82%B3", .is = "a" },
        .{ .directive = "text=%26%2C%2D", .is = "a" },
        .{ .directive = "text=bar", .is = "a" },
        .{ .directive = "text=%CC%81", .is = "none" },
        // What is before it and behind it, in other blocks too.
        .{ .directive = "text=more-,test%20page", .is = "b" },
        .{ .directive = "text=test%20page,-text", .is = "b" },
        .{ .directive = "text=prefix-,test%20page,-suffix", .is = "c" },
        .{ .directive = "text=none-,test", .is = "none" },
        .{ .directive = "text=test,-none", .is = "none" },
        .{ .directive = "text=foo-,foo,-bar", .is = "a" },
        // From one to the other; the element is that around both.
        .{ .directive = "text=this,page", .is = "a" },
        .{ .directive = "text=this,test,-page", .is = "a" },
        .{ .directive = "text=this,none", .is = "none" },
        // Several, of which the first that is there counts, and those that are none.
        .{ .directive = "text=none&text=text", .is = "b" },
        .{ .directive = "unknown&text=text&other", .is = "b" },
        .{ .directive = "text=-text", .is = "none" },
        .{ .directive = "TEXT=text", .is = "none" },
    });
}

test "a text directive names the first text that has its terms in whole words (GitHub #2060)" {
    try helpers.onFreshThread(terms);
}

fn places() !void {
    try expectRows("<p id=a style=display:none>gone</p><p id=b style=visibility:hidden>unseen</p><p id=c hidden=until-found>found</p><details id=d><summary>s</summary><p id=e>closed</p></details><p id=f>one<img>two <i style=display:inline-block>three</i> four<br>five</p><p id=g>left</p><p id=h>right</p><script>script</script><style>style</style><textarea>area</textarea><p id=i style=content-visibility:hidden>skipped</p>", &.{
        .{ .directive = "text=gone", .is = "none" },
        .{ .directive = "text=unseen", .is = "none" },
        .{ .directive = "text=found", .is = "c" },
        .{ .directive = "text=closed", .is = "e" },
        .{ .directive = "text=onetwo%20three%20four%20five", .is = "f" },
        .{ .directive = "text=left%20right", .is = "none" },
        // (The body around both has no id.)
        .{ .directive = "text=left,right", .is = "" },
        .{ .directive = "text=script", .is = "none" },
        .{ .directive = "text=style", .is = "none" },
        .{ .directive = "text=skipped", .is = "none" },
    });
}

test "a text directive finds what is shown, and what is hidden until it is found (GitHub #2060)" {
    try helpers.onFreshThread(places);
}

fn going() !void {
    const page = try open("<p id=before hidden=until-found>word</p><div style=height:3000px></div><p id=target style=height:20px>A <a href=#>word here</a></p><div style=height:3000px></div><p id=long style=height:5000px>long</p><p id=end>end</p><div style=height:3000px></div>");
    defer page.close();
    // In the middle of the window, and the element of the fragment where there is no such text.
    try expectSays(page, "true target", "location.hash = '#x:~:text=word%20here'; const r = target.getBoundingClientRect(); [Math.abs((r.top + r.bottom) / 2 - innerHeight / 2) < 20, document.querySelector(':target').parentNode.id].join(' ')");
    try expectSays(page, "#x false until-found false", "[location.hash, location.href.includes(':~:'), before.hidden, document.activeElement !== document.body].join(' ')");
    try expectSays(page, "end 0", "at('#end:~:text=nowhere') + ' ' + Math.round(end.getBoundingClientRect().top)");
    // The beginning of one that is longer than the window.
    try expectSays(page, "true", "at('#:~:text=long,end'); String(Math.abs(long.getBoundingClientRect().top) < 5)");
    try expectSays(page, "{} true", "JSON.stringify(document.fragmentDirective) + ' ' + (document.fragmentDirective === document.fragmentDirective && document.fragmentDirective instanceof FragmentDirective)");
    try expectSays(page, "#a", "history.pushState(null, '', '#a:~:text=word'); location.hash");
    try expectSays(page, "#b:~:c", "new URL('http://a.test/#b:~:c').hash");
}

test "a page shows the text of its directive in the middle, and no script sees the directive (GitHub #2060)" {
    try helpers.onFreshThread(going);
}

fn shadowed() !void {
    const page = try open("<div id=host></div><p id=light>in the light</p>");
    defer page.close();
    try page.run("host.attachShadow({ mode: 'open' }).innerHTML = '<p id=inner>in the shadow</p>';");
    try expectSays(page, "none true", "at('#:~:text=the%20shadow') + ' ' + host.shadowRoot.querySelector('#inner').matches(':target')");
    // No range goes from the one tree into the other.
    try expectSays(page, "none light", "at('#:~:text=shadow,light') + ' ' + at('#:~:text=light')");
}

test "a text directive looks into shadow trees (GitHub #2060)" {
    try helpers.onFreshThread(shadowed);
}

/// Every host's server, as the Browser's proxy. Its one page has the words that a directive names far down in a part that is shown when it is found, and says what it sees of itself to who asks.
const Site = struct {
    listener: LoopbackListener,
    thread: std.Thread = undefined,

    const page = "<!doctype html><script>let found = 0; addEventListener('beforematch', () => found++); onmessage = (e) => { if (e.data !== 'state') return eval(e.data); " ++
        "e.source.postMessage([scrollY > 0 ? 'down' : 'top', document.querySelector(':target')?.id ?? 'none', part.hasAttribute('hidden') ? 'hidden' : 'shown', found, location.hash].join(' '), '*'); };</script>" ++
        "<body><div style='height: 3000px'></div><p id=part hidden=until-found>secret words</p><p id=other>other</p><div style='height: 3000px'></div></body>";

    fn start() !*Site {
        const self = try testing.allocator.create(Site);
        errdefer testing.allocator.destroy(self);
        self.* = .{ .listener = try LoopbackListener.open(.{}) };
        errdefer self.listener.close();
        self.thread = try std.Thread.spawn(.{}, serve, .{self});
        return self;
    }

    fn stop(self: *Site) void {
        self.listener.stop();
        self.thread.join();
        self.listener.close();
        testing.allocator.destroy(self);
    }

    fn serve(self: *Site) void {
        while (self.listener.accept()) |stream| {
            defer stream.close(testing.io);
            answer(stream) catch {};
        }
    }

    fn answer(stream: std.Io.net.Stream) !void {
        var input: [16384]u8 = undefined;
        var reader = stream.reader(testing.io, &input);
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        const line = reader.interface.buffered()[0..std.mem.indexOfScalar(u8, reader.interface.buffered(), '\n').?];
        const policy = if (std.mem.indexOf(u8, line, "at-top") != null) "Document-Policy: force-load-at-top\r\n" else if (std.mem.indexOf(u8, line, "anywhere") != null) "Document-Policy: force-load-at-top=?0\r\n" else "";
        var output: [512]u8 = undefined;
        var writer = stream.writer(testing.io, &output);
        try writer.interface.print("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: {d}\r\n{s}Connection: close\r\n\r\n{s}", .{ page.len, policy, page });
        try writer.interface.flush();
    }
};

const Sites = struct {
    site: *Site,
    browser: *browser_mod.Browser,
    proxy_buf: [64]u8 = undefined,

    /// A page of http://first.localhost, for which http://second.localhost is another origin. `other` is what it has of that one.
    fn start(self: *Sites) !void {
        self.site = try Site.start();
        errdefer self.site.stop();
        const proxy = try std.fmt.bufPrint(&self.proxy_buf, "http://127.0.0.1:{d}", .{self.site.listener.port()});
        self.browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = proxy, .no_proxy = "" } } });
        errdefer self.browser.deinit();
        try self.browser.navigate("http://first.localhost/", .window);
        try self.run("globalThis.said = ''; onmessage = (e) => { said = e.data; }; globalThis.framed = (host) => { const frame = document.createElement('iframe'); frame.src = `http://${host}.localhost/page`; document.body.append(frame); globalThis.address = frame.src; globalThis.other = frame.contentWindow; };");
    }

    fn stop(self: *Sites) void {
        self.browser.deinit();
        self.site.stop();
    }

    /// Runs `source` in the page and all that follows from it.
    fn run(self: *Sites, source: []const u8) !void {
        const page = self.browser.current_context orelse return error.NoPage;
        try page.runScript(source);
        try loop_settle.settle(self.browser);
    }

    /// What `other` sees of itself after `source`.
    fn expect(self: *Sites, want: []const u8, source: []const u8) !void {
        try self.expectOf("said", want, source);
    }

    /// The same but for where it is scrolled to, which a Back and a reload may have from before.
    fn expectUnscrolled(self: *Sites, want: []const u8, source: []const u8) !void {
        try self.expectOf("said.slice(said.indexOf(' ') + 1)", want, source);
    }

    fn expectOf(self: *Sites, what: []const u8, want: []const u8, source: []const u8) !void {
        try self.run(source);
        try self.run("other.postMessage('state', '*')");
        const said = try self.browser.current_context.?.evaluateScriptToString(what, testing.allocator);
        defer testing.allocator.free(said);
        errdefer std.debug.print("after {s}\n", .{source});
        try testing.expectEqualStrings(want, said);
    }
};

fn otherFrame() !void {
    var sites: Sites = undefined;
    try sites.start();
    defer sites.stop();
    // A frame of the page's own origin goes there: so the rest is no accident.
    try sites.run("framed('first');");
    try sites.expect("down part shown 1 ", "other.location = address + '#:~:text=secret%20words';");
    // Of another one none of it is seen, in the frame or from it, whether the words are there or not.
    try sites.run("framed('second');");
    try sites.expect("top none hidden 0 ", "other.location = address + '#:~:text=secret%20words';");
    try sites.expect("down other hidden 0 #other", "other.location = address + '#other:~:text=secret%20words';");
    // Nor once the history shows it again, or it loads anew.
    try sites.expectUnscrolled("other hidden 0 #other", "other.postMessage('history.back()', '*'); other.postMessage('history.forward()', '*');");
    try sites.expectUnscrolled("other hidden 0 #other", "other.postMessage('location.reload()', '*');");
    // A new page in it the same, in a click too.
    html.user_activation.notifyActivation(sites.browser.current_context.?.document_instance.?);
    try sites.expect("top none hidden 0 ", "address += '?again'; other.location = address + '#:~:text=secret%20words';");
    // And its own script scrolls it.
    try sites.expect("down part shown 1 ", "other.postMessage(\"location.hash = '#:~:text=secret%20words'\", '*');");
}

test "a frame of another origin that is sent to a text shows nothing of it (GitHub #2060)" {
    try helpers.onFreshThread(otherFrame);
}

fn otherWindow() !void {
    var sites: Sites = undefined;
    try sites.start();
    defer sites.stop();
    const document = sites.browser.current_context.?.document_instance.?;
    // (Not one of its own origin either, if no user has asked for it.)
    try sites.expect("top none hidden 0 ", "globalThis.other = open('http://first.localhost/page#:~:text=secret%20words');");
    try sites.run("other.close();");
    for ([_]bool{ false, true }) |is_clicked| {
        errdefer std.debug.print("in a click: {}\n", .{is_clicked});
        // Opened there, and sent there once it is open.
        if (is_clicked) html.user_activation.notifyActivation(document);
        try sites.expect("top none hidden 0 ", "globalThis.other = open('http://second.localhost/page#:~:text=secret%20words');");
        if (is_clicked) html.user_activation.notifyActivation(document);
        try sites.expect("top none hidden 0 ", "other.location = 'http://second.localhost/page#:~:text=secret%20words';");
        try sites.expect("top none hidden 0 ", "other.postMessage('location.reload()', '*');");
        try sites.run("other.close();");
    }
    // One of its own origin that a user has opened goes there.
    html.user_activation.notifyActivation(document);
    try sites.expect("down part shown 1 ", "globalThis.other = open('http://first.localhost/page#:~:text=secret%20words');");
}

test "a window that another origin opened at a text shows nothing of it (GitHub #2060)" {
    try helpers.onFreshThread(otherWindow);
}

fn atTop() !void {
    var sites: Sites = undefined;
    try sites.start();
    defer sites.stop();
    // With `Document-Policy: force-load-at-top` a page has its target, and begins at its top all the same.
    try sites.run("framed('first');");
    try sites.expect("top other hidden 0 #other", "other.location = address + '?at-top#other';");
    // What comes after is scrolled as in any page, and nothing of it is restored.
    try sites.expect("down part shown 1 ", "other.postMessage(\"location.hash = '#:~:text=secret%20words'\", '*');");
    try sites.expect("top part shown 1 ", "other.postMessage('location.reload()', '*');");
    try sites.expect("down other hidden 0 #other", "other.location = address + '?anywhere#other';");
    html.user_activation.notifyActivation(sites.browser.current_context.?.document_instance.?);
    try sites.expect("top part shown 1 ", "globalThis.other = open('http://first.localhost/page?at-top#:~:text=secret%20words');");
}

test "a page whose policy says force-load-at-top is not scrolled as it loads (GitHub #2060)" {
    try helpers.onFreshThread(atTop);
}
