# Testing: A page that counts one thing must not hold another that is counted too

**Date**: 2026-12-23
**Lesson**: A test counted the updates that a focused element brings, and found some that the change could not explain. One line of its style sheet, there for another row of the same test, made the page one of another kind.

**Why**: A count adds up everybody who asks. A page that is made to serve several rows holds the reasons of all of them, and a surplus names none.

**What Happened**: The page of a test for #59 had `#shown::after { content: attr(data-label) }`, for the row in which an attr() reads an attribute. An attr() may bring in a url(), so a page with one counts as one that uses images, and was updated for each change of its children to look for them. Three rows about focus and transitions showed updates "for a new textContent". Two readings of the invalidation and a build with prints went into them; the answer was in the test's own markup, and it was a real defect of its own (#314's fourth point), in a place where nobody had looked.

**Fix**: Each page holds only what its rows count; the row about attr() has a page of its own. The surplus was explained before the hand-in, not subtracted, and became the next piece of work.

**Takeaway**: **When a count is off by something that the change cannot explain, read the page that is counted before the code. And explain a surplus: it is somebody's request.**
