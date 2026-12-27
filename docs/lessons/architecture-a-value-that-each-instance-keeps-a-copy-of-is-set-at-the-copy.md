# Architecture: A value that each instance keeps a copy of is set at the copy

**Date**: 2026-12-26
**Lesson**: ICU's default locale is one for the process, but V8 reads it once for each isolate and keeps the name. Writing that name gives one isolate its locale. V8 has the function for it, with a symbol in its archive; it is only missing in the public headers.

**Why**: "The default is the process's" was true of the place where the value comes from, and was taken for the place where it is used. In between stood a cache: `Isolate::DefaultLocale()` fills `default_locale_` when it is empty, and the public API can empty it (`LocaleConfigurationChangeNotification`). A cache that can be emptied and filled for one instance is a setting of that instance.

**What Happened**: From November 22 until December 26, 2026, Crane refused every `Emulation.setLocaleOverride` but `en-US`: V8's public API has no setter for one isolate, a setter for the process would have changed every other Browser in it, and a comment said so and waited for an answer to our request to V8. The comment read the public API only. `Isolate::set_default_locale` stands right below the getter that it cited, V8 calls it itself, and `nm` finds it in the archives that Crane links. The lesson about the time zone, two days older, also said that for a plain value, "a locale's name", there is a wall (GitHub #1306).

**Fix**:
1. Read the reader: who asks for the default, and what it keeps of the answer (V8's src/execution/isolate.cc `DefaultLocale`). Every reader that keeps nothing, or goes to the library itself, is on a list of its own: here one, the time zone's name in Date's text, which stays as it was and is written down (docs/deviations.md).
2. Declare the one member by hand, beside the others that the adapter has that way (v8_wrapper.cpp `v8::internal::Isolate`), with nothing of the class but that. An archive without the symbol does not link, so nobody finds out from a wrong answer.
3. Put it behind an engine protocol operation (`engine.setDefaultLocale`), and write a test that asks the function for each thing it must do (tests/v8/cmds1_default_locale_test.zig): the next V8 that changes its meaning fails there.
4. Empty the cache before it is written: V8 drops what it had built and optimized for the old value in the same call.

**Takeaway**: **When a default for the whole process is in the way, look for the copy that each instance keeps of it, and for who writes that copy, in the library's own source. And when a comment says that something cannot be done, look at what it had read.**
