//! The class of the object that a style's map gives for a value (CSS Typed OM 1, 5), as Chrome 159, Firefox 162 and
//! Safari 27.3 have it, by css/css-typed-om/the-stylepropertymap/properties and by asking the first two.
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

const Case = struct { []const u8, []const u8, []const u8 };

fn ask(page: helpers.Page, map: []const u8, case: Case) !void {
    var buffer: [512]u8 = undefined;
    const source = try std.fmt.bufPrint(&buffer, "ask({s}, '{s}', '{s}')", .{ map, case[0], case[1] });
    const value = try page.evaluate(source);
    defer std.testing.allocator.free(value);
    std.testing.expectEqualStrings(case[2], value) catch |err| {
        std.debug.print("{s}: {s}, {s}\n", .{ case[0], case[1], map });
        return err;
    };
}

fn open() !helpers.Page {
    const page = try helpers.Page.open();
    errdefer page.close();
    try page.run(
        \\document.body.innerHTML = '<div id=a></div>';
        \\globalThis.a = document.getElementById('a');
        \\globalThis.declared = () => a.attributeStyleMap; globalThis.computed = () => a.computedStyleMap();
        \\globalThis.shown = (v) => v instanceof CSSUnitValue ? v.value + ' ' + v.unit : v instanceof CSSMathSum ? 'sum(' + [...v.values].map(shown).join(', ') + ')' : v instanceof CSSKeywordValue ? 'word ' + v.value : v.constructor.name + ' ' + v;
        \\globalThis.ask = (map, name, text) => { a.style.cssText = ''; a.style.setProperty(name, text); return shown(map().get(name)); };
    );
    return page;
}

fn sums() !void {
    const page = try open();
    defer page.close();
    for ([_]Case{
        .{ "z-index", "calc(2 + 3)", "sum(5 number)" },
        .{ "width", "calc(0% + 0%)", "sum(0 percent)" },
        .{ "transition-delay", "calc(0s + 0ms)", "sum(0 s)" },
        .{ "width", "round(2px, 1px)", "sum(2 px)" },
        .{ "width", "calc(sin(90deg) * 1px)", "sum(1 px)" },
        .{ "width", "5px", "5 px" },
        .{ "width", "calc(1px + 1em)", "sum(1 px, 1 em)" },
    }) |case| try ask(page, "declared", case);
    // What is computed is a number again.
    for ([_]Case{ .{ "z-index", "calc(2 + 3)", "5 number" }, .{ "width", "calc(1px + 1px)", "2 px" } }) |case| try ask(page, "computed", case);
    const set = try page.evaluate("a.attributeStyleMap.set('stroke-miterlimit', CSS.number(-3)); shown(a.attributeStyleMap.get('stroke-miterlimit')) + ', ' + shown(a.computedStyleMap().get('stroke-miterlimit'))");
    defer std.testing.allocator.free(set);
    try std.testing.expectEqualStrings("sum(-3 number), 0 number", set);
    // A value of one unit that the property takes stays what it was set as.
    // A length in a transform too, of which nobody knows yet that it is not below zero.
    const transforms = try page.evaluate("[CSS.em(10), CSS.em(-1), new CSSMathSum(CSS.em(1))].map((length) => { a.attributeStyleMap.set('transform', new CSSTransformValue([new CSSPerspective(length)])); return shown(a.attributeStyleMap.get('transform')[0].length); }).join(', ')");
    defer std.testing.allocator.free(transforms);
    try std.testing.expectEqualStrings("10 em, sum(-1 em), sum(1 em)", transforms);
    const units = try page.evaluate("[['width', CSS.px(0)], ['margin-top', CSS.em(-3.14)], ['opacity', CSS.percent(50)], ['transition-delay', CSS.s(1)], ['width', new CSSMathSum(CSS.px(1))]].map(([name, value]) => { a.attributeStyleMap.set(name, value); return shown(a.attributeStyleMap.get(name)); }).join(', ')");
    defer std.testing.allocator.free(units);
    try std.testing.expectEqualStrings("0 px, -3.14 em, 50 percent, 1 s, sum(1 px)", units);
}

test "a declared calc() of one kind is a sum, its computed value a number (GitHub #2455)" {
    try helpers.onFreshThread(sums);
}

fn singles() !void {
    const page = try open();
    defer page.close();
    for ([_]Case{
        .{ "background-size", "10px", "10 px" },
        .{ "background-size", "30%", "30 percent" },
        .{ "background-size", "auto", "word auto" },
        .{ "background-size", "200px 100px", "CSSStyleValue 200px 100px" },
        .{ "border-image-outset", "1px", "1 px" },
        .{ "border-image-slice", "3", "3 number" },
        .{ "border-image-width", "auto", "word auto" },
        .{ "border-image-repeat", "round", "word round" },
        .{ "container-type", "size", "word size" },
        .{ "container-type", "inline-size", "word inline-size" },
        .{ "container-name", "one", "word one" },
        .{ "offset-rotate", "45deg", "45 deg" },
        .{ "offset-rotate", "reverse", "word reverse" },
        .{ "offset-rotate", "auto 90deg", "CSSStyleValue auto 90deg" },
        .{ "animation-timing-function", "step-start", "word step-start" },
        .{ "transition-timing-function", "step-end", "word step-end" },
        .{ "letter-spacing", "0px", "0 px" },
        .{ "letter-spacing", "normal", "word normal" },
    }) |case| try ask(page, "declared", case);
    for ([_]Case{
        .{ "background-size", "10px", "10 px" },
        .{ "letter-spacing", "normal", "word normal" },
        .{ "letter-spacing", "0px", "word normal" },
        .{ "letter-spacing", "2px", "2 px" },
        .{ "offset-rotate", "45deg", "45 deg" },
        .{ "container-type", "size", "word size" },
        .{ "border-image-outset", "1px", "CSSStyleValue 1px" },
        .{ "border-image-slice", "3", "CSSStyleValue 3" },
        .{ "border-image-width", "auto", "CSSStyleValue auto" },
        .{ "border-image-repeat", "round", "CSSStyleValue round" },
    }) |case| try ask(page, "computed", case);
}

test "one size, one angle and one word are what they are, and the computed sides of a border image are not (GitHub #2455)" {
    try helpers.onFreshThread(singles);
}
