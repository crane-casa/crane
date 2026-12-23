//! Lane evt657 round 16 (GitHub #662): a change that no MutationObserver wants to hear of asks one question and makes nothing.
//!
//! A page has an observer somewhere: a framework's root, an analytics script's list. From then on the direct writers made the
//! list of the observers that hear of a change (mutation_observer_algorithms.Records) for every attribute the page wrote,
//! wherever it was, and found it empty: 250 instructions a write, an eighth of `setAttribute()` and `removeAttribute()`. The
//! question whether anybody wants the record is a walk up the ancestors, which was asked first before and is again.
//!
//! The first test counts the lists; the second holds what each observer hears to what it asked for.

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const page_start =
    \\globalThis.feed = document.body.appendChild(document.createElement('ul'));
    \\feed.append(document.createElement('li'));
    \\globalThis.log = [];
    \\globalThis.watch = new MutationObserver(() => {});
    \\watch.observe(feed, { childList: true, subtree: true, attributes: true, characterData: true });
    \\// An observer of the element that is written, for a name that is not.
    \\globalThis.other = new MutationObserver(() => {});
    \\other.observe(el, { attributeFilter: ['lang'], subtree: true });
    \\'ok'
;

fn listsMade(fixture: *Fixture) !u64 {
    const agent = dom.mutation_observer_algorithms.agentOf(try fixture.realm()) orelse return error.NoAgent;
    return agent.lists_made;
}

const unwatched = [_][]const u8{
    "el.id = 'a' + i; k++;",
    "span.setAttribute('data-x', 'v' + i); span.removeAttribute('data-x'); k++;",
    "el.className = 'c' + i; el.classList.add('on'); el.classList.remove('on'); k++;",
    "span.toggleAttribute('hidden'); k++;",
    "el.dataset.kind = 'j' + i; k++;",
    "el.setAttributeNS('urn:x', 'x:y', i); k++;",
    "el.append(inner); inner.remove(); k++;",
    "text.data = 't' + i; k++;",
};

test "evt657 r16: a change that no observer of the page wants to hear of makes no list of them" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    var failed = false;
    inline for (unwatched) |body| {
        const before = try listsMade(&fixture);
        try fixture.expectOk(comptime loopOf(body));
        const made = try listsMade(&fixture) - before;
        if (made != 0) std.debug.print("{d} lists made: {s}\n", .{ made, body });
        failed = failed or made != 0;
    }
    try fixture.expectOk("watch.takeRecords().length + other.takeRecords().length === 0 ? 'ok' : 'heard'");
    // One for each change that somebody hears of.
    const before = try listsMade(&fixture);
    try fixture.expectOk(comptime loopOf("feed.firstChild.id = 'f' + i; el.setAttribute('lang', 'l' + i); if (watch.takeRecords().length === 1 && other.takeRecords().length === 1) k++;"));
    try testing.expectEqual(before + 200, try listsMade(&fixture));
    try testing.expect(!failed);
}

/// A change of `leaf`, below 40 others, and who hears of it: observers of the leaf itself, of a node between, and of the document.
const heard = [_]struct { []const u8, []const u8 }{
    .{ "leaf.id = 'x'", "leaf attributes id; between attributes id; root attributes id" },
    .{ "leaf.setAttribute('data-x', '1')", "leaf attributes data-x; root attributes data-x" },
    .{ "leaf.removeAttribute('data-x')", "leaf attributes data-x; root attributes data-x" },
    .{ "leaf.append('t')", "root childList null" },
    .{ "leaf.firstChild.data = 'u'", "between characterData null" },
    .{ "between.title = 't'", "root attributes title" },
    .{ "between.id = 'y'", "between attributes id; root attributes id" },
    .{ "document.body.lang = 'l'", "root attributes lang" },
};

test "evt657 r16: each observer up the tree hears of what it asked for" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.log = [];
        \\globalThis.leaf = document.createElement('i');
        \\globalThis.between = document.createElement('p');
        \\{ let at = document.body; for (let i = 0; i < 40; i++) at = at.appendChild(i === 20 ? between : document.createElement('div')); at.append(leaf); }
        \\globalThis.watchers = { leaf: new MutationObserver(() => {}), between: new MutationObserver(() => {}), root: new MutationObserver(() => {}) };
        \\watchers.leaf.observe(leaf, { attributes: true });
        \\watchers.between.observe(between, { attributeFilter: ['id'], characterData: true, subtree: true });
        \\watchers.root.observe(document, { attributes: true, childList: true, subtree: true });
        \\leaf.id = 'a'; leaf.setAttribute('data-x', 'a');
        \\globalThis.told = () => Object.entries(watchers).flatMap(([name, w]) => w.takeRecords().map((r) => name + ' ' + r.type + ' ' + r.attributeName)).join('; ');
        \\told(); 'ok'
    );
    for ([_]bool{ true, false }) |direct| {
        const how = dom.node_steps.overrideDirectForTest(direct);
        defer how.restore();
        for (heard) |case| {
            errdefer std.debug.print("direct: {}, {s}\n", .{ direct, case[0] });
            var source: [512]u8 = undefined;
            try fixture.expectOk(try std.fmt.bufPrint(&source, "{s}; {{ const t = told(); t === {f} ? 'ok' : t }}", .{ case[0], std.json.fmt(case[1], .{}) }));
        }
    }
}
