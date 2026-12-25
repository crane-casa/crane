//! What the sheets' selectors name is read once and added to when a sheet comes or gets a rule (style/invalidation.zig Features.extend). The
//! names' numbers point into the map of what each name reaches, and were made again only where a name came or meant something else. But the
//! map grows before it looks a name up: a rule for names that all were there could move what the numbers point to, and the next change of a
//! class was looked up in memory that had been given back.
//!
//! The page here gets a rule for a new name and then one for names that are there, a hundred times, with a class that changes in between:
//! the map is full at one of them, whatever else is in it. A Debug build compares what each change reaches by the numbers with what it
//! reaches by the texts.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn rulesThatCome() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const answer = try page.evaluate(
        \\(() => {
        \\  document.head.innerHTML = '<style>.first .cell { order: 0 }</style>';
        \\  document.body.innerHTML = '<div id=top><i class=cell>x</i></div>';
        \\  const sheet = document.styleSheets[0], cell = document.querySelector('.cell'), top = document.getElementById('top'), order = () => getComputedStyle(cell).order;
        \\  const toggled = (want) => { top.className = 'first'; const on = order(); top.className = ''; const off = order(); return on === want && off === '0' ? '' : `${on} and ${off}, not ${want} and 0`; };
        \\  for (let i = 1; i <= 100; i++) {
        \\    sheet.insertRule(`.name${i} .cell { order: -1 }`, sheet.cssRules.length);
        \\    let bad = toggled(String(i - 1)); if (bad) return `a new name, ${i}: ${bad}`;
        \\    sheet.insertRule(`.first .cell { order: ${i} }`, sheet.cssRules.length);
        \\    bad = toggled(String(i)); if (bad) return `a known name, ${i}: ${bad}`;
        \\  }
        \\  return 'ok';
        \\})()
    );
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "a class reaches what the rules say after each rule that comes, however full the map of the names is" {
    try helpers.onFreshThread(rulesThatCome);
}
