//! parse2 round 3 (GitHub #651): the tree builder takes a stretch of simple markup as one
//! content run - scanned by the fast fragment parser's rules from a token boundary to the
//! first token they do not take, its DOM nodes made from the scanned list, the elements left
//! open pushed onto the stack of open elements - wherever tree construction would only insert
//! and pop for every token of it (HTML 13.2.6.4.7 "in body", 13.2.6.4.9-13.2.6.4.15 for a
//! table's parts). Held here to the same parse with every token through the tree builder:
//! the same DOM, and the same state for what comes after the run.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const html = @import("html");
const dom = @import("dom");
const parser = html.parser;

const dom_dump = @import("parse2_dom_dump.zig");
const onFreshThread = dom_dump.onFreshThread;
const Case = dom_dump.Case;

const Allocator = std.mem.Allocator;
const Counts = parser.ContentRunCounts;

/// `case` with content runs and token by token: the two dumps equal. What the runs took.
fn hold(document: *runtime.Instance, case: Case) !Counts {
    var counts: Counts = .{};
    var counted = case;
    counted.counts = &counts;
    const with_runs = try dom_dump.build(testing.allocator, document, counted, .site);
    defer testing.allocator.free(with_runs);
    counted.counts = null;
    const token_by_token = try dom_dump.build(testing.allocator, document, counted, .site_token_by_token);
    defer testing.allocator.free(token_by_token);
    try same(case.data, case.context orelse "(document)", token_by_token, with_runs);
    return counts;
}

fn same(input: []const u8, where: []const u8, token_by_token: []const u8, with_runs: []const u8) !void {
    if (std.mem.eql(u8, with_runs, token_by_token)) return;
    std.log.err("input \"{f}\" ({s}): content runs build another DOM\n--- token by token\n{s}--- content runs\n{s}", .{ std.zig.fmtString(input), where, token_by_token, with_runs });
    return error.DomDiffers;
}

fn expectAtLeast(least: usize, actual: usize) !void {
    if (actual >= least) return;
    std.log.err("expected at least {d}, found {d}", .{ least, actual });
    return error.TooFew;
}

/// The parser rows' post (tests/perf/workloads/parser.html), and what real pages put between
/// such stretches: an image, a form control, a comment.
const post = "<div class=\"post\" id=\"p1\"><h3><a href=\"/post/1\">engine cache</a></h3><p>words <em>and more</em> &mdash; rest</p>" ++
    "<ul><li>one</li><li>two</li></ul><table><tr><td>1</td><td>two</td></tr></table></div>\n";

fn engages() !void {
    const browser = try dom_dump.openPage();
    defer dom_dump.closePage(browser);
    const document = browser.current_context.?.document_instance orelse return error.NoDocument;
    var posts: std.ArrayList(u8) = .empty;
    defer posts.deinit(testing.allocator);
    for (0..10) |_| try posts.appendSlice(testing.allocator, post);
    const ten = posts.items;
    {
        // A document of posts: one post is 22 nodes. All are in runs but the text after an
        // element that was open where one run ended and the next began: its end tag ends the
        // next run, and a run starts at a start tag.
        const input = try std.mem.concat(testing.allocator, u8, &.{ "<!doctype html><html><head><title>Big</title></head><body>", ten, ten, ten, ten, "</body></html>" });
        defer testing.allocator.free(input);
        const counts = try hold(document, .{ .data = input });
        try expectAtLeast(40 * 22 - 2 * counts.runs, counts.nodes);
        // The runs are long: bounded by max_run_nodes, not a run a post.
        try expectAtLeast(counts.runs, 12);
    }
    {
        // Markup the fast fragment parser rejects whole for its first element: the rest of it
        // is still taken in runs, inside the elements the tree builder opened token by token.
        const input = try std.mem.concat(testing.allocator, u8, &.{ "<main><select></select>", ten, "<input type=radio value=1>", ten, "<!-- c -->", ten, "</main>" });
        defer testing.allocator.free(input);
        const counts = try hold(document, .{ .data = input, .context = "div" });
        try expectAtLeast(30 * 22 - 2 * counts.runs, counts.nodes);
    }
}

/// A list's rows as a page of forms writes them: a checkbox, a label, a button and a picture in each, in no form.
fn controlRuns() !void {
    const browser = try dom_dump.openPage();
    defer dom_dump.closePage(browser);
    const document = browser.current_context.?.document_instance orelse return error.NoDocument;
    const row = "<li class=todo><div class=view><input class=toggle type=checkbox checked><label>Buy milk</label><button class=destroy>x</button><img src=a.png alt=a></div><input type=hidden name=h><input class=edit value='Buy milk'></li>";
    var rows: std.ArrayList(u8) = .empty;
    defer rows.deinit(testing.allocator);
    for (0..20) |_| try rows.appendSlice(testing.allocator, row);
    const input = try std.mem.concat(testing.allocator, u8, &.{ "<!doctype html><title>t</title><ul>", rows.items, "</ul>" });
    defer testing.allocator.free(input);
    // li, div, input, label and its text, button and its, img, and two inputs: all in runs, but for what an element left open by one run holds
    // behind its end tag.
    const counts = try hold(document, .{ .data = input });
    try expectAtLeast(20 * 10 + 1 - 2 * counts.runs, counts.nodes);
    try expectAtLeast(counts.runs, 3);
    // In a form each control belongs to it, which is the tree builder's to say: a run ends there, and none has one.
    const in_form = try std.mem.concat(testing.allocator, u8, &.{ "<!doctype html><title>t</title><form><ul>", rows.items, "</ul></form>" });
    defer testing.allocator.free(in_form);
    const formed = try hold(document, .{ .data = in_form });
    try testing.expect(formed.nodes < counts.nodes / 2);
}

test "parse2: controls and images go into the DOM in content runs where no form is open (GitHub #1992)" {
    try onFreshThread(controlRuns);
}

/// A page that gives rows to a DOMParser leaves their list out: they stand in the body itself, or are what a fragment is made of.
fn rowsWithoutTheirList() !void {
    const browser = try dom_dump.openPage();
    defer dom_dump.closePage(browser);
    const document = browser.current_context.?.document_instance orelse return error.NoDocument;
    const row = "<li data-id=1 class=todo><div class=view><input class=toggle type=checkbox><label>Buy milk</label><button class=destroy></button></div></li>";
    const definition = "<dt>word</dt><dd class=d>what <b>it</b> says</dd>";
    var rows: std.ArrayList(u8) = .empty;
    defer rows.deinit(testing.allocator);
    for (0..100) |_| try rows.appendSlice(testing.allocator, row);
    // li, div, input, label and its text, button: only the first row's own start tag, which makes the html, the head and the body, and its end tag
    // are not in a run.
    const counts = try hold(document, .{ .data = rows.items });
    try expectAtLeast(100 * 6 - 1, counts.nodes);
    try expectAtLeast(counts.runs, 8);
    rows.clearRetainingCapacity();
    for (0..100) |_| try rows.appendSlice(testing.allocator, definition);
    const defined = try hold(document, .{ .data = rows.items });
    try expectAtLeast(100 * 7 - 2, defined.nodes);
    try expectAtLeast(defined.runs, 8);
    // Behind what no run takes, in a fragment: its root is as special as a body is.
    const behind = try std.mem.concat(testing.allocator, u8, &.{ "<!--c-->", rows.items });
    defer testing.allocator.free(behind);
    try expectAtLeast(100 * 7 - 2, (try hold(document, .{ .data = behind, .context = "div" })).nodes);
}

test "parse2: rows whose list was left out go into the DOM in content runs" {
    try onFreshThread(rowsWithoutTheirList);
}

test "parse2: simple markup goes into the DOM in content runs, in a document and between what a run does not take" {
    try onFreshThread(engages);
}

/// Where a run may start, where it must end, and what it leaves for the next token.
const boundaries = [_]Case{
    // Elements left open by the token that ends the run: closed, or closed over, later.
    .{ .data = "<body><div class=a><section><p>x<img>y</p>z</section>w</div>v" },
    .{ .data = "<body><div><p>one<div>two</div>three" },
    .{ .data = "<body><ul><li>one<li>two<ul><li>in</ul>x</ul>y" },
    .{ .data = "<body><dl><dt>a<dd>b<dt>c</dl>" },
    // Rows with no list: one closes the row that is open, whatever stands between them, and a p, but goes past no special element.
    .{ .data = "<body><li>a<li>b</li>c<li>d</li><li><i>e</i>" },
    .{ .data = "<body><div><li>a</li><li>b</div><li>c</li><dd>d" },
    .{ .data = "<body><p>x<li>y</li><li>z" },
    .{ .data = "<body><li><address><li>a</li></address><dd>b<dt>c</dt><dd>d" },
    .{ .data = "<li><div><li>x</li></div><li>y</li>" },
    .{ .data = "<dd>a<dt>b</dt><dd><section><dd>c</dd><dt>d" },
    .{ .data = "<body><b><li>x</li></b><li>y</li><a href=1><li><a href=2>z" },
    .{ .data = "<!--c--><li>a</li><li>b<dd>c</dd><dt>d", .context = "div" },
    .{ .data = "<!--c--><li>a</li><li>b<li>c</li>", .context = "li" },
    .{ .data = "<!--c--><dd>a</dd><dt>b", .context = "p" },
    // Formatting elements left open: in the list of active formatting elements, with their
    // attributes, reconstructed after, and run through the adoption agency.
    .{ .data = "<body><p><b class=x><i>one<img></p>two<p>three</b>four</i>five" },
    .{ .data = "<body><div><a href=1>one<!--c-->two<a href=2>three</a>four</div>five" },
    .{ .data = "<body><p><b><b><b><b>x<br><img></p>y" },
    .{ .data = "<body><p><b id=1><img></p><div><b id=1><b id=1><b id=1><img></div>z" },
    .{ .data = "<body><p><b><b><b><b>x</b><img></p>y" },
    .{ .data = "<body><i><div>a<div>b</i>c</div>d</div>e" },
    // Inside open formatting elements: `a` in `a`, and a fourth equal one.
    .{ .data = "<body><a href=1><img><span>x</span><a href=2>y</a>z" },
    .{ .data = "<body><b><img><b><b><span>1</span><b>2</b></b></b></b><p>x" },
    .{ .data = "<body><b><i><img></b><span>x</span><div>y</div>" },
    // Tables: the insertion mode the run leaves, markers, an implied tbody, foster parenting.
    .{ .data = "<body><table><tr><td>a<img>b</td><td>c</td></tr><tr><td>d</table>e" },
    .{ .data = "<body><table><tr><td><b>x<img></td><td>y</td></tr></table>z" },
    .{ .data = "<body><table><thead><tr><th>h</th></tr></thead>x<tr><td>y</td></tr></table>" },
    .{ .data = "<body><table><tr><td><table><tr><td>in<img></td></tr>f</table>o</td></tr>g</table>" },
    .{ .data = "<body><table><caption>c<div>x</div></caption><col><tr><td>y</td></tr></table>" },
    .{ .data = "<body><table> <tr> <td>a</td> </tr> &nbsp;<tr><td>b</td></tr></table>" },
    .{ .data = "<body><table><tbody><tr><td>a</td></tr><!--c--><tr><td>b</td></tr></tbody><tr><td>c</td></tr></table>" },
    .{ .data = "<body><b>x<table><tr><td>a<b>c</b></td></tr></table>y</b>z" },
    // "In table text" goes on over a "<" that opens nothing: foster-parented as a whole.
    .{ .data = "<body><table><tr><td>a</td> <x</tr></table>" },
    .{ .data = "<body><table><tr><td>a</td> < x</tr></table>" },
    .{ .data = "<body><table><tr><td>a</td> </>x</tr></table>" },
    .{ .data = "<body><table><tr><td>a</td> </" },
    .{ .data = "<body><table><tr><td>a</td> <" },
    .{ .data = "<body><table><tr><td>a</td> <?x</tr></table>" },
    // Text on either side of a run's end: one Text node.
    .{ .data = "<body><p>a</p>b&copy c<p>d&copy e&#0;f</p>g" },
    .{ .data = "<body><div>one\r\ntwo\x00three</div>\r\n<div>four</div>" },
    .{ .data = "<body><div>\u{fdd0} \u{7f} x</div><div title=\"a\x01b\">y</div>" },
    // "Frameset-ok", as the run's text and elements leave it.
    .{ .data = "<div></div><frameset><frame></frameset>" },
    .{ .data = "<div> \n </div><frameset><frame></frameset>" },
    .{ .data = "<div>x</div><frameset><frame></frameset>" },
    .{ .data = "<ul><li></li></ul><frameset><frame></frameset>" },
    .{ .data = "<div><br></div><frameset><frame></frameset>" },
    .{ .data = "<table></table><frameset><frame></frameset>" },
    .{ .data = "<div>&#32;</div><frameset><frame></frameset>" },
    // A p in button scope, a select, a button, a heading around where a run would start.
    .{ .data = "<body><p><object><div>x</div></object><div>y</div>" },
    .{ .data = "<body><p><svg><foreignObject><div>x</div></foreignObject></svg><div>y</div>" },
    .{ .data = "<body><select><option>a<div><hr><span>b</span></div></select><hr>" },
    .{ .data = "<body><button><div>x</div><p>y</button><div>z</div>" },
    .{ .data = "<body><h1><div><h2>x</h2></div><h3>y</h3></h1>" },
    // Quirks mode: a table stays inside an open p.
    .{ .data = "<body><p>x<table><tr><td>y</td></tr></table>z" },
    .{ .data = "<!doctype html><body><p>x<table><tr><td>y</td></tr></table>z" },
    // Templates, foreign content, raw text, a pre's first newline, the end of the input.
    .{ .data = "<body><template><div>x</div><tr><td>y</td></tr></template><div>z</div>" },
    .{ .data = "<body><svg><div>x</div></svg><math><mi><div>y</div></mi></math>" },
    .{ .data = "<body><textarea><div>x</div></textarea><title><p></p></title><div>y</div>" },
    .{ .data = "<body><pre>\n<span>x</span></pre><div>y</div>" },
    .{ .data = "<body><div><span>unclosed" },
    .{ .data = "<body><div><span class=\"unclosed" },
    .{ .data = "<body><div>a</div></body><div>b</div></html><div>c</div>" },
    .{ .data = "<head><div>x</div></head><div>y</div>" },
    .{ .data = "<body><DIV CLASS=a><Span>x</sPAN></dIV><div class=a class=b>y</div>" },
    // The fragment case: the context's rules at the root, a table part's insertion mode.
    .{ .data = "<img><div>x</div></div><p>y<div>z", .context = "div" },
    .{ .data = "<img><p>x</p><div>y</div>", .context = "p" },
    .{ .data = "<img><li>x</li><div>y</div>", .context = "ul" },
    .{ .data = "<td>a</td><td><div>x</div></td>", .context = "tr" },
    .{ .data = "<tr><td>a</td></tr><!--c--><tr><td>b</td></tr>", .context = "tbody" },
    .{ .data = "<tr><td>a</td></tr><!--c--><tr><td>b</td></tr>", .context = "table" },
    .{ .data = "<div>x</div><!--c--><p>y</p>", .context = "td" },
    .{ .data = "<div>x</div><!--c--><p>y</p>", .context = "template" },
    .{ .data = "<div>x</div><!--c--><p>y</p>", .context = "select" },
    .{ .data = "<div>x</div><!--c--><p>y</p>", .context = "svg desc" },
    .{ .data = "<div>x</div><!--c--><p>y</p>", .context = "svg g" },
    .{ .data = "<div>x</div><!--c--><p>y</p>", .context = "textarea" },
};

fn atBoundaries() !void {
    const browser = try dom_dump.openPage();
    defer dom_dump.closePage(browser);
    const document = browser.current_context.?.document_instance orelse return error.NoDocument;
    for (boundaries) |case| _ = try hold(document, case);
}

test "parse2: a content run ends and starts where the tree builder's state allows it" {
    try onFreshThread(atBoundaries);
}

/// Mostly well-nested simple markup, broken at random by what a run does not take.
fn randomMarkup(random: std.Random, allocator: Allocator, out: *std.ArrayList(u8)) !void {
    const flow = [_][]const u8{ "div", "section", "ul", "ol", "dl", "table", "p", "h2", "blockquote" };
    const phrasing = [_][]const u8{ "span", "a", "b", "i", "em", "code", "small", "strong", "u" };
    const items = [_][]const u8{ "li", "li", "dt", "dd" };
    const texts = [_][]const u8{ "x", "some words", " ", "\n  ", "&amp;", "&mdash; y", "\u{e9}\u{4e2d}", "a &lt; b" };
    const attributes = [_][]const u8{ "", "", "", " class=\"a b\"", " id=q", " title='t &amp; u'", " data-n=\"1\" hidden", "\n class=\"c\"" };
    const breaks = [_][]const u8{
        "<img src=x>",         "<!--c-->",                      "</p>",                       "</div>",                "<input>",          "<svg><g/></svg>",    "&copy z",            "\r\n",     "\x00",        "<tr>",     "<td>",      "<li>",
        "</b>",                "</a>",                          "<select>",                   "</select>",             "<form>",           "</form>",            "<template>",         "</table>", "<frameset>",  "<button>", "</button>", "<nobr>",
        "<option>",            "<caption>",                     "</caption>",                 "<div class=a class=b>", "<br/>",            "<hr>",               "<script>s</script>", "</br>",    "<h1>",        "</tr>",    "<my-el>",   "<b is=x-y>",
        "<input type=hidden>", "<input type=checkbox checked>", "<input type=radio checked>", "<input type=IMAGE>",    "<label>x</label>", "<button>x</button>", "<label>",            "</label>", "<img alt=x>", "<object>", "</object>", "<ruby><rt>",
        "<math><mi>",          "</math>",                       "<textarea>t</textarea>",     "<DIV Title=X>",         "<",                "</",                 "&",                  "<p",       "<colgroup>",
    };
    var open: [24][]const u8 = undefined;
    var depth: usize = 0;
    for (0..random.intRangeAtMost(usize, 2, 40)) |_| {
        switch (random.intRangeLessThan(u8, 0, 20)) {
            0...7 => if (depth < open.len) {
                const parent = if (depth > 0) open[depth - 1] else "body";
                const eql = std.mem.eql;
                const tag = if (eql(u8, parent, "ul") or eql(u8, parent, "ol"))
                    "li"
                else if (eql(u8, parent, "dl"))
                    (if (random.boolean()) "dt" else "dd")
                else if (eql(u8, parent, "table"))
                    (if (random.boolean()) "tr" else "tbody")
                else if (eql(u8, parent, "tbody"))
                    "tr"
                else if (eql(u8, parent, "tr"))
                    (if (random.boolean()) "td" else "th")
                else if (random.intRangeLessThan(u8, 0, 8) == 0)
                    items[random.intRangeLessThan(usize, 0, items.len)]
                else if (random.boolean())
                    flow[random.intRangeLessThan(usize, 0, flow.len)]
                else
                    phrasing[random.intRangeLessThan(usize, 0, phrasing.len)];
                try out.print(allocator, "<{s}{s}>", .{ tag, attributes[random.intRangeLessThan(usize, 0, attributes.len)] });
                open[depth] = tag;
                depth += 1;
            },
            8...12 => if (depth > 0) {
                depth -= 1;
                try out.print(allocator, "</{s}>", .{open[depth]});
            },
            13...17 => try out.appendSlice(allocator, texts[random.intRangeLessThan(usize, 0, texts.len)]),
            else => try out.appendSlice(allocator, breaks[random.intRangeLessThan(usize, 0, breaks.len)]),
        }
    }
    while (depth > 0 and random.intRangeLessThan(u8, 0, 8) != 0) {
        depth -= 1;
        try out.print(allocator, "</{s}>", .{open[depth]});
    }
}

/// `input` through the live parser (document.write), in one write and in random pieces, with
/// content runs and token by token: the dumps equal. What the runs took of the whole write.
fn holdWritten(document: *runtime.Instance, input: []const u8, random: std.Random) !Counts {
    var counts: Counts = .{};
    const token_by_token = try dom_dump.write(testing.allocator, document, input, .{ .content_runs = false });
    defer testing.allocator.free(token_by_token);
    const with_runs = try dom_dump.write(testing.allocator, document, input, .{ .counts = &counts });
    defer testing.allocator.free(with_runs);
    try same(input, "one document.write", token_by_token, with_runs);
    const in_pieces = try dom_dump.write(testing.allocator, document, input, .{ .pieces = random });
    defer testing.allocator.free(in_pieces);
    try same(input, "document.write in pieces", token_by_token, in_pieces);
    return counts;
}

fn written() !void {
    const browser = try dom_dump.openPage();
    defer dom_dump.closePage(browser);
    const document = browser.current_context.?.document_instance orelse return error.NoDocument;
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x5eed_d0c5);
    const random = prng.random();
    {
        var posts: std.ArrayList(u8) = .empty;
        defer posts.deinit(testing.allocator);
        try posts.appendSlice(testing.allocator, "<!doctype html><body>");
        for (0..20) |_| try posts.appendSlice(testing.allocator, post);
        const counts = try holdWritten(document, posts.items, random);
        // The last post's "\n" ends the input: more text may come.
        try expectAtLeast(20 * 22 - 1 - 2 * counts.runs, counts.nodes);
        try expectAtLeast(counts.runs, 6);
    }
    for (boundaries) |case| if (case.context == null) {
        _ = try holdWritten(document, case.data, random);
    };
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(testing.allocator);
    var total: Counts = .{};
    const inputs = 400;
    for (0..inputs) |_| {
        input.clearRetainingCapacity();
        if (random.boolean()) try input.appendSlice(testing.allocator, "<!doctype html>");
        try randomMarkup(random, testing.allocator, &input);
        const counts = try holdWritten(document, input.items, random);
        total.runs += counts.runs;
        total.nodes += counts.nodes;
    }
    try testing.expect(total.nodes > 4 * inputs);
}

test "parse2: the live parser takes content runs, in one document.write or in pieces, and builds the token-by-token DOM" {
    try onFreshThread(written);
}

/// What page script sees of a run: the records a MutationObserver gets are one an insertion,
/// in tree order, as for a parser that inserts each node at its token; a node a run made has
/// the interface, the attributes and the event handlers its start tag gives it.
fn observed() !void {
    const browser = try dom_dump.openPage();
    defer dom_dump.closePage(browser);
    const page = browser.current_context.?;
    const result = try page.evaluateScriptToString(
        \\(() => {
        \\  const markup = '<div id=a class="x y"><p>one <b onclick="this.hit = 1">two</b> &amp; three</p><ul><li>i</li><li>j</li></ul></div>' +
        \\    '<table><tr><td>c</td></tr></table>';
        \\  const text = '<!doctype html><html><head></head><body>' + markup + '</body></html>';
        \\  const order = (d) => {
        \\    const out = [];
        \\    const walk = (n) => { for (const c of n.childNodes) { out.push(n.nodeName + '>' + c.nodeName); walk(c); } };
        \\    walk(d);
        \\    return out.join(' ');
        \\  };
        \\  const write = (observe) => {
        \\    const d = document.implementation.createHTMLDocument('');
        \\    d.open();
        \\    const o = observe ? new MutationObserver(() => {}) : null;
        \\    if (o) o.observe(d, { childList: true, subtree: true });
        \\    d.write(text);
        \\    d.close();
        \\    return [d, o && o.takeRecords()];
        \\  };
        \\  const [plain] = write(false);
        \\  const [seen, records] = write(true);
        \\  const parsed = new DOMParser().parseFromString(text, 'text/html');
        \\  const heard = records.map((r) => r.addedNodes.length === 1 && r.removedNodes.length === 0 ? r.target.nodeName + '>' + r.addedNodes[0].nodeName : '?').join(' ');
        \\  const b = plain.querySelector('b');
        \\  b.click();
        \\  return [heard === order(seen), plain.isEqualNode(seen), plain.isEqualNode(parsed), order(plain) === order(parsed),
        \\    b.hit, b.constructor === HTMLElement, plain.getElementById('a').classList.length, plain.querySelectorAll('li').length,
        \\    plain.querySelector('table').rows[0].cells.length, plain.getElementById('a').ownerDocument === plain].join('|');
        \\})()
    , testing.allocator);
    defer testing.allocator.free(result);
    try testing.expectEqualStrings("true|true|true|true||true|2|2|1|true", result);
}

test "parse2: a MutationObserver hears a content run's insertions one node at a time" {
    try onFreshThread(observed);
}

/// A run tells nobody that it pushed an element or popped it, so none of its kinds may have
/// steps that wait for that (dom.finish_parsing_children).
fn audited() !void {
    const browser = try dom_dump.openPage();
    defer dom_dump.closePage(browser);
    try testing.expect(dom.finish_parsing_children.hasSteps("option"));
    for (parser.fast_fragment.supported_names) |name| {
        if (!dom.finish_parsing_children.hasSteps(name)) continue;
        std.log.err("{s} has steps for the parser's pop: a content run would skip them", .{name});
        return error.KindNotAudited;
    }
}

test "parse2: no element kind a content run takes has steps when the parser pushes or pops it" {
    try onFreshThread(audited);
}

const contexts = [_]?[]const u8{ null, null, null, "div", "body", "ul", "table", "tr", "td", "template", "p", "select", "svg desc" };

fn randomInputs() !void {
    const browser = try dom_dump.openPage();
    defer dom_dump.closePage(browser);
    const document = browser.current_context.?.document_instance orelse return error.NoDocument;
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x5eed_c0de);
    const random = prng.random();
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(testing.allocator);
    var total: Counts = .{};
    var differing: usize = 0;
    const inputs = 1000;
    for (0..inputs) |_| {
        input.clearRetainingCapacity();
        if (random.boolean()) try input.appendSlice(testing.allocator, "<!doctype html>");
        try randomMarkup(random, testing.allocator, &input);
        const counts = hold(document, .{ .data = input.items, .context = contexts[random.intRangeLessThan(usize, 0, contexts.len)] }) catch |err| switch (err) {
            error.DomDiffers => {
                differing += 1;
                if (differing == 4) return err;
                continue;
            },
            else => return err,
        };
        total.runs += counts.runs;
        total.nodes += counts.nodes;
    }
    try testing.expectEqual(@as(usize, 0), differing);
    // The fuzzer reaches the runs: a few of them in most inputs, with nodes in them.
    try testing.expect(total.runs > inputs);
    try testing.expect(total.nodes > 4 * inputs);
}

test "parse2: content runs build the token-by-token DOM for a thousand random inputs and contexts" {
    try onFreshThread(randomInputs);
}

/// `script`, a function's body, in a page: the text it returns.
fn answer(browser: *@import("browser").Browser, script: []const u8) ![]u8 {
    const whole = try std.fmt.allocPrint(testing.allocator, "(() => {{\n{s}\n}})()", .{script});
    defer testing.allocator.free(whole);
    return browser.current_context.?.evaluateScriptToString(whole, testing.allocator);
}

/// A shadow root keeps its elements by their IDs whether a document holds it or not (DOM 4.2.4 "getElementById()", GitHub #1615). The parser meets one that no
/// document holds in what setHTMLUnsafe() is given and in the content of a template, and what it takes in runs there is found like the rest. The answers are
/// Chrome 159's.
fn foundInShadowRoots() !void {
    const browser = try dom_dump.openPage();
    defer dom_dump.closePage(browser);
    const result = try answer(browser,
        \\  const out = [], text = n => n ? n.localName + '(' + n.textContent + ')' : String(n);
        \\  const card = (s, inner = '') => '<section><template shadowrootmode=open shadowrootclonable><div><p id=x class=k>' + s + '</p>' +
        \\    '<ul><li id=y><b id=x>two</b></li></ul><em aria-labelledby=y>e</em></div>' + inner + '<p id=x>last</p></template></section>';
        \\  const ask = (name, host) => {
        \\    const r = host.shadowRoot, k = r.querySelector('.k'), at = k.parentNode;
        \\    const said = [text(r.getElementById('x')), text(r.querySelector('#x')), r.querySelectorAll('#x').length, text(r.querySelector('li#y b')), r.querySelector('em').ariaLabelledByElements.map(text)];
        \\    k.remove();
        \\    said.push('without it', text(r.getElementById('x')), r.querySelectorAll('#x').length);
        \\    at.prepend(k);
        \\    k.id = 'z';
        \\    said.push('renamed', text(r.getElementById('z')), text(r.getElementById('x')));
        \\    k.id = 'x';
        \\    out.push(name + ': ' + said.join(' '));
        \\  };
        \\  const box = document.body.appendChild(document.createElement('div')), away = document.createElement('div');
        \\  box.setHTMLUnsafe(card('set'));
        \\  ask('setHTMLUnsafe()', box.firstChild);
        \\  away.setHTMLUnsafe(card('away'));
        \\  ask('in no document', away.firstChild);
        \\  box.replaceChildren(away.firstChild);
        \\  ask('then in the page', box.firstChild);
        \\  box.setHTMLUnsafe(card('outer', card('inner')));
        \\  ask('a root', box.firstChild);
        \\  ask('and one in it', box.firstChild.shadowRoot.querySelector('section'));
        \\  away.setHTMLUnsafe('<template>' + card('content') + '</template>');
        \\  const content = away.firstChild.content;
        \\  ask('the content of a template', content.firstChild);
        \\  box.replaceChildren(content.cloneNode(true));
        \\  ask('its clone', box.firstChild);
        \\  // A page that is still being parsed, of which a script has the shadow root already.
        \\  const page = document.body.appendChild(document.createElement('iframe')).contentDocument;
        \\  page.open();
        \\  page.write('<!doctype html><body><template id=t><section><template shadowrootmode=open><div class=w><input id=a>');
        \\  const root = page.getElementById('t').content.firstChild.shadowRoot, w = root.querySelector('.w'), lists = [w.getElementsByTagName('p'), w.children];
        \\  const now = () => [lists.map(l => l.length), ['x', 'y', 'v', 'a'].map(id => text(root.getElementById(id)))].join(' ');
        \\  const observer = new MutationObserver(() => {}), written = [now()];
        \\  observer.observe(w, { childList: true, subtree: true });
        \\  page.write('<p id=x>one <b>b</b></p><ul><li id=y>i</li></ul>');
        \\  written.push(now(), 'records ' + observer.takeRecords().length);
        \\  observer.disconnect();
        \\  page.write('<p id=v>three</p>');
        \\  written.push(now());
        \\  page.write('</div></template></section></template><p id=x>of the page</p>');
        \\  page.close();
        \\  out.push('written: ' + written.join(', then ') + ', ' + text(page.getElementById('x')));
        \\  return out.join('\n');
    );
    defer testing.allocator.free(result);
    try testing.expectEqualStrings(
        \\setHTMLUnsafe(): p(set) p(set) 3 b(two) li(two) without it b(two) 2 renamed p(set) b(two)
        \\in no document: p(away) p(away) 3 b(two) li(two) without it b(two) 2 renamed p(away) b(two)
        \\then in the page: p(away) p(away) 3 b(two) li(two) without it b(two) 2 renamed p(away) b(two)
        \\a root: p(outer) p(outer) 3 b(two) li(two) without it b(two) 2 renamed p(outer) b(two)
        \\and one in it: p(inner) p(inner) 3 b(two) li(two) without it b(two) 2 renamed p(inner) b(two)
        \\the content of a template: p(content) p(content) 3 b(two) li(two) without it b(two) 2 renamed p(content) b(two)
        \\its clone: p(content) p(content) 3 b(two) li(two) without it b(two) 2 renamed p(content) b(two)
        \\written: 0,1 null,null,null,input(), then 1,3 p(one b),li(i),null,input(), then records 7, then 2,4 p(one b),li(i),p(three),input(), p(of the page)
    , result);
}

test "parse2: an ID finds its element in a shadow root that no document held when the parser filled it (#1615)" {
    try onFreshThread(foundInShadowRoots);
}

/// What else hears of a node that comes into such a tree: the slots and what is assigned to them, components defined before and after, the shadow root's own
/// style sheet, lists that a script holds, and the slotchange events. The answers are Chrome 159's.
fn heardInShadowRoots() !void {
    const browser = try dom_dump.openPage();
    defer dom_dump.closePage(browser);
    const result = try answer(browser,
        \\  const out = [], text = n => n.nodeType === 1 ? n.localName + '(' + n.textContent + ')' : n.nodeName;
        \\  customElements.define('x-early', class extends HTMLElement { constructor() { super(); this.made = 1; } connectedCallback() { this.on = (this.on || 0) + 1; } });
        \\  const card = s => '<section><template shadowrootmode=open shadowrootclonable><style>.k { width: 7px } ::slotted(p) { width: 9px }</style>' +
        \\    '<div><p class=k>' + s + '</p><ul><li><x-early><i>in</i></x-early></li></ul><b><x-late-' + s + '><i>in</i></x-late-' + s + '></b></div>' +
        \\    '<slot><p>fallback <u>u</u></p></slot><slot name=a><p>none</p></slot><slot name=b><p>still <u>b</u></p></slot></template><p>light <b>b</b></p><p slot=a>named</p>text</section>';
        \\  const ask = (name, host) => {
        \\    const r = host.shadowRoot, d = r.querySelector('div'), early = r.querySelector('x-early'), late = d.lastChild.firstChild, was = late.matches(':defined');
        \\    if (!customElements.get(late.localName)) customElements.define(late.localName, class extends HTMLElement { constructor() { super(); this.made = 1; } });
        \\    const p = d.getElementsByTagName('p'), held = [p.length, d.children.length];
        \\    d.append(document.createElement('p'));
        \\    held.push(p.length, d.children.length);
        \\    d.lastChild.remove();
        \\    out.push(name + ': ' + [...r.querySelectorAll('slot')].map(s => s.name + '[' + s.assignedNodes({ flatten: true }).map(text) + ']').join(' ') +
        \\      ' ' + [...host.children].map(c => c.assignedSlot && c.assignedSlot.name === (c.slot || '')) + ' early ' + [early.made, early.on] + ' late ' + [was, late.matches(':defined'), late.made] +
        \\      ' style ' + [getComputedStyle(d.firstChild).width, getComputedStyle(host.children[0]).width, r.styleSheets.length] + ' lists ' + [...held, p.length, d.children.length]);
        \\  };
        \\  const box = document.body.appendChild(document.createElement('div')), away = document.createElement('div');
        \\  box.setHTMLUnsafe(card('set'));
        \\  ask('setHTMLUnsafe()', box.firstChild);
        \\  away.setHTMLUnsafe(card('away'));
        \\  ask('in no document', away.firstChild);
        \\  box.replaceChildren(away.firstChild);
        \\  ask('then in the page', box.firstChild);
        \\  away.setHTMLUnsafe('<template>' + card('content') + '</template>');
        \\  const content = away.firstChild.content;
        \\  ask('the content of a template', content.firstChild);
        \\  box.replaceChildren(content);
        \\  ask('then in the page', box.firstChild);
        \\  box.setHTMLUnsafe('<section><template shadowrootmode=open><slot></slot><slot name=a><p>fallback</p></slot></template><p>one</p></section>');
        \\  globalThis.changes = [];
        \\  box.firstChild.shadowRoot.addEventListener('slotchange', e => changes.push(e.target.name + '!'));
        \\  return out.join('\n');
    );
    defer testing.allocator.free(result);
    try testing.expectEqualStrings(
        \\setHTMLUnsafe(): [p(light b),#text] a[p(named)] b[p(still b)] true,true early 1,1 late false,true,1 style 7px,9px,1 lists 1,3,2,4,1,3
        \\in no document: [p(light b),#text] a[p(named)] b[p(still b)] true,true early 1, late false,false, style ,,0 lists 1,3,2,4,1,3
        \\then in the page: [p(light b),#text] a[p(named)] b[p(still b)] true,true early 1,1 late true,true,1 style 7px,9px,1 lists 1,3,2,4,1,3
        \\the content of a template: [p(light b),#text] a[p(named)] b[p(still b)] true,true early , late false,false, style ,,0 lists 1,3,2,4,1,3
        \\then in the page: [p(light b),#text] a[p(named)] b[p(still b)] true,true early 1,1 late true,true,1 style 7px,9px,1 lists 1,3,2,4,1,3
    , result);
    try @import("loop_settle.zig").settle(browser);
    const changes = try answer(browser, "return changes.join(' ');");
    defer testing.allocator.free(changes);
    try testing.expectEqualStrings("a! !", changes);
}

test "parse2: slots, components, styles and lists have what a content run brings into a shadow root that no document holds" {
    try onFreshThread(heardInShadowRoots);
}

fn randomShadowRoots() !void {
    const browser = try dom_dump.openPage();
    defer dom_dump.closePage(browser);
    const document = browser.current_context.?.document_instance orelse return error.NoDocument;
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x5eed_1615);
    const random = prng.random();
    const one = try dom_dump.build(testing.allocator, document, .{ .data = "<section><template shadowrootmode=open><div><p id=q>x</template>y", .context = "div", .shadow_roots = true }, .site);
    defer testing.allocator.free(one);
    try testing.expect(std.mem.indexOf(u8, one, "#shadow-root") != null);
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(testing.allocator);
    var total: Counts = .{};
    const inputs = 400;
    for (0..inputs) |_| {
        input.clearRetainingCapacity();
        for (0..random.intRangeAtMost(usize, 1, 2)) |_| try input.appendSlice(testing.allocator, "<section><template shadowrootmode=open><div>");
        try randomMarkup(random, testing.allocator, &input);
        try input.appendSlice(testing.allocator, "</template>");
        try randomMarkup(random, testing.allocator, &input);
        const counts = try hold(document, .{ .data = input.items, .context = ([_]?[]const u8{ null, "div", "body", "template" })[random.intRangeLessThan(usize, 0, 4)], .shadow_roots = true });
        total.runs += counts.runs;
        total.nodes += counts.nodes;
    }
    try testing.expect(total.runs > inputs);
    try testing.expect(total.nodes > 4 * inputs);
}

test "parse2: content runs build the token-by-token DOM in random shadow roots, and every ID there finds its first element (#1615)" {
    try onFreshThread(randomShadowRoots);
}
