//! Popovers: what the `popover` attribute reads back as, one that another one opens, a dialog that opens as one, and a button whose text is in a label.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const Row = struct { is: []const u8, source: []const u8 };

fn expectRows(markup: []const u8, rows: []const Row) !void {
    const page = try helpers.Page.open();
    defer page.close();
    const script = try std.fmt.allocPrint(testing.allocator, "document.body.innerHTML = `{s}`; globalThis.open = () => [...document.querySelectorAll(':popover-open')].map((one) => one.id).join(' ');", .{markup});
    defer testing.allocator.free(script);
    try page.run(script);
    var wrong: usize = 0;
    for (rows) |row| {
        const said = try page.evaluate(row.source);
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, said, row.is)) continue;
        wrong += 1;
        std.debug.print("{s}: {s}, not {s}\n", .{ row.source, said, row.is });
    }
    try testing.expectEqual(0, wrong);
}

fn read() !void {
    try expectRows("<div id=a></div>", &.{
        .{ .is = "null", .source = "String(a.popover)" },
        .{ .is = "auto manual hint manual auto", .source = "['AuTo', 'MANUAL', 'Hint', 'invalid', ''].map((text) => { a.setAttribute('popover', text); return a.popover; }).join(' ')" },
        .{ .is = "aUtO auto", .source = "a.popover = 'aUtO'; a.getAttribute('popover') + ' ' + a.popover" },
        .{ .is = "true auto", .source = "a.popover = ''; (a.getAttribute('popover') === '') + ' ' + a.popover" },
        .{ .is = "false null", .source = "a.popover = undefined; a.hasAttribute('popover') + ' ' + a.popover" },
        .{ .is = "false", .source = "a.popover = 'hint'; a.popover = null; String(a.hasAttribute('popover'))" },
    });
}

test "popover reads back as the keyword of its state, and an unknown one is manual (Refs #2482)" {
    try helpers.onFreshThread(read);
}

fn opened() !void {
    try expectRows("<div id=a popover><i id=inside></i></div><div id=b popover></div><div id=c popover=hint></div><div id=d popover=hint></div>", &.{
        .{ .is = "b", .source = "a.showPopover(); b.showPopover(); open()" },
        .{ .is = "a b", .source = "b.hidePopover(); a.showPopover(); b.showPopover({ source: a }); open()" },
        .{ .is = "a b c", .source = "c.showPopover({ source: a }); open()" },
        .{ .is = "a", .source = "c.hidePopover(); b.hidePopover(); b.togglePopover({ source: inside }); b.hidePopover(); open()" },
        // One that a hint opens is a hint, and a hint closes only the hints that it does not come from.
        .{ .is = "a c d", .source = "c.showPopover({ source: a }); d.showPopover({ source: c }); open()" },
        .{ .is = "a c", .source = "d.hidePopover(); open()" },
        .{ .is = "b c", .source = "a.hidePopover(); c.showPopover(); b.showPopover({ source: c }); open()" },
        // And no popover opens itself.
        .{ .is = "a", .source = "a.showPopover({ source: a }); open()" },
    });
}

test "a popover that another one opens leaves that one open (Refs #2482)" {
    try helpers.onFreshThread(opened);
}

fn focused() !void {
    try expectRows("<dialog id=a popover><button id=b>x</button></dialog><dialog id=c popover autofocus><button>x</button></dialog><div id=d popover><button>x</button></div><button id=e popovertarget=d><label id=f>x</label></button><label id=g><input id=h type=checkbox><b id=i>x</b></label>", &.{
        .{ .is = "b", .source = "a.showPopover(); document.activeElement.id" },
        .{ .is = "c", .source = "a.hidePopover(); c.showPopover(); document.activeElement.id" },
        .{ .is = "true", .source = "c.hidePopover(); document.activeElement.blur(); d.showPopover(); String(document.activeElement === document.body)" },
        // A label without a control leaves a click to the button around it; with one it has it.
        .{ .is = "d", .source = "d.hidePopover(); f.click(); open()" },
        .{ .is = "true", .source = "i.click(); String(h.checked)" },
    });
}

test "a dialog that opens as a popover focuses as a dialog, and a button has the click on its label (Refs #2482)" {
    try helpers.onFreshThread(focused);
}
