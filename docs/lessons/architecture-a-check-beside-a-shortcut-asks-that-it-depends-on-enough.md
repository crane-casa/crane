# Architecture: A check beside a shortcut asks that it depends on enough, not on the same

**Date**: 2026-12-24
**Lesson**: Where a Debug build works something out twice, the short way and in full, the two answers must be equal, but what they depend on need only be included: everything the full way read has to be among what the short way depends on.

**Why**: Two right ways to one answer ask different questions on the way. One of them may have a filter that spares it a question, or have it from some element on and not before. A check that wants the same questions of both fails on pages where nothing is wrong, and a check that is right to fail and one that is not look the same in a log.

**What Happened**: The elements of one path share the answers that the first of them recorded (match_sharing), and a Debug build matches each of them in full beside it. A walk also has a filter of the names above an element, which it makes only at the thirty-third rule that names an ancestor. The element that recorded was matched before that. The rule `.t-focus-within :focus-within` asked it for its focus, though nothing above it had that class. The full match of a later element had the filter, which rejects such a rule before it asks for anything. The bug-finding build ended with "a shared match read other states than the full match" on css/selectors/invalidation/focus-pseudo-classes-when-ancestor-changes.html, four times out of four. No style was wrong: the shared one was only computed again more often than it had to be.

**Fix**: The full match of the check has the names above the element themselves, whatever the filter says (ancestor_filter.zig `NamesAbove`), so it asks for no more than it must. The check fails where that match read a state that the shared one does not depend on (engine.zig `checkReplayed`). tests/html/bst598_filtered_path_test.zig has the page, one state at a time.

**Takeaway**: **Compare answers for equality and dependencies for inclusion. A shortcut that depends on too little gives a wrong answer; one that depends on too much costs time, which a count finds and a check should not.**
