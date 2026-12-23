# Testing: Ask each short path from an isolated world too

**Date**: 2026-12-22
**Lesson**: A path that reads an object by its main-world wrapper needs a test from an isolated world in the state where the path has no way back.

**Why**: An isolated world's wrapper is made from the same templates and passes the same checks of its type, but it names its object another way: a node's by a holder's anchor and the world's record, not by the node's own anchor. A callback that finds no node anchor can run the generic steps. A function that V8's optimized code calls directly cannot: it has to answer.

**What Happened**: The first version of the members' fast calls answered 0 and false where it found no node anchor, with a comment about an object whose realm is gone. In a hot loop of a content script `element.nodeType` would have been 0. It was found by reading the code again; the test that reads the members from an isolated world could not have found it, because its loop runs a hundred times and V8 compiles nothing in it.

**Fix**: The fast call finds the node by the world's record as well (direct_members.zig), and tests/html/bind621_fast_members_test.zig heats every member in an isolated world and compares the answers.

**Takeaway**: **List every kind of receiver a check lets through, and make a test for each in the state the path is for: optimized, if only optimized code takes it.**
