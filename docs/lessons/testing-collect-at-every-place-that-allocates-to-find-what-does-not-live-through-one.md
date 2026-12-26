# Testing: Collect at Every Place That Allocates to Find What Does Not Live Through One

**Date**: 2026-12-26
**Lesson**: A fault that needs a garbage collection between two lines is found by making one there, not by waiting for it: a build that collects at one in twelve or eighty of the places where the adapter asks V8 for memory runs the web tests, and names every such place in an hour.

**Why**: V8 collects where something is allocated and no room is left, so in the middle of any function of `v8_wrapper.cpp`, but at one given line once in millions of calls. No unit test meets it, no web test, and hardly a page; a browser that serves pages for days does. Reading the code for it finds what the reader thinks of: a look at each handle that is read after an allocation had found one of the three places of #1645, and not the one that ended the browser in 38 of 43 files.

**What Happened**: #1632 was one crash of a page, seen once: a wrapper read by a handle that keeps nothing, after a call that allocates. A copy of the adapter was made in which each call of V8's that allocates first collects, at one in twelve of them the young generation, at one in eighty everything. 1,367 web test files with full collections ended the browser 43 times, in three places that nobody had asked about. In the worst of them no handle was wrong at all: an object's record was listed, then something was hung on the object, which allocates, and then the record was counted; a full collection in between counts every listed record, so this one was counted twice.

**Fix**:
1. `-Dv8-collect-young=12 -Dv8-collect-full=80` (docs/wpt.md) build that adapter, and `collects.h` holds the list of V8's calls that count. Run it over all the web tests after a change of how the adapter holds or records things.
2. Each place that it finds gets a test with `everyPlace` (tests/v8/every_allocation.zig): the call is made with a collection at its first place, then at its second, until it has no more. That is exact, and does not depend on what V8 thinks of its heap.
3. The cure is an order, not a hold: read what a weak handle names, or an address, after the last call that allocates or into a scope before the first; and finish a record before the first call that allocates, since a full collection reads every record that is listed.

**Takeaway**: **What can happen between two lines will: make it happen between every two lines, and let the tests that exist say where it matters.**
