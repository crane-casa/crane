# Testing: Ask the browser which font it took before you write down its numbers

**Date**: 2026-12-26
**Lesson**: A page that names a test font is laid out in another one where that did not arrive, and nothing says so but the numbers.

**Why**: `font-family: Ahem` with a style sheet's `@font-face` is a wish. Where the file is not loaded when the page is read, or the browser's build has no such font, the next font of the list takes its place, and every box is there and has a size. The sizes are wrong, and look like the browser's own way.

**What Happened**: 1,043 pages with columns were asked of three browsers for the figures in the tests' comments: which of them agree. WebKit differed from the two others on far more pages than its engine explains. Its letters were 6.85 px wide where Ahem's are 10: the style sheet's font had come in Chrome and in Firefox, and not there. Lines wrapped elsewhere, and columns with them. All of its numbers had to be asked again.

**Fix**: Load the font by a script, wait for it, and measure before the first page:

```js
const font = new FontFace('Ahem', 'url(Ahem.ttf)');
await font.load();            // throws where the file does not come
document.fonts.add(font);
await document.fonts.ready;
// A letter of 10 px, or no page is asked.
```

**Takeaway**: **Put a letter's width into every list of answers, and look at it before the first number is compared: an answer in another font is not a browser's opinion.**
