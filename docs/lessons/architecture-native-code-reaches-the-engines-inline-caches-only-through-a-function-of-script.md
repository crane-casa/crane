# Architecture: Native code reaches the engine's inline caches only through a function of script

**Date**: 2026-12-22
**Status** (2026-12-23, the same lane): superseded for options objects. The takeaway holds - ask about the shape, not about the name - but the function of script is gone: an object's map is one word to read, it fixes the object's own names and their kinds, and native code can keep what a map says as V8's own caches do (v8_wrapper.cpp "WHAT AN OPTIONS OBJECT GIVES"). That serves the first objects of a page and one with a debugger, which the function could not, and costs a third as much: the call into script and back out was most of what was left.
**Lesson**: To ask one object for thirty names, call one small function of script that asks for them, not the engine's API thirty times.

**Why**: `v8::Object::Get` looks a name up on the object and on each prototype, some 750 instructions when it is on neither. Script's own `'name' in object` is one compare once the engine has seen the object's shape: its inline cache knows that the shape has no such name and that no prototype has gained one. V8 has no API that uses those caches; a function of script is the one way in.

**What Happened**: Lane node650 (GitHub #843). `new MouseEvent(type, { relatedTarget })` read thirty dictionary members to find one: 22,000 of the 36,000 instructions of the event and its dispatch. Every browser does the same (Blink's FillMembers, Gecko's `<Dict>::Init`, WebKit's convertDictionary: one engine call a member), so there was nothing to copy. A dictionary type that is converted often now has a function made from its members, in a context of the adapter's own that no script can reach. It asks an ordinary object for all the names and hands the values script gave to native code: `new MouseEvent(type, { relatedTarget })` takes 9,900 instructions, where Chrome 160 takes 16,000.

**Fix**:
1. Count what the API is asked and how often the answer is "nothing there". The absent members were the cost, not the given one.
2. Make the function late, once as much was spent without it as its making costs: a context and a compile cost 3.4 million instructions, and most pages convert a type a few times.
3. Leave to the old way whatever may run the page's script, and pin with a test that both ways see and do the same, over every kind of object: accessors, proxies, class instances, a changed prototype.

**Takeaway**: **When a native loop asks the engine the same questions of objects of one shape, hand the loop to the engine: the caches that make script fast are closed to its API.**
