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

  # Describes how to start or reach one server. Relative directories start from `Client#root`.
  alias Server = ::MCP::Server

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

require "./mcp/protocol"
