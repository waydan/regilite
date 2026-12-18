# Zig Port Handoff

## Status

The Zig register API and generator now use packed register schemas with named
partial operations. The C++ API and rendering are unchanged.

## Public API

- `Register(Layout, options)` and
  `PartitionRegister(Layout, options)` derive field positions and
  widths from a packed struct backed by `u8`, `u16`, `u32`, or `u64`.
- Layouts are compile-time schemas, not volatile hardware overlays. Register
  handles keep ordinary pointers; each MMIO access converts the address to a
  volatile integer pointer for its load or store.
- Named partial writes and named `extract`, `matchAll`, and `matchAny` calls
  replace field wrappers and constructor/tuple operations. Values use ordinary
  Zig coercion to the schema field type.
- Access defaults to `RW`; the `RO`, `WO`, `W1C`, and `Reserved` policies carry
  explicit caller capabilities separately from the internal read/write
  preservation rules. Read-only and reserved fields cannot be written; write-
  only and reserved fields cannot be extracted or matched.
- Named updates are structural, so compatible values can be reused across
  register schemas. Identical layout types and options share register and
  snapshot types; differing layouts, options, and ordinary/partition flavors
  remain distinct. Snapshots keep a zero-sized owner-type marker.
- Default writes retain the overwrite/read-modify-write decision. Partition
  writes retain the smallest aligned access and address/width receipt.

## Generator and Examples

- The Zig renderer interns equivalent register schemas within each module and
  preserves path-specific layout, enum namespace, and register names as aliases.
  Equivalence includes storage width, named fields/offsets, enum names/values,
  access policies, and reset value, but not model identity or descriptions.
  Metadata names preserve register/field spelling with lowercase suffixes:
  `_l` (Layout), `_r` (Register), `_f` (Fields), and `_e` (Enum).
  Accessor function names remain unchanged.
  It sorts fields by bit
  offset, fills internal/trailing gaps with explicitly reserved fields, and
  rejects sparse, overlapping, and out-of-range model fields.
- Zig CLI output uses LF line endings so generated modules pass `zig fmt
  --check` on Windows without changing the existing C++ output behavior.
- The package supports `python -m regenerator` as well as the installed CLI.
- SVD enum values with duplicate numeric tags are represented by typed aliases
  to the canonical enum tag, preserving the names and values while keeping the
  generated Zig enum valid.
- The tagged `example/MKV11Z7.svd` was regenerated into 32 Zig modules. The
  source SVD was preserved. The parser now preserves anonymous composite members
  when joining interleaved register arrays, fixing the `MTBDWT` parsing failure.
  Peripheral parsing errors also report their exception details.
- All 32 generated modules compiled with their register and layout declarations
  forced through type analysis. ADC SC1A/SC1B share layout, enum, register, and
  snapshot types while retaining distinct addresses. Typed function/snapshot
  reuse and FTM SC/CRC DATA named updates passed local-memory operation tests.

## Validation

- Zig 0.17.1 formatting checks passed for the library/build/fixtures and all 32
  generated peripheral modules.
- `zig build test -j2` and
  `zig build test -Doptimize=ReleaseSafe -j2` passed: 8 runtime tests and 48
  compiler-failure cases in each configuration.
- Python suite passed: 93 tests with `REGILITE_ZIG` set to Zig 0.17.1.
- Compiler-backed code-generation coverage checks volatile load/store counts
  for overwrite, read-modify-write, partition writes, and live matching against
  equivalent mask-based operations using the same target and optimization.
- The exact Zig example in `README.rst` compiled and passed.
- C++ tests were not run; no C++ source or rendering changes were made.

## Migration Files

- Updated: `README.rst`, `HANDOFF.md`, `regilite-zig/src/regilite.zig`,
  `regilite-zig/build.zig`, `regenerator/regenerator/main.py`,
  `regenerator/tests/test_generator_cli.py`,
  `regilite-zig/tests/compile_fail/foreign_field.zig`,
  `regenerator/regenerator/generator/zigstruct.py`, and
  `regenerator/tests/generator/test_generate_zig_peripheral.py`.
- Replaced `regilite-zig/tests/compile_fail/invalid_declaration.zig` with
  `regilite-zig/tests/compile_fail/invalid_operations.zig`.

The Zig compiler used for validation is
`C:\Users\w6733\Documents\zig-x86_64-windows-0.17.1\zig.exe`.
