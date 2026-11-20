# Zig Port Handoff

## Status

The Zig translation and generator backend are implemented. The C++ library and CMake targets have not been changed. Zig and Python validation pass; native C++/CTest validation remains unavailable in the current environment because CMake and a C++ compiler are not installed.

## Implemented

- Added `regilite-zig/`, targeting Zig 0.17.1, with `build.zig`, `build.zig.zon`, and `src/regilite.zig`.
- The Zig library currently provides typed fields, access policies (`RW`, `RO`, `WO`, `W1C`), default-register snapshots/extraction/matching, policy-aware writes, and narrow partition writes that return access width/address metadata.
- Added the Python Zig renderer in `regenerator/regenerator/generator/zigstruct.py`. It emits register field/type declarations, ABI structs/unions with explicit gaps and layout checks, plus grouped peripheral base-address constants and typed volatile pointer accessors.
- Added `--language cpp|zig` to the regenerator. C++ remains the default and continues using its original renderer and `.hpp` extension.
- Fixed grouped peripheral parsing so every SVD instance with a shared `groupName` is retained in `Peripheral.instances`.
- Added Python tests for Zig output and CLI routing, and a compiler-backed generated-module test that runs when `REGILITE_ZIG` is set.
- Added compiler-backed coverage for sparse struct arrays and strided union array views. Union members are size-checked without using `@offsetOf`, which Zig does not support for unions.
- Documented the Zig package and regenerator option; ignored Zig build artifacts.

## Declarative API Migration

- `Register(Identity, UInt, options)` and `PartitionRegister(Identity, UInt, options)` now take named fields with plain `bool`, `iN`, `uN`, or unsigned-backed enum value types and explicit offsets. Masks are derived internally; reset defaults to zero and access to `RW`.
- Signed integers encode/decode their exact-width two's-complement bit patterns. Masks and write arithmetic use register storage widths instead of unconditional `u64` intermediates.
- Fields occupy contiguous bits only. Sparse SVD field masks are rejected explicitly by the Zig generator; sparse register arrays and C++ generation are unaffected.
- Obtain register-bound wrappers through `RegisterType.Field(.name)`. Distinct identities and ordinary/partition flavors produce incompatible fields and snapshots, even with identical schemas; multiple instances of the same register type share field types.
- The standalone mask-based field factories were removed. Generated field namespaces remain aliases to register-bound wrappers; accessor names, enums, and ABI layouts are preserved. Regenerate old Zig output with the updated generator.
- Explicit enum backing widths are recommended. Zig exposes the same metadata for inferred and explicitly written widths, so inferred unsigned-backed enums that fit are accepted; signed-backed enums are rejected.
- Added 113 native compile-failure cases covering all foreign-field operation surfaces, assignments, invalid declarations, and duplicate fields. They run through `zig build test` or separately through `zig build test-negative`.
- Added compiler-backed generator coverage for cross-register rejection, local-memory operations, full-width enums, and 64 one-bit fields.

## Validation Run

- Zig 0.17.1: formatting checks, `zig build test -j2`, and `zig build test -Doptimize=ReleaseSafe -j2` passed from `regilite-zig/`. Both configurations passed 10 runtime tests and 113 compile-failure cases (230 build steps).
- Complete Python suite: `python -m unittest discover -p "test_*.py"` passed (85 tests), with `REGILITE_ZIG` set to the installed Zig 0.17.1 executable. This includes compiler-backed generated-module tests and C++-default CLI routing.
- The exact declarative register example in `README.rst` was compiled and its test passed.
- The grouped-instance parser regression passed as part of the complete Python suite.
- `git check-ignore` confirmed `.zig-cache`, `zig-out`, and Python cache paths are ignored.

## Remaining Work

1. Run the CMake build and C++/CTest suites when CMake, a C++ compiler, and CppUTest are available. No `.svd` fixture is present in the repository for a real-file generation check.

## Migration Files

- Modified: `README.rst`, `regilite-zig/src/regilite.zig`, `regilite-zig/build.zig`, `regilite-zig/build.zig.zon`, `regenerator/regenerator/generator/zigstruct.py`, `regenerator/tests/generator/test_generate_zig_peripheral.py`.
- Added: `regilite-zig/tests/compile_fail/foreign_field.zig`, `regilite-zig/tests/compile_fail/invalid_declaration.zig`.
- This handoff: `HANDOFF.md`.

The requested compiler is available at `C:\Users\w6733\Documents\zig-x86_64-windows-0.17.1\zig.exe`.