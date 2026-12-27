//! What a call gives script is whole at whichever of its allocations a collection comes (GitHub #1632).
//!
//! `getComputedStyle(element)` answers a held object (engines/v8/held_objects.zig): its field holds the element's own
//! wrapper, the page's, in every world. An element that only an isolated world's script has reached - what an agent's
//! automation makes and asks about - has none, so the call made one, and nothing held it while the call made the object
//! that was to: a young collection there took it, and the field was written from an emptied handle. The process ended,
//! on 3 of 86 loads of recorded pages.
//!
//! So each call here is made with a collection at every one of its allocations (every_allocation.zig), in the page's
//! world and in an isolated one, and its answer is asked for what it must know: the element it is of.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");
const every_allocation = @import("every_allocation.zig");
const Page = fixture.Page;

const style =
    \\make: () => document.body.appendChild(document.createElement('i')),
    \\call: (element) => getComputedStyle(element),
    \\right: (element, got, room) => {
    \\  element.setAttribute('style', '--room: ' + room);
    \\  const read = isHeldOf(got, element) && got.getPropertyValue('--room') === String(room);
    \\  element.remove();
    \\  return read;
    \\},
;

fn isolateOf(page: *const Page) *ffi.Isolate {
    return @ptrCast(@alignCast(page.agent));
}

test "sites2: a collection comes at the allocation there is no room for" {
    var page = try Page.make();
    defer page.end();
    const isolate = isolateOf(&page);
    for (0..40) |i| {
        const room: u32 = @intCast(i * 8);
        try testing.expect(ffi.v8_test_Isolate_LeaveYoung(isolate, room));
        const last = ffi.v8_Isolate_CollectionSerial(isolate);
        // Strings of 16 bytes: those that have room, and one.
        var made: u32 = 0;
        while (ffi.v8_Isolate_CollectionSerial(isolate) == last) : (made += 1) {
            ffi.v8_String_Dispose(ffi.v8_String_NewFromUtf8(isolate, "text", 4) orelse return error.NoString);
        }
        try testing.expectEqual(room / 16 + 1, made);
    }
}

test "sites2: the page's getComputedStyle() is its element's at whichever allocation a collection comes" {
    var page = try Page.make();
    defer page.end();
    try every_allocation.install(page.realm);
    try fixture.ok(page.realm, "everyAllocation({ " ++ style ++ " least: 3 })");
}

test "sites2: an isolated world's getComputedStyle() is its element's, of one that the page never had" {
    var page = try Page.make();
    defer page.end();
    const world = try page.world(1);
    try every_allocation.install(world);
    // The first makes what the realm makes once.
    try fixture.ok(world, "const first = document.createElement('i'); isWrappedForPage(first) || !isHeldOf(getComputedStyle(first), first) || !isWrappedForPage(first) ? 'no' : 'ok'");
    // Two objects are made, the element's wrapper and the computed style: more collections than one of them can have, 24 bytes long.
    try fixture.ok(world, "everyAllocation({ " ++ style ++ " least: 4 })");
}

test "sites2: an isolated world's getComputedStyle() is its element's, of one whose wrapper the page let go of" {
    var page = try Page.make();
    defer page.end();
    const world = try page.world(1);
    try every_allocation.install(world);
    try fixture.ok(world, "everyAllocation({ " ++ style ++ " before: wrapForPage, least: 3 })");
}

/// An attribute whose value is a kept object of the page's (codegen's `kept_objects`), and an object with an instance in every
/// other world: an element that has it, and what the value must know of the element, `el`, changed after it was read.
const Kept = struct { attribute: []const u8, tag: []const u8, right: []const u8 };

const kept = [_]Kept{
    .{ .attribute = "style", .tag = "i", .right = "(el.setAttribute('style', '--n: ' + n), got.getPropertyValue('--n') === String(n))" },
    .{ .attribute = "classList", .tag = "i", .right = "(el.className = 'n' + n, got.value === 'n' + n)" },
    .{ .attribute = "relList", .tag = "a", .right = "(el.setAttribute('rel', 'n' + n), got.value === 'n' + n)" },
    .{ .attribute = "part", .tag = "i", .right = "(el.setAttribute('part', 'n' + n), got.value === 'n' + n)" },
    .{ .attribute = "attributes", .tag = "i", .right = "(el.setAttribute('n', n), got.getNamedItem('n').value === String(n))" },
    .{ .attribute = "dataset", .tag = "i", .right = "(el.setAttribute('data-n', n), got.n === String(n))" },
    .{ .attribute = "childNodes", .tag = "i", .right = "(el.append(String(n)), got.length === 1 && got[0].data === String(n))" },
    .{ .attribute = "children", .tag = "i", .right = "(el.append(document.createElement('b')), got.length === 1 && got[0] === el.firstChild)" },
    .{ .attribute = "rows", .tag = "table", .right = "(el.insertRow(), got.length === 1 && got[0] === el.firstChild.firstChild)" },
    .{ .attribute = "rows", .tag = "tbody", .right = "(el.insertRow(), got.length === 1 && got[0] === el.firstChild)" },
    .{ .attribute = "cells", .tag = "tr", .right = "(el.insertCell(), got.length === 1 && got[0] === el.firstChild)" },
    .{ .attribute = "tBodies", .tag = "table", .right = "(el.createTBody(), got.length === 1 && got[0] === el.firstChild)" },
    .{ .attribute = "labels", .tag = "input", .right = "(document.createElement('label').append(el), got.length === 1 && got[0] === el.parentNode)" },
};

test "sites2: every attribute that codegen lists as a kept object's is asked here" {
    @setEvalBranchQuota(400_000);
    inline for (comptime @typeInfo(interfaces).@"struct".decl_names) |decl| {
        const Owner = @field(interfaces, decl);
        // hasdecl: codegen writes the table pub, into the generated interfaces of its list alone (codegen/writer.zig writeKeptObjects).
        if (comptime @TypeOf(Owner) != type or @typeInfo(Owner) != .@"struct" or !@hasDecl(Owner, "kept_objects")) continue;
        inline for (Owner.kept_objects) |row| {
            const name = row[0]["get_".len..];
            for (kept) |one| {
                if (std.mem.eql(u8, one.attribute, name)) break;
            } else {
                std.debug.print("{s}.{s}: no row of `kept`\n", .{ decl, name });
                return error.NotAsked;
            }
        }
    }
}

test "sites2: a kept object is its element's at whichever allocation a collection comes, the page's and a world's" {
    var page = try Page.make();
    defer page.end();
    const world = try page.world(1);
    for ([_]runtime.Context{ page.realm, world }) |realm| {
        try every_allocation.install(realm);
        for (kept) |one| {
            var buffer: [1024]u8 = undefined;
            // The page's is a held object, a world's the object with an instance that the attribute's getter makes.
            try fixture.ok(realm, try std.fmt.bufPrint(&buffer,
                \\(() => {{
                \\  const answer = everyAllocation({{
                \\    make: () => document.createElement('{s}'),
                \\    call: (el) => el.{s},
                \\    right: (el, got, n) => isHeldOf(got, el) === {} && got === el.{s} && {s},
                \\    least: 2,
                \\  }});
                \\  return answer === 'ok' ? 'ok' : '{s} of {s}: ' + answer;
                \\}})()
            , .{ one.tag, one.attribute, realm == page.realm, one.attribute, one.right, one.attribute, one.tag }));
        }
    }
}

test "sites2: an object without an instance that reaches another world is whole at whichever allocation a collection comes" {
    const Handed = struct { made: []const u8, right: []const u8, least: u8 };
    const handed = [_]Handed{
        .{ .made = "getComputedStyle(document.body.firstChild)", .right = "isHeldOf(got, document.body.firstChild)", .least = 3 },
        .{ .made = "document.body.firstChild.classList", .right = "(document.body.firstChild.className = 'n' + room, got.value === 'n' + room)", .least = 0 },
        .{ .made = "new XMLSerializer()", .right = "got instanceof XMLSerializer && got.serializeToString(document.createTextNode('x')) === 'x'", .least = 3 },
    };
    for (handed) |one| {
        var page = try Page.make();
        defer page.end();
        const world = try page.world(1);
        for ([_][2]runtime.Context{ .{ page.realm, world }, .{ world, page.realm } }) |pair| {
            const from, const to = pair;
            var buffer: [1024]u8 = undefined;
            try fixture.ok(from, "document.body.firstChild || document.body.append(document.createElement('i')); 'ok'");
            try fixture.ok(from, try std.fmt.bufPrint(&buffer, "document.body.onclick = () => document.body.dispatchEvent(new CustomEvent('hand', {{ detail: {s} }})); 'ok'", .{one.made}));
            try every_allocation.install(to);
            try fixture.ok(to, try std.fmt.bufPrint(&buffer,
                \\document.body.addEventListener('hand', (event) => {{ globalThis.handed = event; }});
                \\everyAllocation({{
                \\  make: () => (document.body.dispatchEvent(new Event('click')), handed),
                \\  call: (event) => event.detail,
                \\  right: (event, got, room) => {s},
                \\  least: {d},
                \\}})
            , .{ one.right, one.least }));
            try fixture.ok(from, "document.body.onclick = null; 'ok'");
        }
    }
}

test "sites2: what a world reads of a style sheet lives, at whichever allocation of its two wrappers a collection comes" {
    var page = try Page.make();
    defer page.end();
    const world = try page.world(1);
    // A collection comes with each word less than a wrapper needs. In a build whose platform objects are never young (-Dv8-young-objects=false)
    // these have two words, and not a third for the number of their record.
    const words: u8 = if (v8.young_objects.enabled) 3 else 2;
    for ([_]runtime.Context{ page.realm, world }) |realm| {
        try every_allocation.install(realm);
        // Each is made with the page's wrapper of it, for the next read to find it by (engine.wrapForWalk), and a world's read
        // makes the world's own beside that one, which nothing holds yet.
        for ([_][]const u8{ "sheet.cssRules", "sheet.cssRules[0]", "sheet.cssRules[0].style", "sheet.media" }) |read| {
            var buffer: [1024]u8 = undefined;
            try fixture.ok(realm, try std.fmt.bufPrint(&buffer,
                \\everyAllocation({{
                \\  make: () => {{ const sheet = new CSSStyleSheet(); sheet.insertRule('a {{ color: red }}'); return sheet; }},
                \\  call: (sheet) => {s},
                \\  right: (sheet, got) => got === {s} && got !== undefined,
                \\  least: {d},
                \\}})
            , .{ read, read, words }));
        }
    }
}
