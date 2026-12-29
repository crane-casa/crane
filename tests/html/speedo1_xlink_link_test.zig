//! An SVG link is one by its xlink:href too (SVG 2, 16.1.2 "URL reference attributes and the href attribute"): when that comes, changes or goes, the rules that
//! read :link and :any-link are asked again. No test asked it: with that line of the style invalidation taken out, all others passed (GitHub #2043).

const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

test "an SVG link whose xlink:href comes or goes has the rules of a link, or of none" {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>a { color: rgb(1, 1, 1) } a:any-link { color: rgb(2, 2, 2) } a:any-link text { font-size: 30px }</style>';
        \\document.body.innerHTML = '<svg><a><text>x</text></a></svg><a id=other>y</a>';
        \\link = document.querySelector('svg a');
        \\says = (e = link) => getComputedStyle(e).color + ' ' + getComputedStyle(document.querySelector('text')).fontSize;
        \\xlink = 'http://www.w3.org/1999/xlink';
        \\said = [says()];
        \\link.setAttributeNS(xlink, 'xlink:href', '#a');
        \\said.push(says());
        \\link.setAttribute('href', '#b');
        \\link.removeAttributeNS(xlink, 'href');
        \\said.push(says());
        \\link.removeAttribute('href');
        \\said.push(says());
        \\// It is no link's of HTML.
        \\other.setAttributeNS(xlink, 'xlink:href', '#a');
        \\said.push(says(other));
    );
    const said = try page.evaluate("said.join('; ')");
    defer std.testing.allocator.free(said);
    const none = "rgb(1, 1, 1) 16px";
    const a_link = "rgb(2, 2, 2) 30px";
    try std.testing.expectEqualStrings(none ++ "; " ++ a_link ++ "; " ++ a_link ++ "; " ++ none ++ "; " ++ none, said);
}
