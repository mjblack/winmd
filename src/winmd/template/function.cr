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

  # Set when there is no import library for the DLL (`dll_libraries.json`), or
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
    if WinMD::Fun.exception?(@name)
      @libc_fun = true
      @libc_signature = WinMD::Fun.libc_signature?(@name)
    end
    @dll_import = normalize_dll_import(@dll_import)
    if @architectures.empty? && (architectures = WinMD.dll_architectures[@dll_import]?)
      @architectures = architectures
    end
    unless @libc_fun || @dll_import.empty? || WinMD.dll_library(@dll_import)
      @runtime_dll = @dll_import
    end
    @fun_alias = @name.underscore
  end

  private def normalize_dll_import(value : String) : String
    normalized = value.downcase.strip
    normalized = normalized.sub(/\.dll$/, "")
    return "" if normalized.starts_with?("api-ms-")
    return "" if normalized.starts_with?("ext-ms-")
    normalized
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
      end
    end
  end

  def file=(file : WinMD::File)
    super(file)
    @return_type.file = file
    @params.each { |x| x.file = file }
  end

  # The C symbol this function binds to.
  def c_name : String
    @override_name.empty? ? @name : @override_name
  end

  # File name of the DLL to load at runtime; names from the metadata keep any
  # extension other than .dll.
  def runtime_dll_file : String
    @runtime_dll.not_nil!.sub(/(?<!\.ax|\.cpl|\.drv|\.ocx)\z/, ".dll")
  end

  # Body of a wrapper for a function loaded at runtime (see `runtime_dll`).
  #
  # A callback is passed and returned as `Void*`. Crystal makes it a plain
  # function pointer for a `fun`, but passes the address and the closure data,
  # two arguments, when it calls a `Proc`.
  def runtime_call : String
    bridge = "#{WinMD.top_level_namespace}::LibCBridge"
    return_type = wrapper_return_type
    returns_callback = @override_return_type.empty? && callback?(@return_type)
    proc_types = @params.map { |p| callback_param?(p) ? "Void*" : p.crystal_type }
    proc_types << (returns_callback ? "Void*" : return_type == "Void" ? "Nil" : return_type)
    args = @params.map do |p|
      name = p.override_name.empty? ? p.name : p.override_name
      callback_param?(p) ? "#{bridge}.arg(#{name}, Pointer(Void))" : name
    end
    call = %(#{bridge}.proc("#{runtime_dll_file}", "#{c_name}", Proc(#{proc_types.join(", ")})).call(#{args.join(", ")}))
    returns_callback ? "#{return_type}.new(#{call}, Pointer(Void).null)" : call
  end

  private def callback_param?(param : WinMD::Param) : Bool
    param.override_type.empty? && callback?(param.type)
  end

  private def callback?(type : WinMD::Type) : Bool
    type.is_a?(WinMD::Type::ApiRef) && type.target_kind == "FunctionPointer"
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