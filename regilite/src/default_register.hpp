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

    class Snapshot
    {
        storage_type state_;

        class FieldExtractor
        {
            storage_type state_;

            FieldExtractor(FieldExtractor&&) = default;
            friend class Snapshot;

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

        template <mask_t mask>
        auto match(detail::BasicField<mask> f) const noexcept -> bool
        {
            return static_cast<storage_type>(f.value())
                   == (state_ & static_cast<storage_type>(mask));
        }

      public:
        explicit constexpr Snapshot(storage_type s) : state_{s} {}

        constexpr auto raw() const noexcept -> storage_type { return state_; }

        constexpr auto extract_field() const noexcept
        {
            return FieldExtractor{state_};
        }

        template <typename Field>
            requires(is_member_field<Field>)
        auto match(Field f) const noexcept -> bool
        {
            return f == decltype(f){extract_field()};
        }

        template <typename Field, typename... Fields>
            requires(is_member_field<Field, Fields...>
                     && !detail::fields_overlap<Field, Fields...>{})
        auto match_all(Field f, Fields... fs) const noexcept -> bool
        {
            const auto fields = detail::fold_fields(f, fs...);
            return match(fields);
        }

        template <typename Field>
            requires(is_member_field<Field>)
        auto match_any(Field f) const noexcept -> bool
        {
            return match(f);
        }

        template <typename Field, typename... Fields>
            requires(is_member_field<Field, Fields...>)
        auto match_any(Field f, Fields... fs) const noexcept -> bool
        {
            return match(f) or match_any(fs...);
        }
    };

    auto raw_read() const noexcept -> storage_type
    {
        return volatile_read();
    }

    auto raw_write(storage_type state) noexcept -> void
    {
        volatile_write(state);
    }

    template <typename Self, typename Field, typename... Fields>
        requires(is_member_field<Field, Fields...>
                 && !detail::fields_overlap<Field, Fields...>{})
    auto write(this Self& self, Field f, Fields... fs) noexcept
    {
        const auto fields = detail::fold_fields(f, fs...);
        return self.write_field(fields);
    }

    auto capture_state() const noexcept -> Snapshot
    {
        return Snapshot{volatile_read()};
    }

    constexpr auto extract_field() const noexcept
    {
        return capture_state().extract_field();
    }

    template <typename Field>
        requires(is_member_field<Field>)
    auto match(Field f) const noexcept -> bool
    {
        return capture_state().match(f);
    }

    template <typename Field, typename... Fields>
        requires(is_member_field<Field, Fields...>
                 && !detail::fields_overlap<Field, Fields...>{})
    auto match_all(Field f, Fields... fs) const noexcept -> bool
    {
        return capture_state().match_all(f, fs...);
    }

    template <typename Field, typename... Fields>
        requires(is_member_field<Field, Fields...>)
    auto match_any(Field f, Fields... fs) const noexcept -> bool
    {
        return capture_state().match_any(f, fs...);
    }

  protected:
    storage_type state_;

  private:
    template <typename Field>
    auto select_write(Field field, std::false_type) noexcept
    {
        const auto composite_field =
            detail::fold_exclusive(field, typename FieldSet::SafeWriteZero{0});
        volatile_write(
            (volatile_read()
             & static_cast<storage_type>(~composite_field.mask()
                                         | FieldSet::AlwaysReadsZero::mask()
                                         | (FieldSet::AlwaysReadsReset::mask()
                                            & ~static_cast<mask_t>(reset))))
            | composite_field.value());
        return ReadModifyWrite{};
    }

    template <typename Field>
    auto select_write(Field field, std::true_type) noexcept
    {
        const auto overwrite_field = detail::fold_exclusive(
            field, typename FieldSet::SafeWriteReset{
                       reset & FieldSet::SafeWriteReset::mask()});
        volatile_write(static_cast<storage_type>(overwrite_field.value()
                                                 << field.offset()));
        return Overwrite{};
    }

  protected:
    template <typename Field>
    auto write_field(Field field) noexcept
    {
        return select_write(
            field,
            std::integral_constant<bool, can_safely_overwrite(field.mask())>{});
    }

    auto volatile_write(storage_type s) noexcept -> void
    {
        *static_cast<volatile storage_type*>(&state_) = s;
    }

    auto volatile_read() const noexcept -> storage_type
    {
        return *static_cast<const volatile storage_type*>(&state_);
    }
};

template <typename UInt, UInt reset, typename... MemberFields>
using DefaultRegister = Register<UInt, reset, MemberFields...>;

} // namespace regilite

#endif // REGILITE_BASIC_REGISTER_HPP
