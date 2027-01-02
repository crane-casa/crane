// What the C sanitizer checks in a build's V8-facing C++, as a program: one
// deliberate undefined behaviour in Crane's own code, and the same one inside a
// function that a V8 header defines. engine_build.zig compiles it as each
// tested build compiles v8_wrapper.cpp (`addSanitizerTestPrograms`), and
// tests/v8/header_checks_test.zig runs it:
//
//   header_checks_<build> own|header|assertion|library|frames|cxx|uncaught
//
// `assertion` is a failed assert(), `library` an index past the end of a vector,
// which the C++ library checks. `frames` runs where each of two functions that
// call one another last has a frame of its own.
//
// (The last two are cxx_runtime_program.cpp's, which is in the same program.)
// It exits kStopped when a check stopped it, and kRan when none did. It
// catches the signals a failed check ends in - the trap instruction's of the
// shipped build, the abort of the full sanitizer's runtime - so that a run
// leaves no crash report on the machine; the runtime's message stays on stderr.

#include <assert.h>
#include <signal.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>

#include <vector>

#include <v8-internal.h>

namespace {

constexpr int kRan = 0;
constexpr int kStopped = 77;
constexpr int kUsage = 64;

void Stopped(int) { _exit(kStopped); }

alignas(8) unsigned char bytes[16];

// The undefined behaviour: a four-byte load from an odd address.
__attribute__((noinline)) uint32_t LoadInOwnCode(uintptr_t address) {
  return *reinterpret_cast<const uint32_t*>(address);
}

// The same load, made by V8's Internals::ReadRawField, which every read of a
// heap object's field in v8-internal.h goes through. It takes a tagged
// address, one more than the object's.
__attribute__((noinline)) uint32_t LoadInHeaderCode(uintptr_t address) {
  return v8::internal::Internals::ReadRawField<uint32_t>(address + 1, 0);
}

__attribute__((noinline)) int AtOf(const std::vector<int>& list, size_t index) {
  return list[index];
}

// How many frames there are from here up to `until`, this function's with them.
__attribute__((noinline)) int FramesUpTo(const void* until) {
  int frames = 0;
  const void* const* at = static_cast<const void* const*>(__builtin_frame_address(0));
  while (at != nullptr && at != until && frames < 64) {
    frames++;
    at = static_cast<const void* const*>(*at);
  }
  return frames;
}

__attribute__((noinline)) int FramesFromACall(const void* until) {
  return FramesUpTo(until);
}

}  // namespace

// cxx_runtime_program.cpp: what the C++ library and the ABI library under it do
// together; how many of its questions had a wrong answer.
int CxxRuntime();
void ThrowWhatNobodyCatches();

int main(int argc, char** argv) {
  if (argc != 2) return kUsage;
  if (strcmp(argv[1], "cxx") == 0) return CxxRuntime();
  signal(SIGILL, Stopped);
  signal(SIGTRAP, Stopped);
  signal(SIGABRT, Stopped);
  if (strcmp(argv[1], "uncaught") == 0) ThrowWhatNobodyCatches();

  // Volatile: the compiler does not know the address is odd, nor drop a load
  // nobody reads.
  volatile uintptr_t odd = reinterpret_cast<uintptr_t>(bytes) + 1;
  volatile uint32_t loaded;
  if (strcmp(argv[1], "own") == 0) {
    loaded = LoadInOwnCode(odd);
  } else if (strcmp(argv[1], "header") == 0) {
    loaded = LoadInHeaderCode(odd);
  } else if (strcmp(argv[1], "assertion") == 0) {
    assert(argc != 2);
    return kRan;
  } else if (strcmp(argv[1], "library") == 0) {
    const std::vector<int> three(3);
    volatile size_t past = 3;
    loaded = static_cast<uint32_t>(AtOf(three, past));
  } else if (strcmp(argv[1], "frames") == 0) {
    return FramesFromACall(__builtin_frame_address(0)) == 2 ? kRan : kStopped;
  } else {
    return kUsage;
  }
  (void)loaded;
  return kRan;
}
