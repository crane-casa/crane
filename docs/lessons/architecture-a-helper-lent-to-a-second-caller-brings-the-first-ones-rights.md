# Architecture: A helper lent to a second caller brings the first one's rights

**Date**: 2026-12-22
**Lesson**: A helper that writes into what it is given is right for the callers it was written for. Before a second caller takes it, ask whose the thing written is there; and let the write ask for leave by its type, because a comment on another function does not stop it.

**Why**: The query walk's filter (`WalkFilter`, src/dom/selector_matching.zig) reads the token of a class once and keeps it in the compiled selector. For querySelectorAll() that is right: the selector is in its document's cache, and one thread reads it. The style engine matches with the same `Matcher`, and its selectors are not its own: the rules nested under a rule share its selector, sealed; every document that adopted a sheet reads it; and the user agent's sheet is read by every Browser's thread at once. `Matcher.class_ids` and the comment on `hasClassToken` say so, and the walk reached the writer past both.

**What Happened**: :has() matched every element under its anchor in full, so its walk was given the query walk's filter (GitHub #689). It was measured with queries, `article:has(input[disabled])`, and every test directory passed. In a page with `#outer:has(.test) { & .x { ... } }` the first style wrote the token of `.test` into the sealed selector, and the process ended when the sheet went, at the start of the next page. A comparison of 17,732 web tests showed it as one crash, of the wrong file: the page that crashed is the one after. The rule for such a loss ran that file alone three times, where it passes, and would have called it chance (GitHub #853). The two files in a row crashed every time.

**Fix**: A style match uses no filter that keeps anything. Every writer of what a selector keeps takes a `Keeps`, a value of no size that a query's call has and that `Keeps.of(matcher)` gives for a query's matcher only; in a Debug build it fails for the style engine's, at the first match and for every rule. A test matches thirty selectors as rules and asks that each is as the parser left it.

**Takeaway**: **When a helper moves to a second caller, list what it writes and whose that is there, and put the right to write into the signature. And run a crash again with the pages that ran before it, never alone.**
