//! What the suite's tests do, in plain words: the headings of /performance/'s
//! lists of single tests (linux_report.zig: the widest gaps, and
//! what changed since the build before), and what a pointer reads on a row of
//! "Every test". What each test measures, to the last detail:
//! docs/performance.md, "What each workload measures".
//!
//! Every test has words, for the lists change with each round: on the page's
//! first day six of its eight changes stood under a bare name (GitHub #1161).
//! `perf_bench check-suite`, which `zig build perf-bench-test` and `zig build
//! test` run, names a row of a round that has none (`missing`), one that has
//! another's (`alike`), and words whose test is gone (`unknown`).
//!
//! Writing them: what a page does in one call of the test, as somebody who
//! writes pages says it, in one short line that no other test has. A member is
//! written as a page writes it (`document.adoptedStyleSheets`), and where it is
//! no call the words say whether it is read or set.

const std = @import("std");
const Allocator = std.mem.Allocator;
const suite = @import("suite.zig");

const Row = struct { []const u8, []const u8 };

/// A test's name in the suite, and its words. One that does another's work in
/// a page of its own (`places`) takes the other's: `query.qsa-is` is no test,
/// it is what `query.qsa-is-small` and `query.qsa-is-large` do.
pub const table = [_]Row{
    .{ "a11y.snapshot-docs", "An agent’s snapshot of a documentation page" },
    .{ "blob.construct", "new Blob() and new File()" },
    .{ "blob.filereader-memory", "new FileReader() and readAsArrayBuffer() of 256 bytes" },
    .{ "blob.slice", "blob.slice()" },
    .{ "blob.structured-clone", "structuredClone() of a Blob and a File" },
    .{ "blob.text-memory", "new Blob() and its text()" },
    .{ "canvas.chart", "Drawing a chart on a canvas" },
    .{ "canvas.clear-small", "Clearing a small part of a canvas" },
    .{ "canvas.clear-whole", "Clearing a whole canvas" },
    .{ "canvas.fill-small", "Filling a small rectangle on a canvas" },
    .{ "canvas.fill-whole", "Filling a whole canvas" },
    .{ "canvas.read-chart", "Drawing a chart and reading its pixels" },
    .{ "dom.append-node", "append() of an element, and its remove()" },
    .{ "dom.append-several", "append() of two nodes, two strings and a number" },
    .{ "dom.attach-shadow", "A new element and its attachShadow()" },
    .{ "dom.attribute-number", "setAttribute() of two numbers" },
    .{ "dom.attribute-observed", "setAttribute() of an attribute that a custom element observes" },
    .{ "dom.attribute-on-off", "setAttribute() and removeAttribute()" },
    .{ "dom.attribute-toggle", "toggleAttribute()" },
    .{ "dom.attribute-unobserved", "setAttribute() of an attribute that a custom element does not observe" },
    .{ "dom.before-replace", "before(), replaceWith() and remove()" },
    .{ "dom.build-tree", "Building a tree of 1,000 nodes" },
    .{ "dom.children-read", "Reading element.children" },
    .{ "dom.class-list", "classList.toggle()" },
    .{ "dom.class-on-off", "classList.add() and classList.remove()" },
    .{ "dom.clone-node", "cloneNode(true) of 1,000 nodes" },
    .{ "dom.component-drop", "Making a component with a shadow root and dropping it" },
    .{ "dom.create-element", "document.createElement()" },
    .{ "dom.create-element-kinds", "document.createElement() of forty kinds of elements in turn" },
    .{ "dom.create-element-ns", "document.createElementNS() of an SVG element" },
    .{ "dom.custom-component", "Making a custom element with a shadow root and a listener" },
    .{ "dom.custom-create", "document.createElement() of a custom element" },
    .{ "dom.custom-upgrade", "A custom element made by innerHTML" },
    .{ "dom.dataset", "element.dataset: one name set, two read" },
    .{ "dom.dialog-modal", "dialog.showModal() and dialog.close()" },
    .{ "dom.document-body", "Reading document.body" },
    .{ "dom.document-get-element-by-id", "document.getElementById()" },
    .{ "dom.document-get-element-by-id-hoisted", "getElementById() of a document kept in a variable" },
    .{ "dom.document-named-item", "A form or an image by its name, as document.name" },
    .{ "dom.document-named-miss", "document.name, where nothing has that name" },
    .{ "dom.document-named-shadow", "Reading document.cookie beside a form named cookie" },
    .{ "dom.document-read", "Reading window.document" },
    .{ "dom.element-drop", "Making an element and dropping it" },
    .{ "dom.element-drop-in-listener", "Making an element and dropping it, in a listener" },
    .{ "dom.element-drop-in-timer", "Making an element and dropping it, in a timer" },
    .{ "dom.event-ctor", "new Event()" },
    .{ "dom.event-ctor-dict", "new Event() with its options" },
    .{ "dom.find-all", "querySelectorAll('*') that finds 2,000 elements" },
    .{ "dom.find-all-changed", "Finding 2,000 elements after a change of the page" },
    .{ "dom.find-remove-each", "Finding 1,000 elements and removing each of them" },
    .{ "dom.first-attributes", "A new element’s first attributes" },
    .{ "dom.first-by-class", "A new element’s first getElementsByClassName()" },
    .{ "dom.first-by-tag", "A new element’s first getElementsByTagName()" },
    .{ "dom.first-child", "Reading element.firstChild" },
    .{ "dom.first-child-kinds", "Reading element.firstChild of eight kinds of elements in turn" },
    .{ "dom.first-child-nodes", "A new element’s first childNodes" },
    .{ "dom.first-children", "A new element’s first children" },
    .{ "dom.first-class-add", "A new element’s first classList.add()" },
    .{ "dom.first-class-list", "A new element’s first classList" },
    .{ "dom.first-dataset", "A new element’s first dataset" },
    .{ "dom.first-dataset-set", "Writing a new element’s dataset" },
    .{ "dom.first-style", "A new element’s first style" },
    .{ "dom.first-style-set", "Writing a new element’s style" },
    .{ "dom.form-named", "A form’s control by its name, as form.name" },
    .{ "dom.fragment", "appendChild() of a DocumentFragment" },
    .{ "dom.get-attribute-kinds", "getAttribute() of eight kinds of elements in turn" },
    .{ "dom.get-elements-by-class", "getElementsByClassName(), its length and an item" },
    .{ "dom.getter-loop", "Reading element.id" },
    .{ "dom.inner-html-controls", "Setting innerHTML to a list of 100 items with a checkbox, a button and a field each" },
    .{ "dom.inner-html-get", "Reading innerHTML" },
    .{ "dom.inner-html-set", "Setting innerHTML to a list of 100 items" },
    .{ "dom.insert-adjacent-html", "insertAdjacentHTML()" },
    .{ "dom.insert-ids", "Rows with an id each, put into a list and taken out" },
    .{ "dom.insert-remove", "removeChild() and insertBefore() in a list of 100" },
    .{ "dom.keep-elements", "Making elements and keeping the last 100,000" },
    .{ "dom.keep-texts", "Making texts and keeping the last 100,000" },
    .{ "dom.list-for-of", "for (const item of list) over 1,000 nodes" },
    .{ "dom.list-index-of", "indexOf() over 1,000 child nodes" },
    .{ "dom.live-class-each", "Setting className of an item of a kept getElementsByClassName()" },
    .{ "dom.live-first", "getElementsByTagName('a')[0] after an element came or went" },
    .{ "dom.live-name-each", "Setting title of an item of a kept getElementsByName()" },
    .{ "dom.live-tag-each", "Setting href of an item of a kept getElementsByTagName()" },
    .{ "dom.matches", "element.matches() of a selector of four steps" },
    .{ "dom.matches-simple", "element.matches('div')" },
    .{ "dom.method-loop", "element.hasAttribute()" },
    .{ "dom.node-iterator-new", "document.createNodeIterator()" },
    .{ "dom.node-iterator-next", "nodeIterator.nextNode()" },
    .{ "dom.node-type", "Reading element.nodeType" },
    .{ "dom.node-type-kinds", "Reading element.nodeType of eight kinds of elements in turn" },
    .{ "dom.parse-walk", "An element made by innerHTML and looked at for the first time" },
    .{ "dom.query-selector", "querySelector() of a class below an id" },
    .{ "dom.query-selector-all", "querySelectorAll() of a selector of four steps" },
    .{ "dom.range-around-word", "A new range around a word" },
    .{ "dom.range-move", "Moving a range to another text" },
    .{ "dom.range-select-node", "range.selectNode()" },
    .{ "dom.reorder", "Moving the last item of a list to its start" },
    .{ "dom.replace-children", "replaceChildren() with a node, with another and with none" },
    .{ "dom.self-read", "Reading window.self" },
    .{ "dom.set-get-attribute", "setAttribute() and getAttribute()" },
    .{ "dom.setter-loop", "Setting element.id" },
    .{ "dom.signal-read", "Reading controller.signal" },
    .{ "dom.slot-assignment", "An element with a shadow root and slots, filled and changed" },
    .{ "dom.small-tree", "A list item with a link, put in and taken out" },
    .{ "dom.spread-list", "[...list] of 1,000 nodes" },
    .{ "dom.template-mount", "A copy of a template’s content, put in and taken out" },
    .{ "dom.text-content", "Reading textContent, and setting that of a child" },
    .{ "dom.text-drop", "Making a text node and dropping it" },
    .{ "dom.text-drop-in-listener", "Making a text node and dropping it, in a listener" },
    .{ "dom.text-typographic", "Setting textContent to a text with curly quotes" },
    .{ "dom.tree-walker-filter", "A call of a TreeWalker’s filter that makes an object" },
    .{ "dom.tree-walker-filter-function", "treeWalker.nextNode() with a filter function" },
    .{ "dom.tree-walker-filter-object", "treeWalker.nextNode() with a filter object" },
    .{ "dom.tree-walker-new", "document.createTreeWalker()" },
    .{ "dom.tree-walker-next", "treeWalker.nextNode()" },
    .{ "dom.tree-walker-set-current", "Setting treeWalker.currentNode" },
    .{ "dom.tree-walker-texts", "A new TreeWalker, and the five texts of a paragraph" },
    .{ "dom.walk-kinds", "One node of a walk over a part of the page" },
    .{ "dom.window-location", "Reading window.location" },
    .{ "dump.links-docs", "An agent’s list of the links of a documentation page" },
    .{ "dump.markdown-docs", "An agent’s copy of a documentation page as Markdown" },
    .{ "dump.markdown-fit-docs", "An agent’s copy of a page’s main part as Markdown" },
    .{ "encoding.base64-decode", "atob() of 60,000 bytes" },
    .{ "encoding.base64-encode", "btoa() of 60,000 characters" },
    .{ "encoding.decode-view", "textDecoder.decode() of a short text" },
    .{ "encoding.encode-into", "textEncoder.encodeInto() of a short text" },
    .{ "encoding.encode-long", "textEncoder.encode() of 2,000 characters" },
    .{ "encoding.encode-text", "textEncoder.encode() of a short text" },
    .{ "events.add-remove-listener", "addEventListener() and removeEventListener()" },
    .{ "events.add-remove-many", "Adding a listener beside 1,000 others" },
    .{ "events.add-remove-once", "Adding and removing a listener with { once: true }" },
    .{ "events.check", "click() of a checkbox" },
    .{ "events.click", "click() of a button" },
    .{ "events.click-heard", "click() of a button with a listener" },
    .{ "events.composed-path", "An event whose listener asks for composedPath()" },
    .{ "events.create-init", "document.createEvent() and initEvent()" },
    .{ "events.custom-event", "A new CustomEvent at an element with a listener" },
    .{ "events.dispatch", "A new event through ten levels that all listen" },
    .{ "events.handler-set", "Setting element.onclick, and setting it to null" },
    .{ "events.listener", "dispatchEvent() at an element with a listener" },
    .{ "events.listener-object", "dispatchEvent() at an element with a handleEvent() object" },
    .{ "events.listener-once", "A listener with { once: true }, added and called" },
    .{ "events.signal-handler", "dispatchEvent() at an AbortSignal with an onabort" },
    .{ "events.target-add-remove", "Adding and removing the listener of an EventTarget" },
    .{ "events.target-listener", "dispatchEvent() at an EventTarget with a listener" },
    .{ "events.target-listener-object", "dispatchEvent() at an EventTarget with a handleEvent() object" },
    .{ "events.target-many-types", "An event at a target with listeners of 1,000 types" },
    .{ "events.target-new-event", "A new CustomEvent at an EventTarget with a listener" },
    .{ "events.target-unheard", "dispatchEvent() at an EventTarget that nobody listens to" },
    .{ "events.unheard", "An event ten levels deep that nobody listens to" },
    .{ "events.window-listener", "dispatchEvent() at the window with a listener" },
    .{ "events.window-new-event", "A new CustomEvent at the window with a listener" },
    .{ "exceptions.construct", "new DOMException()" },
    .{ "exceptions.failed-call", "A call that throws, caught" },
    .{ "fetch.data-url-text", "fetch() of a data: URL, and its text()" },
    .{ "fetch.loopback-br", "fetch() of a text packed with Brotli" },
    .{ "fetch.loopback-gzip", "fetch() of a text packed with gzip" },
    .{ "fetch.loopback-json", "fetch() of 2,000 records, and their json()" },
    .{ "fetch.loopback-small", "fetch() of 1 KB" },
    .{ "fetch.loopback-stream", "Reading a 4 MB answer piece by piece" },
    .{ "fetch.request-construct", "new Request()" },
    .{ "fetch.response-headers", "new Response() and its headers" },
    .{ "fetch.response-text", "new Response() and its text()" },
    .{ "frames.about-blank", "An empty iframe, put in and taken out" },
    .{ "frames.srcdoc-load", "An iframe that loads its srcdoc" },
    .{ "images.decode-jpeg", "Decoding a JPEG" },
    .{ "images.decode-png", "Decoding a PNG" },
    .{ "images.load-jpeg", "Loading a JPEG" },
    .{ "images.load-png", "Loading a PNG" },
    .{ "json.parse", "JSON.parse() of 1 MB" },
    .{ "json.stringify-cut", "JSON.stringify() of 1 MB, its texts cut out of a longer one" },
    .{ "json.stringify-parsed", "JSON.stringify() of 1 MB that came out of JSON.parse()" },
    .{ "layout.point-end", "elementFromPoint() at the end of a page of 3,000 elements" },
    .{ "layout.point-top", "elementFromPoint() at the beginning of a page of 3,000 elements" },
    .{ "layout.read-1000", "Reading offsetWidth while nothing changes" },
    .{ "layout.thrash-100", "Reading offsetWidth after a width changed, in a page of 100 rows" },
    .{ "layout.thrash-1000", "Reading offsetWidth after a width changed, in a page of 1,000 rows" },
    .{ "load.after-rows", "Loading a small page after one with 12,000 rows" },
    .{ "load.app", "Loading a page that an app draws" },
    .{ "load.docs", "Loading a documentation page" },
    .{ "load.kept", "Loading 1,500 rows; pages kept for Back: Crane 8, Chrome 6, Firefox 3, Safari 2" },
    .{ "load.news", "Loading a news page" },
    .{ "memory.idle-page", "A small page, left alone" },
    .{ "memory.instances", "Four copies of the browser at once" },
    .{ "memory.page-growth", "Thirty pages in one tab, one after another" },
    .{ "observers.intersection-construct", "new IntersectionObserver(), observe() and disconnect()" },
    .{ "observers.mutation-construct", "new MutationObserver(), observe() and disconnect()" },
    .{ "observers.mutation-deliver", "A change that a MutationObserver is told of" },
    .{ "observers.mutation-deliver-in-listener", "A change that a MutationObserver is told of after a listener" },
    .{ "observers.mutation-take", "An attribute set, and mutationObserver.takeRecords()" },
    .{ "observers.resize-construct", "new ResizeObserver(), observe() and disconnect()" },
    .{ "overhead.empty", "Nothing: what the measuring itself costs" },
    .{ "parser.document-write", "document.write() of 300 KB in 400 pieces" },
    .{ "parser.dom-parser", "domParser.parseFromString() of 300 KB" },
    .{ "parser.inner-html-large", "Setting innerHTML to 300 KB" },
    .{ "query.agent-aria-scan", "Finding every element with a role or an ARIA attribute" },
    .{ "query.agent-by-label", "Finding a field by its label" },
    .{ "query.agent-by-role", "Finding a button by its role and name" },
    .{ "query.agent-by-test-id", "Finding an element by its data-testid" },
    .{ "query.agent-by-text", "Finding an element by its text" },
    .{ "query.agent-interactive", "Finding everything that can be clicked or typed in" },
    .{ "query.closest-hit", "element.closest() that finds an ancestor" },
    .{ "query.closest-miss", "element.closest() that finds none" },
    .{ "query.few-by-id", "document.querySelectorAll() of an id" },
    .{ "query.few-mixed", "querySelectorAll('.a > .x, i') among ten elements" },
    .{ "query.few-none", "querySelectorAll() that finds none of ten elements" },
    .{ "query.few-read", "querySelectorAll() that finds three, and each of them read" },
    .{ "query.few-two", "querySelectorAll() that finds two of ten elements" },
    .{ "query.get-element-by-id-hit", "document.getElementById()" },
    .{ "query.get-element-by-id-miss", "document.getElementById() of an id that is not there" },
    .{ "query.get-element-by-id-renamed", "Changing an id, and finding the element by it" },
    .{ "query.get-elements-by-name", "document.getElementsByName()" },
    .{ "query.get-elements-by-name-mutated", "Changing a name, and finding the input by it" },
    .{ "query.get-elements-by-tag-live", "A kept getElementsByTagName(), read after a change" },
    .{ "query.matches-attr", "element.matches() of attribute selectors" },
    .{ "query.matches-compound", "element.matches() of long selectors" },
    .{ "query.matches-logical", "element.matches() with :is(), :where() and :not()" },
    .{ "query.matches-mix", "element.matches() of 32 selectors in turn" },
    .{ "query.matches-relational", "element.matches() with :has() and ~" },
    .{ "query.matches-structural", "element.matches() with :nth-child() and :first-child" },
    .{ "query.qs-attr", "querySelector() of attribute selectors" },
    .{ "query.qs-compound", "querySelector() of long selectors" },
    .{ "query.qs-logical", "querySelector() with :is(), :where() and :not()" },
    .{ "query.qs-mix", "querySelector() of 32 selectors in turn" },
    .{ "query.qs-relational", "querySelector() with :has() and ~" },
    .{ "query.qs-structural", "querySelector() with :nth-child() and :first-child" },
    .{ "query.qsa-attr-case-insensitive", "querySelectorAll('[data-x=\"Y\" i]')" },
    .{ "query.qsa-attr-equals", "querySelectorAll('[data-x=\"y\"]')" },
    .{ "query.qsa-attr-prefix", "querySelectorAll('a[href^=\"/p/1\"]')" },
    .{ "query.qsa-attr-presence", "querySelectorAll('[data-x]')" },
    .{ "query.qsa-attr-substring", "querySelectorAll('a[href*=\"/p/12\"]')" },
    .{ "query.qsa-first-child", "querySelectorAll('li:first-child')" },
    .{ "query.qsa-generated", "querySelectorAll() of a new selector each time" },
    .{ "query.qsa-has", "querySelectorAll('article:has(li.hot > .leaf)')" },
    .{ "query.qsa-has-ancestor", "querySelectorAll('article:has(input[disabled]) .title')" },
    .{ "query.qsa-has-child", "querySelectorAll('li:has(> .leaf)')" },
    .{ "query.qsa-is", "querySelectorAll('.card :is(h3, .tag, a.link)')" },
    .{ "query.qsa-long-compound", "querySelectorAll() of one long selector" },
    .{ "query.qsa-mix", "querySelectorAll() of 32 selectors in turn" },
    .{ "query.qsa-not-list", "querySelectorAll('li:not(.hot, .last, [data-x=\"Y\"])')" },
    .{ "query.qsa-nth-child-of", "querySelectorAll('li:nth-child(2n+1 of .hot)')" },
    .{ "query.qsa-nth-of-type", "querySelectorAll('li:nth-of-type(2n)')" },
    .{ "query.qsa-only-child", "querySelectorAll('em:only-child')" },
    .{ "query.qsa-sibling-adjacent", "querySelectorAll('.title + .tag')" },
    .{ "query.qsa-sibling-general", "querySelectorAll('.title ~ .link')" },
    .{ "query.qsa-where", "querySelectorAll(':where(.card-head, .card-foot) > a')" },
    .{ "query.xpath-attribute", "Finding buttons by an attribute, by XPath" },
    .{ "query.xpath-cell", "Finding a card’s heading from the card, by XPath" },
    .{ "query.xpath-class", "Finding elements by their class, by XPath" },
    .{ "query.xpath-id", "Finding an id by XPath" },
    .{ "query.xpath-name", "Finding elements by their name, by XPath" },
    .{ "query.xpath-position", "Finding the second item of every list, by XPath" },
    .{ "query.xpath-text", "Finding buttons by their text, by XPath" },
    .{ "signals.any", "AbortSignal.any() of two signals" },
    .{ "signals.controller-heard", "An AbortController made and aborted, with a listener" },
    .{ "signals.controller-unheard", "An AbortController made and aborted" },
    .{ "signals.first-read", "An AbortController made, and its signal" },
    .{ "startup.idle-page", "Starting the browser, until a small page is loaded" },
    .{ "storage.cookie-set-get", "Setting document.cookie and reading it" },
    .{ "storage.local-set-get", "localStorage.setItem() and getItem()" },
    .{ "storage.local-set-listened", "localStorage.setItem() that a frame listens to" },
    .{ "streams.blob-stream", "A small Blob’s stream(), read to its end" },
    .{ "streams.body-pipe-to", "A 2 MB body through pipeThrough() and pipeTo()" },
    .{ "streams.enqueue-read", "One chunk of a ReadableStream, made and read" },
    .{ "streams.pipe-through-decoder", "A short body through a TextDecoderStream" },
    .{ "streams.pipe-to", "One chunk through pipeTo()" },
    .{ "streams.reader", "new ReadableStream() and its getReader()" },
    .{ "streams.transform-chain", "One chunk through three TransformStreams" },
    .{ "style.adopted-array-construct", "A new shadow root’s adoptedStyleSheets" },
    .{ "style.adopted-push-pop", "adoptedStyleSheets.push() and pop()" },
    .{ "style.adopted-read", "Reading a sheet of document.adoptedStyleSheets" },
    .{ "style.adopted-set", "Setting document.adoptedStyleSheets" },
    .{ "style.component-styles", "A component with the style element that the others have" },
    .{ "style.component-styles-own", "A component with a style element that no other has" },
    .{ "style.frame-long-sheets", "A frame of a page with long style sheets and rows that snap" },
    .{ "style.computed-read", "getComputedStyle(), and a property of it" },
    .{ "style.computed-read-form", "getComputedStyle() in a form, and a property of it" },
    .{ "style.computed-read-toggle", "getComputedStyle() after a class changed, in a page of 3,000 elements" },
    .{ "style.css-escape", "CSS.escape()" },
    .{ "style.css-supports", "CSS.supports()" },
    .{ "style.custom-one", "Reading clientHeight after a variable of the parent changed" },
    .{ "style.custom-shared-3000", "Restyling 3,000 elements that share the root’s variables" },
    .{ "style.custom-unique-3000", "Restyling 3,000 elements with their own variables" },
    .{ "style.focus-loop", "input.focus()" },
    .{ "style.geometry-read", "Reading clientHeight while nothing changes" },
    .{ "style.geometry-read-ancestor-toggle", "Reading clientHeight after the class of a section changed" },
    .{ "style.geometry-read-atomic-insert", "getBoundingClientRect() after an insertion, in a page of atomic CSS" },
    .{ "style.geometry-read-background-toggle", "Reading clientHeight after the background of the body changed" },
    .{ "style.geometry-read-defined", "Reading clientHeight after a custom element was defined" },
    .{ "style.geometry-read-has-ancestor-toggle", "Reading clientHeight after a class changed that .section:has() asks for" },
    .{ "style.geometry-read-has-append", "Reading clientHeight after a row came in, under :has() rules" },
    .{ "style.geometry-read-has-insert", "Reading clientHeight after an element came in that :has() asks for" },
    .{ "style.geometry-read-has-subject", "Reading clientHeight after a class changed that body:has() asks for" },
    .{ "style.geometry-read-has-toggle", "Reading clientHeight after a class changed that :has() asks for" },
    .{ "style.geometry-read-insert", "Reading clientHeight after an empty text came in" },
    .{ "style.geometry-read-insert-button", "Reading clientHeight after a button came in" },
    .{ "style.geometry-read-prepend", "Reading clientHeight after a card came in as the first" },
    .{ "style.geometry-read-same-class", "Reading clientHeight after a class was set to what it was" },
    .{ "style.geometry-read-svg-attr", "Reading clientHeight after an SVG path changed" },
    .{ "style.geometry-read-text", "Reading clientHeight after a text changed" },
    .{ "style.geometry-read-toggle", "Reading clientHeight after a class changed" },
    .{ "style.hydration-batch", "Reading clientHeight after 25 classes changed" },
    .{ "style.hydration-write-read", "Reading clientHeight after a class changed, on another card each time" },
    .{ "style.inner-text", "Reading innerText of a form" },
    .{ "style.inner-text-docs", "Reading innerText of a documentation page" },
    .{ "style.rule-change", "Setting a color in one of a sheet’s 1,000 rules" },
    .{ "style.rule-insert", "insertRule() and deleteRule() in a sheet of 1,000 rules" },
    .{ "style.rule-insert-nested", "insertRule() and deleteRule() of a rule with rules in it" },
    .{ "style.rule-insert-read", "insertRule() and deleteRule(), a style read between them" },
    .{ "style.rules-read", "Reading the selector and the style of each of 1,000 rules" },
    .{ "style.sheet-text", "A new CSSStyleSheet and replaceSync() of three rules" },
    .{ "style.sheet-text-1000", "A new CSSStyleSheet and replaceSync() of 1,000 rules" },
    .{ "style.site-first", "The first style of all elements, in a page like a site’s" },
    .{ "style.site-insert", "A list item that comes in, and its colors, in a page like a site’s" },
    .{ "style.site-menu", "A menu that opens, and its styles, in a page like a site’s" },
    .{ "style.site-theme", "Every color after a change of theme, in a page like a site’s" },
    .{ "style.write-color", "Setting style.backgroundColor" },
    .{ "style.write-number", "Setting style.opacity" },
    .{ "style.write-sides", "Setting style.margin" },
    .{ "style.write-transform", "Setting style.transform" },
    .{ "timers.animation-frame-moved", "Asking for an animation frame again" },
    .{ "timers.animation-frame-moved-among", "Asking for a frame again beside 1,000 others" },
    .{ "timers.message-channel", "A message through a MessageChannel" },
    .{ "timers.message-channel-new", "new MessageChannel() and its ports" },
    .{ "timers.post-message-frame", "postMessage() to a frame’s window" },
    .{ "timers.post-message-self", "postMessage() to the page’s own window" },
    .{ "timers.promise-chain", "One then() of a long chain of promises" },
    .{ "timers.queue-microtask", "queueMicrotask()" },
    .{ "timers.set-timeout-batch", "setTimeout(0), 5,000 at once" },
    .{ "timers.set-timeout-batch-frame", "setTimeout(0) of a frame’s window, 15,000 at once" },
    .{ "timers.timeout-and-message", "setTimeout(0) and postMessage() in turn" },
    .{ "url.anchor-href-set", "Setting anchor.href" },
    .{ "url.anchor-search-get", "Reading anchor.search" },
    .{ "url.construct", "new URL() and its href" },
    .{ "url.reflect", "Reading script.src, link.href and form.action" },
    .{ "url.search-params", "new URL() and its searchParams.get()" },
    .{ "url.set-parts", "Setting url.pathname, url.search and url.hash" },
    .{ "workers.four-at-once", "Four workers at work at once" },
    .{ "workers.start-stop", "Starting a worker and stopping it" },
    .{ "workers.start-work-stop", "Starting a worker, its work, and stopping it" },
    .{ "xhr.loopback-small", "XMLHttpRequest of 1 KB" },
};

/// The ends of a name that say in which page the test runs, and their words
/// after its work's. A name of `table` that ends so has its own words.
const places = [_]Row{
    .{ "-small", " in a page of 3,000 elements" },
    .{ "-large", " in a page of 53,000 elements" },
    .{ "-100", ", in a page of 100 elements" },
    .{ "-300", ", in a page of 300 elements" },
    .{ "-3000", ", in a page of 3,000 elements" },
    .{ "-used", ", in a page somebody has used" },
    .{ "-restyled", ", after a change of every style" },
    .{ "-icons", ", in a page that draws 100 icons" },
};

/// The timed pages, by their file's name, and their tests: each page has a row
/// of its own, "page.<name>", what it holds when its tests are done
/// (collector.zig `pageRow`).
pub const pages = [_]Row{
    .{ "aborts", "AbortController tests" },
    .{ "adopted", "adoptedStyleSheets tests" },
    .{ "animation-frames", "animation frame tests" },
    .{ "attributes", "attribute and method tests" },
    .{ "blob", "Blob tests" },
    .{ "callbacks", "tests of nodes made and dropped" },
    .{ "canvas", "canvas tests" },
    .{ "component-styles", "tests of components’ style elements" },
    .{ "components", "component tests" },
    .{ "dialog", "dialog test" },
    .{ "document-reads", "document and window tests" },
    .{ "dump", "Markdown tests" },
    .{ "encoding", "text encoding tests" },
    .{ "event-calls", "tests of the calls around an event" },
    .{ "event-kinds", "dispatchEvent() tests" },
    .{ "events", "event tests" },
    .{ "fetch", "fetch() tests" },
    .{ "first-reads", "tests of a new element’s first reads" },
    .{ "frames", "iframe tests" },
    .{ "hydration", "tests of classes written and heights read" },
    .{ "icon-page", "tests in a page that draws 100 icons" },
    .{ "images", "image tests" },
    .{ "inner-text-docs", "innerText tests" },
    .{ "innerhtml", "innerHTML tests" },
    .{ "innerhtml-controls", "innerHTML test with checkboxes, buttons and fields" },
    .{ "insertion-forms", "insertion tests" },
    .{ "insertion-forms-used", "insertion tests in a page somebody has used" },
    .{ "json", "JSON tests" },
    .{ "json-records", "JSON tests with many kinds of records" },
    .{ "kept-nodes", "tests of nodes made and kept" },
    .{ "layout", "layout tests" },
    .{ "list-arrays", "tests of lists of 1,000 nodes" },
    .{ "live-lists", "tests of lists kept while the page changes" },
    .{ "long-sheets", "tests of frames beside long style sheets" },
    .{ "message-channel-new", "new MessageChannel() test" },
    .{ "native-loops", "tests of 10,000 calls back in one go" },
    .{ "observers-intersection-construct", "IntersectionObserver test" },
    .{ "observers-mutation-construct", "new MutationObserver() test" },
    .{ "observers-mutation-deliver", "MutationObserver test" },
    .{ "observers-mutation-take", "takeRecords() test" },
    .{ "observers-resize-construct", "ResizeObserver test" },
    .{ "overhead", "empty test" },
    .{ "parser", "HTML parser tests" },
    .{ "point", "elementFromPoint() tests" },
    .{ "query", "querySelector() tests" },
    .{ "query-few", "tests of searches among ten elements" },
    .{ "query-kinds-large", "selector tests in 53,000 elements" },
    .{ "query-kinds-small", "selector tests in 3,000 elements" },
    .{ "query-lookups-large", "getElementById() and closest() tests in 53,000 elements" },
    .{ "query-lookups-small", "getElementById() and closest() tests in 3,000 elements" },
    .{ "query-mixes-large", "tests of mixed searches in 53,000 elements" },
    .{ "query-mixes-small", "tests of mixed searches in 3,000 elements" },
    .{ "ranges", "range tests" },
    .{ "reactions", "tests of a custom element’s attributes" },
    .{ "sheet-rules", "insertRule() tests" },
    .{ "sheet-text", "replaceSync() tests" },
    .{ "slots", "slot test" },
    .{ "snapshot", "tests of an agent’s snapshots" },
    .{ "storage", "storage tests" },
    .{ "streams", "stream tests" },
    .{ "streams-pipe", "pipeTo() tests" },
    .{ "style", "getComputedStyle() tests" },
    .{ "style-atomic", "atomic CSS test" },
    .{ "style-custom", "tests of CSS variables" },
    .{ "style-recalc", "clientHeight tests" },
    .{ "style-site", "tests of a page like a site’s" },
    .{ "style-write", "tests of styles set at each frame" },
    .{ "svg-elements", "createElementNS() test" },
    .{ "timers", "timer tests" },
    .{ "timers-message-channel", "MessageChannel test" },
    .{ "timers-windows", "postMessage() tests" },
    .{ "traversal", "TreeWalker tests" },
    .{ "tree", "tests of building and changing a tree" },
    .{ "typographic-text", "test of curly quotes" },
    .{ "url", "link URL tests" },
    .{ "url-objects", "new URL() tests" },
    .{ "used-page", "tests in a page somebody has used" },
    .{ "used-page-kinds", "tests of eight kinds of elements in turn" },
    .{ "used-page-nodes", "tests of new nodes in a page somebody has used" },
    .{ "workers", "worker tests" },
    .{ "xhr", "XMLHttpRequest test" },
    .{ "xpath", "XPath tests" },
};

const page_row = "page.";

/// The words of a round's row; null for one that has none.
pub fn of(arena: Allocator, name: []const u8) !?[]const u8 {
    if (std.mem.startsWith(u8, name, page_row)) {
        const tests = find(&pages, name[page_row.len..]) orelse return null;
        return try std.fmt.allocPrint(arena, "The page of the {s}, at the end", .{tests});
    }
    if (find(&table, name)) |own| return own;
    for (places) |place| if (std.mem.endsWith(u8, name, place[0])) {
        const work = find(&table, name[0 .. name.len - place[0].len]) orelse continue;
        return try std.mem.concat(arena, u8, &.{ work, place[1] });
    };
    return null;
}

fn find(rows: []const Row, name: []const u8) ?[]const u8 {
    for (rows) |row| if (std.mem.eql(u8, row[0], name)) return row[1];
    return null;
}

/// The names of the rows that a round of `s` has: its tests, a timed page's
/// own, and the start of the browser with an idle page (collector.zig
/// `pageRow`, `startup`).
pub fn rowsOf(arena: Allocator, s: suite.Suite) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (s.pages) |p| {
        try out.appendSlice(arena, p.workloads);
        switch (p.kind) {
            .timed => try out.append(arena, try std.mem.concat(arena, u8, &.{ page_row, std.fs.path.stem(p.page) })),
            .idle => for (p.workloads) |w| try out.append(arena, try std.mem.concat(arena, u8, &.{ "startup", w[std.mem.indexOfScalar(u8, w, '.').?..] })),
            else => {},
        }
    }
    return out.items;
}

/// The rows of `s` that have no words.
pub fn missing(arena: Allocator, s: suite.Suite) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (try rowsOf(arena, s)) |name| if (try of(arena, name) == null) try out.append(arena, name);
    return out.items;
}

/// The rows of `s` whose words a row before them has: a reader could not tell
/// the two apart.
pub fn alike(arena: Allocator, s: suite.Suite) ![]const []const u8 {
    var said: std.StringHashMapUnmanaged(void) = .empty;
    var out: std.ArrayList([]const u8) = .empty;
    for (try rowsOf(arena, s)) |name| if (try of(arena, name)) |plain| {
        if ((try said.getOrPut(arena, plain)).found_existing) try out.append(arena, name);
    };
    return out.items;
}

/// The words whose test is gone from `s`: a name of `table` that is no row of
/// it, in none of the `places` either, and a page of `pages` that it has not.
pub fn unknown(arena: Allocator, s: suite.Suite) ![]const []const u8 {
    var names: std.StringHashMapUnmanaged(void) = .empty;
    for (try rowsOf(arena, s)) |name| try names.put(arena, name, {});
    var out: std.ArrayList([]const u8) = .empty;
    for (table) |row| {
        const known = names.contains(row[0]) or for (places) |place| {
            if (names.contains(try std.mem.concat(arena, u8, &.{ row[0], place[0] }))) break true;
        } else false;
        if (!known) try out.append(arena, row[0]);
    }
    for (pages) |row| {
        const name = try std.mem.concat(arena, u8, &.{ page_row, row[0] });
        if (!names.contains(name)) try out.append(arena, name);
    }
    return out.items;
}

const testing = std.testing;

test "a test's plain words: its own, or its work's and those of the page it runs in, and a page's own row by its tests" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_][2][]const u8{
        .{ "signals.any", "AbortSignal.any() of two signals" },
        .{ "dom.setter-loop", "Setting element.id" },
        .{ "dom.setter-loop-used", "Setting element.id, in a page somebody has used" },
        .{ "query.qsa-attr-presence-small", "querySelectorAll('[data-x]') in a page of 3,000 elements" },
        .{ "query.qsa-attr-presence-large", "querySelectorAll('[data-x]') in a page of 53,000 elements" },
        .{ "page.images", "The page of the image tests, at the end" },
        // A name that ends as a page's does and is no such test: its own words.
        .{ "fetch.loopback-small", "fetch() of 1 KB" },
    };
    for (cases) |c| try testing.expectEqualStrings(c[1], (try of(a, c[0])) orelse return error.NoWords);
    for ([_][]const u8{ "dom.no-such-test", "page.no-such-page", "dom.no-such-test-used" }) |name| try testing.expectEqual(@as(?[]const u8, null), try of(a, name));
}

test "each row of a round has words or is named: the tests, a timed page's own, and the browser's start" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try suite.parse(a,
        \\{"format":"crane-perf-suite/1","pages":[
        \\ {"page":"memory/idle.html","kind":"idle","settle_ms":3000,"workloads":["memory.idle-page"]},
        \\ {"page":"memory/busy.html","kind":"idle","settle_ms":3000,"workloads":["memory.busy-page"]},
        \\ {"page":"workloads/images.html","kind":"timed","workloads":["images.decode-jpeg","images.decode-new"]},
        \\ {"page":"workloads/new-page.html","kind":"timed","workloads":["query.qsa-has-large","query.new-large"]},
        \\ {"page":"load/news.html","kind":"chain","steps":10,"workloads":["load.news"]}]}
    );
    const expected = [_][]const u8{ "memory.busy-page", "startup.busy-page", "images.decode-new", "query.new-large", "page.new-page" };
    const left = try missing(a, s);
    try testing.expectEqual(expected.len, left.len);
    for (expected, left) |name, found| try testing.expectEqualStrings(name, found);
}

test "words whose test is gone are named, and a row that is a test only in a page of its own is not" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try suite.parse(a,
        \\{"format":"crane-perf-suite/1","pages":[
        \\ {"page":"workloads/images.html","kind":"timed","workloads":["images.decode-jpeg","images.load-jpeg","query.qsa-has-large"]},
        \\ {"page":"load/signals.html","kind":"chain","steps":10,"workloads":["signals.any"]}]}
    );
    const left = try unknown(a, s);
    for ([_][]const u8{ "images.decode-png", "query.qsa-is", "page.blob" }) |gone| for (left) |name| {
        if (std.mem.eql(u8, name, gone)) break;
    } else return error.NotNamed;
    for (left) |name| for ([_][]const u8{ "images.decode-jpeg", "images.load-jpeg", "query.qsa-has", "page.images", "signals.any" }) |known| try testing.expect(!std.mem.eql(u8, name, known));
}

test "each name has one row, and no words have the bar that parts a tooltip's two lines" {
    for ([_][]const Row{ &table, &places, &pages }) |rows| for (rows, 0..) |row, i| {
        try testing.expect(row[1].len > 0);
        try testing.expect(std.mem.indexOfScalar(u8, row[1], '|') == null);
        for (rows[0..i]) |other| try testing.expect(!std.mem.eql(u8, other[0], row[0]));
    };
}

test "two rows that a reader could not tell apart are named: the same work twice, and not in two pages" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The same call, in this suite's own page and in two of a known size.
    const s = try suite.parse(a,
        \\{"format":"crane-perf-suite/1","pages":[
        \\ {"page":"workloads/document-reads.html","kind":"timed","workloads":["dom.document-get-element-by-id"]},
        \\ {"page":"workloads/query.html","kind":"timed","workloads":["query.get-element-by-id-hit-small","query.get-element-by-id-hit-large"]}]}
    );
    try testing.expectEqual(@as(usize, 0), (try alike(a, s)).len);
    // `query.get-element-by-id-hit` by itself would be `dom.document-get-element-by-id` over again.
    const twice = try suite.parse(a,
        \\{"format":"crane-perf-suite/1","pages":[
        \\ {"page":"workloads/document-reads.html","kind":"timed","workloads":["dom.document-get-element-by-id"]},
        \\ {"page":"workloads/query.html","kind":"timed","workloads":["query.get-element-by-id-hit"]}]}
    );
    const left = try alike(a, twice);
    try testing.expectEqual(@as(usize, 1), left.len);
    try testing.expectEqualStrings("query.get-element-by-id-hit", left[0]);
}
