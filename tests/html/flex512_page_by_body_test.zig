//! A page goes by the lines of its body as long as neither that nor the root element has any containment (CSS Writing Modes 4 8), also where a script gives the body some and takes it away
//! (GitHub #2378). Every page here has the places after a change that it has when all of it is laid out from nothing; so has Safari 27.3. Chrome 159 has them where the lines are level, and Firefox
//! 162 goes on by the body after it was given containment.
const std = @import("std");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn changes() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const root = document.documentElement, body = document.body;
        \\// (The class makes the root element's style anew, and is nothing to a layout.)
        \\document.head.innerHTML = '<style>.x { color: red }</style>';
        \\body.innerHTML = '<p style="margin:0;width:100px;height:20px"></p><p style="margin:0;width:50px;height:20px"></p>'; root.style.cssText = 'width:300px;height:80px';
        \\const places = () => [root, body, ...body.children].map((e) => { const r = e.getBoundingClientRect(); return [r.x, r.y, r.width, r.height].join(); }).join(' ');
        \\const anew = () => { root.style.display = 'none'; root.clientWidth; root.style.display = ''; return places(); };
        \\for (const mode of ['direction:rtl', 'writing-mode:vertical-rl', 'writing-mode:vertical-lr', 'writing-mode:vertical-rl;direction:rtl', 'writing-mode:sideways-lr'])
        \\  for (const contains of ['contain:layout', 'contain:style', 'container-type:inline-size', 'content-visibility:auto']) {
        \\    const right = innerWidth - 300, first = /lr/.test(mode) ? 0 : right;
        \\    body.style.cssText = 'margin:0;' + mode; anew();
        \\    for (const has of [true, false, true, false]) {
        \\      body.style.cssText = 'margin:0;' + mode + (has ? ';' + contains : ''); root.className = has ? 'x' : '';
        \\      const after = places(), x = root.getBoundingClientRect().x;
        \\      if (x !== (has ? 0 : first)) throw new Error(mode + ' ' + contains + ' ' + has + ': at ' + x);
        \\      const whole = anew(); if (after !== whole) throw new Error(mode + ' ' + contains + ' ' + has + ': ' + after + ', and from nothing ' + whole);
        \\    }
        \\  }
    );
}

test "a page whose body is given containment by a script, and has it taken away, stands where it does from nothing" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(changes);
}
