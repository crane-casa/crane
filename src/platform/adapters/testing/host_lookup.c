/* The testing platform's host lookups (GitHub #734): the executable's
 * getaddrinfo, in front of the system's.
 *
 * RFC 6761 section 6.2 reserves the names under .test for testing: none is
 * ever a real host. Crane's unit tests name their pages so, and a page starts
 * fetches its test never asked for - its default /favicon.ico. Asked of the
 * machine's resolver, such a name is as slow as the machine's network, and a
 * Browser's virtual clock stands still while a fetch is in flight: a page
 * timer then never came due.
 *
 * libcurl calls getaddrinfo itself, from a thread of its own, so the
 * platform answers where the call lands: this definition, in the executable,
 * comes before the C library's. Chromium's tests replace theirs the same way
 * for every lookup (net/dns/host_resolver_proc.h, HostResolverProc).
 *
 * Weak, so NOT in every test executable: tests/fetch has a resolver of its own
 * (tests/fetch/dns1_resolver_test.zig exports getaddrinfo), and there this one
 * is not used - that executable's other names under .test still go to the
 * machine's resolver, and `testNameLookups` counts nothing. Everywhere else
 * tests/html/dns734_test_names_test.zig's counts show which one the link took. */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <netdb.h>
#include <stdatomic.h>
#include <stddef.h>
#include <string.h>
#include <strings.h>

/* process-wide: getaddrinfo is one per process and its callers, curl's
 * resolver threads, name no Browser; counted for the tests alone. */
static atomic_uint asked;
static atomic_uint sent_to_system;

typedef int (*lookup_fn)(const char *, const char *, const struct addrinfo *, struct addrinfo **);

#if defined(__has_feature)
#if __has_feature(thread_sanitizer) && defined(__linux__)
#define CRANE_TSAN_LOOKUP 1
/* The sanitizer's runtime is in this executable, and its interceptor hides
 * the C library's own allocations from the race detector. */
extern int __interceptor_getaddrinfo(const char *, const char *, const struct addrinfo *, struct addrinfo **);
#endif
#endif

static lookup_fn system_lookup(void) {
#ifdef CRANE_TSAN_LOOKUP
  return __interceptor_getaddrinfo;
#else
  return (lookup_fn)dlsym(RTLD_NEXT, "getaddrinfo");
#endif
}

/* Whether `name` is "test" or ends in ".test", a final dot or not. */
static int is_test_name(const char *name) {
  size_t length = strlen(name);
  if (length > 0 && name[length - 1] == '.') length--;
  if (length < 4 || strncasecmp(name + length - 4, "test", 4) != 0) return 0;
  return length == 4 || name[length - 5] == '.';
}

/* On Darwin hidden too: dyld settles an executable's exported weak definition
 * against every loaded library's, and libSystem's getaddrinfo is not weak, so
 * it won and this one was never called. Hidden, only the static link chooses. */
#ifdef __APPLE__
#define CRANE_LOOKUP __attribute__((weak, visibility("hidden")))
#else
#define CRANE_LOOKUP __attribute__((weak))
#endif

CRANE_LOOKUP int getaddrinfo(const char *restrict name, const char *restrict service, const struct addrinfo *restrict hints, struct addrinfo **restrict result) {
  if (name != NULL && is_test_name(name)) {
    atomic_fetch_add(&asked, 1);
    return EAI_NONAME; /* no such host: what the root's NXDOMAIN reads as */
  }
  lookup_fn next = system_lookup();
  if (next == NULL) return EAI_FAIL;
  /* Counted where the system is asked: none while the answer above stands
   * (tests/html/dns734_test_names_test.zig). */
  if (name != NULL && is_test_name(name)) atomic_fetch_add(&sent_to_system, 1);
  return next(name, service, hints, result);
}

/* Lookups of names under .test so far, and those of them the system's
 * resolver was asked. */
unsigned crane_testing_test_name_lookups(void) { return atomic_load(&asked); }
unsigned crane_testing_test_name_system_lookups(void) { return atomic_load(&sent_to_system); }
