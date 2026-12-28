// A collection where v8_wrapper.cpp asks V8 for memory (GitHub #1645).
//
// V8 collects where something is allocated and there is no room left: in the middle of any function of v8_wrapper.cpp, once in millions of its
// calls, and in no test. A function that has something by a handle that keeps nothing, or by its address, is right as long as that does not
// happen between the two places where it uses it.
//
// The builds that test Crane (CRANE_FOR_TESTS: the test programs and the bug-finding runner) collect at the place that a test names, and nowhere
// else: v8_Isolate_CollectAt, which tests/v8/every_allocation.zig goes through a call's places with, and tests/wpt/crane/bst598-gc-places-*.html
// through those of some 700 attributes and calls of a page's, and some 80 of a worker's (TestUtils.collectAt). -Dv8-collect-young=<n> and -Dv8-collect-full=<n> (engine_build.zig) make a
// build that collects at one in <n> of them by itself, the young generation or everything: it is for the web tests (docs/wpt.md), and each crash
// that it finds is one a page can meet. In every other build nothing here is compiled, and each name below is V8's own.
//
// young_objects.zig makes most wrappers itself, in the room that the young generation has left: v8_Isolate_Place is its place.
//
// Each call of V8's below may allocate. Its first argument goes through `collects` (v8_wrapper.cpp, at its end), so the collection comes where the
// call begins, with what the function has by then in its handles. The other arguments are read after it: what is had by a handle that keeps
// nothing is read in a line before the call, or there is a fault here that no other build has.
// `Local<T>::New` makes a handle and allocates nothing: those few put the name in parentheses, `(Local<Value>::New)(isolate, value)`, and no
// macro sees it.
#pragma once

#define CRANE_COLLECTS (CRANE_FOR_TESTS || CRANE_COLLECT_YOUNG || CRANE_COLLECT_FULL)

#if CRANE_COLLECTS
static v8::Isolate* collects(v8::Isolate* isolate);
template <typename First>
static First&& collects(First&& first) {
    collects(v8::Isolate::TryGetCurrent());
    return std::forward<First>(first);
}

#define New(first, ...) New(collects(first) __VA_OPT__(, ) __VA_ARGS__)
#define NewInstance(first, ...) NewInstance(collects(first) __VA_OPT__(, ) __VA_ARGS__)
#define NewFromUtf8(first, ...) NewFromUtf8(collects(first) __VA_OPT__(, ) __VA_ARGS__)
#define NewFromUtf8Literal(first, ...) NewFromUtf8Literal(collects(first) __VA_OPT__(, ) __VA_ARGS__)
#define NewFromOneByte(first, ...) NewFromOneByte(collects(first) __VA_OPT__(, ) __VA_ARGS__)
#define NewFromTwoByte(first, ...) NewFromTwoByte(collects(first) __VA_OPT__(, ) __VA_ARGS__)
#define NewFromUnsigned(first, ...) NewFromUnsigned(collects(first) __VA_OPT__(, ) __VA_ARGS__)
#define Concat(first, ...) Concat(collects(first) __VA_OPT__(, ) __VA_ARGS__)
#define Clone(first) Clone(collects(first))
#define ForApi(first, ...) ForApi(collects(first) __VA_OPT__(, ) __VA_ARGS__)
#define GetFunction(first) GetFunction(collects(first))
#define SetPrivate(first, ...) SetPrivate(collects(first) __VA_OPT__(, ) __VA_ARGS__)
#define SetAccessorProperty(first, ...) SetAccessorProperty(collects(first) __VA_OPT__(, ) __VA_ARGS__)
#define SetLazyDataProperty(first, ...) SetLazyDataProperty(collects(first) __VA_OPT__(, ) __VA_ARGS__)
#define SetNativeDataProperty(first, ...) SetNativeDataProperty(collects(first) __VA_OPT__(, ) __VA_ARGS__)
#define SetIntegrityLevel(first, ...) SetIntegrityLevel(collects(first) __VA_OPT__(, ) __VA_ARGS__)
#define CreateDataProperty(first, ...) CreateDataProperty(collects(first) __VA_OPT__(, ) __VA_ARGS__)
#define DefineOwnProperty(first, ...) DefineOwnProperty(collects(first) __VA_OPT__(, ) __VA_ARGS__)
#define GetOwnPropertyNames(first, ...) GetOwnPropertyNames(collects(first) __VA_OPT__(, ) __VA_ARGS__)
#define GetOwnPropertyDescriptor(first, ...) GetOwnPropertyDescriptor(collects(first) __VA_OPT__(, ) __VA_ARGS__)
#define Resolve(first, ...) Resolve(collects(first) __VA_OPT__(, ) __VA_ARGS__)
#define Reject(first, ...) Reject(collects(first) __VA_OPT__(, ) __VA_ARGS__)
#define Then(first, ...) Then(collects(first) __VA_OPT__(, ) __VA_ARGS__)
// An object's, a map's or a template's: one with a single argument is a return value's, and allocates nothing.
#define Set(first, ...) Set(__VA_OPT__(collects)(first) __VA_OPT__(, ) __VA_ARGS__)
// The C++ heap asks for a collection, too. No macro sees a name with a template's arguments (`cppgc::MakeGarbageCollected<NodeAnchor>(...)`), so
// the makers of anchors say it.
#define CRANE_COLLECTS_HERE(isolate) collects(isolate)
#else
#define CRANE_COLLECTS_HERE(isolate) (isolate)
#endif
