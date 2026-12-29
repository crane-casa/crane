//! Lane bst598 (GitHub #2148): what a node keeps for an isolated world (src/runtime/engines/v8/held_objects.zig, "Isolated worlds"), in a page
//! of a browser, whose client reads it from a world of its own as an automation tool does.
//!
//! The random test is the page's own of GitHub #945 (node650_kept_page.zig `model`), run by the client: elements that are made, marked, moved
//! between documents, held and dropped, with collections of either kind between, and after each step every object is the one it was, with what
//! script put on it. The page's script does the same to its own objects of the same elements beside it. At the end two frames go, while the
//! client has objects of theirs. (An element that was made in a frame has no wrapper in a world once the frame has gone: so none is asked for.)
//! The engine's side: tests/v8/bst598_world_kept_test.zig.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const engine = @import("engine");
const helpers = @import("edges_node_holders_helpers.zig");
const kept_page = @import("node650_kept_page.zig");

const Page = kept_page.Page;
const expectIn = kept_page.expectIn;

/// The page marks the objects of what the client's documents have, and finds each as it left it.
const beside =
    \\globalThis.marks = new Map(); let mark = 0;
    \\globalThis.beside = () => {
    \\  const own = document.querySelectorAll('[id^=e]');
    \\  for (const e of own) for (const kind of ['classList', 'attributes', 'children', 'childNodes']) {
    \\    const was = marks.get(e.id + kind), o = e[kind];
    \\    if (o.page !== was) throw new Error(`the page's ${kind} of ${e.id} says ${o.page}, was ${was}`);
    \\    if (Object.getOwnPropertySymbols(o).length) throw new Error(`the page's ${kind} of ${e.id} has the client's mark`);
    \\    if (++mark % 3 === 0) marks.set(e.id + kind, o.page = mark);
    \\  }
    \\  return 'ok';
    \\};
;

fn manySteps() !void {
    const page = try Page.open("<!doctype html><body></body>");
    defer page.close();
    try page.run(beside);
    const world = try browser_mod.isolated_worlds.createIsolatedWorld(try page.realm(), 1, "__bst598_kept__", false);
    try expectIn(world, kept_page.model ++ " 'ok'", "ok");
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    var buffer: [64]u8 = undefined;
    const seed = random.int(u31);
    errdefer std.debug.print("the client's seed is {d}\n", .{seed});
    try expectIn(world, try std.fmt.bufPrint(&buffer, "start({d}); 'ok'", .{seed}), "ok");
    for (0..90) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        try expectIn(world, "step(24); 'ok'", "ok");
        try page.expectText("beside()", "ok");
        switch (random.uintLessThan(u8, 6)) {
            // Young collections, for they alone may take an object of an element that lives.
            0, 1, 2 => try expectIn(world, "many(); document.createElement('i'); 'ok'", "ok"),
            3 => try page.run("TestUtils.gc();"),
            4 => try page.collect(),
            else => {},
        }
        try expectIn(world, "step(0); 'ok'", "ok");
    }
    // What is left of the frames' is the client's when they go: objects with its marks and without, and one element of each.
    for (0..2) |_| {
        try expectIn(world, "globalThis.left = frames.flatMap((f) => [...f.contentDocument.querySelectorAll('*')].flatMap((e, i) => i % 5 ? [e.children, e.classList, e.style] : [e])); 'ok'", "ok");
        try expectIn(world, "dropAll(); end(); 'ok'", "ok");
        try page.collect();
        try expectIn(world, "delete globalThis.left; step(24); 'ok'", "ok");
    }
    try expectIn(world, "dropAll(); 'ok'", "ok");
    try page.collect();
}

test "bst598: each object that a node keeps for a client's world is the one it was, with what the client put on it, over collections, documents and a frame's end" {
    try helpers.onFreshThread(manySteps);
}

/// What an automation tool asks of the rows of a page, from a world of its own.
fn aClientReads() !void {
    const page = try Page.open(
        \\<!doctype html><body><ul id=list></ul><script>
        \\document.getElementById('list').innerHTML = Array.from({ length: 300 }, (_, i) => `<li class="row r${i % 3}" data-n=${i}><a href="#${i}">row ${i}</a><b>${i * 7}</b></li>`).join('');
        \\</script></body>
    );
    defer page.close();
    const world = try browser_mod.isolated_worlds.createIsolatedWorld(try page.realm(), 1, "__bst598_reads__", false);
    const reads =
        \\[...document.querySelectorAll('li')].map((r) => [r.children.length, r.children[1].textContent, r.childNodes[0] === r.firstChild, r.classList.contains('r1'), r.classList[0], r.dataset.n, r.style.display,
        \\  r.attributes.class.value, r.attributes.length, [...r.children].map((c) => c.localName).join('')].join()).join(';')
    ;
    const seen = try engine.evaluateClassicScriptToString(try page.realm(), .{ .utf8 = reads }, "", null, testing.allocator, .{ .report = said });
    defer testing.allocator.free(seen);
    try testing.expect(std.mem.startsWith(u8, seen, "2,0,true,false,row,0,,row r0,2,ab;2,7,true,true,row,1,,row r1,2,ab;"));
    for (0..3) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        try expectIn(world, reads, seen);
        if (round == 1) try page.collect();
    }
    // What the client puts on one is there, and not for the page.
    try expectIn(world, "document.querySelectorAll('li').forEach((r, i) => { r.children.mark = i; }); 'ok'", "ok");
    try page.collect();
    try expectIn(world, "String([...document.querySelectorAll('li')].every((r, i) => r.children.mark === i))", "true");
    try page.expectText("String([...document.querySelectorAll('li')].some((r) => 'mark' in r.children))", "false");
}

fn said(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("line {d}: {s}\n", .{ info.lineno, info.message });
}

test "bst598: a client reads of a page from its own world what the page's script reads" {
    try helpers.onFreshThread(aClientReads);
}
