//! HTML 6.12.1, the popover target attributes (GitHub #224): a click on a
//! button, or on an input in the Button, Submit, Reset or Image state, shows
//! or hides the popover that popovertarget or popoverTargetElement names,
//! with the button as the source; and light dismiss (6.12.2) finds the
//! popover of a clicked button by the same steps.
const helpers = @import("edges_node_holders_helpers.zig");
const dom = @import("dom");
const html = @import("html");

/// What each page below starts with: `check(name, got, want)`, and `make(tag,
/// type)`, a button or an input of that type, in the body.
const prelude =
    \\globalThis.check = (name, got, want) => { if (got !== want) throw new Error(name + ': got ' + got + ', want ' + want); };
    \\globalThis.make = (tag, type) => { const e = document.createElement(tag); if (type) e.type = type; document.body.append(e); return e; };
    \\globalThis.kinds = [['button', ''], ['button', 'button'], ['button', 'submit'], ['button', 'reset'], ['input', 'button'], ['input', 'submit'], ['input', 'reset'], ['input', 'image']];
    \\globalThis.open = e => e.matches(':popover-open');
    \\globalThis.popover = (id, kind = 'auto') => { const p = document.createElement('div'); p.id = id; p.popover = kind; document.body.append(p); return p; };
;

fn openPage() !helpers.Page {
    const page = try helpers.Page.open();
    errdefer page.close();
    try page.run(prelude);
    return page;
}

fn byAttribute() !void {
    const page = try openPage();
    defer page.close();
    try page.run(
        \\const p = popover('p');
        \\const events = [];
        \\p.addEventListener('beforetoggle', e => events.push(e.oldState + '>' + e.newState + ':' + (e.source === globalThis.invoker)));
        \\for (const [tag, type] of kinds) {
        \\  const name = tag + '/' + type;
        \\  const b = globalThis.invoker = make(tag, type);
        \\  b.setAttribute('popovertarget', 'p');
        \\  events.length = 0;
        \\  b.click();
        \\  check(name + ', first click', open(p), true);
        \\  b.click();
        \\  check(name + ', second click', open(p), false);
        \\  check(name + ', events', events.join(), 'closed>open:true,open>closed:true');
        \\  b.remove();
        \\}
    );
}

test "a click on a popovertarget button shows its popover and the next one hides it, with the button as the source: button and the four button types of input" {
    try helpers.onFreshThread(byAttribute);
}

fn byElement() !void {
    const page = try openPage();
    defer page.close();
    try page.run(
        \\const p = popover(''), other = popover('other');
        \\p.removeAttribute('id');
        \\for (const [tag, type] of kinds) {
        \\  const name = tag + '/' + type;
        \\  const b = make(tag, type);
        \\  b.popoverTargetElement = p;
        \\  b.click();
        \\  check(name + ', the element it was given', open(p), true);
        \\  p.hidePopover();
        \\  // Writing the attribute forgets the element (HTML 2.6.1).
        \\  b.setAttribute('popovertarget', 'other');
        \\  b.click();
        \\  check(name + ', then the attribute: the element', open(p), false);
        \\  check(name + ', then the attribute: its ID', open(other), true);
        \\  other.hidePopover();
        \\  b.popoverTargetElement = null;
        \\  b.click();
        \\  check(name + ', then null', open(p) || open(other), false);
        \\  b.remove();
        \\}
    );
}

test "a click shows the popover that popoverTargetElement names, with no ID to look up" {
    try helpers.onFreshThread(byElement);
}

fn actions() !void {
    const page = try openPage();
    defer page.close();
    try page.run(
        \\const p = popover('p', 'manual');
        \\let events = 0;
        \\p.addEventListener('beforetoggle', () => events++);
        \\for (const [tag, type] of kinds) for (const [action, fromClosed, fromOpen] of [['show', true, true], ['hide', false, false], ['toggle', true, false], ['SHOW', true, true], ['bogus', true, false]]) {
        \\  const b = make(tag, type);
        \\  b.setAttribute('popovertarget', 'p');
        \\  b.setAttribute('popovertargetaction', action);
        \\  for (const [start, want] of [[false, fromClosed], [true, fromOpen]]) {
        \\    if (open(p) !== start) p.togglePopover();
        \\    events = 0;
        \\    b.click();
        \\    const name = tag + '/' + type + ', ' + action + ' from ' + (start ? 'open' : 'closed');
        \\    check(name, open(p), want);
        \\    // One that is so already is left alone: no event.
        \\    check(name + ', events', events, start === want ? 0 : 1);
        \\  }
        \\  b.remove();
        \\}
    );
}

test "popovertargetaction show only shows, hide only hides, and any other value toggles" {
    try helpers.onFreshThread(actions);
}

fn notATarget() !void {
    const page = try openPage();
    defer page.close();
    try page.run(
        \\const p = popover('p');
        \\// Disabled, by itself or by its fieldset; a listener that prevents the click; an input that is no button.
        \\for (const [tag, type] of kinds) {
        \\  const name = tag + '/' + type;
        \\  const b = make(tag, type);
        \\  b.setAttribute('popovertarget', 'p');
        \\  b.disabled = true;
        \\  b.click();
        \\  check(name + ', disabled', open(p), false);
        \\  b.disabled = false;
        \\  const set = document.createElement('fieldset');
        \\  set.disabled = true;
        \\  document.body.append(set);
        \\  set.append(b);
        \\  b.click();
        \\  b.dispatchEvent(new MouseEvent('click', {bubbles: true, cancelable: true}));
        \\  check(name + ', in a disabled fieldset', open(p), false);
        \\  document.body.append(b);
        \\  b.addEventListener('click', e => e.preventDefault(), {once: true});
        \\  b.click();
        \\  check(name + ', prevented', open(p), false);
        \\  // What it names is no popover, or no HTML element.
        \\  p.removeAttribute('popover');
        \\  b.click();
        \\  p.popover = 'auto';
        \\  check(name + ', no popover', open(p), false);
        \\  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
        \\  svg.setAttribute('popover', '');
        \\  document.body.append(svg);
        \\  b.popoverTargetElement = svg;
        \\  b.click();
        \\  svg.remove(); set.remove(); b.remove();
        \\}
        \\for (const type of ['text', 'checkbox', 'radio', 'hidden', 'range']) {
        \\  const i = make('input', type);
        \\  i.setAttribute('popovertarget', 'p');
        \\  i.click();
        \\  check('input/' + type, open(p), false);
        \\  i.remove();
        \\}
    );
}

test "a disabled button, a prevented click, an input that is no button and a target that is no popover show nothing" {
    try helpers.onFreshThread(notATarget);
}

fn formOwner() !void {
    const page = try openPage();
    defer page.close();
    try page.run(
        \\const p = popover('p');
        \\const form = document.createElement('form');
        \\document.body.append(form);
        \\const seen = [];
        \\form.addEventListener('submit', e => { e.preventDefault(); seen.push('submit'); });
        \\form.addEventListener('reset', () => seen.push('reset'));
        \\// With a form owner the form's own step is the button's; only type=button has none.
        \\for (const [tag, type, want] of [['button', '', 'submit'], ['button', 'submit', 'submit'], ['button', 'reset', 'reset'], ['input', 'submit', 'submit'], ['input', 'image', 'submit'], ['input', 'reset', 'reset'], ['button', 'button', ''], ['input', 'button', '']]) {
        \\  const b = make(tag, type);
        \\  form.append(b);
        \\  b.setAttribute('popovertarget', 'p');
        \\  seen.length = 0;
        \\  b.click();
        \\  check(tag + '/' + type + ' in a form', seen.join(), want);
        \\  check(tag + '/' + type + ' in a form, the popover', open(p), want === '');
        \\  if (open(p)) p.hidePopover();
        \\  b.remove();
        \\}
    );
}

test "a button that submits or resets its form shows no popover, and type=button in a form does" {
    try helpers.onFreshThread(formOwner);
}

fn commandFirst() !void {
    const page = try openPage();
    defer page.close();
    try page.run(
        \\const p = popover('p'), target = document.createElement('div');
        \\target.id = 'target';
        \\document.body.append(target);
        \\let commands = 0;
        \\target.addEventListener('command', () => commands++);
        \\const b = make('button', '');
        \\b.setAttribute('popovertarget', 'p');
        \\b.setAttribute('command', '--mine');
        \\b.setAttribute('commandfor', 'target');
        \\b.click();
        \\check('a command target: its command', commands, 1);
        \\check('a command target: the popover', open(p), false);
        \\// Even one that its command is not valid for (button activation, step 5.2).
        \\b.setAttribute('command', 'show-modal');
        \\b.click();
        \\check('an invalid command: the popover', open(p), false);
        \\// commandfor that names nothing is no target: step 6.
        \\b.setAttribute('commandfor', 'nothing');
        \\b.click();
        \\check('no command target: the popover', open(p), true);
    );
}

test "a button with a command target runs its command and leaves popovertarget alone" {
    try helpers.onFreshThread(commandFirst);
}

fn nestedInButton() !void {
    const page = try openPage();
    defer page.close();
    try page.run(
        \\const build = root => {
        \\  root.innerHTML = '<button popovertarget=n>Button<div popover id=n><span>inside</span></div></button>';
        \\  return [root.querySelector('button'), root.querySelector('div'), root.querySelector('span')];
        \\};
        \\const light = document.createElement('div'), host = document.createElement('div');
        \\document.body.append(light, host);
        \\for (const [name, root] of [['in the document', light], ['in a shadow root', host.attachShadow({mode: 'open'})]]) {
        \\  const [button, p, inside] = build(root);
        \\  button.click();
        \\  check(name + ', the button', open(p), true);
        \\  p.click();
        \\  check(name + ', the popover itself', open(p), true);
        \\  inside.click();
        \\  check(name + ', what the popover holds', open(p), true);
        \\  button.click();
        \\  check(name + ', the button again', open(p), false);
        \\}
    );
}

test "a click inside a popover that its own button holds does not reach the button's popover step, in a shadow root either" {
    try helpers.onFreshThread(nestedInButton);
}

/// A trusted press and release on the element with ID `id`.
fn clickOn(page: helpers.Page, comptime id: []const u8) !void {
    const document = page.browser.current_context.?.document_instance.?;
    const target = (try dom.selector_matching.querySelector(document, "#" ++ id)).?;
    var pointer: html.user_input.Pointer = .{};
    html.user_input.pointerMove(&pointer, target, .{});
    html.user_input.pointerDown(&pointer, 0, .{});
    html.user_input.pointerUp(&pointer, 0, .{});
    try page.turn();
}

fn lightDismiss() !void {
    const page = try openPage();
    defer page.close();
    // The press on its own button must not dismiss the popover first: the click would then show it again.
    try page.run(
        \\globalThis.p = popover('p');
        \\globalThis.events = [];
        \\p.addEventListener('beforetoggle', e => events.push(e.newState));
        \\const b = make('button', 'button');
        \\b.id = 'explicit';
        \\b.popoverTargetElement = p;
        \\const i = make('input', 'button');
        \\i.id = 'input';
        \\i.popoverTargetElement = p;
        \\const s = make('button', 'button');
        \\s.id = 'show';
        \\s.popoverTargetElement = p;
        \\s.popoverTargetAction = 'show';
        \\make('button', 'button').id = 'plain';
    );
    inline for (.{ "explicit", "input" }) |id| {
        try page.run("p.showPopover(); events.length = 0;");
        try clickOn(page, id);
        try page.run("check('" ++ id ++ ": hidden by the click', open(p), false); check('" ++ id ++ ": once', events.join(), 'closed');");
    }
    try page.run("p.showPopover(); events.length = 0;");
    try clickOn(page, "show");
    try page.run("check('show: still open', open(p), true); check('show: no event', events.join(), '');");
    try clickOn(page, "plain");
    try page.run("check('another button: dismissed', open(p), false);");
}

test "a press on the button of an open popover does not dismiss it: light dismiss looks popoverTargetElement up too" {
    try helpers.onFreshThread(lightDismiss);
}
