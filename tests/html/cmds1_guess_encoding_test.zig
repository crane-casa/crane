//! HTML 13.2.3.2 step 8: a page that says its encoding nowhere, neither in a header nor in itself nor by its parent, is read in the one that its text is
//! guessed to be in (GitHub #2355). Chrome 160 and Firefox 162 guess, Safari 27.3 does not.
//!
//! The parser is fed from a body that the test fills, without an engine: each `readNetworkInput` is the networking task that new bytes queue.
//! (tests/encoding/cmds1_guess_test.zig has the guess itself, cmds1_guess_encoding_browser_test.zig scripts and a server.)
const std = @import("std");
const testing = std.testing;
const html = @import("html");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const fetch = @import("fetch");

const DocumentParser = html.scripted_parser.DocumentParser;
const ByteStream = html.scripted_parser.ByteStream;
const PipeSource = fetch.internal.PipeSource;
const StreamedBody = @import("html_core").navigation.fetch_integration.StreamedBody;
const encodings = @import("html_core").parser.encoding_sniffing;

/// Of the Universal Declaration of Human Rights, in each encoding that can be guessed. (Hebrew in ISO-8859-8 is written from left to right, as pages of old have it.)
const Text = struct { charset: []const u8, bytes: []const u8, text: []const u8 };
const russian: Text = .{ .charset = "windows-1251", .bytes = "\xC2\xF1\xE5 \xEB\xFE\xE4\xE8 \xF0\xEE\xE6\xE4\xE0\xFE\xF2\xF1\xFF \xF1\xE2\xEE\xE1\xEE\xE4\xED\xFB\xEC\xE8", .text = "Все люди рождаются свободными" };
const texts = [_]Text{
    russian,
    .{ .charset = "KOI8-U", .bytes = "\xF7\xD3\xC5 \xCC\xC0\xC4\xC9 \xD2\xCF\xD6\xC4\xC1\xC0\xD4\xD3\xD1 \xD3\xD7\xCF\xC2\xCF\xC4\xCE\xD9\xCD\xC9", .text = "Все люди рождаются свободными" },
    .{ .charset = "windows-1253", .bytes = "\xBC\xEB\xEF\xE9 \xEF\xE9 \xDC\xED\xE8\xF1\xF9\xF0\xEF\xE9 \xE3\xE5\xED\xED\xE9\xEF\xFD\xED\xF4\xE1\xE9 \xE5\xEB\xE5\xFD\xE8\xE5\xF1\xEF\xE9", .text = "Όλοι οι άνθρωποι γεννιούνται ελεύθεροι" },
    .{ .charset = "windows-1255", .bytes = "\xEB\xEC \xE1\xF0\xE9 \xE4\xE0\xE3\xED \xF0\xE5\xEC\xE3\xE5 \xE1\xF0\xE9 \xE7\xE5\xF8\xE9\xEF", .text = "כל בני האדם נולדו בני חורין" },
    .{ .charset = "windows-1256", .bytes = "\xED\xE6\xE1\xCF \xCC\xE3\xED\xDA \xC7\xE1\xE4\xC7\xD3 \xC3\xCD\xD1\xC7\xD1\xC7\xF0 \xE3\xCA\xD3\xC7\xE6\xED\xE4", .text = "يولد جميع الناس أحراراً متساوين" },
    .{ .charset = "windows-874", .bytes = "\xC1\xB9\xD8\xC9\xC2\xEC\xB7\xD1\xE9\xA7\xCB\xC5\xD2\xC2\xE0\xA1\xD4\xB4\xC1\xD2\xC1\xD5\xCD\xD4\xCA\xC3\xD0", .text = "มนุษย์ทั้งหลายเกิดมามีอิสระ" },
    .{ .charset = "Shift_JIS", .bytes = "\x82\xB7\x82\xD7\x82\xC4\x82\xCC\x90l\x8A\xD4\x82\xCD\x81A\x90\xB6\x82\xDC\x82\xEA\x82\xC8\x82\xAA\x82\xE7\x82\xC9\x82\xB5\x82\xC4\x8E\xA9\x97R", .text = "すべての人間は、生まれながらにして自由" },
    .{ .charset = "EUC-JP", .bytes = "\xA4\xB9\xA4\xD9\xA4\xC6\xA4\xCE\xBF\xCD\xB4\xD6\xA4\xCF\xA1\xA2\xC0\xB8\xA4\xDE\xA4\xEC\xA4\xCA\xA4\xAC\xA4\xE9\xA4\xCB\xA4\xB7\xA4\xC6\xBC\xAB\xCD\xB3", .text = "すべての人間は、生まれながらにして自由" },
    .{ .charset = "EUC-KR", .bytes = "\xB8\xF0\xB5\xE7 \xC0\xCE\xB0\xA3\xC0\xBA \xC5\xC2\xBE\xEE\xB3\xAF \xB6\xA7\xBA\xCE\xC5\xCD \xC0\xDA\xC0\xAF\xB7\xCE\xBF\xEC\xB8\xE7", .text = "모든 인간은 태어날 때부터 자유로우며" },
    .{ .charset = "GBK", .bytes = "\xC8\xCB\xC8\xCB\xC9\xFA\xB6\xF8\xD7\xD4\xD3\xC9,\xD4\xDA\xD7\xF0\xD1\xCF\xBA\xCD\xC8\xA8\xC0\xFB\xC9\xCF\xD2\xBB\xC2\xC9\xC6\xBD\xB5\xC8", .text = "人人生而自由,在尊严和权利上一律平等" },
    .{ .charset = "Big5", .bytes = "\xA4H\xA4H\xA5\xCD\xA6\xD3\xA6\xDB\xA5\xD1,\xA6b\xB4L\xC4Y\xA9M\xC5v\xA7Q\xA4W\xA4@\xAB\xDF\xA5\xAD\xB5\xA5", .text = "人人生而自由,在尊嚴和權利上一律平等" },
    .{ .charset = "windows-1252", .bytes = "Consid\xE9rant qu\x92il est essentiel que les droits de l\x92homme soient prot\xE9g\xE9s", .text = "Considérant qu’il est essentiel que les droits de l’homme soient protégés" },
    .{ .charset = "windows-1250", .bytes = "\xBFe nieposzanowanie praw cz\xB3owieka doprowadzi\xB3o do akt\xF3w barbarzy\xF1stwa, kt\xF3re wstrz\xB9sn\xEA\xB3y sumieniem ludzko\x9Cci", .text = "że nieposzanowanie praw człowieka doprowadziło do aktów barbarzyństwa, które wstrząsnęły sumieniem ludzkości" },
    .{ .charset = "ISO-8859-2", .bytes = "\xBFe nieposzanowanie praw cz\xB3owieka doprowadzi\xB3o do akt\xF3w barbarzy\xF1stwa, kt\xF3re wstrz\xB1sn\xEA\xB3y sumieniem ludzko\xB6ci", .text = "że nieposzanowanie praw człowieka doprowadziło do aktów barbarzyństwa, które wstrząsnęły sumieniem ludzkości" },
    .{ .charset = "windows-1254", .bytes = "\xDDnsan\xFDn zul\xFCm ve bask\xFDya kar\xFE\xFD son \xE7are olarak ayaklanmaya mecbur kalmamas\xFD i\xE7in", .text = "İnsanın zulüm ve baskıya karşı son çare olarak ayaklanmaya mecbur kalmaması için" },
    .{ .charset = "windows-1257", .bytes = "atsi\xFEvelgdama \xE1 tai, jog b\xFBtinai reikia, kad \xFEmogaus teises saugot\xF8 \xE1statymo galia", .text = "atsižvelgdama į tai, jog būtinai reikia, kad žmogaus teises saugotų įstatymo galia" },
    .{ .charset = "ISO-8859-13", .bytes = "atsi\xFEvelgdama \xE1 tai, jog \xA5b\xFBtinai reikia\xA1, kad \xFEmogaus teises saugot\xF8 \xE1statymo galia", .text = "atsižvelgdama į tai, jog „būtinai reikia”, kad žmogaus teises saugotų įstatymo galia" },
    .{ .charset = "ISO-8859-4", .bytes = "iev\xBArojot, ka nepiecie\xB9ams, lai cilv\xBAka ties\xEFbas aizsarg\xE0tu likuma sp\xBAks", .text = "ievērojot, ka nepieciešams, lai cilvēka tiesības aizsargātu likuma spēks" },
    .{ .charset = "windows-1258", .bytes = "Vi\xEA\xF2c th\xFD\xCCa nh\xE2\xF2n nh\xE2n ph\xE2\xD2m v\xF4\xECn c\xF3, c\xE1c quy\xEA\xCCn bi\xCCnh \xF0\xE3\xD2ng v\xE0 kh\xF4ng th\xEA\xD2 t\xE1ch r\xF5\xCCi cu\xD2a mo\xF2i th\xE0nh vi\xEAn", .text = "Việc thừa nhận nhân phẩm vốn có, các quyền bình đẳng và không thể tách rời của mọi thành viên" },
    .{ .charset = "ISO-8859-5", .bytes = "\xB2\xE1\xD5 \xDB\xEE\xD4\xD8 \xE0\xDE\xD6\xD4\xD0\xEE\xE2\xE1\xEF \xE1\xD2\xDE\xD1\xDE\xD4\xDD\xEB\xDC\xD8", .text = "Все люди рождаются свободными" },
    .{ .charset = "IBM866", .bytes = "\x82\xE1\xA5 \xAB\xEE\xA4\xA8 \xE0\xAE\xA6\xA4\xA0\xEE\xE2\xE1\xEF \xE1\xA2\xAE\xA1\xAE\xA4\xAD\xEB\xAC\xA8", .text = "Все люди рождаются свободными" },
    .{ .charset = "ISO-8859-6", .bytes = "\xEA\xE8\xE4\xCF \xCC\xE5\xEA\xD9 \xC7\xE4\xE6\xC7\xD3 \xC3\xCD\xD1\xC7\xD1\xC7 \xE5\xCA\xD3\xC7\xE8\xEA\xE6 \xE1\xEA \xC7\xE4\xE3\xD1\xC7\xE5\xC9 \xE8\xC7\xE4\xCD\xE2\xE8\xE2", .text = "يولد جميع الناس أحرارا متساوين في الكرامة والحقوق" },
    .{ .charset = "ISO-8859-7", .bytes = "\xB6\xF1\xE8\xF1\xEF: \xFC\xEB\xEF\xE9 \xEF\xE9 \xDC\xED\xE8\xF1\xF9\xF0\xEF\xE9 \xE3\xE5\xED\xED\xE9\xEF\xFD\xED\xF4\xE1\xE9 \xE5\xEB\xE5\xFD\xE8\xE5\xF1\xEF\xE9. \xB6\xED\xE8\xF1\xF9\xF0\xEF\xE9", .text = "Άρθρο: όλοι οι άνθρωποι γεννιούνται ελεύθεροι. Άνθρωποι" },
    .{ .charset = "ISO-8859-8", .bytes = ".\xF1\xE5\xF0\xE0 \xED\xE3\xE0\xE4 \xE0\xE4\xE9 \xE0\xEC\xF9 ,\xFA\xE5\xF0\xE2\xE5\xEE \xE4\xF0\xE9\xE9\xE4\xFA \xED\xE3\xE0\xE4 \xFA\xE5\xE9\xE5\xEB\xE6\xF9 \xE0\xE5\xE4 \xE9\xF0\xE5\xE9\xE7 \xE7\xF8\xEB\xE4\xE5 \xEC\xE9\xE0\xE5\xE4", .text = ".סונא םדאה אהי אלש ,תונגומ הנייהת םדאה תויוכזש אוה ינויח חרכהו ליאוה" },
};

const eleven_times = blk: {
    var all: []const u8 = "";
    for (0..11) |_| all = all ++ russian.text;
    break :blk all;
};

/// Behind it the parser's scan for a `<meta>` is over.
const past_the_scan = "<!doctype html><title>t</title><p id=before>before</p><!--" ++ @as([1200]u8, @splat(0x61)) ++ "-->";

/// An event loop with other things to do: it is never idle here.
const BusyLoop = struct {
    fn queueTask(_: *anyopaque, task: runtime.EventLoopTask) void {
        if (task.drop) |drop| drop(task.context);
    }
    fn queueMicrotask(_: *anyopaque, _: runtime.EventLoopMicrotask) void {}
    fn runMicrotasks(_: *anyopaque) void {}
    fn runOnce(_: *anyopaque) bool {
        return false;
    }
    fn promiseAllocator(_: *anyopaque) std.mem.Allocator {
        return testing.allocator;
    }
    const vtable: runtime.EventLoop.VTable = .{ .queueTask = queueTask, .queueMicrotask = queueMicrotask, .runMicrotasks = runMicrotasks, .runOnce = runOnce, .promiseAllocator = promiseAllocator };
};

const nothing: u8 = 0;
const busy_loop: runtime.EventLoop = .{ .ptr = @constCast(&nothing), .vtable = &BusyLoop.vtable };

/// A document whose bytes come from the test.
const Page = struct {
    ctx: runtime.ContextData,
    source: *PipeSource,
    document: *runtime.Instance,
    parser: *DocumentParser,

    fn cancel(_: *anyopaque) void {}

    fn holderAlive(_: *anyopaque) bool {
        return true;
    }

    fn open(self: *Page, url: []const u8, stream: ByteStream) !void {
        interfaces.process_hooks.startHooksForTest();
        runtime.initializeRuntime(testing.allocator);
        self.ctx = try runtime.ContextData.init(testing.allocator, .{});
        self.source = try PipeSource.create(testing.allocator);
        self.source.producer = .{ .context = self, .cancel = &cancel };
        const body = try StreamedBody.create(testing.allocator, try self.source.branch(), .{ .context = self, .alive = &holderAlive });
        self.document = try interfaces.Document.initWith(testing.allocator, &self.ctx, .{ .ready_state = ._loading_ });
        try dom.document_internals.setURL(self.document, url);
        self.parser = try DocumentParser.createStreaming(testing.allocator, &self.ctx, self.document, .{ .byte_stream = stream, .body_stream = body });
        try testing.expect(dom.document_lifecycle.associateParser(self.document, self.parser));
        self.parser.release();
    }

    fn close(self: *Page) void {
        interfaces.Document.deinit(self.document);
        self.ctx.deinit();
        runtime.deinitializeRuntime();
    }

    /// The network brings `bytes`, and the parser reads them.
    fn push(self: *Page, bytes: []const u8) void {
        self.source.push(bytes);
        self.parser.readNetworkInput();
    }

    fn finish(self: *Page) void {
        self.source.finish();
        self.parser.readNetworkInput();
    }

    fn expectText(self: *Page, id: []const u8, expected: []const u8) !void {
        const element = (try interfaces.Document.call_getElementById(self.document, runtime.DOMString.initInterned(id))) orelse return error.NoSuchElement;
        var content = (try interfaces.Node.get_textContent(element)) orelse return error.NoText;
        defer content.deinit(element.ctx.allocator);
        try testing.expectEqualStrings(expected, content.asSlice());
    }

    fn expectCharset(self: *Page, expected: []const u8) !void {
        try testing.expectEqualStrings(expected, dom.document_internals.getEncoding(self.document) orelse "");
    }
};

fn expectWhole(url: []const u8, stream: ByteStream, bytes: []const u8, charset: []const u8, text: []const u8) !void {
    var page: Page = undefined;
    try page.open(url, stream);
    defer page.close();
    page.push("<!doctype html><title>t</title><p id=p>");
    page.push(bytes);
    page.finish();
    try page.expectCharset(charset);
    try page.expectText("p", text);
}

test "a page that says nothing is read in the encoding of its text" {
    for (texts) |text| {
        errdefer std.debug.print("in {s}\n", .{text.charset});
        try expectWhole("http://example.com/", .{ .content_type = "text/html" }, text.bytes, text.charset, text.text);
    }
}

test "there is a text for each encoding that can be guessed" {
    const names = [_][]const u8{
        "Big5",      "EUC-JP",       "EUC-KR",       "GBK",          "IBM866",       "ISO-8859-13",  "ISO-8859-2",   "ISO-8859-4",   "ISO-8859-5",   "ISO-8859-6",   "ISO-8859-7",  "ISO-8859-8", "KOI8-U",
        "Shift_JIS", "windows-1250", "windows-1251", "windows-1252", "windows-1253", "windows-1254", "windows-1255", "windows-1256", "windows-1257", "windows-1258", "windows-874",
    };
    for (names) |name| {
        errdefer std.debug.print("none in {s}\n", .{name});
        for (texts) |text| {
            if (std.mem.eql(u8, text.charset, name)) break;
        } else return error.NoText;
    }
    try testing.expectEqual(names.len, texts.len);
}

test "the text may come late: nothing in front of it waits, and it is read right" {
    for (texts) |text| {
        errdefer std.debug.print("in {s}\n", .{text.charset});
        var page: Page = undefined;
        try page.open("http://example.com/", .{ .content_type = "text/html" });
        defer page.close();
        page.push(past_the_scan);
        try page.expectText("before", "before");
        try page.expectCharset("windows-1252");
        page.ctx.event_loop = busy_loop;
        page.push("<p id=p>");
        page.push(text.bytes);
        page.ctx.event_loop = null;
        page.finish();
        try page.expectCharset(text.charset);
        try page.expectText("p", text.text);
    }
}

test "a page that trickles in shows what it has, and is in one encoding to its end" {
    var page: Page = undefined;
    try page.open("http://example.com/", .{ .content_type = "text/html" });
    defer page.close();
    page.push(past_the_scan);
    page.push("<p id=p>");
    // Ten letters of Russian and their two spaces; the server says no more for a while.
    page.push(russian.bytes[0..12]);
    page.push("</p>");
    try page.expectText("p", "Все люди рож");
    try page.expectCharset("windows-1251");
    // And the rest.
    page.push("<p id=q>");
    page.push(russian.bytes);
    page.finish();
    try page.expectText("p", "Все люди рож");
    try page.expectText("q", russian.text);
    try page.expectCharset("windows-1251");
}

test "more text changes the encoding where what is there is the same in both" {
    var page: Page = undefined;
    try page.open("http://example.com/", .{ .content_type = "text/html" });
    defer page.close();
    page.push(past_the_scan ++ "<p id=p>\xA9 2003 \x93A\x94</p>");
    try page.expectText("p", "© 2003 “A”");
    try page.expectCharset("windows-1252");
    page.push("<p id=q>");
    page.push(russian.bytes);
    page.finish();
    try page.expectText("p", "© 2003 “A”");
    try page.expectText("q", russian.text);
    try page.expectCharset("windows-1251");
}

test "one letter is no text: it waits for more of it, and what is in front of it in an earlier piece does not" {
    // Where the network cuts a page is chance: behind the first letter of the text too, which alone could be of any language.
    var page: Page = undefined;
    try page.open("http://example.com/", .{ .content_type = "text/html" });
    defer page.close();
    page.ctx.event_loop = busy_loop;
    page.push(past_the_scan);
    try page.expectText("before", "before");
    page.push("<p id=p>\xC2");
    try testing.expectError(error.NoSuchElement, page.expectText("p", ""));
    for (russian.bytes[1..]) |*byte| page.push(byte[0..1]);
    try testing.expectError(error.NoSuchElement, page.expectText("p", ""));
    // Enough of it.
    for (0..10) |_| page.push(russian.bytes);
    page.push("</p>");
    try page.expectCharset("windows-1251");
    try page.expectText("p", eleven_times);
    page.ctx.event_loop = null;
    page.finish();
    try page.expectText("p", eleven_times);
}

test "wherever a page is cut, characterSet is what all of it was decoded with" {
    for (texts) |text| {
        for (0..text.bytes.len) |cut| {
            errdefer std.debug.print("in {s}, cut at {d}\n", .{ text.charset, cut });
            var page: Page = undefined;
            try page.open("http://example.com/", .{ .content_type = "text/html" });
            defer page.close();
            page.push(past_the_scan ++ "<p id=p>");
            page.push(text.bytes[0..cut]);
            page.push(text.bytes[cut..]);
            page.finish();
            const said = encodings.lookup(dom.document_internals.getEncoding(page.document) orelse "").?;
            const expected = try encodings.decode(testing.allocator, text.bytes, said);
            defer testing.allocator.free(expected);
            try page.expectText("p", expected);
        }
    }
}

test "UTF-8 is not guessed for a page from the network" {
    // No browser does: a page that says nothing and is read right would be one that its author sees right in this browser alone.
    try expectWhole("http://example.com/", .{ .content_type = "text/html" }, "caf\xC3\xA9", "windows-1252", "cafÃ©");
    try expectWhole("https://example.ru/", .{ .content_type = "text/html" }, "\xD0\xB0", "windows-1252", "Ð°");
}

test "UTF-8 is guessed for a file" {
    // As in Chrome 160 and Firefox 162: nobody serves it, so nobody can say it in a header.
    try expectWhole("file:///tmp/a.html", .{ .content_type = "text/html" }, "caf\xC3\xA9", "UTF-8", "café");
    try expectWhole("file:///tmp/a.html", .{ .content_type = "text/html" }, russian.bytes, "windows-1251", russian.text);
}

test "ISO-2022-JP is never guessed" {
    // Its escapes turn ASCII into other characters: a script or a tag could be hidden from whoever checks the page's bytes.
    try expectWhole("http://example.jp/", .{ .content_type = "text/html" }, "\x1B$BF|K\\8l$NJ8;z\x1B(B", "windows-1252", "\x1B$BF|K\\8l$NJ8;z\x1B(B");
}

test "a page that says its encoding, or whose parent does, is not guessed" {
    try expectWhole("http://example.ru/", .{ .content_type = "text/html; charset=koi8-r" }, "\xC1", "KOI8-R", "а");
    try expectWhole("http://example.ru/", .{ .content_type = "text/html", .parent_encoding = "UTF-8" }, russian.bytes[0..3], "UTF-8", "\u{FFFD}\u{FFFD}\u{FFFD}");
    try expectWhole("http://example.ru/", .{ .content_type = "text/html" }, "<meta charset=iso-8859-1>\xC2\xF1\xE5", "windows-1252", "Âñå");
}

test "the top-level domain helps where the text says little" {
    // "Рус" is as good a "Đóń" or "Ðóñ".
    try expectWhole("http://example.ru/", .{ .content_type = "text/html" }, "\xD0\xF3\xF1", "windows-1251", "Рус");
    try expectWhole("http://example.gr:8080/a", .{ .content_type = "text/html" }, "\xE1\xE2", "ISO-8859-7", "αβ");
}
