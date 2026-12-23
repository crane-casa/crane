# Performance: Say how large a case was when you say what it costs

**Date**: 2026-12-23
**Lesson**: A cost measured at one size was reported as the cost of a whole class of pages, and it was that size's alone. Measure at three sizes or more, a hundred times apart, before you say who pays.

**Why**: A path that is taken only when an event falls inside a unit of work - here a collection inside a callback - is rare for small units and certain for large ones. One size shows one side of that.

**What Happened**: A node that script makes and drops inside a listener cost 3,534 instructions, and 1,268 in an inline script. The page that showed it made 200,000 of them in one callback, and the finding went out as "most of a page's script runs in a callback, so real pages pay three times". Asked again with 2,000,000 nodes shared out over callbacks of k each: 1,474 instructions a node at k = 100, 1,214 at 1,000, 1,273 at 10,000, 2,128 at 40,000, 3,214 at 65,000. Only a node made in the same callback in which its collection comes took the slow way, and a young collection comes once in some 65,000. The work was still worth it, for a very large render in one task; its priority had been argued from a case that few pages have. A first draft of the suite's rows made 20,000 nodes in a callback: they read the same before the change and after it, and would have guarded nothing.

**Fix**: tests/perf/workloads/callbacks.html makes 200,000 nodes in one callback and runs the same loop outside one beside it. Each row was run on the console without the change first, and had to be slow there.

**Takeaway**: **Before a finding names who pays, vary the size it was measured at; and before a row goes into the suite, see it fail on the build that has the fault.**
