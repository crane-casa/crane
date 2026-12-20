# Testing: A State layout change is pinned by suites a spec-scoped run never compiles

**Date**: 2026-12-18
**Lesson**: Before committing a change to where a generated State keeps its fields, grep every test suite for the fields it moves and compile each suite that names them. A `-Dspec=<area>` run compiles only that area's suites.

**Why**: Layout pins and probes live with the layout's owner, not with the feature that moves it. `tests/dom/perf2b6_node_layout_test.zig` pins which node levels keep an `_internal` pointer, and `tests/dom/nm1_node_layout_probe_test.zig` reads Document's `_internal` field type to print its block. A test directory is one executable, so one stale `@FieldType` in any file fails the whole directory's compile.

**What Happened**: Lane gebn1 (GitHub #595) moved Document's InternalState from an InstanceRegistry block into its State (`runtime.OwnState`, `embedded_in_state`), so `Document.State.own` lost `_internal`. The change was compiled and tested with `-Dspec=html` (its own test) and `-Dspec=v8`, both green, and committed. The batch's native gates on both OSes then failed to compile `tests-dom`: `nm1_node_layout_probe_test.zig:432: no field named '_internal'`. `perf2b6_node_layout_test.zig` still asserted that Document keeps the pointer, which would have failed at run time. That cost a full gate round on each OS.

**Fix**:
1. For a change that adds, removes or moves a State field, `grep -rn '"<field>"' tests/ src/` for the field's name as a string (`@FieldType`, `@hasField`) and for the State type names it touches.
2. Compile and run every suite those hits live in (`-Dspec=dom`, `-Dspec=html`, ...) before the commit, not only the feature's own.
3. Update a pin that encodes the old layout in the same commit, saying what moved and when.

**Takeaway**: **A spec-scoped green run proves only that spec's suites. A layout change is pinned by layout tests elsewhere: grep for the moved field names and compile those suites too, before the commit.**
