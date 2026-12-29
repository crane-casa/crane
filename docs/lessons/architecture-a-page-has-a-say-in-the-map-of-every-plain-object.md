# Architecture: A page has a say in the map of every plain object

**Date**: 2026-12-28
**Lesson**: A check that reads V8's layout off an object of its own reads the page's objects too: all plain objects that begin alike share one tree of maps.

**Why**: The adapter reads a few facts of V8's maps directly and proves once an isolate that they are where it reads them, on objects that it makes for that. V8 has one map for all objects that got the same names in the same order, whoever made them, and generalizes it in place: after a page's `{ a: {}, b: {}, view: {} }` the field `a` of `{"a":1.5,"b":{},"c":"d"}` no longer says that it holds a number with a fraction. Below a map with 1,536 others V8 keeps no more, and an object that gets another attribute there has a dictionary.

**What Happened**: `readsCloneFacts` asked whether the field of 1.5 says so. A web test made an object with a buffer in `a` before its first `structuredClone`, and the bug-finding run ended in the check (GitHub #2044). A release took it for a V8 that keeps the fact elsewhere, and cloned everything in that isolate through bytes: right, and slow for good, which no gate shows. Every unit test had a page that made nothing before it asked. The red test found the older check of the same kind, `readsMapFacts`, ending the same way on a page with 1,700 shapes. A first repair asked an object of a template's own instead: V8 does not say it of those at all.

**Fix**: The clone looks at the field, whether it has a number with a box, and not at what the map says of it. What is still asked (extensible, a prototype's, writable, where a field lies) no page can change in a map that it shares. Where the answer cannot be had, it is no, without an end of the process.

**Takeaway**: **Ask V8's map only what no page can change in it, look at the value for the rest, and test such a check behind a page that has made objects of the same names first.**
