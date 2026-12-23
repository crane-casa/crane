//! Lane evt657 round 15 (GitHub #931): click() at a control that a disabled
//! fieldset disables.
//!
//! HTML 6.5, click() step 1: "If this element is a form control that is
//! disabled, then return." A control is disabled by its own attribute, or by
//! a disabled fieldset it is in, but for that fieldset's first legend (HTML
//! 4.10.18.5). click() looked at the attribute alone, so the handlers of a
//! button in a disabled fieldset ran and a checkbox there was toggled.
//!
//! Chrome 160 answers the page below as it stands here, and Firefox 162 the
//! built-in controls of it (asked 2026-12-23). WebKit's code returns first
//! thing for such a control (dom/SimulatedClick.cpp simulateClick).

const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

const start =
    \\document.body.innerHTML = `
    \\  <fieldset disabled>
    \\    <legend><button id=first>l</button><fieldset><input id=deep type=checkbox></fieldset></legend>
    \\    <legend><button id=second>s</button></legend>
    \\    <button id=button>b</button><input id=box type=checkbox><select id=select></select><textarea id=area></textarea>
    \\    <div><fieldset><p><button id=nested>n</button></p></fieldset></div>
    \\    <object id=object></object><p id=plain>p</p>
    \\  </fieldset>
    \\  <fieldset><button id=open>o</button><button id=own disabled>d</button></fieldset>`;
    \\customElements.define('x-control', class extends HTMLElement { static formAssociated = true; });
    \\customElements.define('x-plain', class extends HTMLElement {});
    \\for (const name of ['x-control', 'x-plain']) document.querySelector('fieldset').append(Object.assign(document.createElement(name), { id: name }));
    \\/// How often a click() at each is heard there.
    \\globalThis.heard = (ids) => ids.map((id) => { const e = document.getElementById(id); let n = 0; const hear = () => n++; e.addEventListener('click', hear); e.click(); e.removeEventListener('click', hear); return id + n; }).join(' ');
    \\'ok'
;

test "evt657 r15: click() does nothing at a control that a disabled fieldset disables, and any other hears it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(start);
    try fixture.expectOk("(() => { const got = heard(['button', 'box', 'select', 'area', 'nested', 'second', 'x-control', 'own']); return got === 'button0 box0 select0 area0 nested0 second0 x-control0 own0' && !box.checked ? 'ok' : got; })()");
    try fixture.expectOk("(() => { const got = heard(['first', 'deep', 'open', 'object', 'plain', 'x-plain']); return got === 'first1 deep1 open1 object1 plain1 x-plain1' && deep.checked ? 'ok' : got; })()");
    // An event that a page sends there is no click() of its own, and one
    // comes to the control again once the fieldset is not disabled.
    try fixture.expectOk("(() => { let n = 0; button.onclick = () => n++; button.dispatchEvent(new MouseEvent('click')); document.querySelector('fieldset').disabled = false; button.click(); box.click(); return n === 2 && box.checked ? 'ok' : 'n=' + n; })()");
}
