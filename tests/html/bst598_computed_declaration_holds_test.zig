//! A computed declaration (getComputedStyle's object) keeps its element. One
//! of the element itself keeps its wrapper, in the JavaScript object
//! (engines/v8 held_objects.zig): no counted reference of its own. One of a
//! pseudo-element, or of none, is an object with an instance, which holds the
//! element by one counted reference and names it to the collector, through
//! dom.node_holds.NodeMemberHold (GitHub #598 round 3): what every kind of end
//! of it - the collector's, one after an enumeration - lets go again.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const Page = h.Page;
const onFreshThread = h.onFreshThread;
const expectCount = h.expectCount;

fn eachDeclarationHoldsItsElementOnce() !void {
    const page = try Page.open();
    defer page.close();
    try page.run("globalThis.el = document.body.appendChild(document.createElement('div')); el.style.setProperty('--a', '1');");
    const el = try page.node("el");
    try expectCount(1, el, "el, before any getComputedStyle");
    try page.run("globalThis.c = getComputedStyle(el);");
    try expectCount(1, el, "el, its wrapper kept by its own declaration");
    try page.run("globalThis.b = getComputedStyle(el, '::before'); globalThis.none = getComputedStyle(el, '::nonsense');");
    try expectCount(3, el, "el, held by the other two declarations");
    // Reading, and listing the custom properties, takes no other.
    try page.run("if (c.color === '' || none.color !== '' || none.length !== 0) throw new Error('values'); if (c.item(c.length - 1) !== '--a') throw new Error('names');");
    try expectCount(3, el, "el, after reads of all three");
    try page.run("c = null; b = null; none = null;");
    try page.collect();
    try expectCount(1, el, "el, after all three were collected");
    try page.run("for (let i = 0; i < 2000; i++) getComputedStyle(el, i % 2 ? '::before' : null).length;");
    try page.collect();
    try expectCount(1, el, "el, after 2,000 more were made and collected");
}

test "bst598: a computed declaration holds its element by one counted reference and lets it go when it is collected" {
    try onFreshThread(eachDeclarationHoldsItsElementOnce);
}

fn theDeclarationAloneKeepsItsElementsWrapper() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\(() => {
        \\  const t = document.createElement('div'); t.mark = 'kept';
        \\  globalThis.c = getComputedStyle(t);
        \\  globalThis.ref = new WeakRef(t);
        \\})();
    );
    try page.collect();
    try page.collect();
    try page.run("if (ref.deref() === undefined || ref.deref().mark !== 'kept') throw new Error('the element of a held declaration lost its wrapper');");
    try page.run("c = null;");
    try page.collect();
    try page.collect();
    try page.run("if (ref.deref() !== undefined) throw new Error('the element of a dropped declaration is still kept');");
}

test "bst598: a computed declaration alone keeps its element's wrapper, and dropping it lets the wrapper go" {
    try onFreshThread(theDeclarationAloneKeepsItsElementsWrapper);
}
