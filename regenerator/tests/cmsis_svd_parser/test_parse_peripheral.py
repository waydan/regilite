"""
Copyright 2021 Daniel Way
SPDX-License-Identifier: Apache-2.0
"""

import unittest
from xml.etree import ElementTree

from regenerator.model import members, types
from regenerator.parser import cmsissvd


class TestPeripheralParser(unittest.TestCase):
    def test_interleaved_arrays_and_individual_registers(self):
        peripheral_xml = ElementTree.fromstring(
            "<peripheral><name>MTBDWT</name><registers>"
            + "".join(
                f"<register><name>{name}</name><size>32</size>"
                f"<resetValue>0</resetValue><addressOffset>{offset}</addressOffset>"
                + (
                    "<dim>2</dim><dimIndex>0,1</dimIndex><dimIncrement>16</dimIncrement>"
                    if "%s" in name
                    else ""
                )
                + "</register>"
                for name, offset in [
                    ("COMP%s", 0x20),
                    ("MASK%s", 0x24),
                    ("FCT0", 0x28),
                    ("FCT1", 0x38),
                ]
            )
            + "</registers></peripheral>"
        )
        peripheral = cmsissvd.get_peripherals(peripheral_xml)

        def register_offsets(model, base=0):
            for member in model.members:
                if isinstance(member, members.MemberArray):
                    for index in range(len(member.index)):
                        yield from member_offsets(
                            member.member, base + index * member.increment
                        )
                else:
                    yield from member_offsets(member, base)

        def member_offsets(member, base):
            offset = base + member.offset
            if isinstance(member.type, types.Register):
                yield member.type.name, offset
            else:
                yield from register_offsets(member.type, offset)

        self.assertEqual(
            sorted(register_offsets(peripheral.structure)),
            [
                ("COMPx", 0x20),
                ("COMPx", 0x30),
                ("FCT0", 0x28),
                ("FCT1", 0x38),
                ("MASKx", 0x24),
                ("MASKx", 0x34),
            ],
        )

    def test_read_peripheral_from_svd(self):
        peripheral_xml = ElementTree.fromstring(
            """ <peripheral>"""
            """     <name>peripheral_name</name>"""
            """ </peripheral>"""
        )
        peripheral = cmsissvd.get_peripherals(peripheral_xml)
        self.assertEqual(
            peripheral,
            types.Peripheral(
                name="peripheral_name", structure=types.Struct(name="peripheral_name_t")
            ),
        )

    def test_read_peripheral_with_single_register(self):
        peripheral_xml = ElementTree.fromstring(
            """ <peripheral>"""
            """     <name>peripheral_name</name>"""
            """     <registers>"""
            """         <register>"""
            """             <name>a_reg</name>"""
            """             <size>8</size>"""
            """             <resetValue>0</resetValue>"""
            """             <addressOffset>0x0</addressOffset>"""
            """         </register>"""
            """     </registers>"""
            """ </peripheral>"""
        )
        peripheral = cmsissvd.get_peripherals(peripheral_xml)
        self.assertEqual(
            peripheral,
            types.Peripheral(
                name="peripheral_name",
                structure=types.Struct(
                    name="peripheral_name_t",
                    members=[
                        members.DataMember(
                            type=types.Register(name="a_reg", size=8, reset_value=0),
                            name="a_reg",
                            offset=0,
                        )
                    ],
                ),
            ),
        )

    def test_read_peripheral_with_multiple_registers(self):
        peripheral_xml = ElementTree.fromstring(
            """ <peripheral>"""
            """     <name>peripheral_name</name>"""
            """     <registers>"""
            """         <register>"""
            """             <name>a_reg</name>"""
            """             <size>8</size>"""
            """             <resetValue>0</resetValue>"""
            """             <addressOffset>0x0</addressOffset>"""
            """         </register>"""
            """         <register>"""
            """             <name>b_reg</name>"""
            """             <size>8</size>"""
            """             <resetValue>0</resetValue>"""
            """             <addressOffset>0x1</addressOffset>"""
            """         </register>"""
            """     </registers>"""
            """ </peripheral>"""
        )
        peripheral = cmsissvd.get_peripherals(peripheral_xml)
        self.assertEqual(
            peripheral,
            types.Peripheral(
                name="peripheral_name",
                structure=types.Struct(
                    name="peripheral_name_t",
                    members=[
                        members.DataMember(
                            type=types.Register(name="a_reg", size=8, reset_value=0),
                            name="a_reg",
                            offset=0,
                        ),
                        members.DataMember(
                            type=types.Register(name="b_reg", size=8, reset_value=0),
                            name="b_reg",
                            offset=1,
                        ),
                    ],
                ),
            ),
        )

    def test_read_peripheral_group_from_svd(self):
        peripheral_xml = ElementTree.fromstring(
            """ <device>"""
            """ <peripherals>"""
            """     <peripheral>"""
            """         <name>peripheral123</name>"""
            """         <groupName>peripheral_group</groupName>"""
            """         <baseAddress>0xC0FFEE</baseAddress>"""
            """     </peripheral>"""
            """ </peripherals>"""
            """ </device>"""
        )
        peripheral = cmsissvd.get_all_peripherals(peripheral_xml)
        self.assertEqual(
            peripheral[0],
            types.Peripheral(
                name="peripheral_group",
                structure=types.Struct(name="peripheral_group_t"),
                instances={"peripheral123": 0xC0FFEE},
            ),
        )

    def test_read_all_instances_in_peripheral_group_from_svd(self):
        device_xml = ElementTree.fromstring(
            """ <device>"""
            """ <peripherals>"""
            """     <peripheral>"""
            """         <name>peripheral123</name>"""
            """         <groupName>peripheral_group</groupName>"""
            """         <baseAddress>0x1000</baseAddress>"""
            """     </peripheral>"""
            """     <peripheral>"""
            """         <name>peripheral456</name>"""
            """         <groupName>peripheral_group</groupName>"""
            """         <baseAddress>0x2000</baseAddress>"""
            """     </peripheral>"""
            """ </peripherals>"""
            """ </device>"""
        )

        peripherals = cmsissvd.get_all_peripherals(device_xml)

        self.assertEqual(len(peripherals), 1)
        self.assertEqual(
            peripherals[0].instances,
            {"peripheral123": 0x1000, "peripheral456": 0x2000},
        )


if __name__ == "__main__":
    unittest.main()
