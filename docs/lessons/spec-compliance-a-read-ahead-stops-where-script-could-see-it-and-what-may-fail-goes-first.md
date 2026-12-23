# Spec Compliance: A read-ahead stops where script could see it, and what may still fail goes first

**Date**: 2026-12-22
**Lesson**: Steps that run nothing may be done early, but the first step that runs script waits until every earlier step that can throw has been done.

**Why**: WebIDL 3.2.18 reads and converts a dictionary's members one after another. Reading a data property early cannot be seen. A getter can, and it must not run at all when a member before it fails to convert.

**What Happened**: Lane node650 (GitHub #843) read the data members of a dictionary together and converted them afterwards. `new MouseEvent('x', { relatedTarget: 5, get screenX() { ... } })` read 5, went on, met the getter and ran it; only then was 5 refused. The page saw its getter run in a call that should have thrown first. The comment said "nobody can see that the members after it were read, which are data as well", and the code did not ask whether the next one was. The test had the case, among thirty others compared with the reader and without it, and had been compiled for three hours and never run: another lane ran it first.

**Fix**: What is read ahead says whether its conversion may still fail (`Taken::kReadPast`). Before anything that could run script, the read ends there, the caller converts what it has, and asks for the rest.

**Takeaway**: **When you move a step ahead of its place, write down what each step it passes can do - run script, throw, or neither - and let the list, not a sentence, decide where you stop. And run a new test on the day it is written: compiled is not run.**
