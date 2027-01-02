//! Lane casts: each box of a page has a place, whatever numbers its style has.
const std = @import("std");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

/// Each style with each size that a length can have: what has a number that is none is said.
const script =
    \\globalThis.said = [];
    \\globalThis.count = 0;
    \\document.body.innerHTML = '<div id=box style="width:100px;height:50px"><p id=e style="width:20px;height:10px">x</p></div>';
    \\for (const size of ['0px', '7px', '-7px', '1e9px', '1e308px', '-1e308px', '1.7976931348623157e308px', '-1.7976931348623157e308px']) {
    \\  const part = size.replace('px', '%');
    \\  for (const shape of [
    \\    `inset(${size} ${part} round ${size})`, `inset(0 round ${part})`, `inset(${part} ${size})`, `rect(0 ${size} ${size} 0 round ${part})`, `xywh(${part} ${size} ${size} ${part} round ${size})`,
    \\    `circle(${size} at ${part} ${size})`, `ellipse(${size} ${part} at ${size} ${part})`, `polygon(0 0, ${size} ${part}, ${part} ${size}, -${size} 0)`, `ray(45deg farthest-corner at ${size} ${part})`,
    \\    `shape(from ${size} ${part}, line to 0 ${size}, curve to ${part} 0 with ${size} ${size} / 0 ${part}, arc to ${size} 0 of ${size}, close)`,
    \\    `path("M 0 0 L ${parseFloat(size)} 0 C 0 ${parseFloat(size)} 5 5 ${parseFloat(size)} 9 A ${parseFloat(size)} 5 0 1 1 9 9 z")`,
    \\  ]) for (const distance of ['0', '50%', '-30px', size]) {
    \\    e.style.cssText = `width:20px;height:10px;offset-path:${shape};offset-distance:${distance}`;
    \\    if (!e.style.offsetPath) continue;
    \\    const { x, y, width, height } = e.getBoundingClientRect();
    \\    box.scrollHeight; document.elementFromPoint(3, 3); count++;
    \\    if (![x, y, width, height].every(Number.isFinite)) said.push(`${shape} ${distance}: ${[x, y, width, height]}`);
    \\  }
    \\}
;

fn eachBox() !void {
    // (Where nobody lays a page out there is no place to be of.)
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    const said = try page.evaluate("(count > 250) + '\\n' + said.join('\\n')");
    defer a.free(said);
    try std.testing.expectEqualStrings("true\n", said);
}

test "each box has a place, whatever numbers its style has" {
    try helpers.onFreshThread(eachBox);
}
