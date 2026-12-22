# Spec Compliance: Muting an error is for what script sees, not for the developer

**Date**: 2026-12-22
**Lesson**: HTML "report an exception" step 4 empties the message, the place and the value of a muted script's error for the `error` event. The developer console, the inspector and a host's own evaluation keep the original. Put the muting where the event is made, and carry "muted" as a fact beside the details; do not empty the details where they are extracted.

**Why**: The security boundary is between two origins' scripts in one page. Whoever reads the console or drives the inspector is the browser's user, who can read the cross-origin script anyway. A fact that an extraction throws away can not be given back later, and one that has no default is asked for at every place that makes one.

**What Happened**: GitHub #770: an exception from a no-CORS script's listener, timer or observer callback reached `window.onerror` in full, because the muting asked which script was RUN (the classic script being evaluated) and not which script THREW. The first design emptied the information in the engine adapter, from V8's `Message::IsOpaque`. Every test of the page would have passed. Reading Blink (`ExecutionContext::DispatchErrorEvent` sanitizes the event, `ExceptionThrown` is given the original) and WebKit (`ScriptExecutionContext::reportException` logs the original after the sanitized event) showed that it would have emptied the developer console too, for every site that loads a library from a CDN with no `crossorigin`.

**Fix**: `runtime.ErrorInfo.muted: bool`, with no default. `html.report_exception.shownToScript` is step 4 and is called for the event only; step 7's console and inspector get the original. Tests: tests/html/evt657_r5_muted_errors_test.zig (the event, by the script that threw), tests/devtools/evt657_r5_muted_exception_test.zig (`Runtime.exceptionThrown` with the original text and place).

**Takeaway**: **When a spec step hides something, ask from whom. Hide it at the reader the step names, and let every other reader have the original.**
