//! Cascade layers: where a layer stands that is named behind a condition, and which of two @property and @font-face rules for one name counts (Cascade 5 6.4).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const Row = struct { is: []const u8, sheet: []const u8 };

fn expectRows(what: []const u8, rows: []const Row) !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = '<p id=one>x</p>'; globalThis.sheet = document.head.appendChild(document.createElement('style'));");
    var wrong: usize = 0;
    for (rows) |row| {
        const script = try std.fmt.allocPrint(testing.allocator, "sheet.textContent = `{s}`; {s}", .{ row.sheet, what });
        defer testing.allocator.free(script);
        const said = try page.evaluate(script);
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, said, row.is)) continue;
        wrong += 1;
        std.debug.print("{s}: {s}, not {s}\n", .{ row.sheet, said, row.is });
    }
    try testing.expectEqual(0, wrong);
}

fn ordered() !void {
    try expectRows("String(getComputedStyle(one).zoom * 1)", &.{
        .{ .is = "2", .sheet = "@layer a { p { zoom: 1 } } @layer b { p { zoom: 2 } } @layer a { p { zoom: 3 } }" },
        // A layer behind a false condition has no place from there.
        .{ .is = "2", .sheet = "@media (max-width: 1px) { @layer b { p { zoom: 4 } } @layer a {} } @layer a { p { zoom: 1 } } @layer b { p { zoom: 2 } }" },
        .{ .is = "1", .sheet = "@media (min-width: 1px) { @layer b { p { zoom: 2 } } @layer a {} } @layer a { p { zoom: 1 } }" },
        .{ .is = "2", .sheet = "@media (max-width: 1px) { @layer b, a; } @layer a, b; @layer b { p { zoom: 2 } } @layer a { p { zoom: 1 } }" },
        .{ .is = "2", .sheet = "@media (max-width: 1px) { @layer c.b; } @layer c.a { p { zoom: 1 } } @layer c.b { p { zoom: 2 } }" },
        // One in an element's own condition has it all the same.
        .{ .is = "1", .sheet = "@container (min-width: 1000000px) { @layer b {} @layer a {} } @layer a { p { zoom: 1 } } @layer b { p { zoom: 2 } }" },
    });
}

test "a layer has its place from where it is named and its condition holds (Refs #2483)" {
    try helpers.onFreshThread(ordered);
}

fn registered() !void {
    try expectRows("getComputedStyle(one).getPropertyValue('--x')", &.{
        .{ .is = "1", .sheet = "@property --x { syntax: '<number>'; inherits: false; initial-value: 1 } @layer a { @property --x { syntax: '<number>'; inherits: false; initial-value: 2 } }" },
        .{ .is = "2", .sheet = "@layer b, a; @layer a { @property --x { syntax: '<number>'; inherits: false; initial-value: 2 } } @layer b { @property --x { syntax: '<number>'; inherits: false; initial-value: 1 } }" },
        .{ .is = "3", .sheet = "@layer a { @property --x { syntax: '<number>'; inherits: false; initial-value: 2 } @property --x { syntax: '<number>'; inherits: false; initial-value: 3 } }" },
    });
}

test "of two @property rules for one name that of the stronger layer counts (Refs #2483)" {
    try helpers.onFreshThread(registered);
}

fn named() !void {
    try expectRows("String(sheet.sheet.cssRules.length)", &.{
        .{ .is = "0", .sheet = "@layer 123 { p { zoom: 2 } }" },
        .{ .is = "0", .sheet = "@layer foo.123 {}" },
        .{ .is = "0", .sheet = "@layer - {}" },
        .{ .is = "0", .sheet = "@layer a, -1;" },
        .{ .is = "3", .sheet = "@layer a1 {} @layer -a.--b {} @layer a, b.c;" },
    });
}

test "the name of a layer is an identifier (Refs #2483)" {
    try helpers.onFreshThread(named);
}

/// Ahem's letters are squares; the face that is to count has them half as large. The letters and the lengths in "ch" are of the same face.
fn faced() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    if (platform.capabilities.font_decoding == .unsupported) return error.SkipZigTest;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/wpt/fonts/Ahem.ttf", testing.allocator, .limited(1 << 20));
    defer testing.allocator.free(bytes);
    const encoder = std.base64.standard.Encoder;
    const encoded = try testing.allocator.alloc(u8, encoder.calcSize(bytes.len));
    defer testing.allocator.free(encoded);
    const page = try helpers.Page.open();
    defer page.close();
    const given = try std.fmt.allocPrint(testing.allocator, "const src = 'font-family: f; src: url(data:font/ttf;base64,{s})';", .{encoder.encode(encoded, bytes)});
    defer testing.allocator.free(given);
    try page.run(given);
    try page.run(
        \\const whole = `@font-face { ${src} }`, half = `@font-face { ${src}; size-adjust: 50% }`, other = `@font-face { ${src}; size-adjust: 25%; unicode-range: U+4E00-9FFF }`;
        \\const sheet = document.head.appendChild(document.createElement('style')), later = document.head.appendChild(document.createElement('style'));
        \\const box = document.body.appendChild(document.createElement('div')), long = document.body.appendChild(document.createElement('div'));
        \\box.style.cssText = 'position: absolute; font: 40px f'; box.textContent = 'xx'; long.style.cssText = 'font: 40px f; width: 2ch'; const off = [];
        \\const row = (what, first, second = '') => { sheet.textContent = first; box.offsetWidth; later.textContent = second; const is = `${box.getBoundingClientRect().width} ${getComputedStyle(long).width}`; if (is !== '40 40px') off.push(`${what}: ${is}`); };
        \\row('the later of two', whole + half); row('with one of other letters behind', whole + half + other); row('beside a layer', `${half} @layer { ${whole} }`);
        \\row('of two layers', `@layer a, b; @layer b { ${half} } @layer a { ${whole} }`); row('a weaker one comes', `@layer a, b; @layer b { ${half} }`, `@layer a { ${whole} }`);
        \\row('a stronger one comes', `@layer a, b; @layer a { ${whole} }`, `@layer b { ${half} }`); row('the other way round', `@layer a { ${half} } @layer b { ${whole} }`);
    );
    const said = try page.evaluate("off.join('; ')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("the other way round: 80 80px", said);
}

test "of the faces of one family that have a letter, the last one of the strongest layer counts (Refs #2483)" {
    try helpers.onFreshThread(faced);
}
