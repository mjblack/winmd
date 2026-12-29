# Where the fields of a struct or union sit in memory on one architecture: as
# Windows has it, and as Crystal lays out the generated type.
#
# Windows packs some structs, so their fields sit closer together than usual
# (`PackingSize` in the metadata is the largest alignment a field can have).
# Crystal has only `@[Packed]`, which leaves no gaps at all, and it ignores that
# on unions. So a type that Crystal would lay out differently is generated with
# padding where Windows has a larger gap, and with `@[Packed]` where it has a
# smaller one.
class WinMD::StructLayout
  # The architectures Crystal supports on Windows; pointers have 8 bytes there.
  ARCHITECTURES = ["X64", "Arm64"]

  POINTER_SIZE = 8

  # Sizes of the Crystal types that `Native` types are renamed to. All of them
  # but the GUID are aligned to their size.
  NATIVE_SIZES = {
    "Bool" => 1, "Int8" => 1, "UInt8" => 1, "Void" => 1,
    "Int16" => 2, "UInt16" => 2,
    "Int32" => 4, "UInt32" => 4, "Float32" => 4,
    "Int64" => 8, "UInt64" => 8, "Float64" => 8,
    "LibC::IntPtrT" => POINTER_SIZE, "LibC::UIntPtrT" => POINTER_SIZE,
  }

  # Types that the C headers align with `DECLSPEC_ALIGN`, which the metadata does
  # not tell. Packing does not reduce these alignments. Crystal cannot align the
  # types themselves, but their size and what follows them can be right.
  ALIGNMENTS = {
    "ARM64_NT_CONTEXT"           => 16,
    "CONTEXT"                    => 16,
    "M128A"                      => 16,
    "MEMORY_BASIC_INFORMATION64" => 16,
    "SLIST_ENTRY"                => 16,
    "SLIST_HEADER"               => 16,
    "WHV_UINT128"                => 16,
    "XSAVE_AREA"                 => 16,
    "XSAVE_FORMAT"               => 16,
  }

  # The size and alignment of a type, and the offsets of its fields if it has any.
  record Shape, size : Int32, alignment : Int32, offsets = [] of Int32

  # A type as Windows and as Crystal see it.
  record Both, windows : Shape, crystal : Shape do
    def self.new(shape : Shape)
      new(shape, shape)
    end
  end

  getter windows : Shape
  getter crystal : Shape

  # Whether the struct needs `@[Packed]`.
  getter? packed = false

  # Bytes to add in front of the field with that index. The number of fields as
  # the index means the end of the struct.
  getter padding = {} of Int32 => Int32

  # Lays out *type* on *architecture*; nil if the type of a field is unknown.
  def self.for(type : Type::Struct, architecture : String) : StructLayout?
    fields = type.fields.map do |field|
      measure(field.type, type, architecture) || return nil
    end
    new(type, fields)
  end

  protected def initialize(type : Type::Struct, fields : Array(Both))
    @windows = StructLayout.arrange(fields.map(&.windows), type.is_union?, type.packing_size, ALIGNMENTS[type.name]? || 1)
    crystal_fields = fields.map(&.crystal)
    if type.is_union?
      @crystal = StructLayout.arrange(crystal_fields, union: true)
      pad_union(fields.size)
    else
      @crystal = place(crystal_fields)
      unless exact? && @crystal.alignment <= @windows.alignment
        @packed = true
        @crystal = place(crystal_fields)
      end
    end
  end

  # False if the type cannot be generated the way Windows has it. That leaves
  # only unions that are too large, because nothing makes a union smaller.
  def exact? : Bool
    @crystal.size == @windows.size && @crystal.offsets == @windows.offsets
  end

  # Whether the generated type looks the same as for *other*.
  def same_code?(other : StructLayout) : Bool
    packed? == other.packed? && padding == other.padding
  end

  private def pad_union(field_count : Int32) : Nil
    return unless @crystal.size < @windows.size
    @padding[field_count] = @windows.size
    size = StructLayout.round_up(@windows.size, @crystal.alignment)
    @crystal = Shape.new(size, @crystal.alignment, @crystal.offsets)
  end

  # Places the fields where Windows has them, as far as their alignment in
  # Crystal allows, and notes the padding this needs.
  private def place(fields : Array(Shape)) : Shape
    @padding.clear
    size = 0
    alignment = 1
    offsets = fields.map_with_index do |field, index|
      field_alignment = packed? ? 1 : field.alignment
      alignment = Math.max(alignment, field_alignment)
      offset = StructLayout.round_up(size, field_alignment)
      if offset < @windows.offsets[index]
        @padding[index] = @windows.offsets[index] - size
        offset = StructLayout.round_up(@windows.offsets[index], field_alignment)
      end
      size = offset + field.size
      offset
    end

    rounded = StructLayout.round_up(size, alignment)
    if fields.empty?
      rounded = 1
    elsif rounded < @windows.size
      @padding[fields.size] = @windows.size - size
      rounded = StructLayout.round_up(@windows.size, alignment)
    end
    Shape.new(rounded, alignment, offsets)
  end

  # Places the fields one after the other, or all at the start for a union.
  protected def self.arrange(fields : Array(Shape), union : Bool, packing : Int32 = 0, alignment : Int32 = 1) : Shape
    return Shape.new(1, 1) if fields.empty?

    size = 0
    offsets = fields.map do |field|
      field_alignment = field.alignment
      field_alignment = Math.min(field_alignment, packing) if packing > 0 && field_alignment <= POINTER_SIZE
      alignment = Math.max(alignment, field_alignment)
      if union
        size = Math.max(size, field.size)
        0
      else
        offset = round_up(size, field_alignment)
        size = offset + field.size
        offset
      end
    end
    Shape.new(round_up(size, alignment), alignment, offsets)
  end

  protected def self.round_up(value : Int32, alignment : Int32) : Int32
    (value + alignment - 1) // alignment * alignment
  end

  # The shape of *type* where it is used in *parent*; nil if it is unknown.
  private def self.measure(type : Type, parent : Type::Struct, architecture : String) : Both?
    case type
    when Type::Native
      if type.name == "LibC::GUID"
        Both.new(Shape.new(16, 4))
      elsif size = NATIVE_SIZES[type.name]?
        Both.new(Shape.new(size, size))
      end
    when Type::PointerTo, Type::LPArray, Type::MissingClrType, Type::FunctionPointer, Type::Com
      pointer
    when Type::Array
      # Without a size, the field is generated as a pointer.
      return pointer if type.size == 0
      child = measure(type.child, parent, architecture)
      child && Both.new(repeat(child.windows, type.size), repeat(child.crystal, type.size))
    when Type::ApiRef
      return pointer if type.target_kind.in?("Com", "FunctionPointer")
      target = resolve(type, parent, architecture)
      target && measure(target, parent, architecture)
    when Type::NativeTypedef
      measure(type.def_, parent, architecture)
    when Type::Enum
      size = NATIVE_SIZES[type.integer_base]
      Both.new(Shape.new(size, size))
    when Type::Struct
      type.layout_on(architecture).try { |layout| Both.new(layout.windows, layout.crystal) }
    end
  end

  private def self.pointer : Both
    Both.new(Shape.new(POINTER_SIZE, POINTER_SIZE))
  end

  private def self.repeat(shape : Shape, count : Int32) : Shape
    Shape.new(shape.size * count, shape.alignment)
  end

  # Finds the type *reference* means, in the order Crystal looks names up: in the
  # types nested in *parent* and the types around it, then in the namespace.
  private def self.resolve(reference : Type::ApiRef, parent : Type::Struct, architecture : String) : Type?
    scope = parent.as(Type::Struct?)
    while scope
      nested = scope.nested_types.find { |type| match?(type, reference.name, architecture) }
      return nested if nested
      scope = scope.parent
    end

    file = parent.file
    file = WinMD.find_file_by_ns(reference.namespace) unless file && file.namespace == reference.namespace
    file.try &.types_named(reference.name).find { |type| match?(type, reference.name, architecture) }
  end

  private def self.match?(type : Type, name : String, architecture : String) : Bool
    case type
    when Type::Struct, Type::Enum, Type::NativeTypedef, Type::Com, Type::FunctionPointer
      type.name == name && (type.architectures.empty? || type.architectures.includes?(architecture))
    else
      false
    end
  end
end
