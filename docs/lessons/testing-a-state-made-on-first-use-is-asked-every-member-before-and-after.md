# Testing: A State Made on First Use Is Asked Every Member Before It Is Made and After

**Date**: 2026-12-23
**Lesson**: When a state moves from an object's birth to its first use, compare the answers of every member of an object without it with those of one whose state was made by a step that changes nothing.

**Why**: A reader that finds no state answers something: null, false, nothing. While every object had its state from birth that branch was for objects that were gone, and nobody read it. From the moment the state comes later the same branch is what most of a page's objects answer with, and no test asks for it: a test writes something first, and then the state is there.

**What Happened**: Inputs, forms, images, templates and eighteen other elements got their state with the first thing written to it (GitHub #963). A form that stood in no document and had no child forgot the controls that the parser had given it beside its table, for "it has no state" was read as "it names nothing". The end of a load asked an image that was gone, and took the words of its freed slot for a state. When the branch was joined with main's, a reader that had come meanwhile, the coordinate of a click on an image button, stood in the old way: it compiled, and answered for an element that has no state yet from the branch that was meant for one that is gone.

**Fix**:
1. List the members from the interface itself, by its prototype, and not from the change: `Object.getOwnPropertyDescriptor` over the prototype chain finds the ones nobody thought of, and those that another branch brings.
2. Make two objects alike, by each way a page makes them (attributes, the parser, a copy). Make the state of the second by a step that changes nothing, like `setCustomValidity('x'); setCustomValidity('')`.
3. Ask both the same, a new pair for each question, and compare what they say, what they throw, and what a form sends, a selector matches and a copy says. Count the questions, and fail when there are too few (tests/html/ins653_made_on_demand_test.zig asks more than 3,000).
4. In the code have one reader that gives the state or its defaults, and one that makes it, so that no reader has a branch of its own for "none".

5. Count the reads as well, before the state is made and after. An answer that is right can come the long way: a form without its state said nothing of its names in the quick path, so each member read of a new form ran the generic one, 531 instructions more, until a benchmark of `form.action` showed it (GitHub #1044; found the same evening).

**Takeaway**: **An object without its state yet is a new case for every reader there is: let the interface list the readers, and compare the two answers.**
