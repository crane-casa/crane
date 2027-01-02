//! A picture of a page is made of its own boxes (html.page_picture; GitHub #717): each row is a page and the colours of some of its pixels, which no browser has otherwise. How each thing looks in
//! detail has tests of its own (src/picture); here it is that it is there, where it is, and in which order.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const html = @import("html");
const dom = @import("dom");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const helpers = @import("edges_node_holders_helpers.zig");

const width = 200;
const height = 150;
const Pixel = struct { u32, u32, u24 };

fn documentOf(page: helpers.Page) !*runtime.Instance {
    const window = page.browser.traversableWindow(page.browser.hostTraversableId() orelse return error.NoPage) orelse return error.NoPage;
    return interfaces.Window.get_document(window);
}

const pages = [_]struct { []const u8, []const Pixel }{
    // The page is white, and has the body's background where the root has none.
    .{ "", &.{ .{ 0, 0, 0xFFFFFF }, .{ 199, 149, 0xFFFFFF } } },
    .{ "<style>body { background: #336699; margin: 50px }</style>", &.{ .{ 0, 0, 0x336699 }, .{ 199, 149, 0x336699 } } },
    .{ "<style>html { background: #ff0000 } body { background: #00ff00; margin: 0; height: 20px }</style>", &.{ .{ 5, 5, 0x00FF00 }, .{ 5, 100, 0xFF0000 } } },
    // A box, its border, and one in it that is cut off.
    .{ "<div style='position: absolute; left: 10px; top: 10px; width: 40px; height: 30px; border: 5px solid #000080; background: #ffff00; overflow: hidden'><div style='width: 100px; height: 10px; background: #ff0000'></div></div>", &.{ .{ 12, 12, 0x000080 }, .{ 20, 20, 0xFF0000 }, .{ 54, 20, 0xFF0000 }, .{ 57, 20, 0x000080 }, .{ 65, 20, 0xFFFFFF }, .{ 20, 40, 0xFFFF00 } } },
    // Which is on top.
    .{ "<div style='position: absolute; z-index: 2; width: 50px; height: 50px; background: #ff0000'></div><div style='position: absolute; z-index: 1; width: 100px; height: 100px; background: #0000ff'></div>", &.{ .{ 10, 10, 0xFF0000 }, .{ 80, 80, 0x0000FF } } },
    // Moved, turned, and seen through.
    .{ "<div style='position: absolute; width: 40px; height: 20px; background: #00ff00; transform: translate(100px, 50px)'></div>", &.{ .{ 10, 10, 0xFFFFFF }, .{ 110, 60, 0x00FF00 } } },
    .{ "<div style='position: absolute; left: 50px; top: 50px; width: 60px; height: 20px; background: #00ff00; transform: rotate(90deg)'></div>", &.{ .{ 55, 60, 0xFFFFFF }, .{ 80, 35, 0x00FF00 } } },
    .{ "<div style='opacity: 0.5'><div style='position: absolute; width: 60px; height: 60px; background: #000'></div><div style='position: absolute; width: 60px; height: 60px; background: #ff0000'></div></div>", &.{.{ 10, 10, 0xFF8080 }} },
    .{ "<div style='width: 60px; height: 60px; clip-path: inset(10px); background: #ff0000'></div>", &.{ .{ 5, 5, 0xFFFFFF }, .{ 30, 30, 0xFF0000 } } },
    .{ "<div style='width: 60px; height: 60px; background: #ff0000; -webkit-mask: linear-gradient(90deg, #000 50%, transparent 0)'></div>", &.{ .{ 29, 30, 0xFF0000 }, .{ 31, 30, 0xFFFFFF } } },
    // What is hidden, and what in it is not.
    .{ "<div style='visibility: hidden; width: 60px; height: 60px; background: #ff0000'><div style='visibility: visible; width: 20px; height: 20px; background: #0000ff'></div></div>", &.{ .{ 10, 10, 0x0000FF }, .{ 40, 40, 0xFFFFFF } } },
    // Borders that two cells share are drawn once.
    .{ "<table style='border-collapse: collapse; border: 6px solid #ff0000'><tr><td style='width: 40px; height: 30px; padding: 0; border: 2px solid #0000ff'><td style='width: 40px; padding: 0; border: 2px solid #0000ff'></table>", &.{ .{ 1, 20, 0xFF0000 }, .{ 5, 20, 0xFF0000 }, .{ 20, 20, 0xFFFFFF } } },
    // Two masks, and what of both stays.
    .{ "<div style='width: 60px; height: 60px; background: #ff0000; mask: linear-gradient(90deg, #000 50%, transparent 0) intersect, linear-gradient(#000 50%, transparent 0)'></div>", &.{ .{ 10, 10, 0xFF0000 }, .{ 40, 10, 0xFFFFFF }, .{ 10, 40, 0xFFFFFF } } },
    .{ "<div style='width: 60px; height: 60px; background: #ff0000; mask: linear-gradient(90deg, #000 50%, transparent 0) exclude, linear-gradient(#000 50%, transparent 0)'></div>", &.{ .{ 10, 10, 0xFFFFFF }, .{ 40, 10, 0xFF0000 }, .{ 10, 40, 0xFF0000 }, .{ 40, 40, 0xFFFFFF } } },
    .{ "<div style='width: 60px; height: 60px; background: #ff0000; mask: linear-gradient(90deg, #000 50%, transparent 0) subtract, linear-gradient(#000 50%, transparent 0)'></div>", &.{ .{ 10, 10, 0xFFFFFF }, .{ 40, 10, 0xFFFFFF }, .{ 10, 40, 0xFF0000 } } },
    // The letters of a pseudo-element have its colour.
    .{ "<style>p { margin: 0; color: #ff0000; font: 40px/40px monospace } p::before { content: '████'; color: #0000ff }</style><p></p>", &.{ .{ 20, 20, 0x0000FF }, .{ 60, 20, 0x0000FF } } },
    // What is behind a box is blurred, and never what is in it; an outline is over what is beside its box, and under a layer above.
    .{ "<div style='width: 40px; height: 40px; background: #ff0000; backdrop-filter: blur(10px)'><div style='width: 20px; height: 40px; background: #0000ff'></div></div>", &.{ .{ 1, 1, 0x0000FF }, .{ 19, 20, 0x0000FF }, .{ 20, 20, 0xFF0000 }, .{ 39, 39, 0xFF0000 } } },
    .{ "<div style='width: 40px; height: 40px; outline: 5px solid #ff0000'></div><div style='width: 100px; height: 40px; background: #00ff00'></div><div style='position: absolute; left: 20px; top: 20px; width: 40px; height: 40px; background: #0000ff'></div>", &.{ .{ 42, 10, 0xFF0000 }, .{ 10, 42, 0xFF0000 }, .{ 42, 30, 0x0000FF }, .{ 30, 42, 0x0000FF } } },
    .{ "<div style='position: absolute; z-index: -1; left: 0; top: 0; width: 100px; height: 100px; background: #0000ff'></div><div style='opacity: 0.5'><div style='width: 40px; height: 40px; outline: 5px solid #ff0000'></div></div>", &.{ .{ 42, 10, 0x800080 }, .{ 60, 10, 0x0000FF } } },
    // Pictures: a video's poster, whole in its box; an image button's; one in a drawing, as `preserveAspectRatio` has it; and the sign for one that is not there, with a text and without.
    .{ "<video poster='data:image/bmp;base64,Qk1OAAAAAAAAADYAAAAoAAAABAAAAAIAAAABABgAAAAAABgAAAATCwAAEwsAAAAAAAAAAAAAAIAAAIAAAIAAAIAAAIAAAIAAAIAAAIAA' style='display: block; width: 80px; height: 80px; background: #ffff00'></video>", &.{ .{ 40, 10, 0xFFFF00 }, .{ 40, 40, 0x008000 }, .{ 40, 70, 0xFFFF00 } } },
    .{ "<input type=image src='data:image/bmp;base64,Qk1OAAAAAAAAADYAAAAoAAAABAAAAAIAAAABABgAAAAAABgAAAATCwAAEwsAAAAAAAAAAAAAAIAAAIAAAIAAAIAAAIAAAIAAAIAAAIAA' style='display: block; width: 80px; height: 80px'>", &.{ .{ 5, 5, 0x008000 }, .{ 75, 75, 0x008000 } } },
    .{ "<svg style='display: block' width=100 height=100 viewBox='0 0 10 10'><image x=1 y=1 width=8 height=8 href='data:image/bmp;base64,Qk1OAAAAAAAAADYAAAAoAAAABAAAAAIAAAABABgAAAAAABgAAAATCwAAEwsAAAAAAAAAAAAAAIAAAIAAAIAAAIAAAIAAAIAAAIAAAIAA' /></svg>", &.{ .{ 50, 15, 0xFFFFFF }, .{ 15, 50, 0x008000 }, .{ 85, 50, 0x008000 }, .{ 50, 85, 0xFFFFFF } } },
    .{ "<svg style='display: block' width=100 height=100 viewBox='0 0 10 10'><image x=1 y=1 width=8 height=8 preserveAspectRatio='xMinYMin slice' href='data:image/bmp;base64,Qk1OAAAAAAAAADYAAAAoAAAABAAAAAIAAAABABgAAAAAABgAAAATCwAAEwsAAAAAAAAAAAAAAIAAAIAAAIAAAIAAAIAAAIAAAIAAAIAA' /></svg>", &.{ .{ 5, 50, 0xFFFFFF }, .{ 15, 15, 0x008000 }, .{ 85, 85, 0x008000 }, .{ 95, 50, 0xFFFFFF } } },
    .{ "<div style='font: 16px/20px sans-serif'><img alt='a' src='data:,'></div>", &.{ .{ 1, 6, 0x8A8F98 }, .{ 30, 6, 0xFFFFFF } } },
    .{ "<img style='display: block; width: 60px; height: 40px' src='data:,'>", &.{ .{ 0, 20, 0xC4C7CC }, .{ 59, 20, 0xC4C7CC }, .{ 5, 10, 0x8A8F98 }, .{ 40, 20, 0xFFFFFF } } },
    // A drawing, a control, the symbol of a list item.
    .{ "<svg style='display: block' width=60 height=60 viewBox='0 0 6 6'><g transform='translate(1 1)'><rect width=2 height=2 fill='#008000' /></g></svg>", &.{ .{ 5, 5, 0xFFFFFF }, .{ 15, 15, 0x008000 }, .{ 35, 15, 0xFFFFFF } } },
    .{ "<input type=checkbox checked style='display: block; margin: 0; width: 40px; height: 40px'>", &.{ .{ 5, 35, 0x0075FF }, .{ 50, 20, 0xFFFFFF } } },
    // The letters that a pseudo-element has are its own.
    .{ "<style>p { margin: 0; color: #ff0000; font: 40px/50px sans-serif } p::before { content: '\u{2588}'; color: #008000 } p::after { content: '\u{2588}' }</style><p></p>", &.{ .{ 12, 25, 0x008000 }, .{ 42, 25, 0xFF0000 } } },
    .{ "<ul style='margin: 0; padding-left: 40px; font: 40px/50px sans-serif'><li>&nbsp;</ul>", &.{ .{ 8, 25, 0xFFFFFF }, .{ 18, 27, 0x000000 }, .{ 35, 25, 0xFFFFFF } } },
    // A picture that a mask names by one of its elements has that as its target.
    .{ "<div style='width: 60px; height: 60px; background: #ff0000; mask-image: url(\"data:image/svg+xml,<svg xmlns=%22http://www.w3.org/2000/svg%22 viewBox=%220 0 6 6%22><style>rect { display: none } rect:target { display: inline }</style><rect id=%22a%22 width=%223%22 height=%226%22/></svg>#a\")'></div>", &.{ .{ 10, 30, 0xFF0000 }, .{ 45, 30, 0xFFFFFF } } },
    // What a closed details shows all the same, as its ::details-content says so.
    .{ "<style>summary { display: block; height: 20px } details::details-content { content-visibility: visible; background: #00ff00 }</style><details><summary></summary><div style='height: 30px'></div></details>", &.{ .{ 10, 10, 0xFFFFFF }, .{ 10, 35, 0x00FF00 }, .{ 10, 55, 0xFFFFFF } } },
    .{ "<style>summary { display: none } details { font: 40px/40px monospace } details::details-content { color: #0000ff }</style><details open><summary></summary>\u{2588}</details>", &.{.{ 10, 20, 0x0000FF }} },
    // The line under a text has a shadow as its letters have.
    .{ "<p style='margin: 0; font: 40px/50px sans-serif; text-decoration: underline 10px #ff0000; text-shadow: 0 30px #0000ff'>&nbsp;&nbsp;&nbsp;&nbsp;</p>", &.{ .{ 20, 49, 0xFF0000 }, .{ 20, 64, 0xFFFFFF }, .{ 20, 79, 0x0000FF } } },
    // The background of a row is behind all of a cell that goes on in the next one, and the row's image is where the row is.
    .{ "<style>td { padding: 0; width: 40px; height: 40px } table { border-spacing: 0 }</style><table><tr style='background: linear-gradient(#0000ff, #0000ff) 0 0 / 20px 100% no-repeat #00ff00'><td rowspan=2><td><tr><td></table>", &.{ .{ 10, 20, 0x0000FF }, .{ 30, 20, 0x00FF00 }, .{ 10, 60, 0x00FF00 }, .{ 60, 20, 0x00FF00 }, .{ 60, 60, 0xFFFFFF } } },
    // A line of an inline box is over what reaches down to it from the line above, of its own text too, and a picture in it is on its line.
    .{ "<span style='font: 40px/40px monospace; padding: 20px 0; background: #00ff00; color: #ff0000'>\u{2588}<i style='display: inline-block; width: 40px; height: 30px; background: #0000ff'></i><br>&nbsp;&nbsp;&nbsp;</span>", &.{ .{ 10, 8, 0xFF0000 }, .{ 10, 33, 0x00FF00 }, .{ 50, 8, 0x0000FF }, .{ 50, 25, 0x00FF00 } } },
    // An animation that waits makes a layer of its element, which is over what is positioned before it.
    .{ "<style>@keyframes k { from, to { transform: none } }</style><div style='position: absolute; width: 60px; height: 20px; background: #ff0000'></div><div style='width: 30px; height: 20px; background: #0000ff; animation: k 100s 100s paused'></div>", &.{ .{ 10, 10, 0x0000FF }, .{ 45, 10, 0xFF0000 } } },
    // A header of a table is there again in the next column.
    .{ "<div style='columns: 2; column-gap: 0; column-fill: auto; width: 100px; height: 60px'><table style='border-spacing: 0; width: 50px'><thead style='break-inside: avoid'><tr><td style='padding: 0; height: 10px; background: #ff0000'></thead><tr><td style='padding: 0; height: 50px; background: #0000ff'><tr><td style='padding: 0; height: 40px; background: #00ff00'></table></div>", &.{ .{ 10, 5, 0xFF0000 }, .{ 10, 30, 0x0000FF }, .{ 60, 5, 0xFF0000 }, .{ 60, 30, 0x00FF00 } } },
    // A drawing on whole pixels, whatever part of one it begins on.
    .{ "<img style='display: block; margin-top: 10.6px; width: 60px; height: 60px' src='data:image/svg+xml,<svg xmlns=%22http://www.w3.org/2000/svg%22 viewBox=%220 0 6 6%22><rect width=%226%22 height=%226%22 fill=%22red%22/></svg>'>", &.{ .{ 30, 10, 0xFFFFFF }, .{ 30, 11, 0xFF0000 }, .{ 30, 70, 0xFF0000 }, .{ 30, 71, 0xFFFFFF } } },
    // In a 3D space in which something blends each box is moved once, and the blend has what is under it there (GitHub #2725). The card is at 60, 20, and the blend at 40, 40; then that is moved too, in a space in the space, which is what it mixes with.
    .{ "<style>.o { position: absolute; left: 10px; top: 10px; width: 150px; height: 100px; background: #dddddd; transform: translateX(30px); transform-style: preserve-3d } .i { width: 60px; height: 30px; background: #00ff00; transform: translate(20px, 10px) } .j { width: 40px; height: 30px; background: #ff00ff; mix-blend-mode: multiply }</style><div class=o><div class=i></div><div class=j></div></div>", &.{ .{ 55, 25, 0xDDDDDD }, .{ 62, 25, 0x00FF00 }, .{ 118, 25, 0x00FF00 }, .{ 122, 25, 0xDDDDDD }, .{ 50, 60, 0xDD00DD }, .{ 70, 45, 0x000000 } } },
    .{ "<style>.o { position: absolute; left: 10px; top: 10px; width: 150px; height: 100px; background: #dddddd; transform: translateX(30px); transform-style: preserve-3d } .i { width: 60px; height: 30px; background: #00ff00; transform: translate(20px, 10px) } .j { width: 40px; height: 30px; background: #ff00ff; mix-blend-mode: multiply }</style><div class=o><div style='transform-style: preserve-3d'><div class=i></div><div class=j style='transform: translate(30px, -10px)'></div></div></div>", &.{ .{ 62, 25, 0x00FF00 }, .{ 118, 25, 0x00FF00 }, .{ 122, 25, 0xDDDDDD }, .{ 90, 45, 0x000000 }, .{ 90, 55, 0xFF00FF } } },
    // A drawing with a width and a height and no `viewBox` is as wide and as high as the place that it is in, whatever that makes of it (GitHub #2702); not where it keeps its shape.
    .{ "<img style='display: block; width: 100px; height: 40px' src='data:image/svg+xml,<svg xmlns=%22http://www.w3.org/2000/svg%22 width=%2220%22 height=%2220%22><rect width=%2220%22 height=%2220%22 fill=%22red%22/></svg>'>", &.{ .{ 5, 20, 0xFF0000 }, .{ 95, 20, 0xFF0000 }, .{ 50, 38, 0xFF0000 } } },
    .{ "<img style='display: block; width: 100px; height: 40px; object-fit: contain' src='data:image/svg+xml,<svg xmlns=%22http://www.w3.org/2000/svg%22 width=%2220%22 height=%2220%22><rect width=%2220%22 height=%2220%22 fill=%22red%22/></svg>'>", &.{ .{ 5, 20, 0xFFFFFF }, .{ 50, 20, 0xFF0000 }, .{ 95, 20, 0xFFFFFF } } },
    .{ "<img style='display: block; width: 100px; height: 40px' src='data:image/svg+xml,<svg xmlns=%22http://www.w3.org/2000/svg%22 width=%2220%22 height=%2220%22 viewBox=%220 0 20 20%22><rect width=%2220%22 height=%2220%22 fill=%22red%22/></svg>'>", &.{ .{ 5, 20, 0xFFFFFF }, .{ 50, 20, 0xFF0000 }, .{ 95, 20, 0xFFFFFF } } },
    .{ "<img style='display: block; width: 100px; height: 40px' src='data:image/svg+xml,<svg xmlns=%22http://www.w3.org/2000/svg%22 width=%2220%22 height=%2220%22 preserveAspectRatio=%22xMinYMin%22><rect width=%2220%22 height=%2220%22 fill=%22red%22/></svg>'>", &.{ .{ 5, 20, 0xFF0000 }, .{ 95, 20, 0xFF0000 } } },
    .{ "<div style='width: 100px; height: 40px; background: url(\"data:image/svg+xml,<svg xmlns=%22http://www.w3.org/2000/svg%22 width=%2220%22 height=%2220%22><rect width=%2220%22 height=%2220%22 fill=%22red%22/></svg>\") 0 0 / 100% 100%'></div>", &.{ .{ 5, 20, 0xFF0000 }, .{ 95, 20, 0xFF0000 } } },
    // So is one behind a box that is there once.
    .{ "<div style='width: 60px; height: 60px; background: url(\"data:image/svg+xml,<svg xmlns=%22http://www.w3.org/2000/svg%22 width=%2220%22 height=%2220%22><rect width=%2220%22 height=%2220%22 fill=%22red%22/></svg>\") 0 1.3px no-repeat'></div>", &.{ .{ 10, 0, 0xFFFFFF }, .{ 10, 1, 0xFF0000 }, .{ 10, 20, 0xFF0000 }, .{ 10, 21, 0xFFFFFF } } },
    // What is said to be the parent's on a first line is the element's around it, and not the line's (a letter inherits the line's).
    .{ "<style>div { font: 40px/40px monospace; background: #00ff00 } div::first-line { background: #ff0000 }</style><div><span style='background: inherit'>&nbsp;&nbsp;</span>&nbsp;&nbsp;</div>", &.{ .{ 20, 20, 0x00FF00 }, .{ 70, 20, 0xFF0000 } } },
    // Each line of an inline box is on top of the one before it, its background too.
    .{ "<div style='font: 40px/20px monospace'><span style='background: #ff0000; color: #0000ff'>\u{2588}<br>&nbsp;</span></div>", &.{ .{ 10, 4, 0x0000FF }, .{ 10, 20, 0xFF0000 } } },
    // The background of a row is behind the whole of a cell that begins in it.
    .{ "<table style='border-spacing: 0'><tr style='background: #ff0000'><td rowspan=2 style='width: 40px; height: 60px; padding: 0'><td style='width: 40px; height: 30px; padding: 0'><tr style='background: #0000ff'><td style='height: 30px; padding: 0'></table>", &.{ .{ 10, 10, 0xFF0000 }, .{ 10, 45, 0xFF0000 }, .{ 50, 10, 0xFF0000 }, .{ 50, 45, 0x0000FF } } },
    // The line through a text throws a shadow as its letters do.
    .{ "<div style='font: 40px/40px monospace; text-decoration: line-through 10px #ff0000; text-shadow: 0 50px #00ff00'>&nbsp;&nbsp;</div>", &.{ .{ 10, 23, 0xFF0000 }, .{ 10, 45, 0xFFFFFF }, .{ 10, 73, 0x00FF00 } } },
    // A line that is shorter than its text is so in each block that the element is around.
    .{ "<div style='font: 40px/40px monospace'><s style='text-decoration: line-through 10px #ff0000; text-decoration-inset: 10px'>&nbsp;&nbsp;<div>&nbsp;&nbsp;</div>&nbsp;&nbsp;</s></div>", &.{ .{ 5, 23, 0xFFFFFF }, .{ 20, 23, 0xFF0000 }, .{ 43, 23, 0xFFFFFF }, .{ 5, 63, 0xFFFFFF }, .{ 20, 63, 0xFF0000 }, .{ 43, 63, 0xFFFFFF }, .{ 5, 103, 0xFFFFFF }, .{ 20, 103, 0xFF0000 } } },
    // A `mask` element whose parts are as wide as a part of their drawing, which says no size.
    .{ "<div style='width: 60px; height: 60px; background: #0000ff; mask-image: url(#m)'></div><svg style='position: absolute'><mask id=m><rect width='10%' height='100%' fill='#ffffff'/></mask></svg>", &.{ .{ 15, 30, 0x0000FF }, .{ 45, 30, 0xFFFFFF } } },
    // An image that is the mask of a shape, from the corner of the drawing and not from the shape's.
    .{ "<svg width=200 height=150 style='position: absolute'><rect x=30 y=30 width=100 height=60 fill='#0000ff' style='mask: linear-gradient(#000, #000) 0 0 / 60px 60px no-repeat view-box'/></svg>", &.{ .{ 25, 25, 0xFFFFFF }, .{ 35, 35, 0x0000FF }, .{ 55, 55, 0x0000FF }, .{ 65, 55, 0xFFFFFF }, .{ 55, 65, 0xFFFFFF } } },
    // A stroke that does not scale is no part of the box that the element turns around.
    .{ "<svg width=200 height=150 style='position: absolute'><rect id=target x=50 y=90 width=50 height=50 fill='#00ff00' stroke='#0000ff' stroke-width=20 style='vector-effect: non-scaling-stroke; transform-box: border-box; transform: translateY(-100%)'/></svg>", &.{ .{ 75, 65, 0x00FF00 }, .{ 75, 34, 0x0000FF }, .{ 75, 26, 0xFFFFFF } } },
    // The first letter of a block is that of the base of a ruby, and the marker of a list item that stands on a line as a block is beside it.
    .{ "<style>div::first-letter { color: #ff0000 } rt { font-size: 0; line-height: 0 }</style><div style='font: 40px/40px monospace; color: #0000ff'><ruby>\u{2588}\u{2588}<rt></rt></ruby></div>", &.{ .{ 10, 20, 0xFF0000 }, .{ 35, 20, 0x0000FF } } },
    .{ "<style>p::marker { content: '\u{2588}'; color: #ff0000 }</style><p style='margin: 0 0 0 60px; display: inline flow-root list-item; font: 40px/40px monospace; width: 40px; background: #00ff00'>&nbsp;</p>", &.{ .{ 45, 20, 0xFF0000 }, .{ 70, 20, 0x00FF00 } } },
    // What the root element is seen through, its background on the canvas is seen through too.
    .{ "<style>html { background: #000000; opacity: 0.5 }</style>", &.{.{ 100, 100, 0x808080 }} },
    .{ "<style>html { background: #000000; filter: invert(1) } div { width: 50px; height: 50px; background: #ff0000 }</style><div></div>", &.{ .{ 25, 25, 0x00FFFF }, .{ 100, 100, 0xFFFFFF } } },
    // A drawing that is hidden, and a shape in it that is not.
    .{ "<svg width=60 height=60 style='visibility: hidden; display: block; background: #ff0000'><rect width=30 height=60 fill='#0000ff' style='visibility: visible'/><rect x=30 width=30 height=60 fill='#00ff00'/></svg>", &.{ .{ 15, 30, 0x0000FF }, .{ 45, 30, 0xFFFFFF } } },
    // A clip path about the first line's part of an inline box, and about its margins.
    .{ "<div style='font: 40px/40px monospace; width: 60px'><span style='background: #ff0000; clip-path: polygon(0 0, 100% 0, 100% 100%, 0 100%)'>&nbsp;&nbsp; &nbsp;&nbsp;</span></div>", &.{ .{ 20, 20, 0xFF0000 }, .{ 20, 70, 0xFFFFFF } } },
    // A picture that may stand out of its box is not cut off by its round corners.
    .{ "<img style='display: block; width: 30px; height: 60px; object-fit: none; object-position: 0 0; overflow: visible; border-radius: 50%' src='data:image/svg+xml,<svg xmlns=%22http://www.w3.org/2000/svg%22 width=%2260%22 height=%2260%22><rect width=%2260%22 height=%2260%22 fill=%22red%22/></svg>'>", &.{ .{ 2, 2, 0xFF0000 }, .{ 50, 50, 0xFF0000 } } },
    // The canvas of a page in the dark color scheme, whose background is seen through; and that of a frame that is shown in another one than its page.
    .{ "<style>html { color-scheme: dark } body { background: #ff000080 }</style>", &.{.{ 100, 100, 0x890909 }} },
    .{ "<style>iframe { display: block; border: 0; width: 60px; height: 40px }</style><iframe srcdoc='<style>html { color-scheme: dark }</style>'></iframe><iframe srcdoc='<style>html { color-scheme: dark }</style>' style='color-scheme: dark'></iframe>", &.{ .{ 30, 20, 0x121212 }, .{ 100, 20, 0xFFFFFF }, .{ 30, 60, 0xFFFFFF } } },
    // A box that clips, beyond the edge of the canvas, and is brought back by a transform.
    .{ "<div style='margin-left: -300px; width: 100px; height: 50px; overflow: hidden; transform: translateX(300px)'><div style='width: 200px; height: 200px; background: #ff0000'></div></div>", &.{ .{ 90, 25, 0xFF0000 }, .{ 110, 25, 0xFFFFFF }, .{ 90, 60, 0xFFFFFF } } },
    // The line under a Japanese text that goes down is on its right; and one that is a fourth of a line shorter at each end.
    .{ "<div lang=ja style='writing-mode: vertical-rl; position: absolute; left: 0; top: 0; font: 40px/80px monospace; text-decoration: underline 10px #ff0000; text-decoration-skip-ink: none'>&nbsp;&nbsp;</div>", &.{ .{ 66, 20, 0xFF0000 }, .{ 14, 20, 0xFFFFFF } } },
    .{ "<div style='writing-mode: vertical-rl; position: absolute; left: 0; top: 0; font: 40px/80px monospace; text-decoration: underline 10px #ff0000; text-decoration-skip-ink: none'>&nbsp;&nbsp;</div>", &.{ .{ 66, 20, 0xFFFFFF }, .{ 14, 20, 0xFF0000 } } },
    .{ "<p style='margin: 0; width: 160px; font: 40px/50px monospace; text-decoration: underline 10px #ff0000; text-decoration-inset: 25%'>&nbsp;&nbsp;&nbsp;&nbsp;</p>", &.{ .{ 15, 49, 0xFFFFFF }, .{ 40, 49, 0xFF0000 }, .{ 80, 49, 0xFFFFFF } } },
    // The rule between columns goes as far down as the container goes in the column around it.
    .{ "<div style='columns: 2; column-gap: 0; column-fill: auto; width: 200px; height: 60px'><div style='columns: 2; column-gap: 20px; column-rule: 20px solid #ff0000'><div style='height: 160px'></div></div></div>", &.{ .{ 50, 55, 0xFF0000 }, .{ 50, 65, 0xFFFFFF }, .{ 150, 15, 0xFF0000 }, .{ 150, 25, 0xFFFFFF } } },
    // A style sheet that is asked for where something is supported.
    .{ "<style>@import url(\"data:text/css,div{background:%23ff0000}\") supports(display: grid); @import url(\"data:text/css,div{background:%230000ff}\") supports(display: nonsense);</style><div style='width: 60px; height: 60px'></div>", &.{.{ 30, 30, 0xFF0000 }} },
    // The marker of a list item that is a ::before has a style of its own.
    .{ "<style>p { margin: 0 0 0 60px; font: 40px/40px monospace } p::before { content: '\u{A0}'; display: list-item; background: #00ff00 } p::before::marker { content: '\u{2588}'; color: #ff0000 }</style><p></p>", &.{ .{ 45, 20, 0xFF0000 }, .{ 100, 20, 0x00FF00 } } },
    // The line under a text is as many whole pixels thick as there are in a tenth of its size.
    .{ "<p style='margin: 0; font: 18px/60px serif; text-decoration: underline #ff0000'>&nbsp;&nbsp;</p><p style='margin: 0; font: 48px/60px serif; text-decoration: underline #ff0000'>&nbsp;&nbsp;</p>", &.{ .{ 3, 36, 0xFFFFFF }, .{ 3, 37, 0xFF0000 }, .{ 3, 38, 0xFFFFFF }, .{ 3, 108, 0xFFFFFF }, .{ 3, 109, 0xFF0000 }, .{ 3, 112, 0xFF0000 }, .{ 3, 113, 0xFFFFFF } } },
    // Each piece of a box in several columns is moved by itself, about its own middle or edge (WPT css-break/transform-018).
    .{ "<div style='columns: 4; column-gap: 0; column-fill: auto; width: 160px; height: 50px; padding-top: 50px'><div style='height: 20px'></div><div style='transform: scaleY(2); transform-origin: bottom; height: 150px; background: #00ff00'></div></div>", &.{ .{ 20, 35, 0xFFFFFF }, .{ 20, 45, 0x00FF00 }, .{ 20, 99, 0x00FF00 }, .{ 60, 5, 0x00FF00 }, .{ 100, 99, 0x00FF00 }, .{ 140, 25, 0xFFFFFF }, .{ 140, 35, 0x00FF00 }, .{ 140, 69, 0x00FF00 }, .{ 140, 71, 0xFFFFFF } } },
    // Paint servers that are none have the colour behind them, but for a gradient with no stops.
    .{ "<svg width=180 height=140><linearGradient id=a></linearGradient><rect width=30 height=30 fill='url(#a) green'/><pattern id=b width=1 height=1></pattern><rect x=40 width=30 height=30 fill='url(#b) green'/><pattern id=c width=0 height=1><rect width=9 height=9 fill=red /></pattern><rect x=80 width=30 height=30 fill='url(#c) green'/><pattern id=d width=1 height=1 viewBox='0 0 0 9'><rect width=9 height=9 fill=red /></pattern><rect x=120 width=30 height=30 fill='url(#d) green'/><linearGradient id=e><stop stop-color=blue /><stop offset=1 stop-color=red /></linearGradient><path d='M0 50H30' stroke-width=20 stroke='url(#e) green'/><pattern id=f width=1 height=1><rect width=9 height=9 fill=red /></pattern><path d='M40 50H70' stroke-width=20 stroke='url(#f) green'/><rect x=80 y=40 width=30 height=30 fill='url(#a)'/><rect id=q x=120 y=40 width=30 height=30 fill='url(#q) green'/><linearGradient id=h gradientTransform='scale(0)'><stop stop-color=blue /><stop offset=1 stop-color=red /></linearGradient><rect y=80 width=30 height=30 fill='url(#h)'/><linearGradient id=i gradientTransform='scale(0)'><stop stop-color=blue /></linearGradient><rect x=40 y=80 width=30 height=30 fill='url(#i) green'/><linearGradient id=j gradientTransform='scale(0)' x2=0><stop stop-color=blue /><stop offset=1 stop-color=red /></linearGradient><rect x=80 y=80 width=30 height=30 fill='url(#j) green'/><linearGradient id=k href='#nowhere'></linearGradient><rect x=120 y=80 width=30 height=30 fill='url(#k) green'/></svg>", &.{ .{ 15, 15, 0xFFFFFF }, .{ 55, 15, 0x008000 }, .{ 95, 15, 0x008000 }, .{ 135, 15, 0x008000 }, .{ 15, 50, 0x008000 }, .{ 55, 50, 0x008000 }, .{ 95, 55, 0xFFFFFF }, .{ 135, 55, 0x008000 }, .{ 15, 95, 0xFFFFFF }, .{ 55, 95, 0x008000 }, .{ 95, 95, 0x008000 }, .{ 135, 95, 0xFFFFFF } } },
    // What a marker shows has the paint of its shape, through a `use` in it too, and a gradient goes on through all of them.
    .{ "<svg width=100 height=100><linearGradient id=g gradientUnits=userSpaceOnUse x2=100><stop offset=.5 stop-color=#ff0000 /><stop offset=.5 stop-color=#0000ff /></linearGradient><rect id=r width=20 height=20 fill=context-fill /><marker id=m orient=auto markerUnits=userSpaceOnUse markerWidth=20 markerHeight=20 refX=10 refY=10><use href=#r fill=context-stroke /></marker><path d='M20 70H80' stroke='url(#g)' stroke-width=4 marker-start='url(#m)' marker-end='url(#m)'/></svg>", &.{ .{ 20, 64, 0xFF0000 }, .{ 80, 64, 0x0000FF }, .{ 50, 64, 0xFFFFFF }, .{ 10, 10, 0xFFFFFF } } },
    // The borders of a table that collapse are over the backgrounds of a positioned row and of a positioned cell too.
    .{ "<style>td { width: 40px; height: 40px; padding: 0; background: #ffff00; border: 4px solid #0000ff }</style><table style='border-collapse: collapse'><tr style='position: relative'><td><td><tr><td style='position: relative'><td></table>", &.{ .{ 2, 20, 0x0000FF }, .{ 46, 20, 0x0000FF }, .{ 20, 46, 0x0000FF }, .{ 46, 70, 0x0000FF }, .{ 20, 90, 0x0000FF }, .{ 20, 20, 0xFFFF00 }, .{ 70, 70, 0xFFFF00 } } },
    // A positioned box that a header of a table does not hold is there once, and not in each column that the header is in.
    .{ "<div style='columns: 2; column-gap: 0; column-fill: auto; width: 100px; height: 100px'><div style='display: table; width: 50px'><div style='display: table-header-group; break-inside: avoid'><div style='height: 20px; background: #ff0000'><div style='position: absolute; width: 10px; height: 10px; background: #0000ff'></div></div></div><div style='height: 140px'></div></div></div>", &.{ .{ 5, 5, 0x0000FF }, .{ 30, 5, 0xFF0000 }, .{ 55, 5, 0xFF0000 } } },
    // Clip paths: two outlines of which one has a hole, a shape without a box around the stroke too, and one that names itself, which is as if it did not.
    .{ "<svg width=100 height=100><clipPath id=c><path d='M0 0H60V60H0V0M10 10H50V50H10V10' clip-rule=evenodd /><path d='M30 30H100V100H30z'/></clipPath><rect width=100 height=100 fill=#0000ff clip-path='url(#c)'/></svg>", &.{ .{ 5, 5, 0x0000FF }, .{ 20, 20, 0xFFFFFF }, .{ 40, 40, 0x0000FF }, .{ 90, 90, 0x0000FF } } },
    .{ "<svg width=100 height=100><rect x=40 y=40 width=20 height=20 stroke-width=40 stroke=#0000ff style='clip-path: inset(0)'/></svg>", &.{ .{ 25, 25, 0x0000FF }, .{ 75, 75, 0x0000FF }, .{ 15, 15, 0xFFFFFF } } },
    .{ "<svg width=100 height=100><clipPath id=c><rect width=50 height=50 clip-path='url(#c)'/></clipPath><rect width=100 height=100 fill=#0000ff clip-path='url(#c)'/></svg>", &.{ .{ 25, 25, 0x0000FF }, .{ 75, 25, 0xFFFFFF } } },
    // Markers: as wide on the page as a stroke that is so, and where a closed path turns straight back.
    .{ "<svg width=100 height=100><marker id=m refY=5 markerWidth=10 markerHeight=10><rect width=10 height=10 fill=#0000ff /></marker><path d='M0 5H1' vector-effect=non-scaling-stroke stroke=#ff0000 stroke-width=6 marker-start='url(#m)' transform='scale(10)'/></svg>", &.{ .{ 55, 25, 0x0000FF }, .{ 55, 75, 0x0000FF }, .{ 65, 50, 0xFFFFFF } } },
    .{ "<svg width=100 height=100><marker id=m markerWidth=100 markerHeight=50 markerUnits=userSpaceOnUse orient=auto refX=50 refY=50><path d='M50,-5L105,50h-110z' fill=#0000ff /></marker><g marker-start='url(#m)'><path d='M50,0v50z'/><path d='M100,50h-50z'/></g></svg>", &.{ .{ 50, 10, 0x0000FF }, .{ 90, 50, 0x0000FF }, .{ 10, 50, 0xFFFFFF }, .{ 50, 90, 0xFFFFFF } } },
    // A text that is as long as it says, its letters too.
    .{ "<svg width=150 height=50 style='font: 40px monospace'><text y=36 textLength=100 lengthAdjust=spacingAndGlyphs>\u{2588}</text></svg>", &.{ .{ 5, 25, 0x000000 }, .{ 95, 25, 0x000000 }, .{ 105, 25, 0xFFFFFF } } },
    // A length without its unit is one in an attribute, and not in what a variable has for it.
    .{ "<svg width=100 height=50 style='--a: 40; --b: 40px'><rect width=40 height=20 fill=#0000ff /><rect y=20 width='var(--a)' height=20 fill=#ff0000 /><rect x=50 width='var(--b)' height=20 fill=#0000ff /></svg>", &.{ .{ 20, 10, 0x0000FF }, .{ 20, 30, 0xFFFFFF }, .{ 70, 10, 0x0000FF } } },
    // Letters that run from right to left: the second one is at the left, and an override turns what it is around.
    .{ "<svg width=150 height=50 style='font: 40px monospace'><text y=36><tspan fill=#ff0000>\u{202E}\u{2588}</tspan><tspan fill=#0000ff>\u{2588}</tspan></text></svg>", &.{ .{ 10, 25, 0x0000FF }, .{ 36, 25, 0xFF0000 } } },
    .{ "<svg width=150 height=50 style='font: 40px monospace'><text x=72.2 y=36><tspan style='unicode-bidi: bidi-override; direction: rtl'><tspan fill=#ff0000>\u{2588}</tspan><tspan fill=#0000ff>\u{2588}</tspan></tspan>\u{2588}</text></svg>", &.{ .{ 10, 25, 0x0000FF }, .{ 36, 25, 0xFF0000 }, .{ 60, 25, 0x000000 } } },
    // The order that fill, stroke and markers are painted in.
    .{ "<svg width=60 height=60><marker id=m overflow=visible markerUnits=userSpaceOnUse><rect x=-10 y=-10 width=20 height=20 fill=#0000ff /></marker><path d='M20 20H50V50H20z' marker-start='url(#m)' fill=#00ff00 stroke=#ff0000 stroke-width=10 paint-order='stroke markers'/></svg>", &.{ .{ 27, 27, 0x00FF00 }, .{ 17, 17, 0x0000FF }, .{ 40, 17, 0xFF0000 }, .{ 40, 22, 0x00FF00 } } },
    // Gradients: two circles that are one, and an inch of a box; HTML in a foreignObject, which `requiredExtensions` may ask for; the opacity of a part of a text.
    .{ "<svg width=200 height=50><radialGradient id=a r=100 fr=100><stop stop-color=#0000ff /><stop stop-color=#0000ff offset=1 /></radialGradient><rect width=50 height=50 fill='url(#a)'/><linearGradient id=b x2=1in><stop stop-color=#0000ff /><stop offset=1 stop-color=#00ff00 /></linearGradient><rect x=50 width=50 height=50 fill='url(#b)'/><switch><foreignObject x=100 width=50 height=50 requiredExtensions='http://www.w3.org/1999/xhtml'><div style='height: 50px; background: #00ff00'></div></foreignObject><rect x=100 width=50 height=50 fill=#ff0000 /></switch></svg>", &.{ .{ 25, 25, 0x0000FF }, .{ 51, 25, 0x0000FF }, .{ 125, 25, 0x00FF00 } } },
    .{ "<svg width=200 height=50 style='font: 40px monospace'><text y=36>\u{2588}<tspan style='opacity: 0.5'>\u{2588}</tspan></text></svg>", &.{ .{ 10, 25, 0x000000 }, .{ 36, 25, 0x7F7F7F } } },
    // The shadow of a row is around it, and its background behind its cells alone.
    .{ "<div style='display: table; margin: 20px; border-spacing: 10px'><div style='display: table-row; background: #0000ff; box-shadow: 0 0 0 5px #ff0000'><div style='display: table-cell; width: 20px; height: 20px'></div><div style='display: table-cell; width: 20px; height: 20px'></div></div></div>", &.{ .{ 40, 40, 0x0000FF }, .{ 55, 40, 0xFFFFFF }, .{ 40, 27, 0xFF0000 }, .{ 55, 27, 0xFF0000 } } },
    // A zoomed box stands on whole pixels of the page, and its images too.
    .{ "<div style='padding: 13px; width: 40px'><div style='zoom: 2; border: 10px solid; border-image: linear-gradient(#ff0000, #ff0000) 2; border-image-outset: 5px'></div></div>", &.{ .{ 2, 30, 0xFFFFFF }, .{ 3, 30, 0xFF0000 }, .{ 62, 30, 0xFF0000 }, .{ 63, 30, 0xFFFFFF } } },
};

/// The same, with a script that runs once the page is there.
const more_pages = [_]struct { []const u8, []const u8, []const Pixel }{
    // A pseudo-element that skips its contents has no letters, however often it is looked at.
    .{ "<style>li::after { content-visibility: hidden; content: 'a' }</style><img src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='30'%3E%3Ccircle r='9'/%3E%3Ctext %3EAb%3C/text%3E%3C/svg%3E\"><li style='list-style: square none; round'>", "", &.{.{ 190, 5, 0xFFFFFF }} },
    // What is seen through a box is so in the shape that its corners have.
    .{ "<div style='width: 200px; height: 120px; background: #ffffff'><div style='width: 100px; height: 100px; border-radius: 40px; corner-shape: scoop bevel; backdrop-filter: invert(1)'></div></div>", "", &.{ .{ 50, 50, 0x000000 }, .{ 15, 15, 0xFFFFFF }, .{ 25, 10, 0xFFFFFF }, .{ 85, 10, 0xFFFFFF }, .{ 82, 24, 0x000000 }, .{ 120, 50, 0xFFFFFF } } },
    // The symbol of a list item is as far from a zoomed item as from another.
    .{ "<ul style='margin: 0; padding: 0 0 0 40px; zoom: 2; font: 16px/20px monospace'><li></li></ul>", "", &.{ .{ 62, 21, 0x000000 }, .{ 51, 21, 0xFFFFFF } } },
    // A round corner has the colors of its border and of what is around the box, and nothing of the background under it; and a background that is cut by the borders is as dark at their edges as they are.
    .{ "<div style='width: 200px; height: 150px; background: #ffffff'><div style='box-sizing: border-box; width: 100px; height: 100px; border: 20px solid #ffffff; border-radius: 50px; background: #000000'></div></div>", "", &.{ .{ 14, 14, 0xFFFFFF }, .{ 15, 14, 0xFFFFFF }, .{ 14, 15, 0xFFFFFF }, .{ 15, 15, 0xFFFFFF }, .{ 13, 16, 0xFFFFFF }, .{ 16, 13, 0xFFFFFF }, .{ 50, 50, 0x000000 } } },
    // A slider has a mark for each value that its list suggests, and that it can have.
    .{ "<input type=range list=l value=100 style='display: block; margin: 0; width: 116px; height: 16px'><datalist id=l><option value=50></option><option value=900></option></datalist>", "", &.{ .{ 58, 13, 0x767676 }, .{ 30, 13, 0xFFFFFF }, .{ 56, 13, 0xFFFFFF } } },
    // A box that is turned and turned back has the edges of one that is only moved.
    .{ "<div style='position: absolute; left: 20.4px; top: 20.4px; width: 40px; height: 40px; background: #ff0000; transform: rotate(-45deg) translate(0) rotate(45deg)'></div>", "", &.{ .{ 20, 40, 0xFF0000 }, .{ 59, 40, 0xFF0000 }, .{ 60, 40, 0xFFFFFF }, .{ 40, 20, 0xFF0000 } } },
    // A recording that the page gives its controls can be seen, and one without is not there; so has a video a sign in its middle.
    .{ "<audio controls style='display: block; width: 200px; height: 50px'></audio><video controls style='display: block; width: 100px; height: 100px; background: #ff0000'></video><video style='position: absolute; left: 100px; top: 50px; width: 100px; height: 100px; background: #ff0000'></video>", "", &.{ .{ 40, 10, 0xF1F3F4 }, .{ 1, 1, 0xFFFFFF }, .{ 25, 25, 0x5F6368 }, .{ 50, 100, 0xFFFFFF }, .{ 50, 77, 0x730000 }, .{ 10, 60, 0xFF0000 }, .{ 150, 100, 0xFF0000 } } },
    // A `viewBox` without a width shows nothing of a symbol, and one with both all of it.
    .{ "<svg style='display: block' width=200 height=100><symbol id=a viewBox='0 0 0 100'><rect width=100 height=100 fill=red /></symbol><symbol id=b viewBox='0 0 100 100'><rect width=100 height=100 fill=green /></symbol><use href='#a' width=100 height=100 /><use href='#b' x=100 width=100 height=100 /></svg>", "", &.{ .{ 50, 50, 0xFFFFFF }, .{ 150, 50, 0x008000 } } },
    // The mask of a box that is in pieces on two lines is over both together, or over each by itself (CSS Fragmentation 3 5.4).
    .{ "<p style='margin: 0; width: 60px; font: 20px/40px monospace'><span style='color: transparent; background: #ff0000; mask: linear-gradient(90deg, #000 50%, transparent 0)'>aaaa aaaa</span></p>", "", &.{ .{ 40, 20, 0xFF0000 }, .{ 10, 60, 0xFFFFFF }, .{ 40, 60, 0xFFFFFF } } },
    .{ "<p style='margin: 0; width: 60px; font: 20px/40px monospace'><span style='box-decoration-break: clone; color: transparent; background: #ff0000; mask: linear-gradient(90deg, #000 50%, transparent 0)'>aaaa aaaa</span></p>", "", &.{ .{ 10, 20, 0xFF0000 }, .{ 40, 20, 0xFFFFFF }, .{ 10, 60, 0xFF0000 }, .{ 40, 60, 0xFFFFFF } } },
    // The button of a file's control is a box of its own, before the file's name on either side, and is not there where it is asked not to be.
    .{ "<style>input { display: block; margin: 0; width: 190px; color: transparent; font: 20px/40px monospace;  } input::file-selector-button { background: #ff0000; border: 2px solid #0000ff; color: transparent; padding: 1px 6px; margin: 0;  }</style><input type=file>", "", &.{ .{ 1, 20, 0x0000FF }, .{ 10, 20, 0xFF0000 }, .{ 140, 20, 0xFF0000 }, .{ 170, 20, 0xFFFFFF }, .{ 10, 1, 0xFFFFFF }, .{ 10, 39, 0xFFFFFF } } },
    .{ "<style>input { display: block; margin: 0; width: 190px; color: transparent; font: 20px/40px monospace; direction: rtl } input::-webkit-file-upload-button { background: #ff0000; border: 2px solid #0000ff; color: transparent; padding: 1px 6px; margin: 0;  }</style><input type=file>", "", &.{ .{ 189, 20, 0x0000FF }, .{ 180, 20, 0xFF0000 }, .{ 50, 20, 0xFF0000 }, .{ 20, 20, 0xFFFFFF } } },
    .{ "<style>input { display: block; margin: 0; width: 190px; color: transparent; font: 20px/40px monospace;  } input::file-selector-button { background: #ff0000; border: 2px solid #0000ff; color: transparent; padding: 1px 6px; margin: 0; margin-inline-start: 10px; background: none }</style><input type=file>", "", &.{ .{ 5, 20, 0xFFFFFF }, .{ 11, 20, 0x0000FF }, .{ 20, 20, 0xFFFFFF } } },
    .{ "<style>input { display: block; margin: 0; width: 190px; color: transparent; font: 20px/40px monospace; writing-mode: vertical-rl; width: 40px; height: 150px } input::file-selector-button { background: #ff0000; border: 2px solid #0000ff; color: transparent; padding: 1px 6px; margin: 0; padding: 6px 1px }</style><input type=file>", "", &.{ .{ 20, 1, 0x0000FF }, .{ 20, 10, 0xFF0000 }, .{ 20, 140, 0xFF0000 }, .{ 1, 10, 0xFFFFFF }, .{ 39, 10, 0xFFFFFF } } },
    .{ "<style>input { display: block; margin: 0; width: 190px; color: transparent; font: 20px/40px monospace;  } input::file-selector-button { background: #ff0000; border: 2px solid #0000ff; color: transparent; padding: 1px 6px; margin: 0; display: none }</style><input type=file>", "", &.{ .{ 1, 20, 0xFFFFFF }, .{ 10, 20, 0xFFFFFF } } },
    // Filters: of a function, of one that draws beside the box, and of the page's own.
    .{ "<div style='width: 60px; height: 60px; background: #ff0000; filter: invert(1)'></div>", "", &.{ .{ 30, 30, 0x00FFFF }, .{ 70, 30, 0xFFFFFF } } },
    .{ "<div style='width: 60px; height: 60px; background: #ff0000; filter: drop-shadow(70px 0 0 #00ff00)'></div>", "", &.{ .{ 30, 30, 0xFF0000 }, .{ 65, 30, 0xFFFFFF }, .{ 100, 30, 0x00FF00 } } },
    .{ "<svg width=0 height=0 style='position: absolute'><filter id=f x=0 y=0 width=3 height=1><feOffset dx=70 /></filter></svg><div style='width: 60px; height: 60px; background: #ff0000; filter: url(#f)'></div>", "", &.{ .{ 30, 30, 0xFFFFFF }, .{ 100, 30, 0xFF0000 } } },
    // A filter that has the primitives of another one, which its href names.
    .{ "<svg width=0 height=0 style='position: absolute'><filter id=f><feOffset dx=70 /></filter><filter id=g x=0 y=0 width=3 height=1 href='#f'></filter></svg><div style='width: 60px; height: 60px; background: #ff0000; filter: url(#g)'></div>", "", &.{ .{ 30, 30, 0xFFFFFF }, .{ 100, 30, 0xFF0000 } } },
    // A picture that its file says is on its side, and as the file has it.
    .{ "<img style='display: block; width: 40px' src='data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAAGmVYSWZJSSoACAAAAAEAEgEDAAEAAAAGAAAAAAAAALdIESkAAAANSURBVHjaY/jPAAT/AQcAAf89fYxJAAAAAElFTkSuQmCC'>", "", &.{ .{ 20, 5, 0xFF0000 }, .{ 20, 75, 0x0000FF }, .{ 45, 20, 0xFFFFFF } } },
    .{ "<img style='display: block; width: 40px; image-orientation: none' src='data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAAGmVYSWZJSSoACAAAAAEAEgEDAAEAAAAGAAAAAAAAALdIESkAAAANSURBVHjaY/jPAAT/AQcAAf89fYxJAAAAAElFTkSuQmCC'>", "", &.{ .{ 4, 10, 0xFF0000 }, .{ 36, 10, 0x0000FF }, .{ 20, 60, 0xFFFFFF } } },
    // A drawing that is a file: a part that it uses twice, and what it is seen through itself.
    .{ "<img style='display: block' src='data:image/svg+xml,<svg xmlns=%22http://www.w3.org/2000/svg%22 width=%2260%22 height=%2260%22><defs><rect id=%22r%22 width=%2230%22 height=%2260%22 fill=%22red%22/></defs><use href=%22%23r%22 x=%2230%22/></svg>'>", "", &.{ .{ 10, 30, 0xFFFFFF }, .{ 45, 30, 0xFF0000 } } },
    .{ "<img style='display: block' src='data:image/svg+xml,<svg xmlns=%22http://www.w3.org/2000/svg%22 width=%2260%22 height=%2260%22 style=%22filter: invert(1)%22><rect width=%2230%22 height=%2260%22 fill=%22red%22/></svg>'>", "", &.{ .{ 10, 30, 0x00FFFF }, .{ 45, 30, 0xFFFFFF } } },
    // HTML in one, with the picture that it brings, as large as the image is.
    .{ "<img style='display: block; width: 120px; height: 60px' src='data:image/svg+xml,<svg xmlns=%22http://www.w3.org/2000/svg%22 width=%2260%22 height=%2230%22><foreignObject width=%2260%22 height=%2230%22><div xmlns=%22http://www.w3.org/1999/xhtml%22 style=%22width: 20px; height: 30px; background: red%22><img style=%22display: block; width: 10px%22 src=%22data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAAGmVYSWZJSSoACAAAAAEAEgEDAAEAAAAGAAAAAAAAALdIESkAAAANSURBVHjaY/jPAAT/AQcAAf89fYxJAAAAAElFTkSuQmCC%22/></div></foreignObject></svg>'>", "", &.{ .{ 30, 30, 0xFF0000 }, .{ 10, 30, 0x0000FF }, .{ 45, 30, 0xFFFFFF } } },
    // What a page writes into a box to tick.
    .{ "<style>input { appearance: none; display: block; margin: 0; width: 40px; height: 40px } input::before { content: ''; display: block; width: 20px; height: 20px; background: #ff0000 } input:checked::before { background: #0000ff }</style><input type=checkbox checked><input type=checkbox>", "", &.{ .{ 10, 10, 0x0000FF }, .{ 30, 30, 0xFFFFFF }, .{ 10, 50, 0xFF0000 } } },
    // Lines between columns, and between the rows and the columns of a grid.
    .{ "<div style='columns: 3 30px; column-rule: 10px solid #ff0000; column-gap: 10px; column-fill: auto; width: 110px; height: 50px'><div style='height: 90px; background: #0000ff'></div></div>", "", &.{ .{ 15, 20, 0x0000FF }, .{ 35, 45, 0xFF0000 }, .{ 55, 20, 0x0000FF }, .{ 55, 45, 0xFFFFFF }, .{ 75, 45, 0xFFFFFF } } },
    // They go down to the end of a container that is higher than its columns, but not behind a box across them.
    .{ "<div style='columns: 2; column-rule: 10px solid #ff0000; column-gap: 10px; width: 110px; height: 100px'><div style='height: 40px'></div></div>", "", &.{ .{ 55, 10, 0xFF0000 }, .{ 55, 90, 0xFF0000 }, .{ 55, 110, 0xFFFFFF } } },
    .{ "<div style='columns: 2; column-rule: 10px solid #ff0000; column-gap: 10px; width: 110px; height: 100px'><div style='height: 40px'></div><div style='column-span: all; height: 10px'></div></div>", "", &.{ .{ 55, 10, 0xFF0000 }, .{ 55, 90, 0xFFFFFF } } },
    .{ "<div style='display: grid; grid-template-columns: 30px 30px; grid-template-rows: 20px 20px; gap: 10px; row-rule: 10px solid #00ff00; column-rule: 10px solid #ff0000; width: 70px'><div></div><div></div><div></div><div></div></div>", "", &.{ .{ 35, 10, 0xFF0000 }, .{ 35, 40, 0xFF0000 }, .{ 15, 25, 0x00FF00 }, .{ 55, 25, 0x00FF00 }, .{ 15, 10, 0xFFFFFF } } },
    // A background within letters alone, and a box that is mixed with what is behind it.
    .{ "<div style='font: 40px/40px monospace; color: transparent; background: #ff0000; background-clip: text'>\u{2588}</div>", "", &.{ .{ 10, 20, 0xFF0000 }, .{ 80, 20, 0xFFFFFF } } },
    .{ "<div style='width: 60px; height: 60px; background: #ff0000'><div style='width: 30px; height: 60px; background: #ffff00; mix-blend-mode: difference'></div></div>", "", &.{ .{ 10, 30, 0x00FF00 }, .{ 45, 30, 0xFF0000 } } },
    .{ "<div style='width: 60px; height: 60px; background: conic-gradient(#ff0000 25%, #0000ff 0 50%, #00ff00 0 75%, #000000 0)'></div>", "", &.{ .{ 45, 15, 0xFF0000 }, .{ 45, 45, 0x0000FF }, .{ 15, 45, 0x00FF00 }, .{ 15, 15, 0x000000 } } },
    .{ "<div style='width: 60px; height: 60px; background: #ff0000; border-radius: 30px'></div>", "", &.{ .{ 2, 2, 0xFFFFFF }, .{ 30, 30, 0xFF0000 }, .{ 57, 57, 0xFFFFFF } } },
    .{ "<div style='width: 60px; height: 60px; background: #ff0000; box-shadow: inset 20px 0 #0000ff, 70px 0 #00ff00'></div>", "", &.{ .{ 10, 30, 0x0000FF }, .{ 40, 30, 0xFF0000 }, .{ 65, 30, 0xFFFFFF }, .{ 100, 30, 0x00FF00 } } },
    // The mark of a letter that stands upright on a line that goes down is to the right of that.
    .{ "<div style='writing-mode: vertical-rl; text-orientation: upright; position: absolute; left: 0; top: 0; font: 40px/80px monospace; color: transparent; text-emphasis: \"\u{2588}\" #ff0000'>A</div>", "", &.{ .{ 75, 23, 0xFF0000 }, .{ 40, 23, 0xFFFFFF }, .{ 20, 23, 0xFFFFFF } } },
    // A gradient that is all of the content of a pseudo-element.
    .{ "<style>div::before { content: linear-gradient(#ff0000, #ff0000); display: block; width: 60px; height: 40px; padding: 10px; background: #0000ff }</style><div></div>", "", &.{ .{ 5, 30, 0x0000FF }, .{ 40, 30, 0xFF0000 }, .{ 75, 30, 0x0000FF } } },
    // The line under a text is under none of the small text over it.
    .{ "<div style='font: 40px/80px monospace; color: transparent; text-decoration: underline #ff0000 6px; text-decoration-skip-ink: none'><ruby>AA<rt style='font-size: 20px; line-height: 20px'>AAAA</rt></ruby></div>", "", &.{ .{ 20, 25, 0xFFFFFF }, .{ 20, 65, 0xFF0000 } } },
    // The back of a box, and which of two is nearer.
    .{ "<div style='width: 60px; height: 60px; background: #ff0000; transform: rotateY(180deg); backface-visibility: hidden'></div>", "", &.{.{ 30, 30, 0xFFFFFF }} },
    .{ "<div style='width: 60px; height: 60px; transform-style: preserve-3d'><div style='position: absolute; width: 60px; height: 60px; background: #ff0000; transform: translateZ(10px)'></div><div style='position: absolute; width: 60px; height: 60px; background: #0000ff'></div></div>", "", &.{.{ 30, 30, 0xFF0000 }} },
    .{ "<img style='display: block; width: 80px; height: 80px; object-fit: contain; object-position: 0 0' src='data:image/bmp;base64,Qk1OAAAAAAAAADYAAAAoAAAABAAAAAIAAAABABgAAAAAABgAAAATCwAAEwsAAAAAAAAAAAAAAIAAAIAAAIAAAIAAAIAAAIAAAIAAAIAA'>", "", &.{ .{ 40, 20, 0x008000 }, .{ 40, 60, 0xFFFFFF } } },
    .{ "<div style='width: 60px; height: 60px; border: 20px solid; border-image: linear-gradient(90deg, #ff0000 50%, #0000ff 0) 20'></div>", "", &.{ .{ 10, 50, 0xFF0000 }, .{ 90, 50, 0x0000FF }, .{ 50, 50, 0xFFFFFF } } },
    // A picture that is highlighted, and one that is selected: the colour is over it.
    .{ "<style>::highlight(own) { background: #0000ff }</style><p style='margin: 0; line-height: 0'><img style='width: 40px; height: 40px' src='data:image/bmp;base64,Qk1OAAAAAAAAADYAAAAoAAAABAAAAAIAAAABABgAAAAAABgAAAATCwAAEwsAAAAAAAAAAAAAAIAAAIAAAIAAAIAAAIAAAIAAAIAAAIAA'><img style='width: 40px; height: 40px' src='data:image/bmp;base64,Qk1OAAAAAAAAADYAAAAoAAAABAAAAAIAAAABABgAAAAAABgAAAATCwAAEwsAAAAAAAAAAAAAAIAAAIAAAIAAAIAAAIAAAIAAAIAAAIAA'></p>", "const p = document.querySelector('p'); CSS.highlights.set('own', new Highlight(new StaticRange({ startContainer: p, startOffset: 0, endContainer: p, endOffset: 1 })))", &.{ .{ 20, 20, 0x003399 }, .{ 60, 20, 0x008000 } } },
    // What a script highlights, by a range that does not move; what is selected; a dialog over all; a box that is scrolled; a canvas.
    .{ "<style>p { margin: 0; font: 40px/40px monospace } ::highlight(own) { background: #00ff00 }</style><p>&nbsp;&nbsp;&nbsp;&nbsp;</p>", "const text = document.querySelector('p').firstChild; CSS.highlights.set('own', new Highlight(new StaticRange({ startContainer: text, startOffset: 1, endContainer: text, endOffset: 3 })))", &.{ .{ 10, 20, 0xFFFFFF }, .{ 36, 20, 0x00FF00 }, .{ 60, 20, 0x00FF00 }, .{ 84, 20, 0xFFFFFF } } },
    .{ "<style>p { margin: 0; font: 40px/40px monospace } ::selection { background: #0000ff }</style><p>&nbsp;&nbsp;&nbsp;&nbsp;</p>", "const text = document.querySelector('p').firstChild; getSelection().setBaseAndExtent(text, 1, text, 3)", &.{ .{ 10, 20, 0xFFFFFF }, .{ 36, 20, 0x0000FF }, .{ 60, 20, 0x0000FF }, .{ 84, 20, 0xFFFFFF } } },
    // The background of what is selected is over the letter beside it, whose edge goes 5 px into it, and under a line that is under all of them (GitHub #2469).
    .{ "<style>p { margin: 0; font: 40px/40px monospace; color: #ff0000; -webkit-text-stroke: 10px #ff0000 } ::selection { background: #0000ff; color: transparent }</style><p>\u{2588}\u{2588}</p>", "const text = document.querySelector('p').firstChild; getSelection().setBaseAndExtent(text, 0, text, 1)", &.{ .{ 10, 20, 0x0000FF }, .{ 21, 20, 0x0000FF }, .{ 30, 20, 0xFF0000 } } },
    .{ "<style>p { margin: 0; font: 40px/40px monospace; text-decoration: underline 6px #00ff00 } ::selection { background: #0000ff }</style><p>&nbsp;&nbsp;</p>", "const text = document.querySelector('p').firstChild; getSelection().setBaseAndExtent(text, 0, text, 1)", &.{ .{ 12, 10, 0x0000FF }, .{ 12, 38, 0x00FF00 }, .{ 36, 10, 0xFFFFFF }, .{ 36, 38, 0x00FF00 } } },
    .{ "<style>dialog { margin: 45px 70px; border: 0; padding: 0; width: 60px; height: 60px; background: #ff0000 } ::backdrop { background: #00ff00 }</style><div style='position: relative; z-index: 9; width: 200px; height: 150px; background: #0000ff'></div><dialog></dialog>", "document.querySelector('dialog').showModal()", &.{ .{ 5, 5, 0x00FF00 }, .{ 100, 75, 0xFF0000 } } },
    .{ "<div id=s style='width: 60px; height: 60px; overflow: hidden'><div style='height: 100px; background: #ff0000'></div><div style='height: 100px; background: #0000ff'></div></div>", "document.querySelector('#s').scrollTop = 70", &.{ .{ 30, 10, 0xFF0000 }, .{ 30, 50, 0x0000FF }, .{ 30, 70, 0xFFFFFF } } },
    .{ "<div style='transform: scale(0)'><dialog style='margin: 0; border: 0; padding: 0; width: 60px; height: 60px; background: #ff0000'></dialog></div>", "document.querySelector('dialog').showModal()", &.{.{ 30, 30, 0xFF0000 }} },
    // What a drawing has the lengths of the viewport and the colours of the page of: as large as it is shown, and as dark as it is where it is.
    .{ "<img style='display: block; width: 60px; height: 60px' src=\"data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg'><rect width='50vw' height='50vh' fill='red'/></svg>\">", "", &.{ .{ 25, 25, 0xFF0000 }, .{ 35, 35, 0xFFFFFF } } },
    .{ "<style>div { width: 60px; height: 60px; background: url(\"data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' width='60' height='60'>%3Cstyle>rect { fill: red } @media (prefers-color-scheme: dark) { rect { fill: blue } }%3C/style><rect width='60' height='60'/></svg>\") }</style><div></div><div style='color-scheme: dark'></div>", "", &.{ .{ 30, 30, 0xFF0000 }, .{ 30, 90, 0x0000FF } } },
    // Two turns about two axes, in one space: the outer one is of a box that is positioned, or that an animation turns.
    .{ "<style>.f { position: absolute; top: 0; left: 50px; width: 40px; height: 40px; transform: rotateY(180deg); transform-style: preserve-3d } .b { background: linear-gradient(90deg, #ff0000 50%, #0000ff 50%); transform: rotateY(180deg); position: absolute; top: 0; left: 0; width: 60px; height: 60px; backface-visibility: hidden }</style><div class=f><div class=b></div></div>", "", &.{ .{ 35, 30, 0xFF0000 }, .{ 85, 30, 0x0000FF }, .{ 100, 30, 0xFFFFFF } } },
    .{ "<style>.f { width: 40px; height: 40px; transform-style: preserve-3d } .b { background: linear-gradient(90deg, #ff0000 50%, #0000ff 50%); transform: translateX(-60px); position: absolute; top: 0; left: 0; width: 60px; height: 40px }</style><div class=f><div class=b></div></div>", "const turn = document.querySelector('.f').animate([{ transform: 'rotate(180deg)' }, { transform: 'rotate(180deg)' }], 1e6); turn.pause(); turn.currentTime = 100", &.{ .{ 55, 30, 0x0000FF }, .{ 85, 30, 0xFF0000 } } },
    // A box in two columns that is moved is so in pieces, and what is around it is one: inverted once.
    .{ "<div style='background: #ffff00; width: 100px; height: 60px; backdrop-filter: invert(1)'><div style='columns: 2; column-gap: 0; width: 100px; height: 30px; column-fill: auto'><div style='height: 60px; transform: translateX(5px); background: #00ff00'></div></div></div>", "", &.{ .{ 25, 15, 0x00FF00 }, .{ 25, 45, 0xFFFF00 } } },
    .{ "<div style='background: #ff0000; width: 100px; height: 60px'><div style='width: 100px; height: 60px; backdrop-filter: invert(1)'><div style='columns: 2; column-gap: 0; width: 100px; height: 30px; column-fill: auto'><div style='height: 60px; transform: translateX(5px); background: #00ff00'></div></div></div></div>", "", &.{ .{ 25, 15, 0x00FF00 }, .{ 25, 45, 0x00FFFF } } },
    // The last line that is shown is cut off within a word after `-webkit-line-clamp`, and before the word after `line-clamp`.
    .{ "<div style='display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 1; overflow: hidden; width: 121px; font: 20px/40px monospace'>\u{2588}\u{2588} \u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588} \u{2588}\u{2588}</div>", "", &.{ .{ 6, 20, 0x000000 }, .{ 42, 20, 0x000000 }, .{ 90, 20, 0x000000 } } },
    .{ "<div style='line-clamp: 1; width: 121px; font: 20px/40px monospace'>\u{2588}\u{2588} \u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588} \u{2588}\u{2588}</div>", "", &.{ .{ 6, 20, 0x000000 }, .{ 42, 20, 0xFFFFFF }, .{ 90, 20, 0xFFFFFF } } },
    // In Thai, whose words have no spaces between them, that is behind the second one: seven letters, and then the "…". (There is no font of it here, and each letter is a frame of 12 px.)
    .{ "<div style='line-clamp: 1; width: 130px; font: 20px/40px monospace'>ภาษาไทยเป็นภาษา</div>", "", &.{ .{ 86, 26, 0x000000 }, .{ 85, 20, 0xFFFFFF }, .{ 97, 20, 0xFFFFFF }, .{ 100, 26, 0xFFFFFF } } },
    // A margin of a small text is between it and what it is over.
    .{ "<div style='font: 20px/20px monospace'><ruby>\u{2588}<rt style='font: 20px/20px monospace; margin-bottom: 20px; color: #ff0000'>\u{2588}\u{2588}</rt></ruby></div>", "", &.{ .{ 12, 10, 0xFF0000 }, .{ 12, 30, 0xFFFFFF }, .{ 12, 50, 0x000000 } } },
    // A field ends with what its `text-overflow` says.
    .{ "<input value='\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}' style=\"display: block; margin: 0; border: 0; padding: 0 10px; width: 100px; height: 40px; box-sizing: border-box; background: none; color: #000000; font: 20px/40px monospace; text-overflow: ' '\">", "", &.{ .{ 15, 20, 0x000000 }, .{ 65, 20, 0x000000 }, .{ 75, 20, 0xFFFFFF }, .{ 95, 20, 0xFFFFFF } } },
    .{ "<textarea wrap=off style=\"display: block; margin: 0; border: 0; padding: 0 10px; width: 100px; height: 120px; box-sizing: border-box; background: none; resize: none; color: #000000; font: 20px/40px monospace; text-overflow: ' '\">\u{2588}\u{2588}\n\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\n\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}</textarea>", "", &.{ .{ 15, 20, 0x000000 }, .{ 40, 20, 0xFFFFFF }, .{ 65, 60, 0x000000 }, .{ 75, 60, 0xFFFFFF }, .{ 65, 100, 0x000000 }, .{ 75, 100, 0xFFFFFF } } },
    // One that was scrolled shows its text as far as that goes, in a text area and from right to left too.
    .{ "<input value='\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}' style=\"display: block; margin: 0; border: 0; padding: 0 10px; width: 100px; height: 40px; box-sizing: border-box; background: none; color: #000000; font: 20px/40px monospace; text-overflow: ' '\">", "document.querySelector('input').scrollLeft = 5", &.{ .{ 15, 20, 0x000000 }, .{ 85, 20, 0x000000 } } },
    .{ "<textarea wrap=off dir=rtl style=\"display: block; margin: 0; border: 0; padding: 0 10px; width: 100px; height: 40px; box-sizing: border-box; background: none; resize: none; overflow: hidden; color: #000000; font: 20px/40px monospace; text-overflow: ' '\">\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}</textarea>", "document.querySelector('textarea').scrollLeft = -5", &.{ .{ 15, 20, 0x000000 }, .{ 85, 20, 0x000000 } } },
    // The background ends within the borders that hide it, also where the box has none on one side.
    .{ "<div style='border: 20px solid #ff0000; border-bottom: 0; border-radius: 15px 15px 0 0; background: #0000ff; width: 60px; height: 60px'></div>", "", &.{ .{ 11, 0, 0xFF6E6E }, .{ 50, 10, 0xFF0000 }, .{ 50, 79, 0x0000FF } } },
    // A picture in a shadow tree is selected with its host.
    .{ "<div>a</div><div id=h></div><div>b</div>", "const h = document.querySelector('#h'); h.attachShadow({ mode: 'open' }).innerHTML = '<img style=\\'display: block; width: 40px; height: 40px; background: #000000\\'>'; h.style.cssText = 'position: absolute; top: 0; left: 0'; getSelection().selectAllChildren(document.body)", &.{.{ 20, 20, 0x0F3E7E }} },
    // What a recording is started with is in the middle of it, also on a line that goes down.
    .{ "<div style='writing-mode: vertical-lr; font-size: 0'><video controls width=100 height=40></video></div>", "", &.{ .{ 40, 20, 0x737373 }, .{ 20, 50, 0xFFFFFF } } },
    // The values that a slider cannot have get no mark.
    .{ "<input type=range list=l min=-5 max=5 step=3 value=1 style='display: block; margin: 0; width: 116px; height: 16px'><datalist id=l><option value=-2></option><option value=0></option><option value=4></option></datalist>", "", &.{ .{ 38, 13, 0x767676 }, .{ 58, 13, 0xFFFFFF }, .{ 98, 13, 0x767676 } } },
    // A picture that is repeated along one side is on whole pixels on the other.
    .{ "<div style='position: absolute; top: 4.4px; left: 0; width: 60px; height: 30px; background: #ff0000 url(data:image/bmp;base64,Qk1OAAAAAAAAADYAAAAoAAAABAAAAAIAAAABABgAAAAAABgAAAATCwAAEwsAAAAAAAAAAAAAAIAAAIAAAIAAAIAAAIAAAIAAAIAAAIAA) 0 0 / 40px 20px repeat-x'></div>", "", &.{ .{ 10, 4, 0x008000 }, .{ 50, 23, 0x008000 }, .{ 10, 24, 0xFF0000 } } },
    // A page that is a drawing shows what is in its svg element.
    .{ "<iframe style='border: 0; display: block; width: 100px; height: 100px' src=\"data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' width='40' height='40'><rect width='100' height='100' fill='red'/></svg>\"></iframe>", "", &.{ .{ 20, 20, 0xFF0000 }, .{ 60, 60, 0xFFFFFF } } },
    // The colours of a gradient that go over into one another by their light, and alpha for itself.
    .{ "<svg style='display: block' width=200 height=100><linearGradient id=g color-interpolation=linearRGB><stop stop-color='#000000' /><stop offset=1 stop-color='#ffffff' /></linearGradient><linearGradient id=h color-interpolation=linearRGB><stop stop-color='#000000' /><stop offset=1 stop-color='#000000' stop-opacity=0 /></linearGradient><rect width=200 height=50 fill='url(#g)' /><rect y=50 width=200 height=50 fill='url(#h)' /></svg>", "", &.{ .{ 100, 25, 0xBCBCBC }, .{ 100, 75, 0x808080 } } },
    // The caret of an editing host and of a field that have the focus, and what is selected in one; none without the focus, and none of a color that nobody sees.
    .{ "<style>* { outline: none } div { margin: 0; width: 100px; font: 20px/20px monospace; caret-color: #0000ff; caret-shape: block }</style><div contenteditable>\u{A0}\u{A0}</div><div contenteditable></div>", "document.querySelector('div').focus(); getSelection().collapse(document.querySelector('div').firstChild, 1)", &.{ .{ 6, 10, 0xFFFFFF }, .{ 18, 10, 0x0000FF }, .{ 30, 10, 0xFFFFFF }, .{ 6, 30, 0xFFFFFF } } },
    .{ "<style>* { outline: none } div { margin: 0; width: 100px; font: 20px/20px monospace; caret-color: #0000ff }</style><div contenteditable>\u{A0}\u{A0}</div><div contenteditable></div>", "document.querySelectorAll('div')[1].focus()", &.{ .{ 0, 10, 0xFFFFFF }, .{ 0, 30, 0x0000FF }, .{ 1, 30, 0xFFFFFF } } },
    .{ "<style>* { outline: none } div { margin: 0; width: 100px; font: 20px/20px monospace; caret-color: #0000ff; caret-shape: underscore }</style><div contenteditable>\u{A0}\u{A0}</div>", "document.querySelector('div').focus()", &.{ .{ 6, 5, 0xFFFFFF }, .{ 6, 21, 0x0000FF }, .{ 18, 21, 0xFFFFFF } } },
    .{ "<style>* { outline: none } div { margin: 0; width: 100px; font: 20px/20px monospace; caret-color: transparent; caret-shape: block }</style><div contenteditable>\u{A0}\u{A0}</div>", "document.querySelector('div').focus()", &.{.{ 6, 10, 0xFFFFFF }} },
    .{ "<style>input { display: block; margin: 0; border: 0; padding: 0; width: 100px; height: 40px; outline: none; background: none; font: 20px/40px monospace; caret-color: #0000ff; caret-shape: block }</style><input value='\u{A0}\u{A0}\u{A0}'><input value='\u{A0}\u{A0}\u{A0}'>", "document.querySelector('input').focus(); document.querySelector('input').setSelectionRange(1, 1)", &.{ .{ 6, 20, 0xFFFFFF }, .{ 18, 20, 0x0000FF }, .{ 30, 20, 0xFFFFFF }, .{ 18, 60, 0xFFFFFF } } },
    .{ "<style>input { display: block; margin: 0; border: 0; padding: 0; width: 100px; height: 40px; outline: none; background: none; font: 20px/40px monospace } input::selection { background: #0000ff }</style><input value='\u{A0}\u{A0}\u{A0}'>", "document.querySelector('input').focus(); document.querySelector('input').setSelectionRange(1, 2)", &.{ .{ 6, 20, 0xFFFFFF }, .{ 18, 20, 0x0000FF }, .{ 30, 20, 0xFFFFFF } } },
    .{ "<style>input { display: block; margin: 0; border: 0; padding: 0; width: 100px; height: 40px; outline: none; background: none; font: 20px/40px monospace; caret-color: #0000ff }</style><input>", "document.querySelector('input').focus()", &.{ .{ 0, 20, 0x0000FF }, .{ 1, 20, 0xFFFFFF } } },
    // ... none in a host that lost the focus, behind a line break on the next line, and in a host whose only element is left out.
    .{ "<style>* { outline: none } div { margin: 0; width: 100px; font: 20px/20px monospace; caret-color: #0000ff; caret-shape: block }</style><div contenteditable>\u{A0}\u{A0}</div><div></div>", "const d = document.querySelector('div'); d.focus(); d.blur()", &.{.{ 6, 10, 0xFFFFFF }} },
    .{ "<style>* { outline: none } pre { margin: 0; width: 100px; font: 20px/20px monospace; caret-color: #0000ff; caret-shape: block }</style><pre contenteditable>\u{A0}\n<br></pre>", "const d = document.querySelector('pre'); d.focus(); getSelection().collapse(d.firstChild, 2)", &.{ .{ 18, 10, 0xFFFFFF }, .{ 6, 30, 0x0000FF } } },
    .{ "<style>* { outline: none } div { margin: 0; width: 100px; font: 20px/20px monospace; caret-color: #0000ff; caret-shape: block }</style><div contenteditable><br style='display: none'></div>", "document.querySelector('div').focus()", &.{.{ 6, 10, 0x0000FF }} },
    // The hint of a field that has the focus is there behind the caret.
    .{ "<style>input { display: block; margin: 0; border: 0; padding: 0; width: 100px; height: 40px; outline: none; background: none; font: 20px/40px monospace; caret-color: #0000ff } input::placeholder { color: #ff0000 }</style><input placeholder='\u{2588}\u{A0}\u{2588} of the page'>", "document.querySelector('input').focus()", &.{ .{ 0, 20, 0x0000FF }, .{ 6, 20, 0xFF0000 }, .{ 18, 20, 0xFFFFFF }, .{ 30, 20, 0xFF0000 } } },
    // The text of a field, and what a drop-down box shows, is seen between its paddings, and that of a text area over them.
    .{ "<style>input, textarea, select { display: block; margin: 0; border: 0; padding: 0 30px; width: 100px; height: 40px; box-sizing: border-box; outline: none; background: none; color: #000000; font: 20px/40px monospace }</style><input value='\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}'><input placeholder='\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}' style='position: absolute; top: 0; left: 100px'><textarea wrap=off style='overflow: hidden; resize: none'>\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}</textarea><select style='appearance: none'><option>\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}</select>", "", &.{ .{ 25, 20, 0xFFFFFF }, .{ 40, 20, 0x000000 }, .{ 68, 20, 0x000000 }, .{ 72, 20, 0xFFFFFF }, .{ 95, 20, 0xFFFFFF }, .{ 172, 20, 0xFFFFFF }, .{ 40, 60, 0x000000 }, .{ 95, 60, 0x000000 }, .{ 40, 100, 0x000000 }, .{ 72, 100, 0xFFFFFF } } },
    // An image without its address shows nothing.
    .{ "<svg style='display: block' width=60 height=60><rect width=60 height=60 fill=#0000ff /><image width=60 height=60 href=\"data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' width='60' height='60'><rect width='60' height='60' fill='red'/></svg>\" /></svg>", "document.querySelector('image').removeAttribute('href')", &.{.{ 30, 30, 0x0000FF }} },
    // Nothing in a drawing waits until somebody sees it.
    .{ "<img style='display: block' src=\"data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' width='60' height='60'><foreignObject width='60' height='60'><div xmlns='http://www.w3.org/1999/xhtml' style='content-visibility: auto'><div style='height: 40px; background: red'></div></div></foreignObject></svg>\">", "", &.{ .{ 30, 20, 0xFF0000 }, .{ 30, 50, 0xFFFFFF } } },
    // An element that shows a picture from now on.
    .{ "<style>#t { content: none } #t.is { content: url(\"data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' width='60' height='60'><rect width='60' height='60' fill='red'/></svg>\") }</style><div id=t>this is not seen</div>", "const t = document.querySelector('#t'); t.offsetWidth; t.className = 'is'", &.{ .{ 30, 5, 0xFF0000 }, .{ 30, 55, 0xFF0000 }, .{ 90, 30, 0xFFFFFF } } },
    // The option of a list box that is chosen looks so as far as its text goes, wherever the list box is scrolled to.
    .{ "<select size=2 style='display: block; margin: 0; border: 0; padding: 0; width: 60px; overflow: scroll; scrollbar-width: none; outline: none; font: 20px/20px monospace'><option selected>AAAAAAAA</option></select>", "const s = document.querySelector('select'); s.focus(); s.scrollLeft = 1000", &.{ .{ 59, 5, 0x1967D2 }, .{ 0, 5, 0x1967D2 } } },
    .{ "<canvas width=60 height=60 style='display: block'></canvas>", "const to = document.querySelector('canvas').getContext('2d'); to.fillStyle = '#ff0000'; to.fillRect(10, 10, 20, 20); to.globalAlpha = 0.5; to.fillRect(40, 10, 10, 10)", &.{ .{ 5, 5, 0xFFFFFF }, .{ 20, 20, 0xFF0000 }, .{ 45, 15, 0xFF7F7F } } },
};

/// How many of `pixels` have another colour in the picture of the page that is `markup`, after `script`.
fn wrongPixels(page: helpers.Page, markup: []const u8, script: []const u8, pixels: []const Pixel) !usize {
    const write = try std.fmt.allocPrint(testing.allocator, "document.documentElement.innerHTML = `<head></head><body style=\"margin: 0\">{s}</body>`", .{markup});
    defer testing.allocator.free(write);
    try page.run(write);
    if (script.len != 0) {
        try page.settle();
        const steps = try std.fmt.allocPrint(testing.allocator, "{{ {s} }}", .{script});
        defer testing.allocator.free(steps);
        try page.run(steps);
    }
    try page.settle();
    return wrongNow(page, markup, pixels);
}

fn wrongNow(page: helpers.Page, markup: []const u8, pixels: []const Pixel) !usize {
    var wrong: usize = 0;
    const area: platform.Rect = .{ .width = width, .height = height };
    var picture = (try html.page_picture.of(try documentOf(page), area, testing.allocator)) orelse return error.NoPicture;
    defer picture.deinit();
    const seen = try html.page_picture.pixels(&picture, area, 1, .white, testing.allocator);
    defer testing.allocator.free(seen);
    for (pixels) |pixel| {
        const x, const y, const color = pixel;
        const at = seen[(y * width + x) * 4 ..][0..4];
        const found = @as(u24, at[0]) << 16 | @as(u24, at[1]) << 8 | at[2];
        if (found == color and at[3] == 255) continue;
        wrong += 1;
        std.debug.print("{s}\n  {d}, {d}: {x:0>6}, and not {x:0>6}\n", .{ markup, x, y, found, color });
    }
    return wrong;
}

fn everyPage() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    var wrong: usize = 0;
    for (pages) |row| wrong += try wrongPixels(page, row[0], "", row[1]);
    for (more_pages) |row| wrong += try wrongPixels(page, row[0], row[1], row[2]);
    try testing.expectEqual(0, wrong);
}

test "a page's picture has what is seen of each box, where it is and in its order" {
    try helpers.onFreshThread(everyPage);
}

fn writtenTwice() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    // The list is written once more when the highlight has asked how large the container is.
    const markup = "<style>#around { container-type: inline-size; width: 200px } p { margin: 0; font: 40px/40px monospace } ::highlight(own) { background: #00ff00; text-decoration-thickness: 1cqw }</style>" ++
        "<img style='display: block; width: 40px; height: 40px' src='data:image/bmp;base64,Qk1OAAAAAAAAADYAAAAoAAAABAAAAAIAAAABABgAAAAAABgAAAATCwAAEwsAAAAAAAAAAAAAAIAAAIAAAIAAAIAAAIAAAIAAAIAAAIAA'><div id=around><p>&nbsp;&nbsp;&nbsp;&nbsp;</p></div>";
    const script = "const text = document.querySelector('p').firstChild; CSS.highlights.set('own', new Highlight(new StaticRange({ startContainer: text, startOffset: 1, endContainer: text, endOffset: 3 })))";
    const page = try helpers.Page.open();
    defer page.close();
    try testing.expectEqual(0, try wrongPixels(page, markup, script, &.{ .{ 20, 20, 0x008000 }, .{ 10, 60, 0xFFFFFF }, .{ 36, 60, 0x00FF00 } }));
}

test "a picture that is written anew, for a highlight that asks how large a container is, has its images" {
    try helpers.onFreshThread(writtenTwice);
}

fn letters() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = '<p style=\"margin: 0; font: 40px/50px sans-serif\">ii</p>'");
    try page.settle();
    const area: platform.Rect = .{ .width = width, .height = height };
    var picture = (try html.page_picture.of(try documentOf(page), area, testing.allocator)) orelse return error.NoPicture;
    defer picture.deinit();
    // The letters are there as letters, with their text, and not as shapes: what a PDF needs.
    const list = &picture.list.list;
    try testing.expectEqual(1, list.tables.glyphs.len);
    try testing.expectEqualStrings("ii", list.textOf(list.tables.glyphs[0].text));
    const seen = try html.page_picture.pixels(&picture, area, 1, .white, testing.allocator);
    defer testing.allocator.free(seen);
    // Two stems with nothing between them.
    var changes: usize = 0;
    for (1..width) |x| {
        const row = 35 * width;
        if ((seen[(row + x) * 4] < 128) != (seen[(row + x - 1) * 4] < 128)) changes += 1;
    }
    try testing.expectEqual(4, changes);
}

test "a page's picture has its text as letters of a font" {
    try helpers.onFreshThread(letters);
}

fn letterAndMark() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    const area: platform.Rect = .{ .width = width, .height = height };
    // Two marks over one another: the first is of the letter, and the second over both.
    for ([_][2][]const u8{ .{ "e\u{301}", "\u{E9}" }, .{ "\u{399}\u{308}\u{301}", "\u{3AA}\u{301}" }, .{ "\u{110}\u{1EB9}\u{302}", "\u{110}\u{1EC7}" } }) |pair| {
        var seen: [2][]u8 = @splat(&.{});
        defer for (seen) |one| testing.allocator.free(one);
        for (&seen, pair) |*out, text| {
            const write = try std.fmt.allocPrint(testing.allocator, "document.body.innerHTML = '<p style=\"margin: 0; font: 40px/80px serif\">{s}</p>'", .{text});
            defer testing.allocator.free(write);
            try page.run(write);
            try page.settle();
            var picture = (try html.page_picture.of(try documentOf(page), area, testing.allocator)) orelse return error.NoPicture;
            defer picture.deinit();
            out.* = try html.page_picture.pixels(&picture, area, 1, .white, testing.allocator);
        }
        try testing.expect(!std.mem.allEqual(u8, seen[0], 0xFF));
        try testing.expectEqualSlices(u8, seen[1], seen[0]);
    }
}

test "a letter that is written with its mark behind it looks as the one letter that is both" {
    try helpers.onFreshThread(letterAndMark);
}

fn broughtFonts() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    if (comptime platform.capabilities.font_decoding == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    const allocator = testing.allocator;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/platform/fixtures/fonts/inter-headline.ttf", allocator, .limited(1 << 20));
    defer allocator.free(bytes);
    const encoder = std.base64.standard.Encoder;
    const text = try allocator.alloc(u8, encoder.calcSize(bytes.len));
    defer allocator.free(text);
    const area: platform.Rect = .{ .width = width, .height = height };
    var seen: [3][]u8 = @splat(&.{});
    defer for (seen) |one| allocator.free(one);
    // With no font, with one that is none, and with its own.
    for (&seen, [_][]const u8{ "", "AAAA", encoder.encode(text, bytes) }) |*out, font| {
        const write = try std.fmt.allocPrint(allocator,
            \\document.documentElement.innerHTML = '<head></head><body style="margin: 0"></body>'; globalThis.drawing = new Image; document.body.append(drawing);
            \\drawing.src = 'data:image/svg+xml,' + encodeURIComponent(`<svg xmlns="http://www.w3.org/2000/svg" width="200" height="100"><style>@font-face {{ font-family: own; src: url(nowhere.woff), url(data:font/ttf;base64,{s}) }}</style><text y="60" font-size="40" font-family="own, monospace">three</text></svg>`);
        , .{font});
        defer allocator.free(write);
        try page.run(write);
        try page.settle();
        var picture = (try html.page_picture.of(try documentOf(page), area, allocator)) orelse return error.NoPicture;
        defer picture.deinit();
        out.* = try html.page_picture.pixels(&picture, area, 1, .white, allocator);
    }
    // (There is a text at all.)
    try testing.expect(!std.mem.allEqual(u8, seen[0], 0xFF));
    try testing.expectEqualSlices(u8, seen[0], seen[1]);
    try testing.expect(!std.mem.eql(u8, seen[0], seen[2]));
}

test "a drawing that is a file has the letters of the font that it brings with it, and asks for no other" {
    try helpers.onFreshThread(broughtFonts);
}

/// How far the two pictures are from each other where they are the furthest, in levels of 255.
fn furthest(a: []const u8, b: []const u8) u8 {
    var most: u8 = 0;
    for (a, b) |one, other| most = @max(most, @max(one, other) - @min(one, other));
    return most;
}

fn selectedByUser() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.documentElement.innerHTML = '<head></head><body style=\"margin: 0\"><div id=host></div></body>'; document.querySelector('#host').attachShadow({ mode: 'open' }).innerHTML = '<style>p { margin: 0; font: 20px/20px monospace } ::selection { background: #0000ff }</style><p>\\u{A0}\\u{A0}\\u{A0}\\u{A0}</p>'");
    try page.settle();
    const document = try documentOf(page);
    const host = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned("host"))).?;
    const paragraph = (try interfaces.Node.get_lastChild((try interfaces.Element.get_shadowRoot(host)).?)).?;
    const text = (try interfaces.Node.get_firstChild(paragraph)).?;
    try dom.selection.setEnds((try interfaces.Document.call_getSelection(document)).?, .{ .node = text, .offset = 2 }, .{ .node = text, .offset = 4 });
    try testing.expectEqual(0, try wrongNow(page, "in a shadow tree", &.{ .{ 6, 10, 0xFFFFFF }, .{ 30, 10, 0x0000FF } }));
}

test "what a user selects in a shadow tree is seen, which a page's script is told the host of" {
    try helpers.onFreshThread(selectedByUser);
}

/// A font of one letter, "A", which is all of its square in colour 0 of two palettes: red in the one for a light ground, and blue in the one for a dark ground.
const two_palettes = "AAEAAAAMAIAAAwBAQ09MUgADACUAAAJ8AAAAGENQQUz/BAFFAAAClAAAACxPUy8yRSFFxQAAAUgAAABgY21hcAAMAJQAAAGwAAAANGdseWYJUAlNAAAB7AAAADRoZWFkYv9DOAAAAMwAAAA2aGhlYQcKAyIAAAEEAAAAJGhtdHgD6AAAAAABqAAAAAhsb2NhAA0AGgAAAeQAAAAIbWF4cAAFAAYAAAEoAAAAIG5hbWUAuXzIAAACIAAAADxwb3N0AAMAAAAAAlwAAAAgAAEAAAABAACmbt/jXw889QADA+gAAAAAAAAAAAAAAAAAAAAAAAD/OAPoAyAAAAADAAIAAAAAAAAAAQAAAyD/OAAAA+gAAAAAA+gAAQAAAAAAAAAAAAAAAAAAAAEAAQAAAAMABAABAAAAAAACAAAAAAAAAAAAAAAAAAAAAAADA+gBkAAFAAQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAA/Pz8/AAAAQQBBAyD/OAAAAyAAyAAAAAAAAAAAAAAAAAAAACAAAAPoAAAAAAAAAAAAAgAAAAMAAAAUAAMAAQAAABQABAAgAAAABAAEAAEAAABB//8AAABB////wAABAAAAAAAAAAAADQAaAAEAAP84A+gDIAADAAAVESERA+jIA+j8GAAAAQAA/zgD6AMgAAMAABURIRED6MgD6PwYAAAAAAQANgABAAAAAAABAAEAAAABAAAAAAACAAEAAQADAAEECQABAAIAAgADAAEECQACAAIABHRSAHQAUgADAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAQAAAA4AAAAUAAEAAQAAAAEAAgAAAAEAAQACAAIAAAAcAAAAAQAAACQAAAAAAAAAAAAA////AAD/AAAAAQAAAAI=";

fn mixedPalettes() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    const allocator = testing.allocator;
    const rows = [_]struct { []const u8, u24 }{
        .{ "normal", 0xFF0000 },
        .{ "dark", 0x0000FF },
        .{ "palette-mix(in srgb, normal, dark)", 0x800080 },
        .{ "palette-mix(in srgb, normal 25%, dark 75%)", 0x4000BF },
        .{ "palette-mix(in hsl, light, dark)", 0xFF00FF },
        // One of the page's own, one within another, and one that no rule makes, which is as `normal`.
        .{ "palette-mix(in srgb, --own, dark 20%)", 0x00CC33 },
        .{ "palette-mix(in srgb, palette-mix(in srgb, normal, dark), --own)", 0x408040 },
        .{ "palette-mix(in srgb, --none, dark)", 0x800080 },
        // What is less than all of it is seen through (CSS Color 5 3.2).
        .{ "palette-mix(in srgb, normal 20%, dark 20%)", 0xCC99CC },
        // Numbers that have to be worked out (GitHub #2087): a colour's, and a palette's.
        .{ "--of-a-colour", 0x00FF00 },
        .{ "--of-a-palette", 0x0000FF },
    };
    var markup: std.Io.Writer.Allocating = .init(allocator);
    defer markup.deinit();
    for (rows) |row| try markup.writer.print("<p style=\"font-palette: {s}\">A</p>", .{row[0]});
    const write = try std.fmt.allocPrint(allocator, "document.documentElement.innerHTML = `<head></head><body style=\"margin: 0\"><style>@font-face {{ font-family: own; src: url(data:font/ttf;base64,{s}) }} @font-palette-values --of-a-colour {{ font-family: own; override-colors: calc(sign(100em - 1px) - 1) #00FF00 }} @font-palette-values --of-a-palette {{ font-family: own; base-palette: calc(sign(100em - 1px)) }} @font-palette-values --own {{ font-family: own; override-colors: 0 #00ff00 }} p {{ margin: 0; font: 15px/15px own }}</style>{s}</body>`; document.fonts.load('15px own')", .{ two_palettes, markup.written() });
    defer allocator.free(write);
    try page.run(write);
    try page.settle();
    const area: platform.Rect = .{ .width = width, .height = 15 * rows.len };
    var picture = (try html.page_picture.of(try documentOf(page), area, allocator)) orelse return error.NoPicture;
    defer picture.deinit();
    const seen = try html.page_picture.pixels(&picture, area, 1, .white, allocator);
    defer allocator.free(seen);
    var wrong: usize = 0;
    for (rows, 0..) |row, i| {
        const at = seen[((15 * i + 7) * width + 7) * 4 ..][0..4];
        const asked = [3]u8{ @intCast(row[1] >> 16), @truncate(row[1] >> 8), @truncate(row[1]) };
        if (furthest(at[0..3], &asked) <= 1) continue;
        wrong += 1;
        std.debug.print("{s}: {x}, and not {x}\n", .{ row[0], at[0..3], &asked });
    }
    try testing.expectEqual(0, wrong);
}

test "a letter in colours has those of several palettes that are mixed (CSS Fonts 4 9.1, palette-mix())" {
    try helpers.onFreshThread(mixedPalettes);
}

fn joinedLetters() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    if (comptime platform.capabilities.font_decoding == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    const allocator = testing.allocator;
    const bytes = std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/wpt/fonts/noto/NotoNaskhArabic-regular.woff2", allocator, .limited(1 << 20)) catch return error.SkipZigTest;
    defer allocator.free(bytes);
    const encoder = std.base64.standard.Encoder;
    const text = try allocator.alloc(u8, encoder.calcSize(bytes.len));
    defer allocator.free(text);
    const load = try std.fmt.allocPrint(allocator, "globalThis.said = 'not loaded'; new FontFace('own', 'url(data:font/woff2;base64,{s})').load().then((font) => {{ document.fonts.add(font); said = 'loaded'; }}, (e) => {{ said = String(e); }})", .{encoder.encode(text, bytes)});
    defer allocator.free(load);
    try page.run(load);
    try page.settle();
    const said = try page.evaluate("said");
    defer allocator.free(said);
    try testing.expectEqualStrings("loaded", said);
    const word: Word = try .of(page, "\u{62A}\u{641}\u{627}\u{62D}\u{629}");
    defer word.deinit();
    try testing.expect(!std.mem.allEqual(u8, word.seen, 0xFF));
    // The same in elements, one over the edges of which a lam and an alef are one letter, and one whose letters say by joiners that they are joined.
    for ([_][2][]const u8{
        .{ "\u{62A}\u{641}\u{627}\u{62D}\u{629}", "<b>\u{62A}</b><b>\u{641}</b><i><b>\u{627}</b></i><b>\u{62D}</b>\u{629}" },
        .{ "\u{639}\u{644}\u{627}\u{639}", "\u{639}<b>\u{644}</b>\u{627}\u{639}" },
        // (Two marks on one letter, written the one way and the other.)
        .{ "\u{628}\u{654}\u{670}", "\u{628}\u{670}\u{654}" },
        .{ "\u{639}\u{639}\u{639}", "\u{639}\u{200D}<b>\u{200D}\u{639}\u{200D}</b>\u{200D}\u{639}" },
    }) |row| {
        const whole: Word = try .of(page, row[0]);
        defer whole.deinit();
        const parted: Word = try .of(page, row[1]);
        defer parted.deinit();
        errdefer std.debug.print("{s}: {s} wide and {s}, {d} levels apart\n", .{ row[1], whole.wide, parted.wide, furthest(whole.seen, parted.seen) });
        // (Each element starts at a 64th of a pixel.)
        try testing.expect(@abs(try std.fmt.parseFloat(f64, whole.wide) - try std.fmt.parseFloat(f64, parted.wide)) < 0.05);
        // (And a letter is painted at a quarter of one: 64 levels of grey at an edge that goes up, where a letter of another form is all of 255.)
        try testing.expect(furthest(whole.seen, parted.seen) <= 80);
    }
    // One that has a margin is not joined over it.
    const other: Word = try .of(page, "<b>\u{62A}</b><b style=\"margin-left: 1px\">\u{641}</b>\u{627}\u{62D}\u{629}");
    defer other.deinit();
    try testing.expect(furthest(word.seen, other.seen) > 100);
}

/// A word in the font `own` of the page: its picture, and how wide it is.
const Word = struct {
    seen: []u8,
    wide: []const u8,

    fn of(page: helpers.Page, word: []const u8) !Word {
        const allocator = testing.allocator;
        const write = try std.fmt.allocPrint(allocator, "document.documentElement.innerHTML = `<head><style>b, i {{ font: inherit }}</style></head><body style=\"margin: 0\"><p style=\"margin: 0; font: 50px/80px own; direction: rtl; float: left\">{s}</p></body>`", .{word});
        defer allocator.free(write);
        try page.run(write);
        try page.settle();
        const wide = try page.evaluate("document.querySelector('p').getBoundingClientRect().width.toFixed(2)");
        errdefer allocator.free(wide);
        const area: platform.Rect = .{ .width = width, .height = height };
        var picture = (try html.page_picture.of(try documentOf(page), area, allocator)) orelse return error.NoPicture;
        defer picture.deinit();
        return .{ .seen = try html.page_picture.pixels(&picture, area, 1, .white, allocator), .wide = wide };
    }

    fn deinit(self: Word) void {
        testing.allocator.free(self.seen);
        testing.allocator.free(self.wide);
    }
};

test "letters that are joined are so through the elements that they are in, as wide and as they look (CSS Text 3 7.3)" {
    try helpers.onFreshThread(joinedLetters);
}
