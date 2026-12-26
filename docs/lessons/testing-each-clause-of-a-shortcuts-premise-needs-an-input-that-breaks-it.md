# Testing: Each clause of a shortcut's premise needs an input that breaks it

**Date**: 2026-12-26
**Lesson**: An assertion under a shortcut guards the inputs that reach it and no others. For each thing that the shortcut presumes, a test has to bring the case where it is not so.

**Why**: A shortcut is right "because no document holds these nodes", and the assertion below it says so. Whoever writes the tests thinks of the same premise, so the inputs that come to mind are the ones that keep it: the assertion is silent, and its silence looks like proof. What breaks a premise is seldom its plain opposite. It is a thing beside it that the words did not name.

**What Happened**: The parser takes simple markup in runs (GitHub #651). Under a target in no document it links the new nodes and leaves out the rest of "insert", which has nothing to do there. That was held by 4,000 random inputs against the token-by-token parse, node for node, and by a Debug assertion in the insertion itself: the parent is in no tree scope with maps of IDs. But a shadow root that no document holds is such a scope. The parser meets one in what `setHTMLUnsafe()` is given and in the content of a template. For five days `getElementById()` and `#id` selectors found nothing in a component that came into the page that way (GitHub #1615), and every nightly had it. The random inputs had templates, tables, forms and foreign elements, but no `<template shadowrootmode>`: it needs an option of the parser that the tests never set. And the two trees were compared node for node, not by what a page asks of them, so they would have been equal. The assertion fired on the first day that a folder of web tests ran which nobody had run before (scroll-animations/css/).

**Fix**:

- The random inputs go into shadow roots too, and the dump of a tree asks each document and each shadow root for its IDs: each must find the first element that has it.
- The page of the test asks everything else that hears of a new node, beside Chrome: slots, components defined before and after, the root's own style sheet, lists that a script holds, slotchange events. All of it was right already.

**Takeaway**: **List what the shortcut presumes, clause by clause, and give the random inputs one thing that breaks each clause. Compare two trees by what a page can ask of them, not only by their nodes.**
