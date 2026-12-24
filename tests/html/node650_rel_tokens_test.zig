//! Lane node650 (GitHub #976): `relList.supports()` of an a, an area, a form and an SVG a answers for the link types that following a
//! hyperlink and submitting a form ask of `rel` (HTML 4.6.5 and 4.10.21.3): a page asks it whether `rel=noopener` works before it
//! relies on it. It threw a TypeError for every token, as an attribute with no supported tokens does. The browsers' answers, on the
//! same four elements and a link: Chrome 160, Firefox 162 and Safari 27.3 agree in every row (2026-12-23).

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");
const kept_page = @import("node650_kept_page.zig");

const elements =
    \\globalThis.rels = { a: document.createElement('a'), area: document.createElement('area'), form: document.createElement('form'), svg: document.createElementNS('http://www.w3.org/2000/svg', 'a') };
    \\globalThis.says = (...tokens) => Object.entries(rels).map(([name, e]) => tokens.every((t) => e.relList.supports(t)) ? name : tokens.some((t) => e.relList.supports(t)) ? name + ' some' : name + ' none').join();
    \\globalThis.thrown = (steps) => { try { return String(steps()); } catch (e) { return e.name; } };
;

fn answers() !void {
    const page = try kept_page.Page.open(kept_page.markup);
    defer page.close();
    // In the page, whose lists have no instance, and in an isolated world, whose have one.
    const world = try browser_mod.isolated_worlds.createIsolatedWorld(try page.realm(), 1, "__node650_rel__", false);
    for ([_]@TypeOf(world){ try page.realm(), world }) |realm| {
        try kept_page.expectIn(realm, elements ++ "\n'made'", "made");
        for ([_]struct { []const u8, []const u8 }{
            .{ "says('noopener', 'noreferrer', 'opener')", "a,area,form,svg" },
            .{ "says('NoOpener', 'NOREFERRER', 'oPENER')", "a,area,form,svg" },
            // What a link's rel supports, what no element's does, and what is no token.
            .{ "says('stylesheet', 'preload', 'external', 'author', 'nofollow', 'nope', '', ' noopener', 'noopener opener')", "a none,area none,form none,svg none" },
            .{ "Object.values(rels).map((e) => thrown(() => e.relList.supports())).join()", "TypeError,TypeError,TypeError,TypeError" },
            .{ "(() => { const l = document.createElement('link').relList; return [l.supports('stylesheet'), l.supports('noopener')].join(); })()", "true,false" },
            // An attribute that defines none.
            .{ "[['a', 'classList'], ['a', 'part'], ['output', 'htmlFor']].map(([name, list]) => thrown(() => document.createElement(name)[list].supports('noopener'))).join()", "TypeError,TypeError,TypeError" },
        }) |row| try kept_page.expectIn(realm, row[0], row[1]);
    }
}

test "node650 rel: a relList says which link types its element follows" {
    try helpers.onFreshThread(answers);
}
