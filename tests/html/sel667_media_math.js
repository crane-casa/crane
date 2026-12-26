// A math function in a media query (GitHub #1516; Media Queries 5 1.3, CSS Values 4 10): each of these is true up to the window's own size and false past it, as in Chrome 160 and
// Firefox 162, for a script, in a rule, in an attribute of a style sheet, and in what chooses a picture.
// (tests/html/sel667_media_math_test.zig; a browser runs it as it stands, in a window that is 200 px wide or more.)
// (Of two pictures that need no network Chrome takes the larger one whatever `sizes` says, so its answer there is `no` throughout; Firefox's is as it stands here.)
globalThis.mediaMath = () => {
  const wide = innerWidth, rem = wide / 16;
  return [
    [`(width >= calc(${rem - 1}rem + 16px))`, true], [`(width >= calc(${rem - 1}rem + 17px))`, false],
    [`(max-width: calc(${rem}rem + .02px))`, true], [`(max-width: calc(${rem}rem - .02px))`, false],
    ['(width >= calc(1rem * 2 + (1rem + 2rem) * 2))', true], [`(width >= calc(1rem * 2 + (${rem}rem + 2rem) * 2))`, false],
    ['(width >= calc(50vw + 10px))', true], ['(width >= calc(100vw + 1px))', false],
    ['(width >= max(10px, 1rem))', true], [`(width >= clamp(1px, ${rem + 1}em, ${wide + 1}px))`, false],
    ['(width >= calc(1rem * 1rem))', false], ['not (width >= calc(1rem + 1%))', false],
  ];
};
globalThis.mediaMathSays = async () => {
  const wrong = [], box = document.createElement('div'), sheet = document.createElement('style'), whole = document.createElement('style'); document.body.append(box); document.head.append(sheet, whole);
  const yes = 'data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7', no = yes + '#no';
  whole.textContent = 'div { height: 30px }';
  for (const [query, expected] of mediaMath()) {
    const say = (where, got) => { if (got !== expected) wrong.push(`${where} ${query}: ${got}`); };
    say('matchMedia', matchMedia(query).matches);
    sheet.textContent = `div { width: 10px } @media ${query} { div { width: 20px } }`; whole.media = query;
    const style = getComputedStyle(box); say('@media', style.width === '20px'); say('<style media>', style.height === '30px');
    const picture = document.createElement('picture'); picture.innerHTML = `<source media="${query}" srcset="${yes}"><img src="${no}">`; document.body.append(picture);
    const sized = new Image(), there = (image) => new Promise((then) => { image.onload = image.onerror = then; }), both = [there(picture.lastChild), there(sized)];
    sized.sizes = `${query} 10px, 1000px`; sized.srcset = `${yes} 10w, ${no} 1000w`;
    await Promise.all(both);
    say('<source media>', picture.lastChild.currentSrc === yes); say('sizes', sized.currentSrc === yes); picture.remove();
  }
  for (const e of [box, sheet, whole]) e.remove();
  return wrong.join('\n') || 'ok';
};
// What hears of a window of another size: a rule and a list of queries, beside one that says the same in px.
globalThis.mediaMathWatches = () => {
  const sheet = document.createElement('style'), box = document.createElement('p'); document.head.append(sheet); document.body.append(box);
  sheet.textContent = 'p { width: 10px } @media (width >= calc(1rem * 40)) { p { width: 20px } } @media (min-width: 640px) { p { height: 20px } }';
  const heard = [], plain = [], math = matchMedia('(width >= calc(1rem * 40))'), px = matchMedia('(min-width: 640px)');
  math.onchange = (e) => heard.push(e.matches); px.onchange = (e) => plain.push(e.matches);
  globalThis.mediaMathHeard = () => { const s = getComputedStyle(box); return `${innerWidth}: ${s.width} ${s.height} ${math.matches} ${px.matches} [${heard}] [${plain}]`; };
};
