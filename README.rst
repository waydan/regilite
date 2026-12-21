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

Regilite is a header-only C++23 library. CMake 3.20 or newer is required.

Consuming Regilite with CMake
~~~~~~~~~~~~~~~~~~~~~~~~~~~~
Install the library from a checkout:

.. code-block:: sh

    cmake -S . -B build -DREGILITE_BUILD_TESTS=OFF -DCMAKE_INSTALL_PREFIX=/path/to/install
    cmake --build build
    cmake --install build

Then link the exported target from another CMake project:

.. code-block:: cmake

    find_package(regilite CONFIG REQUIRED)
    target_link_libraries(my_target PRIVATE regilite::regilite)

The target propagates the C++23 requirement and include path. When using the
source tree directly, `add_subdirectory` also provides `regilite::regilite`.

`regilite::Register` uses the default register-write behavior.
`regilite::PartitionRegister` selects partitioned writes, and
`regilite::DefaultRegister` remains an alias for `Register`.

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

Accessing and Copying Register State
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
.. code-block:: Cpp

    volatile PortControlRegister reg; // Memory-mapped hardware register
    PortControlRegister saved = reg.read(); // Non-volatile copy of hardware state
    reg.write(saved);                       // Write the saved state to hardware
    saved.raw() = 0;                   // Reference to underlying storage
    auto current = reg.raw();          // Volatile read of underlying storage

Declare hardware registers ``volatile`` and use the named ``read()`` and
``write(register)`` operations for whole-register transfers. An ordinary,
non-volatile register object retains a stable copy. ``raw()`` returns a
reference preserving the object's const and volatile qualifiers. For registers
with special write semantics, prefer ``write(field)`` to writing the entire
register.


Extracting a Field
~~~~~~~~~~~~~~~~~~
.. code-block:: Cpp

    // Extract field value directly from register
    PullEnable pull_state = reg.extract_field();

    // Extract field value from a saved copy
    PullSelect selector = saved.extract_field();


Testing Field Values
~~~~~~~~~~~~~~~~~~~~
.. code-block:: Cpp

    // Check if single field matches register state
    reg.match(DummyField::Enable);
    saved.match(DummyField::Enable);

    // Check if multiple fields match register state
    reg.match_all(DummyField::Enable, SillyField{42});
    saved.match_all(DummyField::Enable, SillyField{42});

    // Check if any of the fields match register state
    reg.match_any(DummyField::Enable, SillyField{42});
    reg.match_any(DummyField::Enable, DummyField::Disable); // Always evaluates as true
    saved.match_any(DummyField::Enable, SillyField{42});

Passing a single field object to `match_any` or `match_all` is valid and semantically equivalent to calling `match` with that field.

A single call to `Register::match` will result in exactly one read to the memory-mapped hardware.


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