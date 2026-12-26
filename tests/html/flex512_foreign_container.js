// A foreignObject whose style says `container-type` is no size container (CSS Contain 3 3.1, nothing in a drawing has a box that could be one): what its ::before
// says of a container is of the drawing, once that is one, and of what the drawing is in before. (tests/html/flex512_foreign_container_test.zig.)
globalThis.foreignContainer = () => {
  document.body.innerHTML = `<style>#shown::before { content: 'X'; display: block; width: 50cqw }</style>
    <div id=outer style="container-type: inline-size; width: 400px"><svg id=drawing width=200 height=50 style="display: block">
    <foreignObject id=shown width=400 height=50 style="container-type: size"></foreignObject></svg></div><p id=beside style="height: 10px; margin: 0"></p>`;
  const width = () => getComputedStyle(shown, '::before').width;
  const said = [width()];
  // Something in no container changes too, so that what is in one is laid out after it.
  beside.style.height = '20px';
  shown.style.lineHeight = '20px';
  drawing.style.containerType = 'inline-size';
  said.push(width());
  drawing.style.containerType = '';
  shown.style.lineHeight = '10px';
  said.push(width());
  return said.join(' ');
};
// A drawing in a size container is asked what it shows before the change of its own style is read, where something in no container changed too: it is as wide as
// that says all the same. (A rule's change, which only the style tells of: an attribute has the drawing's box made again.)
globalThis.drawingInContainer = () => {
  document.body.innerHTML = `<style>#drawing { display: block; width: 200px; height: 50px }</style><div style="container-type: inline-size; width: 400px"><svg id=drawing>
    <foreignObject id=shown width=100 height=50></foreignObject></svg></div><p id=beside style="height: 10px; margin: 0"></p>`;
  const width = () => drawing.getBoundingClientRect().width;
  const said = [width()];
  beside.style.height = '20px';
  document.querySelector('style').sheet.cssRules[0].style.width = '300px';
  said.push(width());
  return said.join(' ');
};
