"""Render CMSIS-SVD models as Zig register definitions and memory maps."""

import re

from regenerator.model import members, types


ACCESS_TYPES = {
    "RW": "regilite.RW",
    "RO": "regilite.RO",
    "WO": "regilite.WO",
    "W1C": "regilite.W1C",
}

ZIG_KEYWORDS = {
    "addrspace",
    "align",
    "allowzero",
    "and",
    "anyframe",
    "anytype",
    "asm",
    "break",
    "callconv",
    "catch",
    "comptime",
    "const",
    "continue",
    "defer",
    "else",
    "enum",
    "errdefer",
    "error",
    "export",
    "extern",
    "fn",
    "for",
    "if",
    "inline",
    "noalias",
    "nosuspend",
    "noinline",
    "opaque",
    "or",
    "orelse",
    "packed",
    "pub",
    "resume",
    "return",
    "linksection",
    "struct",
    "suspend",
    "switch",
    "test",
    "threadlocal",
    "try",
    "union",
    "unreachable",
    "var",
    "volatile",
    "while",
}


def zig_identifier(name):
    identifier = re.sub(r"[^A-Za-z0-9_]", "_", name)
    if not identifier:
        identifier = "item"
    if identifier[0].isdigit():
        identifier = "item_" + identifier
    if identifier in ZIG_KEYWORDS:
        identifier += "_"
    return identifier


def _type_name(name):
    return "".join(part[:1].upper() + part[1:] for part in zig_identifier(name).split("_"))


def _function_name(name):
    parts = zig_identifier(name).split("_")
    return parts[0].lower() + "".join(part[:1].upper() + part[1:] for part in parts[1:])


def _lines_as_comments(text, indent):
    return "".join(f"{indent}// {line}\n" for line in text.splitlines())


def _register_storage_type(register):
    if register.size not in (8, 16, 32, 64):
        raise ValueError(f"Zig register storage does not support {register.size}-bit registers")
    return f"u{register.size}"


def _model_alignment(model_type):
    if isinstance(model_type, types.Register):
        return model_type.alignof()
    members_list = getattr(model_type, "members", ())
    return max((_model_alignment(member.type) for member in members_list), default=1)


def _member_size(member):
    if isinstance(member, members.MemberArray):
        return member.sizeof()
    return _model_size(member.type)


def _model_size(model_type):
    if isinstance(model_type, types.Register):
        return model_type.sizeof()
    model_members = getattr(model_type, "members", ())
    if not model_members:
        return 0
    extent = max(member.offset + _member_size(member) for member in model_members)
    alignment = _model_alignment(model_type)
    return (extent + alignment - 1) // alignment * alignment


class IdentifierAllocator:
    def __init__(self, reserved=()):
        self.used = set(reserved)

    def allocate(self, source_name):
        base = zig_identifier(source_name)
        candidate = base
        suffix = 2
        while candidate in self.used:
            candidate = f"{base}_{suffix}"
            suffix += 1
        self.used.add(candidate)
        return candidate

    def allocate_type(self, source_name):
        return self.allocate(_type_name(source_name))


class ZigGenerator:
    def __init__(self, peripheral):
        self.peripheral = peripheral
        self.names = IdentifierAllocator({"regilite"})
        self.root_name = self.names.allocate_type(peripheral.name)
        self.layout_names = {}
        self.layout_nodes = []
        self.layout_checks = []
        self.register_declarations = []
        self.register_accessors = []
        self.register_schemas = {}
        self._assign_layout_names(peripheral.structure, peripheral.name)

    def _assign_layout_names(self, model_type, path):
        if not isinstance(model_type, (types.Struct, types.Union)):
            return
        if id(model_type) in self.layout_names:
            return

        if model_type is self.peripheral.structure:
            type_name = self.root_name
        else:
            type_name = self.names.allocate_type(path)
        self.layout_names[id(model_type)] = type_name
        self.layout_nodes.append(model_type)

        for member in model_type.members:
            child_path = member.name.replace("{}", "Array")
            self._assign_layout_names(member.type, f"{path}_{child_path}")

    def _type_expression(self, model_type):
        if isinstance(model_type, types.Register):
            return _register_storage_type(model_type)
        return self.layout_names[id(model_type)]

    def _member_name(self, member, index=None):
        name = member.name
        if isinstance(member, members.MemberArray):
            try:
                name = name.format(index)
            except (IndexError, KeyError, ValueError):
                name = f"{name}_{index}"
        return name

    def _append_gap(self, lines, allocator, gap, indent):
        if gap <= 0:
            return
        name = allocator.allocate(f"_reserved_{len(lines)}")
        lines.append(f"{indent}{name}: [{gap}]u8,")

    def _array_element_expression(self, model_type, stride):
        base_type = self._type_expression(model_type)
        element_size = _model_size(model_type)
        if stride < element_size:
            raise ValueError(f"array stride {stride} is smaller than element size {element_size}")
        if stride == element_size:
            return base_type
        if stride % _model_alignment(model_type) != 0:
            raise ValueError(f"array stride {stride} is not aligned for {base_type}")
        padding = stride - element_size
        return f"extern struct {{ value: {base_type}, _reserved: [{padding}]u8 }}"

    def _struct_fields(self, struct):
        lines = []
        checks = []
        allocator = IdentifierAllocator()
        current_offset = 0

        for member in struct.members:
            if isinstance(member, members.DataMember):
                if member.offset < current_offset:
                    raise ValueError(f"overlapping struct member {member.name}")
                if member.offset % _model_alignment(member.type) != 0:
                    raise ValueError(f"struct member {member.name} has an unaligned offset")
                self._append_gap(lines, allocator, member.offset - current_offset, "    ")
                name = allocator.allocate(member.name)
                lines.append(f"    {name}: {self._type_expression(member.type)},")
                checks.append((name, member.offset))
                current_offset = member.offset + _model_size(member.type)
                continue

            if not isinstance(member, members.MemberArray):
                raise TypeError(f"unrecognized member type: {type(member)}")

            sequential = False
            try:
                sequential = all(int(index) == ordinal for ordinal, index in enumerate(member.index))
            except ValueError:
                pass
            suffix_placeholder = member.name.endswith("{}")
            native_array = sequential and suffix_placeholder

            if native_array:
                if member.offset < current_offset:
                    raise ValueError(f"overlapping array member {member.name}")
                if member.offset % _model_alignment(member.type) != 0:
                    raise ValueError(f"array member {member.name} has an unaligned offset")
                self._append_gap(lines, allocator, member.offset - current_offset, "    ")
                name = allocator.allocate(member.name[:-2])
                element_type = self._array_element_expression(member.type, member.increment)
                lines.append(f"    {name}: [{len(member.index)}]{element_type},")
                checks.append((name, member.offset))
                current_offset = member.offset + member.sizeof()
                continue

            for ordinal, index in enumerate(member.index):
                element_offset = member.offset + ordinal * member.increment
                if element_offset < current_offset:
                    raise ValueError(f"overlapping array element {member.name}")
                if element_offset % _model_alignment(member.type) != 0:
                    raise ValueError(f"array element {member.name} has an unaligned offset")
                self._append_gap(lines, allocator, element_offset - current_offset, "    ")
                name = allocator.allocate(self._member_name(member, index))
                lines.append(f"    {name}: {self._type_expression(member.type)},")
                checks.append((name, element_offset))
                current_offset = element_offset + _model_size(member.type)

        expected_size = _model_size(struct)
        if expected_size < current_offset:
            raise ValueError(f"struct size {expected_size} is smaller than its members ending at {current_offset}")
        self._append_gap(lines, allocator, expected_size - current_offset, "    ")
        return lines, checks, expected_size

    def _union_fields(self, union):
        lines = []
        checks = []
        allocator = IdentifierAllocator()

        for member in union.members:
            name = allocator.allocate(member.name)
            if isinstance(member, members.MemberArray):
                element_type = self._array_element_expression(member.type, member.increment)
                expression = f"[{len(member.index)}]{element_type}"
            else:
                expression = self._type_expression(member.type)

            if member.offset:
                if member.offset % _model_alignment(member.type) != 0:
                    raise ValueError(f"union member {member.name} has an unaligned offset")
                expression = f"extern struct {{ _reserved: [{member.offset}]u8, value: {expression} }}"
            lines.append(f"    {name}: {expression},")

        expected_size = _model_size(union)
        return lines, checks, expected_size

    def _render_layouts(self):
        declarations = []
        for model_type in self.layout_nodes:
            type_name = self.layout_names[id(model_type)]
            if isinstance(model_type, types.Struct):
                fields, field_checks, expected_size = self._struct_fields(model_type)
                kind = "struct"
            else:
                fields, field_checks, expected_size = self._union_fields(model_type)
                kind = "union"

            declarations.append(
                f"pub const {type_name} = extern {kind} {{\n"
                + "\n".join(fields)
                + "\n};"
            )
            for field_name, offset in field_checks:
                self.layout_checks.append(
                    f'    if (@offsetOf({type_name}, "{field_name}") != {offset}) '
                    f'@compileError("{type_name}.{field_name} offset mismatch");'
                )
            self.layout_checks.append(
                f'    if (@sizeOf({type_name}) != {expected_size}) '
                f'@compileError("{type_name} size mismatch");'
            )
        return declarations

    def _iter_registers(self, model_type, base_offset=0, path=()):
        if isinstance(model_type, types.Register):
            yield model_type, base_offset, path or (model_type.name,)
            return
        if not isinstance(model_type, (types.Struct, types.Union)):
            return

        for member in model_type.members:
            if isinstance(member, members.MemberArray):
                for ordinal, index in enumerate(member.index):
                    child_path = path + (self._member_name(member, index),)
                    yield from self._iter_registers(
                        member.type,
                        base_offset + member.offset + ordinal * member.increment,
                        child_path,
                    )
            else:
                yield from self._iter_registers(
                    member.type,
                    base_offset + member.offset,
                    path + (member.name,),
                )

    def _render_register(self, register, offset, path):
        key = "_".join(path)
        field_namespace = self.names.allocate(f"{key}_f")
        layout_name = self.names.allocate(f"{key}_l")
        register_type = self.names.allocate(f"{key}_r")
        accessor_name = self.names.allocate(_function_name(f"{key}_register"))
        layout_fields = []
        access_definitions = []
        enum_names = IdentifierAllocator()
        enum_declarations = []
        field_names = IdentifierAllocator()
        current_offset = 0
        reserved_index = 0

        def append_reserved(width):
            nonlocal current_offset, reserved_index
            if width <= 0:
                return
            name = field_names.allocate(f"_reserved_{reserved_index}")
            reserved_index += 1
            layout_fields.append(f"    {name}: u{width},")
            access_definitions.append(f"        .{name} = regilite.Reserved,\n")
            current_offset += width

        source_fields = []
        schema_fields = []
        for field in register.fields:
            access = ACCESS_TYPES.get(field.access)
            if access is None:
                raise ValueError(f"unsupported access type {field.access!r}")

            field_offset = field.lsb()
            if field.mask <= 0 or field_offset < 0:
                raise ValueError(f"Zig field {key}.{field.name} has an invalid mask")
            normalized_mask = field.mask >> field_offset
            if normalized_mask & (normalized_mask + 1):
                raise ValueError(
                    f"Zig field {key}.{field.name} must occupy contiguous bits "
                    f"(mask 0x{field.mask:x})"
                )
            width = normalized_mask.bit_length()
            if field_offset + width > register.size:
                raise ValueError(f"Zig field {key}.{field.name} extends beyond register storage")
            source_fields.append((field_offset, width, field, access))

        for field_offset, width, field, access in sorted(source_fields, key=lambda item: item[0]):
            if field_offset < current_offset:
                raise ValueError(f"overlapping Zig fields in {key}.{field.name}")
            append_reserved(field_offset - current_offset)
            value_name = field_names.allocate(field.name)
            value_type = "bool" if width == 1 and not field.value_type else f"u{width}"
            enum_signature = []
            if field.value_type:
                enum_name = enum_names.allocate(f"{field.name}_e")
                enum_item_names = IdentifierAllocator()
                enum_items = []
                enum_aliases = []
                canonical_values = {}
                for value in field.value_type:
                    if not 0 <= value.value < (1 << width):
                        raise ValueError(
                            f"Zig enum value {key}.{field.name}.{value.name} "
                            f"does not fit u{width}"
                        )
                    enum_name_item = enum_item_names.allocate(value.name)
                    enum_signature.append(
                        (enum_name_item, value.value, value.value not in canonical_values)
                    )
                    comment = f" // {value.description}" if value.description else ""
                    if value.value in canonical_values:
                        alias_name = enum_names.allocate(f"{enum_name}_{enum_name_item}")
                        enum_aliases.append(
                            f"    pub const {alias_name}: {enum_name} = "
                            f"{enum_name}.{canonical_values[value.value]};{comment}\n"
                        )
                    else:
                        canonical_values[value.value] = enum_name_item
                        enum_items.append(f"        {enum_name_item} = {value.value},{comment}")
                max_tag = (1 << width) - 1
                if len(canonical_values) != max_tag + 1:
                    enum_items.append("        _,")
                enum_declaration = f"    pub const {enum_name} = enum({value_type}) {{\n"
                enum_declaration += "".join(line + "\n" for line in enum_items)
                enum_declaration += "    };\n"
                enum_declarations.append(enum_declaration)
                enum_declarations.extend(enum_aliases)
                value_type = f"{field_namespace}.{enum_name}"

            if field.description:
                layout_fields.append(_lines_as_comments(field.description, "    ").rstrip())
            layout_fields.append(f"    {value_name}: {value_type},")
            if access != "regilite.RW":
                access_definitions.append(f"        .{value_name} = {access},\n")
            current_offset = field_offset + width
            schema_fields.append(
                (value_name, field_offset, width, access, tuple(sorted(enum_signature)))
            )

        append_reserved(register.size - current_offset)

        schema_key = (
            register.size,
            register.reset_value,
            tuple(schema_fields),
        )
        shared_schema = self.register_schemas.get(schema_key)
        self.register_accessors.append(
            f"pub fn {accessor_name}(peripheral: *volatile {self.root_name}) {register_type} {{\n"
            f"    return {register_type}.init(@ptrFromInt(@intFromPtr(peripheral) + {offset}));\n"
            "}"
        )
        if shared_schema:
            shared_fields, shared_layout, shared_register = shared_schema
            descriptions = "".join(
                _lines_as_comments(f"{field.name}: {field.description}", "")
                for _, _, field, _ in source_fields
                if field.description
            )
            self.register_declarations.append(
                descriptions + f"pub const {field_namespace} = {shared_fields};"
            )
            self.register_declarations.append(f"pub const {layout_name} = {shared_layout};")
            self.register_declarations.append(f"pub const {register_type} = {shared_register};")
            return

        self.register_schemas[schema_key] = (field_namespace, layout_name, register_type)
        if enum_declarations:
            self.register_declarations.append(
                f"pub const {field_namespace} = struct {{\n"
                + "".join(enum_declarations)
                + "};"
            )
        else:
            self.register_declarations.append(f"pub const {field_namespace} = struct {{}};")
        self.register_declarations.append(
            f"pub const {layout_name} = packed struct({_register_storage_type(register)}) {{\n"
            + "\n".join(layout_fields)
            + "\n};"
        )
        access_struct = (
            ".{\n" + "".join(access_definitions) + "    },"
            if access_definitions
            else ".{},"
        )
        self.register_declarations.append(
            f"pub const {register_type} = regilite.Register("
            f"{layout_name}, .{{\n"
            f"    .reset = 0x{register.reset_value:x},\n"
            f"    .access = {access_struct}\n"
            "});"
        )

    def _render_instances(self):
        declarations = []
        for instance_name, address in self.peripheral.instances.items():
            base_name = self.names.allocate(f"{instance_name}_base_address")
            accessor_name = self.names.allocate(_function_name(instance_name))
            declarations.append(f"pub const {base_name}: usize = 0x{address:x};")
            declarations.append(
                f"pub fn {accessor_name}() *volatile {self.root_name} {{\n"
                f"    return @ptrFromInt({base_name});\n"
                "}"
            )
        return declarations

    def render(self):
        layout_declarations = self._render_layouts()
        for register, offset, path in self._iter_registers(self.peripheral.structure):
            self._render_register(register, offset, path)

        if self.peripheral.structure is None:
            layout_declarations.append(f"pub const {self.root_name} = extern struct {{}};")

        declarations = ["const regilite = @import(\"regilite\");"]
        declarations.extend(layout_declarations)
        declarations.extend(self.register_declarations)
        declarations.extend(self.register_accessors)
        declarations.extend(self._render_instances())
        if self.layout_checks:
            declarations.append("comptime {\n" + "\n".join(self.layout_checks) + "\n}")
        return "\n\n".join(declarations) + "\n"


def generate_peripheral(peripheral):
    return ZigGenerator(peripheral).render()