//! A sheet that comes has the rules of that one read for their names, not those of every sheet that is there (GitHub #2259).
//!
//! What a change of an element can reach is told by the names in the selectors of all sheets. A sheet with a rule for any element, `*` or `::before`, may give
//! every element another style, and with it those names were thrown away and read again out of every sheet, though they say the same whatever the elements'
//! styles are. It was 464 of 4,753 million cycles until a recorded page of a forum has loaded, which gets 93 sheets while it is built.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const sheets = 40;

fn eachOnce() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.head.innerHTML = '<style>p { transition: opacity 1s; color: rgb(1, 2, 3) }</style>'; document.body.innerHTML = '<p id=one>x</p><p id=two>x</p>'; document.body.offsetHeight;" ++
        "function another(i) { const sheet = document.createElement('style'); sheet.textContent = `*, ::before { --any-${i}: ${i} } .name${i} { opacity: 0.5; color: rgb(${i}, 0, 0) }`; document.head.append(sheet); " ++
        "document.body.offsetHeight; one.className = 'name' + i; if (getComputedStyle(one).color !== `rgb(${i}, 0, 0)`) throw 'the name of the last sheet reaches nothing: ' + i; " ++
        "if (i > 0) { one.className = 'name' + (i - 1); if (getComputedStyle(one).color !== `rgb(${i - 1}, 0, 0)`) throw 'nor that of the one before: ' + i } }");
    var counts: dom.work_counts.Counts = .{};
    {
        const counting = dom.work_counts.overrideForTest(&counts);
        defer counting.restore();
        try page.run(std.fmt.comptimePrint("for (let i = 0; i < {d}; i++) another(i);", .{sheets}));
    }
    if (counts.sheets_named > sheets + 2) std.debug.print("{d} sheets read for their names as {d} came\n", .{ counts.sheets_named, sheets });
    try testing.expect(counts.sheets_named >= sheets and counts.sheets_named <= sheets + 2);
    // One that goes takes nothing from the others.
    try page.run("document.querySelectorAll('style')[3].remove(); document.body.offsetHeight; one.className = 'name2'; if (getComputedStyle(one).color !== 'rgb(0, 0, 0)' && getComputedStyle(one).color !== 'rgb(1, 2, 3)') throw 'a rule of a sheet that went: ' + getComputedStyle(one).color; " ++
        "one.className = 'name3'; if (getComputedStyle(one).color !== 'rgb(3, 0, 0)') throw 'a rule of a sheet that stays';");
}

/// The names that an element is asked for by a change of its classes have numbers, and those of a sheet that comes are given them beside the others, which keep
/// theirs: each sheet made all of them anew, names times sheets.
fn numberedOnce() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.head.innerHTML = '<style>.first p, .second:has(.third) { transition: opacity 1s; color: rgb(1, 2, 3) }</style>'; document.body.innerHTML = '<div id=one><p id=two>x</p></div>'; document.body.offsetHeight; one.className = 'some'; document.body.offsetHeight;" ++
        "function another(i) { const sheet = document.createElement('style'); sheet.textContent = `.a${i} p { color: rgb(${i}, 0, 0) } .b${i} + div p, .c${i} p { color: rgb(${i}, 1, 0) } .first:has(.d${i}) p { color: rgb(${i}, 2, 0) }`; document.head.append(sheet); " ++
        "document.body.offsetHeight; const color = () => getComputedStyle(two).color; one.className = 'a' + i; if (color() !== `rgb(${i}, 0, 0)`) throw 'a name of the last sheet: ' + i + ' ' + color(); " ++
        "one.className = 'c' + i; if (color() !== `rgb(${i}, 1, 0)`) throw 'another of the last sheet: ' + i; one.className = 'first'; if (color() !== 'rgb(1, 2, 3)') throw 'the first sheet: ' + i; " ++
        "two.className = 'd' + i; if (color() !== `rgb(${i}, 2, 0)`) throw 'what has it: ' + i; two.className = ''; if (color() !== 'rgb(1, 2, 3)') throw 'and has it no more: ' + i; " ++
        "if (i > 0) { one.className = 'a' + (i - 1); if (color() !== `rgb(${i - 1}, 0, 0)`) throw 'the one before: ' + i } one.className = ''; if (color() !== 'rgb(0, 0, 0)') throw 'no name: ' + i }");
    var counts: dom.work_counts.Counts = .{};
    {
        const counting = dom.work_counts.overrideForTest(&counts);
        defer counting.restore();
        try page.run(std.fmt.comptimePrint("for (let i = 0; i < {d}; i++) another(i);", .{sheets}));
    }
    // Four of each sheet's own, and `first`, which each says more of.
    if (counts.names_numbered > 5 * sheets) std.debug.print("{d} names numbered as {d} sheets of four came\n", .{ counts.names_numbered, sheets });
    try testing.expect(counts.names_numbered >= 4 * sheets and counts.names_numbered <= 5 * sheets);
}

test "a sheet that comes has its own rules read for their names, not those of all" {
    try helpers.onFreshThread(eachOnce);
}

test "the names of a sheet that comes are numbered beside those of the others, which keep their numbers" {
    try helpers.onFreshThread(numberedOnce);
}
