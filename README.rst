.. default-role:: code

.. role:: c-code(code)
    :language: C

.. role:: cpp-code(code)
    :language: Cpp

.. include:: <isonum.txt>

Introduction
------------

**Regilite** provides concise, robust abstractions for interacting with memory-mapped hardware registers. It's goals are to:

- Lighten user burden and improve readability with a simple, expressive interface
- Flag most programming errors at compile-time
- Generate assebly at-least as efficient as hand-written C code

Examples
--------
The most common operation for a memory-mapped hardware register is probably read-modify-write. This is expressed idiomatically in C as :c-code:`register = (register & ~mask) | value;` (assuming `mask` and `value` are both appropriately shifted and `register` has been declared :c-code:`volatile`).

Read-modify-write, however, is actually an implementation detail. Usually a user just wants to update one or more fields in a register. In Regilite, this is expressed as :cpp-code:`register.write(field)`. Here, `field` is an object of some `Field`-like type defined in the library, and it carries metadata to perform all bit-shifting and masking behind the scenes.


.. csv-table:: Port Control Register
    :header: "Bits", "Field", "Access"
    :align: center

    31-8, *Reserved*, *n/a*
    7, LowPowerCfg, r/w
    6-5, ClkDivSel, r/w
    4, SampleTimeCfg, r/w
    3-2, Mode, r/w
    1-0, InputClkSel, r/w

*This register definition is based on the `Kinetis KV1x`_ PORT_PCRx register.*

.. _`Kinetis KV1x`: https://www.nxp.com/files-static/32bit/doc/ref_manual/KV11P64M75RM.pdf



Writing to a Register
~~~~~~~~~~~~~~~~~~~~~
.. code-block:: Cpp

    // Writing a single field to the register
    reg.write(SlewRate::Fast);
    // Writing multiple fields to the register
    reg.write(Mux{5}, DriveStrength::Low);

    // Error: Cannot write the same field twice in one expression
    reg.write(SlewRate::Fast, SlewRate::Slow);

Capturing Register State
~~~~~~~~~~~~~~~~~~~~~~~~
.. code-block:: Cpp

    // Saves the state of a register as non-volatile value
    auto snapshot = reg.capture_state();

Sometimes a piece of code will need to refer to the same register state multiple times while assuming it has not changed. `Register::read()` copies the state of the volatile register to a non-volatile object for later processing.


Extracting a Field
~~~~~~~~~~~~~~~~~~
.. code-block:: Cpp

    // Extract field value directly from register
    PullEnable pull_state = reg.extract();

    // Extract field value from saved register state
    PullSelect selector = snapshot.extract();


Testing Field Values
~~~~~~~~~~~~~~~~~~~~
.. code-block:: Cpp

    // Check if single field matches register state
    reg.match(DummyField::Enable);
    snapshot.match(DummyField::Enable);

    // Check if multiple fields match register state
    reg.match_all(DummyField::Enable, SillyField{42});
    snapshot.match_all(DummyField::Enable, SillyField{42});

    // Check if any of the fields match register state
    reg.match_any(DummyField::Enable, SillyField{42});
    reg.match_any(DummyField::Enable, DummyField::Disable); // Always evaluates as true
    snapshot.match_any(DummyField::Enable, SillyField{42});

Passing a single field object to `match_any` or `match_all` is valid and semantically equivalent to calling `match` with that field.

A single call to `Register::match` will result in exactly one read to the memory-mapped hardware.


Zig support
-----------
The ``regilite-zig`` package provides a Zig implementation of the register abstractions.
The repository root is a Zig package and exports a module named ``regilite``;
add the repository as a Zig dependency and import that module in your build with
``b.dependency("regilite_zig", .{}).module("regilite")``. It currently targets
Zig 0.17.1. The library can be tested from its source directory with:

.. code-block:: sh

    cd regilite-zig
    zig build test

This runs runtime tests and compiler-failure tests. ``zig build test-negative`` runs
only the compiler-failure tests; ``zig build test -Doptimize=ReleaseSafe`` also
checks the optimized, safety-enabled configuration.

Declarative Zig Registers
~~~~~~~~~~~~~~~~~~~~~~~~~
Zig register layouts are ``packed struct`` types used as compile-time schemas.
They are not volatile hardware overlays. The register handle stores an ordinary
pointer; its access functions convert the address to a volatile pointer for each
hardware load or store, using the layout's unsigned integer backing type. Layout
fields are ordered from the least-significant bit and must fill the backing
integer. Fields may be ``bool``, signed or unsigned fixed-width integers, or
enums with unsigned backing types:

.. code-block:: zig

    const regilite = @import("regilite");
    const Mode = enum(u2) { off = 0, on = 1, _ };
    const ControlBits = packed struct(u8) {
        enable: bool,
        mode: Mode,
        trim: i3,
        reserved: u1,
        pending: bool,
    };
    const Control = regilite.Register(ControlBits, .{
        .reset = 0,
        .access = .{
            .reserved = regilite.Reserved,
            .pending = regilite.W1C,
        },
    });

    test "configure control" {
        const testing = @import("std").testing;
        var storage: u8 = 0;
        var control = Control.init(&storage);
        _ = control.write(.{ .enable = true, .mode = .on, .trim = -2 });
        const snapshot = control.captureState();
        try testing.expectEqual(@as(i3, -2), snapshot.extract(.trim));
        try testing.expect(snapshot.matchAll(.{ .enable = true, .mode = .on }));
        try testing.expect(snapshot.matchAny(.{ .mode = .on, .pending = true }));
        const trim: i3 = snapshot.extract(.trim);
        const configured = snapshot.matchAll(.{ .mode = .on, .trim = -2 });
        try testing.expectEqual(@as(i3, -2), trim);
        try testing.expect(configured);
    }

The layout's backing integer determines storage and must be ``u8``, ``u16``,
``u32``, or ``u64``. ``bool`` occupies one bit; integers and enums use their
declared bit widths. Signed integers use N-bit two's-complement encoding.
Prefer explicit enum widths such as ``enum(u2)`` so enum member changes cannot
accidentally alter the register layout. Inferred unsigned-backed enums that
fit are accepted; signed-backed enums are rejected. Use non-exhaustive enums
(``_``) when hardware may return unnamed values.

**Fields are contiguous by design.** Zig derives each field's bit position and
width from the packed layout. Layouts must cover the entire backing integer;
represent gaps with unsigned reserved fields. Nested fields, zero-width fields,
and invalid storage types fail compilation. The reset value defaults to zero,
and access defaults to ``regilite.RW``. Set access in the sidecar ``.access``
struct, for example ``.status = regilite.RO`` or
``.reserved = regilite.Reserved``. Reserved membership is explicit and is
never inferred from a field name or reset value.

Partial writes use named fields, and ordinary Zig coercion checks each supplied
value against its layout field type, as shown above.

``extract``, ``matchAll``, and ``matchAny`` accept names from the register
layout. They may select only readable, non-reserved fields; write-only fields
and reserved fields cannot be extracted or matched. Writes reject read-only and
reserved fields. ``matchAll(.{})`` is true and ``matchAny(.{})`` is false. A
named group cannot include alternatives for the same field; combine separate
matches with ``or`` instead.

Named updates are structurally checked, not tied to a register-specific field
wrapper. A compatible update can be reused with another register schema, and an
anonymous ``.{ .mode = .on }`` has no register owner. The receiving operation
checks that its names and value types fit that schema; it cannot protect against
an identically named and typed field in another schema. Registers constructed
with the same layout type and options share register and snapshot types, allowing
functions and snapshots to be reused across different hardware addresses.
Ordinary and partition register flavors remain distinct. Snapshots retain the
raw integer state.

The default register emits one coalesced store: it overwrites when access
policies make that safe, otherwise it performs a read-modify-write. A partition
register preserves the smallest aligned byte/halfword/word access and returns a
receipt with the access width and address. Reserved bits still physically
participate in bus writes and are kept at their reset-safe values by the
library's internal policy handling. Raw reads/writes and manually aliased
addresses remain deliberate low-level escape hatches.

If you manually model a peripheral register as a volatile packed struct,
directly assigning to one of its fields bypasses Regilite's access-policy
handling. Regilite does not use that representation; use its register API for
policy-aware accesses.

This is a breaking Zig API change. Replace descriptor-based declarations,
``RegisterType.Field`` wrappers, and wrapper tuples with packed layouts,
sidecar access metadata, and named partial updates. Regenerate existing Zig
output with the updated regenerator; C++ APIs are unchanged. Identity tags are
no longer required: use ``Register(Layout, options)`` or
``PartitionRegister(Layout, options)``. Within each generated peripheral module,
equivalent registers share layout and enum types through aliases; equivalence
includes field names, bit positions, enum names/values, access policies, storage
width, and reset value, but not descriptions or addresses.

Generated metadata names preserve the register/field spelling and use a lowercase
type initial: ``CV2_l`` (Layout), ``CV2_r`` (Register), ``SC2_f`` (Fields), and
``SC2_f.REFSEL_e`` (Enum). Enum value aliases use names such as
``Mode_e_Busy``. Accessor function names are unchanged.

The regenerator can emit Zig peripherals with ``regilite-regenerator device.svd --language zig``.
The same CLI is available as ``python -m regenerator device.svd --language zig``
when the package is installed or its source directory is on ``PYTHONPATH``.
For the source checkout, run these PowerShell commands from the repository root:

.. code-block:: powershell

    $env:PYTHONPATH = Join-Path $PWD 'regenerator'
    Set-Location .\example
    python -m regenerator .\MKV11Z7.svd --language zig

Output is written to a device-named directory under the current directory.
Generated modules import a Zig module named ``regilite``, which must be supplied by the
consumer's build. Generated register layouts explicitly represent reserved
gaps; register/accessor names and ABI layouts are preserved. Sparse SVD field
masks are rejected rather than silently changed. C++ header generation remains
the default when ``--language`` is omitted.


Rationale
---------
Traditional C-style access and manipulation of hardware registers is manual, tedeous, and error prone. There are well documented patterns to reduce errors and make code more obvious, e.g. `Barr Group`_.

.. _`Barr Group`: https://barrgroup.com/embedded-systems/books/programming-embedded-systems/peripherals-device-drivers

Often silicon vendors will provide a header file which groups registers into a struct and `#define`\ s pointers and constants to ease access.

.. code-block:: C

    typedef struct {
        uint8_t volatile CONFIG;
        /* more registers... */
        } COMM;

    #define COMM0 ((COMM* const)(0x1000))
    #define CONFIG_PARITY_SHIFT    (5)
    #define CONFIG_PARITY_MASK     ((uint8_t)(7u << CONFIG_PARITY_SHIFT))
    #define CONFIG_PARITY(x)       ((uint8_t)((x) << CONFIG_PARITY_SHIFT))
    /* Definitions for each field... */


    A function in the hardware abstraction layer may then contain code which looks like:

.. code-block:: C

        COMM0->CONFIG = (COMM0->CONFIG & ~CONFIG_PARITY_MASK) | CONFIG_PARITY(2u);

This is not the only way to define special function registers in C or C++; the `regbits documentation`_ contains examples of different conventional syntaxes. These techniques. However, these techniques have several drawbacks.

- Fields are associated with registers by naming convention without a programatic way to verify the relation.
- Field values rely on "magic numbers" with little semantic information about the purpose or function
- Handling of different access types (e.g. the problematic write-1-to-clear) is purely manual.

.. _`regbits documentation`: https://github.com/thanks4opensource/regbits#comparison_with_other_approaches


Prior Art
---------
This library is not breaking new ground; others have also used the expressive power of C++ to simplify register access and reduce errors.

- Kvasir_
- regbits_

.. _Kvasir: https://github.com/kvasir-io/Kvasir
.. _regbits: https://github.com/thanks4opensource/regbits

These libraries are interesting and readers should take a look to consider which option is the best fit for their application or usecase.

- Write a single field to a register
- Write multiple fields to a register
- Read a single field from a register
- Read multiple fields from a register

Reduce Errors
~~~~~~~~~~~~~

- Only Predefined ``Field``\ s may be written to a ``Register``
- Overlapping ``Field``\ s can be detected at compile-time
- Fields may be parameterized to only accept enumeration values
- Special fields (e.g. write-1-to-clear) are guarded against unintentional modification


Copyright |copy| 2021 by Daniel Way