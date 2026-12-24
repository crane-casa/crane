//! An image element that nobody gave a source holds nothing of its own (GitHub #650): its requests, its decode() promises
//! and what keeps it while it loads are one block, made when something first needs it
//! (dom.plain_teardown.Level.nothing_until_made). So it is made as a copy of its document's prepared State and freed the
//! short way, and `new Image()` is answered from the call's own words (engines/v8 legacy_factory_functions.zig).
//!
//! It was given the block as it was made, entered in its Browser's table of images, and looked up there again as it died.
//!
//! What this file pins:
//! - what script gives an image that could load sends it through its whole teardown; what it only asks does not;
//! - an image with no block answers what one whose request is unavailable answers;
//! - `new Image()` is the element "create an element" makes, in whatever realm and whoever NewTarget is.
//!
//! tests/html is one executable: the engine may already be started.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const dom = h.dom;
const runtime = h.runtime;
const give_up = @import("give_up");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

const plain_teardown = dom.plain_teardown;

const Given = struct {
    /// What script does to `node`, an image nothing was done to.
    change: []const u8,
    /// What sends it through its whole teardown once its wrapper is gone; null for nothing.
    word: ?plain_teardown.Word,
};

const of_an_image = [_]Given{
    .{ .change = "", .word = null },
    .{ .change = "node.complete; node.currentSrc; node.naturalWidth; node.naturalHeight; node.width; node.height; node.x; node.y; node.src; node.srcset", .word = null },
    .{ .change = "node.alt = 'a'; node.className = 'b'; node.loading = 'lazy'; node.loading = 'eager'; node.decoding = 'async'; node.height = 3", .word = null },
    // In a document that no window shows nothing ever loads.
    .{ .change = "document.implementation.createHTMLDocument('').adoptNode(node); node.src = 'a.png'; node.srcset = 'b.png 2x'; document.adoptNode(node.cloneNode())", .word = null },
    .{ .change = "node.src = ''", .word = .object },
    .{ .change = "node.src = 'data:,x'", .word = .object },
    .{ .change = "node.srcset = ''", .word = .object },
    .{ .change = "node.decode().catch(() => {})", .word = .object },
};

fn whatSendsItTheLongWay() !void {
    const page = try h.Page.open();
    defer page.close();
    for (of_an_image) |given| {
        errdefer std.debug.print("after: {s}\n", .{given.change});
        var source: [512]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&source, "globalThis.node = document.createElement('img'); {s};", .{given.change}));
        const node = try page.node("node");
        // Counted, so that it outlives its wrapper.
        dom.refcount.holderRef(node);
        try page.run("globalThis.node = null;");
        // An update of its image data holds it until its task has run.
        const deadline = give_up.Deadline.default();
        while (true) {
            try page.collect();
            if (node.wrapper.isEmpty()) break;
            if (deadline.expired()) return error.TestConditionNeverCame;
        }
        var words = plain_teardown.refusedBy(node);
        words.remove(.counts);
        const expected: plain_teardown.Words = if (given.word) |word| .initOne(word) else .empty;
        try testing.expectEqual(expected, words);
        dom.refcount.holderDeref(node);
        try page.collect();
    }
}

test "node650: what gives an image something to load sends it through its whole teardown, and what is only asked does not" {
    try h.onFreshThread(whatSendsItTheLongWay);
}

test "node650: an image with nothing of its own answers as one whose request is unavailable" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + got + ', not ' + want); };
        \\  const inert = document.implementation.createHTMLDocument('');
        \\  const answers = (img) => [img.complete, img.currentSrc, img.naturalWidth, img.naturalHeight, img.width, img.height].join();
        \\  for (const d of [document, inert]) for (let i = 0; i < 3; i++) is('no source', answers(d.createElement('img')), 'true,,0,0,0,0');
        \\  // Nothing loads in a document no window shows: the request stays unavailable, and `complete` says so.
        \\  for (const [name, value, want] of [['src', 'a.png', false], ['src', '', true], ['srcset', 'a.png 2x', false], ['srcset', '', false]]) {
        \\    const img = inert.createElement('img'); img.setAttribute(name, value); is(name + ' ' + value, answers(img), want + ',,0,0,0,0');
        \\    const copy = img.cloneNode(); is('its copy', answers(copy), want + ',,0,0,0,0'); img.removeAttribute(name); is('taken off', answers(img), 'true,,0,0,0,0');
        \\  }
        \\  const sized = inert.createElement('img'); sized.setAttribute('width', '7'); sized.height = 9; is('its attributes', answers(sized), 'true,,0,0,7,9');
        \\  return bad.length ? bad.slice(0, 8).join('; ') : 'ok';
        \\})()
    );
}

fn aDecodeWithNoSource() !void {
    const page = try h.Page.open();
    defer page.close();
    // Nothing is coming for it, and the source that it gets later is not what was asked about.
    try page.run(
        \\globalThis.said = [];
        \\const img = document.createElement('img');
        \\img.decode().then(() => said.push('resolved'), (e) => said.push(e.name));
        \\setTimeout(() => { said.push('a source'); img.src = 'data:,x'; }, 0);
    );
    const deadline = give_up.Deadline.default();
    while (true) {
        _ = try page.browser.runEventLoopBlocking(20);
        const held = try page.browser.evaluateScript("said.length > 1");
        defer held.release();
        if (h.engine.toBoolean(page.browser.getRealm() orelse return error.NoRealm, held.borrow())) break;
        if (deadline.expired()) return error.TestConditionNeverCame;
    }
    try page.run("if (said.join() !== 'EncodingError,a source') throw new Error(said.join());");
}

test "node650: decode() of an image with no source is refused at once" {
    try h.onFreshThread(aDecodeWithNoSource);
}

/// Of a hundred calls: a collection or a report may be owed at one.
const nearly_all = 95;

test "node650: new Image() makes its element with no binding entry, on a page that has collected as on a new one" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    // The first one is made by the steps, and says what the next ones are made from.
    try fixture.expectOk("new Image(); new Image() ? 'ok' : ''");
    for (0..2) |_| {
        const direct = try fixture.counter("direct_member_calls");
        try fixture.expectOk(comptime bind621_page.loopOf("if (new Image()) k++;"));
        try testing.expect(try fixture.counter("direct_member_calls") - direct >= nearly_all);
        try fixture.collect();
    }
}

test "node650: new Image() is the element that create an element makes, whoever NewTarget is and whatever its realm" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + String(got) + ', not ' + String(want)); };
        \\  const frame = document.body.appendChild(document.createElement('iframe')), theirs = frame.contentWindow, F = Image, G = theirs.Image;
        \\  class Mine extends Image { constructor(...given) { super(...given); this.mine = 1; } }
        \\  const attributes = (img) => [...img.attributes].map((a) => a.name + '=' + a.value).join();
        \\  for (let round = 0; round < 3; round++) {
        \\    const img = new Image(), like = document.createElement('img');
        \\    is('its prototype', Object.getPrototypeOf(img), HTMLImageElement.prototype); is('its keys', Reflect.ownKeys(img).length, 0); is('its name', img.tagName + img.namespaceURI, like.tagName + like.namespaceURI);
        \\    is('its document', img.ownerDocument, document); is('no attribute', attributes(img), ''); is('no parent', img.parentNode, null); is('an instance', img instanceof Image && img.constructor === HTMLImageElement, true);
        \\    img.mine = round; document.body.append(img); is('kept', document.body.lastChild.mine, round); img.remove(); is('equal', img.isEqualNode(like), true);
        \\    is('with sizes', attributes(new Image(3, 4)), 'width=3,height=4'); is('with one', attributes(new Image('5')), 'width=5'); is('with nothing', attributes(new Image(undefined)), '');
        \\    const mine = new Mine(); is('a subclass', Object.getPrototypeOf(mine) === Mine.prototype && mine.mine === 1 && mine.localName === 'img' && mine instanceof HTMLImageElement, true); is('its size', new Mine(8).width, 8);
        \\    const other = Reflect.construct(Image, [], Object); is('another NewTarget', Object.getPrototypeOf(other), Object.prototype); is('an img all the same', Object.getOwnPropertyDescriptor(Element.prototype, 'localName').get.call(other), 'img');
        \\    const nothing = Reflect.construct(Image, [], Object.assign(function () {}, { prototype: 5 })); is('no prototype', Object.getPrototypeOf(nothing), HTMLImageElement.prototype);
        \\    const far = new G(); is('their prototype', Object.getPrototypeOf(far), theirs.HTMLImageElement.prototype); is('their document', far.ownerDocument, frame.contentDocument);
        \\    const mixed = Reflect.construct(Image, [], G); is('their NewTarget', Object.getPrototypeOf(mixed), theirs.HTMLImageElement.prototype); is('our document', mixed.ownerDocument, document);
        \\    try { Image(); bad.push('called'); } catch (e) { is('called', e instanceof TypeError, true); }
        \\    try { Reflect.apply(Image, new Image(), []); bad.push('applied'); } catch (e) { is('applied', e instanceof TypeError, true); }
        \\  }
        \\  // The factory is its own object: whatever the page puts at its name, or on the prototype, changes no element it makes.
        \\  globalThis.Image = 5; HTMLImageElement.prototype.extra = 'seen'; const late = new F(); is('late', late.extra + late.localName, 'seenimg'); globalThis.Image = F; delete HTMLImageElement.prototype.extra;
        \\  const their_document = frame.contentDocument; frame.remove(); for (let i = 0; i < 2; i++) { try { const gone = new G(); is('a removed frame', gone.ownerDocument, their_document); } catch (e) { bad.push('a removed frame: ' + e); } }
        \\  is('ours still', new Image().ownerDocument, document);
        \\  return bad.length ? bad.slice(0, 8).join('; ') : 'ok';
        \\})()
    );
}

test "node650: Image(), Audio() and Option() of a window whose document is no HTML make HTML elements" {
    // A page with an origin of its own: the frame's is the same.
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.frame = document.createElement('iframe'); frame.onload = () => { globalThis.loaded = true; };
        \\frame.src = URL.createObjectURL(new Blob(['<svg xmlns="http://www.w3.org/2000/svg"><text>x</text></svg>'], { type: 'image/svg+xml' })); document.body.append(frame); 'ok'
    );
    const deadline = give_up.Deadline.default();
    while (true) {
        _ = try fixture.browser.runEventLoopBlocking(20);
        const held = try fixture.browser.evaluateScript("globalThis.loaded === true");
        defer held.release();
        if (h.engine.toBoolean(try fixture.realm(), held.borrow())) break;
        if (deadline.expired()) return error.TestConditionNeverCame;
    }
    // "Creating an element given document, "img", and the HTML namespace": document.createElement('img') is no HTML element there.
    try fixture.expectOk(
        \\(() => {
        \\  const W = frame.contentWindow, html = 'http://www.w3.org/1999/xhtml', bad = [];
        \\  const is = (what, e, name, I, attributes) => { const got = [e.localName, e.namespaceURI, Object.getPrototypeOf(e) === I.prototype, [...e.attributes].map((a) => a.name + '=' + a.value).join(), e.ownerDocument === W.document].join(); const want = [name, html, true, attributes, true].join(); if (got !== want) bad.push(what + ': ' + got); };
        \\  if (W.document.contentType !== 'image/svg+xml' || W.document.createElement('img').namespaceURI !== null) bad.push('the document: ' + W.document.contentType);
        \\  for (let i = 0; i < 3; i++) {
        \\    is('Image()', new W.Image(), 'img', W.HTMLImageElement, ''); is('Image(3, 4)', new W.Image(3, 4), 'img', W.HTMLImageElement, 'width=3,height=4');
        \\    is('Audio()', new W.Audio(), 'audio', W.HTMLAudioElement, 'preload=auto'); is('Option()', new W.Option('t', 'v'), 'option', W.HTMLOptionElement, 'value=v');
        \\  }
        \\  return bad.length ? bad.slice(0, 6).join('; ') : 'ok';
        \\})()
    );
}
