//! What an element with `visibility: hidden` has inside it that is visible again is in the page's Markdown and among its links (GitHub #1801), as
//! a reader sees it (CSS 2.2, 11.2) and as `innerText` has it. A menu or a dialog that fades in is often written so. The dump left out the whole
//! of such an element. What is hidden itself, its text and its marks, stays out.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const page_dump = browser_mod.page_dump;

const base_url = "https://md.test/docs/page.html";
const style = "<!doctype html><style>.no { visibility: hidden } .yes { visibility: visible } .gone { visibility: collapse }</style><body>";

const Page = struct {
    browser: *Browser,

    fn init() !Page {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigateWithOptions(base_url, .window, .{ .skip_load = true });
        return .{ .browser = browser };
    }

    fn deinit(self: *Page) void {
        self.browser.deinit();
    }

    fn load(self: *Page, markup: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoContext;
        try context.loadHTML(markup, .{ .base_url = base_url });
    }

    fn expect(self: *Page, expected: []const u8, request: page_dump.Request) !void {
        var result = try page_dump.dumpTraversable(self.browser, self.browser.hostTraversableId().?, testing.allocator, request);
        defer result.deinit(testing.allocator);
        try testing.expectEqualStrings(expected, result.text);
    }
};

test "markdown: what is visible in a hidden element is there, and nothing that is hidden around it" {
    var page = try Page.init();
    defer page.deinit();
    inline for (.{
        .{ "a child", "<p class=no>not shown <b class=yes>shown</b> not shown</p>", "**shown**\n" },
        .{ "a grandchild", "<div class=no>no <section>no <p class=yes>a grandchild</p> no</section> no</div>", "a grandchild\n" },
        .{ "hidden in it again", "<p class=no>no <span class=yes>yes <i class=no>no</i> again</span> no</p>", "yes again\n" },
        .{ "a link in a menu", "<ul class=no><li>no<li class=yes><a href=/there>there</a><li>no</ul>", "- [there](https://md.test/there)\n" },
        .{ "a link of its own", "<a class=no href=/there>no <span class=yes>there</span></a>", "[there](https://md.test/there)\n" },
        .{ "a heading's part", "<h2 class=no>no <span class=yes>shown</span></h2>", "## shown\n" },
        .{ "nothing", "<p>before</p><div class=no>no <p>no</p><ul><li>no</ul><h1>no</h1><hr><img src=/i.png alt=no><q>no</q><pre>no</pre><table><tr><td>no</table></div><p>after</p>", "before\n\nafter\n" },
        // The item has its number, which no other one takes, and the cell its column.
        .{ "an item", "<ol><li class=no>no<li>two</ol>", "2. two\n" },
        .{ "a cell", "<table><tr><th>a<th>b<tr><td class=no>no<td>there</table>", "| a | b |\n| --- | --- |\n|  | there |\n" },
        .{ "marks and embeds", "<p>a <q class=no>no <span class=yes>said</span></q> <img class=no src=/i.png alt=no><math class=no><mi>x</mi></math> b<br class=gone></p><hr class=no>", "a said b\n" },
        .{ "a formula in it", "<div class=no>no <math><mi>x</mi></math> <math class=yes><mi>y</mi></math></div>", "y\n" },
        .{ "collapse", "<p class=gone>no <b class=yes>shown</b></p>", "**shown**\n" },
        .{ "not displayed", "<p style='display: none'>no <b class=yes>no</b></p><p>shown</p>", "shown\n" },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        try page.load(style ++ case[1]);
        try page.expect(case[2], .{ .format = .markdown });
    }
}

test "markdown: the main content of a page whose content is visible in a hidden wrapper" {
    var page = try Page.init();
    defer page.deinit();
    const words = "The words of the article, which are many, so that nobody takes it for a menu. They go on for a while, in whole sentences, as the text of a page does. A menu has words too, and has fewer of them, and most of them are links.";
    try page.load(style ++ "<nav class=no><a class=yes href=/1>One</a> <a class=yes href=/2>Two</a></nav><div class=no>no<main class=yes><h1>Title</h1><p>" ++ words ++ "</p></main></div><footer>The end</footer>");
    try page.expect("# Title\n\n" ++ words ++ "\n", .{ .format = .markdown, .markdown = .{ .mode = .fit } });
}

test "links: a visible link in a hidden element is no hidden one, and the hidden one beside it is" {
    var page = try Page.init();
    defer page.deinit();
    try page.load(style ++ "<ul class=no><li><a href=/no>no</a><li class=yes><a href=/there>there</a></ul>");
    var result = try page_dump.dumpTraversable(page.browser, page.browser.hostTraversableId().?, testing.allocator, .{ .format = .links });
    defer result.deinit(testing.allocator);
    var found: usize = 0;
    var lines = std.mem.tokenizeScalar(u8, result.text, '\n');
    while (lines.next()) |line| {
        const parsed = try std.json.parseFromSlice(struct { kind: []const u8, url: []const u8, hidden: bool = false }, testing.allocator, line, .{ .ignore_unknown_fields = true });
        defer parsed.deinit();
        if (!std.mem.eql(u8, parsed.value.kind, "link")) continue;
        found += 1;
        try testing.expectEqual(std.mem.endsWith(u8, parsed.value.url, "/no"), parsed.value.hidden);
    }
    try testing.expectEqual(2, found);
}

test "innerText has the same of such an element" {
    var page = try Page.init();
    defer page.deinit();
    const context = page.browser.current_context orelse return error.NoContext;
    inline for (.{
        .{ "<div class=no>not shown <b class=yes>shown</b></div>", "shown" },
        .{ "<div class=no>no <section>no <span class=yes>a <i class=no>no</i>grandchild</span> no</section></div>", "a grandchild" },
        .{ "<div class=no>no</div>", "" },
    }) |case| {
        try page.load(style ++ case[0]);
        const said = try context.evaluateScriptToString("document.querySelector('div').parentNode.innerText.trim()", testing.allocator);
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(case[1], said);
    }
}
