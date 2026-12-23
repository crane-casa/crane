# Architecture: a native read that replaces a member answers for every object the member took

**Date**: 2026-12-23
**Lesson**: Before `interfaces.X.get_y(object)` becomes a field read, look up what each caller hands over, and give the read the member's special cases.

**Why**: A member of Node answers for a Document too, and its steps say how: `baseURI` of a Document is the document's own base URL. The field behind it does not. `NodeBase.documentInstance()` is null of a Document, as `ownerDocument` is, because a Document names no node document. A function whose parameter is called `element` says what its author had in mind, not what its callers give it.

**What Happened**: `inlineParseContext(element, ...)` asked `Node.baseURI` for the base URL of a text's addresses, 600 instructions of a write of a style. It became a read of the node document's kept base URL (GitHub #918). Three callers have no element and hand over the document: a FontFace's source, `CSS.registerProperty()`'s initial value and `CSSStyleValue.parse()`. All three had an empty base from then on: `new FontFace('f', 'url(/x)').load()` was a NetworkError with no request. 5,600 page tests passed. The first joined tree of a merge train found it, by a test of another area that uses a font to keep a request open.

**Fix**: `dom.encoding_parse.nodeDocumentOf` answers a Document for itself, and the parse context asks it. `tests/html/bst598_font_source_test.zig` holds each caller to the request that a server sees, or to the address in the computed value.

**Takeaway**: **List the callers, not the parameter's name.** For a shared function that loses a member's call, one test per caller is the proof; where a caller has none, that is the one to write first.
