// An element whose `content` is a picture is a replaced element, whose "normal contents are suppressed" (CSS Content 3 1.1; GitHub #1437): what is read of its text, and which
// elements show one. (tests/html/sel667_content_pictures_test.zig. In a browser with WPT's Ahem.)
//
// Chrome 160, Firefox 162 and Safari 27.3 have all of these but where a row says otherwise, and Safari has one line more for the paragraph.
const DRAWING = `url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='77' height='33'/%3E")`;
// [an element with something in it, innerText of what it is in, its own]
globalThis.contentTexts = [
  ['a<span class=p>bb</span>c', 'ac', ''],
  ['a <span class=p>bb</span> c', 'a  c', ''],
  ['a <img> c', 'a  c', null],
  ['a<span class=p>b<i>b</i><p>c</p></span>c', 'ac', ''],
  ['a<span class=p style="display: block">bb</span>c', 'a\nc', ''],
  ['a <span class=p style="display: inline-block">bb</span> c', 'a  c', ''],
  ['a <span class=p style="display: inline-flex">bb</span> c', 'a  c', ''],
  ['a<div class=p>bb</div>c', 'a\nc', ''],
  ['a<div class=p style="display: flex"><i>b</i><i>b</i></div>c', 'a\nc', ''],
  ['a<p class=p>bb</p>c', 'a\n\nc', ''],
  ['a<ul class=p><li>b<li>b</ul>c', 'a\nc', ''],
  ['a<ul><li class=p>b<li>b</ul>c', 'a\nb\nc', ''],
  ['a<table class=p><tr><td>b</table>c', 'a\nc', ''],
  ['a<table><tr class=p><td>b<tr><td>d</table>c', null, ''],
  ['a<ruby class=p>b<rt>d</ruby>c', 'ac', ''],
  ['a<details open class=p><summary>b</summary>d</details>c', 'a\nc', ''],
  // Said of one that shows none.
  ['a<b class=p style="display: contents">b<i>d</i></b>c', 'abdc', 'bd'],
  ['a<b class=p style="content: none">bb</b>c', 'abbc', 'bb'],
  ['a<b class=p style="content: \'x\'">bb</b>c', 'abbc', 'bb'],
  ['a<b class=p style="visibility: hidden">bb</b>c', 'ac', ''],
  // Of one that did not come, and of a gradient.
  ['a<b style="content: url(no.png)">bb</b>c', 'ac', ''],
  ['a<b style="content: linear-gradient(red, blue)">bb</b>c', 'ac', ''],
];
// Which elements show it, 77 by 33 px in the box that they have, and which are as they are without it.
globalThis.contentShown = [
  ['span', 'yes'], ['div', 'yes'], ['img', 'yes'], ['object', 'yes'], ['li', 'yes'], ['table', 'yes'], ['td', 'yes'], ['legend', 'yes'], ['summary', 'yes'], ['details', 'yes'], ['ruby', 'yes'],
  ['canvas', 'no'], ['audio controls', 'no'], ['iframe', 'no'], ['svg', 'no'], ['textarea', 'no'], ['select', 'no'], ['fieldset', 'no'], ['meter', 'no'], ['progress', 'no'], ['input', 'no'],
  ['input type=range', 'no'], ['input type=color', 'no'], ['input type=file', 'no'], ['input type=button value=b', 'no'],
  // One of the three shows it, or two: a button Firefox, a box to tick Chrome, a date Chrome and Safari, a picture's button Chrome and Firefox.
  ['input type=image', 'some'], ['button', 'some'], ['input type=checkbox', 'some'], ['input type=date', 'some'],
];
const place = html => {
  const box = document.createElement('div');
  box.style.cssText = 'font: 10px/12px Ahem; width: 400px';
  box.innerHTML = html;
  document.body.append(box);
  return box;
};
globalThis.placeContents = () => {
  const style = document.createElement('style');
  style.textContent = `.p { content: ${DRAWING} }`;
  document.head.append(style);
  const shown = contentShown.map(([name, how]) => {
    const [one, other] = ['', 'p'].map(name_ => {
      const tag = name.split(' ')[0];
      const table = tag === 'td' ? `<table><tr><td class="${name_}">bb</table>` : `<${name} class="${name_}">bb</${tag}>`;
      return place(tag === 'summary' ? `<details open>${table}d</details>` : tag === 'legend' ? `<fieldset>${table}</fieldset>` : table).querySelector(tag);
    });
    return [name, how, one, other];
  });
  const texts = contentTexts.map(([html, around, own]) => [html, around, own, place(html)]);
  const laid = place('x<span class=p style="display: contents">Our <i>name</i></span>x');
  globalThis.contentsOff = () => {
    const wrong = [];
    for (const [name, how, one, other] of shown) {
      const inner = ['Left', 'Right'].reduce((width, side) => width - parseFloat(getComputedStyle(other)['border' + side + 'Width']) - parseFloat(getComputedStyle(other)['padding' + side]),
        other.getBoundingClientRect().width);
      const is = inner === 77 ? 'yes' : other.offsetWidth === one.offsetWidth && other.getBoundingClientRect().height === one.getBoundingClientRect().height ? 'no' : 'otherwise';
      if (how === 'some' ? is === 'otherwise' : is !== how) wrong.push(`<${name}> shows it: ${is}, ${inner}`);
    }
    for (const [html, around, own, box] of texts) {
      const one = box.children[0].tagName === 'IMG' ? null : box.querySelector('.p') ?? box.querySelector('b');
      if (around !== null && box.innerText !== around) wrong.push(`${html}: around it ${JSON.stringify(box.innerText)}, not ${JSON.stringify(around)}`);
      if (one && one.innerText !== own) wrong.push(`${html}: its own ${JSON.stringify(one.innerText)}, not ${JSON.stringify(own)}`);
      if (one && one.textContent === '') wrong.push(`${html}: nothing in it`);
    }
    // One that is no box has no room for a picture, and what is in it stands where it is without one.
    const at = Math.round(laid.querySelector('i').getBoundingClientRect().left - laid.getBoundingClientRect().left);
    if (at !== 50) wrong.push(`display: contents: at ${at}, not 50`);
    // A page that takes it away again has the text.
    const last = place('a<span class=p>bb</span>c'), before = last.innerText;
    last.children[0].className = '';
    if (before !== 'ac' || last.innerText !== 'abbc') wrong.push(`taken away: ${before}, ${last.innerText}`);
    last.children[0].className = 'p';
    if (last.innerText !== 'ac') wrong.push(`and given again: ${last.innerText}`);
    return wrong.join('\n') || 'ok';
  };
  return shown.length + texts.length;
};
// Of a selection: Chrome and Safari; Firefox has the text of the element in it.
globalThis.contentSelected = () => {
  const box = place('a<span class=p>bb</span>c'), selection = getSelection(), out = [];
  selection.selectAllChildren(box);
  out.push(selection.toString());
  selection.selectAllChildren(box.children[0]);
  out.push(selection.toString());
  return JSON.stringify(out);
};
