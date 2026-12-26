# Architecture: An error that is only a name arrives without its value

**Date**: 2026-12-25
**Lesson**: Between the step that refuses a value and the exception that a page reads stand four layers that hand on a name. Let the step that has the value write the text beside the error, let the step that knows the place add the place, and make the default right first: a message must say something even where nobody wrote a text.

**Why**: An error of Zig carries no data. Every layer between the refusal and the exception (a conversion, an implementation, the plumbing of the binding, the throw) knows one part - the value, the argument's number, the member's name - and forgets it when it returns `error.TypeError`.

**What Happened**: `document.querySelector('[')` threw "SyntaxError: SyntaxError", and so did 32 of 43 wrong calls of common methods (GH #1359). The record for such a text was there since November (`runtime.exception_text`), with two users in five weeks. Three things had kept it small:
1. Its default was the bare name, so a step without a text looked no worse than all the others, and nobody saw what was missing.
2. It took a constant text only. "Not a valid selector" without the selector was not worth writing.
3. A TypeError was thrown before the record was looked at, and most wrong calls are TypeErrors.

**Fix**:
1. The default: the sentence that Web IDL has for the name, and the member that failed in front of it, passed in every branch that throws.
2. The text with its value (`failWith(error.SyntaxError, "{f} is not a valid selector.", .{quoted(text)})`), written into the thread's record: no memory is asked for on the way to an exception, and a value is cut to what a person reads.
3. The conversion says what is wanted, the caller says where ("parameter 2 is not of type 'Node'."), and only if a step further in has not said more ("'x' is not a value of ShadowRootMode."): an outer step adds, it never replaces.
4. Nothing of it on the way of a call that succeeds: the words are made at comptime or in the branch that fails. A function that answers "no" without an exception (`URL.parse()`) must not go through the one that writes the text.
5. One test with a row for every text, printed whole when it fails: 131 rows were checked in one run.

**Takeaway**: **Where each site has to opt in, repair the default first: the default is what most of the sites will have.**
