//! Where a box clips what overflows it: at its overflow clip edge, which `overflow-clip-margin` moves (CSS Overflow 3 3.2; GitHub
//! #898), with `overflow: clip` and with paint containment (CSS Contain 2 3.4; GitHub #958). What it lets out counts in the scroll
//! size of the container around it, and is hit. The values are those of Chrome 159 and Firefox 161; Safari 27.3 has no such margin.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

/// container(inner, at): a scroll container of 400 by 300 with `inner` in a box at that place in it.
/// past(inner): by how much `inner` at 395,295 makes the container's scroll size larger than the container.
/// hits(style, child): how far right, down, left and up of the corner of a 10 by 10 box of `style`, on the lines 9 px into it, the box
/// or its child of 100 by 100 is hit. (The margins of the child stay in the box.)
const script =
    \\document.body.style.margin = 0;
    \\globalThis.container = (inner, at) => {
    \\  const c = document.createElement('div');
    \\  c.style = 'position:absolute;left:0;top:0;width:400px;height:300px;overflow:auto;scrollbar-width:none;font:10px/10px monospace';
    \\  c.innerHTML = '<style>p,table{margin:0;border-spacing:0}td{padding:0}</style><div style="position:absolute;width:max-content;' + at + '">' + inner + '</div>';
    \\  document.body.append(c);
    \\  return c;
    \\};
    \\globalThis.past = inner => {
    \\  const c = container(inner, 'left:395px;top:295px'), size = (c.scrollWidth - 400) + 'x' + (c.scrollHeight - 300);
    \\  c.remove();
    \\  return size;
    \\};
    \\globalThis.box = (style, child = '') => '<div id=b style="display:flow-root;width:10px;height:10px;' + style + '"><p id=k style="width:100px;height:100px;' + child + '"></p></div>';
    \\globalThis.hits = (style, child) => {
    \\  const c = container(box(style, child), 'left:200px;top:150px'), r = c.querySelector('#b').getBoundingClientRect();
    \\  const at = (x, y) => ['b', 'k'].includes(document.elementFromPoint(r.x + x, r.y + y)?.id);
    \\  const far = step => { let n = 0; for (let i = 1; i <= 110; i++) if (step(i)) n = i; return n; };
    \\  const said = [far(i => at(i - 1, 9)), far(i => at(9, i - 1)), far(i => at(-i, 9)), far(i => at(9, -i))].join();
    \\  c.remove();
    \\  return said;
    \\};
;

const Case = struct { []const u8, []const u8 };

/// Each line of `source`'s array against `expected`, so that one failure shows them all.
fn expectLines(source: []const u8, comptime cases: []const Case) !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    const all = comptime blk: {
        var text: []const u8 = "";
        for (cases) |case| text = text ++ case[0] ++ ": " ++ case[1] ++ "\n";
        break :blk text;
    };
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(testing.allocator);
    try list.appendSlice(testing.allocator, "[");
    inline for (cases) |case| try list.appendSlice(testing.allocator, "`" ++ case[0] ++ "`,");
    try list.print(testing.allocator, "].map({s}).join('')", .{source});
    const got = try page.evaluate(list.items);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(all, got);
}

const framed = "padding:5px;border:3px solid;overflow:clip;";
const around = "margin:-50px 0 0 -50px";

fn sizesAreToTheClipEdge() !void {
    try expectLines("s => s + ': ' + past(box(s)) + '\\n'", &.{
        .{ "", "95x95" },
        .{ "overflow:clip", "5x5" },
        .{ "overflow:clip;overflow-clip-margin:20px", "25x25" },
        .{ "overflow:clip;overflow-clip-margin:1.5px", "7x7" },
        .{ "overflow:clip;overflow-clip-margin:500px", "95x95" },
        .{ "font-size:10px;overflow:clip;overflow-clip-margin:calc(1em + 10px)", "25x25" },
        .{ framed, "21x21" },
        .{ framed ++ "overflow-clip-margin:20px", "38x38" },
        .{ framed ++ "overflow-clip-margin:padding-box 20px", "38x38" },
        .{ framed ++ "overflow-clip-margin:content-box 20px", "33x33" },
        .{ framed ++ "overflow-clip-margin:20px border-box", "41x41" },
        .{ framed ++ "overflow-clip-margin:content-box", "21x21" },
        // One axis clips. (Chrome and Safari give it no margin then.)
        .{ "overflow-x:clip;overflow-clip-margin:20px", "25x95" },
        .{ "overflow-y:clip;overflow-clip-margin:20px", "95x25" },
        // A scroll container's edge is its padding box's.
        .{ "overflow:hidden;overflow-clip-margin:20px", "5x5" },
        .{ "overflow-x:clip;overflow-y:hidden;overflow-clip-margin:20px", "5x5" },
        // A box with no size has a clip edge around it.
        .{ "width:0;height:0;overflow:clip", "0x0" },
        .{ "width:0;height:0;overflow:clip;overflow-clip-margin:20px", "15x15" },
        .{ "width:0;overflow:clip;overflow-clip-margin:20px", "15x25" },
    });
}

test "what a box with overflow: clip lets out is to its overflow clip edge, at an edge of the box and a margin from it" {
    try helpers.onFreshThread(sizesAreToTheClipEdge);
}

fn hitsAreToTheClipEdge() !void {
    try expectLines("s => s + ': ' + hits(...s.split('|')) + '\\n'", &.{
        .{ "|", "100,100,0,0" },
        .{ "overflow:clip|", "10,10,0,0" },
        .{ "overflow:clip;overflow-clip-margin:20px|", "30,30,0,0" },
        .{ "overflow:clip;overflow-clip-margin:20px|" ++ around, "30,30,20,20" },
        .{ framed ++ "overflow-clip-margin:20px|", "43,43,0,0" },
        .{ framed ++ "overflow-clip-margin:content-box 20px|", "38,38,0,0" },
        .{ framed ++ "overflow-clip-margin:border-box 20px|" ++ around, "46,46,20,20" },
        .{ "overflow-x:clip;overflow-clip-margin:20px|" ++ around, "30,50,20,50" },
        .{ "overflow:hidden;overflow-clip-margin:20px|" ++ around, "10,10,0,0" },
        .{ "contain:paint|" ++ around, "10,10,0,0" },
        .{ "contain:paint;overflow-clip-margin:20px|" ++ around, "30,30,20,20" },
        .{ "content-visibility:auto|" ++ around, "10,10,0,0" },
    });
}

test "a point past a box's overflow clip edge does not hit what is in the box, one inside it does" {
    try helpers.onFreshThread(hitsAreToTheClipEdge);
}

fn paintContainmentClips() !void {
    const small = "<p style=\"width:100px;height:5px\"></p>";
    const table = "<table style=\"width:10px;height:10px;table-layout:fixed;";
    try expectLines("s => s + ': ' + past(s) + '\\n'", &.{
        .{ "<div style=\"width:10px;height:10px;contain:paint\"><p style=\"width:100px;height:100px\"></p></div>", "5x5" },
        .{ "<div style=\"width:10px;height:10px;contain:content\"><p style=\"width:100px;height:100px\"></p></div>", "5x5" },
        .{ "<div style=\"width:10px;height:10px;contain:strict\"><p style=\"width:100px;height:100px\"></p></div>", "5x5" },
        .{ "<div style=\"width:10px;height:10px;contain:paint;overflow-clip-margin:20px\"><p style=\"width:100px;height:100px\"></p></div>", "25x25" },
        .{ "<div style=\"width:10px;height:10px;contain:paint;overflow-x:clip;overflow-clip-margin:20px\"><p style=\"width:100px;height:100px\"></p></div>", "25x25" },
        .{ "<div style=\"width:10px;height:10px;content-visibility:auto\"><p style=\"width:100px;height:100px\"></p></div>", "5x5" },
        .{ "<div style=\"width:10px;height:10px;contain:style size\"><p style=\"width:100px;height:100px\"></p></div>", "95x95" },
        .{ "<div style=\"width:10px;height:10px;display:flex;contain:paint\"><p style=\"flex:none;width:100px;height:100px\"></p></div>", "5x5" },
        .{ "<div style=\"width:10px;height:10px;display:inline-block;vertical-align:top;contain:paint\"><p style=\"width:100px;height:100px\"></p></div>", "5x5" },
        .{ table ++ "contain:paint\"><td>" ++ small ++ "</table>", "5x5" },
        .{ table ++ "\"><td style=\"contain:paint\">" ++ small ++ "</table>", "5x5" },
        // It has no effect on a row, nor on an inline box.
        .{ table ++ "\"><tr style=\"contain:paint\"><td>" ++ small ++ "</table>", "95x5" },
        .{ "<div style=\"width:10px;height:10px\"><span style=\"contain:paint\"><b style=\"display:inline-block;vertical-align:top;width:100px;height:100px\"></b></span></div>", "95x95" },
    });
}

test "a box with paint containment clips what overflows it as overflow: clip does, and a box it has no effect on lets it out" {
    try helpers.onFreshThread(paintContainmentClips);
}

fn rootAndLeftward() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const got = try page.evaluate(
        \\const log = [];
        \\const big = '<style>*{margin:0}</style><div style="width:500px;height:400px"></div>';
        \\for (const start of ['<body>', '<html style="contain:paint">', '<html style="contain:paint;width:50px;height:50px">', '<body style="contain:paint">', '<body style="contain:paint;width:50px;height:50px">']) {
        \\  const f = document.createElement('iframe');
        \\  f.style = 'width:200px;height:150px;border:0';
        \\  document.body.append(f);
        \\  const d = f.contentDocument, w = f.contentWindow;
        \\  d.open(); d.write('<!doctype html>' + start + big); d.close();
        \\  w.scrollTo(1000, 1000);
        \\  log.push(start + ' ' + d.documentElement.scrollWidth + 'x' + d.documentElement.scrollHeight + ' at ' + w.scrollX + ',' + w.scrollY);
        \\}
        \\const c = document.createElement('div');
        \\c.dir = 'rtl';
        \\c.style = 'position:absolute;width:400px;height:300px;overflow:auto;scrollbar-width:none';
        \\document.body.append(c);
        \\for (const [left, style] of [[5, 'overflow:clip'], [5, 'overflow:clip;overflow-clip-margin:20px'], [-5, 'overflow:clip;overflow-clip-margin:20px'], [-5, 'contain:paint'], [-5, '']]) {
        \\  c.innerHTML = '<div style="position:absolute;left:' + left + 'px;top:0;width:10px;height:10px;' + style + '"><p style="margin:0;width:100px;height:100px"></p></div>';
        \\  log.push('rtl ' + left + ' ' + style + ' ' + c.scrollWidth);
        \\}
        \\log.join('\n')
    );
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(
        \\<body> 500x400 at 300,250
        \\<html style="contain:paint"> 200x400 at 0,250
        \\<html style="contain:paint;width:50px;height:50px"> 200x150 at 0,0
        \\<body style="contain:paint"> 200x400 at 0,250
        \\<body style="contain:paint;width:50px;height:50px"> 200x150 at 0,0
        \\rtl 5 overflow:clip 400
        \\rtl 5 overflow:clip;overflow-clip-margin:20px 415
        \\rtl -5 overflow:clip;overflow-clip-margin:20px 425
        \\rtl -5 contain:paint 405
        \\rtl -5  495
    , got);
}

test "the root's and the body's paint containment clip at their own boxes, and a box clips to the left of a right-to-left container" {
    try helpers.onFreshThread(rootAndLeftward);
}
