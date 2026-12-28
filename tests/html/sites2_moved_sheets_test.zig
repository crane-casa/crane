//! A style element that is taken out and put in again has another sheet, of the
//! same text.
//!
//! What the server of a site sends of its components has a style element beside
//! each; as the script of the page starts it moves them all into the head, in the
//! order that they had. No rule says anything else after that, and every style of
//! the document was made anew. Where some change their order, an element's style can
//! be another only if it matches a rule of one that moved.
//!
//! Spec: https://drafts.csswg.org/cssom-1/#documentorshadowroot-document-or-shadow-root-css-style-sheets
const std = @import("std");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

/// How many styles (elements and pseudo-elements) `source` resolved.
fn resolutionsDuring(page: helpers.Page, source: []const u8) !u64 {
    const realm = page.browser.current_context.?.document_instance.?.ctx;
    const before = dom.animations.effect_stack.nextStyleSerial(realm);
    if (before == 0) return error.NoStyleSerialCounter;
    try page.run(source);
    return dom.animations.effect_stack.nextStyleSerial(realm) - before - 1;
}

fn expectAtMost(page: helpers.Page, what: []const u8, source: []const u8, most: u64) !void {
    const count = try resolutionsDuring(page, source);
    if (count > most) std.debug.print("{s} resolved {d} styles (at most {d} expected)\n", .{ what, count, most });
    try std.testing.expect(count <= most);
}

/// 200 components with a style element beside each of the first twenty, and one of those that says something of the root.
fn openPage() !helpers.Page {
    const page = try helpers.Page.open();
    errdefer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>body { color: rgb(1, 2, 3) }</style>';
        \\globalThis.$ = (id) => document.getElementById(id);
        \\globalThis.colorOf = (e) => getComputedStyle(e).color;
        \\let html = '<style class="its">:root { --space: 4px; font-family: serif } .c0 { margin: 1px }</style>';
        \\for (let i = 0; i < 200; i++) {
        \\  if (i < 20) html += '<style class="its">.c' + i + ' { color: rgb(9, 9, ' + i + ') } .c' + i + ' p { padding: var(--space) }</style>';
        \\  html += '<div class="c' + i + '"><p>one <b>two</b></p></div>';
        \\}
        \\document.body.innerHTML = html;
        \\document.body.clientHeight;
        \\if (colorOf(document.querySelector('.c7')) !== 'rgb(9, 9, 7)') throw new Error('.c7: ' + colorOf(document.querySelector('.c7')));
    );
    return page;
}

fn movedInTheirOrder() !void {
    const page = try openPage();
    defer page.close();
    try expectAtMost(page, "style elements moved into the head", "for (const style of document.querySelectorAll('style.its')) document.head.appendChild(style); document.body.clientHeight;", 60);
    try page.run(
        \\if (document.styleSheets.length !== 22) throw new Error(document.styleSheets.length + ' sheets');
        \\if (colorOf(document.querySelector('.c7')) !== 'rgb(9, 9, 7)') throw new Error('.c7: ' + colorOf(document.querySelector('.c7')));
        \\if (getComputedStyle(document.querySelector('.c7 p')).paddingLeft !== '4px') throw new Error('padding: ' + getComputedStyle(document.querySelector('.c7 p')).paddingLeft);
    );
    try expectAtMost(page, "one that is taken out and put in again", "const one = document.querySelectorAll('style.its')[4], next = one.nextSibling; one.remove(); document.head.insertBefore(one, next); document.body.clientHeight;", 0);
    try expectAtMost(page, "another element of the same text in its place", "const old = document.querySelectorAll('style.its')[5], copy = old.cloneNode(true); old.replaceWith(copy); document.body.clientHeight;", 0);
    // The one that says something of the root stays, and what is put before it moves.
    try expectAtMost(page, "one that is put before the others", "document.head.prepend(document.querySelectorAll('style.its')[9]); document.body.clientHeight;", 8);
    // What it says now is found, wherever the element is.
    try page.run(
        \\const last = document.querySelectorAll('style.its')[20];
        \\last.remove(); last.textContent = '.c3 { color: rgb(8, 8, 8) }'; document.head.append(last);
        \\if (colorOf(document.querySelector('.c3')) !== 'rgb(8, 8, 8)') throw new Error('.c3: ' + colorOf(document.querySelector('.c3')));
        \\last.remove();
        \\if (colorOf(document.querySelector('.c3')) !== 'rgb(9, 9, 3)') throw new Error('.c3 without it: ' + colorOf(document.querySelector('.c3')));
    );
}

test "style elements that are moved in their order make no style of the page anew" {
    try helpers.onFreshThread(movedInTheirOrder);
}

/// Sheets that all name some of eight classes, in a tree, moved in every way there is: each element has what the last sheet that names its class says.
fn movedAnyhow() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\let seed = 20261227;
        \\const next = (n) => { seed = (seed * 1103515245 + 12345) & 0x7fffffff; return (seed >> 8) % n; };
        \\function check(tree, home, place, first) {
        \\  let made = 0;
        \\  const text = () => {
        \\    made++;
        \\    let out = '';
        \\    for (let c = 0; c < 8; c++) if (next(3) === 0) out += '.k' + c + ' { color: rgb(' + made + ', ' + c + ', 1) }\n';
        \\    // One in ten is in a layer, below those in none.
        \\    return next(10) === 0 ? '@layer base {' + out + '}' : out;
        \\  };
        \\  const boxes = [];
        \\  for (let c = 0; c < 8; c++) { const box = document.createElement('div'); box.className = 'k' + c; place.append(box); boxes.push(box); }
        \\  for (let i = 0; i < 9; i++) { const style = document.createElement('style'); style.textContent = text(); home.append(style); }
        \\  const look = (step) => {
        \\    for (let c = 0; c < 8; c++) {
        \\      let want = 'rgb(0, 0, 0)', layered = true;
        \\      for (const style of tree.querySelectorAll('style')) {
        \\        const found = new RegExp('\\.k' + c + ' \\{ color: (rgb[^}]*\\)) ').exec(style.textContent);
        \\        if (!found) continue;
        \\        const inLayer = style.textContent.startsWith('@layer');
        \\        if (inLayer && !layered) continue;
        \\        want = found[1]; layered = inLayer;
        \\      }
        \\      const has = getComputedStyle(boxes[c]).color;
        \\      if (has !== want) throw new Error(first + ', step ' + step + ', .k' + c + ': ' + has + ' and not ' + want);
        \\    }
        \\  };
        \\  look('none');
        \\  for (let step = 0; step < 150; step++) {
        \\    for (let times = 1 + next(3); times > 0; times--) {
        \\      const styles = [...home.querySelectorAll('style')];
        \\      const one = styles[next(styles.length)], before = styles[next(styles.length)];
        \\      switch (next(6)) {
        \\        case 0: home.append(one); break;
        \\        case 1: if (one !== before) home.insertBefore(one, before); break;
        \\        case 2: home.moveBefore(one, before); break;
        \\        case 3: home.insertBefore(one.cloneNode(true), before); if (styles.length > 9) before.remove(); break;
        \\        case 4: { const at = one.nextSibling; one.remove(); home.insertBefore(one, at); break; }
        \\        case 5: if (next(3) === 0) one.textContent = text(); else home.prepend(one); break;
        \\      }
        \\    }
        \\    look(step);
        \\  }
        \\}
        \\check(document, document.head, document.body, 'the document');
        \\const host = document.createElement('section'); document.body.append(host);
        \\const root = host.attachShadow({ mode: 'open' });
        \\const home = document.createElement('div'); root.append(home);
        \\check(root, home, root, 'a shadow tree');
    );
}

test "sheets that are moved, copied and written to give each element what the last of them says" {
    try helpers.onFreshThread(movedAnyhow);
}
