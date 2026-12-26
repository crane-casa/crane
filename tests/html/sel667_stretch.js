// `stretch` as a size (CSS Sizing 3 4.2 "Stretch-fit Sizing", CSS Sizing 4; GitHub #1395): a page in a box 300 px wide, and where each element with an id is, x, y,
// width and height. (tests/html/sel667_stretch_test.zig, which a browser runs as it stands.)
//
// Each figure is Chrome 160's. Firefox 162 has no `stretch`, and takes `-webkit-fill-available` for widths alone, where it has the same. (A third one: where that
// name is no value.)
const W = 'width: 200px; height: 100px;', S = 'margin: 3px; border: 2px solid; padding: 1px;';
globalThis.stretchRows = [
  // Blocks: heights.
  [`<div style="${W}"><div id=a style="${S} height: stretch"></div></div>`, 'a 3 0 194 100'],
  [`<div style="${W} padding: 5px"><div id=a style="${S} height: stretch"></div></div>`, 'a 8 8 194 94'],
  [`<div style="${W} border-top: 1px solid"><div id=a style="${S} height: stretch"></div></div>`, 'a 3 4 194 97'],
  [`<div style="${W} border-bottom: 1px solid"><div id=a style="${S} height: stretch"></div></div>`, 'a 3 0 194 97'],
  [`<div style="${W} overflow: hidden"><div id=a style="${S} height: stretch"></div></div>`, 'a 3 3 194 94'],
  [`<div style="${W} display: flow-root"><div id=a style="${S} height: stretch"></div><div id=b style="height: 5px"></div></div>`, 'a 3 3 194 94, b 0 100 200 5'],
  [`<div style="${W}"><div id=b style="height: 5px"></div><div id=a style="${S} height: stretch"></div></div>`, 'b 0 0 200 5, a 3 8 194 100'],
  [`<div style="${W}"><div id=a style="${S} height: stretch; box-sizing: border-box"></div></div>`, 'a 3 0 194 100'],
  [`<div style="${W}"><div id=a style="margin: 60px 0; height: stretch"></div></div>`, 'a 0 0 200 100'],
  [`<div style="${W} padding: 1px"><div id=a style="margin: 60px 0; height: stretch"></div></div>`, 'a 1 61 200 0'],
  [`<div style="${W} padding: 1px"><div id=a style="margin: 60px 0; padding: 10px; border: 1px solid; height: stretch"></div></div>`, 'a 1 61 200 22'],
  [`<div style="${W} padding: 1px"><div id=a style="margin: -10px 0; height: stretch"></div></div>`, 'a 1 -9 200 120'],
  [`<div style="${W} padding: 1px"><div id=a style="margin: auto; height: stretch"></div></div>`, 'a 1 1 200 100'],
  [`<div style="${W} padding: 1px"><div id=a style="margin: 10%; height: stretch"></div></div>`, 'a 21 21 160 60'],
  [`<div style="width: 200px"><div id=a style="${S} height: stretch">x</div></div>`, 'a 3 0 194 16'],
  [`<div style="width: 200px; min-height: 50px"><div id=a style="${S} height: stretch">x</div></div>`, 'a 3 0 194 16'],
  [`<div style="${W}"><div id=b><div id=a style="${S} height: stretch">x</div></div></div>`, 'b 0 0 200 16, a 3 0 194 16'],
  [`<div style="${W}"><div id=b style="height: 50%"><div id=a style="${S} height: stretch">x</div></div></div>`, 'b 0 0 200 50, a 3 0 194 50'],
  [`<div style="${W}"><div id=b style="height: stretch; padding: 5px"><div id=a style="height: 50%"></div><p id=c style="margin: 4px; height: stretch"></p></div></div>`, 'b 0 0 200 100, a 5 5 190 45, c 9 54 182 82'],
  [`<div style="${W}"><div id=a style="${S} height: 10px; min-height: stretch"></div></div>`, 'a 3 0 194 100'],
  [`<div style="${W}"><div id=a style="${S} height: 500px; max-height: stretch"></div></div>`, 'a 3 0 194 100'],
  [`<div style="width: 200px"><div id=a style="${S} height: 10px; min-height: stretch"></div></div>`, 'a 3 0 194 16'],
  [`<div style="width: 200px"><div id=a style="${S} height: 500px; max-height: stretch"></div></div>`, 'a 3 0 194 506'],
  [`<div style="${W}"><div id=a style="${S} min-height: stretch"><p id=b style="height: 50%"></p></div></div>`, 'a 3 0 194 100, b 6 13 188 0'],
  [`<div style="${W}"><div id=a style="${S} height: stretch; max-height: 40px"></div></div>`, 'a 3 0 194 46'],
  [`<div style="${W}"><div id=a style="${S} height: stretch; min-height: 140px"></div></div>`, 'a 3 0 194 146'],
  [`<div style="${W}"><div style="float: left; width: 30px; height: 30px"></div><div id=a style="height: stretch; width: 30px; margin-top: 50px; display: flow-root; border: 1px solid"></div></div>`, 'a 30 0 32 100'],
  [`<div style="${W}"><div style="float: left; width: 30px; height: 30px"></div><div id=a style="height: stretch; width: 190px; margin-top: 50px; display: flow-root; border: 1px solid"></div></div>`, 'a 0 30 192 100'],
  // Blocks: widths.
  [`<div style="${W}"><div id=a style="${S} height: 10px; width: stretch"></div></div>`, 'a 3 0 194 16'],
  [`<div style="${W}"><div id=a style="${S} height: 10px; width: stretch; margin: 0 auto 0 20px"></div></div>`, 'a 20 0 180 16'],
  [`<div style="${W}"><div id=a style="${S} height: 10px; width: stretch; max-width: 50px; margin: 0 auto"></div></div>`, 'a 72 0 56 16'],
  [`<div style="${W}"><div id=a style="${S} height: 10px; width: 20px; min-width: stretch"></div></div>`, 'a 3 0 194 16'],
  [`<div style="${W}"><div id=a style="${S} height: 10px; width: 400px; max-width: stretch"></div></div>`, 'a 3 0 194 16'],
  [`<div style="${W}"><div id=a style="margin: 0 -10px; height: 10px; width: stretch"></div></div>`, 'a -10 0 220 10'],
  [`<div style="${W}"><div id=a style="padding: 0 120px; height: 10px; width: stretch"></div></div>`, 'a 0 0 240 10'],
  [`<div style="${W}"><div style="float: left; width: 30px; height: 30px"></div><div id=a style="${S} height: 10px; width: stretch; display: flow-root"></div></div>`, 'a 30 0 167 16'],
  [`<div style="${W}"><div style="float: left; width: 30px; height: 30px"></div><div id=a style="${S} height: 10px; width: stretch"></div></div>`, 'a 3 0 194 16'],
  [`<div style="${W}"><div style="float: left; width: 30px; height: 30px"></div><div id=a style="${S} height: 10px; min-width: stretch; width: 10px; display: flow-root"></div></div>`, 'a 30 0 167 16'],
  [`<div style="float: left"><div id=a style="${S} min-width: stretch; width: 10px"></div><div id=b style="width: 40px; height: 10px"></div></div>`, 'a 3 3 34 6, b 0 12 40 10'],
  // On a line.
  [`<div style="${W}"><i id=a style="display: inline-block; ${S} width: stretch"></i></div>`, 'a 3 3 194 6'],
  [`<div style="${W}"><i id=a style="display: inline-block; ${S} height: stretch"></i></div>`, 'a 3 3 6 94'],
  [`<div style="${W}"><i id=a style="display: inline-block; ${S} width: stretch; height: stretch"></i></div>`, 'a 3 3 194 94'],
  [`<div style="${W}"><i id=a style="display: inline-block; ${S} min-width: stretch; min-height: stretch"></i></div>`, 'a 3 3 194 94'],
  [`<div style="${W}"><i id=a style="display: inline-block; ${S} width: 400px; height: 400px; max-width: stretch; max-height: stretch"></i></div>`, 'a 3 3 194 94'],
  // Floats.
  [`<div style="${W}"><i id=a style="float: left; ${S} width: stretch"></i></div>`, 'a 3 3 194 6'],
  [`<div style="${W}"><i id=a style="float: right; ${S} height: stretch; width: 10px"></i></div>`, 'a 181 3 16 94'],
  [`<div style="${W}"><i id=a style="float: left; ${S} min-width: stretch; min-height: stretch"></i></div>`, 'a 3 3 194 94'],
  [`<div style="${W}"><i id=a style="float: left; ${S} width: 400px; height: 400px; max-width: stretch; max-height: stretch"></i></div>`, 'a 3 3 194 94'],
  [`<div style="${W}"><i style="float: left; width: 50px; height: 10px"></i><i id=a style="float: left; height: 10px; width: stretch"></i></div>`, 'a 0 10 200 10'],
  // Positioned.
  [`<div style="${W} position: relative; padding: 5px"><i id=a style="position: absolute; ${S} width: stretch; height: stretch"></i></div>`, 'a 8 8 199 99'],
  [`<div style="${W} position: relative; padding: 5px"><i id=a style="position: absolute; ${S} top: 10px; left: 20px; width: stretch; height: stretch"></i></div>`, 'a 23 13 184 94'],
  [`<div style="${W} position: relative; padding: 5px"><i id=a style="position: absolute; ${S} bottom: 10px; right: 20px; width: stretch; height: stretch"></i></div>`, 'a 3 3 184 94'],
  [`<div style="${W} position: relative; padding: 5px"><i id=a style="position: absolute; ${S} inset: 10px 20px 30px 40px; width: stretch; height: stretch"></i></div>`, 'a 43 13 144 64'],
  [`<div style="${W} position: relative; padding: 5px"><i id=a style="position: absolute; ${S} inset: 10px 20px 30px 40px; margin: auto; width: stretch; height: stretch"></i></div>`, 'a 40 10 150 70'],
  [`<div style="${W} position: relative; padding: 5px"><i id=a style="position: absolute; ${S} left: 20px; width: 10px; min-width: stretch; height: 10px; min-height: stretch"></i></div>`, 'a 23 8 184 99'],
  [`<div style="${W} position: relative; padding: 5px"><i id=a style="position: absolute; ${S} left: 20px; width: 500px; max-width: stretch; height: 500px; max-height: stretch"></i></div>`, 'a 23 8 184 99'],
  [`<div style="${W} position: relative; padding: 5px"><canvas id=a width=50 height=25 style="position: absolute; ${S} left: 20px; top: 10px; width: stretch; height: stretch"></canvas></div>`, 'a 23 13 184 94'],
  [`<div style="${W} position: relative; padding: 5px"><canvas id=a width=50 height=25 style="position: absolute; ${S} left: 20px; top: 10px; width: stretch"></canvas></div>`, 'a 23 13 184 95'],
  [`<div style="${W} position: relative"><i id=a style="position: absolute; align-self: center; justify-self: center; inset: 0; ${S} width: stretch; height: 10px"></i></div>`, 'a 3 42 194 16'],
  // Replaced elements and controls.
  [`<div style="${W}"><canvas width=50 height=25 id=a style="${S} width: stretch"></canvas></div>`, 'a 3 3 194 100'],
  [`<div style="${W}"><canvas width=50 height=25 id=a style="${S} height: stretch"></canvas></div>`, 'a 3 3 182 94'],
  [`<div style="${W}"><canvas width=50 height=25 id=a style="${S} display: block; width: stretch; height: stretch"></canvas></div>`, 'a 3 0 194 100'],
  [`<div style="${W}"><img width=50 height=25 src="data:," id=a style="${S} width: stretch"></div>`, 'a 3 3 194 31'],
  [`<div style="${W}"><img width=50 height=25 src="data:," id=a style="${S} height: stretch"></div>`, 'a 3 3 56 94'],
  [`<div style="${W}"><img width=50 height=25 src="data:," id=a style="${S} display: block; width: stretch; height: stretch"></div>`, 'a 3 0 194 100'],
  [`<div style="${W}"><iframe id=a style="${S} width: stretch"></iframe></div>`, 'a 3 3 194 156'],
  [`<div style="${W}"><iframe id=a style="${S} height: stretch"></iframe></div>`, 'a 3 3 306 94'],
  [`<div style="${W}"><iframe id=a style="${S} display: block; width: stretch; height: stretch"></iframe></div>`, 'a 3 0 194 100'],
  [`<div style="${W}"><input id=a style="${S} display: block; width: stretch; height: stretch"></div>`, 'a 3 0 194 100'],
  [`<div style="${W}"><button id=a style="${S} height: stretch"></button></div>`, 'a 3 3 6 94'],
  [`<div style="${W}"><button id=a style="${S} display: block; width: stretch; height: stretch"></button></div>`, 'a 3 0 194 100'],
  [`<div style="${W}"><select id=a style="${S} display: block; width: stretch; height: stretch"></select></div>`, 'a 3 0 194 100'],
  [`<div style="${W}"><textarea id=a style="${S} display: block; width: stretch; height: stretch"></textarea></div>`, 'a 3 0 194 100'],
  [`<div style="${W}"><meter id=a style="${S} width: stretch"></meter></div>`, 'a 3 3 194 10'],
  [`<div style="${W}"><meter id=a style="${S} height: stretch"></meter></div>`, 'a 3 3 50 94'],
  [`<div style="${W}"><meter id=a style="${S} display: block; width: stretch; height: stretch"></meter></div>`, 'a 3 0 194 100'],
  [`<div style="${W}"><progress id=a style="${S} width: stretch"></progress></div>`, 'a 3 3 194 10'],
  [`<div style="${W}"><progress id=a style="${S} height: stretch"></progress></div>`, 'a 3 3 100 94'],
  [`<div style="${W}"><progress id=a style="${S} display: block; width: stretch; height: stretch"></progress></div>`, 'a 3 0 194 100'],
  [`<div style="${W}"><input type=checkbox id=a style="${S} display: block; width: stretch; height: stretch"></div>`, 'a 3 0 194 100'],
  [`<div style="${W}"><video width=50 height=25 id=a style="${S} width: stretch"></video></div>`, 'a 3 3 194 31'],
  [`<div style="${W}"><video width=50 height=25 id=a style="${S} height: stretch"></video></div>`, 'a 3 3 56 94'],
  [`<div style="${W}"><video width=50 height=25 id=a style="${S} display: block; width: stretch; height: stretch"></video></div>`, 'a 3 0 194 100'],
  [`<div style="${W}"><canvas id=a width=50 height=25 style="min-width: stretch"></canvas></div>`, 'a 0 0 200 100'],
  [`<div style="${W}"><canvas id=a width=500 height=250 style="max-width: stretch"></canvas></div>`, 'a 0 0 200 100'],
  [`<div style="${W}"><canvas id=a width=500 height=250 style="max-height: stretch"></canvas></div>`, 'a 0 0 200 100'],
  [`<div style="width: 200px"><canvas id=a width=500 height=250 style="max-width: stretch; max-height: stretch"></canvas></div>`, 'a 0 0 200 100'],
  [`<div style="${W}"><i style="float: left; width: 50px; height: 10px"></i><canvas id=a width=500 height=250 style="display: block; width: stretch"></canvas></div>`, 'a 50 0 150 75'],
  // Ratios.
  [`<div style="${W}"><div id=a style="aspect-ratio: 1; height: stretch"></div></div>`, 'a 0 0 100 100'],
  [`<div style="${W}"><div id=a style="aspect-ratio: 4; width: stretch"></div></div>`, 'a 0 0 200 50'],
  [`<div style="${W}"><i id=a style="display: inline-block; aspect-ratio: 1; height: stretch"></i></div>`, 'a 0 0 100 100'],
  [`<div style="${W}"><i id=a style="display: inline-block; aspect-ratio: 1; min-height: stretch"></i></div>`, 'a 0 0 100 100'],
  // Tables.
  // Flex items.
  [`<div style="${W} display: flex"><i id=a style="${S} height: stretch; align-self: start"></i></div>`, 'a 3 3 6 94'],
  [`<div style="${W} display: flex"><i id=a style="${S} width: stretch"></i><i id=b style="width: 50px"></i></div>`, 'a 3 3 154.5 94, b 160.5 0 39.5 100'],
  [`<div style="${W} display: flex; flex-wrap: wrap"><i id=a style="${S} width: stretch"></i><i id=b style="width: 50px"></i></div>`, 'a 3 3 194 50, b 0 56 50 44'],
  [`<div style="width: 200px; display: flex"><i id=a style="${S} height: stretch"></i><i id=b style="width: 50px; height: 30px"></i></div>`, 'a 3 3 6 24, b 12 0 50 30'],
  [`<div style="${W} display: flex; flex-direction: column"><i id=a style="${S} height: stretch"></i><i id=b style="height: 50px"></i></div>`, 'a 3 3 194 62.11, b 0 68.11 200 31.89'],
  [`<div style="${W} display: flex; flex-direction: column; align-items: start"><i id=a style="${S} width: stretch"></i></div>`, 'a 3 3 194 6'],
  [`<div style="${W} display: flex"><i id=a style="${S} flex-basis: stretch"></i></div>`, 'a 3 3 194 94', 'a 3 3 6 94'],
  [`<div style="${W} display: flex"><i id=a style="${S} min-width: stretch"></i><i id=b style="width: 50px"></i></div>`, 'a 3 3 194 94, b 200 0 0 100'],
  [`<div style="${W} display: flex"><i id=a style="${S} width: 500px; flex-shrink: 0; max-width: stretch"></i></div>`, 'a 3 3 194 94'],
  [`<div style="${W} display: flex"><i id=a style="${S} height: 10px; min-height: stretch"></i></div>`, 'a 3 3 6 94'],
  [`<div style="${W} display: flex"><i id=a style="${S} height: 500px; max-height: stretch"></i></div>`, 'a 3 3 6 94'],
  [`<div style="${W} display: flex; flex-direction: column"><i id=a style="${S} min-height: stretch"></i><i id=b style="height: 50px"></i></div>`, 'a 3 3 194 94, b 0 100 200 0'],
  [`<div style="${W} display: flex; flex-direction: column"><i id=a style="${S} height: 500px; flex-shrink: 0; max-height: stretch"></i></div>`, 'a 3 3 194 94'],
  [`<div style="${W} display: flex; flex-direction: column; align-items: start"><i id=a style="${S} width: 10px; min-width: stretch"></i></div>`, 'a 3 3 194 6'],
  [`<div style="${W} display: flex; flex-direction: column; align-items: start"><i id=a style="${S} width: 500px; max-width: stretch"></i></div>`, 'a 3 3 194 6'],
  [`<div style="${W} display: flex"><i id=a style="${S} flex: 1; max-width: stretch"></i><i id=b style="flex: 1"></i></div>`, 'a 3 3 100 94, b 106 0 94 100'],
  [`<div style="width: 200px; display: flex"><i id=a style="${S} min-height: stretch"></i><i id=b style="width: 50px; height: 30px"></i></div>`, 'a 3 3 6 24, b 12 0 50 30'],
  // In one another, and what is a part of one.
  [`<div style="${W}"><div id=a style="height: stretch"><div id=b style="height: stretch"><div id=c style="margin: 10px; height: stretch"></div></div></div></div>`, 'a 0 0 200 100, b 0 0 200 100, c 10 0 180 100'],
  [`<div style="${W}"><div id=a style="min-height: stretch"><div id=b style="height: stretch"></div></div></div>`, 'a 0 0 200 100, b 0 0 200 0'],
  [`<div style="${W}"><div id=a style="height: 500px; max-height: stretch"><div id=b style="height: 50%"></div></div></div>`, 'a 0 0 200 100, b 0 0 200 50'],
  [`<div style="${W}">x<div id=a style="height: stretch"></div></div>`, 'a 0 10 200 100'],
  [`<div style="${W}"><span><div id=a style="margin: 5px; height: stretch"></div></span></div>`, 'a 5 0 190 100'],
  [`<div style="${W}"><div style="display: contents"><div id=a style="margin: 5px; height: stretch"></div></div></div>`, 'a 5 0 190 100'],
  [`<div style="${W}"><table id=a style="border-spacing: 0; margin: 3px; width: stretch"><tr><td style="padding: 0; width: 20px; height: 10px"></table></div>`, 'a 3 0 194 10'],
  [`<div style="${W}"><table id=a style="border-spacing: 0; margin: 3px; height: stretch"><tr><td style="padding: 0; width: 20px; height: 10px"></table></div>`, 'a 3 0 20 100'],
  [`<div style="${W}"><table id=a style="border-spacing: 0; margin: 3px; min-width: stretch"><tr><td style="padding: 0; width: 20px; height: 10px"></table></div>`, 'a 3 0 194 10'],
  [`<div style="${W} overflow: auto; scrollbar-width: none"><div id=a style="margin: 5px; height: stretch"></div><div id=b style="height: 50px"></div></div>`, 'a 5 5 190 90, b 0 100 200 50'],
  [`<div style="${W} position: relative"><div id=a style="position: sticky; top: 0; margin: 5px; height: stretch"></div></div>`, 'a 5 0 190 100'],
  [`<div style="${W} position: relative"><div id=a style="position: relative; top: 5px; margin: 5px; height: stretch"></div></div>`, 'a 5 5 190 100'],
  [`<div style="${W} border: 5px solid; box-sizing: border-box"><div id=a style="margin: 5px; height: stretch"></div></div>`, 'a 10 10 180 80'],
  [`<div style="float: left; height: 100px"><i id=a style="display: inline-block; aspect-ratio: 1; height: stretch"></i></div>`, 'a 0 0 100 100'],
  // A height that nobody knows does not hide that of a box in it.
  [`<div id=a style="float: left"><div style="height: stretch"><div style="height: 84px; min-height: stretch; aspect-ratio: 2"></div></div></div>`, 'a 0 0 168 84'],
  [`<div id=a style="float: left"><div style="height: 50%"><div style="height: 84px; min-height: 50%; aspect-ratio: 2"></div></div></div>`, 'a 0 0 168 84'],
  [`<div id=a style="float: left"><div style="height: 50%"><div style="height: 84px; max-height: 50%; aspect-ratio: 2"></div></div></div>`, 'a 0 0 168 84'],
  [`<div style="float: left; height: 100px"><canvas id=a width=50 height=25 style="height: stretch"></canvas></div>`, 'a 0 0 200 100'],
  [`<div id=b style="float: left; height: 100px"><div style="height: stretch; padding: 5px"><canvas id=a width=50 height=25 style="height: 100%"></canvas></div></div>`, 'b 0 0 190 100, a 5 5 180 90'],
  [`<div style="${W}"><div id=a style="float: left; min-width: stretch">x</div></div>`, 'a 0 0 200 10'],
  [`<div style="${W} direction: rtl"><div id=a style="${S} height: 10px; width: stretch; max-width: 50px"></div></div>`, 'a 141 0 56 16'],
  [`<div style="${W}"><fieldset id=a style="margin: 3px; border: 2px solid; padding: 1px; min-width: 0; height: stretch"></fieldset></div>`, 'a 3 0 194 100'],
  [`<div style="${W}"><details id=a open style="margin: 5px; height: stretch"><summary style="display: block; height: 10px"></summary><p id=b style="margin: 0; height: stretch"></p></details></div>`, 'a 5 0 190 100, b 5 10 190 0'],
  [`<div style="${W} transform: scale(1)"><div id=a style="position: fixed; left: 10px; top: 20px; width: stretch; height: stretch"></div></div>`, 'a 10 20 190 80'],
];
const stretchAt = (html) => {
  const at = document.createElement('div'); at.style.cssText = 'position: relative; width: 300px; font: 10px/10px monospace'; at.innerHTML = html; document.body.style.margin = 0; document.body.prepend(at);
  const root = at.getBoundingClientRect(), n = (v) => Math.round(v * 100) / 100;
  const said = [...at.querySelectorAll('[id]')].map((e) => { const r = e.getBoundingClientRect(); return `${e.id} ${n(r.x - root.x)} ${n(r.y - root.y)} ${n(r.width)} ${n(r.height)}`; }).join(', ');
  at.remove(); return said;
};
globalThis.stretched = (value = 'stretch') => {
  const off = [];
  // (Chrome has 64ths of a px.)
  const near = (a, b) => { const x = a.split(/[ ,]+/), y = b.split(/[ ,]+/); return x.length === y.length && x.every((v, i) => v === y[i] || Math.abs(v - y[i]) < 0.06); };
  for (const [html, expected, older = expected] of stretchRows) { const said = stretchAt(html.replaceAll(': stretch', ': ' + value)), right = value === 'stretch' ? expected : older; if (!near(said, right)) off.push(`${html}: ${said} for ${right}`); }
  return off.length ? off.join('\n') : 'ok';
};
// Each step says where `a`, which is as high and as wide as there is room, and `b`, half as high as it, are.
globalThis.stretchSteps = () => {
  const at = document.createElement('div'); at.style.cssText = 'position: relative; font: 10px/10px monospace'; document.body.style.margin = 0; document.body.prepend(at);
  at.innerHTML = '<div style="width: 200px; height: 100px"><p style="margin: 0"></p><div style="margin: 5px; width: stretch; height: stretch"><div style="height: 50%"></div></div></div>';
  const o = at.firstChild, p = o.firstChild, a = o.lastChild, b = a.firstChild, said = [], n = (v) => Math.round(v * 100) / 100, of = (e) => { const r = e.getBoundingClientRect(), root = at.getBoundingClientRect(); return `${n(r.x - root.x)} ${n(r.y - root.y)} ${n(r.width)} ${n(r.height)}`; };
  const then = (name, change) => { if (change) change(); said.push(`${name}: ${of(a)}, ${of(b)}`); };
  then('first'); then('higher', () => { o.style.height = '150px'; }); then('wider', () => { o.style.width = '250px'; }); then('padding above', () => { o.style.paddingTop = '10px'; }); then('and below', () => { o.style.paddingBottom = '10px'; });
  then('below alone', () => { o.style.paddingTop = '0'; }); then('neither', () => { o.style.paddingBottom = '0'; }); then('a context of its own', () => { o.style.overflow = 'hidden'; }); then('none', () => { o.style.overflow = ''; });
  then('no height', () => { o.style.height = ''; }); then('a text in it', () => a.append('x')); then('a height', () => { o.style.height = '80px'; }); then('no text', () => a.lastChild.remove());
  then('a margin', () => { a.style.margin = '20px 0'; }); then('border', () => { o.style.border = '1px solid'; }); then('gone', () => { o.style.border = ''; }); then('of its contents', () => { a.style.height = ''; }); then('stretch', () => { a.style.height = 'stretch'; });
  then('a float', () => { p.style.cssText = 'float: left; width: 30px; height: 20px'; }); then('beside it', () => { a.style.display = 'flow-root'; }); then('a wider one', () => { p.style.width = '50px'; }); then('no float', () => { p.style.cssText = 'margin: 0'; });
  then('least', () => { a.style.height = '10px'; a.style.minHeight = 'stretch'; }); then('lower', () => { o.style.height = '60px'; }); then('largest', () => { a.style.minHeight = ''; a.style.height = '500px'; a.style.maxHeight = 'stretch'; }); then('higher again', () => { o.style.height = '90px'; });
  then('on a line', () => { a.style.cssText = 'display: inline-block; vertical-align: top; width: stretch; height: stretch'; }); then('narrower', () => { o.style.width = '100px'; }); then('in a wrapper', () => { const w = document.createElement('div'); w.style.height = '40px'; o.append(w); w.append(a); }); then('of no height', () => { a.parentNode.style.height = ''; });
  at.remove(); return said.join('\n');
};
// In quirks mode the body fills the window, and what stretches in it is as high as that; what is in a box without a height is not.
globalThis.stretchQuirks = () => {
  const frame = document.createElement('iframe'); frame.style.cssText = 'width: 300px; height: 200px; border: 0'; document.body.prepend(frame); const d = frame.contentDocument, said = [];
  for (const [name, html] of [['quirks', '<body style="margin: 10px">'], ['standards', '<!doctype html><body style="margin: 10px">'], ['body', '<!doctype html><html style="height: stretch"><body style="margin: 10px; height: stretch">'], ['least', '<!doctype html><html style="height: stretch"><body style="margin: 10px; min-height: stretch">'], ['phone', '<!doctype html><html style="height: -webkit-fill-available"><body style="margin: 0; min-height: 100vh; min-height: -webkit-fill-available">']]) {
    d.open(); d.write(`${html}<div id=a style="margin: 5px; height: stretch"></div><section id=b><div id=c style="height: stretch"></div></section><i id=d style="display: inline-block; vertical-align: top; width: 5px; height: stretch"></i>`); d.close();
    said.push(`${name}: ${[d.documentElement, d.body, ...d.querySelectorAll('[id]')].map((e) => { const r = e.getBoundingClientRect(); return `${e.id || e.localName} ${r.y} ${r.height}`; }).join(', ')}`);
  }
  frame.remove(); return said.join('\n');
};
// The names that a size takes, as it is written and as it is computed, and whether each is one for `width`, `height`, `min-height` and `flex-basis`.
globalThis.stretchNames = () => {
  const e = document.createElement('div'); document.body.append(e); e.style.display = 'none';
  const said = ['stretch', 'STRETCH', '-webkit-fill-available', '-WebKit-Fill-Available', '-webkit-fit-content', '-webkit-min-content', '-webkit-max-content', '-moz-available', 'fill-available'].map((name) => {
    e.style.width = ''; e.style.width = name; const own = e.style.width; return `${name}: ${own || 'no'} ${own ? getComputedStyle(e).width : '-'} ${['width', 'height', 'min-height', 'flex-basis'].map((p) => (CSS.supports(p, name) ? 1 : 0)).join('')}`; });
  e.remove(); return said.join('\n');
};
// Items of a flex container whose size across it is `stretch`, or its least or its largest one: as large as the line lets them be, which is as large as the container where one line has
// it all, and larger or smaller where the lines are as large as what is on them. The container's height, the item's, and how high the one beside it is (null: none); then how high the
// container is, and the item in a row that wraps, in a column that wraps (where all heights are widths), and in the two that do not. (Chrome 160's. Firefox 162 has no `stretch` there.)
const lines = [
  ['height: 50px', 'height: 55px; max-height: stretch', 60, 50, '55 55 45 45'],
  ['height: 50px', 'height: 55px; max-height: stretch', 20, 50, '45 45 45 45'],
  ['height: 50px', 'height: 55px; max-height: stretch', null, 50, '45 45 45 45'],
  ['height: 50px', 'max-height: stretch; align-self: flex-start', null, 50, '2 2 2 2'],
  ['', 'height: 55px; max-height: stretch', 60, 62, '57 57 57 57'],
  ['', 'height: 55px; max-height: stretch', null, 62, '57 57 57 57'],
  ['', 'height: 55px; max-height: stretch', 20, 62, '57 57 57 57'],
  ['height: 50px', 'height: 10px; min-height: stretch', 60, 50, '55 55 45 45'],
  ['height: 50px', 'height: 10px; min-height: stretch', 20, 50, '45 45 45 45'],
  ['height: 50px', 'height: 10px; min-height: stretch', null, 50, '45 45 45 45'],
  ['', 'height: 10px; min-height: stretch', 60, 60, '55 55 55 55'],
  ['height: 50px', 'min-height: stretch; align-self: flex-start', 60, 50, '55 55 45 45'],
  ['height: 50px', 'height: stretch', 60, 50, '55 55 45 45'],
  ['height: 50px', 'height: stretch', 20, 50, '45 45 45 45'],
  ['height: 50px', 'height: 30px; min-height: stretch; max-height: stretch', 60, 50, '55 55 45 45'],
  ['height: 100px; align-content: flex-start', 'height: 55px; max-height: stretch', 20, 100, '57 57 57 57'],
  ['height: 100px; align-content: flex-start', 'height: 95px; max-height: stretch', 60, 100, '95 95 95 95'],
  ['height: 100px; align-content: flex-start', 'height: 10px; min-height: stretch', 60, 100, '95 95 95 95'],
  ['height: 100px; align-content: flex-start', 'height: stretch', 60, 100, '95 95 95 95'],
];
globalThis.stretchLines = () => {
  const at = document.createElement('div'); at.style.cssText = 'position: absolute; left: 0; top: 0; width: 400px'; document.body.append(at); const wrong = [];
  for (const [around, own, beside, all, answers] of lines) [[false, 'wrap'], [true, 'wrap'], [false, 'nowrap'], [true, 'nowrap']].forEach(([across, wrap], i) => {
    const turned = (css) => across ? css.replace(/height/g, 'width') : css, one = across ? 'width' : 'height', other = across ? 'height' : 'width';
    at.innerHTML = `<div style="display: inline-flex; flex-flow: ${across ? 'column' : 'row'} ${wrap}; ${turned(around)}"><div style="margin: ${across ? '0 2px 0 3px' : '2px 0 3px'}; border: 1px solid; ${other}: 20px; ${turned(own)}"></div>${
      beside === null ? '' : `<div style="${one}: ${beside}px; ${other}: 5px"></div>`}</div>`;
    const box = at.firstChild, got = `${box.firstChild.getBoundingClientRect()[one]} in ${box.getBoundingClientRect()[one]}`, want = `${answers.split(' ')[i]} in ${all}`;
    if (got !== want) wrong.push(`${own} beside ${beside} in ${around || 'no height'}, ${across ? 'column' : 'row'} ${wrap}: ${got}, not ${want}`);
  });
  at.remove(); return wrong.join('\n') || 'ok';
};
