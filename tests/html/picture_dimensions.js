// Which element an image has its width, its height and its shape from: the source of its picture that names its image, where that
// has a width or a height, and else itself (HTML 4.8.4.3.9 "update the source set", steps 4.1 and 5.12, and 15.4.3). For
// picture_dimensions_test.zig, and for any browser: `table()` and `wander(seed, steps)`.
(() => {
  const gif = 'data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7';
  const host = document.createElement('div');
  document.body.append(host);
  // (An image that is not rendered says what its style has, and nothing of the image that came.)
  document.head.append(Object.assign(document.createElement('style'), { textContent: '.off img { display: none } .ten img { width: 10px }' }));
  const say = (image) => { const style = getComputedStyle(image); return `${style.width} ${style.height} ${style.aspectRatio}`; };
  const source = (more) => `<source srcset="${gif}" ${more}>`;
  const image = (more = 'width=25 height=25') => `<img src="${gif}" ${more}>`;

  globalThis.table = () => {
    const lines = [];
    // What the image says at once, and after each change, in the same task.
    const row = (name, inside, ...changes) => {
      host.className = 'off'; host.innerHTML = `<picture>${inside}</picture><picture>${source('width=7 height=9')}</picture>`;
      const [picture, other] = host.children, shown = [...picture.querySelectorAll('img')].pop(), first = picture.querySelector('source'), said = [say(shown)];
      for (const change of changes) { change(first, shown, picture, other); said.push(say(shown)); }
      lines.push(`${name} | ${said.join(' | ')}`);
    };
    const wide = 'width=88 height=31';
    row('the source has both', source(wide) + image());
    row('a width alone', source('width=88') + image());
    row('a height alone', source('height=31') + image());
    row('neither', source('') + image());
    row('the image has none', source(wide) + image(''));
    row('percentages', source('width=50% height=100%') + image());
    row('one percentage', source('width=50% height=31') + image());
    row('one that is no number', source('width=x height=31') + image());
    row('what stands behind a number', source('width=88abc height=31.5px') + image());
    row('nothing', source('width=0 height=0') + image());
    row('the second is chosen', source('media="not all" width=1 height=2') + source(wide) + image());
    row('the first is chosen, and has none', source('') + source(wide) + image());
    row('a type that nobody knows', source('type=image/x-nothing width=1 height=2') + image());
    row('no address', `<source width=1 height=2>${image()}`);
    row('an empty one', `<source srcset="" width=1 height=2>${image()}`);
    row('behind the image', image() + source(wide));
    row('in a span', `<span>${source(wide)}</span>${image()}`);
    row('behind another image', source(wide) + image('width=3 height=4') + image(), (first, shown) => shown.previousSibling.remove());
    row('its numbers change', source(wide) + image(), (first) => first.setAttribute('width', '60'), (first) => first.setAttribute('height', '30'), (first) => first.removeAttribute('width'), (first) => first.removeAttribute('height'), (first) => { first.width = 5; });
    row('the image\'s change', source(wide) + image(), (first, shown) => { shown.width = 77; }, (first) => first.remove(), (first, shown) => { shown.width = 78; });
    row('it goes, and comes back', source(wide) + image(), (first) => first.remove(), (first, shown, picture) => picture.prepend(first), (first, shown, picture) => picture.append(first), (first, shown) => shown.before(first));
    row('another one comes before it', source(wide) + image(), (first) => { const one = first.cloneNode(); one.width = 5; first.before(one); }, (first) => first.previousSibling.remove());
    row('it is not chosen any more', source(wide) + image(), (first) => { first.media = 'not all'; }, (first) => { first.media = 'all'; }, (first) => { first.type = 'image/x-nothing'; }, (first) => { first.type = ''; }, (first) => { first.srcset = ''; }, (first, shown) => { first.srcset = shown.src; });
    row('the image goes to another picture', source(wide) + image(), (first, shown, picture, other) => other.append(shown), (first, shown, picture) => picture.append(shown), (first, shown) => host.append(shown), (first, shown, picture) => picture.append(shown));
    row('the whole picture moves', source(wide) + image(), (first, shown, picture) => host.append(picture), (first, shown, picture) => { picture.remove(); document.body.append(picture); }, (first, shown, picture) => host.append(picture));
    row('in a shadow tree', image(), (first, shown, picture) => { const box = document.createElement('p'); host.append(box); box.attachShadow({ mode: 'open' }).innerHTML = `<style>img { display: none }</style><picture>${source(wide)}</picture>`; box.shadowRoot.lastChild.append(shown); }, (first, shown) => { shown.previousSibling.width = 5; });
    // Two whose own attributes and rules are the same.
    host.innerHTML = `<picture>${source(wide)}${image()}</picture><picture>${source('width=60 height=30')}${image()}</picture><picture>${image()}</picture>`;
    lines.push(`side by side | ${[...host.querySelectorAll('img')].map(say).join(' | ')}`);
    host.className = 'off ten';
    lines.push(`a rule of the page | ${[...host.querySelectorAll('img')].map(say).join(' | ')}`);
    // The box of an image that does not come until somebody scrolls to it.
    host.className = '';
    host.innerHTML = `<div style="height:50000px"></div><picture><source srcset="late.png?1" ${wide}><img loading=lazy src="late.png?2" width=25 height=25></picture><picture><source srcset="late.png?3" ${wide}><img loading=lazy src="late.png?4" width=25 height=25 style="width:176px;height:auto"></picture>`;
    lines.push(`a box | ${[...host.querySelectorAll('img')].map((one) => `${one.offsetWidth} by ${one.offsetHeight}`).join(' | ')}`);
    host.innerHTML = '';
    return lines.join('\n');
  };

  // Pictures changed at random, and what each image says held against the text of the specification, as it reads on the tree of that moment.
  // (Three browsers differ from it in one thing: `itsOwnShape`, where a number of the source is a percentage and it has both, the image keeps the shape
  // that its own two numbers make, which are another picture's. For asking them.)
  globalThis.wander = (seed, steps, itsOwnShape = false) => {
    let x = (seed >>> 0) || 1;
    const random = (n) => { x ^= x << 13; x >>>= 0; x ^= x >>> 17; x ^= x << 5; x >>>= 0; return x % n; }, one = (list) => list[random(list.length)];
    const number = [null, '40', '7', '0', '12.5', '300', '50%'], values = { width: number, height: number, media: [null, 'all', 'not all', '(min-width: 1px)', '(max-width: 1px)'], type: [null, 'image/gif', 'image/x-nothing'], srcset: [null, '', gif, `${gif} 2x`], sizes: [null, '10px'], class: [null, 'a'] };
    const change = (element, name) => { const value = one(values[name]); value === null ? element.removeAttribute(name) : element.setAttribute(name, value); };
    const newSource = () => { const made = document.createElement('source'); made.setAttribute('srcset', gif); change(made, 'width'); change(made, 'height'); if (!random(3)) change(made, 'media'); return made; };
    const newImage = () => { const made = document.createElement('img'); if (random(2)) made.src = gif; change(made, 'width'); change(made, 'height'); return made; };
    host.className = 'off'; host.innerHTML = '<picture></picture><picture></picture><div></div>';
    const places = [...host.children], images = [];
    for (const place of places) for (let n = 0; n < 3; n++) { place.append(newSource()); if (n) { const made = newImage(); images.push(made); place.append(made); } }
    const from = (shown) => {
      if (!shown.parentNode || shown.parentNode.localName !== 'picture') return shown;
      for (let at = shown.parentNode.firstChild; at !== shown; at = at.nextSibling) {
        if (at.localName !== 'source' || !at.getAttribute('srcset')) continue;
        if (at.hasAttribute('media') && !matchMedia(at.getAttribute('media')).matches) continue;
        if (at.getAttribute('type') === 'image/x-nothing') continue;
        return at.hasAttribute('width') || at.hasAttribute('height') ? at : shown;
      }
      return shown;
    };
    const length = (value) => value === null ? 'auto' : value.endsWith('%') ? value : `${value}px`;
    const shape = (w, h) => w === null || h === null || w.endsWith('%') || h.endsWith('%') ? 'auto' : `auto ${w} / ${h}`;
    const wanted = (shown) => {
      const its = from(shown), w = its.getAttribute('width'), h = its.getAttribute('height');
      return `${length(w)} ${length(h)} ${itsOwnShape && w !== null && h !== null && shape(w, h) === 'auto' ? shape(shown.getAttribute('width'), shown.getAttribute('height')) : shape(w, h)}`;
    };
    const did = [];
    const acts = {
      'a source has another attribute': () => { const all = host.querySelectorAll('source'); if (all.length) change(one([...all]), one(['width', 'height', 'width', 'height', 'media', 'type', 'srcset', 'sizes', 'class'])); },
      'an image has another attribute': () => change(one(images), one(['width', 'height', 'class', 'sizes'])),
      'a source goes': () => { const all = host.querySelectorAll('source'); if (all.length > 4) one([...all]).remove(); },
      'a source comes': () => { const place = one(places); place.insertBefore(newSource(), one([...place.childNodes, null])); },
      'a source moves': () => { const all = host.querySelectorAll('source'), place = one(places); if (all.length) { const moved = one([...all]); place.insertBefore(moved, one([...place.childNodes, null].filter((n) => n !== moved))); } },
      'an image moves': () => { const place = one(places), moved = one(images); place.insertBefore(moved, one([...place.childNodes, null].filter((n) => n !== moved))); },
      'a picture is written again': () => { const place = one(places); for (const n of [...place.children]) if (images.includes(n)) host.lastChild.append(n); place.innerHTML = `${source('width=3 height=4')}<b></b>${source('')}`; },
      'nothing': () => {},
    };
    for (let step = 0; step < steps; step++) {
      const act = one(Object.keys(acts)); did.push(act); acts[act]();
      // (Now and then nobody looks, and the next change finds styles that nobody asked for.)
      if (random(4)) for (const shown of images) if (shown.isConnected) { const is = say(shown), want = wanted(shown); if (is !== want) return `step ${step}, ${did.slice(-4).join(', ')}: ${is}, not ${want}: ${shown.parentNode.outerHTML.replaceAll(gif, 'gif')}`; }
    }
    host.innerHTML = '';
    return 'as it is written';
  };
})();
