//! An SVG link is one by its xlink:href too (SVG 2, 16.1.2 "URL reference attributes and the href attribute"): when that comes or goes, what is styled by a rule
//! with :link or :any-link is asked again, in the link and beside it. No test asked it: with that line of the style invalidation taken out, all others passed
//! (GitHub #2043). The link's own style changes in no step: its elements would be asked again for that.

const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

test "what is in an SVG link and beside it has the rules of a link while an xlink:href makes it one" {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>:any-link + * { tab-size: 2 } :any-link > * { font-size: 30px } :not(:link) > text { font-weight: 300 }</style>';
        \\document.body.innerHTML = '<svg><a><text>x</text></a><text>y</text></svg><p><a>z</a><i>.</i></p>';
        \\inside = document.querySelector('svg a text'); beside = document.querySelector('svg > text'); afterOther = document.querySelector('i');
        \\link = inside.parentNode; other = afterOther.previousSibling;
        \\says = () => { const s = getComputedStyle(inside); return [s.fontSize, s.fontWeight, getComputedStyle(beside).tabSize, getComputedStyle(afterOther).tabSize].join(' '); };
        \\xlink = 'http://www.w3.org/1999/xlink';
        \\said = [says()];
        \\const then = (step) => { step(); said.push(says()); };
        \\then(() => link.setAttributeNS(xlink, 'xlink:href', '#a'));
        \\then(() => { link.setAttribute('href', '#b'); link.removeAttributeNS(xlink, 'href'); });
        \\then(() => link.removeAttribute('href'));
        \\then(() => link.setAttributeNS(xlink, 'xlink:href', '#a'));
        \\then(() => link.removeAttributeNS(xlink, 'href'));
        \\// It makes no link of HTML's own element.
        \\then(() => other.setAttributeNS(xlink, 'xlink:href', '#a'));
    );
    const said = try page.evaluate("said.join('; ')");
    defer std.testing.allocator.free(said);
    const none = "16px 300 8 8";
    const a_link = "30px 400 2 8";
    try std.testing.expectEqualStrings(none ++ "; " ++ a_link ++ "; " ++ a_link ++ "; " ++ none ++ "; " ++ a_link ++ "; " ++ none ++ "; " ++ none, said);
}
