//! A media element that no script has seen goes whole, with its list of text tracks and the tracks of its `<track>` children.
//!
//! HTML 4.8.11.11: a media element has a list of text tracks, and each track element a text track of its own. Crane makes the
//! objects of both when a track comes into a media element, whoever puts it there: a parser, for a page that shows a video and
//! never touches it by script. The element keeps them by an edge from its wrapper. One that has none had the edge wait for it,
//! and the waiting edge holds the object strongly. The list keeps its tracks, the track of a track element keeps that one, and it
//! is in the media element's tree: so none of them ever went, and each video that a page showed stayed with its page.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const helpers = @import("edges_node_holders_helpers.zig");

const Page = helpers.Page;

/// How many objects of the interface `name` the page has.
fn live(page: Page, name: []const u8) usize {
    const scope = runtime.BrowserScope.ofInstance(page.browser.current_context.?.document_instance.?);
    var count: usize = 0;
    var each = scope.slab.iterateLive();
    while (each.next()) |instance| count += @intFromBool(std.mem.eql(u8, instance.vtable.name, name));
    return count;
}

/// Until a collection frees nothing more.
fn collectAll(page: Page) !void {
    const scope = runtime.BrowserScope.ofInstance(page.browser.current_context.?.document_instance.?);
    while (true) {
        const before = scope.slab.stats().currently_allocated;
        try page.run("TestUtils.gc()");
        try page.settle();
        if (scope.slab.stats().currently_allocated == before) return;
    }
}

const kinds = [_][]const u8{ "TextTrackList", "TextTrack", "HTMLVideoElement", "HTMLAudioElement", "HTMLTrackElement" };

fn unseen() !void {
    const page = try Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = '<div id=box></div>'; globalThis.media = '<video><track kind=captions label=a><track kind=metadata></video><audio><track></audio>';");
    try page.settle();
    var failed = false;
    // Shown and replaced by the next; and one whose list script reads, which is freed by its wrapper's end.
    inline for (.{ "for (let i = 0; i < 20; i++) box.innerHTML = media; box.textContent = '';", "for (let i = 0; i < 20; i++) { box.innerHTML = media; void box.firstChild.textTracks[0].cues; } box.textContent = '';", "setTimeout(() => { box.innerHTML = media; setTimeout(() => { box.textContent = ''; }, 0); }, 0);" }) |source| {
        try page.run(source);
        try page.settle();
        try collectAll(page);
        for (kinds) |name| {
            const left = live(page, name);
            if (left == 0) continue;
            failed = true;
            std.debug.print("{d} {s} left after: {s}\n", .{ left, name, source });
        }
    }
    try testing.expect(!failed);
}

test "parse2 unseen media: a video that no script has touched goes with its text tracks" {
    try helpers.onFreshThread(unseen);
}

/// One of each element, as a page has them. Tests read the elements that they are about, and a read gives an element its wrapper:
/// what is left of one that nobody has read is seen here alone.
const each_element =
    \\<a href=#x rel=noopener>a</a><abbr title=t>b</abbr><address>c</address><map name=m><area href=#y shape=default></map><article><aside>d</aside></article>
    \\<audio controls><source type=audio/none><track kind=metadata></audio><b><bdi>e</bdi><bdo dir=rtl>f</bdo></b><blockquote cite=x>g</blockquote><br><button type=button popovertarget=p>h</button>
    \\<canvas width=2 height=2></canvas><code><data value=1>i</data></code><input list=l><datalist id=l><option value=1><option value=2></datalist><del datetime=2026-01-01>j</del>
    \\<details open name=n><summary>k</summary>l</details><dialog open>m</dialog><dl><dt>n<dd>o</dl><embed type=none/none><fieldset disabled><legend>p</legend><input required></fieldset>
    \\<figure><figcaption>q</figcaption><picture><source srcset=data:,><img alt=r loading=lazy src=data:image/gif;base64,R0lGODlhAQABAAAAACwAAAAAAQABAAA=></picture></figure>
    \\<form id=f action=x><label for=i>s</label><input id=i name=i value=v pattern=[a-z]+ autocomplete=off><input type=checkbox name=c checked><input type=radio name=r checked><input type=radio name=r>
    \\<input type=file><input type=date value=2026-01-01><input type=color><input type=range><input type=image alt=x><select name=s multiple><optgroup label=g><option selected>1<option>2</optgroup></select>
    \\<textarea name=t>u</textarea><output for=i name=o>w</output><button>x</button></form><h1>1</h1><h2>2</h2><hr><img srcset="data:, 1x" sizes=1px alt=y><ins>z</ins><kbd>0</kbd>
    \\<link rel=stylesheet href="data:text/css,.unseen{color:red}"><meta name=n content=c><meter value=.5></meter><nav><menu><li>1</menu><ol><li value=3>2</ol><ul><li>3</ul></nav><noscript>n</noscript>
    \\<object type=none/none><param name=p value=v></object><p id=p popover>p</p><progress value=.5></progress><q cite=x>q</q><ruby>r<rt>s</rt></ruby><script type=text/plain>t</script><search>u</search>
    \\<slot name=s>v</slot><style>.unseen { background: url(data:,) } .unseen::before { content: "x" }</style><table><caption>c</caption><colgroup><col></colgroup><thead><tr><th scope=col>h</thead><tbody><tr><td headers=h>d</tbody><tfoot><tr><td>f</tfoot></table>
    \\<template><p>in</p><video><track></video></template><template shadowrootmode=open><p>s</p></template><time datetime=2026-01-01>t</time><video poster=data:, preload=none><track kind=captions label=l default></video><wbr><x-unknown y=z>u</x-unknown>
    \\<div style="color: red; background-image: url(data:,)" class="unseen a b" title=t lang=en dir=auto tabindex=0 draggable=true contenteditable data-x=1 aria-label=l part=q itemscope>w</div>
    \\<iframe srcdoc=i></iframe><iframe loading=lazy></iframe><marquee>m</marquee><font color=red>f</font><dir><li>d</dir><base target=_self><noframes>n</noframes><xmp>x</xmp>
    \\<math><mrow><mi>x</mi><mo>=</mo><mfrac><mn>1</mn><mn>2</mn></mfrac></mrow></math>
    \\<svg viewBox="0 0 9 9" width=9 height=9><defs><linearGradient id=g x1=0 gradientUnits=userSpaceOnUse><stop offset=0 stop-color=red /></linearGradient><clipPath id=k><circle r=1 /></clipPath><mask id=j><rect width=1 height=1 /></mask>
    \\<pattern id=t patternUnits=userSpaceOnUse><path d="M0 0L1 1" /></pattern><filter id=o><feGaussianBlur in=SourceGraphic stdDeviation=1 /><feBlend in2=x mode=multiply /><feMerge><feMergeNode in=x /></feMerge></filter><symbol id=y><line x1=0 x2=1 /></symbol>
    \\<marker id=z refX=1 orient=auto><polygon points="0,0 1,1" /></marker></defs><g class=q transform=rotate(3) fill=url(#g)><use href=#y x=1 /><ellipse rx=1 /><polyline points="0,0 1,1" /><image href=data:, width=1 /><a href=x target=_blank><text x="1 2" dy=1>t<tspan>u</tspan><textPath href=#w>v</textPath></text></a>
    \\<rect width=1><animate attributeName=width to=3 dur=1s begin=indefinite /><set attributeName=x to=1 begin=indefinite /><animateTransform attributeName=transform type=rotate to=3 dur=1s begin=indefinite /></rect></g><foreignObject width=1><p xmlns=http://www.w3.org/1999/xhtml>f</p></foreignObject><title>t</title><desc>d</desc><switch><g requiredExtensions=x /></switch><style>.q { fill: red }</style></svg>
;

/// How many objects of each interface the page has.
const Census = struct {
    counts: std.StringArrayHashMapUnmanaged(i64) = .empty,

    fn of(page: Page) !Census {
        try collectAll(page);
        var self: Census = .{};
        errdefer self.counts.deinit(testing.allocator);
        var each = runtime.BrowserScope.ofInstance(page.browser.current_context.?.document_instance.?).slab.iterateLive();
        while (each.next()) |instance| (try self.counts.getOrPutValue(testing.allocator, instance.vtable.name, 0)).value_ptr.* += 1;
        return self;
    }
};

fn eachUnseen() !void {
    const page = try Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = '<div id=box></div>'; globalThis.show = (html) => { box.innerHTML = html; };");
    try page.settle();
    var before: Census = .{};
    defer before.counts.deinit(testing.allocator);
    // What is made once for a page is there after the first round.
    for ([_]bool{ true, false }) |first| {
        try page.run("show(" ++ comptime jsString(each_element) ++ ")");
        try page.settle();
        try page.run("box.textContent = ''");
        try page.settle();
        if (first) {
            before = try .of(page);
            continue;
        }
        var after: Census = try .of(page);
        defer after.counts.deinit(testing.allocator);
        var failed = false;
        for (after.counts.keys(), after.counts.values()) |name, count| {
            // The page's timeline keeps its entries: a slow frame has one.
            if (count <= (before.counts.get(name) orelse 0) or std.mem.startsWith(u8, name, "Performance")) continue;
            failed = true;
            std.debug.print("{d} {s} more\n", .{ count - (before.counts.get(name) orelse 0), name });
        }
        try testing.expect(!failed);
    }
}

/// `text` as the source of a script's string.
fn jsString(comptime text: []const u8) []const u8 {
    @setEvalBranchQuota(100_000);
    comptime var out: []const u8 = "'";
    inline for (text) |c| out = out ++ switch (c) {
        '\n' => "\\n",
        '\'' => "\\'",
        '\\' => "\\\\",
        else => &[_]u8{c},
    };
    return out ++ "'";
}

test "parse2 unseen media: one of each element that no script has touched goes whole" {
    try helpers.onFreshThread(eachUnseen);
}
