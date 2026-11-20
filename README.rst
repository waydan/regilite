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
It currently targets Zig 0.17.1 and can be tested from the package directory with:

.. code-block:: sh

    cd regilite-zig
    zig build test

This runs runtime tests and compiler-failure tests. ``zig build test-negative`` runs
only the compiler-failure tests; ``zig build test -Doptimize=ReleaseSafe`` also
checks the optimized, safety-enabled configuration.

Declarative Zig Registers
~~~~~~~~~~~~~~~~~~~~~~~~~
Field value types are ordinary Zig types, independent of register placement:
``bool``, ``iN``, ``uN``, or enums with unsigned integer backing types. A register
assigns each named field an offset and optional access policy:

.. code-block:: zig

    const regilite = @import("regilite");
    const Mode = enum(u2) { off = 0, on = 1, _ };
    const Trim = i3;
    const ControlIdentity = struct {};
    const Control = regilite.Register(ControlIdentity, u8, .{
        .reset = 0,
        .fields = .{
            .enable = .{ .value_type = bool, .offset = 0 },
            .mode = .{ .value_type = Mode, .offset = 1 },
            .trim = .{ .value_type = Trim, .offset = 3 },
            .pending = .{
                .value_type = bool,
                .offset = 7,
                .access = regilite.W1C,
            },
        },
    });

    const Enable = Control.Field(.enable);
    const ModeField = Control.Field(.mode);
    const TrimField = Control.Field(.trim);
    test "configure control" {
        const testing = @import("std").testing;
        var storage: u8 = 0;
        var control = Control.init(&storage);
        _ = control.write(.{
            Enable.init(true),
            ModeField.init(.on),
            TrimField.init(-2),
        });
        const snapshot = control.captureState();
        try testing.expectEqual(@as(i3, -2), snapshot.extract(TrimField));
        try testing.expect(snapshot.match(Enable.init(true)));
        try testing.expect(snapshot.matchAll(.{Enable.init(true), ModeField.init(.on)}));
    }

The reset value defaults to zero; field access defaults to ``regilite.RW``.
Register storage must be ``u8``, ``u16``, ``u32``, or ``u64``. ``bool`` occupies
one bit, integers occupy their declared bit width, and enums occupy their
backing integer width. Signed integers use N-bit two's-complement encoding.
Prefer explicit enum widths such as ``enum(u2)`` so changes to enum members
cannot accidentally change the register layout. Inferred unsigned-backed enums
that fit are also accepted; signed-backed enums are rejected. Use non-exhaustive
enums (``_``) when hardware may return unnamed backing values.

**Fields are contiguous by design.** Masks are derived internally from width and
offset; there is no mask override or sparse-field representation. Zero-width,
overlapping, and out-of-storage fields fail compilation. Zig generation rejects
sparse SVD field masks explicitly rather than silently changing their layout.
This restriction does not affect sparse register arrays or C++ generation.

``Control.Field(.name)`` returns a register-bound wrapper with the declared value
type, offset, derived mask, and access policy. Reuse plain value types freely,
but use distinct identity types for distinct logical register types: even with
identical layouts, their wrappers and snapshots are incompatible. Writes,
extraction, and matching reject foreign fields at compile time. Multiple
instances of the same register type intentionally share field types. Raw
read/write operations and manually aliased pointers remain low-level escape
hatches; type isolation does not prevent pointers from addressing the same
hardware.

``PartitionRegister(Identity, UInt, options)`` uses the same declaration syntax,
but keeps the existing smallest-aligned-access write behavior and returns a
receipt describing the access width and address. Its field wrappers and snapshots
are distinct from ordinary registers, even with the same identity and schema.

This is a breaking Zig API change: replace standalone ``Field`` /
``FieldWithAccess`` mask factories and field-type tuples with plain value types
and named register descriptors. Obtain wrappers through ``RegisterType.Field``.
For example, an old ``Field(u8, 0x06)`` becomes a ``u2`` value type at offset 1.
Existing tuples of wrapper values passed to ``write``, ``matchAll``, and
``matchAny`` remain supported. Regenerate existing Zig output with the updated
regenerator; C++ APIs are unchanged.

The regenerator can emit Zig peripherals with ``regilite-regenerator device.svd --language zig``.
Generated modules import a Zig module named ``regilite``, which must be supplied by the
consumer's build. Generated field namespaces remain available as aliases to
register-bound wrappers, and accessor names and ABI layouts are preserved.
C++ header generation remains the default when ``--language`` is omitted.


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