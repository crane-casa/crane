# Testing: A native key press carries the text that a client sends with it

**Date**: 2026-12-26
**Lesson**: A test that calls `user_input.keyDown` itself sends the key as a client does, with its text: Enter has one too, "\r".

**Why**: `user_input.Key` has the key's name and, apart from it, the text that it makes. A client (Playwright, Puppeteer, the DevTools of a browser) sends Enter with the text "\r". The code goes by the text at some places and by the name at others, so a key without its text takes another way through it than any real key.

**What Happened**: Enter in a list box submits the form by its button, and a test held that, with a key named "Enter" and no text. It passed. By a client nothing was submitted: the carriage return went to the select as a typed letter, which took it, and the letters typed after it matched no option. The scenes of the rehearsal showed it when they were run once more with the repairs: one letter after an Enter did not choose what it does in Chrome, Firefox and WebKit.

**Fix**: In the test's helper, `.text = "\r"` for Enter, the character itself for a key that makes one, null for the arrows and the like and wherever Control or Command is down. In the code, what goes by typed letters asks for a letter: not for "has a text" (select_picker.zig `typeAhead`).

**Takeaway**: **A key is its name and its text: a test that leaves one out tests a key that nobody has. After the repairs, run the client's scenes once more.**
