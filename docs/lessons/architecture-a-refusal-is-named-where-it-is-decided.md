# Architecture: A refusal is named where it is decided

**Date**: 2026-12-25
**Lesson**: A specification's algorithms answer "a network error" or "blocked" for a dozen reasons. Whoever has to explain one later cannot find it out again: the step that decides has to write it down.

**Why**: Fetch, CSP and HTML give script one answer for every refusal, on purpose. The people who write the page, and their tools, need the other answer: which rule it was, and what of the header or of the policy broke it. That is known in one place, the step that returns, and in none above it: the header list is gone, the preflight's answer is freed, the policy was a clone of the request's.

**What Happened**: Every request that CORS refused was told to DevTools clients as "Failed to load resource: net::ERR_FAILED", and what a policy blocked in a page was not told at all (GitHub #1344). The observer of a Browser's requests hears of a failure with a text and the request, and could have checked the CORS headers a second time - on the wrong hop, without the preflight, and with a second reading of the same rule to keep in step.

**Fix**: Each deciding step records its reason with the value that broke it: the request has a `refusal` (src/fetch/internal/refusal.zig), set by main fetch, the CORS check, the preflight and the redirect; a CSP violation carries what its words need, its source and its inline type, to the one place that reports every violation (src/dom/csp_violations.zig). The words are made at the end, by the one who tells them, and only while somebody listens.

**Takeaway**: **When an algorithm folds many reasons into one answer, record the reason in the step that decides it, as data beside the answer; never work it out again from what is left.**
