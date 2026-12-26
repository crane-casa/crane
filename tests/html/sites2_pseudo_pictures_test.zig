//! The pictures that a sheet gives to a pseudo-element are asked for when the pseudo-element has a box, and only then (GitHub #1412).
//!
//! CSS Values 4, 4.5.4 fetches a style image where a style uses it, and CSS Pseudo-Elements 4 gives most of them properties that
//! take one: ::before and ::after every property, a mask among them (CSS Masking 1, 7.1: "all elements"), ::marker `content`,
//! ::first-line and ::first-letter a background, and what a control, a details and the top layer draw every property again.
//! Crane asked for what ::before and ::after have as a background, a border, a cursor and content, and for nothing else: an icon
//! that takes the color of its text - `mask` on a ::before, the usual way to make one - was in no request and in no list of them.
//!
//! What each row wants was asked of Chrome 160 and Firefox 162, which agree but where a row says so.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const dom = @import("dom");
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");
const resource_loading = dom.style.engine.resource_loading;

const Page = helpers.Page;

fn documentOf(page: Page) *runtime.Instance {
    return page.browser.current_context.?.document_instance.?;
}

fn stateOf(page: Page) !*resource_loading.State {
    const engine = dom.style.hooks.engineOf(documentOf(page)) orelse return error.NoStyleEngine;
    return engine.resourceState() orelse error.NoSelection;
}

/// Whether the page's styles asked for the picture, or the document of SVG's, whose data: URL ends with `,<name>`.
fn asked(page: Page, name: []const u8) !bool {
    const state = try stateOf(page);
    inline for (.{ &state.cache.entries, &state.svg.entries }) |entries| {
        var keys = entries.keyIterator();
        while (keys.next()) |key| {
            const comma = std.mem.lastIndexOfScalar(u8, key.url, ',') orelse continue;
            if (std.mem.eql(u8, key.url[comma + 1 ..], name)) return true;
        }
    }
    return false;
}

const Row = struct {
    /// The picture's name, and in `css` where a `$` stands.
    name: []const u8,
    css: []const u8,
    html: []const u8,
    want: bool = true,
};

/// `$` is `url(data:image/gif,<name>)`, and `@` the same with a fragment, which names an element of a document of SVG's.
const rows = [_]Row{
    // ::before and ::after: whatever an element of theirs could have.
    .{ .name = "before-mask", .css = ".b1::before { content: ''; display: block; mask: $ }", .html = "<div class=b1>x</div>" },
    .{ .name = "after-mask", .css = ".b2::after { content: ''; -webkit-mask-image: $ }", .html = "<div class=b2>x</div>" },
    // (Chrome asks for the document of a clip path, a filter and a mask's element of the element alone, Firefox here too.)
    .{ .name = "before-clip", .css = ".b3::before { content: ''; clip-path: @ }", .html = "<div class=b3>x</div>" },
    .{ .name = "before-filter", .css = ".b4::before { content: ''; filter: @ }", .html = "<div class=b4>x</div>" },
    .{ .name = "contents-around", .css = ".b5 { display: contents } .b5::before { content: ''; mask: $ }", .html = "<div class=b5>x</div>" },
    .{ .name = "no-content", .css = ".b6::before { mask: $ }", .html = "<div class=b6>x</div>", .want = false },
    .{ .name = "no-display", .css = ".b7::before { content: ''; display: none; mask: $ }", .html = "<div class=b7>x</div>", .want = false },
    .{ .name = "none-around", .css = ".b8 { display: none } .b8::before { content: ''; mask: $ }", .html = "<div class=b8>x</div>", .want = false },

    // ::first-line: a block container's, which a line box of a block in it may be (CSS Pseudo-Elements 4, 2.1.1).
    .{ .name = "line-block", .css = ".l1::first-line { background-image: $ }", .html = "<div class=l1>x</div>" },
    .{ .name = "line-inline-block", .css = ".l2 { display: inline-block } .l2::first-line { background-image: $ }", .html = "<span class=l2>x</span>" },
    .{ .name = "line-cell", .css = ".l3::first-line { background-image: $ }", .html = "<table><tr><td class=l3>x</table>" },
    .{ .name = "line-item", .css = ".l4::first-line { background-image: $ }", .html = "<ul><li class=l4>x</ul>" },
    // (Firefox does not ask here.)
    .{ .name = "line-block-inside", .css = ".l5::first-line { background-image: $ }", .html = "<div class=l5><p>x</p></div>" },
    .{ .name = "line-inline", .css = ".l6::first-line { background-image: $ }", .html = "<span class=l6>x</span>", .want = false },
    .{ .name = "line-flex", .css = ".l7 { display: flex } .l7::first-line { background-image: $ }", .html = "<div class=l7>x</div>", .want = false },
    .{ .name = "line-none", .css = ".l8 { display: none } .l8::first-line { background-image: $ }", .html = "<div class=l8>x</div>", .want = false },
    .{ .name = "line-mask", .css = ".l9::first-line { mask: $ }", .html = "<div class=l9>x</div>", .want = false },

    // ::first-letter: where there is a letter.
    .{ .name = "letter", .css = ".t1::first-letter { background-image: $ }", .html = "<p class=t1>x</p>" },
    .{ .name = "letter-border", .css = ".t2::first-letter { border: 1px solid; border-image: $ 1 }", .html = "<p class=t2>x</p>" },
    // (Firefox does not ask here.)
    .{ .name = "letter-block-inside", .css = ".t3::first-letter { background-image: $ }", .html = "<div class=t3><p>x</p></div>" },
    .{ .name = "letter-empty", .css = ".t4::first-letter { background-image: $ }", .html = "<p class=t4> </p>", .want = false },
    .{ .name = "letter-inline", .css = ".t5::first-letter { background-image: $ }", .html = "<span class=t5>x</span>", .want = false },
    .{ .name = "letter-flex", .css = ".t6 { display: flex } .t6::first-letter { background-image: $ }", .html = "<div class=t6>x</div>", .want = false },
    .{ .name = "letter-mask", .css = ".t7::first-letter { mask: $ }", .html = "<p class=t7>x</p>", .want = false },

    // ::marker: a list item's, whose properties have `content` among them, and no background.
    .{ .name = "marker", .css = ".m1::marker { content: $ }", .html = "<ul><li class=m1>x</ul>" },
    .{ .name = "marker-item", .css = ".m2 { display: list-item } .m2::marker { content: $ }", .html = "<div class=m2>x</div>" },
    .{ .name = "marker-block", .css = ".m3::marker { content: $ }", .html = "<div class=m3>x</div>", .want = false },
    .{ .name = "marker-none", .css = ".m4 { display: none } .m4::marker { content: $ }", .html = "<ul><li class=m4>x</ul>", .want = false },
    .{ .name = "marker-background", .css = ".m5::marker { background-image: $ }", .html = "<ul><li class=m5>x</ul>", .want = false },

    // What a control draws.
    .{ .name = "placeholder", .css = ".c1::placeholder { background-image: $ }", .html = "<input class=c1 placeholder=x>" },
    .{ .name = "placeholder-area", .css = ".c2::placeholder { background-image: $ }", .html = "<textarea class=c2 placeholder=x></textarea>" },
    .{ .name = "placeholder-hidden", .css = ".c3::placeholder { background-image: $ }", .html = "<input class=c3 placeholder=x value=y>", .want = false },
    .{ .name = "file-button", .css = ".c4::file-selector-button { background-image: $ }", .html = "<input class=c4 type=file>" },
    .{ .name = "file-button-mask", .css = ".c5::file-selector-button { mask: $ }", .html = "<input class=c5 type=file>" },
    .{ .name = "text-button", .css = ".c6::file-selector-button { background-image: $ }", .html = "<input class=c6>", .want = false },
    // (Nobody has read such a rule before it is asked for its picture.)
    .{ .name = "placeholder-variable", .css = ".c7 { --picture: $ } .c7::placeholder { background: var(--picture) }", .html = "<input class=c7 placeholder=x>" },

    // The top layer and a details.
    .{ .name = "backdrop", .css = "#d1::backdrop { background-image: $ }", .html = "<dialog id=d1>x</dialog>" },
    .{ .name = "backdrop-popover", .css = "#d2::backdrop { background-image: $ }", .html = "<div id=d2 popover>x</div>" },
    .{ .name = "backdrop-closed", .css = "#d3::backdrop { background-image: $ }", .html = "<dialog id=d3>x</dialog>", .want = false },
    .{ .name = "backdrop-beside", .css = "#d4::backdrop { background-image: $ }", .html = "<dialog id=d4 open>x</dialog>", .want = false },
    .{ .name = "details-open", .css = ".e1::details-content { background-image: $ }", .html = "<details class=e1 open><summary>s</summary>x</details>" },
    .{ .name = "details-closed", .css = ".e2::details-content { background-image: $ }", .html = "<details class=e2><summary>s</summary>x</details>" },
    .{ .name = "details-other", .css = ".e3::details-content { background-image: $ }", .html = "<div class=e3>x</div>", .want = false },

    .{ .name = "selection", .css = ".s1::selection { background-image: $ }", .html = "<p class=s1>x</p>", .want = false },
};

/// `rows`' sheet or markup, in one text.
const all_css = whole("css");
const all_html = whole("html");

fn whole(comptime field: []const u8) []const u8 {
    @setEvalBranchQuota(200_000);
    var out: []const u8 = "";
    for (rows) |row| {
        for (@field(row, field)) |c| {
            const piece: []const u8 = switch (c) {
                '$' => "url(data:image/gif," ++ row.name ++ ")",
                '@' => "url(data:image/svg+xml," ++ row.name ++ "#x)",
                else => &[_]u8{c},
            };
            out = out ++ piece;
        }
        out = out ++ "\\n";
    }
    return out;
}

fn eachHasItsPicture() !void {
    const page = try Page.open();
    defer page.close();
    try page.run("document.head.append(Object.assign(document.createElement('style'), { textContent: `" ++ all_css ++ "` }));");
    try page.run("document.body.innerHTML = `" ++ all_html ++ "`; d1.showModal(); d2.showPopover();");
    try page.settle();
    var wrong: usize = 0;
    for (rows) |row| if (try asked(page, row.name) != row.want) {
        std.debug.print("{s}: {s}\n", .{ row.name, if (row.want) "its picture is not asked for" else "a picture that nothing shows is asked for" });
        wrong += 1;
    };
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "a picture that a rule gives a pseudo-element is asked for where it has a box (GitHub #1412)" {
    try helpers.onFreshThread(eachHasItsPicture);
}

/// `change` in a task of its own, with all that it brings.
fn after(page: Page, change: []const u8) !void {
    var buffer: [1024]u8 = undefined;
    try page.run(try std.fmt.bufPrint(&buffer, "setTimeout(() => {{ {s}; }}, 0);", .{change}));
    try page.settle();
}

fn missingAfter(page: Page, change: []const u8, name: []const u8) !usize {
    if (try asked(page, name)) return 0;
    std.debug.print("after {s}: {s} is not asked for\n", .{ change, name });
    return 1;
}

fn eachComesWithItsBox() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = `<style>
        \\.icon::before { content: ''; mask: url(data:image/gif,mask) }
        \\.line::first-line { background-image: url(data:image/gif,line) }
        \\.letter::first-letter { background-image: url(data:image/gif,letter) }
        \\.inside::first-letter { background-image: url(data:image/gif,inside) }
        \\.item::marker { content: url(data:image/gif,item) }
        \\#field::placeholder { background-image: url(data:image/gif,placeholder) }
        \\#named::placeholder { background-image: url(data:image/gif,named) }
        \\#dialog::backdrop { background-image: url(data:image/gif,backdrop) }
        \\</style>`;
        \\document.body.innerHTML = '<p id=one>x</p><p id=empty class=letter></p><div id=around class=inside><p><b id=deep></b></p></div><ul><li id=item>x</ul><input id=field placeholder=x value=y><input id=named><dialog id=dialog>x</dialog><details id=details><summary>s</summary>x</details>';
    );
    try page.settle();
    inline for (.{ "mask", "line", "letter", "inside", "item", "placeholder", "named", "backdrop" }) |name| {
        if (try asked(page, name)) std.debug.print("{s} is asked for before it is shown\n", .{name});
        try testing.expect(!try asked(page, name));
    }
    var missing: usize = 0;
    inline for (.{
        .{ "one.className = 'icon'", "mask" },
        .{ "one.className = 'line'", "line" },
        // The text comes to an element that had its style: nobody makes the style again.
        .{ "empty.append('x')", "letter" },
        .{ "deep.append('x')", "inside" },
        .{ "item.className = 'item'", "item" },
        .{ "field.value = ''", "placeholder" },
        .{ "named.setAttribute('placeholder', 'x')", "named" },
        .{ "dialog.showModal()", "backdrop" },
    }) |change| {
        try after(page, change[0]);
        missing += try missingAfter(page, change[0], change[1]);
    }
    // A sheet that comes later, for elements whose own styles stay as they are: a rule for a pseudo-element that others are for too, and the
    // first one for another.
    inline for (.{ .{ "#one::first-letter", "late" }, .{ "#details::details-content", "contents" } }) |rule| {
        try after(page, "document.head.append(Object.assign(document.createElement('style'), { textContent: '" ++ rule[0] ++ " { background-image: url(data:image/gif," ++ rule[1] ++ ") }' }))");
        missing += try missingAfter(page, "a sheet with a rule for " ++ rule[0], rule[1]);
    }
    try testing.expectEqual(@as(usize, 0), missing);
}

test "a pseudo-element that comes to have a box asks for its picture then (GitHub #1412)" {
    try helpers.onFreshThread(eachComesWithItsBox);
}

/// A page with a list, two fields, a details element and a picture that it asked for, and which was laid out and changed since: `sheet(text)` brings it a style sheet,
/// `gone(word)` takes those with the word.
fn openWithPicture(comptime rule: []const u8) !Page {
    const page = try Page.open();
    errdefer page.close();
    try page.run("document.head.innerHTML = '<style>#pic { background-image: url(data:image/gif,pic) } " ++ rule ++ "</style>'; " ++
        "document.body.innerHTML = '<p id=pic>x</p><p id=one>x</p><ul><li id=item>x</ul><details id=details open><summary>s</summary>x</details><input id=field placeholder=x><input id=file type=file>'; " ++
        "globalThis.sheet = (text) => { document.head.append(Object.assign(document.createElement('style'), { textContent: text })); }; " ++
        "globalThis.gone = (word) => { for (const s of [...document.querySelectorAll('style')]) if (s.textContent.includes(word)) s.remove(); };");
    try page.settle();
    try testing.expect(try asked(page, "pic"));
    // (The first layout asks for the styles of pseudo-elements itself, and their elements are looked at with the next change.)
    try after(page, "document.body.offsetHeight; document.body.append(document.createElement('p'))");
    try testing.expectEqual(@as(usize, 0), (try stateOf(page)).touched.items.len);
    return page;
}

/// A script brings the first rule of the page's that gives such a pseudo-element a picture, and measures behind it at once: in a document that declares
/// a transition that brings every style up to date before the task is over, and the element's own is the one it was.
fn eachComesWithASheetThatIsRead() !void {
    var missing: usize = 0;
    inline for (.{ "", "#pic { transition: color 1s }" }) |rule| {
        inline for (.{
            .{ "sheet('#one::first-letter { background-image: url(data:image/gif,letter) }'); one.offsetWidth", "letter" },
            .{ "document.styleSheets[0].insertRule('#one::first-line { background-image: url(data:image/gif,line) }'); one.offsetWidth", "line" },
            .{ "sheet('#item::marker { content: url(data:image/gif,marker) }'); item.offsetWidth", "marker" },
            .{ "sheet('#field::placeholder { background-image: url(data:image/gif,placeholder) }'); pic.offsetWidth", "placeholder" },
            .{ "sheet('#file::file-selector-button { background-image: url(data:image/gif,button) }'); document.getAnimations()", "button" },
            .{ "const s = new CSSStyleSheet(); s.replaceSync('#details::details-content { background-image: url(data:image/gif,contents) }'); document.adoptedStyleSheets = [s]; details.offsetWidth", "contents" },
        }) |change| {
            const page = try openWithPicture(rule);
            defer page.close();
            try after(page, change[0]);
            const one = try missingAfter(page, change[0], change[1]);
            if (one != 0) std.debug.print("    with {s}\n", .{if (rule.len == 0) "no transition" else "a transition"});
            missing += one;
        }
        // Another one where the pseudo-element has one, and one again after a time with none.
        const page = try openWithPicture(rule);
        defer page.close();
        inline for (.{ "first", "another" }) |name| {
            const change = "sheet('#one::first-letter { background-image: url(data:image/gif," ++ name ++ ") }'); one.offsetWidth";
            try after(page, change);
            missing += try missingAfter(page, change, name);
        }
        try after(page, "gone('::first-letter'); one.offsetWidth");
        try after(page, "sheet('#one::first-letter { background-image: url(data:image/gif,again) }'); one.offsetWidth");
        missing += try missingAfter(page, "a time with none", "again");
    }
    try testing.expectEqual(@as(usize, 0), missing);
}

test "a sheet that a script brings, and reads the page behind, brings the picture of a pseudo-element (GitHub #1412)" {
    try helpers.onFreshThread(eachComesWithASheetThatIsRead);
}

fn eachComesWithItsWindow() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>@media (max-width: 600px) { #field::placeholder { background-image: url(data:image/gif,narrow) } #one::before { content: ""; mask: url(data:image/gif,mask) } }</style>';
        \\document.body.innerHTML = '<p id=one>x</p><input id=field placeholder=x>';
    );
    try page.settle();
    inline for (.{ "narrow", "mask" }) |name| try testing.expect(!try asked(page, name));
    try testing.expect(browser_mod.viewport.setOverride(page.browser.scope, page.browser.hostTraversableId().?, .{ .width = 500, .height = 600 }));
    try page.settle();
    var missing: usize = 0;
    inline for (.{ "narrow", "mask" }) |name| missing += try missingAfter(page, "the window has become narrow", name);
    try testing.expectEqual(@as(usize, 0), missing);
}

test "a rule that begins to hold with the width of the window brings its pictures (GitHub #1412)" {
    try helpers.onFreshThread(eachComesWithItsWindow);
}

/// The styles that one selection of every element read, on a page whose sheet has `rule` beside a picture for one element.
fn readsWith(comptime rule: []const u8) !usize {
    const page = try Page.open();
    defer page.close();
    try page.run("document.head.innerHTML = '<style>.pic { background-image: url(data:image/gif,pic) } " ++ rule ++ "</style>';");
    try page.run(
        \\let html = '<p class=pic>x</p><dialog id=dialog>x</dialog><details><summary>s</summary>x</details>';
        \\for (let i = 0; i < 50; i++) html += '<div><p>x</p></div><ul><li>x<li>y</ul><input placeholder=x><input type=file>';
        \\document.body.innerHTML = html;
        \\dialog.showModal();
    );
    try page.settle();
    try testing.expect(try asked(page, "pic"));
    // Every element is looked at again, with styles that stand.
    (try stateOf(page)).touchAll();
    (try stateOf(page)).invalidate();
    try page.settle();
    return resource_loading.lastSelectionReadsForTest(documentOf(page)) orelse error.NoSelection;
}

fn noPictureCostsNoRead() !void {
    const plain = try readsWith("");
    try testing.expect(plain > 300);
    // Rules for each of them, and no picture in any.
    try testing.expectEqual(plain, try readsWith("::first-line { color: red } ::first-letter { color: red } ::placeholder { color: red } ::file-selector-button { color: red } ::backdrop { color: red } ::details-content { color: red }"));
}

test "a page whose sheets give no such pseudo-element a picture reads no style for one (GitHub #1412)" {
    try helpers.onFreshThread(noPictureCostsNoRead);
}
