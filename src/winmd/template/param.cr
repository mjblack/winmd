class WinMD::Param < WinMD::Base

  @[JSON::Field(key: "Name")]
  property name : String

  @[JSON::Field(key: "Type")]
  property type : WinMD::Type

  @[JSON::Field(ignore: true)]
  property override_type : String = ""

  @[JSON::Field(ignore: true)]
  property override_name : String = ""

  def after_initialize
    super
    @name = WinMD.fix_param_name(@name)
  end

  def file=(file : WinMD::File)
    super(file)
    @type.file = file
    if @type.is_a?(WinMD::Type::ApiRef)
      inc = WinMD::Include.new(@type.as(WinMD::Type::ApiRef).api, file)
      file.add_include(inc)
    elsif @type.is_a?(WinMD::Type::PointerTo)
      if @type.as(WinMD::Type::PointerTo).child.is_a?(WinMD::Type::ApiRef)
        inc = WinMD::Include.new(@type.as(WinMD::Type::PointerTo).child.as(WinMD::Type::ApiRef).api, file)
        file.add_include(inc)
      end
    end
  end

  # The parameter's Crystal type, as `render` writes it after the colon.
  def crystal_type : String
    return @override_type unless @override_type.empty?
    @type.pointer? ? "#{@type.render}*" : @type.render.to_s
  end

  # True for a callback. Crystal passes a `Proc` to a `fun` as a plain function
  # pointer, but as two arguments, the address and the closure data, when it
  # calls another `Proc`: a vtable entry or a function loaded at runtime. There
  # it is declared as `Void*` and converted by `proc_argument`.
  def callback? : Bool
    type = @type
    @override_type.empty? && type.is_a?(WinMD::Type::ApiRef) && type.function_pointer?
  end

  # The parameter's type as a type argument of the `Proc` that is called.
  def proc_type : String
    callback? ? "Void*" : crystal_type
  end

  # The argument to pass to a `Proc` declared with `proc_type`. `::Pointer`,
  # because there are namespaces named `Pointer`, such as `UI.Input.Pointer`.
  def proc_argument : String
    callback? ? "#{WinMD.top_level_namespace}::LibCBridge.arg(#{argument_name}, ::Pointer(Void))" : argument_name
  end

  # Name of the parameter in the generated method.
  def argument_name : String
    @override_name.empty? ? @name : @override_name
  end

  def render_comment
    ECR.render "./src/winmd/ecr/param_comment.ecr"
  end

  def render
    ECR.render "./src/winmd/ecr/param.ecr"
  end
end
