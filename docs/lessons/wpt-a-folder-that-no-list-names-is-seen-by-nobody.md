# WPT: A folder of tests that no list names is seen by nobody

**Date**: 2026-12-25
**Lesson**: The web test list says why a folder is in and why a file is out, and says nothing of a folder that nobody thought of.

**Why**: `tools/wpt_subset.py` takes what its INCLUDE names. A folder with no line there is neither taken nor refused, no run has it, and no figure misses it. The rate of the list was above 99 percent all the while.

**What Happened**: An import map's entry for a folder (`"three/addons/": "/three/jsm/"`) did nothing in Crane (GitHub #1517). Every page that is written so stopped at its first import. The web tests have a folder for import maps with a file that asks for exactly this, and Crane had never run it: 72 of the 239 subtests of that one file failed. It was found by hand, beside another piece of work, while the messages of failed imports were set beside Chrome's. On that day 177 of the 258 top folders of the tests had no line in the script, for more than 6,000 addresses: pointer events, preload, input events and speculation rules among them.

**Fix**:

- Working on a feature, look for its folder in the tests themselves (`ls tests/wpt`, `grep -rl <name> tests/wpt --include='*.html'`), not in the list.
- Is it not in the list, run it once by hand: `wpt_runner --from-file=<a list of its files>`. A list has the files, not the addresses with their `?variant`.
- Put a line for it into INCLUDE, or into EXCLUDE with the reason. A new top folder has to be named in `tests/wpt_runner/config.zig` and in `tools/merge_gate_ab_dirs.txt` too; their tests say so.

**Takeaway**: **A list of what is tested has to name what is left out as well. Until it does, look into the tests' own folders before you believe that a feature is covered.**
