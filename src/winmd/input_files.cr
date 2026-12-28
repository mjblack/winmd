# Input and output paths of `winmd generate`.
module WinMD::InputFiles
  DEFAULT_DESTINATION = "win32cr"

  # Splits positional arguments into inputs and destination. The last one is
  # the destination, unless it is the only one or names a .winmd file.
  def self.split(args : Array(String)) : {Array(Path), Path}
    paths = args.map { |arg| Path.new(arg) }
    return {paths, Path.new(DEFAULT_DESTINATION)} if paths.size < 2 || winmd?(args.last)
    destination = paths.pop
    {paths, destination}
  end

  # The .winmd files to read for `inputs`, each once. A directory stands for
  # the .winmd files directly in it, by name. Raises ArgumentError for an
  # input that does not exist or holds none.
  def self.expand(inputs : Array(Path)) : Array(Path)
    files = inputs.flat_map do |input|
      if ::File.directory?(input)
        names = Dir.children(input).select { |name| winmd?(name) }.sort
        raise ArgumentError.new("no .winmd files in #{input}") if names.empty?
        names.map { |name| input.join(name) }
      elsif ::File.file?(input)
        [input]
      else
        raise ArgumentError.new("no such file: #{input}")
      end
    end
    files.uniq { |file| file.expand.to_s.downcase }
  end

  private def self.winmd?(name : String) : Bool
    name.downcase.ends_with?(".winmd")
  end
end
