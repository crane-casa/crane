// How large a picture is that has a ratio and no size of its own - an SVG with a viewBox alone - by the least and the largest size that the page gives it, in a box that is as wide as what is in it
// and in one that is not (CSS 2 10.3.2, 10.4; GitHub #1405). Such a picture asks for no width, so the limits alone make it.
// (tests/html/sel667_picture_limits_test.zig; a browser runs it as it stands: `pictureLimits()`, and `pictureLimitsSaid()` when the pictures are there.)
globalThis.pictureBoxes = ['display: block', 'display: flex', 'display: flex; align-items: start', 'display: flex; flex-direction: column', 'display: flex; flex-direction: column; align-items: start', 'display: inline-flex', 'display: inline-block', 'display: flex; width: max-content', 'display: flow-root; width: min-content', 'float: left', 'position: absolute'];
globalThis.pictureStyles = ['', 'height: 30px', 'min-height: 30px', 'min-width: 30px', 'max-height: 30px', 'max-width: 30px', 'min-width: 30px; min-height: 30px', 'min-width: 90px; min-height: 30px', 'min-height: 30px; max-width: 40px', 'min-width: 40px; max-height: 10px', 'min-height: 30px; max-height: 20px', 'min-height: 30px; padding: 5px; box-sizing: border-box', 'min-height: 30px; aspect-ratio: 3', 'min-height: 20%'];
globalThis.pictureLimits = () => {
  const drawing = `data:image/svg+xml,${encodeURIComponent('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 100"></svg>')}`;
  document.body.innerHTML = pictureBoxes.map((box) => pictureStyles.map((style) => `<section style="width: 600px; height: 400px; position: relative; font: 16px/18px serif"><div style="${box}"><img style="${style}" src="${drawing}"></div></section>`).join('')).join('');
};
// For each kind of box, the size of the picture with each style.
globalThis.pictureLimitsSaid = () => { const all = [...document.images].map((i) => { const r = i.getBoundingClientRect(); return `${Math.round(r.width * 10) / 10}x${Math.round(r.height * 10) / 10}`; }); return pictureBoxes.map((box, k) => `${box}: ${all.slice(k * pictureStyles.length, (k + 1) * pictureStyles.length).join(' ')}`).join('\n'); };
