// Copyright 2021 Daniel Way
// SPDX-License-Identifier: Apache-2.0

#ifndef REGILITE_PARTITION_REGISTER_HPP
#define REGILITE_PARTITION_REGISTER_HPP

#include "basic_field.hpp"
#include "partition_type.hpp"
#include "default_register.hpp"
#include "traits.hpp"
#include "utility.hpp"


namespace regilite {

namespace detail {
template <typename... MemberFields>
struct PartitionedFields {};
} // namespace detail

template <typename UInt>
class Write
{
    static_assert(traits::is_storage_type<UInt>{},
                  "Write<> type requires an unsigned integral as its "
                  "underlying representation.");

    std::uintptr_t addr_;

  public:
    explicit Write(const UInt* ptr)
        : addr_(reinterpret_cast<std::uintptr_t>(ptr))
    {}

    constexpr auto address() const noexcept { return addr_; }
};


template <typename UInt, UInt reset, typename... MemberFields>
class Register<UInt, reset, detail::PartitionedFields<MemberFields...>>
    : public Register<UInt, reset, MemberFields...>
{
    friend class Register<UInt, reset, MemberFields...>;

  public:
    using storage_type = UInt;

  protected:
    template <typename Field>
    auto write_field(Field f)
    {
        using WriteBlock = detail::Partition<f.mask()>;
        using WriteBlock_t = typename WriteBlock::type;
        static_assert(sizeof(WriteBlock_t) <= sizeof(storage_type),
                      "Partition may not be larger than the register itself.");

        auto* state_segment_ptr =
            reinterpret_cast<WriteBlock_t*>(&this->state_)
            + WriteBlock::offset();
        const WriteBlock_t modified_state =
            (volatile_read(state_segment_ptr)
             & ~static_cast<WriteBlock_t>(
                 f.mask() >> (WriteBlock::offset() * WriteBlock::size())))
            | static_cast<WriteBlock_t>(f.value() >> WriteBlock::offset()
                                                         * WriteBlock::size());
        return volatile_write(state_segment_ptr, modified_state);
    }

    auto volatile_write(storage_type s) noexcept -> void
    {
        *static_cast<volatile storage_type*>(&this->state_) = s;
    }

    template <typename T>
        requires traits::storage_type<T>
    auto volatile_write(T* address, T state) noexcept
        -> Write<T>
    {
        *static_cast<volatile T*>(address) = state;
        return Write<T>{address};
    }

    auto volatile_read() const noexcept -> storage_type
    {
        return *static_cast<const volatile storage_type*>(&this->state_);
    }

    template <typename T>
        requires traits::storage_type<T>
    auto volatile_read(T* address)
        -> T
    {
        return *static_cast<volatile T*>(address);
    }
};

template <typename UInt, UInt reset, typename... MemberFields>
using PartitionRegister =
    Register<UInt, reset, detail::PartitionedFields<MemberFields...>>;

} // namespace regilite

#endif // REGILITE_PARTITION_REGISTER_HPP