//! A CSSStyleDeclaration keeps its state in its own State block
//! (runtime.OwnState; GitHub #598 round 2), as Element's and EventTarget's
//! are kept: making one - every getComputedStyle call makes one - is no entry
//! in an address-keyed side table, and reading one is no lookup in it. These
//! tests pin that the Browser has no such table, and that every kind of
//! declaration - computed, an element's inline style, a rule's, a
//! constructed one - is made, read, written and let go as before.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;

const Page = struct {
    browser: *Browser,

    fn open(markup: []const u8) !Page {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigate("about:blank", .window);
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML(markup, .{ .base_url = "http://bst598.test/declarations.html" });
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn expectEval(self: Page, source: []const u8, expected: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoPage;
        const got = try context.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(got);
        if (!std.mem.eql(u8, got, expected)) std.debug.print("{s}\n  expected: {s}\n  got:      {s}\n", .{ source, expected, got });
        try testing.expectEqualStrings(expected, got);
    }
};

test "bst598: making and reading CSSStyleDeclarations of every kind makes no side table of their states" {
    const page = try Page.open(
        \\<!doctype html><style>#d { color: rgb(1, 2, 3) }</style>
        \\<body><div id=d></div><script>globalThis.d = document.getElementById('d');</script>
    );
    defer page.close();
    try page.expectEval("const c = getComputedStyle(d); d.style.marginTop = '1px'; [c.color, d.style.marginTop, document.styleSheets[0].cssRules[0].style.color].join(' ')", "rgb(1, 2, 3) 1px rgb(1, 2, 3)");
    try testing.expect(page.browser.scope.existingTable(.css_style_declaration, anyopaque) == null);
}

test "bst598: every kind of CSSStyleDeclaration is made, read, written and let go with its state in its own block" {
    const page = try Page.open(
        \\<!doctype html><style>#d { color: rgb(1, 2, 3); margin-left: 4px }</style>
        \\<body><div id=d style="padding-top: 5px"></div>
        \\<script>globalThis.d = document.getElementById('d');</script>
    );
    defer page.close();
    // Computed: one object per call, live.
    try page.expectEval("const c = getComputedStyle(d); [c.color, c.getPropertyValue('margin-left'), c.paddingTop, getComputedStyle(d) === c].join(' ')", "rgb(1, 2, 3) 4px 5px false");
    try page.expectEval("d.style.color = 'rgb(7, 8, 9)'; getComputedStyle(d).color", "rgb(7, 8, 9)");
    // Inline: the element's [SameObject] declaration.
    try page.expectEval("[d.style.paddingTop, d.style === d.style, d.style.cssText].join(' | ')", "5px | true | padding-top: 5px; color: rgb(7, 8, 9);");
    // A rule's.
    try page.expectEval("const r = document.styleSheets[0].cssRules[0]; r.style.marginLeft = '6px'; [r.style.marginLeft, getComputedStyle(d).marginLeft].join(' ')", "6px 6px");
    // Many made and dropped, then collected with the rest at the Browser's end.
    try page.expectEval("let k = 0; for (let i = 0; i < 2000; i++) k += getComputedStyle(d).color.length; String(k)", "24000");
    try page.expectEval("const e = document.createElement('div'); const s = e.style; s.color = 'red'; e.remove(); s.color", "red");
}
