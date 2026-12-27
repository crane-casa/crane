// What a program's C++ library and the C++ ABI library under it do together:
// exceptions, type information, `dynamic_cast` and the guards of a function's
// statics, thrown and asked for on both sides of the two. On a Mac they come
// from two places, Chromium's libc++ from V8's archive and the ABI library from
// Crane's own build (cxx_abi.zig). engine_build.zig compiles this file as it
// compiles v8_wrapper.cpp, but with exceptions and type information, and links
// it with the C++ library that every product holds (`addSanitizerTestPrograms`).
// tests/v8/cxx_runtime_test.zig runs it.

#include <cxxabi.h>

#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <future>
#include <new>
#include <stdexcept>
#include <string>
#include <thread>
#include <typeinfo>
#include <vector>

namespace {

// The answers so far.
class Answers {
 public:
  void Expect(const char* what, bool holds) {
    if (holds) return;
    std::printf("WRONG: %s\n", what);
    wrong_++;
  }
  int wrong() const { return wrong_; }

 private:
  int wrong_ = 0;
};

struct Base {
  virtual ~Base() = default;
  int base = 1;
};
struct Other {
  virtual ~Other() = default;
  int other = 2;
};
struct Left : virtual Base {
  int left = 3;
};
struct Right : virtual Base {
  int right = 4;
};
struct Whole : Left, Right, Other {
  int whole = 5;
};

struct OwnError : std::runtime_error {
  using std::runtime_error::runtime_error;
};

// How many of them are alive is in `*alive`.
struct Counted {
  explicit Counted(int* count) : alive(count) { ++*alive; }
  Counted(const Counted& other) : alive(other.alive) { ++*alive; }
  ~Counted() { --*alive; }
  int* alive;
};

enum class What { kOwnError, kNumber, kText, kObject };

[[noreturn]] __attribute__((noinline)) void Throw(What what, int* alive) {
  Counted here(alive);
  switch (what) {
    case What::kOwnError:
      throw OwnError("mine");
    case What::kNumber:
      throw 42;
    case What::kText:
      throw std::string("text");
    case What::kObject:
      throw Counted(alive);
  }
  std::abort();
}

[[noreturn]] void ThrowOwnError() {
  int alive = 0;
  Throw(What::kOwnError, &alive);
}

// Whether `call` throws an `E`, and one whose text has `text` in it.
template <typename E, typename Call>
bool Throws(const char* text, Call call) {
  try {
    call();
  } catch (const E& error) {
    return std::strstr(error.what(), text) != nullptr;
  }
  return false;
}

void Exceptions(Answers& answers) {
  int alive = 0;
  answers.Expect("an exception of the program's is caught by its base class, with its text",
                 Throws<std::exception>("mine", [] { ThrowOwnError(); }));
  bool passed_by = false;
  try {
    try {
      ThrowOwnError();
    } catch (const std::logic_error&) {
      passed_by = true;
    }
  } catch (const std::runtime_error&) {
  }
  answers.Expect("a clause for another class lets it pass", !passed_by);
  try {
    Throw(What::kNumber, &alive);
  } catch (int number) {
    answers.Expect("a number is thrown", number == 42);
  }
  try {
    Throw(What::kText, &alive);
  } catch (const std::string& text) {
    answers.Expect("a string of the C++ library is thrown", text == "text");
  }
  try {
    Throw(What::kObject, &alive);
  } catch (const Counted&) {
    answers.Expect("the thrown object lives while it is caught", alive == 1);
  }
  answers.Expect("each object on the way was destroyed", alive == 0);

  // Thrown inside the C++ library's own objects.
  answers.Expect("std::stoi throws invalid_argument", Throws<std::invalid_argument>("stoi", [] { (void)std::stoi("no number"); }));
  answers.Expect("std::stoi throws out_of_range", Throws<std::out_of_range>("stoi", [] { (void)std::stoi("99999999999999999999"); }));
  answers.Expect("std::vector::at throws out_of_range", Throws<std::out_of_range>("", [] {
                   std::vector<int> three(3);
                   (void)three.at(7);
                 }));
  answers.Expect("std::string throws length_error", Throws<std::length_error>("", [] {
                   std::string text;
                   text.reserve(text.max_size() + 1);
                 }));
  answers.Expect("operator new throws bad_alloc", Throws<std::bad_alloc>("", [] {
                   volatile std::size_t size = ~std::size_t{0} / 2;
                   char* volatile piece = new char[size];
                   delete[] piece;
                 }));
}

void ExceptionPointers(Answers& answers) {
  std::exception_ptr kept;
  try {
    ThrowOwnError();
  } catch (...) {
    kept = std::current_exception();
  }
  // __cxa_rethrow_primary_exception, which the system's libc++ does not pass on.
  for (int i = 0; i < 2; i++)
    answers.Expect("a kept exception is thrown again", Throws<OwnError>("mine", [&] { std::rethrow_exception(kept); }));
  try {
    std::rethrow_exception(std::make_exception_ptr(7));
  } catch (int number) {
    answers.Expect("an exception is made without a throw", number == 7);
  }
  std::promise<int> promise;
  std::thread thread([&] {
    try {
      ThrowOwnError();
    } catch (...) {
      promise.set_exception(std::current_exception());
    }
  });
  thread.join();
  answers.Expect("an exception goes from one thread to another", Throws<OwnError>("mine", [&] { (void)promise.get_future().get(); }));
  bool nested = false;
  try {
    try {
      ThrowOwnError();
    } catch (...) {
      std::throw_with_nested(std::logic_error("outer"));
    }
  } catch (const std::logic_error& outer) {
    nested = Throws<OwnError>("mine", [&] { std::rethrow_if_nested(outer); });
  }
  answers.Expect("an exception carries another one", nested);
  answers.Expect("none is on its way afterwards", std::uncaught_exceptions() == 0 && !std::current_exception());
}

void Types(Answers& answers) {
  Whole whole;
  Base* base = &whole;
  Other* other = dynamic_cast<Other*>(base);
  answers.Expect("dynamic_cast goes across, over a virtual base", other != nullptr && other->other == 2);
  answers.Expect("dynamic_cast goes down", dynamic_cast<Whole*>(base) == &whole && dynamic_cast<Right*>(other)->right == 4);
  Base plain;
  Base* volatile alone = &plain;
  answers.Expect("dynamic_cast to what the object is not is null", dynamic_cast<Other*>(alone) == nullptr);
  answers.Expect("dynamic_cast of a reference throws bad_cast", Throws<std::bad_cast>("", [&] { (void)dynamic_cast<Other&>(*alone); }));
  answers.Expect("typeid says what the object is", typeid(*base) == typeid(Whole) && typeid(*base) != typeid(Base));
  int status = 1;
  char* name = abi::__cxa_demangle("St9exception", nullptr, nullptr, &status);
  answers.Expect("a name is made readable", status == 0 && name != nullptr && std::strcmp(name, "std::exception") == 0);
  std::free(name);
}

int MadeOnce(std::atomic<int>* times) {
  static const int first = times->fetch_add(1);
  return first;
}

}  // namespace

int CxxRuntime() {
  Answers answers;
  Exceptions(answers);
  ExceptionPointers(answers);
  Types(answers);
  std::atomic<int> times = 0;
  int seen[2] = {-1, -1};
  std::thread first([&] { seen[0] = MadeOnce(&times); }), second([&] { seen[1] = MadeOnce(&times); });
  first.join();
  second.join();
  answers.Expect("a function's static is made once, by whichever thread comes first", seen[0] == 0 && seen[1] == 0 && times == 1);
  std::printf("%d wrong\n", answers.wrong());
  std::fflush(stdout);
  return answers.wrong();
}

void ThrowWhatNobodyCatches() { ThrowOwnError(); }
