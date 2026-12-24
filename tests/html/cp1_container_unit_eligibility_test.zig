//! Conditional 5 §§5, 5.1, 7: which container a unit is of, on each axis by itself, and the small viewport where there is none. The
//! values are those of Chrome 159, Firefox 161 and Safari 27.3.
const helpers = @import("edges_node_holders_helpers.zig");

fn check(comptime _: []const u8, comptime exercise: fn () anyerror!void) !void {
    try helpers.onFreshThread(exercise);
}

const prelude =
    \\document.body.innerHTML = '<section id="outer"><section id="inner"><div id="target"></div></section></section>';
    \\globalThis.outer = document.getElementById('outer');
    \\globalThis.inner = document.getElementById('inner');
    \\globalThis.target = document.getElementById('target');
    \\document.head.innerHTML = '<style>#outer { width: 400px; height: 300px } #inner { width: 200px; height: 100px }</style>';
    \\globalThis.equal = function(actual, expected, label) {
    \\  if (actual !== expected) throw Error(label + ': expected ' + expected + ', got ' + actual);
    \\};
    \\// The units of the target are of a container so many px wide, and of one so many px high: null is the viewport.
    \\globalThis.of = function(width, height) {
    \\  const w = width ?? innerWidth, h = height ?? innerHeight, vertical = getComputedStyle(target).writingMode !== 'horizontal-tb';
    \\  const all = { cqw: w, cqh: h, cqi: vertical ? h : w, cqb: vertical ? w : h, cqmin: Math.min(w, h), cqmax: Math.max(w, h) };
    \\  for (const unit in all) {
    \\    target.style.left = '2' + unit;
    \\    equal(target.style.left, '2' + unit, 'specified ' + unit);
    \\    const got = parseFloat(getComputedStyle(target).left);
    \\    if (Math.abs(got - all[unit] / 50) > 0.02) throw Error('2' + unit + ' of ' + width + 'x' + height + ' is ' + got);
    \\  }
    \\};
;

fn run(script: []const u8) !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(prelude);
    try page.run(script);
}

test "cp1 container default and self exclusion keep all six viewport fallbacks" {
    try check("defaultAndSelf", defaultAndSelf);
}
fn defaultAndSelf() !void {
    try run(
        \\of(null, null);
        \\target.style.containerType = 'size';
        \\equal(target.style.containerType, 'size', 'supported container-type');
        \\of(null, null);
    );
}

test "cp1 size ancestor answers all six container lengths" {
    try check("sizeAncestor", sizeAncestor);
}
fn sizeAncestor() !void {
    try run(
        \\inner.style.containerType = 'size';
        \\of(200, 100);
    );
}

test "cp1 horizontal inline container selects its own inline axis" {
    try check("horizontalInline", horizontalInline);
}
fn horizontalInline() !void {
    try run(
        \\inner.style.containerType = 'inline-size';
        \\target.style.writingMode = 'vertical-rl';
        \\of(200, null);
    );
}

test "cp1 vertical inline container selects height even for a horizontal child" {
    try check("verticalInline", verticalInline);
}
fn verticalInline() !void {
    try run(
        \\inner.style.containerType = 'inline-size';
        \\inner.style.writingMode = 'vertical-lr';
        \\target.style.writingMode = 'horizontal-tb';
        \\of(null, 100);
        \\target.style.writingMode = 'vertical-rl';
        \\of(null, 100);
    );
}

test "cp1 different physical axes may select different ancestors" {
    try check("differentAncestors", differentAncestors);
}
fn differentAncestors() !void {
    try run(
        \\outer.style.containerType = 'inline-size';
        \\inner.style.cssText = 'container-type: inline-size; writing-mode: vertical-rl';
        \\target.style.writingMode = 'horizontal-tb';
        \\of(400, 100);
        \\outer.style.containerType = 'size';
        \\of(400, 100);
    );
}

test "cp1 slotted elements select flat ancestors and pseudos include their origin" {
    try check("flatAncestors", flatAncestors);
}
fn flatAncestors() !void {
    try run(
        \\const shadow = inner.attachShadow({mode:'open'});
        \\shadow.innerHTML = '<section style="container-type:size;width:50px;height:40px"><slot></slot></section>';
        \\of(50, 40);
        \\target.style.cssText = 'container-type:size;width:30px;height:20px';
        \\const style = document.createElement('style');
        \\style.textContent = '#target::before { content: ""; position: relative; left: 5cqh; width: 10cqw; display: block }';
        \\document.head.appendChild(style);
        \\equal(getComputedStyle(target, '::before').left, '1px', 'pseudo originating container');
        \\equal(getComputedStyle(target, '::before').width, '3px', 'pseudo originating container');
    );
}

test "cp1 scroll-state alone supplies no size axes but a combined size does" {
    try check("scrollState", scrollState);
}
fn scrollState() !void {
    try run(
        \\inner.style.containerType = 'scroll-state';
        \\of(null, null);
        \\inner.style.containerType = 'size scroll-state';
        \\of(200, 100);
    );
}

test "cp1 a scalar takes a container's length" {
    try check("scalar", scalar);
}
fn scalar() !void {
    try run(
        \\inner.style.containerType = 'size';
        \\const style = document.createElement('style');
        \\style.textContent = '#target { tab-size: 7; color: rgb(9, 8, 7); }';
        \\document.head.appendChild(style);
        \\target.style.tabSize = 'sign(2cqw - 1px)';
        \\equal(getComputedStyle(target).tabSize, '1', 'scalar');
        \\target.style.setProperty('--scalar', 'calc(2 + sign(2cqw - 1px))');
        \\target.style.tabSize = 'var(--scalar)';
        \\equal(getComputedStyle(target).tabSize, '3', 'substituted scalar');
        \\target.style.color = 'rgb(calc(255 * sign(2cqw - 1px)) 0 0)';
        \\equal(getComputedStyle(target).color, 'rgb(255, 0, 0)', 'nested scalar');
        \\target.style.tabSize = 'calc(2cqw / 1cqw)';
        \\equal(getComputedStyle(target).tabSize, '2', 'cancelled dependency');
    );
}

test "cp1 boxless containers are skipped to a boxed outer container" {
    try check("boxlessContainers", boxlessContainers);
}
fn boxlessContainers() !void {
    try run(
        \\for (const display of ['none', 'contents']) {
        \\  for (const type of ['size', 'inline-size']) {
        \\    outer.style.containerType = 'normal';
        \\    inner.style.cssText = 'display: ' + display + '; container-type: ' + type;
        \\    of(null, null);
        \\    outer.style.containerType = 'size';
        \\    of(400, 300);
        \\  }
        \\}
    );
}

test "cp1 hidden container and hidden consumer have different eligibility" {
    try check("hiddenElements", hiddenElements);
}
fn hiddenElements() !void {
    try run(
        \\inner.style.containerType = 'size';
        \\outer.style.display = 'none';
        \\of(null, null);
        \\outer.style.display = 'block';
        \\target.style.display = 'none';
        \\of(200, 100);
        \\target.style.display = 'inline';
        \\of(200, 100);
    );
}

test "cp1 a font size and a width take the same length" {
    try check("nonGeometryLength", nonGeometryLength);
}
fn nonGeometryLength() !void {
    try run(
        \\inner.style.containerType = 'size';
        \\const style = document.createElement('style');
        \\style.textContent = '#target { font-size: 14px; }';
        \\document.head.appendChild(style);
        \\target.style.fontSize = '10cqw';
        \\target.style.width = '10cqw';
        \\equal(getComputedStyle(target).fontSize, '20px', 'font size');
        \\equal(String(target.computedStyleMap().get('width')), '20px', 'computed width');
    );
}
