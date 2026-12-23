# Spec Compliance: A step that drops a request was written for one kind of caller

**Date**: 2026-12-23
**Lesson**: Where a standard says "return" to a request, ask who can make the request. A step that is right for a page can be wrong for the user, and an answer that says nothing makes the loss invisible.

**Why**: HTML's algorithms take the browser's own requests by the same entry as a page's (`userInvolvement`). A step that was argued with a page's script in mind then binds the address bar too.

**What Happened**: HTML's "navigate" ignores every navigation of a navigable that is traversing (step 19), which settles `history.back(); location = url`. Crane had it for an address that the user or a tool gives while Back still loads its page: the address was dropped, and CDP's `Page.navigate` answered as for a navigation inside the document, a frame id and no error. Chrome, Firefox and Safari drop the Back. Nobody noticed until a test that raced a traversal failed once in a hundred runs on a loaded machine; the failing answer had no loader id, and nothing looked at it (GitHub #933, #470).

**Fix**:
1. For each early return of an algorithm, list its callers: script, an element, the user, a tool. Try each in the browsers.
2. Give the caller an answer for each way out: begun, done, or not done. One value for two of them (`0` for "inside the document" and for "refused") hides one.
3. In a test, wait for what the next command needs, the page that is shown. A status that names the target as soon as the work begins (`Page.getNavigationHistory` during a traversal) says that it began.

**Takeaway**: **When a step ignores something, find out who asked for it, and tell them. A request that ends in silence is found by a flake, long after.**
