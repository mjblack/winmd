module WinMD
  class CLI
    class Generate < Admiral::Command
      @debug : Bool = false

      define_help description: "WinMD Generator"
      define_version WinMD::VERSION

      define_flag handle_fun : String,
        description: "How to handle duplicate funs (coment, copy, none)",
        default: "comment",
        short: f,
        long: "fun-handler"

      define_flag module_name : String,
        description: "Namespace to use",
        short: n,
        long: "module-name",
        default: "win32cr"

      define_flag source_format : String,
        description: "Input source format (json or winmd)",
        short: s,
        long: "source-format",
        default: "json"

      define_flag dump_json : String,
        description: "With --source-format=winmd, also write the intermediate win32json-style documents to this directory",
        long: "dump-json",
        default: ""

      define_flag associated_enums : Bool,
        description: "With --source-format=winmd, type integer params/fields that carry an AssociatedEnum attribute as that enum",
        long: "associated-enums",
        default: false

      define_flag libc_funs : String,
        description: "File with one LibC function name per line to use instead of asking the Crystal compiler which functions its stdlib declares",
        long: "libc-funs",
        default: ""

      define_flag skip_com_ptr : Bool,
        description: "Do not generate src/$MODULE_NAME/com_ptr.cr (nor require it)",
        long: "skip-com-ptr",
        default: false

      define_flag skip_macros : Bool,
        description: "Do not generate src/macros.cr (nor require it)",
        long: "skip-macros",
        default: false

      define_flag debug : Bool,
        description: "Debug logging",
        default: false,
        short: d,
        long: debug

      define_argument source_dir : String,
        description: "Source directory with JSON files, or path to a .winmd file when --source-format=winmd",
        required: false

      define_argument dest_dir : String,
        description: "Destination directory for rendered Crystal library. Source files will be in $DEST_DIR/src/$MODULE_NAME",
        required: false,
        default: "win32cr"

      def run
        case flags.handle_fun
        when "comment", "copy", "none"
          WinMD.fun_handle = flags.handle_fun
        else
          exit 1
        end

        @debug = flags.debug

        Log.setup do |c|
          backend = Log::IOBackend.new(dispatcher: :sync)
          log_level = @debug ? Log::Severity::Debug : Log::Severity::Fatal

          c.bind "*", log_level, backend
        end

        Log.debug { "WinMD starting up" }
        begin
          WinMD.module_name = flags.module_name
        rescue e : ArgumentError
          STDERR.puts "Error: #{e.message}"
          exit 1
        end
        WinMD.write_com_ptr = !flags.skip_com_ptr
        WinMD.write_macros = !flags.skip_macros
        src = begin
          if str = arguments.source_dir
            Path.new(str)
          else
            puts "Error: Must supply source directory"
            puts help
            exit 1
          end
        end
        dst = begin
          if str = arguments.dest_dir
            Path.new(str)
          else
            puts "Error: Must supply destination directory"
            puts help
            exit 1
          end
        end

        Log.debug { "Source path: #{src.to_s}" }
        Log.debug { "Source format: #{flags.source_format}" }
        Log.debug { "Top level namespace: #{WinMD.top_level_namespace}" }
        Log.debug { "Output directory: #{dst.to_s}\\src\\#{WinMD.output_dir}" }

        # files = [] of WinMD::TFile
        json_path = Path.new(src).join("**/*.json")

        elapsed_time = Time.measure do
          Log.debug { "Initialized" }
          WinMD.libc_funs_file = Path.new(flags.libc_funs) unless flags.libc_funs.empty?
          begin
            WinMD.init
          rescue e : WinMD::LibCFuns::Error
            STDERR.puts e.message
            exit 1
          end
          case flags.source_format
          when "json"
            Log.debug { "Phase 1 - Processing JSON Files" }
            WinMD.process_json_files(json_path)
          when "winmd"
            Log.debug { "Phase 1 - Processing WinMD File" }
            WinMD.process_winmd_file(src, flags.dump_json.empty? ? nil : Path.new(flags.dump_json), flags.associated_enums)
          else
            puts "Error: unsupported --source-format '#{flags.source_format}'. Expected 'json' or 'winmd'."
            exit 1
          end
          Log.debug { "Phase 2 - Resolving COM Interfaces" }
          WinMD.resolve_com_interfaces
          Log.debug { "Phase 3 - Applying Overrides" }
          WinMD.apply_overrides
          WinMD.resolve_duplicate_symbols
          Log.debug { "Phase 4 - Writing Files" }
          WinMD.write_files(dst)
        end
        Log.debug { "Total time taken #{elapsed_time}" }
      end
    end

    register_sub_command generate : Generate, "Generate Win32 projection based on supplied metadata"
  end
end
