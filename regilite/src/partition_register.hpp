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
    explicit Write(const volatile UInt* ptr)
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
    using Base = Register<UInt, reset, MemberFields...>;
    using Base::operator=;

  protected:
    template <typename Field>
    auto write_field(this auto& self, Field f)
    {
        using WriteBlock = detail::Partition<f.mask()>;
        using WriteBlock_t = typename WriteBlock::type;
        static_assert(sizeof(WriteBlock_t) <= sizeof(storage_type),
                      "Partition may not be larger than the register itself.");

        using Segment = std::conditional_t<
            std::is_volatile_v<std::remove_reference_t<decltype(self)>>,
            volatile WriteBlock_t, WriteBlock_t>;
        auto* state_segment_ptr =
            reinterpret_cast<Segment*>(&self.raw())
            + WriteBlock::offset();
        const WriteBlock_t modified_state =
            (*state_segment_ptr
             & ~static_cast<WriteBlock_t>(
                 f.mask() >> (WriteBlock::offset() * WriteBlock::size())))
            | static_cast<WriteBlock_t>(f.value() >> WriteBlock::offset()
                                                         * WriteBlock::size());
        *state_segment_ptr = modified_state;
        return Write<WriteBlock_t>{state_segment_ptr};
    }
};

template <typename UInt, UInt reset, typename... MemberFields>
using PartitionRegister =
    Register<UInt, reset, detail::PartitionedFields<MemberFields...>>;

} // namespace regilite

#endif // REGILITE_PARTITION_REGISTER_HPP