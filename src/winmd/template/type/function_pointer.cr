class WinMD::Type::FunctionPointer < WinMD::Type
  include WinMD::Architecture

  @[JSON::Field(key: "Name")]
  property name : String

  @[JSON::Field(key: "Architectures")]
  property architectures = [] of String

  @[JSON::Field(key: "Platform")]
  property platform : String | Nil

  @[JSON::Field(key: "SetLastError")]
  property set_last_error : Bool | Nil

  @[JSON::Field(key: "ReturnType")]
  property return_type : Type

  @[JSON::Field(key: "ReturnAttrs")]
  property return_attrs = [] of String

  @[JSON::Field(key: "Params")]
  property params = [] of WinMD::Param

  # `Nil` for a callback that returns nothing. Crystal treats `Proc(Void)` as
  # `Proc(Nil)`, but not where one is a type argument of another, as in the
  # vtable entry of a method that takes the callback.
  def rendered_return_type : String
    type = @return_type.render.to_s
    type == "Void" ? "Nil" : type
  end

  # The callbacks this function takes, by position from 1, if other parameters
  # follow one. They are declared as `Void*` (see `Param#callback?`), because
  # those parameters would be shifted. With the callback last nothing is.
  def untyped_callbacks : Hash(Int32, WinMD::Param)
    callbacks = {} of Int32 => WinMD::Param
    @params.each_with_index(1) { |x, i| callbacks[i] = x if x.callback? }
    callbacks.first_key? == @params.size ? {} of Int32 => WinMD::Param : callbacks
  end

  def rendered_params : ::Array(String)
    untyped = untyped_callbacks
    @params.map_with_index(1) { |x, i| untyped.has_key?(i) ? "Void*" : x.type.render.to_s }
  end

  def render
    ECR.render "./src/winmd/ecr/function_pointer.ecr"
  end

  def file=(file : WinMD::File)
    super(file)
    @params.each { |x| x.file = file }
    @return_type.file = file
  end

  def after_initialize
    super
    @name = WinMD.fix_type_name(@name)
  end
end