//! What a renderer reads of a page (GitHub #511; protocol 6.9 LayoutSource;
//! tmp/plans/geo-design.md 2.1): the flat tree with its pseudo-elements'
//! boxes, CSS's computed values typed, and a revision that moves with what
//! layout reads. dom.layout_source answers them from a real page's DOM and
//! style engine; these tests call its reads as a renderer does.
//!
//! RED before dom.layout_source (main c850e01ad): there is no
//! `dom.layout_source`.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const platform = @import("platform");
const dom = @import("dom");
const browser_mod = @import("browser");

const layout_source = dom.layout_source;
const LayoutNode = platform.LayoutNode;

const Page = struct {
    browser: *browser_mod.Browser,
    source: *layout_source.Source,

    fn open(html: []const u8) !Page {
        const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigate("about:blank", .window);
        const page = browser.current_context orelse return error.NoPage;
        try page.loadHTML(html, .{ .base_url = "about:blank" });
        const source = try testing.allocator.create(layout_source.Source);
        errdefer testing.allocator.destroy(source);
        const document = try instanceIn(browser, "document");
        source.* = .init(testing.allocator, document.ctx.browserScope() orelse return error.NoScope);
        return .{ .browser = browser, .source = source };
    }

    fn close(self: Page) void {
        self.source.deinit();
        testing.allocator.destroy(self.source);
        self.browser.deinit();
    }

    fn reads(self: Page) platform.LayoutSource {
        return self.source.layoutSource();
    }

    fn instance(self: Page, source: []const u8) !*runtime.Instance {
        return instanceIn(self.browser, source);
    }

    fn run(self: Page, source: []const u8) !void {
        const page = self.browser.current_context orelse return error.NoPage;
        try page.runScript(source);
    }

    fn id(self: Page, source: []const u8) !LayoutNode {
        return layout_source.nodeId(try self.instance(source));
    }

    fn children(self: Page, node: LayoutNode, out: []LayoutNode) []LayoutNode {
        const r = self.reads();
        const count = r.children(r.context, node, out.ptr, @intCast(out.len));
        return out[0..@min(count, out.len)];
    }

    fn style(self: Page, node: LayoutNode) !platform.LayoutStyle {
        const r = self.reads();
        var out: platform.LayoutStyle = .{};
        if (!r.style(r.context, node, &out)) return error.NoStyle;
        return out;
    }
};

/// The platform object `source` evaluates to; script keeps it alive.
fn instanceIn(browser: *browser_mod.Browser, source: []const u8) !*runtime.Instance {
    const held = try browser.evaluateScript(source);
    defer held.release();
    const realm = browser.getRealm() orelse return error.NoRealm;
    return engine.convertToPlatformObject(realm, held.borrow()) orelse error.NotAPlatformObject;
}

test "the flat tree: ::before first and ::after last, a host's shadow root, a slot's assigned nodes" {
    const page = try Page.open(
        \\<!doctype html><style>#p::before { content: "A" } #p::after { content: "B" "C" }</style>
        \\<body><p id=p>text<b>bold</b></p><div id=host><span id=light slot=s>light</span></div></body>
    );
    defer page.close();
    try page.run(
        \\const root = document.getElementById('host').attachShadow({ mode: 'open' });
        \\root.innerHTML = '<em id=inside>in</em><slot name=s></slot>';
        \\globalThis.inside = root.getElementById('inside');
        \\globalThis.slot = root.querySelector('slot');
    );
    const r = page.reads();
    var buffer: [8]LayoutNode = undefined;
    const p = try page.id("document.getElementById('p')");
    _ = try page.style(p);
    const kids = page.children(p, &buffer);
    try testing.expectEqual(@as(usize, 4), kids.len);
    try testing.expectEqual(platform.LayoutNodeKind.before, r.kind(r.context, kids[0]));
    try testing.expectEqual(platform.LayoutNodeKind.text, r.kind(r.context, kids[1]));
    try testing.expectEqual(platform.LayoutNodeKind.element, r.kind(r.context, kids[2]));
    try testing.expectEqual(platform.LayoutNodeKind.after, r.kind(r.context, kids[3]));
    try testing.expectEqualStrings("A", r.text(r.context, kids[0]).slice());
    try testing.expectEqualStrings("text", r.text(r.context, kids[1]).slice());
    try testing.expectEqualStrings("BC", r.text(r.context, kids[3]).slice());
    var ns: platform.LayoutNamespace = .other;
    try testing.expectEqualStrings("b", r.name(r.context, kids[2], &ns).slice());
    try testing.expectEqual(platform.LayoutNamespace.html, ns);
    // The host's flat-tree children are its shadow root's; the slot's, the
    // light child assigned to it.
    const host = try page.id("document.getElementById('host')");
    const host_kids = page.children(host, &buffer);
    try testing.expectEqual(@as(usize, 2), host_kids.len);
    try testing.expectEqual((try page.id("inside")).id, host_kids[0].id);
    try testing.expectEqual((try page.id("slot")).id, host_kids[1].id);
    const slot_kids = page.children(host_kids[1], &buffer);
    try testing.expectEqual(@as(usize, 1), slot_kids.len);
    try testing.expectEqual((try page.id("document.getElementById('light')")).id, slot_kids[0].id);
    // The document's children: its root element among them.
    const document = try page.id("document");
    try testing.expectEqual(platform.LayoutNodeKind.document, r.kind(r.context, document));
    var found_root = false;
    for (page.children(document, &buffer)) |child| {
        if (child.id == (try page.id("document.documentElement")).id) found_root = true;
    }
    try testing.expect(found_root);
}

test "computed values, typed: display, sizes and percentages, calc(), margins, borders, the family list" {
    const page = try Page.open(
        \\<!doctype html><body><div id=t style="display:inline-block; width:50%; height:calc(10px + 20%);
        \\ margin:auto 3px 4px 5px; padding:1px 2%; border:2px solid; border-left-style:none;
        \\ box-sizing:border-box; max-width:none; min-height:1em; position:relative; top:7px;
        \\ font: italic bold 20px/1.5 'Helvetica Neue', Arial, sans-serif; text-align:center;
        \\ white-space:pre-wrap; overflow:hidden; visibility:hidden; z-index:3"></div>
        \\<span id=none style="display:none"></span></body>
    );
    defer page.close();
    const s = try page.style(try page.id("document.getElementById('t')"));
    try testing.expectEqual(platform.LayoutDisplay.Outer.inline_, s.display.outer);
    try testing.expectEqual(platform.LayoutDisplay.Inner.flow_root, s.display.inner);
    try testing.expectEqual(platform.LayoutLength.percentage(50), s.width);
    try testing.expectEqual(platform.LayoutLength{ .kind = .length, .has_percent = true, .px = 10, .percent = 20 }, s.height);
    try testing.expectEqual(platform.LayoutLength.Kind.auto, s.margin[0].kind);
    try testing.expectEqual(platform.LayoutLength.fixed(3), s.margin[1]);
    try testing.expectEqual(platform.LayoutLength.fixed(5), s.margin[3]);
    try testing.expectEqual(platform.LayoutLength.fixed(1), s.padding[0]);
    try testing.expectEqual(platform.LayoutLength.percentage(2), s.padding[1]);
    try testing.expectEqual([4]f64{ 2, 2, 2, 0 }, s.border);
    try testing.expectEqual(platform.LayoutStyle.BoxSizing.border_box, s.box_sizing);
    try testing.expectEqual(platform.LayoutLength.Kind.none, s.max_width.kind);
    try testing.expectEqual(platform.LayoutLength.fixed(20), s.min_height);
    try testing.expectEqual(platform.LayoutStyle.Position.relative, s.position);
    try testing.expectEqual(platform.LayoutLength.fixed(7), s.inset[0]);
    try testing.expectEqual(@as(f64, 20), s.font_size);
    try testing.expectEqual(platform.LayoutLineHeight{ .kind = .number, .value = 1.5 }, s.line_height);
    try testing.expectEqualStrings("helvetica neue,arial", s.family());
    try testing.expectEqual(platform.LayoutGenericFamily.sans_serif, s.font_generic);
    try testing.expect(s.font_italic);
    try testing.expectEqual(@as(f32, 700), s.font_weight);
    try testing.expectEqual(platform.LayoutStyle.TextAlign.center, s.text_align);
    try testing.expectEqual(platform.LayoutStyle.WhiteSpaceCollapse.preserve, s.white_space_collapse);
    try testing.expectEqual(platform.LayoutStyle.TextWrapMode.wrap, s.text_wrap_mode);
    try testing.expectEqual(platform.LayoutStyle.Overflow.hidden, s.overflow_x);
    try testing.expectEqual(platform.LayoutStyle.BoxVisibility.hidden, s.visibility);
    try testing.expect(!s.z_index_auto);
    try testing.expectEqual(@as(i32, 3), s.z_index);
    const none = try page.style(try page.id("document.getElementById('none')"));
    try testing.expectEqual(platform.LayoutDisplay.Box.none, none.display.box);
}

test "a flex container says how it places its items, an item what it takes of the room, and any other element neither (CSS Flexbox 1; GitHub #512)" {
    const page = try Page.open("<!DOCTYPE html><div id=c style=\"display:flex; flex-flow:column wrap-reverse; justify-content:space-between; align-items:safe center; align-content:last baseline; gap:5px 10%\"><p id=i style=\"flex:2 3 40px; order:-2; align-self:flex-end; min-width:0\">x</p><p id=j style=\"flex-basis:content\">y</p></div><div id=b style=\"flex-flow:column wrap; justify-content:center\">z</div><div id=w style=\"display:-webkit-box; -webkit-box-orient:vertical; -webkit-box-pack:center; -webkit-box-align:end\">w</div>");
    defer page.close();
    const container = try page.style(try page.id("c"));
    try testing.expectEqual(platform.LayoutStyle.FlexDirection.column, container.flex_direction);
    try testing.expectEqual(platform.LayoutStyle.FlexWrap.wrap_reverse, container.flex_wrap);
    try testing.expectEqual(platform.LayoutAlign{ .position = .space_between }, container.justify_content);
    try testing.expectEqual(platform.LayoutAlign{ .position = .center, .safe = true }, container.align_items);
    try testing.expectEqual(platform.LayoutAlign{ .position = .last_baseline }, container.align_content);
    try testing.expectEqual(platform.LayoutLength.fixed(5), container.row_gap);
    try testing.expectEqual(platform.LayoutLength.percentage(10), container.column_gap);
    const item = try page.style(try page.id("i"));
    try testing.expectEqual(@as(f32, 2), item.flex_grow);
    try testing.expectEqual(@as(f32, 3), item.flex_shrink);
    try testing.expectEqual(platform.LayoutLength.fixed(40), item.flex_basis);
    try testing.expectEqual(@as(i32, -2), item.order);
    try testing.expectEqual(platform.LayoutAlign{ .position = .flex_end }, item.align_self);
    try testing.expectEqual(platform.LayoutLength.fixed(0), item.min_width);
    const other = try page.style(try page.id("j"));
    try testing.expectEqual(platform.LayoutLength.Kind.content, other.flex_basis.kind);
    try testing.expectEqual(platform.LayoutAlign{ .position = .auto }, other.align_self);
    try testing.expectEqual(platform.LayoutLength.Kind.auto, other.min_width.kind);
    const block = try page.style(try page.id("b"));
    try testing.expectEqual(platform.LayoutStyle.FlexDirection.row, block.flex_direction);
    try testing.expectEqual(platform.LayoutAlign{}, block.justify_content);
    // CSS Flexbox 1, Appendix B.
    const legacy = try page.style(try page.id("w"));
    try testing.expectEqual(platform.LayoutDisplay.Inner.flex, legacy.display.inner);
    try testing.expectEqual(platform.LayoutStyle.FlexDirection.column, legacy.flex_direction);
    try testing.expectEqual(platform.LayoutAlign{ .position = .center }, legacy.justify_content);
    try testing.expectEqual(platform.LayoutAlign{ .position = .flex_end }, legacy.align_items);
}

test "a grid container says its tracks, their lines and its areas, an item where it is to be, and any other element neither (CSS Grid 2 7, 8; GitHub #512)" {
    const page = try Page.open("<!DOCTYPE html><div id=c style=\"display:grid; grid-template-columns:[a b] 10px repeat(2, [c] 1fr minmax(20%, max-content)) [d]; grid-template-rows:5px repeat(auto-fit, [r] 30px 40px [s]) 60px; grid-template-areas:'h h' 'n .'; grid-auto-rows:auto 7px fit-content(calc(10px + 5%)); grid-auto-flow:column dense; justify-items:end; gap:1px 2px\"><p id=i style=\"grid-area:h; justify-self:start\">x</p><p id=j style=\"grid-row:span 2 / -1; grid-column:c 2 / span d\">y</p><p id=k>z</p></div><div id=b style=\"grid-template-columns:1fr\">z</div><div id=g style=\"display:grid\">w</div>");
    defer page.close();
    const container = try page.style(try page.id("c"));
    const Length = platform.LayoutLength;
    const Track = platform.LayoutTrack;
    const grid = container.grid.?;
    const flexible: Track = .{ .max = .{ .kind = .none }, .flex = 1, .kind = .flexible };
    const between: Track = .{ .min = Length.percentage(20), .max = .{ .kind = .max_content } };
    try testing.expectEqualDeep(@as([]const Track, &.{ .{ .min = Length.fixed(10), .max = Length.fixed(10) }, flexible, between, flexible, between }), grid.columns.explicit());
    try testing.expectEqual(@as(u32, 0), grid.columns.repeat_count);
    // (a, b, c, c, d.)
    const names = grid.columns.lineNames();
    try testing.expectEqual(@as(usize, 5), names.len);
    for (names, [_]u32{ 0, 0, 1, 3, 5 }) |*one, line| try testing.expectEqual(line, one.line);
    try testing.expectEqual(names[2].name, names[3].name);
    try testing.expect(names[0].name != names[1].name);
    try testing.expectEqual(@as(u32, 4), grid.rows.track_count);
    try testing.expectEqual(@as(u32, 1), grid.rows.repeat_first);
    try testing.expectEqual(@as(u32, 2), grid.rows.repeat_count);
    try testing.expect(grid.rows.fits);
    for (grid.rows.lineNames(), [_]u32{ 1, 3 }) |*one, line| {
        try testing.expect(one.repeated);
        try testing.expectEqual(line, one.line);
    }
    try testing.expectEqual(Track{ .min = Length.fixed(60), .max = Length.fixed(60) }, grid.rows.explicit()[3]);
    const fitted: Track = .{ .max = .{ .kind = .length, .has_percent = true, .px = 10, .percent = 5 }, .kind = .fit_content };
    try testing.expectEqualDeep(@as([]const Track, &.{ .{}, .{ .min = Length.fixed(7), .max = Length.fixed(7) }, fitted }), grid.rows.implicit());
    try testing.expectEqual([2]u32{ 2, 2 }, [2]u32{ grid.area_columns, grid.area_rows });
    try testing.expectEqual(@as(usize, 2), grid.areasOf().len);
    const header = grid.areasOf()[0];
    try testing.expectEqual([4]u32{ 0, 2, 0, 1 }, [4]u32{ header.first_column, header.last_column, header.first_row, header.last_row });
    try testing.expect(grid.by_columns and grid.dense);
    try testing.expectEqual(platform.LayoutAlign{ .position = .end }, container.justify_items);
    try testing.expectEqual(Length.fixed(1), container.row_gap);
    // (Its names are those of the last style that was answered: kept here.)
    const start = header.start_name;
    const end = header.end_name;
    const c, const d = .{ names[2].name, names[4].name };
    const in_area = (try page.style(try page.id("i"))).placement.?.*;
    try testing.expectEqual(platform.LayoutPlacement.Kind.line, in_area.row_start.kind);
    try testing.expectEqual([2]u64{ start, end }, [2]u64{ in_area.row_start.edge, in_area.column_end.edge });
    try testing.expectEqual(@as(i32, 0), in_area.row_start.count);
    try testing.expectEqual(platform.LayoutAlign{ .position = .start }, (try page.style(try page.id("i"))).justify_self);
    const lines = (try page.style(try page.id("j"))).placement.?.*;
    try testing.expectEqual(platform.LayoutPlacement.Line{ .kind = .span, .count = 2 }, lines.row_start);
    try testing.expectEqual(platform.LayoutPlacement.Line{ .kind = .line, .count = -1 }, lines.row_end);
    try testing.expectEqual([2]u64{ c, d }, [2]u64{ lines.column_start.name, lines.column_end.name });
    try testing.expectEqual(@as(i32, 2), lines.column_start.count);
    for ([_][]const u8{ "k", "b", "g" }) |other| {
        const style = try page.style(try page.id(other));
        try testing.expect(style.grid == null and style.placement == null);
    }
}

test "a box says how many columns what is in it is in and how wide they are, and any box what it asks of a break between two (CSS Multicol 1 3, 7; CSS Fragmentation 3 3; GitHub #1372)" {
    const page = try Page.open("<!DOCTYPE html><div id=c style=\"columns: 100px 3; column-gap: 7px; column-fill: auto; orphans: 3; widows: 4\">" ++
        "<p id=p style=\"break-before: column; break-after: avoid; break-inside: avoid; column-span: all\">x</p>" ++
        "<p id=q style=\"break-before: always; page-break-after: always; page-break-inside: avoid\">x</p>" ++
        "<p id=r style=\"break-before: avoid-column; break-after: avoid-page; break-inside: avoid-page\">x</p></div>" ++
        "<div id=n style=\"column-width: 2em; font-size: 20px\"></div><div id=m style=\"column-count: 0; column-gap: 5px\"></div>");
    defer page.close();
    const Length = platform.LayoutLength;
    const container = try page.style(try page.id("c"));
    try testing.expectEqual([2]f64{ 3, 100 }, [2]f64{ @floatFromInt(container.column_count), container.column_width });
    try testing.expectEqual(Length.fixed(7), container.column_gap);
    try testing.expect(container.column_fill_auto and !container.column_span and !container.avoids_break);
    const paragraph = try page.style(try page.id("p"));
    try testing.expectEqual([2]platform.LayoutStyle.ColumnBreak{ .column, .avoid }, [2]platform.LayoutStyle.ColumnBreak{ paragraph.break_before, paragraph.break_after });
    try testing.expect(paragraph.avoids_break and paragraph.avoids_page_break and paragraph.column_span);
    // The two are inherited, and nothing else is.
    try testing.expectEqual([2]u16{ 3, 4 }, [2]u16{ paragraph.orphans, paragraph.widows });
    try testing.expect(paragraph.column_count == 0 and std.math.isNan(paragraph.column_width) and !paragraph.column_fill_auto);
    // One of all types, one of pages alone, and one that is not wanted anywhere (CSS Fragmentation 4 3.1).
    const pages = try page.style(try page.id("q"));
    try testing.expectEqual([2]platform.LayoutStyle.ColumnBreak{ .always, .page }, [2]platform.LayoutStyle.ColumnBreak{ pages.break_before, pages.break_after });
    try testing.expect(pages.avoids_break and pages.avoids_page_break);
    const by_type = try page.style(try page.id("r"));
    try testing.expectEqual([2]platform.LayoutStyle.ColumnBreak{ .avoid_column, .avoid_page }, [2]platform.LayoutStyle.ColumnBreak{ by_type.break_before, by_type.break_after });
    try testing.expect(!by_type.avoids_break and by_type.avoids_page_break);
    // `normal` is 1em between columns; and none of these is in a box that says nothing.
    const by_width = try page.style(try page.id("n"));
    try testing.expectEqual(@as(u32, 0), by_width.column_count);
    try testing.expectEqual(@as(f64, 40), by_width.column_width);
    try testing.expectEqual(Length.fixed(20), by_width.column_gap);
    const none = try page.style(try page.id("m"));
    try testing.expect(none.column_count == 0 and std.math.isNan(none.column_width));
    try testing.expectEqual([2]u16{ 2, 2 }, [2]u16{ none.orphans, none.widows });
}

test "a box says whether its first line and its last one are trimmed, and to which edges of the letters, which what is in it goes by too (CSS Inline 3 6; GitHub #1495)" {
    const page = try Page.open("<!DOCTYPE html><div id=a style=\"text-box: trim-both cap alphabetic\"><p id=p>x</p></div>" ++
        "<div id=b style=\"text-box-trim: trim-start; text-box-edge: ex\"></div><div id=c style=\"text-box: trim-end alphabetic\"></div>" ++
        "<div id=d style=\"text-box: text\"></div><div id=e style=\"text-box: ideographic\"></div><div id=f></div>");
    defer page.close();
    const Case = struct { []const u8, [2]bool, platform.TextEdge, platform.TextEdge };
    for ([_]Case{
        .{ "a", .{ true, true }, .cap, .alphabetic },
        // The edge is inherited, and the trimming is not.
        .{ "p", .{ false, false }, .cap, .alphabetic },
        // "If only one value is specified, both edges are assigned that same keyword if possible; else text is assumed for the missing value."
        .{ "b", .{ true, false }, .ex, .text },
        .{ "c", .{ false, true }, .text, .alphabetic },
        .{ "d", .{ true, true }, .text, .text },
        .{ "e", .{ true, true }, .ideographic, .ideographic },
        .{ "f", .{ false, false }, .text, .text },
    }) |case| {
        const style = try page.style(try page.id(case[0]));
        try testing.expectEqual(case[1], [2]bool{ style.text_box_trim_start, style.text_box_trim_end });
        try testing.expectEqual(case[2], style.text_box_over);
        try testing.expectEqual(case[3], style.text_box_under);
    }
}

test "the revision's tree part moves with a mutation, its document part with a style sheet that reaches all of it, neither with a read" {
    const page = try Page.open("<!doctype html><body><div id=t>x</div></body>");
    defer page.close();
    const r = page.reads();
    const document = try page.id("document");
    // The first style read builds the style engine's sheets, which moves
    // its generation once; from then on a read moves nothing.
    _ = try page.style(try page.id("document.getElementById('t')"));
    var first: platform.LayoutRevision = .{};
    r.revision(r.context, document, &first);
    try testing.expect(first.tree != 0 and first.document != 0);
    _ = try page.style(try page.id("document.getElementById('t')"));
    var again: platform.LayoutRevision = .{};
    r.revision(r.context, document, &again);
    try testing.expectEqual(first, again);
    // A mutation the style invalidation narrows: the tree part alone (each
    // mutation is reported per node while the document is laid out).
    try page.run("document.getElementById('t').textContent = 'y'");
    var second: platform.LayoutRevision = .{};
    r.revision(r.context, document, &second);
    try testing.expect(second.tree != first.tree);
    // A style sheet whose rules say whom they reach: those are reported, as
    // after a mutation, and the rest stays as it is (GitHub #1123).
    try page.run("document.head.appendChild(document.createElement('style')).textContent = 'div { width: 10px }'");
    var third: platform.LayoutRevision = .{};
    r.revision(r.context, document, &third);
    try testing.expectEqual(second.document, third.document);
    try testing.expect(third.tree != second.tree);
    try testing.expectEqual(platform.LayoutLength.fixed(10), (try page.style(try page.id("document.getElementById('t')"))).width);
    var read: platform.LayoutRevision = .{};
    r.revision(r.context, document, &read);
    try testing.expectEqual(third, read);
    // One with a face: no style has another value for it, and the boxes are made from the names of the
    // families alone (GitHub #1332).
    try page.run("document.head.lastChild.textContent = 'div { width: 10px } @font-face { font-family: other; src: local(other) }'");
    var with_face: platform.LayoutRevision = .{};
    r.revision(r.context, document, &with_face);
    try testing.expectEqual(third.document, with_face.document);
    // One with a registered property, which any style may have: the document part (the
    // whole document lays out).
    try page.run("document.head.lastChild.textContent = '@property --n { syntax: \"*\"; inherits: false }'");
    var fourth: platform.LayoutRevision = .{};
    r.revision(r.context, document, &fourth);
    try testing.expect(fourth.document != third.document);
}

test "a document's mode and viewport: the media values Crane holds" {
    const page = try Page.open("<p>quirks</p>");
    defer page.close();
    const r = page.reads();
    const document = try page.id("document");
    try testing.expectEqual(platform.QuirksMode.quirks, r.quirksMode(r.context, document));
    const size = r.viewportSize(r.context, document);
    try testing.expect(size.width > 0 and size.height > 0);
}
