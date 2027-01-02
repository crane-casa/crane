//! Page.printToPDF (GitHub #717): how many sheets there are, how large, and what is on them, by the text that a reader finds; and what is refused, in Chrome 160's words, which was asked each of these.
//! Firefox and Safari have no DevTools protocol of their own; how their sheets and Chrome's look beside Crane's is in the module comment of kit/html_layout/sheets_test.zig.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

/// Three sheets of 9.6 inches at 96 px each, whatever the letters are: the second begins with a heading.
const markup = "<!doctype html><html lang=en><title>A page</title><style>body{margin:0;font:20px serif}@media print{#screen{display:none}}@media screen{#print{display:none}}</style>" ++
    "<body><h1 id=one>First</h1><p id=screen>on a screen</p><p id=print>on paper</p><a href='#two'>to the second</a> <a href='https://example.com/'>out</a>" ++
    "<h1 id=two style='break-before:page'>Second</h1><p style='break-before:page'>third</p>" ++
    "<script>said=[];for(const t of ['beforeprint','afterprint'])addEventListener(t,()=>said.push(t+matchMedia('print').matches));matchMedia('print').onchange=e=>said.push('change'+e.matches)</script>";
/// Boxes in the margins (CSS Paged Media 3 5): on every page, on the first alone, on left ones and on right ones.
const reported = "<!doctype html><title>A report</title><style>html{color:#060}@page{margin:1in;@top-left{content:'Report'}@top-right{content:counter(page) '/' counter(pages,lower-roman)}" ++
    "@bottom-center{content:'Page ' counter(page);color:#666}@left-middle{content:none}}@page:first{@top-left{content:none}@bottom-center{content:'Cover'}}@page:left{@bottom-left{content:'verso'}}" ++
    "@page:right{@bottom-right{content:'\"r\" & <b>'}}@page:left:first{@top-center{content:'never'}}</style><p>one<p style='break-before:page'>two<p style='break-before:page'>three";
/// Twenty lines of an inch each, nine to a sheet, and a first sheet with less room: a letter's.
const letter = "<!doctype html><style>@page{margin:1in}@page:first{margin-top:5in}body,p{margin:0}p{height:1in}</style>" ++ lines: {
    var out: []const u8 = "";
    for (0..20) |_| out = out ++ "<p>x";
    break :lines out;
};
/// A cover that fills its sheet, and a page behind it.
const cover = "<!doctype html><style>@page{margin:1in}@page:first{margin:0}body{margin:0}div{height:100px;background:red;-webkit-print-color-adjust:exact}</style><div>cover</div><div style='break-before:page'>page</div>";
/// What stands beside of the page, above it and before it, on two sheets.
const beside = "<!doctype html><style>@page{margin:1in}body{margin:0}b{position:absolute;white-space:nowrap}</style><b style='top:-.5in'>above</b><b style='left:-.8in'>before</b>one" ++
    "<p style='break-before:page;margin:0'><b style='margin-top:-.5in'>higher</b><b style='margin-left:7in'>behind</b>two";
/// Pages of two names: one is wider, has a border and lies on its side.
const named = "<!doctype html><style>@page{size:400px 200px;margin:20px;counter-increment:page 2;@top-left{content:counter(page)}}@page wide{size:600px 200px;border:5px solid;padding:10px;page-orientation:rotate-left}" ++
    "body{margin:0}div{height:10px;background:red;-webkit-print-color-adjust:exact}</style><div>one</div><div style='page:wide'>two</div><div style='page:wide;break-before:page'>two more</div><div>three</div>";
/// What nothing asks for on a screen: a background, a picture in a margin and one far down, which are red, blue and green. A container is as wide as the page is, and the rules are for the paper that somebody asks for.
const paper_only = "<!doctype html><style>@page{margin:1in;@top-left{content:url(/blue.svg)}}body{margin:0}@media screen{div,u{display:none}}@media print{div{height:40px;background:url(/red.svg) no-repeat;-webkit-print-color-adjust:exact}}" ++
    "section{container-type:inline-size}@container (width>624px){b{display:none}}@container (width<624px){i{display:none}}@media (device-width:816px) and (min-width:740px) and (max-width:741px){section::after{content:', on Letter'}}</style><div></div><section><b>wide</b><i>narrow</i>, then</section><img loading=lazy style='margin-top:20000px' src=/lime.svg>";
/// A column of its own beside a text that goes over two sheets, and behind it in the page; and letters that nobody sees.
const read = "<!doctype html><style>@page{margin:1in}body{margin:0}main{display:grid;grid-template-columns:300px 300px}</style><main><article><h1>Long</h1>an<span style='color:transparent'>unseen</span>word" ++
    "<h2 style='break-before:page'>Later</h2>end</article><aside><h2>Beside</h2>" ++
    "<h3><svg width=9 height=9><title>mark</title></svg><span style='display:block'>By</span>some<b>body</b><br>else <i style='display:none'>not</i></h3></aside></main>";
/// Parts that are not laid out until somebody comes near them, and one that nobody is to see.
const skipped = "<!doctype html><style>@page{margin:1in}body{margin:0}section{content-visibility:auto;contain-intrinsic-size:auto 700px}h3{margin:0;height:600px;font-weight:400}</style>" ++
    "<section><h3>one</h3></section><section><h3>two</h3></section><section><h3>three</h3></section><section id=last><h3>four</h3></section><section style='content-visibility:hidden;contain-intrinsic-size:0 0'>never</section>" ++
    "<script>skips=()=>[...document.querySelectorAll('h3')].map(e=>e.checkVisibility({contentVisibilityAuto:true})).join()+last.offsetHeight</script>";
/// Parts that are red while the page is scrolled past them, and blue without that; one that is red in a box that scrolls itself, and one that is green in a frame, whose page is scrolled on paper as it is on the screen.
const scrolled = "<!doctype html><style>@page{margin:1in}body{margin:0;color:#00f}p{margin:0;height:600px}@keyframes red{from,to{color:#f00}}p,i{animation:red linear both;animation-timeline:view()}" ++
    "section{overflow:auto;height:50px}i{display:block;height:100px}</style><section><i>inner</i></section><iframe style='display:block;border:0;height:50px' srcdoc='<style>html{height:500px}@keyframes green{from,to{color:#0f0}}b{animation:green linear both;animation-timeline:scroll()}</style><b>framed</b>'></iframe><p>one<p>two<p>three<p>four" ++
    "<script>colors=()=>[...document.querySelectorAll('p,i')].map(e=>getComputedStyle(e).color).join();said=[];for(const t of ['beforeprint','afterprint'])addEventListener(t,()=>said.push(colors()))</script>";
fn dot(comptime color: []const u8) events.Page {
    return .{ "/" ++ color ++ ".svg", "<svg xmlns='http://www.w3.org/2000/svg' width='30' height='30'><rect width='30' height='30' fill='" ++ color ++ "'/></svg>", "Content-Type: image/svg+xml\r\n" };
}
/// A link to the page itself and one to a page that nobody has seen, by the colors of their letters: dark ones, which paper leaves as they are.
const visited = "<!doctype html><style>a{color:#005}a:visited{color:#050}</style><a href='/visited'>here</a>";
const unvisited = "<!doctype html><style>a{color:#005}a:visited{color:#050}</style><a href='/never'>there</a>";
const pages = [_]events.Page{ .{ "/visited", visited, "" }, .{ "/unvisited", unvisited, "" }, dot("red"), dot("blue"), dot("lime"), .{ "/page", markup, "" }, .{ "/report", reported, "" }, .{ "/letter", letter, "" }, .{ "/cover", cover, "" }, .{ "/beside", beside, "" }, .{ "/named", named, "" }, .{ "/paper", paper_only, "" }, .{ "/read", read, "" }, .{ "/skipped", skipped, "" }, .{ "/scrolled", scrolled, "" }, .{ "/closed", "<!doctype html><details>inside</details>", "" } };

fn start(fx: *events.Fixture) !Tab {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try fx.start(.{}, &pages);
    errdefer fx.stop();
    const page: Tab = .first(fx);
    try page.go("/page");
    return page;
}

/// The file, OWNED.
fn file(page: Tab, params: anytype) ![]u8 {
    const answer = try page.ok("Page.printToPDF", params);
    return decoded(cdp.stringAt(answer, "data").?);
}

fn decoded(data: []const u8) ![]u8 {
    const decoder = std.base64.standard.Decoder;
    const out = try testing.allocator.alloc(u8, try decoder.calcSizeForSlice(data));
    errdefer testing.allocator.free(out);
    try decoder.decode(out, data);
    return out;
}

fn count(in: []const u8, what: []const u8) usize {
    return std.mem.count(u8, in, what);
}

test "a page is as many sheets as its breaks make, of the size that is asked for" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    {
        const pdf = try file(page, .{});
        defer testing.allocator.free(pdf);
        try testing.expect(std.mem.startsWith(u8, pdf, "%PDF-"));
        try testing.expectEqual(3, count(pdf, "/Type/Page/"));
        try testing.expectEqual(3, count(pdf, "/MediaBox [0 0 612 792]"));
        try testing.expectEqual(1, count(pdf, "/URI(https://example.com/)"));
        // The other link leads to a place in the document itself.
        try testing.expectEqual(1, count(pdf, "/URI("));
        try testing.expectEqual(1, count(pdf, "/Dest(two)"));
        // (No client has asked for the table of contents.)
        try testing.expectEqual(0, count(pdf, "/Outlines"));
    }
    // The page heard of it in this order, as in Chrome 160, and is on a screen again. (In Firefox 161 its media are still those of paper at `afterprint`; Safari 27.3 has the first two so, and was not
    // asked for the others.)
    try page.run("if(!'beforeprintfalse,changetrue,afterprintfalse,changefalse'.startsWith(said.join())||said.length<3)throw Error(said.join());if(matchMedia('print').matches||innerWidth<300)throw Error('on paper')");
    {
        const pdf = try file(page, .{ .landscape = true, .paperWidth = 5, .paperHeight = 7, .pageRanges = "2-", .generateDocumentOutline = true });
        defer testing.allocator.free(pdf);
        try testing.expectEqual(2, count(pdf, "/MediaBox [0 0 504 360]"));
        try testing.expectEqual(1, count(pdf, "/Type/Outlines"));
    }
}

/// What a reader copies out of each page of a file that Crane wrote, in the order of its drawing, each run of letters on a line of its own.
const Texts = struct {
    arena: std.heap.ArenaAllocator,
    pages: []const []const u8,
    /// How each is drawn.
    streams: []const []const u8,

    fn of(bytes: []const u8) !Texts {
        var self: Texts = .{ .arena = .init(testing.allocator), .pages = &.{}, .streams = &.{} };
        errdefer self.arena.deinit();
        const arena = self.arena.allocator();
        var out: std.ArrayList([]const u8) = .empty;
        var streams: std.ArrayList([]const u8) = .empty;
        var rest = bytes;
        while (std.mem.find(u8, rest, "/Type/Page/")) |at| : (rest = rest[at + 1 ..]) {
            const end = std.mem.findPos(u8, rest, at, "\nendobj\n").?;
            const stream = try drawingOf(arena, bytes, rest[at..end]);
            try streams.append(arena, stream);
            var text: std.ArrayList(u8) = .empty;
            var font: []const u8 = "";
            var lines = std.mem.splitScalar(u8, stream, '\n');
            while (lines.next()) |line| {
                if (std.mem.startsWith(u8, line, "/F") and std.mem.endsWith(u8, line, " Tf")) font = try streamOf(arena, bytes, try numberAfter(objectOf(bytes, try numberAfter(line, "/F")), "/ToUnicode "));
                if (!std.mem.endsWith(u8, line, "]TJ")) continue;
                var in_text = false;
                var i: usize = 0;
                while (i < line.len) switch (line[i]) {
                    '<', '>' => {
                        in_text = !in_text;
                        i += 1;
                    },
                    else => if (in_text) {
                        var key: [7]u8 = undefined;
                        const found = std.mem.find(u8, font, try std.fmt.bufPrint(&key, "\n<{s}>", .{line[i..][0..4]})).? + 8;
                        const says = font[found..std.mem.findScalarPos(u8, font, found, '>').?];
                        try text.append(arena, @intCast(try std.fmt.parseInt(u16, says[0..4], 16)));
                        i += 4;
                    } else {
                        i += 1;
                    },
                };
                try text.append(arena, '\n');
            }
            try out.append(arena, text.items);
        }
        self.pages = out.items;
        self.streams = streams.items;
        return self;
    }

    fn deinit(self: *Texts) void {
        self.arena.deinit();
    }

    /// One stream or several, one after the other, with each form that they name in its place.
    fn drawingOf(arena: std.mem.Allocator, bytes: []const u8, page: []const u8) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        const from = std.mem.find(u8, page, "/Contents").? + "/Contents".len;
        var numbers = std.mem.tokenizeScalar(u8, if (page[from] == '[') page[from + 1 .. std.mem.findScalarPos(u8, page, from, ']').?] else page[from..std.mem.findPos(u8, page, from, " 0 R").?], ' ');
        while (numbers.next()) |word| {
            const number = std.fmt.parseInt(usize, word, 10) catch continue;
            if (number != 0) try withForms(arena, bytes, try streamOf(arena, bytes, number), &out);
        }
        return out.items;
    }

    fn withForms(arena: std.mem.Allocator, bytes: []const u8, stream: []const u8, out: *std.ArrayList(u8)) !void {
        var lines = std.mem.splitScalar(u8, stream, '\n');
        while (lines.next()) |line| {
            if (std.mem.startsWith(u8, line, "/X") and std.mem.endsWith(u8, line, " Do")) {
                const number = try numberAfter(line, "/X");
                if (std.mem.find(u8, objectOf(bytes, number), "/Subtype/Form") != null) {
                    try withForms(arena, bytes, try streamOf(arena, bytes, number), out);
                    continue;
                }
            }
            try out.appendSlice(arena, line);
            try out.append(arena, '\n');
        }
    }

    fn numberAfter(body: []const u8, what: []const u8) !usize {
        const from = std.mem.find(u8, body, what).? + what.len;
        var end = from;
        while (end < body.len and std.ascii.isDigit(body[end])) end += 1;
        return std.fmt.parseInt(usize, body[from..end], 10);
    }

    fn objectOf(bytes: []const u8, number: usize) []const u8 {
        var head: [32]u8 = undefined;
        const from = std.mem.find(u8, bytes, std.fmt.bufPrint(&head, "\n{d} 0 obj\n", .{number}) catch unreachable).?;
        return bytes[from..std.mem.findPos(u8, bytes, from, "\nendobj\n").?];
    }

    fn streamOf(arena: std.mem.Allocator, bytes: []const u8, number: usize) ![]const u8 {
        const object = objectOf(bytes, number);
        const from = std.mem.find(u8, object, "\nstream\n").? + "\nstream\n".len;
        var in: std.Io.Reader = .fixed(object[from..]);
        const window = try arena.create([std.compress.flate.max_window_len]u8);
        var inflate: std.compress.flate.Decompress = .init(&in, .zlib, window);
        return inflate.reader.allocRemaining(arena, .unlimited);
    }
};

test "a header and a footer are on each sheet, with what a client writes there" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    {
        const pdf = try file(page, .{
            .displayHeaderFooter = true,
            .headerTemplate = "<style>b{font-size:12px}@media screen{b{display:none}}</style><b class='x title'>?</b><script>document.body.textContent='run'</script><a href='https://header.example/'>H</a>",
            .footerTemplate = "<div><span class=pageNumber>?</span> of <span class=totalPages></span></div>",
            .pageRanges = "2-3",
        });
        defer testing.allocator.free(pdf);
        var texts: Texts = try .of(pdf);
        defer texts.deinit();
        try testing.expectEqual(2, texts.pages.len);
        try testing.expectEqualStrings("Second\nA page\nH\n2\n of \n3\n", texts.pages[0]);
        try testing.expectEqualStrings("third\nA page\nH\n3\n of \n3\n", texts.pages[1]);
        try testing.expectEqual(2, count(pdf, "/URI(https://header.example/)"));
    }
    {
        // The pictures that a template brings are there, as an element and as a background, and so is a colour that it insists on.
        const pixel = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAFElEQVR42mP8z8BQz0AEYBxVSF+FABJADveWkH6oAAAAAElFTkSuQmCC";
        const pdf = try file(page, .{
            .displayHeaderFooter = true,
            .headerTemplate = "<img style='height:20px' src='" ++ pixel ++ "'>",
            .footerTemplate = "<div style='-webkit-print-color-adjust:exact;width:20px;height:20px;background:url(data:image/gif;base64,R0lGODlhAQABAIAAAP8AAP///yH5BAAAAAAALAAAAAABAAEAAAICRAEAOw==)'></div><img src='https://header.example/not-asked-for.png'>",
            .pageRanges = "1",
        });
        defer testing.allocator.free(pdf);
        // (How much is seen of the first is a picture of its own.)
        try testing.expectEqual(3, count(pdf, "/Subtype/Image"));
    }
    {
        // Who writes none has the date and the title, the address and the number, as in Chrome.
        const pdf = try file(page, .{ .displayHeaderFooter = true, .marginTop = 1, .marginBottom = 1, .pageRanges = "3" });
        defer testing.allocator.free(pdf);
        var texts: Texts = try .of(pdf);
        defer texts.deinit();
        var lines = std.mem.splitScalar(u8, texts.pages[0], '\n');
        try testing.expectEqualStrings("third", lines.next().?);
        const date = lines.next().?;
        try testing.expect(std.mem.endsWith(u8, date, " AM") or std.mem.endsWith(u8, date, " PM"));
        try testing.expectEqualStrings("A page", lines.next().?);
        try testing.expect(std.mem.endsWith(u8, lines.next().?, "/page"));
        for ([_][]const u8{ "3", "/", "3" }) |piece| try testing.expectEqualStrings(piece, lines.next().?);
    }
    {
        // A space is a template, and the page is as it is without.
        const pdf = try file(page, .{ .displayHeaderFooter = true, .headerTemplate = " ", .footerTemplate = " ", .pageRanges = "3" });
        defer testing.allocator.free(pdf);
        var texts: Texts = try .of(pdf);
        defer texts.deinit();
        try testing.expectEqualStrings("third\n", texts.pages[0]);
    }
}

test "the boxes that a page has in its margins are printed, with the number of each page" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    try page.go("/report");
    const expected = [_][]const u8{
        "one\n1/iii\n\"r\" & <b>\nCover\n",
        "two\nReport\n2/iii\nPage 2\nverso\n",
        "three\nReport\n3/iii\n\"r\" & <b>\nPage 3\n",
    };
    {
        const pdf = try file(page, .{});
        defer testing.allocator.free(pdf);
        var texts: Texts = try .of(pdf);
        defer texts.deinit();
        try testing.expectEqual(expected.len, texts.pages.len);
        for (expected, texts.pages) |own, text| try testing.expectEqualStrings(own, text);
    }
    {
        // Beside a header that a client asks for.
        const pdf = try file(page, .{ .displayHeaderFooter = true, .headerTemplate = "<b>H</b>", .footerTemplate = " ", .pageRanges = "2" });
        defer testing.allocator.free(pdf);
        var texts: Texts = try .of(pdf);
        defer texts.deinit();
        try testing.expectEqualStrings("two\nReport\n2/iii\nPage 2\nverso\nH\n", texts.pages[0]);
    }
}

test "the first sheet has the margins that the page gives it" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    try page.go("/letter");
    {
        const pdf = try file(page, .{});
        defer testing.allocator.free(pdf);
        var texts: Texts = try .of(pdf);
        defer texts.deinit();
        try testing.expectEqual(3, texts.pages.len);
        for ([_]usize{ 5, 9, 6 }, texts.pages) |lines, text| try testing.expectEqual(lines, count(text, "x\n"));
    }
    try page.go("/cover");
    {
        const pdf = try file(page, .{});
        defer testing.allocator.free(pdf);
        var texts: Texts = try .of(pdf);
        defer texts.deinit();
        try testing.expectEqual(2, texts.pages.len);
        try testing.expect(std.mem.find(u8, texts.streams[0], "0 0 816 100 re") != null);
        try testing.expect(std.mem.find(u8, texts.streams[1], "96 96 624 100 re") != null);
        try testing.expectEqualStrings("cover\n", texts.pages[0]);
    }
}

test "each sheet is as large as the page that is on it says, and what is on it is as wide" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    try page.go("/named");
    const pdf = try file(page, .{ .preferCSSPageSize = true });
    defer testing.allocator.free(pdf);
    try testing.expectEqual(2, count(pdf, "/MediaBox [0 0 300 150]/Group"));
    try testing.expectEqual(2, count(pdf, "/MediaBox [0 0 450 150]/Rotate 270/Group"));
    var texts: Texts = try .of(pdf);
    defer texts.deinit();
    const expected = [_][]const u8{ "one\n2\n", "two\n4\n", "two more\n6\n", "three\n8\n" };
    try testing.expectEqual(expected.len, texts.pages.len);
    for (expected, texts.pages, texts.streams, 0..) |own, text, stream, n| {
        try testing.expectEqualStrings(own, text);
        try testing.expect(std.mem.find(u8, stream, if (n == 0 or n == 3) "20 20 360 10 re" else "35 35 530 10 re") != null);
    }
}

test "what is skipped until somebody comes near it is on paper, and is skipped on the screen afterwards, as large as it was there (CSS Containment 2 4.3; GitHub #2699)" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    try page.go("/skipped");
    try page.run("new Promise(d=>requestAnimationFrame(()=>requestAnimationFrame(()=>{before_=skips();if(!/^true,.*false700$/.test(before_))throw Error(before_);d()})))");
    const pdf = try file(page, .{});
    defer testing.allocator.free(pdf);
    var texts: Texts = try .of(pdf);
    defer texts.deinit();
    var all: std.ArrayList(u8) = .empty;
    defer all.deinit(testing.allocator);
    for (texts.pages) |text| try all.appendSlice(testing.allocator, text);
    try testing.expectEqualStrings("one\ntwo\nthree\nfour\n", all.items);
    try page.run("if(skips()!=before_)throw Error(skips()+' but '+before_)");
    try page.run("new Promise(d=>requestAnimationFrame(()=>requestAnimationFrame(()=>{if(skips()!=before_)throw Error(skips()+' but '+before_);d()})))");
}

test "what goes by how far the page is scrolled is on paper as if it did not, and is on the screen what it was (Scroll-driven Animations 1 3.3.2, \"no such ancestor, e.g. in print media\"; GitHub #2696)" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    try page.go("/scrolled");
    // (A timeline is looked at in a frame.)
    try page.run("new Promise(d=>requestAnimationFrame(()=>requestAnimationFrame(()=>{screen_=colors();if(screen_!=Array(5).fill('rgb(255, 0, 0)').join())throw Error(screen_);d()})))");
    const pdf = try file(page, .{ .printBackground = true });
    defer testing.allocator.free(pdf);
    var texts: Texts = try .of(pdf);
    defer texts.deinit();
    for (texts.streams, 0..) |stream, n| {
        errdefer std.debug.print("{s}\n", .{stream});
        try testing.expectEqual(n == 0, std.mem.find(u8, stream, "1 0 0 rg") != null);
        try testing.expectEqual(n == 0, std.mem.find(u8, stream, "0 1 0 rg") != null);
        try testing.expect(std.mem.find(u8, stream, "0 0 1 rg") != null);
    }
    try page.run("if(said.length!=2||said[0]!=screen_||said[1]!=screen_||colors()!=screen_)throw Error(said+' and '+colors()+' but '+screen_)");
}

test "what a page shows on paper alone, or far down, is loaded before that is made" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    try page.go("/paper");
    try page.run("if(performance.getEntriesByType('resource').length)throw Error('loaded on a screen')");
    const pdf = try file(page, .{});
    defer testing.allocator.free(pdf);
    var texts: Texts = try .of(pdf);
    defer texts.deinit();
    const first = texts.streams[0];
    const last = texts.streams[texts.streams.len - 1];
    for ([_][]const u8{ first, first, last }, [_][]const u8{ "1 0 0 rg", "0 0 1 rg", "0 1 0 rg" }) |stream, color| {
        errdefer std.debug.print("{s} not in\n{s}\n", .{ color, stream });
        try testing.expect(std.mem.find(u8, stream, color) != null);
    }
    try testing.expectEqualStrings("wide\nnarrow\n, then\n, on Letter\n", texts.pages[0]);
}

test "what stands outside of the page is not in the margins of its sheets" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    try page.go("/beside");
    const pdf = try file(page, .{});
    defer testing.allocator.free(pdf);
    var texts: Texts = try .of(pdf);
    defer texts.deinit();
    // As Chrome 159, Firefox 161 and Safari 27.3 print it. What is higher than the top of its sheet is at the end of the one before, in Chrome and Safari too; and for what is behind the right
    // side the page is made smaller.
    try testing.expectEqual(2, texts.pages.len);
    try testing.expectEqualStrings("one\nhigher\n", texts.pages[0]);
    try testing.expectEqualStrings("two\nbehind\n", texts.pages[1]);
    // A page without a title is a file without one.
    try testing.expectEqual(0, count(pdf, "Title"));
}

test "the contents are in the order of the page, wherever a heading stands, and letters without a colour are copied as others are" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    try page.go("/read");
    const pdf = try file(page, .{ .generateDocumentOutline = true });
    defer testing.allocator.free(pdf);
    try testing.expectEqual(2, count(pdf, "/Type/Page/"));
    var at: usize = 0;
    for ([_][]const u8{ "/Title(Long)", "/Title(Later)", "/Title(Beside)" }) |title| at = std.mem.findPos(u8, pdf, at, title) orelse return error.TestExpectedEqual;
    // A heading is there as it is read: without the title of a drawing in it, and with a space where a block or a line ends (Chrome 159 has "Bysomebodyelse").
    try testing.expectEqual(1, count(pdf, "/Title(By somebody else)"));
    var texts: Texts = try .of(pdf);
    defer texts.deinit();
    // (Chrome 159 has it in its file too. Firefox and Safari: not asked.)
    try testing.expect(std.mem.find(u8, texts.pages[0], "an\nunseen\nword") != null);
    try testing.expectEqual(1, count(texts.streams[0], "3 Tr\n"));
}

test "the file is a stream for a client that asks for one" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    const answer = try page.ok("Page.printToPDF", .{ .transferMode = "ReturnAsStream" });
    try testing.expectEqualStrings("", cdp.stringAt(answer, "data").?);
    const handle = cdp.stringAt(answer, "stream").?;
    const chunk = try page.ok("IO.read", .{ .handle = handle });
    const pdf = try decoded(cdp.stringAt(chunk, "data").?);
    defer testing.allocator.free(pdf);
    try testing.expect(std.mem.startsWith(u8, pdf, "%PDF-"));
}

test "what cannot be printed is refused" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    const bad = -32602;
    const method = "Page.printToPDF";
    try page.refused(method, .{ .paperWidth = 0 }, bad, "paper width is zero or negative");
    try page.refused(method, .{ .paperHeight = -1 }, bad, "paper height is zero or negative");
    try page.refused(method, .{ .marginTop = -1 }, bad, "top margin is negative");
    try page.refused(method, .{ .marginLeft = 4.5, .marginRight = 4.5 }, bad, "invalid print parameters: content area is empty");
    try page.refused(method, .{ .scale = 3 }, bad, "scale is outside of [0.1 - 2] range");
    try page.refused(method, .{ .pageRanges = "5-2" }, -32000, "Page range is invalid (start > end)");
    try page.refused(method, .{ .pageRanges = "x" }, -32000, "Page range syntax error");
    try page.refused(method, .{ .pageRanges = "99" }, -32000, "Page range exceeds page count");
    try page.refused(method, .{ .paperWidth = 1000 }, -32000, "Printing failed");
}

test "a page is printed whatever numbers its rules have, on sheets that have an end" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    for ([_][]const u8{
        "size:1e300px 1e300px",
        "size:3e9px 100px",
        "size:100px calc(infinity * 1px)",
        "margin:-1e300px",
        "margin:1e300px",
        "padding:calc(infinity * 1px);border:calc(infinity * 1px) solid red",
        "size:200px;padding:1e300px;margin:calc(-infinity * 1px)",
        "size:200px 100px;border:calc(infinity * 1px) solid;margin:calc(NaN * 1px);@top-left{content:'x';font-size:1e300px;padding:1e300px}",
    }) |rule| for ([_]f64{ 1, 0.1 }) |scale| {
        errdefer std.debug.print("{s} at {d}\n", .{ rule, scale });
        var script: [600]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&script, "document.documentElement.innerHTML=`<style>@page{{{s}}}</style><h1>one</h1>`", .{rule}));
        const pdf = try file(page, .{ .preferCSSPageSize = true, .printBackground = true, .scale = scale });
        defer testing.allocator.free(pdf);
        try testing.expect(count(pdf, "/Type/Page/") >= 1);
    };
}

fn times(comptime text: []const u8, comptime n: usize) []const u8 {
    comptime var out: []const u8 = "";
    inline for (0..n) |_| out = out ++ text;
    return out;
}

/// A hundred sheets, and on each what `inner` is in a fixed header: of no sheet it is much.
fn onEach(comptime css: []const u8, comptime inner: []const u8) []const u8 {
    return "<style>body{margin:0}#h{position:fixed;top:0;left:0;width:600px;-webkit-print-color-adjust:exact}" ++ css ++ "</style><div id=h>" ++ inner ++ "</div><div style=height:96000px></div>";
}

test "a page that is more than a print may have is refused, whatever it is that it has too much of, and all goes on (the budget is of all sheets together)" {
    var fx: events.Fixture = .{};
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    // What is in the tables of a list, and no memory that this test takes: fifty thousand bytes.
    try fx.start(.{ .picture_memory_limit = 50_000 }, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const other = try page.another();
    try other.go("/page");
    const letters = comptime times("abcdefghij", 20);
    for ([_]struct { []const u8, []const u8, ?[]const u8 }{
        .{ "boxes", onEach("i{float:left;width:3px;height:3px;background:red}", comptime times("<i></i>", 20)), null },
        .{ "letters", onEach("", letters), null },
        .{ "points", onEach("", "<svg width=600 height=99><path fill=none stroke=red d='M0 0" ++ comptime times("L9 9L3 4L5 1", 50) ++ "'/></svg>"), null },
        .{ "boxes in the margins, a list for each sheet", "<style>@page{@top-left{content:'" ++ letters ++ "' counter(page)}}</style><div style=height:96000px></div>", null },
        .{ "a client's header, a list for each sheet", "<div style=height:96000px></div>", "<p>" ++ letters ++ "<b class=pageNumber></b>" },
    }) |row| {
        const what, const html, const header = row;
        errdefer std.debug.print("{s}\n", .{what});
        try page.run(try page.format("document.documentElement.innerHTML={f}", .{std.json.fmt(html, .{})}));
        if (header) |template| {
            try page.refused("Page.printToPDF", .{ .preferCSSPageSize = true, .printBackground = true, .displayHeaderFooter = true, .headerTemplate = template, .footerTemplate = "<p>" }, -32000, "The page is too long to print");
        } else try page.refused("Page.printToPDF", .{ .preferCSSPageSize = true, .printBackground = true }, -32000, "The page is too long to print");
        // It took nothing for good: the page answers, and prints what is no longer too much, and so does another.
        try page.run("document.documentElement.innerHTML='<h1>short</h1>'");
        for ([_]Tab{ page, other }) |tab| {
            const pdf = try file(tab, .{});
            defer testing.allocator.free(pdf);
            try testing.expect(count(pdf, "/Type/Page/") >= 1);
        }
    }
}

test "a page is printed some sheets at a time: what would be too much for all of them together is not, and a header is in the file once (GitHub #2487)" {
    var fx: events.Fixture = .{};
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    // A quarter of a million bytes for a list, and two fifths of it for the file.
    try fx.start(.{ .picture_memory_limit = 250_000 }, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const many = comptime times("abcdefghij", 80);
    for ([_]struct { []const u8, usize, usize, usize }{
        // 130 sheets, with 60 boxes each: 700,000 bytes and more.
        .{ "<style>*{margin:0}i{float:left;width:3px;height:3px;background:red;-webkit-print-color-adjust:exact}</style><div style=position:fixed;top:0>" ++ comptime times("<i></i>", 60) ++ "</div><div style=height:128000px></div>", 125, 1, 0 },
        // And what a header names besides, gradients and a picture, is there once too.
        .{ "<style>*{margin:0}i{float:left;width:9px;height:9px;background:linear-gradient(red,blue);-webkit-print-color-adjust:exact}</style><div style=position:fixed;top:0><img width=20 height=20 src='data:image/gif;base64,R0lGODlhAQABAIAAAP8AAP///yH5BAAAAAAALAAAAAABAAEAAAICRAEAOw=='>" ++ comptime times("<i></i>", 20) ++ "</div><div style=height:128000px></div>", 125, 1, 1 },
        // Each width has the whole page, 60,000 bytes of it.
        .{ "<style>@page a{size:300px 900px}@page b{size:400px 900px}@page c{size:500px 900px}@page d{size:600px 900px}@page e{size:700px 900px}</style>" ++
            "<p style=page:a>" ++ many ++ "<p style=page:b>" ++ many ++ "<p style=page:c>" ++ many ++ "<p style=page:d>" ++ many ++ "<p style=page:e>" ++ many, 5, 0, 0 },
    }) |row| {
        const html, const sheets, const forms, const images = row;
        try page.run(try page.format("document.documentElement.innerHTML={f}", .{std.json.fmt(html, .{})}));
        const pdf = try file(page, .{ .preferCSSPageSize = true });
        defer testing.allocator.free(pdf);
        errdefer std.debug.print("{d} sheets, {d} forms, {d} images, {d} gradients, {d} bytes\n", .{ count(pdf, "/Type/Page/"), count(pdf, "/Subtype/Form"), count(pdf, "/Subtype/Image"), count(pdf, "/ShadingType"), pdf.len });
        try testing.expect(count(pdf, "/Type/Page/") >= sheets);
        try testing.expectEqual(forms, count(pdf, "/Subtype/Form"));
        try testing.expectEqual(images, count(pdf, "/Subtype/Image"));
        try testing.expect(count(pdf, "/ShadingType") <= 20);
    }
}

test "a page whose list is written anew, for a highlight that asks how large a container is, is printed with its images" {
    var fx: events.Fixture = .{};
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try start(&fx);
    defer fx.stop();
    const html = "<style>#c{container-type:inline-size;width:200px}::highlight(own){text-decoration:underline;text-decoration-thickness:1cqw}</style><img src='data:image/gif;base64,R0lGODlhAQABAIAAAP8AAP///yH5BAAAAAAALAAAAAABAAEAAAICRAEAOw=='><div id=c><p id=p>highlighted</p></div>";
    try page.run(try page.format("document.documentElement.innerHTML={f};const range=new Range();range.selectNodeContents(document.getElementById('p'));CSS.highlights.set('own',new Highlight(range))", .{std.json.fmt(html, .{})}));
    const pdf = try file(page, .{});
    defer testing.allocator.free(pdf);
    try testing.expectEqual(1, count(pdf, "/Subtype/Image"));
}

test "a closed details element without a summary has its line on paper, with the triangle before it" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    try page.go("/closed");
    const pdf = try file(page, .{});
    defer testing.allocator.free(pdf);
    var texts: Texts = try .of(pdf);
    defer texts.deinit();
    try testing.expectEqualStrings("Details\n", texts.pages[0]);
    // Three corners.
    try testing.expectEqual(1, count(texts.streams[0], " m\n"));
    try testing.expectEqual(2, count(texts.streams[0], " l\n"));
}

test "a link to the page itself is seen as visited on paper (GitHub #2595)" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    for ([_][]const u8{ "/visited", "/unvisited" }, [_][2][]const u8{ .{ "0 0.333 0 rg", "0 0 0.333 rg" }, .{ "0 0 0.333 rg", "0 0.333 0 rg" } }) |path, colors| {
        try page.go(path);
        const pdf = try file(page, .{});
        defer testing.allocator.free(pdf);
        var texts: Texts = try .of(pdf);
        defer texts.deinit();
        errdefer std.debug.print("{s}:\n{s}\n", .{ path, texts.streams[0] });
        try testing.expect(std.mem.find(u8, texts.streams[0], colors[0]) != null);
        try testing.expect(std.mem.find(u8, texts.streams[0], colors[1]) == null);
    }
}
