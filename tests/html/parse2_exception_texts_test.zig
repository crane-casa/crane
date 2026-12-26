//! What an exception of the platform says (GitHub #1359): the member that failed, in Chrome's shape, which programs match on, and what was wrong
//! with which value, in Crane's own words. Thirty-two of the first forty-two of these calls said the name of the exception and nothing else
//! ("SyntaxError: SyntaxError"), where in Chrome 159 and Firefox 162 none does
//! (wpt-results/lanes/parse2/evidence/exception-messages-*.txt). For whoever drives a page the message is all there is.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");
const helpers = @import("edges_node_holders_helpers.zig");
const give_up = @import("give_up");

/// A call, and what it throws.
const Row = struct { []const u8, []const u8 };

const rows = [_]Row{
    // A name, a selector, a token, a URL: the value is in the text.
    .{ "document.createElement('<')", "InvalidCharacterError: Failed to execute 'createElement' on 'Document': '<' is not a valid element name." },
    .{ "document.createElementNS('a', 'b:')", "InvalidCharacterError: Failed to execute 'createElementNS' on 'Document': 'b:' is not a valid element name." },
    .{ "document.createElementNS(null, 'b:c')", "NamespaceError: Failed to execute 'createElementNS' on 'Document': 'b:c' has a prefix, which needs a namespace." },
    .{ "document.createElementNS('a', 'xml:b')", "NamespaceError: Failed to execute 'createElementNS' on 'Document': The prefix 'xml' is for the namespace 'http://www.w3.org/XML/1998/namespace' only." },
    .{ "document.body.setAttributeNS('a', 'xmlns', '')", "NamespaceError: Failed to execute 'setAttributeNS' on 'Element': 'xmlns' is for the namespace 'http://www.w3.org/2000/xmlns/' only." },
    .{ "document.createAttributeNS('http://www.w3.org/2000/xmlns/', 'a')", "NamespaceError: Failed to execute 'createAttributeNS' on 'Document': The namespace 'http://www.w3.org/2000/xmlns/' is for 'xmlns' and names with that prefix only, and 'a' is none." },
    .{ "document.createAttribute('')", "InvalidCharacterError: Failed to execute 'createAttribute' on 'Document': '' is not a valid attribute name." },
    .{ "document.body.setAttribute('', '')", "InvalidCharacterError: Failed to execute 'setAttribute' on 'Element': '' is not a valid attribute name." },
    .{ "document.body.toggleAttribute('a b')", "InvalidCharacterError: Failed to execute 'toggleAttribute' on 'Element': 'a b' is not a valid attribute name." },
    .{ "document.createProcessingInstruction('<', '')", "InvalidCharacterError: Failed to execute 'createProcessingInstruction' on 'Document': '<' is not a valid target of a processing instruction." },
    .{ "document.createProcessingInstruction('a', '?>')", "InvalidCharacterError: Failed to execute 'createProcessingInstruction' on 'Document': The data has '?>' in it, which ends a processing instruction." },
    .{ "document.implementation.createDocumentType('a b', '', '')", "InvalidCharacterError: Failed to execute 'createDocumentType' on 'DOMImplementation': 'a b' is not a valid name of a doctype." },
    .{ "document.querySelector('[')", "SyntaxError: Failed to execute 'querySelector' on 'Document': '[' is not a valid selector." },
    .{ "document.body.querySelectorAll('a >')", "SyntaxError: Failed to execute 'querySelectorAll' on 'Element': 'a >' is not a valid selector." },
    .{ "document.body.matches('::x(')", "SyntaxError: Failed to execute 'matches' on 'Element': '::x(' is not a valid selector." },
    .{ "document.body.closest('')", "SyntaxError: Failed to execute 'closest' on 'Element': '' is not a valid selector." },
    .{ "document.querySelector('>' + 'a'.repeat(200))", "SyntaxError: Failed to execute 'querySelector' on 'Document': '>aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa...' is not a valid selector." },
    .{ "document.body.classList.add('a b')", "InvalidCharacterError: Failed to execute 'add' on 'DOMTokenList': The token 'a b' has white space in it." },
    .{ "document.body.classList.add('')", "SyntaxError: Failed to execute 'add' on 'DOMTokenList': A token must not be empty." },
    .{ "document.body.classList.replace('', 'a')", "SyntaxError: Failed to execute 'replace' on 'DOMTokenList': A token must not be empty." },
    .{ "customElements.define('x', class extends HTMLElement {})", "SyntaxError: Failed to execute 'define' on 'CustomElementRegistry': 'x' is not a valid custom element name." },
    .{ "customElements.define('x-y', () => {})", "TypeError: Failed to execute 'define' on 'CustomElementRegistry': parameter 2 is not a constructor." },
    .{ "document.createElement('p').attachInternals()", "NotSupportedError: Failed to execute 'attachInternals' on 'HTMLElement': Only an autonomous custom element has internals." },
    .{ "new URL('x')", "TypeError: Failed to construct 'URL': Invalid URL: 'x'." },
    .{ "new URL('/a', 'b')", "TypeError: Failed to construct 'URL': Invalid URL: 'b'." },
    .{ "new URL('http://[', 'https://a.test/')", "TypeError: Failed to construct 'URL': Invalid URL: 'http://['." },
    .{ "new URL('https://a.test/').href = 'b'", "TypeError: Failed to set the 'href' property on 'URL': Invalid URL: 'b'." },
    .{ "window.open('http://[')", "SyntaxError: Failed to execute 'open' on 'Window': Invalid URL: 'http://['." },
    .{ "location.href = 'http://['", "SyntaxError: Failed to set the 'href' property on 'Location': Invalid URL: 'http://['." },
    .{ "new EventSource('http://[')", "SyntaxError: Failed to construct 'EventSource': Invalid URL: 'http://['." },
    .{ "new Worker('http://[')", "SyntaxError: Failed to construct 'Worker': Invalid URL: 'http://['." },
    .{ "new WebSocket('ftp://x')", "SyntaxError: Failed to construct 'WebSocket': The scheme of the URL must be 'ws', 'wss', 'http' or 'https', and 'ftp' is not." },
    .{ "new WebSocket('http://[')", "SyntaxError: Failed to construct 'WebSocket': Invalid URL: 'http://['." },
    .{ "postMessage('', 'x')", "SyntaxError: Failed to execute 'postMessage' on 'Window': 'x' is not the origin of a target: it must be '*', '/' or a URL." },
    .{ "history.pushState({}, '', 'https://other.example/')", "SecurityError: Failed to execute 'pushState' on 'History': The document 'https://parse2-texts.test/page' cannot have the URL 'https://other.example/'." },
    .{ "atob('*')", "InvalidCharacterError: Failed to execute 'atob' on 'Window': The string is not base64." },
    .{ "btoa('\\u0100')", "InvalidCharacterError: Failed to execute 'btoa' on 'Window': The string has a character above U+00FF in it, which is no byte." },
    .{ "new TextDecoder('x')", "RangeError: Failed to construct 'TextDecoder': 'x' is not the label of an encoding." },
    // Requests and what they carry.
    .{ "new Headers({ 'a b': 'c' })", "TypeError: Failed to construct 'Headers': 'a b' is not a valid header name." },
    .{ "new Headers([['a']])", "TypeError: Failed to construct 'Headers': Each header of the sequence is a name and a value, and one has 1 strings." },
    .{ "new Headers().append('a', 'b\\nc')", "TypeError: Failed to execute 'append' on 'Headers': 'b\nc' is not a valid header value." },
    .{ "new Headers().get('a b')", "TypeError: Failed to execute 'get' on 'Headers': 'a b' is not a valid header name." },
    .{ "new Request('http://a:b@c/')", "TypeError: Failed to construct 'Request': A URL with a user name or a password in it cannot be requested: 'http://a:b@c/'." },
    .{ "new Request('http://[')", "TypeError: Failed to construct 'Request': Invalid URL: 'http://['." },
    .{ "new Request('/', { method: 'TRACE' })", "TypeError: Failed to construct 'Request': 'TRACE' is not a method that a request can have." },
    .{ "new Request('/', { mode: 'navigate' })", "TypeError: Failed to construct 'Request': Only the browser makes a request with the mode 'navigate'." },
    .{ "new Request('/', { body: 'x' })", "TypeError: Failed to construct 'Request': A request with the method 'GET' has no body." },
    .{ "new Request('/', { headers: { 'a b': '' } })", "TypeError: Failed to construct 'Request': 'a b' is not a valid header name." },
    .{ "new Response('', { status: 99 })", "RangeError: Failed to construct 'Response': The status must be from 200 to 599, and 99 is not." },
    .{ "new Response('x', { status: 204 })", "TypeError: Failed to construct 'Response': A response with the status 204 has no body." },
    .{ "navigator.sendBeacon('ftp://x')", "TypeError: Failed to execute 'sendBeacon' on 'Navigator': A beacon goes to an http: or https: URL only." },
    .{ "new XMLHttpRequest().send()", "InvalidStateError: Failed to execute 'send' on 'XMLHttpRequest': This request is not open: open() comes first." },
    .{ "new XMLHttpRequest().setRequestHeader('a', 'b')", "InvalidStateError: Failed to execute 'setRequestHeader' on 'XMLHttpRequest': This request is not open: open() comes first." },
    .{ "new XMLHttpRequest().open('a b', '/')", "SyntaxError: Failed to execute 'open' on 'XMLHttpRequest': 'a b' is not a method." },
    .{ "new XMLHttpRequest().open('TRACE', '/')", "SecurityError: Failed to execute 'open' on 'XMLHttpRequest': 'TRACE' is not a method that a page can use." },
    .{ "new XMLHttpRequest().open('GET', 'http://[')", "SyntaxError: Failed to execute 'open' on 'XMLHttpRequest': Invalid URL: 'http://['." },
    // The tree.
    .{ "document.body.appendChild(document)", "HierarchyRequestError: Failed to execute 'appendChild' on 'Node': The new child is the parent or one of its ancestors." },
    .{ "document.appendChild(document.createTextNode('x'))", "HierarchyRequestError: Failed to execute 'appendChild' on 'Node': A node of this kind cannot be a child of a document." },
    .{ "document.appendChild(document.createElement('i'))", "HierarchyRequestError: Failed to execute 'appendChild' on 'Node': A document has one element at most, and this one has it." },
    .{ "document.insertBefore(document.implementation.createDocumentType('a', '', ''), null)", "HierarchyRequestError: Failed to execute 'insertBefore' on 'Node': A document has one doctype at most, and this one has it." },
    .{ "document.body.insertBefore(document.createElement('i'), document.createElement('b'))", "NotFoundError: Failed to execute 'insertBefore' on 'Node': The node before which the new one is to be inserted is not a child of this node." },
    .{ "document.body.removeChild(document.createElement('i'))", "NotFoundError: Failed to execute 'removeChild' on 'Node': The node to be removed is not a child of this node." },
    .{ "document.body.replaceChild(document.createElement('i'), document.createElement('b'))", "NotFoundError: Failed to execute 'replaceChild' on 'Node': The node to be replaced is not a child of this node." },
    .{ "document.body.moveBefore(document.createElement('i'), null)", "HierarchyRequestError: Failed to execute 'moveBefore' on 'Element': A node is moved within its own tree, and the new parent is in another one." },
    // The page's own handler hears that the frame leaves, in the middle of the call (GitHub #1532).
    .{ "const from = document.body.appendChild(document.createElement('div')), to = document.body.appendChild(document.createElement('div')), node = from.appendChild(document.createElement('iframe')), child = to.appendChild(document.createElement('i')); node.contentWindow.onpagehide = () => document.head.append(node); to.insertBefore(node, child)", "HierarchyRequestError: Failed to execute 'insertBefore' on 'Node': A handler of a frame that is moved gave the node another place first." },
    .{ "const from = document.body.appendChild(document.createElement('div')), to = document.body.appendChild(document.createElement('div')), node = from.appendChild(document.createElement('iframe')), child = to.appendChild(document.createElement('i')); node.contentWindow.onpagehide = () => document.head.append(node); to.replaceChild(node, child)", "HierarchyRequestError: Failed to execute 'replaceChild' on 'Node': A handler of a frame that is moved gave the node another place first." },
    .{ "document.body.append(document.documentElement)", "HierarchyRequestError: Failed to execute 'append' on 'Element': The new child is the parent or one of its ancestors." },
    .{ "document.importNode(document)", "NotSupportedError: Failed to execute 'importNode' on 'Document': A document cannot be imported." },
    .{ "document.adoptNode(document)", "NotSupportedError: Failed to execute 'adoptNode' on 'Document': A document cannot be adopted." },
    .{ "document.createCDATASection('x')", "NotSupportedError: Failed to execute 'createCDATASection' on 'Document': An HTML document has no CDATA sections." },
    .{ "document.body.removeAttributeNode(document.createAttribute('x'))", "NotFoundError: Failed to execute 'removeAttributeNode' on 'Element': This attribute is not one of the element's." },
    .{ "document.body.insertAdjacentHTML('x', '')", "SyntaxError: Failed to execute 'insertAdjacentHTML' on 'Element': The position must be 'beforebegin', 'afterbegin', 'beforeend' or 'afterend', and 'x' is not." },
    .{ "document.createElement('p').insertAdjacentHTML('afterend', '')", "NoModificationAllowedError: Failed to execute 'insertAdjacentHTML' on 'Element': This element has no parent that is an element." },
    .{ "document.documentElement.outerHTML = ''", "NoModificationAllowedError: Failed to set the 'outerHTML' property on 'Element': This element has no parent that is an element." },
    .{ "document.createElement('p').attachShadow({ mode: 'open' }).host.attachShadow({ mode: 'open' })", "NotSupportedError: Failed to execute 'attachShadow' on 'Element': This element has a shadow root already." },
    .{ "document.createElement('input').attachShadow({ mode: 'open' })", "NotSupportedError: Failed to execute 'attachShadow' on 'Element': An element with the name 'input' cannot have a shadow root." },
    .{ "document.createElementNS('http://www.w3.org/2000/svg', 'g').attachShadow({ mode: 'open' })", "NotSupportedError: Failed to execute 'attachShadow' on 'Element': Only an HTML element can have a shadow root." },
    // Places in it.
    .{ "new Range().setStart(document.body, 99)", "IndexSizeError: Failed to execute 'setStart' on 'Range': There is no place 99 in this node." },
    .{ "new Range().setEnd(document.doctype, 0)", "InvalidNodeTypeError: Failed to execute 'setEnd' on 'Range': There is no place in a doctype." },
    .{ "new Range().selectNode(document)", "InvalidNodeTypeError: Failed to execute 'selectNode' on 'Range': This node has no parent, so there is no place beside it." },
    .{ "new Range().comparePoint(document.createElement('p'), 0)", "WrongDocumentError: Failed to execute 'comparePoint' on 'Range': The two are in different trees, so neither comes before the other." },
    .{ "new Range().compareBoundaryPoints(9, new Range())", "NotSupportedError: Failed to execute 'compareBoundaryPoints' on 'Range': How to compare is one of 0 to 3, the constants of Range, and 9 is not." },
    .{ "getSelection().getRangeAt(0)", "IndexSizeError: Failed to execute 'getRangeAt' on 'Selection': There is no range 0 in the selection." },
    .{ "getSelection().setBaseAndExtent(document.body, 0, document.body, 99)", "IndexSizeError: Failed to execute 'setBaseAndExtent' on 'Selection': There is no place 99 in this node." },
    .{ "document.createTextNode('ab').substringData(3, 1)", "IndexSizeError: Failed to execute 'substringData' on 'CharacterData': The offset 3 is beyond the end of the data, which has 2 characters." },
    .{ "document.createTextNode('ab').insertData(3, 'c')", "IndexSizeError: Failed to execute 'insertData' on 'CharacterData': The offset 3 is beyond the end of the data, which has 2 characters." },
    .{ "document.createTextNode('ab').splitText(3)", "IndexSizeError: Failed to execute 'splitText' on 'Text': The offset 3 is beyond the end of the data, which has 2 characters." },
    // Times, styles, controls and events.
    .{ "performance.measure('x', 'no such mark')", "SyntaxError: Failed to execute 'measure' on 'Performance': The mark 'no such mark' does not exist." },
    .{ "performance.mark('navigationStart')", "SyntaxError: Failed to execute 'mark' on 'Performance': 'navigationStart' is an attribute of PerformanceTiming, and no name of a mark." },
    .{ "document.body.animate(null, -1)", "TypeError: Failed to execute 'animate' on 'Element': A duration must be 'auto' or a number that is not negative." },
    .{ "document.body.animate(null, { easing: 'x' })", "TypeError: Failed to execute 'animate' on 'Element': 'x' is not a valid easing." },
    .{ "document.body.animate(null, { pseudoElement: 'x' })", "SyntaxError: Failed to execute 'animate' on 'Element': 'x' is not a pseudo-element that can be animated." },
    .{ "getComputedStyle(document.body).setProperty('color', 'red')", "NoModificationAllowedError: Failed to execute 'setProperty' on 'CSSStyleDeclaration': A computed style cannot be changed." },
    .{ "document.body.appendChild(document.createElement('style')).sheet.insertRule('x')", "SyntaxError: Failed to execute 'insertRule' on 'CSSStyleSheet': 'x' is not a rule that can stand here." },
    .{ "document.body.appendChild(document.createElement('style')).sheet.insertRule('a {}', 9)", "IndexSizeError: Failed to execute 'insertRule' on 'CSSStyleSheet': The index 9 is beyond the end of the list, which has 0 rules." },
    .{ "document.body.appendChild(document.createElement('style')).sheet.replaceSync('')", "NotAllowedError: Failed to execute 'replaceSync' on 'CSSStyleSheet': Only a style sheet that a constructor made has its rules replaced." },
    .{ "new MutationObserver(() => {}).observe(document, {})", "TypeError: Failed to execute 'observe' on 'MutationObserver': The options must set 'attributes', 'characterData' or 'childList' to true." },
    .{ "new MutationObserver(() => {}).observe(document, { childList: true, attributes: false, attributeOldValue: true })", "TypeError: Failed to execute 'observe' on 'MutationObserver': The options ask for the old values of attributes, and set 'attributes' to false." },
    .{ "new IntersectionObserver(() => {}, { rootMargin: 'x' })", "SyntaxError: Failed to construct 'IntersectionObserver': 'rootMargin' must be one to four lengths in pixels or percent, and 'x' is not." },
    .{ "new IntersectionObserver(() => {}, { threshold: 2 })", "RangeError: Failed to construct 'IntersectionObserver': A threshold must be from 0 to 1, and 2 is not." },
    .{ "new PerformanceObserver(() => {}).observe({})", "TypeError: Failed to execute 'observe' on 'PerformanceObserver': The options must have 'entryTypes' or 'type'." },
    .{ "Object.assign(document.createElement('input'), { type: 'email' }).selectionStart = 1", "InvalidStateError: Failed to set the 'selectionStart' property on 'HTMLInputElement': An input element of the type 'email' has no selection." },
    .{ "Object.assign(document.createElement('input'), { type: 'file' }).value = 'x'", "InvalidStateError: Failed to set the 'value' property on 'HTMLInputElement': The value of a file input can be set to the empty string only." },
    .{ "document.createElement('dialog').showModal()", "InvalidStateError: Failed to execute 'showModal' on 'HTMLDialogElement': This dialog is not in a document that is active." },
    .{ "document.createElement('p').showPopover()", "NotSupportedError: Failed to execute 'showPopover' on 'HTMLElement': This element is no popover: it has no popover attribute." },
    .{ "document.body.setPointerCapture(77)", "NotFoundError: Failed to execute 'setPointerCapture' on 'Element': There is no active pointer with the id 77." },
    .{ "localStorage.setItem('k', 'x'.repeat(2 ** 24))", "QuotaExceededError: Failed to execute 'setItem' on 'Storage': The storage of this origin has no room for the value of 'k'." },
    .{ "crypto.getRandomValues(new Float32Array(1))", "TypeMismatchError: Failed to execute 'getRandomValues' on 'Crypto': The array is not one of integers." },
    .{ "crypto.getRandomValues(new Uint8Array(65537))", "QuotaExceededError: Failed to execute 'getRandomValues' on 'Crypto': The array has 65537 bytes, and 65536 is the most that can be asked for at once." },
    .{ "document.dispatchEvent(document.createEvent('Event'))", "InvalidStateError: Failed to execute 'dispatchEvent' on 'EventTarget': This event is not initialized." },
    // An argument that is not of its type, and one that is not there.
    .{ "document.body.appendChild(null)", "TypeError: Failed to execute 'appendChild' on 'Node': parameter 1 is not of type 'Node'." },
    .{ "document.body.insertBefore(document.body, {})", "TypeError: Failed to execute 'insertBefore' on 'Node': parameter 2 is not of type 'Node'." },
    .{ "document.dispatchEvent({})", "TypeError: Failed to execute 'dispatchEvent' on 'EventTarget': parameter 1 is not of type 'Event'." },
    .{ "getComputedStyle(null)", "TypeError: Failed to execute 'getComputedStyle' on 'Window': parameter 1 is not of type 'Element'." },
    .{ "new FileReader().readAsText(1)", "TypeError: Failed to execute 'readAsText' on 'FileReader': parameter 1 is not of type 'Blob'." },
    .{ "setTimeout()", "TypeError: Failed to execute 'setTimeout' on 'Window': 1 argument required, but only 0 present." },
    .{ "document.body.setAttribute('a')", "TypeError: Failed to execute 'setAttribute' on 'Element': 2 arguments required, but only 1 present." },
    .{ "new Event()", "TypeError: Failed to construct 'Event': 1 argument required, but only 0 present." },
    .{ "new Worker()", "TypeError: Failed to construct 'Worker': 1 argument required, but only 0 present." },
    .{ "CSS.escape()", "TypeError: Failed to execute 'escape' on 'CSS': 1 argument required, but only 0 present." },
    .{ "new Blob(1)", "TypeError: Failed to construct 'Blob': parameter 1 cannot be converted to a sequence." },
    .{ "new IntersectionObserver(1)", "TypeError: Failed to construct 'IntersectionObserver': parameter 1 is not a function." },
    .{ "document.createNodeIterator(document, -1, 1)", "TypeError: Failed to execute 'createNodeIterator' on 'Document': parameter 3 is not an object." },
    .{ "document.body.innerHTML = Symbol()", "TypeError: Failed to set the 'innerHTML' property on 'Element': The value is a Symbol, which cannot be converted to a string." },
    .{ "document.createElement(Symbol())", "TypeError: Failed to execute 'createElement' on 'Document': parameter 1 is a Symbol, which cannot be converted to a string." },
    .{ "document.body.attachShadow({ mode: 'x' })", "TypeError: Failed to execute 'attachShadow' on 'Element': 'x' is not a value of ShadowRootMode." },
    .{ "document.body.attachShadow({})", "TypeError: Failed to execute 'attachShadow' on 'Element': The member 'mode' of ShadowRootInit is required." },
    .{ "new KeyboardEvent('x', { view: 1 })", "TypeError: Failed to construct 'KeyboardEvent': The member 'view' of UIEventInit is not of type 'Window'." },
    // The interface objects.
    .{ "new HTMLElement()", "TypeError: Failed to construct 'HTMLElement': Illegal constructor" },
    .{ "new Node()", "TypeError: Failed to construct 'Node': Illegal constructor" },
    .{ "HTMLElement()", "TypeError: Failed to construct 'HTMLElement': It must be called with 'new'." },
    .{ "Image()", "TypeError: Failed to construct 'Image': It must be called with 'new'." },
    .{ "Range.prototype.setStart.call({}, document, 0)", "TypeError: Illegal invocation" },
};

/// In a document that no origin is the same as.
const rows_of_opaque = [_]Row{
    .{ "localStorage", "SecurityError: Failed to read the 'localStorage' property from 'Window': A document of an opaque origin has no storage." },
    .{ "sessionStorage", "SecurityError: Failed to read the 'sessionStorage' property from 'Window': A document of an opaque origin has no storage." },
};

/// A module that cannot be had: a page's import(), what a module of the page imports, and a worker's import(). The address stands whole behind
/// Chrome's words: programs take it from there to ask again.
const rows_of_modules = [_]Row{
    .{ "import('/none.js?a=1')", "TypeError: Failed to fetch dynamically imported module: https://parse2-texts.test/none.js?a=1" },
    .{ "import('none')", "TypeError: Failed to resolve module specifier 'none'. A relative one starts with '/', './' or '../'." },
    .{ "import('https://[')", "TypeError: Failed to resolve module specifier 'https://['." },
    .{ "import('/none.js', { with: { type: 'x' } })", "TypeError: 'x' is not a type of module that can be imported here." },
    .{ "ofModule(\"import 'none';\")", "TypeError: Failed to resolve module specifier \"none\". A relative one starts with '/', './' or '../'." },
    .{ "ofModule(\"import '/none.js' with { type: 'x' };\")", "TypeError: 'x' is not a type of module that can be imported here." },
    .{ "ofWorker(\"import('https://parse2-texts.test/none.js')\")", "TypeError: Failed to fetch dynamically imported module: https://parse2-texts.test/none.js" },
    .{ "ofWorker(\"import('none')\")", "TypeError: Failed to resolve module specifier 'none'. A relative one starts with '/', './' or '../'." },
    .{ "ofWorker(\"import('https://parse2-texts.test/none.css', { with: { type: 'css' } })\")", "TypeError: 'css' is not a type of module that can be imported here." },
};

/// A request that a page cannot make, and a body that cannot be read: fetch() and the readers give a promise.
const rows_of_requests = [_]Row{
    .{ "fetch('http://[')", "TypeError: Failed to execute 'fetch' on 'Window': Invalid URL: 'http://['." },
    .{ "fetch('/', { method: 'TRACE' })", "TypeError: Failed to execute 'fetch' on 'Window': 'TRACE' is not a method that a request can have." },
    .{ "fetch('/', { body: 'x' })", "TypeError: Failed to execute 'fetch' on 'Window': A request with the method 'GET' has no body." },
    .{ "fetch('http://a:b@c/')", "TypeError: Failed to execute 'fetch' on 'Window': A URL with a user name or a password in it cannot be requested: 'http://a:b@c/'." },
    .{ "ofWorker(\"fetch('http://[')\")", "TypeError: Failed to execute 'fetch' on 'WorkerGlobalScope': Invalid URL: 'http://['." },
    .{ "(async () => { const r = new Response('x'); await r.text(); await r.text(); })()", "TypeError: Failed to execute 'text' on 'Response': The body was already read." },
    .{ "(async () => { const r = new Request('/', { method: 'POST', body: '1' }); await r.json(); await r.json(); })()", "TypeError: Failed to execute 'json' on 'Request': The body was already read." },
    .{ "(async () => { const r = new Response('x'); r.body.getReader(); await r.blob(); })()", "TypeError: Failed to execute 'blob' on 'Response': The body's stream is locked: it has a reader." },
    .{ "(async () => { const r = new Response('x'); await r.text(); r.clone(); })()", "TypeError: Failed to execute 'clone' on 'Response': The body was already read." },
    .{ "(async () => { const r = new Response('x'); await r.text(); r.textStream(); })()", "TypeError: Failed to execute 'textStream' on 'Response': The body was already read." },
    .{ "(async () => { const r = new Request('/', { method: 'POST', body: 'x' }); await r.text(); new Request(r); })()", "TypeError: Failed to construct 'Request': The body was already read." },
};

const ask_promises =
    \\globalThis.answers = [];
    \\// One after another: the report of a module's error is the window's.
    \\let last = Promise.resolve();
    \\globalThis.ask = (index, f) => { last = last.then(f).then(() => 'no exception', (e) => e.name + ': ' + e.message).then((said) => answers[index] = said); };
    \\globalThis.ofModule = (source) => new Promise((_, fail) => { addEventListener('error', (e) => fail(e.error), { once: true }); document.body.append(Object.assign(document.createElement('script'), { type: 'module', textContent: source })); });
    \\globalThis.ofWorker = (source) => new Promise((_, fail) => { new Worker(URL.createObjectURL(new Blob([source + '.catch((e) => postMessage([e.name, e.message]))']))).onmessage = (e) => fail({ name: e.data[0], message: e.data[1] }); });
;

fn expectPromises(comptime expected: []const Row) !void {
    const url = "https://parse2-texts.test/page";
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = url });
    try loop_settle.settle(browser);
    try page.runScript(ask_promises);
    var wrong: usize = 0;
    for (expected, 0..) |row, index| {
        const source = try std.fmt.allocPrint(testing.allocator, "ask({d}, () => {s});", .{ index, row[0] });
        defer testing.allocator.free(source);
        try page.runScript(source);
        const answer = try std.fmt.allocPrint(testing.allocator, "answers[{d}] ?? ''", .{index});
        defer testing.allocator.free(answer);
        const waiting = give_up.Deadline.default();
        const said = while (true) {
            const said = try page.evaluateScriptToString(answer, testing.allocator);
            if (said.len != 0 or waiting.expired()) break said;
            testing.allocator.free(said);
            _ = try browser.runEventLoopBlocking(20);
        };
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, row[1], said)) continue;
        wrong += 1;
        std.debug.print("{s}\n   wanted {s}\n   got    {s}\n", .{ row[0], row[1], said });
    }
    try testing.expectEqual(0, wrong);
}

fn expectRows(comptime url: []const u8, comptime expected: []const Row) !void {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = url });
    try loop_settle.settle(browser);
    var wrong: usize = 0;
    for (expected) |row| {
        const source = try std.fmt.allocPrint(testing.allocator, "(() => {{ try {{ {s}; return 'no exception'; }} catch (e) {{ return e.name + ': ' + e.message; }} }})()", .{row[0]});
        defer testing.allocator.free(source);
        const said = try page.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, row[1], said)) continue;
        wrong += 1;
        std.debug.print("{s}\n   wanted {s}\n   got    {s}\n", .{ row[0], row[1], said });
    }
    try testing.expectEqual(0, wrong);
}

fn textsOfModules() !void {
    try expectPromises(&rows_of_modules);
}

fn textsOfRequests() !void {
    try expectPromises(&rows_of_requests);
}

fn texts() !void {
    try expectRows("https://parse2-texts.test/page", &rows);
}

fn textsOfOpaque() !void {
    try expectRows("data:text/html,<!doctype html>", &rows_of_opaque);
}

test "parse2_exception_texts: an exception of the platform says which member failed, and what was wrong" {
    try helpers.onFreshThread(texts);
}

test "parse2_exception_texts: a document of an opaque origin says why it has no storage" {
    try helpers.onFreshThread(textsOfOpaque);
}

test "parse2_exception_texts: a module that cannot be had says which one" {
    try helpers.onFreshThread(textsOfModules);
}

test "parse2_exception_texts: a request that cannot be made and a body that cannot be read say why" {
    try helpers.onFreshThread(textsOfRequests);
}
