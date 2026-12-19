"""
Copyright 2021 Daniel Way
SPDX-License-Identifier: Apache-2.0
"""
import typing
from dataclasses import dataclass

from regenerator.model import types


@dataclass
class DataMember:
    type: typing.Union[types.Register, types.Struct, types.Union]
    name: str
    offset: int

    def sizeof(self):
        return self.type.sizeof()

    def alignof(self):
        return self.type.alignof()

    def rename(self, func):
        self.name = func(self.name)
        return self


@dataclass
class MemberArray:
    member: DataMember
    index: "list[str]"
    increment: int

    def __post_init__(self):
        if not self.index:
            raise ValueError("Array must include at least one element")
        if self.increment < self.member.sizeof():
            raise ValueError("Array increment may not be smaller than its element")

    def sizeof(self):
        return self.increment * (len(self.index) - 1) + self.member.sizeof()

    def is_similar_to(self, other):
        return (
            isinstance(other, MemberArray)
            and self.index == other.index
            and self.increment == other.increment
        )

    def __getattr__(self, __name: str):
        return getattr(self.member, __name)

    def __setattr__(self, __name: str, __value):
        # allow write access to DataMember 'name' and 'offset' attributes
        if __name in ["name", "offset"]:
            setattr(self.member, __name, __value)
        else:
            self.__dict__[__name] = __value
