# Points to a tool, or a command that prints a manual, on this machine.
#
# Commands are Bash and run in order in one shell, so `cd` and variables carry over.
# `UTCP_ARG_name_UTCP_END` stands for the argument *name*, always as a single value, and
# `$CMD_0_OUTPUT` for the output of the first command.
#
# ```
# UTCP::CLI.new("cd UTCP_ARG_dir_UTCP_END", "git log --oneline")
# ```
struct UTCP::CLI
  include JSON::Serializable

  # Holds one command.
  struct Command
    include JSON::Serializable

    getter command : String

    # Returns whether the output is part of the result; by default only that of the last command is.
    getter append_to_final_output : Bool?

    def initialize(@command : String, @append_to_final_output : Bool? = nil)
    end
  end

  getter call_template_type : String = "cli"
  getter name : String?

  # Returns the commands. Variables are not replaced in them; use `#env_vars`.
  getter commands : Array(Command)

  # Returns the environment variables to set.
  getter env_vars : Hash(String, String)?

  # Returns the names of the variables to pass on from this process; `nil` passes on a
  # few harmless ones such as `PATH` and `HOME`.
  getter inherit_env_vars : Array(String)?

  # Returns the directory to start in, relative to `Client#root`.
  getter working_dir : String?
  getter allowed_communication_protocols : Array(String)?

  def initialize(*commands : String | Command, @name = nil, @env_vars = nil, @inherit_env_vars = nil, @working_dir = nil,
                 @allowed_communication_protocols = nil)
    @commands = commands.map { |command| command.is_a?(Command) ? command : Command.new(command) }.to_a
  end
end

require "./cli/script"

# :nodoc:
class UTCP::CLIProtocol < UTCP::Protocol
  DISCOVERY_TIMEOUT = 60.seconds
  CALL_TIMEOUT      = 120.seconds

  # Bash variables look like those of call templates.
  def literal_fields : Enumerable(String)
    {"auth_tools", "commands"}
  end

  def discover(template : CallTemplate, client : Client) : Manual
    output = run(template, {} of String => JSON::Any, client, DISCOVERY_TIMEOUT)
    raise InvalidManual.new("The command printed no manual") if output.blank?
    begin
      Document.manual(output, auth_tools: template.raw["auth_tools"]?)
    rescue ex : InvalidManual
      embedded(output) || raise InvalidManual.new("#{ex.message}; the command printed: #{output[0, 300]}", ex)
    end
  end

  def call(tool : Tool, template : CallTemplate, arguments : Hash(String, JSON::Any), client : Client) : JSON::Any
    output = run(template, arguments, client, CALL_TIMEOUT).strip
    return JSON::Any.new(output) unless output.starts_with?('{') || output.starts_with?('[')
    begin
      JSON.parse(output)
    rescue JSON::ParseException
      JSON::Any.new(output)
    end
  end

  # Finds a manual on a line of its own, below banners and warnings.
  private def embedded(output : String) : Manual?
    output.each_line do |line|
      line = line.strip
      next unless line.starts_with?('{') && line.ends_with?('}')
      document = JSON.parse(line) rescue next
      return Manual.parse(document) if document.as_h.has_key?("tools")
    end
  end

  private def run(template : CallTemplate, arguments : Hash(String, JSON::Any), client : Client, timeout : Time::Span) : String
    {% if flag?(:win32) %}
      raise ConfigurationError.new("Command line tools are not supported on Windows")
    {% else %}
      cli = template.options(CLI)
      raise ConfigurationError.new("CLI call template has no commands") if cli.commands.empty?
      directory = cli.working_dir.try { |path| Path[path].expand(client.root) } || client.root
      CLI::Script.new(cli.commands, arguments).run(Guarded::Environment.build(cli.env_vars, cli.inherit_env_vars), directory, timeout)
    {% end %}
  end
end

UTCP::Protocol.register("cli") { UTCP::CLIProtocol.new }
