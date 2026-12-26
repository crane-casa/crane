// Which box of an element its `aspect-ratio` relates (CSS Sizing 4 4 "aspect-ratio"): the one that `box-sizing` names where a ratio stands alone, and "the content box dimensions
// always" where `auto` stands with it, as an image's `width` and `height` attributes have it (GitHub #1505). Each box here has paddings of 5, 10, 7 and 20 px and borders of 1 and
// 2 px. The answers are Chrome 160's and Firefox 162's, who agree in all but two: with `auto 2 / 1` and `border-box`, then `content-box`; and with `2 / 1`, the same two. Below them are those
// of a canvas of 50 by 50 px, which has a ratio of its own where `auto` stands. (Firefox has 116.13 by 60 px for one with a least height, and 100 by 50.95 for one with a least width.)
// (tests/html/sel667_ratio_boxes_test.zig; a browser runs it as it stands.)
globalThis.ratioBoxes = {
  // The box, what is around it, and how wide and high it is.
  'a block': ['width: 100px', '', '100 47', '134 64', '100 50', '134 64',
    '100 80', '134 114', '100 50', '134 64'],
  'a block that fills': ['', 'width: 200px', '200 97', '200 97', '200 100', '200 97',
    '84 64', '84 64', '84 42', '84 39'],
  'by its height': ['height: 60px; float: left', '', '126 60', '154 74', '120 60', '154 74',
    '80 60', '94 74', '120 60', '154 74'],
  'an inline-block': ['display: inline-block; width: 100px', '', '100 47', '134 64', '100 50', '134 64',
    '100 80', '134 114', '100 50', '134 64'],
  'an inline-block by its height': ['display: inline-block; height: 60px', '', '126 60', '154 74', '120 60', '154 74',
    '80 60', '94 74', '120 60', '154 74'],
  'a least height': ['display: inline-block; min-height: 60px', '', '126 60', '154 74', '120 60', '154 74',
    '84 64', '94 74', '120 60', '154 74'],
  'a largest height': ['max-height: 50px; float: left; width: auto', '', '34 14', '34 14', '34 17', '34 14',
    '70 50', '84 64', '84 42', '84 39'],
  'a block with a largest height': ['max-height: 50px', 'width: 200px', '106 50', '134 64', '100 50', '134 64',
    '70 50', '84 64', '84 42', '84 39'],
  'a least width': ['display: inline-block; min-width: 100px', '', '100 47', '134 64', '100 50', '134 64',
    '100 80', '134 114', '100 50', '134 64'],
  'a largest width': ['max-width: 100px', 'width: 200px', '100 47', '134 64', '100 50', '134 64',
    '84 64', '84 64', '84 42', '84 39'],
  'positioned': ['position: absolute; width: 100px', 'position: relative; height: 200px', '100 47', '134 64', '100 50', '134 64',
    '100 80', '134 114', '100 50', '134 64'],
  'positioned by its height': ['position: absolute; height: 60px', 'position: relative; height: 200px', '126 60', '154 74', '120 60', '154 74',
    '80 60', '94 74', '120 60', '154 74'],
  'positioned between two edges': ['position: absolute; left: 0; right: 0', 'position: relative; height: 200px; width: 200px', '200 97', '200 97', '200 100', '200 97',
    '84 64', '84 64', '84 42', '84 39'],
  'an item of a row': ['width: 100px', 'display: flex; align-items: flex-start', '100 47', '134 64', '100 50', '134 64',
    '100 80', '134 114', '100 50', '134 64'],
  'an item that is stretched': ['', 'display: flex; height: 80px', '166 80', '166 80', '160 80', '166 80',
    '100 80', '100 80', '160 80', '166 80'],
  'an item by its height': ['height: 60px', 'display: flex; align-items: flex-start', '126 60', '154 74', '120 60', '154 74',
    '80 60', '94 74', '120 60', '154 74'],
  'an item of a column': ['', 'display: flex; flex-direction: column; width: 200px', '200 97', '200 97', '200 100', '200 97',
    '200 180', '200 180', '200 100', '200 97'],
  'an item of a column by its height': ['height: 60px; align-self: flex-start', 'display: flex; flex-direction: column; width: 200px', '126 60', '154 74', '120 60', '154 74',
    '80 60', '94 74', '120 60', '154 74'],
  'an item with a largest height': ['max-height: 50px', 'display: flex; align-items: flex-start; width: 300px', '34 14', '34 14', '34 17', '34 14',
    '70 50', '84 64', '84 42', '84 39'],
  'an item with a least height': ['min-height: 60px', 'display: flex; align-items: flex-start; width: 300px', '126 60', '154 74', '120 60', '154 74',
    '84 64', '94 74', '120 60', '154 74'],
  'an item that shrinks': ['width: 300px', 'display: flex; width: 100px; align-items: flex-start', '100 47', '100 47', '100 50', '100 47',
    '100 80', '100 80', '100 50', '100 47'],
  'an item with a basis': ['flex: 0 0 100px', 'display: flex; align-items: flex-start', '100 47', '134 64', '100 50', '134 64',
    '100 80', '134 114', '100 50', '134 64'],
};
globalThis.ratioSays = () => {
  const at = document.createElement('div'); at.style.cssText = 'position: absolute; left: 0; top: 0; width: 400px'; document.body.append(at); const wrong = [];
  const n = (v) => Math.round(v * 100) / 100;
  for (const [name, [own, around, ...answers]] of Object.entries(ratioBoxes)) for (const tag of ['div', 'canvas']) for (const ratio of ['auto 2 / 1', '2 / 1']) for (const sizing of ['border-box', 'content-box']) {
    at.innerHTML = `<div style="${around}"><${tag} width="50" height="50" style="display: block; padding: 5px 10px 7px 20px; border: solid; border-width: 1px 2px; box-sizing: ${sizing}; aspect-ratio: ${ratio}; ${own}"></${tag}></div>`;
    const r = at.firstChild.firstChild.getBoundingClientRect(), got = `${n(r.width)} ${n(r.height)}`, want = answers.shift(); if (got !== want) wrong.push(`${name}, ${tag}, ${ratio}, ${sizing}: ${got}, not ${want}`);
  }
  // A picture that did not load, or has no source, is a box of its text with the ratio of its attributes: 198 px by 764 / 456, and its borders. (Firefox leaves the borders out for
  // the first of the two.)
  for (const src of ['src="data:image/png,no"', '']) {
    at.innerHTML = `<p style="width: 200px; margin: 0"><img ${src} alt="x" width="764" height="456" style="display: block; box-sizing: border-box; border: 1px solid; max-width: 100%; height: auto"></p>`;
    const r = at.querySelector('img').getBoundingClientRect(), got = `${n(r.width)} ${n(r.height)}`; if (r.width !== 200 || Math.abs(r.height - 120.175) > 0.01) wrong.push(`a picture (${src}): ${got}`);
  }
  at.remove(); return wrong.join('\n') || 'ok';
};
