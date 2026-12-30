class WinMD::File < WinMD::Base

  @[JSON::Field(key: "Constants")]
  property constants = [] of Constant

  @[JSON::Field(key: "Types")]
  property types = [] of WinMD::Type

  @[JSON::Field(key: "Functions")]
  property functions = [] of Function

  @[JSON::Field(key: "UnicodeAliases")]
  property unicode_aliases = [] of String

  @[JSON::Field(ignore: true)]
  property file_name : String = ""

  @[JSON::Field(ignore: true)]
  property file_path : String = ""

  @[JSON::Field(ignore: true)]
  property orig_file_name : String = ""

  @[JSON::Field(ignore: true)]
  property namespace : String = ""

  @[JSON::Field(ignore: true)]
  property api : String = ""

  @[JSON::Field(ignore: true)]
  property links = [] of String

  # Libraries to link only on some architectures.
  @[JSON::Field(ignore: true)]
  getter link_architectures = {} of String => Array(String)

  @[JSON::Field(ignore: true)]
  getter rel_path : String = ""

  @[JSON::Field(ignore: true)]
  getter includes = [] of WinMD::Include

  @[JSON::Field(ignore: true)]
  @types_by_name : Hash(String, Array(WinMD::Type))?

  def set_file
    @constants.each do |c|
      c.file = self
    end
    @types.each do |t|
      t.file = self
    end
    @functions.each do |f|
      f.file = self
    end
    @includes.each do |i|
      i.resolve_path
    end
  end

  def ==(other : WinMD::File) : Bool
    qualified_path == other.qualified_path
  end

  def enums
    @types.select(WinMD::Type::Enum)
  end

  def native_typedefs
    @types.select(WinMD::Type::NativeTypedef)
  end

  def com_interfaces
    @types.select(WinMD::Type::Com).map { |x| x.as(WinMD::Type::Com) }
  end

  def structs_and_unions
    @types.select(WinMD::Type::Struct).map { |x| x }
  end

  # All types with that name; types that differ per architecture exist several
  # times.
  def types_named(name : String) : Array(WinMD::Type)
    index = @types_by_name ||= @types.group_by do |type|
      case type
      when WinMD::Type::Struct, WinMD::Type::Enum, WinMD::Type::NativeTypedef, WinMD::Type::Com, WinMD::Type::FunctionPointer
        type.name
      else
        ""
      end
    end
    index[name]? || [] of WinMD::Type
  end

  def find_com_interface(name : String)
    com_interfaces.find { |x| x.name == name }
  end

  def render
    @functions.each do |f|
      if WinMD.dll_exception?(f.dll_import)
        next
      end
      library = f.library
      next if library.nil? || library.empty?
      architectures = WinMD.dll_architectures[f.dll_import]?
      if !@links.includes?(library)
        @links << library
        @link_architectures[library] = architectures if architectures
      elsif architectures && (others = @link_architectures[library]?)
        @link_architectures[library] = others | architectures
      else
        # Another DLL needs the library everywhere.
        @link_architectures.delete(library)
      end
    end
    @types.each do |t|
      if t.is_a?(WinMD::Type::Struct)
        t.namespace = @namespace
      end
    end
    file_render = ECR.render("./src/winmd/ecr/file.ecr").split("\n")
    while file_render[0].empty?
      file_render.shift
    end
    file_render.join("\n")
  end

  def file_path=(filename : String)
    @orig_file_name = ::File.basename(filename, ".json")
    @api = filename.gsub(".json", "")
    _filename = @orig_file_name.underscore.gsub(".", "/")
    _dir = ::File.dirname(_filename)
    @file_path = "src/" + WinMD.output_dir.to_s
    if _dir == "."
      @rel_path = ""
    else
      @file_path += "/" + _dir
      @rel_path = _dir
    end
    @file_name = ::File.basename(_filename) + ".cr"
    @namespace = WinMD.top_level_namespace + "::" + @orig_file_name.gsub(".", "::")
  end

  def qualified_path
    Path.new(@file_path).join(@file_name)
  end

  # Add includes but only if its unique
  def add_include(inc : WinMD::Include)
    unless @includes.includes?(inc) || inc.same_file
      @includes << inc
      @includes.compact!
    end
  end

  def get_includes
    @includes.each { |x| x.resolve_path }
    includes_map = @includes.reject do |x|
      x.same_file
    end
    includes_map
  end

  # Files the wrappers that forward to Crystal's LibC need: the stdlib files
  # declaring those functions (`c/heapapi`, ...) and the LibCBridge helpers,
  # written next to the top-level namespace file.
  def libc_requires : Array(String)
    wrappers = @functions.select(&.libc_wrapper?)
    return [] of String if wrappers.empty? && @functions.none?(&.bridge_call?) && !callback_methods?
    paths = wrappers.map { |f| f.libc_signature.not_nil!.require_path }.uniq.sort
    depth = @rel_path.empty? ? 0 : @rel_path.count('/') + 1
    paths << "./" + "../" * depth + "libc_bridge.cr"
  end

  # True when an interface method converts a callback (`Param#proc_argument`).
  private def callback_methods? : Bool
    @types.any? { |t| t.is_a?(WinMD::Type::Com) && t.resolve_methods.any? { |m| m.params.any?(&.callback?) } }
  end

  def get_kinds
    kinds_list = [] of String
    @types.each do |type|
      kind = type.class.to_s
      unless kinds_list.includes?(kind)
        kinds_list << kind
      end
    end
    kinds_list
  end

  def get_types
    types_list = [] of WinMD::Base
    types_list += @constants.sort { |a,b| b.name <=> a.name }

    # Hopefully it will be sorted by type then name.
    types_list += @types.sort { |a,b| b.name <=> a.name }.sort { |a, b| b.class.to_s <=> a.class.to_s }
    types_list += @functions.sort { |a,b| b.name <=> a.name }
    types_list
  end

  def has_kind?(str_kind : String)
    get_kinds.includes?(str_kind)
  end

  # True if this file would render as a bare `module ... extend self end`
  # with no constants, types, functions, or unicode aliases.
  # Produced by `ensure_namespace_prefix_files` when a namespace appears only
  # as an intermediate prefix and never contributes real content.
  def empty_shell?
    @constants.empty? &&
      @types.empty? &&
      @functions.empty? &&
      @unicode_aliases.empty?
  end

  def has_type?(str_type : String)
    if @types.find { |x| x.name == str_type } ||
       @functions.find { |x| x.name == str_type } ||
       @constants.find { |x| x.name == str_type }
      true
    else
      false
    end
  end

  def process_overrides
    Log.debug { "{File}Applying overrides for #{@namespace} - #{@file_name}" }
    @functions.each(&.apply_overrides)
    structs_and_unions.each(&.apply_overrides)
    enums.each(&.apply_overrides)
  end

  # Applies the `referenced_type` and `missing_field` overrides: gives a struct
  # its own copy for the rule's architectures and changes that. The metadata has
  # one struct for all architectures in some places where the C header has an
  # #ifdef.
  private def self.split_structs(json_data : String, filename : String) : String
    namespace = "#{WinMD.top_level_namespace}::#{::File.basename(filename, ".json").gsub(".", "::")}"
    overrides = WinMD::FunOverride.find_ns_overrides(namespace).select do |override|
      override.rule.type.referenced_type? || override.rule.type.missing_field?
    end
    return json_data if overrides.empty?

    document = JSON.parse(json_data)
    types = document["Types"].as_a
    overrides.each do |override|
      rule = override.rule
      index = types.index do |type|
        type["Name"] == override.name && (rule.architectures - architectures_of(type)).empty?
      end
      copy = types[index].clone if index
      changed = copy && (rule.type.missing_field? ? remove_field(copy, rule.key) : replace_type(copy, rule.key, rule.value))
      unless index && copy && changed
        STDERR.puts "Warning: the override for #{namespace}::#{override.name} was not applied, because it has no #{rule.key} on #{rule.architectures.join(", ")}."
        next
      end

      others = architectures_of(types[index]) - rule.architectures
      copy.as_h["Architectures"] = json_strings(rule.architectures)
      if others.empty?
        types[index] = copy
      else
        types[index].as_h["Architectures"] = json_strings(others)
        types.insert(index + 1, copy)
      end
    end
    document.to_json
  end

  # No architectures in the metadata means all of them.
  private def self.architectures_of(type : JSON::Any) : Array(String)
    names = type["Architectures"].as_a.map(&.as_s)
    names.empty? ? WinMD::Architecture::ALIASES.keys : names
  end

  private def self.json_strings(values : Array(String)) : JSON::Any
    JSON::Any.new(values.map { |value| JSON::Any.new(value) })
  end

  # Renames references to a type anywhere inside `node`; false if there are none.
  private def self.replace_type(node : JSON::Any, name : String, replacement : String) : Bool
    if hash = node.as_h?
      if hash["Kind"]? == "ApiRef" && hash["Name"]? == name
        hash["Name"] = JSON::Any.new(replacement)
        return true
      end
      hash.values.map { |child| replace_type(child, name, replacement) }.any?
    elsif array = node.as_a?
      array.map { |child| replace_type(child, name, replacement) }.any?
    else
      false
    end
  end

  # Removes a field from a struct or the types nested in it; false if there is
  # none with that name.
  private def self.remove_field(type : JSON::Any, name : String) : Bool
    fields = type["Fields"].as_a
    count = fields.size
    fields.reject! { |field| field["Name"] == name }
    nested = type["NestedTypes"].as_a.map { |child| remove_field(child, name) }
    fields.size < count || nested.any?
  end

  def self.from_json(json_data, filename)
    file = from_json(split_structs(json_data, filename))
    file.file_path = filename
    file.set_file
    file
  end
end