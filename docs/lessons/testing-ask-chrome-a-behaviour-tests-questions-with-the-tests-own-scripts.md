# Testing: Ask Chrome a Behaviour Test's Questions With the Test's Own Scripts Before It Is Red

**Date**: 2026-12-24
**Lesson**: Write a unit test's questions as page scripts that say what they expect, and run those very scripts in Chrome before the fix is written. A minute there tells which expectations are the platform's and which are only the author's.

**Why**: A test that is written before its fix has nobody to correct it. Red says that Crane does not do what the test wants, not that the test wants the right thing; and when the fix is made to satisfy it, both are wrong together. A probe page written for Chrome beside the test asks something slightly different, and goes stale.

**What Happened**: Four new test files of GitHub #1120 and #1125, about sixty scripts, were run in Chrome 160 before anything was compiled. Fifty-odd agreed. The others were the author's mistakes: a page's style sheet was expected to reach into a shadow tree; an element whose class had thrown was expected not to be an instance of the class, though its prototype had been set by then; the elements that a new `innerHTML` replaces were expected to hear of it before the new ones are upgraded, when the new ones are first; and a microtask was expected to run at a `</script>` that `document.write()` had brought, where the caller's script is still running. The last one asked for a page that is really loaded, and got a test file of its own.

**Fix**:
1. Keep each question in a script that answers "ok" or what it saw instead, with a small `is(what, got, want)` and a log that the page's classes and listeners write.
2. Take the scripts out of the Zig file mechanically (the lines that start with `\\` after `expectOk(`), put them in one page a test after the same fixture, and read the answers with `--headless --dump-dom`.
3. Where Chrome differs, read the specification, then decide: the expectation was wrong, or Chrome is, and then the test says so with the step it cites.

**Takeaway**: **The scripts of a behaviour test are the probe: run them in Chrome before Crane, and the red is about Crane.**
