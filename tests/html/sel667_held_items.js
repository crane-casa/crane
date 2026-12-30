// A percentage in an item of a flex or a grid container that is as high as its line or its area, but no lower or no higher than its contents (GitHub #1601). A row is the style of the container, 200px wide, that of its first
// item, 50px wide, what is in that one, what is behind it, and the heights of the item, of its first `<p>` (`height: 50%`) and of the container. In a browser with WPT's Ahem: `heldRows()`.
//
// The numbers are Chrome 160's, who lays the contents out in the height that the item would have without the limit, as every browser does with a box that says its height itself. Firefox 162 has no such limit on a
// height, and Safari 27.3 has one answer for a flex container and another for a grid; where the two have Chrome's as well, the last word of a row is `all`.
globalThis.heldRowsOf = [
  ['display: flex; height: 20px', 'max-height: max-content', null, '', '20 10 20', 'all'],
  ['display: flex; height: 20px', 'max-height: fit-content', null, '', '20 10 20', 'all'],
  ['display: flex; height: 20px', 'max-height: min-content', null, '', '20 10 20', 'all'],
  ['display: flex; height: 20px', 'min-height: max-content', null, '', '30 10 20'],
  ['display: flex; height: 20px', 'min-height: fit-content', null, '', '30 10 20'],
  ['display: flex; height: 20px', 'min-height: min-content', null, '', '30 10 20'],
  ['display: flex; height: 20px', 'min-height: auto', null, '', '20 10 20', 'all'],
  ['display: flex; height: 20px', 'min-height: 0', null, '', '20 10 20', 'all'],
  ['display: flex; height: 60px', 'max-height: max-content', null, '', '50 30 60'],
  ['display: flex; height: 60px', 'max-height: fit-content', null, '', '50 30 60'],
  ['display: flex; height: 60px', 'max-height: min-content', null, '', '50 30 60'],
  ['display: flex; height: 60px', 'min-height: max-content', null, '', '60 30 60', 'all'],
  ['display: flex; height: 60px', 'min-height: fit-content', null, '', '60 30 60', 'all'],
  ['display: flex; height: 60px', 'min-height: min-content', null, '', '60 30 60', 'all'],
  ['display: flex; height: 60px', 'min-height: auto', null, '', '60 30 60', 'all'],
  ['display: flex; height: 60px', 'min-height: 0', null, '', '60 30 60', 'all'],
  ['display: flex; height: 200px', 'max-height: max-content', null, '', '120 100 200'],
  ['display: flex; height: 200px', 'max-height: fit-content', null, '', '120 100 200'],
  ['display: flex; height: 200px', 'max-height: min-content', null, '', '120 100 200'],
  ['display: flex; height: 200px', 'min-height: max-content', null, '', '200 100 200', 'all'],
  ['display: flex; height: 200px', 'min-height: fit-content', null, '', '200 100 200', 'all'],
  ['display: flex; height: 200px', 'min-height: min-content', null, '', '200 100 200', 'all'],
  ['display: flex; height: 200px', 'min-height: auto', null, '', '200 100 200', 'all'],
  ['display: flex; height: 200px', 'min-height: 0', null, '', '200 100 200', 'all'],
  ['display: flex; height: 60px', 'height: stretch; max-height: max-content', null, '', '50 30 60'],
  ['display: flex; height: 60px', 'height: 100%; max-height: max-content', null, '', '50 30 60'],
  ['display: flex', 'height: 60px; max-height: max-content', null, '', '50 30 50'],
  ['display: flex', 'max-height: max-content', null, '<div style="height:60px;width:10px"></div>', '50 30 60'],
  ['display: flex; height: 60px; align-items: baseline', 'max-height: max-content', null, '', '60 40 60', 'all'],
  ['display: flex; height: 60px; align-items: start', 'max-height: max-content', null, '', '60 40 60', 'all'],
  ['display: flex; height: 60px', 'display: flex; flex-direction: column; max-height: max-content', '<p style="flex:none">aa aa bb bb</p>x x', '', '50 30 60'],
  ['display: flex; height: 60px', 'height: stretch; min-height: max-content', null, '', '60 30 60', 'all'],
  ['display: flex; height: 60px', 'height: 100%; min-height: max-content', null, '', '60 30 60', 'all'],
  ['display: flex', 'height: 60px; min-height: max-content', null, '', '60 30 60', 'all'],
  ['display: flex', 'min-height: max-content', null, '<div style="height:60px;width:10px"></div>', '60 30 60', 'all'],
  ['display: flex; height: 60px; align-items: baseline', 'min-height: max-content', null, '', '60 40 60', 'all'],
  ['display: flex; height: 60px; align-items: start', 'min-height: max-content', null, '', '60 40 60', 'all'],
  ['display: flex; height: 60px', 'display: flex; flex-direction: column; min-height: max-content', '<p style="flex:none">aa aa bb bb</p>x x', '', '60 30 60', 'all'],
  ['display: grid; height: 20px; grid-template-rows: 100%', 'max-height: max-content', null, '', '20 10 20', 'all'],
  ['display: grid; height: 20px; grid-template-rows: 100%', 'max-height: fit-content', null, '', '20 10 20', 'all'],
  ['display: grid; height: 20px; grid-template-rows: 100%', 'max-height: min-content', null, '', '20 10 20', 'all'],
  ['display: grid; height: 20px; grid-template-rows: 100%', 'min-height: max-content', null, '', '30 10 20'],
  ['display: grid; height: 20px; grid-template-rows: 100%', 'min-height: fit-content', null, '', '30 10 20'],
  ['display: grid; height: 20px; grid-template-rows: 100%', 'min-height: min-content', null, '', '30 10 20'],
  ['display: grid; height: 20px; grid-template-rows: 100%', 'min-height: auto', null, '', '20 10 20', 'all'],
  ['display: grid; height: 20px; grid-template-rows: 100%', 'min-height: 0', null, '', '20 10 20', 'all'],
  ['display: grid; height: 60px; grid-template-rows: 100%', 'max-height: max-content', null, '', '50 30 60'],
  ['display: grid; height: 60px; grid-template-rows: 100%', 'max-height: fit-content', null, '', '50 30 60'],
  ['display: grid; height: 60px; grid-template-rows: 100%', 'max-height: min-content', null, '', '50 30 60'],
  ['display: grid; height: 60px; grid-template-rows: 100%', 'min-height: max-content', null, '', '60 30 60', 'all'],
  ['display: grid; height: 60px; grid-template-rows: 100%', 'min-height: fit-content', null, '', '60 30 60', 'all'],
  ['display: grid; height: 60px; grid-template-rows: 100%', 'min-height: min-content', null, '', '60 30 60', 'all'],
  ['display: grid; height: 60px; grid-template-rows: 100%', 'min-height: auto', null, '', '60 30 60', 'all'],
  ['display: grid; height: 60px; grid-template-rows: 100%', 'min-height: 0', null, '', '60 30 60', 'all'],
  ['display: grid; height: 200px; grid-template-rows: 100%', 'max-height: max-content', null, '', '120 100 200'],
  ['display: grid; height: 200px; grid-template-rows: 100%', 'max-height: fit-content', null, '', '120 100 200'],
  ['display: grid; height: 200px; grid-template-rows: 100%', 'max-height: min-content', null, '', '120 100 200'],
  ['display: grid; height: 200px; grid-template-rows: 100%', 'min-height: max-content', null, '', '200 100 200', 'all'],
  ['display: grid; height: 200px; grid-template-rows: 100%', 'min-height: fit-content', null, '', '200 100 200', 'all'],
  ['display: grid; height: 200px; grid-template-rows: 100%', 'min-height: min-content', null, '', '200 100 200', 'all'],
  ['display: grid; height: 200px; grid-template-rows: 100%', 'min-height: auto', null, '', '200 100 200', 'all'],
  ['display: grid; height: 200px; grid-template-rows: 100%', 'min-height: 0', null, '', '200 100 200', 'all'],
  ['display: grid; height: 60px', 'height: stretch; max-height: max-content', null, '', '50 30 60'],
  ['display: grid; height: 60px', 'height: 100%; max-height: max-content', null, '', '50 30 60'],
  ['display: grid', 'height: 60px; max-height: max-content', null, '', '50 30 50'],
  ['display: grid; grid-template-columns: auto auto', 'max-height: max-content', null, '<div style="height:60px;width:10px"></div>', '50 30 60'],
  ['display: grid; height: 60px; align-items: baseline; grid-template-rows: 100%', 'max-height: max-content', null, '', '60 40 60', 'all'],
  ['display: grid; height: 60px; align-items: start; grid-template-rows: 100%', 'max-height: max-content', null, '', '60 40 60', 'all'],
  ['display: grid; height: 60px', 'display: flex; flex-direction: column; max-height: max-content', '<p style="flex:none">aa aa bb bb</p>x x', '', '50 30 60'],
  ['display: grid; height: 60px', 'height: stretch; min-height: max-content', null, '', '60 30 60', 'all'],
  ['display: grid; height: 60px', 'height: 100%; min-height: max-content', null, '', '60 30 60', 'all'],
  ['display: grid', 'height: 60px; min-height: max-content', null, '', '60 30 60', 'all'],
  ['display: grid; grid-template-columns: auto auto', 'min-height: max-content', null, '<div style="height:60px;width:10px"></div>', '60 30 60', 'all'],
  ['display: grid; height: 60px; align-items: baseline; grid-template-rows: 100%', 'min-height: max-content', null, '', '60 40 60', 'all'],
  ['display: grid; height: 60px; align-items: start; grid-template-rows: 100%', 'min-height: max-content', null, '', '60 40 60', 'all'],
  ['display: grid; height: 60px', 'display: flex; flex-direction: column; min-height: max-content', '<p style="flex:none">aa aa bb bb</p>x x', '', '60 30 60', 'all'],
  ['display: flex; height: 60px; flex-wrap: wrap-reverse', 'max-height: max-content', null, '', '50 30 60'],
  ['display: flex; height: 120px; flex-wrap: wrap; width: 50px', 'max-height: max-content', null, '<div style="width:50px"></div>', '65 45 120'],
  ['display: flex; height: 80px', 'max-height: max-content; box-sizing: border-box; padding: 5px 0; border: solid; border-width: 3px 0', null, '', '68 32 80'],
  ['display: flex; height: 80px', 'max-height: max-content; margin: 7px 0 3px', null, '', '55 35 80'],
  ['display: grid; height: 80px; grid-template-rows: 100%', 'max-height: max-content; margin: 7px 0 3px', null, '', '55 35 80'],
  ['display: flex; height: 60px', 'max-height: max-content; min-height: 55px', null, '', '55 30 60'],
  ['display: flex; height: 20px', 'min-height: max-content; max-height: 25px', null, '', '30 10 20'],
  ['display: flex; height: 60px', 'max-height: max-content', '<p style="height:100%">aa</p>', '', '60 60 60'],
  ['display: grid; height: 60px; grid-template-rows: 100%', 'max-height: max-content', '<p style="height:100%">aa</p>', '', '60 60 60', 'all'],
  ['display: flex; height: 60px', 'max-height: max-content', '<div style="height:100%"><p>aa aa</p></div>x x', '', '60 30 60'],
  ['display: flex; height: 60px', 'display: grid; max-height: max-content', '<p>aa</p><b>x</b>', '', '60 15 60'],
  ['display: flex; height: 20px', 'display: flex; flex-direction: column; min-height: max-content', '<p style="flex:none">aa aa bb bb</p>x x', '', '30 10 20'],
  ['display: flex; height: 60px', 'max-height: max-content', null, '<div style="width:50px;max-height:max-content"><p>aa</p>x</div>', '50 30 60'],
  ['display: flex; height: 60px', 'max-height: max-content; overflow: auto', null, '', '50 30 60'],
  ['display: grid; grid-template-rows: auto', 'max-height: max-content', null, '', '50 30 60'],
  ['display: flex', 'max-height: max-content', null, '', '50 30 60'],
];
globalThis.heldRows = () => {
  const wrong = [];
  const style = document.head.appendChild(document.createElement('style'));
  style.textContent = '.held { font: 10px/20px Ahem; position: absolute; top: 0; left: 0; width: 200px } .held p { margin: 0; height: 50% } .held b { font-weight: 400 }';
  for (const [container, item, inner, behind, wanted] of heldRowsOf) {
    const box = document.body.appendChild(document.createElement('div'));
    box.className = 'held';
    box.style.cssText = container;
    box.innerHTML = `<div style="width: 50px; ${item}">${inner ?? '<p>aa aa bb bb</p>x x'}</div>${behind}`;
    const is = [box.firstChild.offsetHeight, box.querySelector('p').offsetHeight, box.offsetHeight].join(' ');
    // And so it is after a change around it that comes back.
    box.style.height = '37px';
    box.offsetHeight;
    box.style.cssText = container;
    const again = [box.firstChild.offsetHeight, box.querySelector('p').offsetHeight, box.offsetHeight].join(' ');
    if (is !== wanted || again !== wanted) wrong.push(`${container} | ${item} | ${inner ?? ''}: ${is}, again ${again}, not ${wanted}`);
    box.remove();
  }
  return wrong.length === 0 ? 'ok' : wrong.length + ' of ' + heldRowsOf.length + '\n' + wrong.join('\n');
};
