# Spec Compliance: A Step That Waits for a Promise Says by Type Whether It Is That Promise or One Resolved With It

**Date**: 2026-12-22
**Lesson**: "Upon fulfillment of pullPromise" reacts to the promise the algorithm returned. "Let startPromise be a promise resolved with startResult" makes a second one, and script sees its two extra microtasks. A helper that takes "a value, perhaps a promise" cannot know which of the two its caller means, so the caller's type has to say it.

**Why**: ECMAScript resolves a promise with another from a job of its own (27.2.2.2 NewPromiseResolveThenableJob), so the steps behind the second promise run two microtasks later than the steps behind the first. Streams uses both forms side by side: start() results are adopted, pull(), write(), close(), transform(), flush() and cancel() results are not. The value handed over is a promise in both cases.

**What Happened**: A change that made no promise for an algorithm with nothing to wait for sent every algorithm's result through one function, which adopted any object it was given. A page's own `async pull()` was then called again two microtasks late, `write()` and `close()` too. The WPT files stayed green, and so did the tests written for the change, because none put script's own reactions between the steps (GitHub #652). A test that set two chains of `Promise.resolve().then()` around each case and pinned the whole order showed it at once.

**Fix**: `streams_js.Promised` is what an algorithm returns that the steps react to directly (resolved, a promise, or a specification's own promise), and `streams_js.Started` is what start() returns, which is adopted. Neither converts to the other. `tests/v8/str652_transform_turns_test.zig` holds 24 orders recorded on the code before the change.

**Takeaway**: **Give "the promise itself" and "a promise resolved with it" two types. Before you replace how a promise is made or reacted to, record the full order of script's own microtasks around it on the old code: the turn is the only thing script can see, and no pass count shows it.**
