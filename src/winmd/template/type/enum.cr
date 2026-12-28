class WinMD::Type::Enum < WinMD::Type
  include WinMD::Architecture

  @[JSON::Field(key: "Name")]
  property name : String

  @[JSON::Field(key: "Values")]
  property members = [] of WinMD::Type::Enum::EnumMember

  @[JSON::Field(key: "Architectures")]
  property architectures = [] of String

  @[JSON::Field(key: "Platform")]
  property platform : String | Nil

  @[JSON::Field(key: "Flags")]
  property flags : Bool

  @[JSON::Field(key: "Scoped")]
  property scoped : Bool

  @[JSON::Field(key: "IntegerBase")]
  @integer_base : String | Nil

  @[JSON::Field(ignore: true)]
  property override_name : String = ""

  def after_initialize
    @name = WinMD.fix_type_name(@name)
    reconcile_flags_members if @flags
  end

  # Crystal generates `None` (0) and `All` (every member OR'd together) for
  # `@[Flags]` enums and rejects an explicit `All`, or a non-zero `None`.
  # A member equal to the generated one is skipped; one with a different
  # value is renamed `All_` / `None_` so the value isn't lost. Members are
  # skipped rather than removed so override indices stay valid.
  private def reconcile_flags_members
    bits = INTEGER_BITS[integer_base]? || 32
    mask = (Int128.new(1) << bits) - 1
    masked = ->(m : EnumMember) { m.value.to_i128?.try { |v| v & mask } }
    combined = @members.reject { |m| m.name.in?("All", "None") }
      .compact_map { |m| masked.call(m) }
      .reduce(Int128.new(0)) { |acc, v| acc | v }

    @members.each do |m|
      case m.name
      when "None"
        masked.call(m) == 0 ? (m.skip = true) : (m.name = "None_")
      when "All"
        masked.call(m) == combined ? (m.skip = true) : (m.name = "All_")
      end
    end

    # Crystal rejects an enum with no members (and doesn't count `None`).
    # With only `None = 0` / an all-zero `All` there are no flag bits, so
    # render it as a plain enum with its members as declared.
    if @members.all?(&.skip)
      @flags = false
      @members.each { |m| m.skip = false }
    end
  end

  private INTEGER_BITS = {
    "Int8" => 8, "UInt8" => 8, "Int16" => 16, "UInt16" => 16,
    "Int32" => 32, "UInt32" => 32, "Int64" => 64, "UInt64" => 64,
  }

  def render
    if @members.empty?
      ECR.render "./src/winmd/ecr/enum_empty.ecr"
    else
      ECR.render "./src/winmd/ecr/enum.ecr"
    end
  end

  def integer_base
    if int_base = @integer_base
      int_base = WinMD.rename_type(int_base)
      if WinMD::INT_TYPES.includes?(int_base)
        int_base
      else
        raise Exception.new("IntegerBase #{int_base} is unknown!")
      end
    else
      "Int32"
    end
  end

  def file=(file : File)
    super(file)
    @members.each { |enum_member| enum_member.file = file }
    @members.each { |enum_member| enum_member.set_parent(self) }
  end

  def apply_overrides
    overrides = WinMD::FunOverride.find_overrides(@name, @file.not_nil!.namespace, WinMD::FunOverride::Type::Enum)
    apply_overrides(overrides)
  end

  def apply_overrides(overrides : Array(WinMD::FunOverride))
    overrides.each do |override|
      case override.rule.type
      when WinMD::FunOverride::Rule::Type::EnumName
        Log.debug { "Applying name override for #{@name} -> #{override.rule.value}" }
        if override.rule.key == @name
          @override_name = override.rule.value
        end
      when WinMD::FunOverride::Rule::Type::EnumMemberName
        Log.debug { "Applying enum member name override for #{@name} -> #{override.rule.value}" }
        @members[override.rule.index].override_name = override.rule.value
      when WinMD::FunOverride::Rule::Type::EnumMemberValue
        Log.debug { "Applying enum member value override for #{@name} -> #{override.rule.value}" }
        @members[override.rule.index].override_value = override.rule.value
      end
    end
  end
end