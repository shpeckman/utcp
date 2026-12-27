require "file_utils"

# :nodoc:
#
# Runs commands in one Bash process and collects their output.
#
# Arguments never become part of the script: it refers to environment variables, which Bash
# expands after parsing. Each command writes to a file instead of a `$(…)`, which would
# run it in a subshell and lose its `cd`.
class UTCP::CLI::Script
  MAX_OUTPUT_SIZE = 64 * 1024 * 1024

  private PLACEHOLDER = /UTCP_ARG_([a-zA-Z0-9_]+?)_UTCP_END/
  private TICK        = 200.milliseconds

  # Runs the script as a job, which gives it a process group. That allows to stop
  # everything it started.
  private LAUNCHER = <<-'BASH'
    set -m
    "$BASH" -c "$1" utcp 2>"$2" &
    job=$!
    trap 'kill -KILL -- "-$job"' TERM
    wait "$job"
    BASH

  private enum Quote
    None
    Single
    Double
  end

  @variables = {} of String => String

  def initialize(@commands : Array(Command), @arguments : Hash(String, JSON::Any))
    # Unguessable, so that commands cannot refer to an argument without quotes.
    @prefix = "__UTCP_ARG_#{Random::Secure.hex(8)}_"
  end

  # Returns the output of the commands that are part of the result, or that of Bash itself
  # when there is none.
  def run(environment : Hash(String, String), directory : Path, timeout : Time::Span) : String
    commands = @commands.map { |step| substitute(step.command) }
    bash = ::Process.find_executable("bash") || "/bin/bash"
    folder = Path[::File.tempname("utcp")]
    Dir.mkdir(folder, 0o700)
    begin
      execute(bash, {"-c", LAUNCHER, "utcp", source(commands, folder), folder.join("errors").to_s},
        environment.merge(@variables), directory, folder, timeout)
      output = String.build do |io|
        @commands.each_with_index do |step, index|
          included = step.append_to_final_output
          included = index == @commands.size - 1 if included.nil?
          read(folder.join(index.to_s)).try { |text| io.puts(text) } if included
        end
      end
      output.blank? ? read(folder.join("errors")) || "" : output
    ensure
      FileUtils.rm_rf(folder)
    end
  end

  private def source(commands : Array(String), folder : Path) : String
    String.build do |io|
      commands.each_with_index do |command, index|
        file = ::Process.quote_posix(folder.join(index.to_s).to_s)
        # The line break ends a comment in the command.
        io << "{\n" << command << "\n} >" << file << " 2>&1\n"
        io << "CMD_" << index << "_OUTPUT=$(<" << file << ")\n"
      end
    end
  end

  private def read(path : Path) : String?
    ::File.read(path).scrub if ::File.exists?(path)
  end

  private def execute(bash : String, arguments : Enumerable(String), environment : Hash(String, String), directory : Path,
                      folder : Path, timeout : Time::Span) : Nil
    process = ::Process.new(bash, arguments, env: environment, clear_env: true, chdir: directory)
    finished = Channel(Nil).new(1)
    spawn do
      process.wait
      finished.send(nil)
    end

    deadline = Time.instant + timeout
    loop do
      done = select
      when finished.receive then true
      when timeout(TICK) then false
      end
      problem = if output_size(folder) > MAX_OUTPUT_SIZE
                  "Commands printed more than #{MAX_OUTPUT_SIZE} bytes"
                elsif !done && Time.instant > deadline
                  "Commands took longer than #{timeout.total_seconds.to_i} seconds"
                end
      process.signal(:term) if problem && !done
      raise TransportError.new(problem) if problem
      break if done
    end
  rescue ex : IO::Error | RuntimeError
    raise TransportError.new("Cannot run commands: #{ex.message}", ex)
  end

  private def output_size(folder : Path) : Int64
    Dir.children(folder).sum(0_i64) { |name| ::File.info?(folder.join(name)).try(&.size) || 0_i64 }
  end

  # Replaces placeholders by references that fit the quotes around them.
  private def substitute(command : String) : String
    quote = Quote::None
    position = 0
    String.build do |io|
      while position < command.bytesize
        byte = command.byte_at(position)
        # Matching within a multibyte character would raise.
        if byte === 'U' && (match = PLACEHOLDER.match_at_byte_index(command, position, Regex::MatchOptions::ANCHORED))
          variable = variable(match[1])
          case quote
          in .none?   then io << %("$) << variable << '"'
          in .double? then io << "${" << variable << '}'
          in .single? then io << %('"$) << variable << %("')
          end
          position = match.byte_end(0)
          next
        end

        io.write_byte(byte)
        position += 1
        case byte
        when '\\'.ord
          # Inside single quotes a backslash stands for itself.
          if !quote.single? && position < command.bytesize
            io.write_byte(command.byte_at(position))
            position += 1
          end
        when '\''.ord
          quote = quote.single? ? Quote::None : Quote::Single unless quote.double?
        when '"'.ord
          quote = quote.double? ? Quote::None : Quote::Double unless quote.single?
        end
      end
    end
  end

  private def variable(name : String) : String
    value = @arguments[name]?
    raise InvalidArguments.new("Missing argument #{name.inspect} for the command") if value.nil? || value.raw.nil?
    text = value.as_s? || value.to_json
    raise InvalidArguments.new("Argument #{name.inspect} contains a NUL character") if text.includes?('\0')
    (@prefix + name).tap { |variable| @variables[variable] = text }
  end
end
