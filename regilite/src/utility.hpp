// Copyright 2021 Daniel Way
// SPDX-License-Identifier: Apache-2.0

#ifndef REGILITE_UTILITY_HPP
#define REGILITE_UTILITY_HPP

#include <bit>
#include <concepts>
#include <type_traits>

namespace regilite {
namespace detail {

// Pre: value != 0
template <std::integral Int>
    requires(!std::same_as<Int, bool>)
constexpr auto lsb(Int value) noexcept
{
    return std::countr_zero(static_cast<std::make_unsigned_t<Int>>(value));
}

static_assert(lsb(0x00000001) == 0, "Only lowest bit set");
static_assert(lsb(0xFFFFFFFF) == 0, "All bits set");
static_assert(lsb(0xFFFFFFFE) == 1, "Only lowest bit cleared");
static_assert(lsb(0b00001010) == 1, "Bit gap has not effect");


// Pre: value > 0
template <std::integral Int>
    requires(!std::same_as<Int, bool>)
constexpr auto msb(Int value) noexcept
{
    const auto width =
        std::bit_width(static_cast<std::make_unsigned_t<Int>>(value));
    return static_cast<int>(width) - 1;
}

static_assert(msb(0x00000001) == 0, "Only lowest bit set");
static_assert(msb(0xFFFFFFFF) == 31, "All bits set");
static_assert(msb(0xFFFFFFFE) == 31, "Only lowest bit cleared");
static_assert(msb(0b00001010) == 3, "Bit gap has not effect");


template <std::integral Int>
    requires(!std::same_as<Int, bool>)
constexpr auto min_alignment(Int mask) noexcept -> int
{
    return 1 << (msb((msb(mask) ^ lsb(mask)) / 8) + 1);
}

static_assert(min_alignment(0x01) == 1u, "Single byte");
static_assert(min_alignment(0x0101) == 2u, "Half-word");
static_assert(min_alignment(0x018000) == 4u, "Spanning bit 16:15 gap");


} // namespace detail
} // namespace regilite

#endif // REGILITE_UTILITY_HPP