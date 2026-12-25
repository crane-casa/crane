# Testing: Ask a binding's shortcut on the second page, in a later frame and in another world

**Date**: 2026-12-25
**Lesson**: A shortcut that makes an object without the generic path is only taken where the engine knows the interface already, so a test with one page never reaches it: ask the same thing again on a second page of the tab, in a frame made later, and in an isolated world, before anything names the interface.

**Why**: Much of a realm is made when script first reads it: the interface object, and with it what Web IDL puts on the prototype. Much of an agent is made when any realm first needs it: the interface's template. The first page of a process has neither, and so takes the long way, which makes both. The second page finds the template and not the interface object, and only there the shortcut runs. Every test of the shortcut that opens one page tests the long way.

**What Happened**: GH #1060 made a realm's first rectangle, point or matrix of its numbers alone, as a copy of an object made of the interface's template (`plain_object_wrap.prepare`). The generic path builds the interface object right before it calls the same function of V8 (`template_registry.wrapInstanceAsV8Object`); the new one did not. From the second page of a tab on, and in every later frame, `Object.prototype.toString.call(el.getBoundingClientRect())` was "[object Object]". The suites passed: a test has one page, and each WPT file asks for a class only where it has named the interface. What showed it was css/geometry/DOMMatrix-newobject.html in a full run, two subtests of thirty, because an earlier file of the same process had stored a DOMPoint. Alone the file passed four times of four, which looks like a flake; the list of the files that the process had run before it gave the same failure every time, and halving that list named the one file.

**Fix**:
1. The shortcut does what stands before the same call on the long way: compare the two callers of the engine's function line by line.
2. `tests/devtools/parse2_object_classes_test.zig` asks for each object before its interface is named, on four pages, in a frame made later on each, and in an isolated world: class, tag, `constructor`, `instanceof`, prototype.
3. A WPT file that failed once in a sweep and passes alone: take the files that its process had run (journal.shard<n>.jsonl), run them in one process in that order, and halve the list while it still fails.

**Takeaway**: **The first realm of a process takes the long way through everything; a shortcut is tested on the second page.**
