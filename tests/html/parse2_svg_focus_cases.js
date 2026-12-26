// What of a drawing can have the focus (SVG 2 15.7: "A non-rendered element can never receive focus"). Each row is an svg element's content, whose element X
// is asked. Chrome 159 and Firefox 162 say the same (wpt-results/lanes/parse2/evidence/svg-focus-chrome-firefox.txt), but of a child that a `switch` does not
// choose, which has the focus in Firefox.
const H = 'xmlns="http://www.w3.org/1999/xhtml"', S = 'xmlns="http://www.w3.org/2000/svg"', X = 'id="X" tabindex="0"', rect = `<rect ${X} width="9" height="9"/>`, div = `<div ${H} ${X}>1</div>`;
const drawn = {
  'a rect': rect, 'a rect with no size': `<rect ${X}/>`, 'a g': `<g ${X}><rect width="9" height="9"/></g>`, 'a g with nothing in it': `<g ${X}/>`,
  'an a': '<a id="X" href="#x"><rect width="9" height="9"/></a>', 'an a with nothing in it': '<a id="X" href="#x"/>', 'an image': `<image ${X} width="9" height="9"/>`,
  'a text': `<text ${X}>1</text>`, 'a tspan': `<text>1<tspan ${X}>2</tspan></text>`, 'an a in a text': `<text>1<a ${X}>2</a></text>`,
  'a tspan in an a in a text': `<text>1<a><tspan ${X}>2</tspan></a></text>`, 'a textPath': `<path id="p" d="M 0 0 L 90 9"/><text><textPath ${X} href="#p">2</textPath></text>`,
  'an svg element in it': `<svg ${X}/>`, 'a rect in an svg element in it': `<svg>${rect}</svg>`, 'a rect in an svg element of no size': `<svg width="0" height="0">${rect}</svg>`,
  'a use element': `<defs><g id="t"/></defs><use ${X} href="#t"/>`, 'a switch': `<switch ${X}><g/></switch>`, 'the child that a switch chooses': `<switch><g systemLanguage="x-xl"/>${rect}<g/></switch>`,
  'a rect in a language of the user': `<rect ${X} systemLanguage="en"/>`, 'a rect in a g that is display: contents': `<g style="display: contents">${rect}</g>`,
  'a foreignObject': `<foreignObject ${X} width="9" height="9"/>`, 'a div in a foreignObject': `<foreignObject width="9" height="9">${div}</foreignObject>`,
  'a rect in an svg in a foreignObject': `<foreignObject width="9" height="9"><svg>${rect}</svg></foreignObject>`,
  'a rect in an svg in a div in a foreignObject': `<foreignObject width="9" height="9"><div ${H}><svg ${S}>${rect}</svg></div></foreignObject>`,
};
const away = {
  'a rect in an element of no name of SVG': `<whatever>${rect}</whatever>`, 'a rect that is display: contents': `<rect ${X} style="display: contents"/>`, 'a g that is display: contents': `<g ${X} style="display: contents"><rect width="9" height="9"/></g>`,
  'a rect in a g that is not visible': `<g style="visibility: hidden">${rect}</g>`, 'a rect whose language is not the user\'s': `<rect ${X} systemLanguage="x-xl"/>`, 'a rect whose list of languages is empty': `<rect ${X} systemLanguage=""/>`,
  'a rect whose list of extensions is empty': `<rect ${X} requiredExtensions=""/>`, 'a rect in a g whose condition fails': `<g requiredExtensions="x">${rect}</g>`,
  'a child of a switch whose condition fails': `<switch><g ${X} systemLanguage="x-xl"/><g/></switch>`, 'a child that a switch does not choose': `<switch><g/>${rect}</switch>`,
  'a shape in a shape': `<rect width="9" height="9">${rect}</rect>`, 'a g in a shape': `<path d="M 0 0 L 9 9"><g ${X}/></path>`, 'a tspan outside a text': `<g><tspan ${X}>1</tspan></g>`, 'a shape in a text': `<text>1${rect}</text>`, 'a text in a text': `<text>1<text ${X}>2</text></text>`,
  'an svg element in a defs': `<defs><svg ${X} width="9" height="9"/></defs>`, 'a link in a symbol': '<symbol><a id="X" href="#x"><rect width="9" height="9"/></a></symbol>', 'a text far down in a defs': `<defs><g><g><text ${X}>1</text></g></g></defs>`,
  'the content of a clipPath that is used': `<clipPath id="c">${rect}</clipPath><rect width="9" height="9" clip-path="url(#c)"/>`,
  'a div in a foreignObject in a defs': `<defs><foreignObject width="9" height="9">${div}</foreignObject></defs>`, 'a div in a foreignObject in a clipPath': `<clipPath><foreignObject width="9" height="9">${div}</foreignObject></clipPath>`,
  'a div in a foreignObject whose condition fails': `<foreignObject width="9" height="9" requiredExtensions="x">${div}</foreignObject>`, 'a rect in a foreignObject': `<foreignObject width="9" height="9">${rect}</foreignObject>`,
  'a rect in an svg in a div in a foreignObject in a defs': `<defs><foreignObject width="9" height="9"><div ${H}><svg ${S}>${rect}</svg></div></foreignObject></defs>`,
};
for (const name of ['defs', 'symbol', 'clipPath', 'mask', 'marker', 'pattern', 'linearGradient', 'radialGradient', 'filter', 'title', 'desc', 'metadata', 'style', 'view', 'whatever']) away['a ' + name] = `<${name} ${X}/>`;
for (const name of ['defs', 'symbol', 'clipPath', 'mask', 'marker', 'pattern']) away['a rect in a ' + name] = `<${name}>${rect}</${name}>`;
away['a stop'] = `<linearGradient><stop ${X}/></linearGradient>`, away['a filter primitive'] = `<filter><feFlood ${X}/></filter>`, away['a set'] = `<rect width="9" height="9"><set ${X} attributeName="x" to="1"/></rect>`;

globalThis.takes = (markup) => {
  const holder = document.body.appendChild(document.createElement('div'));
  const made = new DOMParser().parseFromString(`<svg ${S} width="300" height="200">${markup}</svg>`, 'image/svg+xml');
  holder.append(document.importNode(made.documentElement, true));
  const element = holder.querySelector('#X');
  element.focus();
  const has = document.activeElement === element;
  element.blur(), holder.remove();
  return has;
};
globalThis.wrong = () => [...Object.entries(drawn).filter(([, markup]) => !takes(markup)).map(([name]) => name + ' has not the focus'), ...Object.entries(away).filter(([, markup]) => takes(markup)).map(([name]) => name + ' has the focus')].join('\n');
