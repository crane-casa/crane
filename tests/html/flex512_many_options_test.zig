//! What a select with many options costs (GitHub #2405): a list box went through all of its options for each one that came or went.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const html = @import("html");
const instruction_count = @import("instruction_count");
const helpers = @import("edges_node_holders_helpers.zig");

const Step = struct { page: helpers.Page, script: []const u8 };

fn run(step: Step) void {
    step.page.run(step.script) catch @panic("the page threw");
}

/// The instructions of `does` on a select with `attributes` and `count` options.
fn costOf(attributes: []const u8, count: u32, does: []const u8) !u64 {
    const page = try helpers.Page.open();
    defer page.close();
    // (A Debug build lays the whole page out again behind each layout, to compare.)
    const its = html.platform_state.of(page.browser.getRealm() orelse return error.NoRealm) orelse return error.NoBrowserPlatform;
    const was = platform.adapter.setLayoutVerification(its, false);
    defer _ = platform.adapter.setLayoutVerification(its, was);
    const script = try std.fmt.allocPrint(testing.allocator, "globalThis.k = 0; globalThis.N = {d}; document.body.innerHTML = '<select id=s {s}></select>'; globalThis.s = document.getElementById('s'); " ++
        "globalThis.fill = () => {{ s.textContent = ''; s.length = N; s.offsetWidth; }}; fill(); fill();", .{ count, attributes });
    defer testing.allocator.free(script);
    try page.run(script);
    return instruction_count.perCall(1, 5, run, .{Step{ .page = page, .script = does }});
}

fn growth() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    for ([_][]const u8{ "", "size=2000", "multiple" }) |attributes| for ([_][]const u8{
        "fill()",
        "s.innerHTML = '<option>text</option>'.repeat(N); s.offsetWidth; while (s.firstChild) s.firstChild.remove(); fill()",
        "s.append(new Option('a' + k++)); s.offsetWidth; s.lastChild.remove(); s.offsetWidth",
        "s.options[3].text = 'b' + k++; s.offsetWidth",
    }) |does| {
        const few = try costOf(attributes, 400, does);
        const many = try costOf(attributes, 1600, does);
        errdefer std.debug.print("<select {s}>, {s}: {d} instructions with 400 options, {d} with 1,600\n", .{ attributes, does, few, many });
        // Four times as many options, and a fourth of room for what a count has of its own. (By the square it is sixteen times.)
        try testing.expect(many <= few * 5);
    };
}

test "four times as many options cost no more than four times as much, whichever way a select shows them (GitHub #2405)" {
    try helpers.onFreshThread(growth);
}

/// Which option is selected goes on as it was (HTML 4.10.7, "selectedness setting algorithm"): a list box selects none by itself, and one at the most.
fn selected() !void {
    const page = try helpers.Page.open();
    defer page.close();
    for ([_][2][]const u8{
        .{ "<select id=s size=4></select>", "s.length = 3; out.push(s.selectedIndex); s.append(new Option('a', 'a', true, true), new Option('b')); out.push(s.selectedIndex); s.append(new Option('c', 'c', true, true)); out.push(s.selectedIndex, s.selectedOptions.length); s.lastChild.remove(); out.push(s.selectedIndex); s.length = 1; out.push(s.selectedIndex); s.size = 1; out.push(s.selectedIndex)" },
        .{ "<select id=s></select>", "s.length = 3; out.push(s.selectedIndex); s.firstChild.remove(); out.push(s.selectedIndex); s.selectedIndex = -1; s.append(new Option('a')); out.push(s.selectedIndex); s.innerHTML = '<option disabled>a<option disabled>b<option>c<option>d'; out.push(s.selectedIndex); s.options[2].remove(); out.push(s.selectedIndex); s.options[2].remove(); out.push(s.selectedIndex); s.append(new Option('e')); out.push(s.selectedIndex); s.innerHTML = '<option>a<option selected>b<option selected>c'; out.push(s.selectedIndex); s.lastChild.remove(); out.push(s.selectedIndex)" },
        .{ "<select id=s multiple></select>", "s.innerHTML = '<option selected>a<option>b<option selected>c'; out.push(s.selectedIndex, s.selectedOptions.length); s.firstChild.remove(); out.push(s.selectedIndex); s.lastChild.remove(); out.push(s.selectedIndex); s.append(new Option('d', 'd', true, true)); out.push(s.selectedIndex); s.multiple = false; out.push(s.selectedIndex); s.length = 0; out.push(s.selectedIndex)" },
    }, [_][]const u8{ "-1 3 5 1 -1 -1 0", "0 0 0 2 2 -1 2 2 0", "0 2 1 -1 1 1 -1" }) |one, wanted| {
        const script = try std.fmt.allocPrint(testing.allocator, "document.body.innerHTML = '{s}'; (() => {{ const s = document.getElementById('s'), out = []; {s}; return out.join(' '); }})()", .{ one[0], one[1] });
        defer testing.allocator.free(script);
        const said = try page.evaluate(script);
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(wanted, said);
    }
}

test "which option of a select is selected as options come and go" {
    try helpers.onFreshThread(selected);
}
