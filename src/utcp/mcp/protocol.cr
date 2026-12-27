# :nodoc:
class UTCP::MCPProtocol < UTCP::Protocol
  # Everything that tells connections apart: manuals never share one, nor do credentials.
  private record Key, manual : String, server : String, configuration : String, auth : String

  # Keeps one connection and replaces it once it is closed.
  private class Slot
    @connection : MCP::Connection?
    @released = false

    def initialize
      @lock = Mutex.new
    end

    def connection(& : -> MCP::Connection) : MCP::Connection
      @lock.synchronize do
        raise TransportError.new("The manual was removed") if @released
        current = @connection
        return current if current && !current.closed?
        current.try(&.close)
        @connection = nil
        @connection = yield
      end
    end

    def release : Nil
      @lock.synchronize do
        @released = true
        @connection.try(&.close)
        @connection = nil
      end
    end
  end

  RESOURCE = "resource_"

  private RESOURCE_OUTPUTS = JSON.parse(%({"type": "object", "properties": {"contents": {"type": "array"}}}))
  private NO_INPUTS        = JSON.parse(%({"type": "object", "properties": {}}))

  @authenticator = Authenticator.new
  @slots = {} of Key => Slot
  @lock = Mutex.new

  def discover(template : CallTemplate, client : Client) : Manual
    options = template.options(MCP)
    servers = options.config.servers
    raise ConfigurationError.new("MCP call template has no servers") if servers.empty?
    servers.each { |name, server| server.check(name) }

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
    options.config.servers[server].check(server)
    connection = connection(tool.name.partition('.')[0], server, options, client)

    if options.register_resources_as_tools? && (resource = name.lchop?(RESOURCE))
      uri = connection.list("resources/list", "resources").find { |item| item["name"]?.try(&.as_s?) == resource }.try(&.["uri"]?)
      return read(connection, uri) if uri
    end

    headers = MCP::ParameterHeaders.build(tool.inputs, arguments) if mirrored?(connection)
    params = {"name" => JSON::Any.new(name), "arguments" => JSON::Any.new(arguments)}
    unpack(connection.request("tools/call", params, headers))
  end

  def release(manual : String) : Nil
    slots = @lock.synchronize do
      keys = @slots.keys.select { |key| key.manual == manual }
      keys.compact_map { |key| @slots.delete(key) }
    end
    slots.each(&.release)
  end

  def close : Nil
    slots = @lock.synchronize { @slots.values.tap { @slots.clear } }
    slots.each(&.release)
  end

  # Returns whether the server expects some arguments in headers too.
  private def mirrored?(connection : MCP::Connection) : Bool
    connection.is_a?(MCP::HTTPConnection) && connection.modern?
  end

  private def tools(server : String, options : MCP, template : CallTemplate, client : Client) : Array(Tool)
    connection = connection(template.name || "", server, options, client)
    result = [] of Tool
    connection.list("tools/list", "tools").each do |item|
      name = item["name"]?.try(&.as_s?) || next
      inputs = item["inputSchema"]?
      if inputs && mirrored?(connection) && (problem = MCP::ParameterHeaders.problem(inputs))
        Log.warn { "Left out tool #{name} of MCP server #{server}: #{problem}" }
        next
      end
      description = (item["description"]? || item["title"]?).try(&.as_s?) || ""
      result << Tool.new(qualify(server, name), via: template, description: description, inputs: inputs, outputs: item["outputSchema"]?)
    end
    result.concat(resources(server, connection, template)) if options.register_resources_as_tools?
    result
  end

  private def resources(server : String, connection : MCP::Connection, template : CallTemplate) : Array(Tool)
    connection.list("resources/list", "resources").compact_map do |item|
      name = item["name"]?.try(&.as_s?) || next
      uri = item["uri"]?.try(&.as_s?) || next
      about = item["description"]?.try(&.as_s?).presence || name
      Tool.new(qualify(server, RESOURCE + name), via: template, description: "Read resource: #{about}. URI: #{uri}",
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
  private def locate(tool : String, servers : Hash(String, MCP::Server)) : {String, String}
    rest = tool.partition('.')[2]
    # The second form is for a server named like the manual, whose name is not repeated.
    {rest, tool}.each do |name|
      server = servers.keys.select { |key| name.starts_with?("#{key}.") }.max_by?(&.size)
      return {server, name.lchop("#{server}.")} if server
    end
    return {servers.first_key, rest} if servers.size == 1
    raise ConfigurationError.new("Tool #{tool} names none of the MCP servers #{servers.keys.join(", ")}")
  end

  private def connection(manual : String, name : String, options : MCP, client : Client) : MCP::Connection
    server = options.config.servers[name]
    auth = options.auth
    key = Key.new(manual, name, server.to_json, auth.to_json)
    slot = @lock.synchronize { @slots[key] ||= Slot.new }
    slot.connection do
      if url = server.url
        MCP::HTTPConnection.new(url, "MCP server #{name}") { |headers, query| authorize(server, auth, headers, query) }
      else
        MCP::StdioConnection.new(server, client.root)
      end
    end
  end

  private def authorize(server : MCP::Server, auth : Auth?, headers : ::HTTP::Headers, query : URI::Params) : Nil
    server.headers.try &.each { |name, value| Request.set_header(headers, name, value) }
    server.auth_token.try { |token| Request.set_header(headers, "Authorization", "Bearer #{token}") }
    @authenticator.apply(auth, headers, query) unless headers.has_key?("Authorization")
  end

  private def read(connection : MCP::Connection, uri : JSON::Any) : JSON::Any
    result = connection.request("resources/read", {"uri" => uri})
    JSON::Any.new({"contents" => result["contents"]? || JSON::Any.new([] of JSON::Any)})
  end

  private def unpack(result : MCP::Connection::Message) : JSON::Any
    kind = result["resultType"]?.try(&.as_s?) || "complete"
    raise ToolError.new("The tool needs further input, which is not supported (#{kind})") unless kind == "complete"
    content = result["content"]?.try(&.as_a?)
    if result["isError"]?.try(&.as_bool?)
      text = content.try(&.compact_map { |item| item.as_h?.try(&.["text"]?).try(&.as_s?) }.join('\n')).presence
      raise ToolError.new(text || "The tool failed")
    end

    if (structured = result["structuredContent"]?) && !structured.raw.nil?
      # Servers wrap results that are no objects, which older versions do not allow.
      inner = structured.as_h?.try { |hash| hash["result"]? if hash.size == 1 }
      return inner && inner.as_h?.nil? ? inner : structured
    end
    return JSON::Any.new(result) unless content
    items = content.map { |item| text(item) }
    items.size == 1 ? items[0] : JSON::Any.new(items)
  end

  private def text(item : JSON::Any) : JSON::Any
    text = item.as_h?.try(&.["text"]?).try(&.as_s?) || return item
    trimmed = text.strip
    return JSON::Any.new(text) unless trimmed.starts_with?('{') || trimmed.starts_with?('[')
    begin
      JSON.parse(trimmed)
    rescue JSON::ParseException
      JSON::Any.new(text)
    end
  end
end

UTCP::Protocol.register("mcp") { UTCP::MCPProtocol.new }
