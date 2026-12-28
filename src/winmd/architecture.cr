module WinMD::Architecture
  ALIASES = {
    "X86" => "i386",
    "X64" => "x86_64",
    "Arm64" => "aarch64"
  }

  def architectures?
    @architectures.any?
  end

  def render_arches
    Architecture.flags(@architectures)
  end

  # The Crystal flag checks for the given metadata architectures.
  def self.flags(architectures : Array(String)) : Array(String)
    architectures.compact_map { |x| ALIASES[x]?.try { |flag| "flag?(:#{flag})" } }
  end
end