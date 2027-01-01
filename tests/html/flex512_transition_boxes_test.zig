//! The pseudo-elements of a view transition have boxes, over the page, in one another and as large as their sheet says, and nothing of the page is styled or laid out for them (CSS View Transitions 1 3.2,
//! 4; GitHub #2506).
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn expect(page: helpers.Page, want: []const u8, source: []const u8) !void {
    const said = try page.evaluate(source);
    defer testing.allocator.free(said);
    errdefer std.debug.print("{s}\n", .{source});
    try testing.expectEqualStrings(want, said);
}

const begin =
    \\document.head.innerHTML = '<style>body { margin: 0 } :root { view-transition-name: none } #a { view-transition-name: a; position: absolute; left: 100px; top: 20px; width: 100px; height: 50px } #a.b { left: 300px; width: 200px } #under { position: absolute; inset: 0 } ::view-transition-group(*) { animation-duration: 10s; animation-delay: -5s; animation-play-state: paused; animation-timing-function: linear }</style><style id=more></style>';
    \\document.body.innerHTML = '<div id=under></div><div id=a></div>'; const root = document.documentElement;
    \\globalThis.of = (pseudo, ...names) => names.map((name) => getComputedStyle(root, `::view-transition${pseudo}`)[name]).join(' ');
    \\globalThis.at = (...points) => points.map(([x, y]) => { const it = document.elementFromPoint(x, y); return it.id || it.localName; }).join(' ');
;

fn boxes() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(begin);
    try expect(page, "auto|under a", "of('-group(a)', 'width') + '|' + at([10, 10], [110, 30])");
    try page.run("globalThis.one = document.startViewTransition(() => a.classList.add('b'));");
    try page.settle();
    // Half of the way from the one place to the other. An image is as wide as its group and as high as its own shape has it then.
    try expect(page, "true|150px 50px|150px 50px|150px 75px|150px 37.5px", "[of('', 'width', 'height') === `${innerWidth}px ${innerHeight}px`, of('-group(a)', 'width', 'height'), of('-image-pair(a)', 'width', 'height'), of('-old(a)', 'width', 'height'), of('-new(a)', 'width', 'height')].join('|')");
    // Who shows the transition is the document element, wherever the page is hit.
    try expect(page, "html html html", "at([10, 10], [210, 30], [390, 30])");
    // Without the outermost the group alone, where that is now, and the captured element nowhere.
    try page.run("more.textContent = '::view-transition { pointer-events: none } ::view-transition-group(a) { pointer-events: auto }';");
    try expect(page, "under html html under under", "at([10, 10], [210, 30], [340, 30], [390, 30], [110, 30])");
    // The page is scrolled, and the tree is not. A transition is no part of what a page scrolls.
    try page.run("document.body.insertAdjacentHTML('beforeend', '<div id=long style=\"height: 3000px\"></div>'); more.textContent += '::view-transition-group(a) { width: 9000px; height: 9000px }'; scrollTo(0, 1000);");
    try expect(page, "1000 true true", "[scrollY, root.scrollHeight < 4000, root.scrollWidth === innerWidth].join(' ')");
    try page.run("scrollTo(0, 0); long.remove(); more.textContent = '';");
    // An element that is larger now, and the image of it with it.
    try page.run("a.style.height = '100px';");
    try page.settle();
    try expect(page, "75px", "of('-new(a)', 'height')");
    try page.run("one.skipTransition();");
    try expect(page, "auto|under under a", "of('-group(a)', 'width') + '|' + at([10, 10], [210, 30], [310, 30])");
    // Another one, of other elements, right behind it.
    try page.run("a.style.cssText = 'view-transition-name: z'; globalThis.one = document.startViewTransition(() => { a.className = ''; });");
    try page.settle();
    try expect(page, "auto|150px 50px", "[of('-group(a)', 'width'), of('-group(z)', 'width', 'height')].join('|')");
}

test "the pseudo-elements of a view transition have boxes over the page (GitHub #2506)" {
    try helpers.onFreshThread(boxes);
}

fn inherits() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(begin);
    try page.run("more.textContent = '::view-transition { color: rgb(1, 2, 3) } ::view-transition-image-pair(a) { text-align: right }'; document.startViewTransition(() => a.classList.add('b'));");
    try page.settle();
    // What their sheet has of the one around each: `animation-duration: inherit`.
    for ([_][]const u8{ "-image-pair(a)", "-old(a)", "-new(a)" }) |name| {
        const source = try std.fmt.allocPrint(testing.allocator, "of('{s}', 'animationDuration', 'animationDelay', 'animationPlayState', 'color', 'textAlign')", .{name});
        defer testing.allocator.free(source);
        try expect(page, "10s -5s paused rgb(1, 2, 3) right", source);
    }
    try expect(page, "start", "of('-group(a)', 'textAlign')");
    try expect(page, "0.5 0.5", "[of('-old(a)', 'opacity'), of('-new(a)', 'opacity')].join(' ')");
    // What moves there moves in those that are in it.
    try page.run("more.textContent = '::view-transition-group(a) { animation-duration: 20s; color: rgb(4, 5, 6) }';");
    try expect(page, "20s rgb(4, 5, 6)", "of('-old(a)', 'animationDuration', 'color')");
}

test "a pseudo-element of a view transition inherits from the one around it (GitHub #2506)" {
    try helpers.onFreshThread(inherits);
}

/// A transition of `names` names on a page of some 2,000 elements: how many elements more than once were styled whole, and how many boxes were laid out.
fn cost(names: u32) !struct { u32, u64 } {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(begin);
    const source = try std.fmt.allocPrint(testing.allocator,
        \\more.textContent = '#names i {{ position: absolute; width: 20px; height: 20px; left: 5px }} #names.b i {{ left: 50px }} #a {{ view-transition-name: none }}';
        \\document.body.innerHTML = '<div id=a></div><div id=names>' + Array.from({{ length: {d} }}, (_, i) => `<i style="top: ${{10 * i}}px; view-transition-name: n${{i}}"></i>`).join('') + '</div>' + '<section><p>one <b>two</b></p><ul><li>three</li></ul></section>'.repeat(400);
        \\document.body.offsetHeight;
    , .{names});
    defer testing.allocator.free(source);
    try page.run(source);
    try page.settle();
    const document = page.browser.current_context.?.document_instance.?;
    const layout = html.platform_state.of(page.browser.getRealm() orelse return error.NoRealm) orelse return error.NoPlatform;
    // (Not those of the layouts that check these.)
    const checks = platform.adapter.setLayoutVerification(layout, false);
    defer _ = platform.adapter.setLayoutVerification(layout, checks);
    const boxes_before = platform.adapter.layoutBoxLayouts(layout);
    const counts = dom.style.engine.styleUpdateCounts(document) orelse return error.NoStyleCounts;
    var full_before: u32 = 0;
    for (counts.full) |count| full_before += count;
    // To its middle, and to its end.
    try page.run("globalThis.one = document.startViewTransition(() => { names.className = 'b'; });");
    try page.settle();
    try expect(page, "27.5", "String(new DOMMatrix(of('-group(n0)', 'transform')).e)");
    try page.run("document.getAnimations().forEach((it) => it.finish());");
    try page.settle();
    try expect(page, "null", "String(document.activeViewTransition)");
    try page.run("document.body.offsetHeight;");
    var full: u32 = 0;
    for ((dom.style.engine.styleUpdateCounts(document) orelse return error.NoStyleCounts).full) |count| full += count;
    return .{ full - full_before, platform.adapter.layoutBoxLayouts(layout) - boxes_before };
}

fn costs() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    inline for (.{ 1, 50 }) |names| {
        const styled, const laid_out = try cost(names);
        errdefer std.debug.print("{d} names: {d} whole updates of the styles, {d} boxes laid out\n", .{ names, styled, laid_out });
        try testing.expectEqual(0, styled);
        // The boxes that it has, a few times each, and the elements that moved.
        try testing.expect(laid_out <= 12 * names + 20);
    }
}

test "a view transition has nothing of the page styled or laid out but what moves in it (GitHub #2506)" {
    try helpers.onFreshThread(costs);
}

/// One that is in two columns is captured in neither state, and one that gets into two while the transition is shown ends it; so does one that has no box any more.
fn pieces() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(begin);
    try page.run(
        \\more.textContent = '.columns { columns: 2; height: 100px } #a { position: static !important }';
        \\document.body.innerHTML = '<div id=holder><div id=a style="height: 150px"></div></div><div id=b style="view-transition-name: b"><span id=c style="view-transition-name: c">one<br>two</span></div>';
        \\globalThis.said = []; globalThis.go = (update) => { const one = document.startViewTransition(update); one.ready.then(() => said.push('ready'), (e) => said.push(e.name)); one.finished.then(() => said.push('finished')); };
        \\globalThis.has = () => ['a', 'b', 'c'].filter((name) => of(`-group(${name})`, 'width') !== 'auto').join();
        \\holder.className = 'columns'; go(() => {});
    );
    try page.settle();
    // (An inline box on two lines is one box.)
    try expect(page, "ready b,c", "said.join() + ' ' + has()");
    try page.run("document.activeViewTransition.skipTransition(); said.length = 0; holder.className = ''; go(() => {});");
    try page.settle();
    try expect(page, "ready a,b,c", "said.join().replace('finished,', '') + ' ' + has()");
    try page.run("said.length = 0; holder.className = 'columns';");
    try page.settle();
    try expect(page, "finished null", "said.join() + ' ' + document.activeViewTransition");
    try page.run("said.length = 0; holder.className = ''; go(() => {});");
    try page.settle();
    try page.run("said.length = 0; holder.style.contentVisibility = 'hidden';");
    try page.settle();
    try expect(page, "finished null", "said.join() + ' ' + document.activeViewTransition");
}

test "an element in several pieces takes no part in a view transition, and one that gets into them ends it (GitHub #2578)" {
    try helpers.onFreshThread(pieces);
}
