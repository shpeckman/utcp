# Points to the tools of MCP servers, which run as child processes or answer over HTTP.
#
# Tools are named `manual.server.tool`.
#
# ```
# UTCP::MCP.new({
#   "files"  => UTCP::MCP::Server.new("npx", ["-y", "@modelcontextprotocol/server-filesystem", "/tmp"]),
#   "search" => UTCP::MCP::Server.new(url: "https://example.com/mcp"),
# })
# ```
struct UTCP::MCP
  include JSON::Serializable

  # Describes how to start or reach one server, in the format MCP clients share.
  struct Server
    include JSON::Serializable

    # Returns the program to start.
    getter command : String?
    getter args : Array(String) = [] of String

    # Returns the environment variables to set, besides a few inherited ones such as `PATH`.
    getter env : Hash(String, String)?

    # Returns the directory to start in, relative to `Client#root`.
    getter cwd : String?

    # Returns the endpoint of a server that is reached over HTTP.
    getter url : String?
    getter headers : Hash(String, String)?

    # Returns the bearer token to send.
    getter auth_token : String?
    getter transport : String?
    getter type : String?

    # Only read to refuse it.
    @[JSON::Field(key: "ws_url")]
    @websocket_url : String?

    def initialize(@command : String, @args : Array(String) = [] of String, *, @env = nil, @cwd = nil)
    end

    def initialize(*, @url : String, @headers = nil, @auth_token = nil)
    end

    # Raises `ConfigurationError` when it names no supported transport.
    protected def check(name : String) : Nil
      if @websocket_url || {@transport, @type}.any? { |value| value.in?("sse", "ws", "websocket") }
        raise ConfigurationError.new("MCP server #{name}: only stdio and Streamable HTTP are supported")
      end
      return if @command.nil? != @url.nil?
      raise ConfigurationError.new("MCP server #{name} needs either a command or a url")
    end
  end

  # Holds the servers by name.
  struct Config
    include JSON::Serializable

    @[JSON::Field(key: "mcpServers")]
    getter servers : Hash(String, Server)

    def initialize(@servers : Hash(String, Server))
    end
  end

  getter call_template_type : String = "mcp"
  getter name : String?
  getter config : Config

  # Returns the credentials for servers reached over HTTP that have none of their own.
  getter auth : Auth?

  # Returns whether resources become tools named `resource_name`.
  getter? register_resources_as_tools : Bool = false
  getter allowed_communication_protocols : Array(String)?

  def initialize(servers : Hash(String, Server), *, @name = nil, @auth = nil, @register_resources_as_tools = false,
                 @allowed_communication_protocols = nil)
    @config = Config.new(servers)
  end
end

require "./mcp/connection"
require "./mcp/parameter_headers"
require "./mcp/server_process"
require "./mcp/stdio_connection"
require "./mcp/http_connection"
require "./mcp/protocol"
