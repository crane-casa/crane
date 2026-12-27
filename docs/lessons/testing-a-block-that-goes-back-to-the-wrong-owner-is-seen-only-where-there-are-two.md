# Testing: A block that goes back to the wrong owner is seen only where there are two

**Date**: 2026-12-26
**Lesson**: A unit test that gives both sides one allocator, and a page test in a Browser that has no Profile, cannot see a block that is given back to an
allocator which it is not from.

**Why**: A Browser and its Profile have a heap each (runtime/heap), and what a service worker answers is made with the Profile's and used by the page's Browser.
Where a test makes both sides with `std.testing.allocator`, or lets the Browser host the service worker itself, the two are one, and every wrong free is a right
one.

**What Happened**: Pages that ask for things at random found it (GitHub #1811): the strings of a response's URL list were given back to the fetch's allocator. A
look over the other callers found the same mistake in what copies a response's body (GitHub #1821): it freed what the body's pipe had given with the body's
allocator, and the body of a clone has another one than its pipe. Both places had tests. `src/fetch` alone has 600, and each of them has one allocator; and the
web platform tests run in Browsers that have no Profile.

**Fix**:
- The part's owner frees it: `InternalResponse.clearUrls()`, `BodyPipe.allocator` for what `take()` gave. A function that is handed both a response and "the"
  allocator is the place to look at.
- In a unit test each side gets a `std.testing.FailingAllocator` of its own over the test's, and at the end each has as many deallocations as allocations.
- In a page test the Browser gets a Profile (`Profile.create`, `.profile = profile`): then the two heaps are there, and a wrong owner is a panic with the place
  (tests/html/bst598_answer_owners_test.zig, which does with an answer whatever a page can do with one).

**Status** (2026-12-26): a page test has the two heaps by itself now, and so have the web platform tests (GitHub #1823): a Browser that a test gives no Profile
has one of its own (`BrowserConfig.own_profile`). A test of a Browser that is of none says `.own_profile = false`. A unit test still has to be given the two.

**Takeaway**: **Ask of every test of something that crosses from one owner to another: would it fail if the block went back to the wrong one? With one allocator
on both sides the answer is no.**
