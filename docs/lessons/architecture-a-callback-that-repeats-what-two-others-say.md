# Architecture: A Callback That Repeats What Two Others Say Costs More Than Both

**Date**: 2026-12-23
**Lesson**: For each callback of an interceptor, ask what the engine does without it: V8 makes a property's descriptor of the query's attributes and the getter's value by itself.

**Why**: An interceptor is configured with every callback the interface might need, and each one that is there is called, whether or not it says something new. The descriptor callback has to answer with an object, which V8 takes apart again; the query answers with a small integer and the getter with the value.

**What Happened**: `{ ...el.dataset }` with two names took 60,000 instructions where Chrome takes 23,000 (#1038). V8 asks for the descriptor of each name before it reads it, and Crane made a descriptor object for each: nine handles, a template and three property writes. For an interface with a named setter the descriptor is `{value, writable: true, enumerable, configurable: true}`, which is what V8 derives from the query and the getter (15.7 `JSReceiver::GetOwnPropertyDescriptor`), and both were answered from the element in place already. Without a setter the callback stays: `writable: false` is something the query may not say, because V8 would then refuse a write to an heir.

**Fix**: Leave the callback out where a predicate over the interface shows that it repeats the others (`descriptor_says_more`), and pin every descriptor in a test, for an interface with a setter and for two without.

**Takeaway**: **A callback that is always installed is always paid for: install the ones that say something the others do not.**
