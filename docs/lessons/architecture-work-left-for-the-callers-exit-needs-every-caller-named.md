# Architecture: Work left for the caller's exit needs every caller named

**Date**: 2026-12-23
**Lesson**: A function that leaves something for "the caller's exit" to do is right only for callers that have that exit. List every caller, the ones behind a hook too, before the function begins to owe anything, and have each say which kind it is.

**Why**: A shared fast path has two kinds of callers sooner or later: the entry point it was written for, and an algorithm that takes it as a shortcut from inside. They look the same from within the function. What differs is what happens after it returns.

**What Happened**: The binding writes an attribute directly where nobody is told of the change. A custom element that observes the attribute became the one hearer such a write may have (GitHub #880): the write enqueues the element's reaction and the binding's exit runs it, as [CEReactions] says. The writer was read as the binding's own. But `element_attributes.set`, the step of every generic setter and of a dialog that is shown, tries the same writer first. Its change left a reaction owed inside another algorithm's scope, and that algorithm's exit is not the one that pays. The targeted tests passed; a comparison of 4,000 random changes with the general path stopped at the assertion that no other exit ever sees the debt.

**Fix**: The caller says who it is. `element_attributes.Writer` is `.member` for a direct member, which owes the reaction to its exit, and `.algorithm` for a step, whose reaction goes where that algorithm's others wait. The depth of the call stack would not have told them apart: a step the user agent takes in a task of its own is at the same depth as a direct member, and has no exit at all.

**Takeaway**: **When a shared function starts to leave work for its caller, grep for every caller first, and make the caller pass what it is; do not infer it from the state of the stack. And assert, where the debt could be met by anybody else, that nobody else meets it: that assertion is what found this one.**
