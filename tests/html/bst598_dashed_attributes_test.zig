//! Lane bst598 (GitHub #872): the CSS property attributes of CSSOM 6.6.1 are accessors of two prototypes: the dashed ones
//! (`margin-left`) of CSSStyleDeclaration.prototype, every other of CSSStyleProperties.prototype. V8 keeps an object in its
//! fast form up to 1,020 properties, and both parts stay under that (docs/deviations.md, engines/v8/interface.zig
//! "CSS property attributes"). What a page sees of it is held here, corner by corner.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const engine = @import("engine");

const base_url = "https://bst598-dashed.test/page.html";

const Page = struct {
    browser: *Browser,

    fn open() !Page {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .general_memory = .host, .enable_test_utils = true });
        errdefer browser.deinit();
        try browser.navigateWithOptions(base_url, .window, .{ .skip_load = true });
        const context = browser.current_context orelse return error.NoContext;
        try context.loadHTML(markup, .{ .base_url = base_url });
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    /// The completion of `source`, a block of its own, ToString'd.
    fn expectText(self: Page, source: []const u8, expected: []const u8) !void {
        const realm = self.browser.getRealm() orelse return error.NoRealm;
        const block = try std.fmt.allocPrint(testing.allocator, "{{ {s} }}", .{source});
        defer testing.allocator.free(block);
        const text = try engine.evaluateClassicScriptToString(realm, .{ .utf8 = block }, "", null, testing.allocator, .{ .report = sayWhatWasThrown });
        defer testing.allocator.free(text);
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expectEqualStrings(expected, text);
    }
};

fn sayWhatWasThrown(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("line {d}: {s}\n", .{ info.lineno, info.message });
}

const markup =
    \\<!doctype html>
    \\<style>
    \\  p { color: red }
    \\  @font-face { font-family: some; src: local(some) }
    \\  @page { margin-left: 1px }
    \\  @position-try --beside { left: 1px }
    \\  @keyframes turn { to { left: 1px } }
    \\</style>
    \\<body><p id=one>one</p>
    \\<script>
    \\  const P = CSSStyleProperties.prototype, D = CSSStyleDeclaration.prototype;
    \\  const own = (o, n) => Object.prototype.hasOwnProperty.call(o, n);
    \\  const rules = document.styleSheets[0].cssRules;
    \\  const thrown = (f) => { try { f(); return 'nothing'; } catch (x) { return x.name; } };
    \\</script>
;

test "bst598 dashed attributes: they are the parent prototype's, and the others the style object's own prototype's" {
    const page = try Page.open();
    defer page.close();
    try page.expectText("[own(P, 'marginLeft'), own(P, 'color'), own(P, 'webkitTransform'), own(P, 'WebkitTransform'), own(P, 'margin-left'), own(P, '-webkit-transform')].join()", "true,true,true,true,false,false");
    try page.expectText("[own(D, 'marginLeft'), own(D, 'color'), own(D, 'webkitTransform'), own(D, 'WebkitTransform'), own(D, 'margin-left'), own(D, '-webkit-transform')].join()", "false,false,false,false,true,true");
    // Each dashed one has its camel-cased twin on the other, and there is no dash there.
    try page.expectText("Object.getOwnPropertyNames(P).filter((n) => n.includes('-')).join()", "");
    try page.expectText("const dashed = Object.getOwnPropertyNames(D).filter((n) => n.includes('-')); (dashed.length > 500) + ' ' + dashed.filter((n) => !own(P, n.replace(/-([a-z])/g, (_, c) => c.toUpperCase()))).join()", "true ");
    // As WebIDL 3.7.6 defines an attribute.
    try page.expectText("const a = Object.getOwnPropertyDescriptor(D, 'margin-left'); [a.enumerable, a.configurable, a.get.name, a.set.name, a.get.length, a.set.length, 'prototype' in a.get].join()", "true,true,get margin-left,set margin-left,0,1,false");
    // V8's fast form of an object has room for 1,020 properties; a page may add its own.
    // The number is said when there is no room any more.
    try page.expectText("[P, D].map((o) => { const n = Reflect.ownKeys(o).length; return n < 1000 || n; }).join()", "true,true");
}

test "bst598 dashed attributes: an element's, a rule's and a computed style have them as they have the others" {
    const page = try Page.open();
    defer page.close();
    try page.expectText("const s = one.style; s['margin-left'] = '4px'; [s.marginLeft, s['margin-left'], s.getPropertyValue('margin-left'), one.getAttribute('style')].join('|')", "4px|4px|4px|margin-left: 4px;");
    try page.expectText("const s = one.style; ['margin-left' in s, Reflect.has(s, '-webkit-transform'), s.hasOwnProperty('margin-left'), s.hasOwnProperty('marginLeft')].join()", "true,true,false,false");
    try page.expectText("const seen = {}; for (const n in one.style) seen[n] = (seen[n] || 0) + 1; ['margin-left', 'marginLeft', '-webkit-transform', 'WebkitTransform', 'webkitTransform', 'color', 'cssText', 'setProperty'].map((n) => seen[n]).join()", "1,1,1,1,1,1,1,1");
    try page.expectText("getComputedStyle(one)['margin-left'] + ' ' + thrown(() => { getComputedStyle(one)['margin-left'] = '1px'; })", "4px NoModificationAllowedError");
    // [LegacyNullToEmptyString]: null is the empty string, which removes the declaration.
    try page.expectText("one.style['margin-left'] = null; one.style.cssText + '|' + one.style['margin-left']", "|");
    try page.expectText("const r = rules[0].style; r['padding-top'] = '7px'; [r.paddingTop, r['padding-top'], r.cssText].join('|')", "7px|7px|color: red; padding-top: 7px;");
    try page.expectText("const k = rules[4].cssRules[0].style; k['margin-left'] = '2px'; k.marginLeft + ' ' + k['margin-left']", "2px 2px");
    // A shorthand's, an alias's, and a custom property's name, which is no attribute.
    try page.expectText("const s = one.style; s['border-top'] = '1px solid red'; s['-webkit-transform'] = 'none'; [s.borderTopWidth, s['border-top'], s.transform, s['--x']].join('|')", "1px|1px solid red|none|");
}

test "bst598 dashed attributes: the style objects of other rules, whose parent is the same, have none of them" {
    const page = try Page.open();
    defer page.close();
    // @font-face, @page and @position-try have attributes of their own (CSSOM 6.4.4, CSS Page 3, Anchor Positioning 1): these are not theirs.
    try page.expectText("[rules[1], rules[2], rules[3]].map((r) => Object.prototype.toString.call(r.style)).join()", "[object CSSFontFaceDescriptors],[object CSSPageDescriptors],[object CSSPositionTryDescriptors]");
    for ([_][]const u8{ "rules[1].style, 'margin-left'", "rules[2].style, 'accent-color'", "rules[3].style, 'accent-color'" }) |of| {
        var source: [512]u8 = undefined;
        try page.expectText(try std.fmt.bufPrint(&source, "const [s, n] = [{s}]; String(s[n]) + ' ' + s.getPropertyValue(n)", .{of}), "undefined ");
        // Assignment makes a property of the object, with the value as it is: what it does for any name that is nowhere.
        try page.expectText(try std.fmt.bufPrint(&source, "(() => {{ 'use strict'; const [s, n] = [{s}]; s[n] = 5; return JSON.stringify(Object.getOwnPropertyDescriptor(s, n)) + s[n] + s.cssText.includes(n); }})()", .{of}), "{\"value\":5,\"writable\":true,\"enumerable\":true,\"configurable\":true}5false");
        try page.expectText(try std.fmt.bufPrint(&source, "const [s, n] = [{s}]; delete s[n]; String(s[n]) + own(s, n)", .{of}), "undefinedfalse");
    }
    // Their own dashed ones are.
    try page.expectText("rules[1].style['font-family'] + ' ' + rules[2].style['margin-left'] + ' ' + typeof rules[3].style['margin-left']", "some 1px string");
}

test "bst598 dashed attributes: called on what is no style object they throw" {
    const page = try Page.open();
    defer page.close();
    try page.expectText("const a = Object.getOwnPropertyDescriptor(D, 'margin-left'); [{}, one, 1, undefined, P, D].map((o) => thrown(() => a.get.call(o))).join()", "TypeError,TypeError,TypeError,TypeError,TypeError,TypeError");
    try page.expectText("const a = Object.getOwnPropertyDescriptor(D, 'margin-left'); [{}, one, 1, undefined, P, D].map((o) => thrown(() => a.set.call(o, '1px'))).join()", "TypeError,TypeError,TypeError,TypeError,TypeError,TypeError");
    try page.expectText("[thrown(() => D['margin-left']), thrown(() => P['margin-left']), thrown(() => { P['margin-left'] = 1; })].join()", "TypeError,TypeError,TypeError");
}

test "bst598 dashed attributes: each attribute reads what getPropertyValue answers for the property it stands for" {
    const page = try Page.open();
    defer page.close();
    // The getters know their property (dom.style.member_values), and a word of the program's own is read with no text made.
    try page.expectText(
        \\globalThis.names = [...Object.getOwnPropertyNames(P), ...Object.getOwnPropertyNames(D)].filter((n) => n !== 'cssFloat' && !['cssText', 'length', 'parentRule'].includes(n) && 'set' in (Object.getOwnPropertyDescriptor(P, n) || Object.getOwnPropertyDescriptor(D, n)));
        \\globalThis.property = (n) => n.replace(/^webkit/, '-webkit').replace(/[A-Z]/g, (c) => '-' + c.toLowerCase());
        \\globalThis.differ = (s) => names.filter((n) => s[n] !== s.getPropertyValue(property(n))).join();
        \\names.length > 1100
    , "true");
    // One value for every property that takes it: words, colors, numbers, lengths, lists, calculations, and what waits for its substitution.
    for ([_][]const u8{
        "initial", "revert-layer", "none", "auto", "normal", "center", "transparent", "currentColor", "RebeccaPurple", "CanvasText", "rgb(1, 2, 3)", "color-mix(in srgb, red, blue)", "0", "3", "0.5", "1px", "-2.5em", "50%", "calc(1px + 2%)", "2s", "45deg", "block", "contents", "table-cell", "inline-grid", "inline flow-root list-item", "-webkit-box", "left top", "1px solid red", "1px 2px 3px 4px", "bold", "some, serif", "url(a.png)", "'text'", "var(--x)", "opacity 1s ease 2s", "translate(1px, 2px)",
    }) |value| {
        const source = try std.fmt.allocPrint(testing.allocator, "one.style.cssText = ''; for (const n of names) one.style[n] = `{s}`; (one.style.length > 0) + differ(one.style)", .{value});
        defer testing.allocator.free(source);
        try page.expectText(source, "true");
    }
    // The computed ones, a shorthand's from its longhands'.
    for ([_][]const u8{ "", "position: relative; top: 1px; color: red; border: 1px solid; margin: 1em 2em; width: calc(0% + 10px)", "display: none; flex: 1 2 3px; font: 12px serif; transform: scale(2)" }) |text| {
        const source = try std.fmt.allocPrint(testing.allocator, "one.style.cssText = `{s}`; differ(getComputedStyle(one)) + '|' + getComputedStyle(one).color", .{text});
        defer testing.allocator.free(source);
        try page.expectText(source, "|rgb(255, 0, 0)");
    }
    // A rule's reads by name, through its object.
    try page.expectText("differ(rules[0].style) + rules[0].style.color", "red");
}
