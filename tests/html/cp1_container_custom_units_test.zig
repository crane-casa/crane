//! Q97–99: a container's length in a custom property, registered or not, and in a value that a substitution selects. The container is
//! 200px by 100px: 2cqw is 4px.
const helpers = @import("edges_node_holders_helpers.zig");

fn check(comptime _: []const u8, comptime exercise: fn () anyerror!void) !void {
    try helpers.onFreshThread(exercise);
}

const prelude =
    \\document.body.innerHTML = '<section style="container-type:size;width:200px;height:100px"><div id="target"></div></section>';
    \\globalThis.target = document.getElementById('target');
    \\globalThis.sheet = document.createElement('style'); document.head.appendChild(sheet);
    \\globalThis.equal = (actual, expected, label) => { if (actual !== expected) throw Error(label + ': expected ' + expected + ', got ' + actual); };
    \\globalThis.register = (syntax, initialValue) => CSS.registerProperty({name:'--cq',syntax,initialValue,inherits:false});
    \\globalThis.custom = () => getComputedStyle(target).getPropertyValue('--cq').trim();
;

fn run(script: []const u8) !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(prelude);
    try page.run(script);
}

test "cp1 a registered number is computed with the container's length" {
    try check("registeredNumber", registeredNumber);
}
fn registeredNumber() !void {
    try run(
        \\register('<number>', '4');
        \\sheet.textContent = '#target { --cq: 7; }';
        \\target.style.cssText = '--cq:calc(3 * sign(2cqw - 1px)); width:calc(var(--cq) * 1px); font-size:calc(var(--cq) * 1px)';
        \\equal(custom(), '3', 'stored scalar');
        \\equal(getComputedStyle(target).width, '3px', 'scalar into width');
        \\equal(getComputedStyle(target).fontSize, '3px', 'scalar into font-size');
    );
}

test "cp1 a registered length is computed to px" {
    try check("registeredLength", registeredLength);
}
fn registeredLength() !void {
    try run(
        \\register('<length>', '4px');
        \\sheet.textContent = '#target { --cq: 7px; font-size: 14px; }';
        \\target.style.cssText = '--cq:10cqw; width:var(--cq); font-size:var(--cq)';
        \\equal(custom(), '20px', 'stored length');
        \\equal(getComputedStyle(target).width, '20px', 'length into width');
        \\equal(getComputedStyle(target).fontSize, '20px', 'length into font-size');
        \\target.parentElement.style.width = '300px';
        \\equal(custom(), '30px', 'stored length of another size');
        \\equal(getComputedStyle(target).fontSize, '30px', 'length of another size into font-size');
    );
}

test "cp1 registered lists and unions are computed item by item" {
    try check("lists", lists);
}
fn lists() !void {
    try run(
        \\for (const [name, syntax, initialValue, value, expected] of [
        \\  ['--numbers', '<number>#', '4, 5', '9, sign(2cqw - 1px)', '9, 1'],
        \\  ['--lengths', '<length>#', '4px, 5px', '9px, 10cqw', '9px, 20px'],
        \\  ['--either', '<number> | <length>', '4', 'sign(2cqw - 1px)', '1'],
        \\  ['--or', '<number> | <length>', '4', '10cqw', '20px'],
        \\]) {
        \\  CSS.registerProperty({name, syntax, initialValue, inherits: false});
        \\  target.style.setProperty(name, value);
        \\  equal(getComputedStyle(target).getPropertyValue(name), expected, name);
        \\}
        \\target.style.width = target.style.fontSize = 'var(--or)';
        \\equal(getComputedStyle(target).width, '20px', 'union width');
        \\equal(getComputedStyle(target).fontSize, '20px', 'union font-size');
    );
}

test "cp1 registered inherited length cannot be remapped by child writing mode" {
    try check("registeredInheritance", registeredInheritance);
}
fn registeredInheritance() !void {
    try run(
        \\CSS.registerProperty({name:'--cq', syntax:'<length>', initialValue:'4px', inherits:true});
        \\target.parentElement.style.containerType = 'inline-size';
        \\target.style.cssText = '--cq:5cqi; writing-mode:horizontal-tb';
        \\const child = document.createElement('div'); target.appendChild(child);
        \\child.style.cssText = 'writing-mode:vertical-rl; width:var(--cq)';
        \\equal(getComputedStyle(child).width, '10px', 'inherited value keeps its computed length');
        \\equal(custom(), '10px', 'declaring element absolute value');
    );
}

test "cp1 unregistered inherited length uses the consuming child axis" {
    try check("unregisteredInheritance", unregisteredInheritance);
}
fn unregisteredInheritance() !void {
    try run(
        \\target.parentElement.style.containerType = 'inline-size';
        \\target.style.cssText = '--cq:2cqi; writing-mode:horizontal-tb';
        \\const child = document.createElement('div'); target.appendChild(child);
        \\child.style.cssText = 'writing-mode:vertical-rl; width:2svi';
        \\const expected = getComputedStyle(child).width;
        \\child.style.width = 'var(--cq)';
        \\equal(getComputedStyle(child).width, expected, 'unregistered text uses the child axis');
        \\equal(custom(), '2cqi', 'unregistered text remains specified');
    );
}

test "cp1 a pending shorthand is selected by the container's length for every side" {
    try check("pendingShorthand", pendingShorthand);
}
fn pendingShorthand() !void {
    try run(
        \\sheet.textContent = '#target { margin:1px 2px 3px 4px; width:9px; }';
        \\target.style.margin = 'random-item(fixed sign(2cqw - 1px), 11px, 12px)';
        \\const computed = getComputedStyle(target);
        \\for (const side of ['Top','Right','Bottom','Left']) equal(computed['margin' + side], '12px', 'cached side ' + side);
        \\equal(computed.width, '9px', 'the width stands');
        \\target.style.margin = 'random-item(fixed 0, 2cqw, 3px)';
        \\for (const side of ['Top','Right','Bottom','Left']) equal(getComputedStyle(target)['margin' + side], '4px', 'selected length ' + side);
        \\target.style.margin = 'random-item(fixed 1, calc(sign(2cqw - 10px) * 1px), 3px)';
        \\for (const side of ['Top','Right','Bottom','Left']) equal(getComputedStyle(target)['margin' + side], '3px', 'unused input ' + side);
    );
}

test "cp1 an unregistered custom property selects by the container's length and keeps the text" {
    try check("unregisteredPending", unregisteredPending);
}
fn unregisteredPending() !void {
    try run(
        \\sheet.textContent = '#target { --cq:7px; font-size:14px; }';
        \\target.style.cssText = '--cq:random-item(fixed sign(2cqw - 1px), 11px, 12px); width:var(--cq); font-size:var(--cq)';
        \\equal(custom(), '12px', 'selected text');
        \\equal(getComputedStyle(target).width, '12px', 'selected width');
        \\equal(getComputedStyle(target).fontSize, '12px', 'selected font');
        \\target.style.setProperty('--cq', 'random-item(fixed 0, 2cqw, 3px)');
        \\equal(custom(), '2cqw', 'unregistered selected text');
        \\equal(getComputedStyle(target).width, '4px', 'selected custom geometry');
        \\equal(getComputedStyle(target).fontSize, '4px', 'selected custom font');
    );
}

test "cp1 revert-layer comes to the layer's last declaration" {
    try check("layers", layers);
}
fn layers() !void {
    try run(
        \\sheet.textContent = '@layer low,high; @layer low { #target { tab-size:7; } ' + '#target { tab-size:sign(2cqw - 1px); }'.repeat(20) + ' } @layer high { #target { tab-size:revert-layer; } }';
        \\equal(getComputedStyle(target).tabSize, '1', 'the last of twenty after revert-layer');
    );
}

fn displayCase(comptime display: []const u8, comptime eligible: bool) !void {
    try run(
        "const container = target.parentElement; container.style.display = '" ++ display ++ "';" ++
            "for (const type of ['size', 'inline-size']) {" ++
            "container.style.containerType = type; target.style.left = '2svw';" ++
            "const fallback = getComputedStyle(target).left; target.style.left = '2cqw';" ++
            "equal(getComputedStyle(target).left, " ++ (if (eligible) "'4px'" else "fallback") ++ ", '" ++ display ++ " ' + type); }",
    );
}

test "cp1 non atomic inline containers are ineligible" {
    try check("inlineContainer", inlineContainer);
}
fn inlineContainer() !void {
    try displayCase("inline", false);
}

test "cp1 inline block containers are eligible" {
    try check("inlineBlockContainer", inlineBlockContainer);
}
fn inlineBlockContainer() !void {
    try displayCase("inline-block", true);
}

test "cp1 table containers are ineligible for size containment" {
    try check("tableContainer", tableContainer);
}
fn tableContainer() !void {
    try displayCase("table", false);
}

test "cp1 table cell containers are ineligible for size containment" {
    try check("tableCellContainer", tableCellContainer);
}
fn tableCellContainer() !void {
    try displayCase("table-cell", false);
}
