//! What is around a box's contents (GitHub #1155, #1156, #1157): where the margins that end them go if `min-height` or `max-height` says
//! how high the box is; how high a list item with nothing on a line is; and where the empty pieces of a link around a block are. The boxes
//! are those of Chrome 159, which Firefox 161 and Safari 27.3 agree with but where a table says.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// say(html): how high a formatting context of 320 px with `html` in it is, and the boxes of each element in it, from its corner. An X is a
/// letter of 10 by 10 px on a line of 20. changed(): the first of the contexts so far, each alone in the page, where a change of one
/// element's style, which is read, gives other boxes than a new context with it has.
const script =
    \\document.body.innerHTML = '<style>body{margin:0;font:10px/20px Ahem}.c{display:flow-root;position:relative;width:320px}</style>';
    \\globalThis.contexts = []; globalThis.of = v => Math.round(v * 100) / 100;
    \\globalThis.boxes = context => { const o = context.getBoundingClientRect(); return ['high ' + of(o.height), ...[...context.querySelectorAll('*')].map(e => [...e.getClientRects()].map(r => [of(r.x - o.x), of(r.y - o.y), of(r.width), of(r.height)].join()).join(' + '))].join(' | '); };
    \\globalThis.say = html => { const context = document.createElement('div'); context.className = 'c'; context.innerHTML = html; document.body.append(context); contexts.push(context); return boxes(context); };
    \\globalThis.changes = [['minHeight', '15px'], ['minHeight', '60px'], ['maxHeight', '10px'], ['marginBottom', '25px'], ['marginTop', '-5px'], ['display', 'none'], ['display', 'list-item'], ['display', 'block'], ['listStyleType', 'none'], ['listStyleType', 'square'], ['listStylePosition', 'inside'], ['paddingBottom', '3px'], ['textIndent', '15px'], ['lineHeight', '30px']];
    \\globalThis.changed = (turn) => { for (const context of contexts) context.remove(); for (const context of contexts) { document.body.append(context); const first = boxes(context); for (const element of context.querySelectorAll('*')) for (const [name, value] of changes) { if (turn++ % 3) continue; const was = element.style[name]; element.style[name] = value; const now = boxes(context), other = context.cloneNode(true); document.body.append(other); const fresh = boxes(other); other.remove(); element.style[name] = was; const again = boxes(context); if (now !== fresh) return `${context.innerHTML}, ${element.localName} with ${name} ${value}: ${now}, new ${fresh}`; if (again !== first) return `${context.innerHTML}, ${element.localName} with ${name} ${value} and back: ${again}, was ${first}`; } context.remove(); } return 'the same'; };
;

const Case = struct { []const u8, []const u8 };

const ends = [_]Case{
    // Safari 27.3 has the last margin below a box that `max-height` cuts, one of `contain: size` and one with an
    // aspect ratio too.
    .{ "<div style=\"min-height:15px\"><div style=\"margin-bottom:10px\">X</div></div>", "high 30 | 0,0,320,20 | 0,0,320,20" },
    .{ "<div style=\"min-height:15px\">X<ul></ul></div>", "high 30 | 0,0,320,20 | 0,30,320,0" },
    .{ "<div style=\"min-height:15px\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 50 | 0,0,320,20 | 0,0,320,20" },
    .{ "<div style=\"min-height:50px\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 70 | 0,0,320,50 | 0,0,320,20" },
    .{ "<div style=\"min-height:25px\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 45 | 0,0,320,25 | 0,0,320,20" },
    .{ "<div style=\"min-height:20px\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 50 | 0,0,320,20 | 0,0,320,20" },
    .{ "<div style=\"min-height:15px;margin-bottom:5px\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 50 | 0,0,320,20 | 0,0,320,20" },
    .{ "<div style=\"min-height:50px;margin-bottom:5px\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 75 | 0,0,320,50 | 0,0,320,20" },
    .{ "<div style=\"min-height:15px\"><div style=\"margin-bottom:-10px\">X</div></div>X", "high 30 | 0,0,320,20 | 0,0,320,20" },
    .{ "<div style=\"min-height:50px\"><div style=\"margin-bottom:-10px\">X</div></div>X", "high 70 | 0,0,320,50 | 0,0,320,20" },
    .{ "<div style=\"max-height:15px\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 35 | 0,0,320,15 | 0,0,320,20" },
    .{ "<div style=\"max-height:50px\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 50 | 0,0,320,20 | 0,0,320,20" },
    .{ "<div style=\"min-height:15px\"><div style=\"margin-bottom:10px\"><div style=\"margin-bottom:20px\">X</div></div></div>X", "high 60 | 0,0,320,20 | 0,0,320,20 | 0,0,320,20" },
    .{ "<div style=\"min-height:15px\"><div style=\"margin-top:10px\"></div></div>X", "high 45 | 0,10,320,15 | 0,10,320,0" },
    .{ "<div style=\"min-height:0\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 50 | 0,0,320,20 | 0,0,320,20" },
    .{ "<div style=\"min-height:10%\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 50 | 0,0,320,20 | 0,0,320,20" },
    .{ "<div style=\"min-height:15px\"><div style=\"margin:10px 0\"></div></div>X", "high 45 | 0,10,320,15 | 0,10,320,0" },
    .{ "<div style=\"min-height:15px;border:1px solid\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 52 | 0,0,320,32 | 1,1,318,20" },
    .{ "<div style=\"min-height:50px;border:1px solid\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 72 | 0,0,320,52 | 1,1,318,20" },
    .{ "<div style=\"min-height:15px;padding-bottom:5px\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 55 | 0,0,320,35 | 0,0,320,20" },
    .{ "<div style=\"min-height:15px;padding-top:5px\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 55 | 0,0,320,25 | 0,5,320,20" },
    .{ "<div style=\"min-height:50px;padding-top:5px\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 75 | 0,0,320,55 | 0,5,320,20" },
    .{ "<div style=\"min-height:15px;display:flow-root\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 50 | 0,0,320,30 | 0,0,320,20" },
    .{ "<div style=\"min-height:25px;display:flow-root\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 50 | 0,0,320,30 | 0,0,320,20" },
    .{ "<div style=\"min-height:15px\"><div style=\"min-height:15px\"><div style=\"margin-bottom:10px\">X</div></div></div>X", "high 50 | 0,0,320,20 | 0,0,320,20 | 0,0,320,20" },
    .{ "<div style=\"min-height:15px\"><div style=\"min-height:50px\"><div style=\"margin-bottom:10px\">X</div></div></div>X", "high 70 | 0,0,320,50 | 0,0,320,50 | 0,0,320,20" },
    .{ "<div style=\"min-height:50px\"><div style=\"min-height:15px\"><div style=\"margin-bottom:10px\">X</div></div></div>X", "high 70 | 0,0,320,50 | 0,0,320,20 | 0,0,320,20" },
    .{ "<div style=\"min-height:15px\"><div style=\"min-height:50px;margin-bottom:5px\"><div style=\"margin-bottom:10px\">X</div></div></div>X", "high 75 | 0,0,320,50 | 0,0,320,50 | 0,0,320,20" },
    .{ "<div style=\"min-height:15px;margin-bottom:20px\"><div style=\"margin-bottom:10px\">X</div></div><div style=\"margin-top:12px\">X</div>", "high 60 | 0,0,320,20 | 0,0,320,20 | 0,40,320,20" },
    .{ "<div style=\"min-height:50px;margin-bottom:20px\"><div style=\"margin-bottom:30px\">X</div></div><div style=\"margin-top:12px\">X</div>", "high 90 | 0,0,320,50 | 0,0,320,20 | 0,70,320,20" },
    .{ "<div style=\"min-height:15px\"><div style=\"margin-bottom:10px\">X</div><div style=\"margin:4px 0\"></div></div>X", "high 50 | 0,0,320,20 | 0,0,320,20 | 0,30,320,0" },
    .{ "<div style=\"min-height:30px\"><div style=\"margin-bottom:10px\">X</div><div style=\"margin:4px 0\"></div></div>X", "high 50 | 0,0,320,30 | 0,0,320,20 | 0,30,320,0" },
    .{ "<div style=\"min-height:15px;margin:3px 0\"><div style=\"margin:10px 0\"></div></div>X", "high 48 | 0,10,320,15 | 0,10,320,0" },
    .{ "<div style=\"min-height:15px\">X<div style=\"float:left;height:50px;width:5px\"></div></div>X", "high 50 | 0,0,320,20 | 0,0,5,50" },
    .{ "<div style=\"min-height:15px;box-sizing:border-box\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 50 | 0,0,320,20 | 0,0,320,20" },
    .{ "<div style=\"max-height:50px;min-height:15px\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 50 | 0,0,320,20 | 0,0,320,20" },
    .{ "<div style=\"height:20px;min-height:15px\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 40 | 0,0,320,20 | 0,0,320,20" },
    .{ "<div style=\"min-height:15px\"><div style=\"margin-bottom:10px;float:left\">X</div></div>X", "high 35 | 0,0,320,15 | 0,0,10,20" },
    .{ "<div style=\"min-height:20px\"><p style=\"margin:10px 0\">X</p><p style=\"margin:10px 0\">X</p></div>X", "high 90 | 0,10,320,50 | 0,10,320,20 | 0,40,320,20" },
    .{ "<div style=\"max-height:30px\"><p style=\"margin:10px 0\">X</p><p style=\"margin:10px 0\">X</p></div>X", "high 60 | 0,10,320,30 | 0,10,320,20 | 0,40,320,20" },
    .{ "<div style=\"max-height:100px\"><p style=\"margin:10px 0\">X</p><p style=\"margin:10px 0\">X</p></div>X", "high 90 | 0,10,320,50 | 0,10,320,20 | 0,40,320,20" },
    .{ "<div style=\"min-height:15px;contain:size\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 35 | 0,0,320,15 | 0,0,320,20" },
    .{ "<div style=\"aspect-ratio:1/1;width:50px\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 70 | 0,0,50,50 | 0,0,50,20" },
    .{ "<div style=\"aspect-ratio:1/1;width:10px\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 40 | 0,0,10,20 | 0,0,10,20" },
    .{ "<div style=\"aspect-ratio:1/1;width:50px\"><div style=\"margin:10px 0\">X</div></div>X", "high 80 | 0,10,50,50 | 0,10,50,20" },
    .{ "<div style=\"max-height:0\"><div style=\"margin-bottom:10px\">X</div></div>X", "high 20 | 0,0,320,0 | 0,0,320,20" },
    .{ "<div style=\"max-height:0\"><div style=\"margin:10px 0\"></div></div>X", "high 30 | 0,10,320,0 | 0,10,320,0" },
    .{ "<div style=\"max-height:0\"></div>X", "high 20 | 0,0,320,0" },
    .{ "<div style=\"min-height:15px\"><span>X</span><div style=\"margin-bottom:10px\">X</div></div>X", "high 70 | 0,0,320,40 | 0,5,10,10 | 0,20,320,20" },
    .{ "<div style=\"min-height:15px\"><span>X<div style=\"margin-bottom:10px\">X</div></span></div>X", "high 70 | 0,0,320,40 | 0,5,10,10 + 0,20,320,20 + 0,50,0,0 | 0,20,320,20" },
    .{ "<div style=\"min-height:80px\"><span>X<div style=\"margin-bottom:10px\">X</div></span></div>X", "high 100 | 0,0,320,80 | 0,5,10,10 + 0,20,320,20 + 0,50,0,0 | 0,20,320,20" },
    .{ "<div style=\"min-height:50px\"><div style=\"margin-bottom:10px\"></div></div>X", "high 80 | 0,10,320,50 | 0,10,320,0" },
    .{ "<div style=\"min-height:50px;margin-top:5px\"><div style=\"margin-top:20px;margin-bottom:10px\"></div></div>X", "high 90 | 0,20,320,50 | 0,20,320,0" },
};

const items = [_]Case{
    // Firefox 161 has half a pixel more for the line of a marker of 10 px. It and Safari 27.3 give a list item that has a
    // block and nothing on a line no height for its marker, which is drawn over what comes next there. (Chrome 159 has
    // the margin above a list a second time below such an item if it is the first: not here.)
    .{ "<ul><li></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20" },
    .{ "<div style=\"display:list-item\"></div>", "high 20 | 0,0,320,20" },
    .{ "<b style=\"display:list-item\"></b>", "high 20 | 0,0,320,20" },
    .{ "<ul style=\"display:list-item\"></ul>", "high 40 | 0,10,320,20" },
    .{ "<ul><li><p style=\"margin:0\">X</p></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,10,280,20" },
    .{ "<ul style=\"list-style:none\"><li></li></ul>", "high 10 | 0,10,320,0 | 40,10,280,0" },
    .{ "<ul style=\"list-style-type:''\"><li></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20" },
    .{ "<ul><li><div></div></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,10,280,0" },
    .{ "<ul style=\"list-style-position:inside\"><li></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20" },
    .{ "<ul><li><span></span></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,15,0,10" },
    .{ "<ul><li><div style=\"height:5px\"></div></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,10,280,5" },
    .{ "<ul><li><div style=\"height:5px\"></div><div>X</div></li></ul>", "high 45 | 0,10,320,25 | 40,10,280,25 | 40,10,280,5 | 40,15,280,20" },
    .{ "<ul><li><div style=\"float:left\">X</div></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,10,10,20" },
    .{ "<ul><li><ul><li></li></ul></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,10,280,20 | 80,10,240,20" },
    .{ "<ul><li><ul><li>X</li></ul></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,10,280,20 | 80,10,240,20" },
    .{ "<ul><li style=\"height:5px\"></li></ul>", "high 25 | 0,10,320,5 | 40,10,280,5" },
    .{ "<ul><li><b style=\"display:inline-block;height:5px;width:5px\"></b></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,18,5,5" },
    .{ "<ul><li style=\"padding-top:5px\"></li></ul>", "high 45 | 0,10,320,25 | 40,10,280,25" },
    .{ "<ul><li style=\"margin-top:10px\"></li><li></li></ul>", "high 60 | 0,10,320,40 | 40,10,280,20 | 40,30,280,20" },
    .{ "<ul><li><div style=\"display:flow-root\">X</div></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,10,280,20" },
    .{ "<ul><li><div style=\"display:flow-root\"></div></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,10,280,0" },
    .{ "<ul><li><div style=\"overflow:hidden;height:5px\"></div>X</li></ul>", "high 45 | 0,10,320,25 | 40,10,280,25 | 40,10,280,5" },
    .{ "<ul><li><div style=\"display:flex\"></div></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,10,280,0" },
    .{ "<ul><li><div style=\"margin-top:10px\">X</div></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,10,280,20" },
    .{ "<ul><li><div style=\"margin-top:10px\"></div></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,10,280,0" },
    .{ "<ul><li><div style=\"margin-top:10px;height:5px\"></div></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,10,280,5" },
    .{ "<ul style=\"line-height:30px\"><li><div style=\"line-height:10px;height:12px\"></div></li></ul>", "high 50 | 0,10,320,30 | 40,10,280,30 | 40,10,280,12" },
    .{ "<ul><li style=\"font-size:20px\"></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20" },
    .{ "<ol><li></li><li>X</li></ol>", "high 60 | 0,10,320,40 | 40,10,280,20 | 40,30,280,20" },
    .{ "<ul><li>X</li><li></li><li>X</li></ul>", "high 80 | 0,10,320,60 | 40,10,280,20 | 40,30,280,20 | 40,50,280,20" },
    .{ "<ul><li><div style=\"clear:both\"></div></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,10,280,0" },
    .{ "<ul><li><div style=\"position:absolute\">X</div></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,10,10,20" },
    .{ "<div style=\"float:left;width:20px;height:50px\"></div><ul><li></li></ul>", "high 50 | 0,0,20,50 | 0,10,320,20 | 40,10,280,20" },
    .{ "<ul style=\"float:left\"><li></li></ul>", "high 40 | 0,10,40,20 | 40,10,0,20" },
    .{ "<ul><li><span></span><div style=\"float:left\">X</div></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 50,15,0,10 | 40,10,10,20" },
    .{ "<ul><li><div style=\"float:left;height:50px;width:30px\"></div></li><li></li></ul>", "high 60 | 0,10,320,40 | 40,10,280,20 | 40,10,30,50 | 40,30,280,20" },
    .{ "<ul><li><div style=\"float:left\">X</div><div></div></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,10,10,20 | 40,10,280,0" },
    .{ "<ul><li> <!-- x --> </li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20" },
    .{ "<ul><li><br></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,15,0,10" },
    .{ "<ul><li><div><br></div></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,10,280,20 | 40,15,0,10" },
    .{ "<ul><li><div> </div><div>X</div></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,10,280,0 | 40,10,280,20" },
    .{ "<ul><li><div style=\"margin:10px 0\"></div><div style=\"margin:10px 0\"></div></li></ul>X", "high 60 | 0,10,320,20 | 40,10,280,20 | 40,10,280,0 | 40,10,280,0" },
    .{ "<ul><li><div style=\"margin:10px 0\"></div></li><li><div style=\"margin:10px 0\"></div></li></ul>X", "high 90 | 0,10,320,50 | 40,10,280,20 | 40,10,280,0 | 40,40,280,20 | 40,40,280,0" },
    .{ "<ul><li style=\"margin:10px 0\"></li></ul>X", "high 60 | 0,10,320,20 | 40,10,280,20" },
    .{ "<ul><li style=\"padding-bottom:5px\"><div></div></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,10,280,0" },
    .{ "<ul><li style=\"display:flow-root list-item\"></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20" },
    .{ "<ul><li style=\"min-height:30px\"></li></ul>", "high 50 | 0,10,320,30 | 40,10,280,30" },
    .{ "<ul><li style=\"min-height:30px\"><div style=\"margin-bottom:10px\">X</div></li></ul>X", "high 70 | 0,10,320,30 | 40,10,280,30 | 40,10,280,20" },
    .{ "<ul><li style=\"max-height:10px\"></li></ul>X", "high 50 | 0,10,320,10 | 40,10,280,10" },
    .{ "<ul style=\"font-size:5px\"><li></li></ul>", "high 30 | 0,5,320,20 | 40,5,280,20" },
    .{ "<ul style=\"line-height:7px\"><li></li></ul>", "high 27 | 0,10,320,7 | 40,10,280,7" },
    .{ "<ul><li><div style=\"display:inline-block\"></div></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,23,0,0" },
    .{ "<ul><li><div style=\"display:grid\"></div></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,10,280,0" },
    .{ "<ul><li><div style=\"display:flex\">X</div></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,10,280,20" },
    .{ "<ul><li><div style=\"overflow:hidden;height:0\"></div></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,10,280,0" },
    .{ "<ul><li><img style=\"display:block;width:5px;height:5px\"></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,10,5,5" },
    .{ "<ul><li><img style=\"width:5px;height:5px\"></li></ul>", "high 40 | 0,10,320,20 | 40,10,280,20 | 40,18,5,5" },
    .{ "<b style=\"display:inline-block\"><b style=\"display:list-item\"></b></b>X", "high 20 | 0,0,0,20 | 0,0,0,20" },
    .{ "<div style=\"display:list-item;margin-left:30px\"><div style=\"display:list-item\"></div></div>", "high 20 | 30,0,290,20 | 30,0,290,20" },
    .{ "<ul><li>X</li><li><div></div></li><li>X</li></ul>", "high 80 | 0,10,320,60 | 40,10,280,20 | 40,30,280,20 | 40,30,280,0 | 40,50,280,20" },
    .{ "<ol><li><p style=\"margin:10px 0\">X</p></li><li></li></ol>", "high 70 | 0,10,320,50 | 40,10,280,20 | 40,10,280,20 | 40,40,280,20" },
    .{ "<div style=\"position:absolute;top:0\"><ul><li></li></ul></div>", "high 0 | 0,0,40,40 | 0,10,40,20 | 40,10,0,20" },
    .{ "<ul><li style=\"float:left\"></li><li style=\"float:left\">X</li></ul>", "high 30 | 0,10,320,0 | 40,10,0,20 | 40,10,10,20" },
    .{ "<ul><li style=\"display:inline-block\"></li>X</ul>", "high 40 | 0,10,320,20 | 40,23,0,0" },
    .{ "<ul><li style=\"padding:5px 0\"></li></ul>X", "high 70 | 0,10,320,30 | 40,10,280,30" },
    .{ "<ul><li style=\"padding-bottom:5px\"></li></ul>X", "high 65 | 0,10,320,25 | 40,10,280,25" },
    .{ "<ul><li style=\"border-bottom:5px solid\"></li></ul>X", "high 65 | 0,10,320,25 | 40,10,280,25" },
    .{ "<ul><li style=\"border:5px solid\"></li></ul>X", "high 70 | 0,10,320,30 | 40,10,280,30" },
    .{ "<ul><li style=\"padding:5px 0\"><div></div></li></ul>X", "high 60 | 0,10,320,20 | 40,10,280,20 | 40,15,280,0" },
    .{ "<ul><li style=\"padding:5px 0\"><div style=\"height:17px\"></div></li></ul>X", "high 67 | 0,10,320,27 | 40,10,280,27 | 40,15,280,17" },
    .{ "<ul><li style=\"padding:5px 0\"><div style=\"height:5px\"></div></li></ul>X", "high 60 | 0,10,320,20 | 40,10,280,20 | 40,15,280,5" },
    .{ "<ul><li style=\"padding-bottom:30px\"><div></div></li></ul>X", "high 70 | 0,10,320,30 | 40,10,280,30 | 40,10,280,0" },
    .{ "<ul><li style=\"margin-bottom:10px\"><div style=\"margin-bottom:15px\"></div></li></ul>X", "high 70 | 0,15,320,20 | 40,15,280,20 | 40,15,280,0" },
    .{ "<ul><li><div style=\"height:5px;margin-bottom:15px\"></div></li></ul>X", "high 65 | 0,10,320,20 | 40,10,280,20 | 40,10,280,5" },
    .{ "<ul><li><div style=\"height:5px;margin-bottom:15px\"></div></li><li>X</li></ul>X", "high 95 | 0,10,320,55 | 40,10,280,20 | 40,10,280,5 | 40,45,280,20" },
    .{ "<ul><li style=\"box-sizing:border-box;min-height:10px\"></li></ul>X", "high 60 | 0,10,320,20 | 40,10,280,20" },
    .{ "<ul><li style=\"box-sizing:border-box;min-height:22px;padding:2px 0\"></li></ul>X", "high 64 | 0,10,320,24 | 40,10,280,24" },
    .{ "<ul><li><div style=\"float:left;height:5px;width:5px\"></div><div style=\"clear:both\"></div></li></ul>X", "high 60 | 0,10,320,20 | 40,10,280,20 | 40,10,5,5 | 40,15,280,0" },
    .{ "<ul><li><img style=\"width:5px;height:50px;display:block\"></li></ul>X", "high 90 | 0,10,320,50 | 40,10,280,50 | 40,10,5,50" },
    .{ "<ul><li><i>X</i><div></div></li></ul>X", "high 60 | 0,10,320,20 | 40,10,280,20 | 40,15,10,10 | 40,30,280,0" },
    .{ "<ul><li><div></div>X</li></ul>X", "high 60 | 0,10,320,20 | 40,10,280,20 | 40,10,280,0" },
    .{ "<ul><li><div><div></div></div></li></ul>X", "high 60 | 0,10,320,20 | 40,10,280,20 | 40,10,280,0 | 40,10,280,0" },
    .{ "<ul><li><section><h3 style=\"margin:0\"></h3></section></li><li>X</li></ul>X", "high 80 | 0,10,320,40 | 40,10,280,20 | 40,10,280,0 | 40,10,280,0 | 40,30,280,20" },
    .{ "<div style=\"display:list-item;margin-left:30px;line-height:12px\"><div></div></div>X", "high 32 | 30,0,290,12 | 30,0,290,0" },
    .{ "<div style=\"display:list-item;margin-left:30px;line-height:12px\"></div>X", "high 32 | 30,0,290,12" },
    .{ "<b style=\"display:inline-block;width:20px\"><b style=\"display:list-item\"></b></b>X", "high 20 | 0,0,20,20 | 0,0,20,20" },
    .{ "<b style=\"display:inline-block;width:20px\"><b style=\"display:list-item\"><div></div></b></b>X", "high 27 | 0,0,20,20 | 0,0,20,20 | 0,0,20,0" },
};

const links = [_]Case{
    // Safari 27.3 has an empty link at the left edge, whatever the indent is.
    .{ "<span><div style=\"margin-top:10px\"></div></span>", "high 10 | 0,0,0,0 + 0,10,320,0 + 0,10,0,0 | 0,10,320,0" },
    .{ "<div style=\"float:left;text-indent:20px\"><span></span></div>", "high 0 | 0,0,20,0 | 20,0,0,0" },
    .{ "<div style=\"float:left;text-indent:20px\">X</div>", "high 20 | 0,0,30,20" },
    .{ "<div style=\"float:left;text-indent:20px\"><b style=\"padding-left:5px\"></b></div>", "high 20 | 0,0,25,20 | 20,5,5,10" },
    .{ "<div style=\"text-indent:20px\"><span></span></div>", "high 0 | 0,0,320,0 | 20,0,0,0" },
    .{ "<span>X<div style=\"margin-top:10px\">X</div>X</span>", "high 70 | 0,5,10,10 + 0,30,320,20 + 0,55,10,10 | 0,30,320,20" },
    .{ "<span>X<div style=\"margin:10px 0 5px\">X</div></span>", "high 55 | 0,5,10,10 + 0,30,320,20 + 0,55,0,0 | 0,30,320,20" },
    .{ "<span><div style=\"margin:10px 0 5px\">X</div>X</span>", "high 55 | 0,0,0,0 + 0,10,320,20 + 0,40,10,10 | 0,10,320,20" },
    .{ "<span><b><div style=\"margin-top:10px\">X</div></b></span>", "high 30 | 0,0,0,0 + 0,10,320,20 + 0,30,0,0 | 0,0,0,0 + 0,10,320,20 + 0,30,0,0 | 0,10,320,20" },
    .{ "<span><div style=\"margin-top:10px\"><div style=\"margin-top:20px\">X</div></div></span>", "high 40 | 0,0,0,0 + 0,20,320,20 + 0,40,0,0 | 0,20,320,20 | 0,20,320,20" },
    .{ "<div style=\"margin-bottom:15px\">X</div><span><div style=\"margin-top:10px\">X</div></span>", "high 55 | 0,0,320,20 | 0,35,0,0 + 0,35,320,20 + 0,55,0,0 | 0,35,320,20" },
    .{ "<div style=\"margin-bottom:5px\">X</div><span><div style=\"margin-top:10px\">X</div></span>", "high 50 | 0,0,320,20 | 0,30,0,0 + 0,30,320,20 + 0,50,0,0 | 0,30,320,20" },
    .{ "X<br><span><div style=\"margin-top:10px\">X</div></span>", "high 50 | 10,5,0,10 | 0,20,0,0 + 0,30,320,20 + 0,50,0,0 | 0,30,320,20" },
    .{ "<span style=\"padding-left:5px\"><div style=\"margin-top:10px\">X</div></span>", "high 50 | 0,5,5,10 + 0,30,320,20 + 0,50,0,0 | 0,30,320,20" },
    .{ "<span style=\"border-left:5px solid;border-right:5px solid\"><div style=\"margin-top:10px\">X</div></span>", "high 70 | 0,5,5,10 + 0,30,320,20 + 0,55,5,10 | 0,30,320,20" },
    .{ "<div><span><div style=\"margin-top:10px\">X</div></span></div>", "high 30 | 0,10,320,20 | 0,10,0,0 + 0,10,320,20 + 0,30,0,0 | 0,10,320,20" },
    .{ "<div style=\"border-top:1px solid\"><span><div style=\"margin-top:10px\">X</div></span></div>", "high 31 | 0,0,320,31 | 0,1,0,0 + 0,11,320,20 + 0,31,0,0 | 0,11,320,20" },
    .{ "<div><span><div style=\"margin-bottom:10px\">X</div></span></div>X", "high 50 | 0,0,320,20 | 0,0,0,0 + 0,0,320,20 + 0,30,0,0 | 0,0,320,20" },
    .{ "<div style=\"float:left;width:30px;height:15px\"></div><span><div style=\"margin-top:10px\">X</div></span>", "high 30 | 0,0,30,15 | 30,0,0,0 + 0,10,320,20 + 0,30,0,0 | 0,10,320,20" },
    .{ "<span style=\"font-size:20px\"><div style=\"margin-top:10px\">X</div></span>", "high 30 | 0,0,0,0 + 0,10,320,20 + 0,30,0,0 | 0,10,320,20" },
    .{ "<span><div style=\"margin-top:-5px\">X</div></span>X", "high 35 | 0,0,0,0 + 0,-5,320,20 + 0,20,0,10 | 0,-5,320,20" },
    .{ "X <span><div style=\"margin-top:-5px\">X</div></span>X", "high 55 | 10,5,0,10 + 0,15,320,20 + 0,40,0,10 | 0,15,320,20" },
    .{ "<span><div>X</div></span>", "high 20 | 0,0,0,0 + 0,0,320,20 + 0,20,0,0 | 0,0,320,20" },
    .{ "<span><div></div></span>", "high 0 | 0,0,0,0 + 0,0,320,0 + 0,0,0,0 | 0,0,320,0" },
    .{ "<span><div style=\"float:left\">X</div></span>", "high 20 | 10,0,0,0 | 0,0,10,20" },
    .{ "<span><b></b><div style=\"margin-top:10px\">X</div></span>", "high 30 | 0,0,0,0 + 0,10,320,20 + 0,30,0,0 | 0,0,0,0 | 0,10,320,20" },
    .{ "<div style=\"float:left;text-indent:20px\"><span></span><div>X</div></div>", "high 20 | 0,0,30,20 | 20,0,0,0 | 0,0,30,20" },
    .{ "<div style=\"float:left;text-indent:20px\"><i style=\"position:absolute\"></i></div>", "high 0 | 0,0,0,0 | 20,0,0,0" },
    .{ "<div style=\"float:left;text-indent:20px\"><i style=\"float:left\"></i></div>", "high 0 | 0,0,0,0 | 0,0,0,0" },
    .{ "<div style=\"float:left;text-indent:-20px\"><span></span></div>", "high 0 | 0,0,0,0 | -20,0,0,0" },
    .{ "<div style=\"float:left;text-indent:20px\"> <span> </span> </div>", "high 0 | 0,0,20,0 | 20,0,0,0" },
    .{ "<div style=\"float:left;text-indent:50%\"><span></span></div>", "high 0 | 0,0,0,0 | 0,0,0,0" },
    .{ "<span>X<div style=\"margin-top:10px\">X</div><b></b><div style=\"margin-top:20px\">X</div>X</span>", "high 110 | 0,5,10,10 + 0,30,320,20 + 0,50,0,0 + 0,70,320,20 + 0,95,10,10 | 0,30,320,20 | 0,50,0,0 | 0,70,320,20" },
    .{ "<span><div style=\"margin-bottom:10px\">X</div><b></b><div style=\"margin-top:20px\">X</div></span>", "high 60 | 0,0,0,0 + 0,0,320,20 + 0,30,0,0 + 0,40,320,20 + 0,60,0,0 | 0,0,320,20 | 0,30,0,0 | 0,40,320,20" },
    .{ "<span><div style=\"margin-bottom:10px\">X</div><b></b><div>X</div></span>", "high 50 | 0,0,0,0 + 0,0,320,20 + 0,30,0,0 + 0,30,320,20 + 0,50,0,0 | 0,0,320,20 | 0,30,0,0 | 0,30,320,20" },
    .{ "<span><div style=\"margin-bottom:20px\">X</div> <b></b> <div style=\"margin-top:10px\">X</div></span>", "high 60 | 0,0,0,0 + 0,0,320,20 + 0,40,0,0 + 0,40,320,20 + 0,60,0,0 | 0,0,320,20 | 0,40,0,0 | 0,40,320,20" },
};

fn check(cases: []const Case) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var failures: usize = 0;
    for (cases) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "say(`{s}`)", .{case[0]});
        defer testing.allocator.free(source);
        const got = try page.evaluate(source);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, case[1], got)) continue;
        failures += 1;
        std.debug.print("\n{s}\n  expected {s}\n  got      {s}\n", .{ case[0], case[1], got });
    }
    try testing.expectEqual(@as(usize, 0), failures);
    // (A third of the changes, another one in each run.)
    const changed = try page.evaluate(switch (std.testing.random_seed % 3) {
        0 => "changed(0)",
        1 => "changed(1)",
        else => "changed(2)",
    });
    defer testing.allocator.free(changed);
    try testing.expectEqualStrings("the same", changed);
}

test "the margins that end what is in a box are below the box where the box is as high as that, and nowhere where min-height or max-height says how high it is (CSS 2 8.3.1, 10.7; GitHub #1155)" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            try check(&ends);
        }
    }.run);
}

test "a list item with nothing on a line is as high as its marker's line (CSS Lists 3 3.1; GitHub #1156)" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            try check(&items);
        }
    }.run);
}

test "the empty pieces of a link around a block are where what is before each ends, and an empty link is where the indent of its line is (CSS 2 9.2.1.1, CSS Text 3 8.1; GitHub #1157)" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            try check(&links);
        }
    }.run);
}
