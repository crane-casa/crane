# WPT: A folder of tests that no list names is seen by nobody

**Date**: 2026-12-25
**Lesson**: The web test list says why a folder is in and why a file is out, and says nothing of a folder that nobody thought of.

**Why**: `tools/wpt_subset.py` takes what its INCLUDE names. A folder with no line there is neither taken nor refused, no run has it, and no figure misses it. The rate of the list was above 99 percent all the while.

**What Happened**: An import map's entry for a folder (`"three/addons/": "/three/jsm/"`) did nothing in Crane (GitHub #1517). Every page that is written so stopped at its first import. The web tests have a folder for import maps with a file that asks for exactly this, and Crane had never run it: 72 of the 239 subtests of that one file failed. It was found by hand, beside another piece of work, while the messages of failed imports were set beside Chrome's. On that day 179 other folders with tests had no line in the script, for more than 6,000 addresses: pointer events, preload, input events and speculation rules among them.

**Fix**:

- Working on a feature, look for its folder in the tests themselves (`ls tests/wpt`, `grep -rl <name> tests/wpt --include='*.html'`), not in the list.
- Is it not in the list, run it once by hand: `wpt_runner --from-file=<a list of its files>`. A list has the files, not the addresses with their `?variant`.
- Every folder is in INCLUDE or in OUT_FOLDERS now, with the reason. The script ends for one that is in neither, and so does a test of `tests/wpt_runner/config.zig` for a checked-out tree: a folder that an update of the tests brings is looked at once.
- A folder that joins the list has to be named in `tests/wpt_runner/config.zig` and in `tools/merge_gate_ab_dirs.txt` too; their tests say so.

**Takeaway**: **A list of what is tested has to name what is left out as well, and something has to fail for what neither side names.**
