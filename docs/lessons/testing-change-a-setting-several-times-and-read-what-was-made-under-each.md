# Testing: Change a setting several times, and read what was made under each

**Date**: 2026-12-24
**Lesson**: A cache's invalidation is tested with several changes in a row and with an object made under each: one change shows that a changed stamp is noticed once, not that every one is.

**Why**: What is kept with a stamp is stale where two stamps differ, and whether they are compared rightly shows only in the pairs that a test makes. V8's Date keeps its local fields so. The isolate's stamp is a bare number and the Date's a Smi, which is twice as much in memory, and the builtins compare the two words as they are stored: a Date of stamp 1 passes for one of stamp 2, one of 3 for one of 6. A single change makes the pair 0 and 1, which differ in both forms.

**What Happened**: Emulation.setTimezoneOverride (GitHub #718) gave a page Tokyo's hours and then the machine's again, and every Date said so. With a third zone in the test, a Date that the page had made under Tokyo still said Tokyo's hour under St. John's. Chrome 160 does it too: after the second change, `getHours()` of each Date that was there is the first zone's (wpt-results/lanes/cmds1/evidence/timezone/dates-chrome160.txt). Playwright's own test of the option makes its Date after each change and asks for `toString()`, which V8 does not keep: green on both.

**Fix**:
1. The adapter keeps the stamp odd, for no odd number is twice another (v8_wrapper.cpp `putTimeZoneInForce`).
2. The test goes three times through three zones and the machine's, makes a Date at each step and reads all of them at each (tests/v8/cmds1_system_time_zone_test.zig).

**Takeaway**: **Take a setting through several values, make an object under each, and read all of them after every change: a cache's key can match by accident in a pair that one change never makes.**
