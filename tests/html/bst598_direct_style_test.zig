//! A CSS property that a script writes, `element.style.left = '10px'`, is a direct member's write (GitHub #918): the declaration is
//! written, the style attribute's value is left for its first reader, and nothing opens a bracket for that. Whatever it says no to - a text
//! for the grammar, a custom element, an observer - goes the way of every setter. Held here: that it is taken, and that a page sees the
//! same both ways.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const browser_mod = @import("browser");
const engine = @import("engine");
const dom = @import("dom");
const Browser = browser_mod.Browser;

const base_url = "https://bst598-direct-style.test/page.html";

const Page = struct {
    browser: *Browser,

    fn open() !Page {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigateWithOptions(base_url, .window, .{ .skip_load = true });
        const context = browser.current_context orelse return error.NoContext;
        try context.loadHTML(markup, .{ .base_url = base_url });
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn text(self: Page, source: []const u8) ![]u8 {
        return self.browser.current_context.?.evaluateScriptToString(source, testing.allocator);
    }

    fn expect(self: Page, source: []const u8, want: []const u8) !void {
        const got = try self.text(source);
        defer testing.allocator.free(got);
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expectEqualStrings(want, got);
    }

    /// How many properties were written with no bracket around the write (engine.diagnosticCounters).
    fn direct(self: Page) !i64 {
        const Read = struct {
            value: i64 = -1,
            fn steps(data: ?*anyopaque) void {
                const read: *@This() = @ptrCast(@alignCast(data.?));
                const counters = engine.diagnosticCounters(testing.allocator) catch return;
                defer testing.allocator.free(counters);
                for (counters) |each| if (std.mem.eql(u8, each.name, "direct_property_writes")) {
                    read.value = each.value;
                };
            }
        };
        var read: Read = .{};
        try engine.runInRealm(self.browser.getRealm() orelse return error.NoRealm, Read.steps, &read);
        return if (read.value < 0) error.NoSuchCounter else read.value;
    }
};

const markup =
    \\<!doctype html><style>.a { color: green; transition: none } [style*="left: 3px"] { top: 7px } p { position: relative }</style>
    \\<body><main id=main><p id=there class=a style="left: 1px">text</p><svg id=drawing></svg></main>
    \\<script>
    \\  // `next(n)`: 0 to n - 1, the same for the same seed.
    \\  let seed = 1; const next = (n) => { seed = (seed * 48271) % 2147483647; return seed % n; };
    \\  globalThis.reacted = [];
    \\  customElements.define('an-element', class extends HTMLElement { static observedAttributes = ['style']; attributeChangedCallback(name, before, after) { reacted.push(before + '>' + after); } });
    \\  const names = ['left', 'top', 'color', 'opacity', 'zIndex', 'margin', 'border', 'display', 'transform', 'transition', 'width', 'fontFamily', 'backgroundImage', 'marginInlineStart', 'marginLeft', 'cssFloat', 'webkitTransform', 'padding-top', 'animationName', 'boxShadow'];
    \\  const values = ['1px', '3px', '10%', '0', 'red', '#0f0', 'rgb(1, 2, 3)', 'none', 'block', 'auto', '', '1px 2px', '1px solid red', 'translate(1px, 2px)', 'calc(1px + 2%)', 'var(--x)', 'inherit', 'nonsense', '-1px', '1.5', 'opacity 1s', 'Arial, serif', 'url(a.png)', '1px 1px red', 'left', 0, 1, 0.5, -3, 1e21, NaN, true, null, undefined];
    \\  globalThis.play = (from) => {
    \\    seed = from; reacted.length = 0; main.textContent = ''; const records = [];
    \\    const observer = new MutationObserver(() => {}), log = [];
    \\    const elements = ['p', 'p', 'div', 'an-element', 'b'].map((name) => document.createElement(name)); elements.push(document.createElementNS('http://www.w3.org/2000/svg', 'rect'), new DOMParser().parseFromString('<i style="top: 2px">', 'text/html').body.firstChild);
    \\    elements[1].setAttribute('style', 'left: 4px; color: blue'); elements[2].className = 'a'; main.append(elements[0], elements[2], elements[3]);
    \\    observer.observe(elements[4], { attributes: true, attributeOldValue: true });
    \\    for (let i = 0; i < 60; i++) {
    \\      const e = elements[next(elements.length)], name = names[next(names.length)];
    \\      switch (next(12)) {
    \\        case 0: log.push(e.getAttribute('style')); break;
    \\        case 1: log.push(e.style.cssText + e.style.length); break;
    \\        case 2: log.push(getComputedStyle(e).left + getComputedStyle(e).top + getComputedStyle(e).color + getComputedStyle(e).transitionDuration); break;
    \\        case 3: e.isConnected ? e.remove() : e.ownerDocument === document && main.append(e); break;
    \\        case 4: log.push(e.cloneNode().outerHTML); break;
    \\        case 5: log.push(main.querySelectorAll('[style*="left: 3px"]').length + ' ' + e.offsetLeft); break;
    \\        case 6: log.push(observer.takeRecords().map((r) => r.oldValue).join('/')); break;
    \\        default: { const value = values[next(values.length)]; e.style[name] = value; e.style[names[next(names.length)]] = values[next(12)]; log.push(name + e.style[name]); }
    \\      }
    \\    }
    \\    for (const e of elements) log.push(e.outerHTML);
    \\    observer.disconnect(); main.textContent = '';
    \\    return log.join('\n') + '\n' + reacted.join('\n');
    \\  };
    \\</script>
;

test "bst598 direct style: a property that a script writes opens no bracket, in a document and out of it" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try Page.open();
    defer page.close();
    for ([_]struct { []const u8, i64 }{
        .{ "{ const s = there.style; for (let i = 0; i < 10; i++) { s.left = i + 'px'; s.opacity = i / 10; s.margin = i + 'px 2px'; s.display = i & 1 ? 'none' : ''; } } 'written'", 40 },
        .{ "for (let i = 0; i < 10; i++) { const s = document.createElement('b').style; s.color = 'red'; s.left = '10px'; s.display = 'block'; s.transform = 'translate(' + i + 'px, 2px)'; } 'written'", 40 },
        // Its grammar has to say, or a reaction can follow.
        .{ "there.style.width = 'min(1px, 2px)'; there.style.color = 'inherit'; const own = document.createElement('an-element'); own.style.left = '1px'; there.style.left = { toString: () => '5px' }; there.style.left + own.getAttribute('style')", 0 },
    }) |of| {
        const before = try page.direct();
        const answer = try page.text(of[0]);
        defer testing.allocator.free(answer);
        errdefer std.debug.print("{s}: {s}\n", .{ of[0], answer });
        try testing.expectEqual(before + of[1], try page.direct());
    }
}

test "bst598 direct style: what a script writes and reads is the same whichever way the writes take" {
    const page = try Page.open();
    defer page.close();
    for (1..60) |seed| {
        var source: [32]u8 = undefined;
        const play = try std.fmt.bufPrint(&source, "play({d})", .{seed * 7919});
        const direct = try page.text(play);
        defer testing.allocator.free(direct);
        const generic = generic: {
            const override = dom.node_steps.overrideDirectForTest(false);
            defer override.restore();
            break :generic try page.text(play);
        };
        defer testing.allocator.free(generic);
        errdefer std.debug.print("{s}\n", .{play});
        try testing.expectEqualStrings(generic, direct);
        try testing.expect(direct.len > 100);
    }
}

test "bst598 direct style: an element that is written again before anybody looks is styled as the last write has it" {
    const page = try Page.open();
    defer page.close();
    for ([_]struct { []const u8, []const u8 }{
        .{ "const a = document.createElement('p'); a.style.left = '1px'; a.style.left = '2px'; main.append(a); getComputedStyle(a).left + a.getAttribute('style')", "2pxleft: 2px;" },
        // It had a style, went out, and was written twice there.
        .{ "const b = document.createElement('p'); main.append(b); b.style.left = '1px'; getComputedStyle(b).left; b.remove(); b.style.left = '2px'; b.style.left = '3px'; main.append(b); getComputedStyle(b).left + getComputedStyle(b).top", "3px7px" },
        .{ "const c = document.createElement('p'); c.style.color = 'red'; const x = document.evaluate('//@style', main, null, XPathResult.ORDERED_NODE_ITERATOR_TYPE); c.style.color = 'blue'; const n = x.iterateNext(); (n ? n.value : 'none') + c.outerHTML", "left: 1px<p style=\"color: blue;\"></p>" },
        // A second declaration that animates.
        .{ "const d = document.createElement('p'); d.style.left = '1px'; d.style.transition = 'left 1s linear'; d.style.left = '5px'; main.append(d); getComputedStyle(d).left; d.style.left = '9px'; getComputedStyle(d).left + ' ' + d.getAnimations().length", "5px 1" },
        // What an observer that comes between the two is told.
        .{ "const e = document.createElement('p'); e.style.left = '1px'; const o = new MutationObserver(() => {}); o.observe(e, { attributes: true, attributeOldValue: true }); e.style.left = '2px'; o.takeRecords().map((r) => r.oldValue).join()", "left: 1px;" },
    }) |of| try page.expect(of[0], of[1]);
}
