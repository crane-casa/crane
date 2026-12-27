//! What a sheet with many @font-face rules costs a page that is laid out already (GitHub #514): the elements are gone over once for all of its families, and not at
//! all where none of those is one that is installed. (Spotify's start page has 172 rules of 27 families, in sheets that come after its first layout.) And of the
//! elements whose list names the family of a font that comes, the layout is told of those that have other fonts for it.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// Families whose fonts nobody has loaded, all in the list of the page's texts, and more faces of theirs: how often the elements are gone over for each change of the
/// sheets. A family that is installed is the page's own with its first face and no more with its last, and the elements are gone over once for all of a sheet's.
const sheets = [_]struct { what: []const u8, change: []const u8, walks: u64 }{
    .{ .what = "a sheet of forty families comes", .change = "globalThis.forty = sheet(all(400));", .walks = 0 },
    .{ .what = "one of installed ones", .change = "globalThis.first = sheet(theirs(400));", .walks = 1 },
    .{ .what = "one with other faces of the same families", .change = "globalThis.other = sheet(theirs(700) + all(700));", .walks = 0 },
    .{ .what = "the first goes", .change = "first.remove();", .walks = 0 },
    .{ .what = "and the other", .change = "other.remove();", .walks = 1 },
    .{ .what = "the forty go", .change = "forty.remove();", .walks = 0 },
    .{ .what = "two come at once, one of them with families of its own", .change = "sheet(face('Arial', 400) + face('Arial', 700)); sheet(face('Verdana', 400) + face('Family 1', 400));", .walks = 1 },
    .{ .what = "a sheet that a script made is adopted", .change = "globalThis.made = new CSSStyleSheet(); made.replaceSync(theirs(400)); document.adoptedStyleSheets = [made];", .walks = 1 },
    .{ .what = "it is left out", .change = "document.adoptedStyleSheets = [];", .walks = 1 },
    .{ .what = "it comes again with all of its rules in one", .change = "made.replaceSync(`@media all { ${theirs(400)} }`); document.adoptedStyleSheets = [made];", .walks = 1 },
    .{ .what = "which goes", .change = "made.deleteRule(0);", .walks = 1 },
    .{ .what = "many that a script added", .change = "for (let i = 0; i < 20; i++) document.fonts.add(new FontFace(i % 2 ? 'Times' : 'Courier', 'url(nowhere.woff)', { unicodeRange: 'U+4E00-9FFF' }));", .walks = 2 },
    .{ .what = "go at once", .change = "document.fonts.clear();", .walks = 1 },
};

fn sheetsCome() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.face = (name, weight) => `@font-face { font-family: "${name}"; src: url(nowhere.woff); font-weight: ${weight}; unicode-range: U+4E00-9FFF }`;
        \\const names = Array.from({ length: 40 }, (_, i) => 'Family ' + i), installed = ['Arial', 'Helvetica', 'Times', 'Times New Roman', 'Courier', 'Courier New', 'Verdana', 'DejaVu Sans', 'DejaVu Serif'];
        \\globalThis.all = (weight) => names.map((name) => face(name, weight)).join(''); globalThis.theirs = (weight) => installed.map((name) => face(name, weight)).join('');
        \\globalThis.sheet = (text) => { const e = document.createElement('style'); e.textContent = text; document.head.append(e); return e; };
        \\document.body.style.fontFamily = [...names, ...installed].map((name) => `"${name}"`).join(', '); document.body.innerHTML = '<p>a text</p>'.repeat(20); document.body.offsetHeight;
    );
    try page.settle();
    for (sheets) |row| {
        errdefer std.debug.print("{s}\n", .{row.what});
        var counts: dom.work_counts.Counts = .{};
        const counting = dom.work_counts.overrideForTest(&counts);
        defer counting.restore();
        try page.run(row.change);
        try page.settle();
        try page.run("document.body.offsetHeight;");
        try testing.expectEqual(row.walks, counts.font_walks);
    }
}

test "a sheet of many families tells the layout of all of them at once" {
    try helpers.onFreshThread(sheetsCome);
}

/// What comes and goes, and of how many elements the layout is told. (Three paragraphs and the box around them, twice.)
const faces = [_]struct { what: []const u8, change: []const u8, tells: u64 }{
    .{ .what = "the font of three texts comes", .change = "document.fonts.add(late);", .tells = 4 },
    .{ .what = "a second face of the family, of a weight that no text has", .change = "document.fonts.add(new FontFace('late', bytes('Inter-VF.subset.ttf'), { weight: '700' }));", .tells = 0 },
    // (Of other letters than the texts', which so never ask for it.)
    .{ .what = "one of the family and the weight that has not loaded", .change = "document.fonts.add(globalThis.absent = new FontFace('late', 'url(nowhere.woff)', { unicodeRange: 'U+4E00-9FFF' }));", .tells = 0 },
    .{ .what = "a font of a family that no text names", .change = "document.fonts.add(new FontFace('nobody', bytes('Lato-Medium.ttf')));", .tells = 0 },
    .{ .what = "the font of the three goes", .change = "document.fonts.delete(late);", .tells = 4 },
    .{ .what = "and the other one of its weight, which leaves them to the second", .change = "document.fonts.delete(absent);", .tells = 4 },
    .{ .what = "one of their weight is on its way, and could not be had", .change = "document.fonts.add(new FontFace('late', 'url(data:font/ttf,nothing)'));", .tells = 8 },
    .{ .what = "one whose name is a string comes", .change = "document.fonts.add(quoted);", .tells = 4 },
    .{ .what = "its family is another one, which three other texts have", .change = "quoted.family = 'late';", .tells = 8 },
    .{ .what = "one that has not loaded is of another family too", .change = "document.fonts.add(globalThis.absent = new FontFace('Late Sans 3', 'url(nowhere.woff)')); absent.family = 'nobody else';", .tells = 0 },
    .{ .what = "all of them go", .change = "document.fonts.clear();", .tells = 4 },
    // (One font after the other.)
    .{ .what = "two adopted sheets have the family", .change = "document.adoptedStyleSheets = twice; document.fonts.forEach((face) => face.load());", .tells = 8 },
    .{ .what = "their order is another", .change = "document.adoptedStyleSheets = [twice[1], twice[0]];", .tells = 4 },
};

fn facesCome() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try @import("evt657_web_fonts_test.zig").giveFiles(page);
    try page.run(
        \\globalThis.bytes = (name) => Uint8Array.from(atob(files[name]), (c) => c.charCodeAt(0)); globalThis.late = new FontFace('late', bytes('Exo-DemiBold.otf')); globalThis.quoted = new FontFace('late sans 3', bytes('Exo-DemiBold.otf'));
        \\globalThis.twice = ['Exo-DemiBold.otf', 'Lato-Medium.ttf'].map((name) => { const made = new CSSStyleSheet(); made.replaceSync(`@font-face { font-family: late; src: url(data:font/ttf;base64,${files[name]}) }`); return made; });
        \\document.body.style.font = '16px arial'; document.body.innerHTML = '<p>a text in Arial</p>'.repeat(20) + ['late', '"Late Sans 3"'].map((name) => `<div style='font-family: ${name}, arial'>${'<p>To AV</p>'.repeat(3)}</div>`).join('');
        \\document.body.offsetHeight;
    );
    try page.settle();
    for (faces) |row| {
        errdefer std.debug.print("{s}\n", .{row.what});
        var counts: dom.work_counts.Counts = .{};
        const counting = dom.work_counts.overrideForTest(&counts);
        defer counting.restore();
        try page.run(row.change);
        try page.settle();
        try page.run("document.body.offsetHeight;");
        try testing.expectEqual(row.tells, counts.font_tells);
    }
}

test "a font that comes or goes is told to the texts that have other fonts for it" {
    try helpers.onFreshThread(facesCome);
}
