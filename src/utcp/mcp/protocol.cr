# :nodoc:
class UTCP::MCPProtocol < UTCP::Protocol
  # Everything that tells clients apart: manuals never share one, nor do credentials.
  private record Key, manual : String, server : String, configuration : String, auth : String

  RESOURCE = "resource_"

  private RESOURCE_OUTPUTS = JSON.parse(%({"type": "object", "properties": {"contents": {"type": "array"}}}))
  private NO_INPUTS        = JSON.parse(%({"type": "object", "properties": {}}))

  @authenticator = Authenticator.new
  @clients = {} of Key => ::MCP::Client
  @lock = Mutex.new

  def discover(template : CallTemplate, client : Client) : Manual
    options = template.options(MCP)
    servers = options.config.servers
    raise ConfigurationError.new("MCP call template has no servers") if servers.empty?
    servers.each { |name, server| server.check("MCP server #{name}") }

    tools = [] of Tool
    failures = {} of String => Error
    servers.each_key do |server|
      tools.concat(tools(server, options, template, client))
    rescue ex : TransportError | ToolError | InvalidResponse
      failures[server] = ex
      Log.error { "Cannot list the tools of MCP server #{server}: #{ex.message}" }
    end
    raise failures.first_value if failures.size == servers.size
    Manual.new(tools)
  end

  def call(tool : Tool, template : CallTemplate, arguments : Hash(String, JSON::Any), client : Client) : JSON::Any
    options = template.options(MCP)
    server, name = locate(tool.name, options.config.servers)
    connection = connection(tool.name.partition('.')[0], server, options, client)
    if options.register_resources_as_tools? && (resource = name.lchop?(RESOURCE))
      found = connection.resources.find { |item| item.name == resource }
      return JSON::Any.new({"contents" => connection.read(found.uri)}) if found
    end
    connection.call(name, arguments, schema: tool.inputs)
  end

  def urls(template : CallTemplate) : Array(String)
    servers = template.raw["config"]?.try(&.as_h?).try(&.["mcpServers"]?).try(&.as_h?)
    urls = super
    servers.try &.each_value { |server| server.as_h?.try(&.["url"]?).try(&.as_s?).try { |url| urls << url } }
    urls
  end

  def release(manual : String) : Nil
    clients = @lock.synchronize do
      keys = @clients.keys.select { |key| key.manual == manual }
      keys.compact_map { |key| @clients.delete(key) }
    end
    clients.each(&.close)
  end

  def close : Nil
    clients = @lock.synchronize { @clients.values.tap { @clients.clear } }
    clients.each(&.close)
  end

  private def tools(server : String, options : MCP, template : CallTemplate, client : Client) : Array(Tool)
    connection = connection(template.name || "", server, options, client)
    result = connection.tools.map do |tool|
      Tool.new(qualify(server, tool.name), via: template, description: tool.description, inputs: tool.input_schema, outputs: tool.output_schema)
    end
    result.concat(resources(server, connection, template)) if options.register_resources_as_tools?
    result
  end

  private def resources(server : String, connection : ::MCP::Client, template : CallTemplate) : Array(Tool)
    connection.resources.map do |resource|
      about = resource.description.presence || resource.name
      Tool.new(qualify(server, RESOURCE + resource.name), via: template, description: "Read resource: #{about}. URI: #{resource.uri}",
        inputs: NO_INPUTS, outputs: RESOURCE_OUTPUTS)
    end
  rescue ex : ToolError
    # Servers without resources need not know the method.
    Log.debug { "MCP server #{server} lists no resources: #{ex.message}" }
    [] of Tool
  end

  private def qualify(server : String, name : String) : String
    name.starts_with?("#{server}.") ? name : "#{server}.#{name}"
  end

  # Returns the server and the name it knows the tool by. Both may contain dots.
  private def locate(tool : String, servers : Hash(String, ::MCP::Server)) : {String, String}
    rest = tool.partition('.')[2]
    # The second form is for a server named like the manual, whose name is not repeated.
    {rest, tool}.each do |name|
      server = servers.keys.select { |key| name.starts_with?("#{key}.") }.max_by?(&.size)
      return {server, name.lchop("#{server}.")} if server
    end
    return {servers.first_key, rest} if servers.size == 1
    raise ConfigurationError.new("Tool #{tool} names none of the MCP servers #{servers.keys.join(", ")}")
  end

  private def connection(manual : String, name : String, options : MCP, client : Client) : ::MCP::Client
    server = options.config.servers[name]
    auth = options.auth
    key = Key.new(manual, name, server.to_json, auth.to_json)
    @lock.synchronize do
      @clients[key] ||= ::MCP::Client.new(server, name: "MCP server #{name}", root: client.root, identity: {"utcp-crystal", VERSION}) do |headers, query|
        @authenticator.apply(auth, headers, query) unless headers.has_key?("Authorization")
      end
    end
  end
end

UTCP::Protocol.register("mcp") { UTCP::MCPProtocol.new }
