//! The C++ ABI library of a program for a Mac: exceptions, `dynamic_cast`,
//! type information and the guards of a function's statics, which every C++
//! library stands on.
//!
//! Chromium takes it from the system there since V8 16.0
//! (buildtools/third_party/libc++/BUILD.gn; its own target asserts !is_apple),
//! so an archive of V8 for a Mac has a C++ library and none of this inside
//! (docs/building-v8.md, "Chromium's Hardened libc++"), and a program linked
//! with it as it says would load /usr/lib/libc++.1.dylib. A release of Crane
//! has every library inside that is not the system's C library
//! (tools/release/linkage.zig). So Crane compiles one: LLVM's libc++abi, from
//! the sources that the Zig toolchain brings, as Zig itself compiles them for a
//! program with its own C++ library (its src/libs/libcxx.zig,
//! `buildLibCxxAbi`). V8 and its archives are not touched. On Linux V8's
//! archive has Chromium's copy of the same library.
//!
//! What passes between this library and Chromium's libc++ is the Itanium C++
//! ABI alone: the __cxa functions, the exception classes, the type information,
//! none of them in a C++ library's versioned namespace. The sources need a C++
//! library's headers to be compiled, and get the ones of Zig's libc++ that they
//! belong to (std::__1). What they use of them stays in these objects, hidden,
//! beside Chromium's std::__Cr.
//!
//! tests/v8/cxx_runtime_test.zig runs a program that throws and casts across
//! the two.

const std = @import("std");

/// The name by which an archive's list of system libraries asks for the ABI
/// library (scripts/build-v8.sh, "THE C++ RUNTIME ON A MAC").
pub const asked_for_as = "c++.1";

/// libc++abi's sources, but for `operator new` and `delete`
/// (stdlib_new_delete.cpp), which Chromium's libc++ has, and what is for
/// programs without exceptions (cxa_noexception.cpp) or for a C library without
/// __cxa_thread_atexit (cxa_thread_atexit.cpp).
const sources = [_][]const u8{
    "abort_message.cpp",
    "cxa_aux_runtime.cpp",
    "cxa_default_handlers.cpp",
    "cxa_demangle.cpp",
    "cxa_exception.cpp",
    "cxa_exception_storage.cpp",
    "cxa_guard.cpp",
    "cxa_handlers.cpp",
    "cxa_personality.cpp",
    "cxa_vector.cpp",
    "cxa_virtual.cpp",
    "fallback_malloc.cpp",
    "private_typeinfo.cpp",
    "stdlib_exception.cpp",
    "stdlib_stdexcept.cpp",
    "stdlib_typeinfo.cpp",
};

/// What Zig gives each of them: libc++'s configuration, which its headers take
/// from the command line (Zig ships no __config_site), and then the library's.
const flags = [_][]const u8{
    "-D_LIBCPP_ABI_VERSION=1",
    "-D_LIBCPP_ABI_NAMESPACE=__1",
    "-D_LIBCPP_HAS_THREADS=1",
    "-D_LIBCPP_HAS_MONOTONIC_CLOCK",
    "-D_LIBCPP_HAS_TERMINAL",
    "-D_LIBCPP_HAS_MUSL_LIBC=0",
    "-D_LIBCXXABI_DISABLE_VISIBILITY_ANNOTATIONS",
    "-D_LIBCPP_DISABLE_VISIBILITY_ANNOTATIONS",
    "-D_LIBCPP_HAS_VENDOR_AVAILABILITY_ANNOTATIONS=0",
    "-D_LIBCPP_HAS_FILESYSTEM=1",
    "-D_LIBCPP_HAS_RANDOM_DEVICE",
    "-D_LIBCPP_HAS_LOCALIZATION",
    "-D_LIBCPP_HAS_UNICODE",
    "-D_LIBCPP_HAS_WIDE_CHARACTERS",
    "-D_LIBCPP_HAS_NO_STD_MODULES",
    "-D_LIBCPP_PSTL_BACKEND_SERIAL",
    "-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_FAST",
    "-D_LIBCPP_ASSERTION_SEMANTIC_DEFAULT=_LIBCPP_ASSERTION_SEMANTIC_ENFORCE",
    "-w",
    "-DNDEBUG",
    "-D_LIBCPP_BUILDING_LIBRARY",
    "-D_LIBCXXABI_BUILDING_LIBRARY",
    "-fvisibility=hidden",
    "-fvisibility-inlines-hidden",
    "-nostdinc++",
    "-fstrict-aliasing",
    "-std=c++23",
};

/// The library for `target`, as a static archive. It is one compile for every
/// program of the target, whatever its mode: optimized with the headers' cheap
/// checks on, as Zig compiles its own for a ReleaseSafe program, and with
/// neither sanitizer, as Chromium's libc++ comes.
pub fn library(b: *std.Build, target: std.Build.ResolvedTarget) std.Build.LazyPath {
    const lib = b.addLibrary(.{
        .name = "cxxabi",
        .linkage = .static,
        .root_module = b.createModule(.{
            .target = target,
            .optimize = .ReleaseSafe,
            .link_libc = true,
            .sanitize_c = .off,
            .sanitize_thread = false,
            .stack_check = false,
            .stack_protector = false,
            .unwind_tables = .async,
        }),
    });
    lib.bundle_compiler_rt = false;
    lib.bundle_ubsan_rt = false;
    const module = lib.root_module;
    const toolchain: std.Build.LazyPath = .zig_lib;
    module.addCSourceFiles(.{ .root = toolchain.path(b, "libcxxabi/src"), .files = &sources, .flags = &flags });
    // As -I and in Zig's order: a C++ library's <stddef.h> and the like come
    // before the C library's.
    for ([_][]const u8{ "libcxxabi/include", "libcxx/include", "libcxx/src" }) |directory| module.addIncludePath(toolchain.path(b, directory));
    return lib.getEmittedBin();
}
