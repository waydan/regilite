#include <type_traits>
#include <utility>

#include "CppUTest/TestHarness.h"
#include "test_registers.hpp"

static_assert(std::is_same_v<decltype(std::declval<TestReg&>().raw()),
                             TestReg::storage_type&>);
static_assert(std::is_same_v<decltype(std::declval<const TestReg&>().raw()),
                             const TestReg::storage_type&>);
static_assert(std::is_same_v<decltype(std::declval<volatile TestReg&>().raw()),
                             volatile TestReg::storage_type&>);
static_assert(std::is_same_v<
              decltype(std::declval<const volatile TestReg&>().raw()),
              const volatile TestReg::storage_type&>);
static_assert(std::is_assignable_v<TestReg&, const TestReg&>);
static_assert(!std::is_assignable_v<TestReg&, const volatile TestReg&>);
static_assert(!std::is_assignable_v<volatile TestReg&, const TestReg&>);
static_assert(!std::is_assignable_v<volatile TestReg&,
                                    const volatile TestReg&>);
static_assert(!std::is_assignable_v<TestReg&, PartableReg&>);
static_assert(!std::is_assignable_v<TestReg&, TestReg::storage_type>);
static_assert(std::is_same_v<
              decltype(std::declval<volatile TestReg&>().read()), TestReg>);
static_assert(std::is_same_v<
              decltype(std::declval<const volatile TestReg&>().read()),
              TestReg>);
static_assert(std::is_same_v<
              decltype(std::declval<volatile TestReg&>().write(
                  std::declval<const TestReg&>())),
              void>);
static_assert(std::is_assignable_v<PartableReg&, const PartableReg&>);
static_assert(
    !std::is_assignable_v<PartableReg&, const volatile PartableReg&>);
static_assert(!std::is_assignable_v<volatile PartableReg&, const PartableReg&>);
static_assert(!std::is_assignable_v<volatile PartableReg&,
                                    const volatile PartableReg&>);
static_assert(std::is_same_v<
              decltype(std::declval<volatile PartableReg&>().read()),
              PartableReg>);
static_assert(std::is_same_v<
              decltype(std::declval<volatile PartableReg&>().write(
                  std::declval<const PartableReg&>())),
              void>);
static_assert(!std::is_assignable_v<PartableReg&, TestReg&>);
static_assert(sizeof(TestReg) == sizeof(TestReg::storage_type));
static_assert(sizeof(PartableReg) == sizeof(PartableReg::storage_type));

constexpr auto constexpr_register_field_operations() -> bool
{
    TestReg reg{};
    reg.raw() = 0u;
    reg.write(F1{2}, F0{1});
    return reg.match(F1{2}) && reg.match_all(F1{2}, F0{1})
           && reg.match_any(F1{1}, F0{1});
}

static_assert(constexpr_register_field_operations());

TEST_GROUP(RegisterCopies){};

TEST(RegisterCopies, CopiedBeforeWriteIsNotUpdated)
{
    volatile TestReg hardware{};
    TestReg saved{};
    hardware.raw() = 0u;
    saved = hardware.read();
    hardware.write(F1{3});
    CHECK(saved.raw() != hardware.raw());
    CHECK(saved.match(F1{0}));
    CHECK(hardware.match(F1{3}));
    CHECK(hardware.match_any(F1{1}, F1{3}));
    CHECK(hardware.match_any(F1{3}));
}

TEST(RegisterCopies, CopiedAfterWriteIsUpdated)
{
    volatile TestReg hardware{};
    TestReg saved{};
    hardware.raw() = 0u;
    hardware.write(F1{3});
    saved = hardware.read();
    LONGS_EQUAL(hardware.raw(), saved.raw());
    CHECK(saved.match(F1{3}));
    const volatile TestReg& read_only_hardware = hardware;
    const F1 field = read_only_hardware.extract_field();
    CHECK(field == F1{3});
    CHECK(read_only_hardware.match_all(F1{3}));
}

TEST(RegisterCopies, CopyInitializedFromVolatileRegister)
{
    volatile TestReg hardware{};
    hardware.raw() = 0u;
    hardware.write(F1{2});
    TestReg saved = hardware.read();
    CHECK(saved.match(F1{2}));

    volatile PartableReg partitioned_hardware{};
    partitioned_hardware.raw() = 0u;
    partitioned_hardware.write(F1{3});
    PartableReg partitioned_saved = partitioned_hardware.read();
    CHECK(partitioned_saved.match(F1{3}));
}

TEST(RegisterCopies, AssignmentIntoVolatileObject)
{
    TestReg source{};
    source.raw() = 0u;
    source.write(F1{2});
    volatile TestReg hardware{};
    hardware.write(source);
    CHECK(hardware.match_all(F1{2}, F0{0}));

    volatile TestReg other{};
    other.write(hardware.read());
    LONGS_EQUAL(source.raw(), other.raw());

    TestReg saved{};
    saved = source;
    LONGS_EQUAL(source.raw(), saved.raw());
}

TEST(RegisterCopies, PartitionedRegisterCopies)
{
    volatile PartableReg hardware{};
    PartableReg saved{};
    hardware.raw() = 0u;
    hardware.write(F1{2});
    saved = hardware.read();
    CHECK(saved.match(F1{2}));
    hardware.write(saved);
    LONGS_EQUAL(saved.raw(), hardware.raw());
}
