class WinMD::Function < WinMD::Base
  include WinMD::Architecture

  @[JSON::Field(key: "Name")]
  property name : String

  @[JSON::Field(key: "Architectures")]
  property architectures = [] of String

  @[JSON::Field(key: "Platform")]
  property platform : String | Nil

  @[JSON::Field(key: "SetLastError")]
  property set_last_error : Bool | Nil

  @[JSON::Field(key: "DllImport")]
  property dll_import : String

  # What the DLL exports the function as, if that is not `name`: another name, or
  # a number such as `#660`.
  @[JSON::Field(key: "EntryPoint")]
  property entry_point : String? = nil

  @[JSON::Field(key: "ReturnType")]
  property return_type : WinMD::Type

  @[JSON::Field(key: "ReturnAttrs")]
  property return_attrs = [] of String

  @[JSON::Field(key: "Params")]
  property params = [] of WinMD::Param

  @[JSON::Field(ignore: true)]
  getter libc_fun : Bool = false

  # LibC's declaration of this function when discovery found one; nil for
  # names that only come from fun_exceptions.json or --libc-funs.
  @[JSON::Field(ignore: true)]
  getter libc_signature : LibCFuns::Signature? = nil

  @[JSON::Field(ignore: true)]
  getter fun_alias : String = ""

  @[JSON::Field(ignore: true)]
  getter override_name : String = ""

  @[JSON::Field(ignore: true)]
  getter override_return_type : String = ""

  # Library to link; see `WinMD.dll_library`.
  @[JSON::Field(ignore: true)]
  getter library : String? = nil

  # Set for functions that are loaded at runtime even if the program is linked with
  # the import libraries (`WinMD.link_flag`).
  #
  # That is when there is no import library for the function (`dll_libraries.json`), or
  # when another DLL exports a function with the same C name: Crystal
  # allows one `fun` per C symbol in a program (and two import libraries
  # exporting it would be ambiguous at link time), so this one is not
  # declared and its wrapper loads it from this DLL at runtime instead.
  # The other DLL is kept for the comment. See WinMD.resolve_duplicate_symbols.
  @[JSON::Field(ignore: true)]
  property runtime_dll : String? = nil

  @[JSON::Field(ignore: true)]
  property symbol_also_in : String? = nil

  def after_initialize
    super
    resolve_import(@name)
    @fun_alias = @name.underscore
  end

  # Finds out how to reach the function: through Crystal's LibC, through an
  # import library or by loading it at runtime. `metadata_name` is the name to
  # look up in `dll_libraries.json`.
  private def resolve_import(metadata_name : String) : Nil
    @dll_import = @dll_import.downcase.strip.sub(/\.dll$/, "")
    if @architectures.empty? && (architectures = WinMD.dll_architectures[@dll_import]?)
      @architectures = architectures
    end
    @library = WinMD.dll_library(@dll_import, metadata_name)
    @libc_fun = WinMD::Fun.exception?(c_name)
    @libc_signature = @libc_fun ? WinMD::Fun.libc_signature?(c_name) : nil
    @runtime_dll = @libc_fun || @library ? nil : @dll_import
  end

  def apply_overrides
    Log.debug { "Checking for overrides for #{@name} in namespace #{@file.not_nil!.namespace}" }
    overrides = WinMD::FunOverride.find_overrides(@name, @file.not_nil!.namespace, WinMD::FunOverride::Type::Function)
    Log.debug { "Applying #{overrides.size} overrides for #{@name}" }
    apply_overrides(overrides)
  end

  def apply_overrides(overrides : Array(WinMD::FunOverride))
    overrides.each do |override|
      Log.trace { "Applying override rule type #{override.rule.type} for function #{@name}" }
      case override.rule.type
      when WinMD::FunOverride::Rule::Type::FunName
        Log.trace { "Applying name override for #{@name} -> #{override.rule.value}" }
        if override.rule.key == @name
          @name = override.rule.value
        end
      when WinMD::FunOverride::Rule::Type::FunAlias
        Log.trace { "Applying alias override for #{@name} -> #{override.rule.value}" }
        @fun_alias = override.rule.value
      when WinMD::FunOverride::Rule::Type::ParamName
        Log.trace { "Applying param name override for #{@name} -> #{override.rule.value}" }
        @params[override.rule.index].override_name = override.rule.value
      when WinMD::FunOverride::Rule::Type::ParamType
        Log.trace { "Applying param type override for #{@name} -> #{override.rule.value}" }
        @params[override.rule.index].override_type = override.rule.value
      when WinMD::FunOverride::Rule::Type::ReturnType
        Log.trace { "Applying return type override for #{@name} -> #{override.rule.value}" }
        @override_return_type = override.rule.value
      when WinMD::FunOverride::Rule::Type::Architectures
        Log.trace { "Limiting #{@name} to #{override.rule.architectures.join(", ")}" }
        @architectures = override.rule.architectures
      when WinMD::FunOverride::Rule::Type::Dll
        Log.trace { "Applying DLL override for #{@name} -> #{override.rule.value}" }
        @dll_import = override.rule.value
        resolve_import(override.name)
      when WinMD::FunOverride::Rule::Type::ExportName
        Log.trace { "Applying export name override for #{@name} -> #{override.rule.value}" }
        @entry_point = override.rule.value
        resolve_import(override.name)
      end
    end
  end

  def file=(file : WinMD::File)
    super(file)
    @return_type.file = file
    @params.each { |x| x.file = file }
  end

  # The C symbol this function binds to. Import libraries have a name even for a
  # function that its DLL only exports by number.
  def c_name : String
    if (entry_point = @entry_point) && !(entry_point.starts_with?('#') && @library)
      return entry_point
    end
    declared_name
  end

  private def declared_name : String
    @override_name.empty? ? @name : @override_name
  end

  # File name of the DLL to load the function from; names from the metadata keep any
  # extension other than .dll.
  def dll_file : String
    @dll_import.sub(/(?<!\.ax|\.cpl|\.drv|\.exe|\.ocx)\z/, ".dll")
  end

  # True when the wrapper goes through `LibCBridge.call`; false if Crystal's LibC
  # has the function, or the metadata has no DLL for it.
  def bridge_call? : Bool
    !@libc_fun && !@dll_import.empty?
  end

  # Body of a wrapper that calls the C function.
  def bridge_call : String
    arguments = [@params.empty? ? "C.#{declared_name}" : "C.#{declared_name}(#{@params.map(&.argument_name).join(", ")})", dll_file.inspect]
    arguments << @entry_point.inspect if @entry_point
    arguments << "link: false" if @runtime_dll
    "#{WinMD.top_level_namespace}::LibCBridge.call #{arguments.join(", ")}"
  end

  def wrapper_name : String
    (@override_name.empty? ? @name : @override_name).camelcase(lower: true)
  end

  def wrapper_return_type : String
    @override_return_type.empty? ? @return_type.render.to_s : @override_return_type
  end

  # True when the wrapper can forward to the stdlib's declaration instead of
  # being commented out: LibC's parameter list is known and has the same
  # arity as the metadata's.
  def libc_wrapper? : Bool
    signature = @libc_signature
    return false unless @libc_fun && signature
    params = signature.params
    !signature.varargs && !params.nil? && params.size == @params.size
  end

  # Body of a wrapper that forwards to Crystal's LibC. Each argument is
  # converted to the type LibC declares and the result back to this
  # wrapper's declared type, through the generated LibCBridge helpers.
  def libc_call : String
    signature = @libc_signature.not_nil!
    bridge = "#{WinMD.top_level_namespace}::LibCBridge"
    libc_params = signature.params.not_nil!
    args = @params.zip(libc_params).map do |param, libc_param|
      name = param.override_name.empty? ? param.name : param.override_name
      "#{bridge}.arg(#{name}, #{libc_param.type})"
    end
    function = "::#{signature.lib_name}.#{signature.name}"
    return_type = wrapper_return_type
    if return_type != "Void" && signature.return_type == "Void"
      # LibC leaves out the return value: call through a retyped pointer.
      pointer = "->#{function}"
      pointer += "(#{libc_params.map(&.type).join(", ")})" unless libc_params.empty?
      return "#{bridge}.returning(#{pointer}, #{Function.value_type(return_type)}).call(#{args.join(", ")})"
    end
    call = function
    call += "(#{args.join(", ")})" unless args.empty?
    return call if return_type == "Void"
    "#{bridge}.ret(#{call}, #{Function.value_type(return_type)})"
  end

  # `Foo*` is only valid where a type is expected; as a call argument it has
  # to be written `Pointer(Foo)`.
  def self.value_type(type : String) : String
    base = type.rstrip('*')
    (type.size - base.size).times { base = "Pointer(#{base})" }
    base
  end

  def render
    ECR.render "./src/winmd/ecr/function.ecr"
  end

  def wrapper_render
    ECR.render "./src/winmd/ecr/function_wrapper.ecr"
  end
end