# Architecture: A "no script has seen it" mark is set by the consumer, not the producer

**Date**: 2026-12-20
**Lesson**: A fast path that skips steps because no script can reach an object must be switched on by the code that consumes the object and knows it never escapes. The code that makes the object cannot know that, because some of its callers hand the object to script. Before you cite another engine's behaviour as a bug, run it.

**Why**: A builder such as a fragment parser has many callers. Some consume the result at once: innerHTML, outerHTML and insertAdjacentHTML insert the fragment and destroy it. Others return it to script, as createContextualFragment does. A mark that the builder sets is wrong for the second kind of caller. Script could then observe the steps the mark skips: a MutationObserver's record, a live range's update, a NodeIterator's pre-remove step.

**What Happened**: Lane parse1 (GitHub #677) let DOM insert step 4.1 take a fast-parsed fragment's children by unlink alone. Every other step of "remove" does nothing on a fragment no script has reached.
- The natural place for the mark was the fast parser's build, `dom_parser.fastFragment`. But `Range.createContextualFragment` reaches that build too: legacyFragmentParsingAlgorithmSteps -> parseFragmentIn -> parseFragmentWith -> fastFragment.
- Reading Blink's serialization.cc, the lane first reported a bug in Chrome. CreateFragmentForInnerOuterHTML marks every fast-parsed fragment (HoldsUnnotifiedChildren), and CreateContextualFragment calls it, so the lane concluded a MutationObserver on a contextual fragment would lose its record. Two facts disproved that:
  - A headless Chrome 159 probe of that exact script got one record.
  - html_document_parser_fastpath.cc's CanUseFastPath refuses every content policy but kAllowScriptingContent, and Range passes kAllowScriptingContentAndDoNotMarkAlreadyStarted. Blink's contextual fragment never takes the fast path, so it is never marked.
- So Blink avoids the hazard by keeping script-bound fragments off the fast path. Crane keeps them on it and lets only the consumer ask for the mark.

**Fix**:
1. Give the entry point the consumers call a name and an option that states their promise: `dom_parser.parseFragmentForInsertion` and `FragmentOptions.for_insertion`. Only `html_insertion.legacyParse`, the path of the innerHTML, outerHTML and insertAdjacentHTML sinks, calls it.
2. Have the builder set the mark only when that option is on. Every other path builds an unmarked fragment, createContextualFragment's included.
3. Where the mark is consumed, check its premise in Debug: no wrapper, no registered observer, no live range or iterator in the tree (`mutation.assertUnseenFragment`).
4. Test both kinds of caller (tests/html/parse1_fragment_move_test.zig). The consumers' fragment must be marked and leave no removing step behind. A fragment script holds must never be marked, and its MutationObserver must still get its record.
5. Before you write "browser X gets this wrong", run the script in browser X. A headless probe takes seconds. A conclusion drawn from one function misses the guard in its caller.

**Takeaway**: **"Nobody has seen it" is a promise only the consumer can make: put the switch on the consuming entry point, never on the shared builder, and test a caller that hands the object to script. And probe a browser before you call its code a bug.**
