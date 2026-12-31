//! A file's control is as large as its button, whatever its style says and whenever that says it (GitHub #2414). It had the size of the first such control of the same style of
//! its own, and none of a height or a width that the button has. The heights are those of Chrome 160, Firefox 162 and Safari 27.3 for a default font as here; how wide it is
//! differs in all three (src/platform/kit/html_layout/replaced.zig `fileWidth`), and here it is what the button and the label need.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn sizes() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const rules = { a: 'height: 94px', b: 'display: none', c: 'padding: 20px; font-size: 30px', d: 'margin: 0 50px 10px 0', g: 'width: 300px', h: 'width: 300px; box-sizing: content-box; padding: 0 10px', j: 'height: 60px; box-sizing: content-box; padding: 5px; border: 0', n: 'min-height: 50px' };
        \\const sheet = document.head.appendChild(document.createElement('style'));
        \\sheet.textContent = 'input { display: block; margin: 0 }' + Object.entries(rules).map(([id, rule]) => `#${id}::file-selector-button { ${rule} }`).join('');
        \\for (const id of ['z', ...Object.keys(rules)]) { const field = document.createElement('input'); field.type = 'file'; field.id = id; document.body.append(field); }
        \\globalThis.high = (id) => document.getElementById(id).offsetHeight; globalThis.wide = (id) => document.getElementById(id).offsetWidth;
        \\globalThis.rule = (text) => sheet.sheet.insertRule(text, sheet.sheet.cssRules.length);
    );
    var off: usize = 0;
    for ([_]struct { []const u8, []const u8 }{
        .{ "['z', 'a', 'd', 'j', 'n'].map(high).join(' ')", "21 94 31 70 50" },
        .{ "high('b') < high('z') && high('c') > 70", "true" },
        // The button's margin box, 4 px and the label.
        .{ "wide('z') === 253 && wide('b') === 253 && wide('h') === wide('g') + 24 && wide('g') > 385 && wide('g') < 400", "true" },
        // A rule that comes later, and one that goes.
        .{ "rule('#z::file-selector-button { padding: 9px }'); high('z')", "37" },
        .{ "document.getElementById('a').className = 'low'; rule('.low::file-selector-button { height: 40px !important }'); high('a')", "40" },
        .{ "document.getElementById('a').className = ''; high('a')", "94" },
        .{ "sheet_rules = document.styleSheets[0]; sheet_rules.deleteRule(sheet_rules.cssRules.length - 2); high('z')", "21" },
        // A length of its own stands.
        .{ "document.getElementById('a').style.height = '30px'; high('a')", "30" },
    }) |row| {
        const got = try page.evaluate(row[0]);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, row[1])) continue;
        std.debug.print("{s}: {s} and not {s}\n", .{ row[0], got, row[1] });
        off += 1;
    }
    if (off != 0) try page.run("throw Error(['z', 'a', 'b', 'c', 'd', 'g', 'h', 'j', 'n'].map((id) => `${id} ${wide(id)}x${high(id)}`).join(', '))");
}

test "a file's control has room for its button" {
    try helpers.onFreshThread(sizes);
}
