# Workflow: A qualifier carried into a new sharing rule is replayed on the lanes in flight before it ships

**Date**: 2026-12-21
**Lesson**: Before a sharing rule ships, run the gate's own plan commands over the tips of the lanes in flight. A qualifier carried over from the old design can exclude every one of them, and the unit tests will not show it.

**Why**: The 2026-12-14 merge train required the members' WPT areas to be disjoint. That rule protected a design in which each member ran its own A/B at its own tip, so an overlap would have left the combined tree's behaviour in that area unmeasured. On 2026-12-21 the user asked for one FULL A/B per train instead of one per lane. The new design kept the area rule because the brief listed it. The tests were written with disjoint `dirs` plans (url, css, html), and they passed.

**What Happened**: Lane train2 extended merge_gate so that a train's A/B and Linux gates stand for each member. The dry check against two real lanes refused the train: "the members' WPT areas overlap: evt657's A/B is the whole worklist". `merge_gate --ab-plan` showed that every in-flight lane needing an A/B (evt657, parse2, ins653, node650, sel667, bst598, str652) was WIDE (`--full`). A WIDE plan meets every other plan, so under the carried-over rule the shared A/B could never fire for any of them. The area rule was the integrator's implementation detail; the user's 12-14 wording had been "disjoint files". The train's A/B runs at the combined tree, so it measures the members' interaction itself, and areas now matter only for attributing findings. [ruling train2-5] dropped the qualifier. A finding that several members' areas reach, or none, is attributed by a targeted re-run at each member's own tree.

**Fix**:
1. List every qualifier the new rule inherits, and for each one write down the premise it protected in the old design.
2. Run the gate's plan commands (`--ab-plan`, `--verify-plan`, `--cost-plan`) over the in-flight tips, and count how many lanes each qualifier excludes.
3. A qualifier that excludes nearly everyone, or whose premise the new design removes, goes to the integrator with those counts before it ships.

**Takeaway**: **A unit test proves that a rule does what it says; only the live population shows whether the rule ever applies. Replay a new sharing rule's qualifiers on the lanes in flight before it ships.**
