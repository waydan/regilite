// Copyright 2021 Daniel Way
// SPDX-License-Identifier: Apache-2.0

#ifndef REGILITE_BASIC_REGISTER_HPP
#define REGILITE_BASIC_REGISTER_HPP

#include <type_traits>

#include "basic_field.hpp"
#include "bitmask.hpp"
#include "field_traits.hpp"
#include "traits.hpp"

namespace regilite {

struct Overwrite {};

struct ReadModifyWrite {};

template <typename UInt, UInt reset, typename... MemberFields>
struct Register
{
  protected:
    template <typename... Fields>
    static constexpr bool is_member_field =
        (traits::pack_element<Fields, MemberFields...> && ...);

    using FieldSet = detail::FieldGroup<MemberFields...>;

  public:
    using storage_type = UInt;
    static_assert(traits::is_storage_type<storage_type>{},
                  "Register<> type requires an unsigned integral as its "
                  "underlying representation.");

    static constexpr auto can_safely_overwrite(mask_t mask) noexcept -> bool
    {
        return static_cast<storage_type>(detail::fold_masks(
                   mask, FieldSet::Reserved::mask(),
                   detail::mask_if<MemberFields,
                                   MemberFields::access::safe_write
                                       != detail::BitState::Volatile>{}...))
               == static_cast<storage_type>(~storage_type{0u});
    }

    class FieldExtractor
    {
        storage_type state_;

        FieldExtractor(FieldExtractor&&) = default;
        friend struct Register;

      public:
        constexpr FieldExtractor(storage_type s) noexcept : state_{s} {}
        FieldExtractor(const FieldExtractor&) = delete;
        FieldExtractor& operator=(const FieldExtractor&) = delete;
        FieldExtractor& operator=(FieldExtractor&&) = delete;
        ~FieldExtractor() = default;

        template <typename Field>
            requires(is_member_field<Field>)
        constexpr operator Field() const noexcept
        {
            return Field{static_cast<typename Field::value_type>(
                (state_ & Field::mask()) >> Field::offset())};
        }
    };

    constexpr auto raw(this auto& self) noexcept -> decltype(auto)
    {
        return (self.state_);
    }

    template <typename Self, typename Other>
        requires(!std::is_same_v<std::remove_cv_t<Self>,
                                 std::remove_cvref_t<Other>>)
    auto operator=(this Self&, Other&&) = delete;

    template <typename Self>
        requires(std::is_volatile_v<Self>)
    auto read(this const Self& self) noexcept -> std::remove_cv_t<Self>
    {
        std::remove_cv_t<Self> value{};
        value.raw() = self.raw();
        return value;
    }

    template <typename Self>
        requires(std::is_volatile_v<Self>)
    auto write(this Self& self, const std::remove_cv_t<Self>& value) noexcept
        -> void
    {
        self.raw() = value.raw();
    }

    template <typename Self, typename Field, typename... Fields>
        requires(is_member_field<Field, Fields...>
                 && !detail::fields_overlap<Field, Fields...>{})
    constexpr auto write(this Self& self, Field f, Fields... fs) noexcept
    {
        const auto fields = detail::fold_fields(f, fs...);
        return self.write_field(fields);
    }

    template <typename Self>
    constexpr auto extract_field(this const Self& self) noexcept
    {
        return FieldExtractor{self.raw()};
    }

    template <typename Self, typename Field>
        requires(is_member_field<Field>)
    constexpr auto match(this const Self& self, Field f) noexcept -> bool
    {
        return f == Field{self.extract_field()};
    }

    template <typename Self, typename Field, typename... Fields>
        requires(is_member_field<Field, Fields...>
                 && !detail::fields_overlap<Field, Fields...>{})
    constexpr auto match_all(this const Self& self, Field f,
                             Fields... fs) noexcept -> bool
    {
        const auto fields = detail::fold_fields(f, fs...);
        return static_cast<storage_type>(fields.value())
               == (self.raw() & static_cast<storage_type>(fields.mask()));
    }

    template <typename Self, typename Field, typename... Fields>
        requires(is_member_field<Field, Fields...>)
    constexpr auto match_any(this const Self& self, Field f,
                             Fields... fs) noexcept -> bool
    {
        const storage_type state = self.raw();
        const auto matches = [state](auto field) {
            return static_cast<storage_type>(field.value())
                   == ((state & static_cast<storage_type>(field.mask()))
                       >> field.offset());
        };
        return matches(f) or (matches(fs) or ...);
    }

  protected:
    storage_type state_;

  private:
    template <typename Field>
    constexpr auto select_write(this auto& self, Field field,
                                std::false_type) noexcept
    {
        const auto composite_field =
            detail::fold_exclusive(field, typename FieldSet::SafeWriteZero{0});
        self.raw() =
            (self.raw()
             & static_cast<storage_type>(~composite_field.mask()
                                         | FieldSet::AlwaysReadsZero::mask()
                                         | (FieldSet::AlwaysReadsReset::mask()
                                            & ~static_cast<mask_t>(reset))))
            | composite_field.value();
        return ReadModifyWrite{};
    }

    template <typename Field>
    constexpr auto select_write(this auto& self, Field field,
                                std::true_type) noexcept
    {
        const auto overwrite_field = detail::fold_exclusive(
            field, typename FieldSet::SafeWriteReset{
                       reset & FieldSet::SafeWriteReset::mask()});
        self.raw() = static_cast<storage_type>(overwrite_field.value()
                                               << field.offset());
        return Overwrite{};
    }

  protected:
    template <typename Field>
    constexpr auto write_field(this auto& self, Field field) noexcept
    {
        return self.select_write(
            field,
            std::integral_constant<bool, can_safely_overwrite(field.mask())>{});
    }
};

template <typename UInt, UInt reset, typename... MemberFields>
using DefaultRegister = Register<UInt, reset, MemberFields...>;

} // namespace regilite

#endif // REGILITE_BASIC_REGISTER_HPP
