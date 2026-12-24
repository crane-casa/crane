//! Freeing a node whose teardown has nothing to do (lane parse2, GitHub #680; dom.plain_teardown).
//!
//! A tree's teardown (dom.tree_teardown) ran every node's whole destruction chain. Now a node
//! whose TYPE says that no level of its chain has anything to end, and whose OWN WORDS say that
//! nothing was ever added to it, gives back what it holds and its storage without one. What has to
//! stay true is asked here, with no engine:
//!
//! - every book of the Browser reads what it read before the tree was made: its live nodes, its
//!   DOM memory, each document's referencing nodes, its Instance slots and its heap;
//! - the default is the chain: a type nobody declared, and a node with one word that is not blank;
//! - the books are settled per document, and before anything reads them: at every slice's end, and
//!   before a node that goes through its chain;
//! - a Debug build's audit says what a node's chain would have changed.
//!
//! On a page, with real wrappers, listeners, observers, ranges and custom elements:
//! tests/html/parse2_plain_words_test.zig.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");

const NodeBase = dom.NodeBase;
const Instance = runtime.Instance;
const plain_teardown = dom.plain_teardown;
const Word = plain_teardown.Word;
const Words = plain_teardown.Words;

fn str(text: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(text);
}

fn baseOf(node: *Instance) *NodeBase {
    return dom.instance_bridge.getNodeBase(node) orelse @panic("not a live node");
}

const Page = struct {
    scope: runtime.BrowserScope,
    ctx: runtime.ContextData,
    document: *Instance = undefined,
    /// The nodes a tree is made in need not be this document's alone.
    other: *Instance = undefined,

    fn open(self: *Page) !void {
        interfaces.process_hooks.startHooksForTest();
        self.* = .{ .scope = runtime.BrowserScope.init(testing.allocator), .ctx = try runtime.ContextData.init(testing.allocator, .{}) };
        self.ctx.browser_scope = &self.scope;
        self.document = try self.newDocument();
        self.other = try self.newDocument();
    }

    fn newDocument(self: *Page) !*Instance {
        const document = try interfaces.Document.init(testing.allocator, &self.ctx);
        try dom.document_internals.setContentType(document, "text/html");
        try dom.document_internals.setDocumentType(document, .html);
        return document;
    }

    fn close(self: *Page) void {
        interfaces.Document.deinit(self.document);
        interfaces.Document.deinit(self.other);
        dom.teardown_sweeps.runAll(&self.scope);
        self.scope.deinit();
        self.ctx.deinit();
    }

    fn element(self: *Page, parent: ?*Instance, name: []const u8) !*Instance {
        const made = try interfaces.Document.call_createElement(self.document, str(name), .{ .was_passed = false, .value = undefined });
        return append(parent, made);
    }

    fn text(self: *Page, parent: ?*Instance, data: []const u8) !*Instance {
        return append(parent, try interfaces.Document.call_createTextNode(self.document, str(data)));
    }

    fn append(parent: ?*Instance, node: *Instance) !*Instance {
        if (parent) |p| _ = try interfaces.Node.call_appendChild(p, node);
        return node;
    }

    fn books(self: *Page) Books {
        return .{
            .live_nodes = dom.instance_bridge.entryCount(&self.scope),
            .dom_memory = self.scope.dom_memory.live,
            .instances = self.scope.slab.stats().currently_allocated,
            .referencing = referencing(self.document),
            .referencing_other = referencing(self.other),
        };
    }

    /// A tree of every kind of node that is freed the plain way, on `root`: 3 levels, attributes,
    /// text in the node's word and in a block of its own. Returns how many nodes it added.
    fn furnish(self: *Page, root: *Instance) !usize {
        const names = [_][]const u8{ "div", "span", "p", "a", "ul", "table", "section", "h2", "label", "unknown" };
        var added: usize = 0;
        for (names) |name| {
            const child = try self.element(root, name);
            try dom.element_attributes.set(child, "class", "one two", .{});
            try dom.element_attributes.set(child, "data-of", name, .{});
            _ = try self.text(child, "short");
            const inner = try self.element(child, "b");
            _ = try self.text(inner, "a text that is longer than the node's own word can hold");
            _ = try append(inner, try interfaces.Document.call_createComment(self.document, str("a comment")));
            added += 5;
        }
        return added;
    }
};

const Books = struct {
    live_nodes: usize,
    dom_memory: usize,
    instances: usize,
    referencing: u32,
    referencing_other: u32,
};

fn referencing(document: *Instance) u32 {
    return (dom.refcount.documentCounts(document) orelse @panic("no counts")).referencing_nodes;
}

/// The teardown a tree runs for a child.
const chain = &dom.node_creation.destroyUninserted;

fn only(word: Word) Words {
    return .initOne(word);
}

fn expectWords(expected: Words, node: *NodeBase) !void {
    const refused = plain_teardown.refusedBy(node);
    if (refused.eql(expected)) return;
    std.debug.print("refused by:", .{});
    var it = refused.iterator();
    while (it.next()) |word| std.debug.print(" {s}", .{@tagName(word)});
    std.debug.print("; expected {d} word(s)\n", .{expected.count()});
    return error.WrongWords;
}

test "a tree nothing was added to is freed without a destruction chain, and every book reads what it read before" {
    var page: Page = undefined;
    try page.open();
    defer page.close();
    // The attribute tables and the heap's spans are made once.
    {
        const warm = try page.element(null, "div");
        _ = try page.furnish(warm);
        chain(warm);
    }

    const before = page.books();
    const root = try page.element(null, "div");
    const made = try page.furnish(root);
    try testing.expectEqual(before.live_nodes + made + 1, page.books().live_nodes);
    try testing.expectEqual(before.referencing + made + 1, page.books().referencing);
    var node = baseOf(root).firstChild();
    while (node) |child| : (node = child.next_sibling) {
        try expectWords(.empty, child);
        try expectWords(.empty, child.firstChild().?);
    }

    const freed = dom.tree_teardown.freeAllDescendants(baseOf(root), chain);
    try testing.expectEqual(made, freed.nodes);
    try testing.expectEqual(made, freed.plain);
    try testing.expectEqual(null, baseOf(root).firstChild());
    try testing.expectEqual(before.live_nodes + 1, page.books().live_nodes);
    try testing.expectEqual(before.referencing + 1, page.books().referencing);

    chain(root);
    try testing.expectEqual(before, page.books());
}

test "a document's own children go the same way" {
    var page: Page = undefined;
    try page.open();
    defer page.close();
    const html = try page.element(page.document, "html");
    _ = try page.element(html, "head");
    const body = try page.element(html, "body");
    const made = try page.furnish(body) + 3;
    try testing.expect(baseOf(body).is_connected);

    const freed = dom.tree_teardown.freeAllDescendants(baseOf(page.document), chain);
    try testing.expectEqual(made, freed.nodes);
    try testing.expectEqual(made, freed.plain);
    try testing.expectEqual(@as(u32, 0), referencing(page.document));
}

test "a freed node's slot says its teardown ran, as after its chain" {
    var page: Page = undefined;
    try page.open();
    defer page.close();
    const root = try page.element(null, "div");
    const child = try page.element(root, "p");
    _ = try page.element(root, "p");
    const freed = dom.tree_teardown.freeAllDescendants(baseOf(root), chain);
    defer chain(root);
    try testing.expectEqual(@as(usize, 2), freed.plain);
    // A freed slot's stamp is a legal read (runtime.SlabAllocator).
    try testing.expectEqual(runtime.SlabAllocator.dead_generation, runtime.SlabAllocator.generationOf(child));
    try testing.expect(runtime.instance_lifecycle.isCleanupStarted(child));
    try testing.expect(runtime.instance_lifecycle.isCleanedUp(child));
}

test "the types that are plain, and the ones that are not" {
    // In tests/html: a shadow root goes with its host alone (ins653_dead_hosts_test), and one element of each name of SVG's
    // and MathML's is made and dropped (bind621_named_elements_test).
    const plain = .{
        "Text",                    "Comment",              "HTMLElement",             "HTMLUnknownElement",   "HTMLAnchorElement",
        "HTMLBodyElement",         "HTMLBRElement",        "HTMLDataElement",         "HTMLDataListElement",  "HTMLDivElement",
        "HTMLDListElement",        "HTMLFontElement",      "HTMLHeadElement",         "HTMLHeadingElement",   "HTMLHRElement",
        "HTMLHtmlElement",         "HTMLLabelElement",     "HTMLLegendElement",       "HTMLLIElement",        "HTMLMapElement",
        "HTMLMenuElement",         "HTMLModElement",       "HTMLOListElement",        "HTMLParagraphElement", "HTMLPictureElement",
        "HTMLPreElement",          "HTMLQuoteElement",     "HTMLSpanElement",         "HTMLTableElement",     "HTMLTableRowElement",
        "HTMLTableColElement",     "HTMLTableCellElement", "HTMLTableSectionElement", "HTMLTimeElement",      "HTMLUListElement",
        "HTMLTableCaptionElement", "HTMLButtonElement",    "HTMLSelectElement",       "HTMLSlotElement",      "DocumentFragment",
        "ShadowRoot",              "SVGElement",           "MathMLElement",           "Attr",
        // What these have of their own is made with the first thing that is written to them (GitHub #963): a value, a load, a sheet,
        // contents, the names of a form.
                        "HTMLInputElement",
        "HTMLTextAreaElement",     "HTMLOptionElement",    "HTMLOptGroupElement",     "HTMLFormElement",      "HTMLFieldSetElement",
        "HTMLOutputElement",       "HTMLMeterElement",     "HTMLProgressElement",     "HTMLImageElement",     "HTMLSourceElement",
        "HTMLCanvasElement",       "HTMLTemplateElement",  "HTMLStyleElement",        "HTMLMetaElement",      "HTMLBaseElement",
        "HTMLDetailsElement",      "HTMLDialogElement",    "HTMLAreaElement",         "HTMLScriptElement",    "HTMLLinkElement",
        "HTMLFrameSetElement",
    };
    inline for (plain) |name| {
        if (@field(interfaces, name).vtable.plain_teardown == null) {
            std.debug.print("{s} is freed through its chain\n", .{name});
            return error.NotPlain;
        }
    }
    // Each owns something of its own, or nobody has said that it does not. The last is no node at all, though its level is
    // one of a node's.
    const chained = .{
        "Document",          "DocumentType",     "CDATASection",     "ProcessingInstruction", "HTMLTitleElement", "HTMLFrameElement",
        "HTMLIFrameElement", "HTMLVideoElement", "HTMLAudioElement", "HTMLObjectElement",     "HTMLEmbedElement", "HTMLTrackElement",
        "EventTarget",
    };
    inline for (chained) |name| {
        if (@field(interfaces, name).vtable.plain_teardown != null) {
            std.debug.print("{s} is freed the plain way\n", .{name});
            return error.Plain;
        }
    }
}

test "one word that is not blank sends its node through its chain, and no other" {
    var page: Page = undefined;
    try page.open();
    defer page.close();
    const before = page.books();
    const root = try page.element(null, "div");

    // TYPE: a track's own level owns what it loads.
    const track = try page.element(root, "track");
    try expectWords(only(.type), baseOf(track));
    // SLOT: an engine object is bound to it. Once that is gone nothing of it is left.
    const wrapped = try page.element(root, "p");
    runtime.instance_lifecycle.markWrapped(wrapped);
    try expectWords(only(.slot), baseOf(wrapped));
    runtime.instance_lifecycle.markWrapperGone(wrapped);
    try expectWords(.empty, baseOf(wrapped));
    // RARE: a rare block, whatever is in it.
    const rare = try page.element(root, "p");
    try baseOf(rare).setOwnedNodeName(try baseOf(rare).allocator().dupe(u8, "owned-name"));
    try expectWords(only(.rare), baseOf(rare));
    // COUNTS: a holder, on the node and on one below it.
    const held = try page.element(root, "p");
    const below = try page.text(held, "held");
    dom.refcount.holderRef(baseOf(below));
    try expectWords(only(.counts), baseOf(below));
    try expectWords(only(.counts), baseOf(held));
    dom.refcount.holderDeref(baseOf(below));
    try expectWords(.empty, baseOf(below));
    try expectWords(.empty, baseOf(held));
    // FLAGS: a custom element state other than "uncustomized" and "undefined" (GitHub #1104); a reaction ever enqueued; a shadow
    // host; a state its level makes on first use.
    const custom = try page.element(root, "p");
    baseOf(custom).element.custom_element_state = @backingInt(dom.custom_elements.State.undefined);
    try expectWords(.empty, baseOf(custom));
    baseOf(custom).element.custom_element_state = @backingInt(dom.custom_elements.State.failed);
    try expectWords(only(.flags), baseOf(custom));
    const reacted = try page.element(root, "p");
    baseOf(reacted).element.custom_element_ever_enqueued = true;
    try expectWords(only(.flags), baseOf(reacted));
    baseOf(reacted).element.custom_element_ever_enqueued = false;
    const host = try page.element(root, "p");
    baseOf(host).is_shadow_host = true;
    try expectWords(only(.flags), baseOf(host));
    baseOf(host).is_shadow_host = false;
    // An observer's target, and what the walk and the wrap ask a node, which says nothing here.
    const observed = try page.element(root, "p");
    baseOf(observed).traces_held.waits = true;
    try expectWords(.empty, baseOf(observed));
    dom.intersection_targets.noteObserved(observed);
    try expectWords(only(.flags), baseOf(observed));
    // Which of the two unremarkable places an element's registry is in says nothing.
    const place = baseOf(host).element.registry_place;
    baseOf(host).element.registry_place = .none;
    try expectWords(.empty, baseOf(host));
    baseOf(host).element.registry_place = .node_document;
    try expectWords(.empty, baseOf(host));
    baseOf(host).element.registry_place = .rare;
    try expectWords(only(.flags), baseOf(host));
    baseOf(host).element.registry_place = place;

    // OBJECT: the object of a [SameObject] attribute, kept in the State of a type that has one.
    const anchor = try page.element(root, "a");
    const cached = &anchor.getState(interfaces.HTMLAnchorElement.State).own.cached_relList;
    try expectWords(.empty, baseOf(anchor));
    cached.* = root;
    try expectWords(only(.object), baseOf(anchor));
    cached.* = null;

    // Freed together: the four that are still marked through their chains.
    const nodes = dom.instance_bridge.entryCount(&page.scope) - before.live_nodes - 1;
    const freed = dom.tree_teardown.freeAllDescendants(baseOf(root), chain);
    try testing.expectEqual(nodes, freed.nodes);
    try testing.expectEqual(nodes - 4, freed.plain);
    chain(root);
    try testing.expectEqual(before, page.books());
}

test "a node a live range's boundary point is in is refused by its counts alone, until the point moves on" {
    var page: Page = undefined;
    try page.open();
    defer page.close();
    const before = page.books();
    const root = try page.element(null, "div");
    const above = try page.element(root, "p");
    const inside = try page.element(above, "b");
    _ = try page.text(inside, "x");
    const beside = try page.element(root, "p");

    const range = try interfaces.Document.call_createRange(page.document);
    try interfaces.Range.call_setStart(range, inside, 0);
    try interfaces.Range.call_setEnd(range, inside, 1);
    try expectWords(only(.counts), baseOf(inside));
    try expectWords(only(.counts), baseOf(above));
    try expectWords(.empty, baseOf(beside));
    try interfaces.Range.call_selectNodeContents(range, page.document);
    try expectWords(.empty, baseOf(inside));
    try expectWords(.empty, baseOf(above));
    runtime.Instance.deinit(range);

    try testing.expectEqual(dom.tree_teardown.Freed{ .nodes = 4, .plain = 4 }, dom.tree_teardown.freeAllDescendants(baseOf(root), chain));
    chain(root);
    try testing.expectEqual(before, page.books());
}

test "a table whose collections were never read is freed the plain way, one whose rows were through its chain" {
    var page: Page = undefined;
    try page.open();
    defer page.close();
    const root = try page.element(null, "div");
    defer chain(root);
    const table = try page.element(root, "table");
    const section = try page.element(table, "tbody");
    const row = try page.element(section, "tr");
    _ = try page.element(row, "td");
    for ([_]*Instance{ table, section, row }) |node| try expectWords(.empty, baseOf(node));
    const rows = try interfaces.HTMLTableElement.get_rows(table);
    try testing.expect(plain_teardown.refusedBy(baseOf(table)).contains(.flags));
    try expectWords(.empty, baseOf(section));
    const freed = dom.tree_teardown.freeAllDescendants(baseOf(root), chain);
    try testing.expectEqual(@as(usize, 4), freed.nodes);
    try testing.expectEqual(@as(usize, 3), freed.plain);
    _ = rows;
}

test "a button or a select whose own state was never made is freed the plain way, one that has it through its chain" {
    var page: Page = undefined;
    try page.open();
    defer page.close();
    const before = page.books();
    const root = try page.element(null, "div");
    inline for (.{ interfaces.HTMLButtonElement, interfaces.HTMLSelectElement }, .{ "button", "select" }) |Control, name| {
        const control = try page.element(null, name);
        // A root by itself so far, which its creator holds: a child has neither word (`refusedBy`).
        const of_a_root = Words.initMany(&.{ .counts, .flags });
        try expectWords(of_a_root, baseOf(control));
        // Its state is a block of its own from here on, and owns a copy of the message.
        try Control.call_setCustomValidity(control, str("a message the state owns"));
        try expectWords(of_a_root.unionWith(only(.object)), baseOf(control));
        _ = try Page.append(root, control);
        try expectWords(only(.object), baseOf(control));
    }
    // An insertion gives a button nothing. A select keeps that insertion's stamp, in the same block.
    try expectWords(.empty, baseOf(try page.element(root, "button")));
    try expectWords(only(.object), baseOf(try page.element(root, "select")));
    const freed = dom.tree_teardown.freeAllDescendants(baseOf(root), chain);
    try testing.expectEqual(dom.tree_teardown.Freed{ .nodes = 4, .plain = 1 }, freed);
    chain(root);
    try testing.expectEqual(before, page.books());
}

test "a tree of two documents' nodes: each document lets its own go" {
    var page: Page = undefined;
    try page.open();
    defer page.close();
    const before = page.books();
    const root = try page.element(null, "div");
    // Every second child is the other document's, so each is the other's neighbour in the walk.
    for (0..8) |i| {
        const child = try page.element(root, "p");
        const text = try page.text(child, "x");
        if (i % 2 == 0) continue;
        try dom.node_document.set(child, page.other);
        try dom.node_document.set(text, page.other);
    }
    // One of a third document, and one of a document that is gone: its counts went with it.
    const third = try page.newDocument();
    try dom.node_document.set(try page.element(root, "p"), third);
    try testing.expectEqual(@as(u32, 1), referencing(third));
    const gone = try page.newDocument();
    const orphan = try page.element(root, "p");
    try dom.node_document.set(orphan, gone);
    chain(gone);
    try testing.expect(!baseOf(orphan).documentIsLive());
    try testing.expectEqual(before.referencing + 1 + 8, referencing(page.document));
    try testing.expectEqual(before.referencing_other + 8, referencing(page.other));

    const freed = dom.tree_teardown.freeAllDescendants(baseOf(root), chain);
    try testing.expectEqual(@as(usize, 18), freed.plain);
    try testing.expectEqual(before.referencing + 1, referencing(page.document));
    try testing.expectEqual(before.referencing_other, referencing(page.other));
    try testing.expectEqual(@as(u32, 0), referencing(third));
    interfaces.Document.deinit(third);
    chain(root);
}

test "a tree freed in slices: the books are settled at each one's end" {
    var page: Page = undefined;
    try page.open();
    defer page.close();
    const root = try page.element(null, "div");
    const made = try page.furnish(root);
    const full = page.books();
    var position: dom.tree_teardown.Position = .{};
    var gone: usize = 0;
    var memory = full.dom_memory;
    while (gone < made) {
        const freed = dom.tree_teardown.freeDescendants(baseOf(root), &position, 7);
        try testing.expectEqual(@min(7, made - gone), freed.nodes);
        try testing.expectEqual(freed.nodes, freed.plain);
        gone += freed.nodes;
        const now = page.books();
        try testing.expectEqual(full.live_nodes - gone, now.live_nodes);
        try testing.expectEqual(full.instances - gone, now.instances);
        try testing.expectEqual(full.referencing - gone, now.referencing);
        // At least a slot and a NodeBase a node.
        try testing.expect(memory - now.dom_memory >= freed.nodes * (runtime.SlabAllocator.slot_bytes + @sizeOf(NodeBase)));
        memory = now.dom_memory;
    }
    try testing.expectEqual(null, baseOf(root).firstChild());
    chain(root);
}

test "a node that goes through its chain finds the books of those before it settled" {
    var page: Page = undefined;
    try page.open();
    defer page.close();
    const root = try page.element(null, "div");
    defer chain(root);
    for (0..3) |i| {
        _ = try page.element(root, "p");
        const marked = try page.element(root, "p");
        try dom.element_attributes.set(marked, "id", if (i == 0) "first" else "another", .{});
        runtime.instance_lifecycle.markWrapped(marked);
        _ = try page.element(root, "p");
    }
    // The chain's own teardown, which says what it finds.
    const Seen = struct {
        var live: [9]usize = undefined;
        var referenced: [9]u32 = undefined;
        var count: usize = 0;
        var from: *Page = undefined;

        fn free(node: *Instance) void {
            live[count] = dom.instance_bridge.entryCount(&from.scope);
            referenced[count] = referencing(from.document);
            count += 1;
            chain(node);
        }
    };
    Seen.from = &page;
    Seen.count = 0;
    const all = page.books();
    const freed = dom.tree_teardown.freeAllDescendants(baseOf(root), &Seen.free);
    try testing.expectEqual(@as(usize, 9), freed.nodes);
    try testing.expectEqual(@as(usize, 6), freed.plain);
    // From the end: one plain, then each marked one with the pair before it gone.
    try testing.expectEqualSlices(usize, &.{ all.live_nodes - 1, all.live_nodes - 4, all.live_nodes - 7 }, Seen.live[0..Seen.count]);
    try testing.expectEqualSlices(u32, &.{ all.referencing - 1, all.referencing - 4, all.referencing - 7 }, Seen.referenced[0..Seen.count]);
}

test "the audit finds nothing in a node whose content is released, and names what a level still owns" {
    if (!plain_teardown.audits) return error.SkipZigTest;
    var page: Page = undefined;
    try page.open();
    defer page.close();
    const root = try page.element(null, "div");
    defer chain(root);
    // Nothing of its own: a text of no bytes.
    const empty = try page.text(root, "");
    const all = page.books();
    try testing.expectEqual(@as(usize, 0), plain_teardown.chainDifferences(baseOf(empty)).count());
    // Every book as it was, and the node stands.
    try testing.expectEqual(all, page.books());
    try expectWords(.empty, baseOf(empty));

    // A text nobody released: what a level that owns something would leave behind. Its chain
    // frees the block, empties the State's head and takes the bytes off the DOM memory.
    const data = "a text that is longer than the node's own word can hold";
    const text = try page.text(root, data);
    const differences = plain_teardown.chainDifferences(baseOf(text));
    try testing.expect(differences.contains(.state));
    try testing.expect(differences.contains(.dom_memory));
    try testing.expect(!differences.contains(.level) and !differences.contains(.cleanup) and !differences.contains(.live_nodes) and !differences.contains(.document_counts));
    // The audit put back a head that names the freed block: forget it.
    dom.character_data.Data.ofLeaf(baseOf(text)).reset();
    page.scope.dom_memory.sub(runtime.gc.ExternalMemory.blockBytes(data.len));

    // An element whose rare block nobody looked at.
    const rare = try page.element(root, "p");
    try baseOf(rare).setOwnedNodeName(try baseOf(rare).allocator().dupe(u8, "owned-name"));
    const kept_rare = plain_teardown.chainDifferences(baseOf(rare));
    try testing.expect(kept_rare.contains(.dom_memory));
    baseOf(rare).rare = .{};
}
