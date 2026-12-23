# Workflow: A crash that passes when it runs alone has shown nothing

**Date**: 2026-12-22
**Lesson**: Re-running the crashed file by itself answers whether the file is
to blame, and the usual cause is the file before it.

**Why**: A page's documents are freed while the next page loads, so what one
page left behind ends the process in another. A comparison that re-runs only
the files whose result changed drops the page that caused it.

**What Happened**: `css/selectors/invalidation/has-sibling.html` crashed once
in the 17,732 files of a train's comparison, and passed its three re-runs. By
the rule for losses (GitHub #786) that is a chance failure. In one process
after `has-css-nesting-shared.html`, the file before it on the same runner, it
crashed every time: a style match had written into a selector that nested rules
share, and every page with a nested rule under `:has(.class)` would have ended
the browser. The bug-finding run of the same tree had it too, as `panics 1`
with no file blamed, because there the page was its runner's last.

**Fix**: `wpt_ab` runs each crash again after the last ten files its runner ran
before it, in one process, on both sides, and names them in the CRASHES section
of `ab-compare.txt` (GitHub #853). `merge_gate` accepts no crash by its re-runs:
it asks for the open issue that owns it.

**Takeaway**: **Ask of a crash what ran before it, never whether it happens
again alone.** A re-run that leaves something out proves only that the thing
left out may matter.
