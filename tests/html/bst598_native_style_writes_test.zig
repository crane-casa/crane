//! Native code that writes an element's inline style - the editing commands,
//! Animation.commitStyles - writes the element's declaration block and never
//! makes its CSSOM object (GitHub #764). Blink's editing and its commitStyles
//! write Element's inline style the same way (Element::SetInlineStyleProperty,
//! EnsureMutableInlineStyle); an object made for the write was a platform
//! object with a wrapper, kept for the element's life, that no script asked
//! for.
//!
//! What script can see of the difference is pinned too: commitStyles updates
//! the style attribute ONCE, after its last property (Web Animations 1, 6.4
//! step 2.6), and the reactions of either run when the operation script
//! called ends (HTML's [CEReactions]), not between two properties.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const native_read_page = @import("native_read_page.zig");

const Page = native_read_page.Page;

const Census = struct {
    styles: usize = 0,

    fn visit(self: *Census, instance: *runtime.Instance) void {
        if (std.mem.eql(u8, instance.vtable.name, "CSSStyleProperties")) self.styles += 1;
    }
};

/// No CSSStyleProperties is alive: nothing here reads `.style`, so one that
/// is was made by native code.
fn expectNoStyleObject(page: Page) !void {
    var census: Census = .{};
    page.browser.scope.slab.forEachLive(&census, Census.visit);
    try testing.expectEqual(@as(usize, 0), census.styles);
}

fn expectEval(page: Page, source: []const u8, expected: []const u8) !void {
    const context = page.browser.current_context orelse return error.NoPage;
    const got = try context.evaluateScriptToString(source, testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

const editor =
    \\globalThis.edit = (html, select, ...command) => {
    \\  const host = document.body.appendChild(document.createElement('div'));
    \\  host.contentEditable = 'true';
    \\  host.innerHTML = html;
    \\  host.focus();
    \\  getSelection().selectAllChildren(select ? host.querySelector(select) : host);
    \\  document.execCommand('styleWithCSS', false, 'true');
    \\  document.execCommand(...command);
    \\  const out = host.innerHTML;
    \\  host.remove();
    \\  return out;
    \\};
    \\'ok'
;

fn editingWrites(page: Page) !void {
    try expectEval(page, editor, "ok");
    // Set (style_values.setInline).
    try expectEval(page, "edit('<p>foo</p>', 'p', 'foreColor', false, '#ff0000')", "<p><span style=\"color: rgb(255, 0, 0);\">foo</span></p>");
    // Unset, and the attribute left empty dropped (style_values.removeInline).
    try expectEval(page, "edit('<p><span style=\"font-weight: bold\">foo</span></p>', 'span', 'bold')", "<p>foo</p>");
    try expectEval(page, "edit('<p><span id=\"s\" style=\"font-weight: bold; color: red\">foo</span></p>', 'span', 'bold')", "<p><span id=\"s\" style=\"color: red;\">foo</span></p>");
    // The alignment (common.setInlineStyleProperty).
    try expectEval(page, "edit('<p>foo</p>', 'p', 'justifyCenter')", "<p style=\"text-align: center;\">foo</p>");
    // Outdent's margin, padding and border (indent.unsetStyleProperty).
    try expectEval(page, "edit('<blockquote style=\"margin: 1px; padding: 2px; color: red\"><p>foo</p></blockquote>', 'p', 'outdent')", "<div style=\"color: red;\"><p>foo</p></div>");
    try expectNoStyleObject(page);
}

test "bst598: an editing command that writes an inline style makes no CSSOM object" {
    try native_read_page.onPage(editingWrites);
}

const committer =
    \\globalThis.log = [];
    \\customElements.define('x-commit', class extends HTMLElement {
    \\  static get observedAttributes() { return ['style']; }
    \\  attributeChangedCallback(name, before, after) { log.push(before + ' -> ' + after); }
    \\});
    \\globalThis.commit = (target) => {
    \\  document.body.appendChild(target);
    \\  const observer = new MutationObserver(() => {});
    \\  observer.observe(target, { attributes: true, attributeOldValue: true });
    \\  const animation = target.animate({ marginLeft: ['0px', '100px'], opacity: [0, 1] }, 1000);
    \\  animation.pause(); animation.currentTime = 500;
    \\  animation.commitStyles(); animation.commitStyles();
    \\  animation.cancel();
    \\  return observer.takeRecords().map(r => r.oldValue).join('|') + '; ' + target.getAttribute('style');
    \\};
    \\'ok'
;

fn commitWrites(page: Page) !void {
    try expectEval(page, committer, "ok");
    // One record for two properties; none for the second commit, which
    // changes nothing.
    try expectEval(page, "const d = document.createElement('div'); d.setAttribute('style', 'color: red'); commit(d)", "color: red; color: red; margin-left: 50px; opacity: 0.5;");
    try expectEval(page, "commit(document.createElementNS('http://www.w3.org/2000/svg', 'svg'))", "; margin-left: 50px; opacity: 0.5;");
    try expectEval(page, "commit(document.createElementNS('http://www.w3.org/1998/Math/MathML', 'math'))", "; margin-left: 50px; opacity: 0.5;");
    try expectEval(page, "commit(document.createElement('x-commit')); log.join('|')", "null -> margin-left: 50px; opacity: 0.5;");
    try expectNoStyleObject(page);
}

test "bst598: commitStyles updates the style attribute once and makes no CSSOM object" {
    try native_read_page.onPage(commitWrites);
}

fn scriptsObjectSeesNativeWrites(page: Page) !void {
    // An object script holds reads what native code wrote: both are the
    // element's one block.
    try expectEval(page,
        \\const t = document.body.appendChild(document.createElement('div'));
        \\const s = t.style; s.color = 'red';
        \\const a = t.animate({ opacity: [0, 1] }, 1000); a.pause(); a.currentTime = 500;
        \\a.commitStyles(); a.cancel();
        \\const seen = s.opacity; s.removeProperty('opacity');
        \\[s === t.style, seen, s.cssText, t.getAttribute('style')].join('|')
    , "true|0.5|color: red;|color: red;");
}

test "bst598: a style object script holds reads what commitStyles wrote" {
    try native_read_page.onPage(scriptsObjectSeesNativeWrites);
}
