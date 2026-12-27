# Testing: Beside the last release, each test is compared by its name, not the total

**Date**: 2026-12-27
**Lesson**: A suite's total says how much was won, and hides what was lost. Before a release, list each test that the last release passes and this one does not, and write down why for each.

**Why**: A change that is right by itself takes something from a client that never met it before: a page kept for going back is no longer asked for again, a dialog that stays open for one client holds the command of another. The tests that say so are few, they stand among thousands that have come to pass, and each of them is easily taken for one of those that never did.

**What Happened**: Crane 0.2 passed 1,443 more tests of Playwright's own suite than 0.1.0, 462 more of Puppeteer's and 44 more of chrome-devtools-mcp's, and every report gave those totals. Compared by name, five tests were lost. Three of them were things that a user would have met: a navigation beside an open dialog never ended (GitHub #1897), since a client is told that somebody can answer the dialog (#1686), and Back showed a page that had said no-store to a user who had signed out (GitHub #1550), since pages are kept for going back.

**Fix**: The comparison is a script that is run before a release, and each lost test needs a written reason or a repair. Three things made it lie at first:
1. A test is known by its file, its own suite and its name. The suites around it were written in one run and not in another, and fifty tests seemed to be gone.
2. A test that is not in the new run is lost as well. Node's `--test-force-exit` cuts the last of what a test file says when many run at once: such a file is run again alone, with its own report file.
3. A test that the suite expects to fail counts as passed when it fails. One of the five was that: the older browser had the fault the suite expects.

**Takeaway**: **Totals are for progress, names are for losses. Compare with the last release by name, and let no loss stand without its reason in writing.**
