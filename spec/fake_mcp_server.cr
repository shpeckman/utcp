require "json"

# An MCP server for the specs. *mode* is `modern`, or `legacy` with a habit of old servers.
class FakeMCPServer
  getter mode : String
  @ready = false

  def initialize(@mode : String)
  end

  # Serves standard input and output.
  def run : Nil
    STDERR.puts "fake server starting"
    puts "not a message"
    while line = gets
      message = JSON.parse(line)
      method = message["method"]?.try(&.as_s?) || next
      exit 1 if method == "server/discover" && mode == "legacy-exit"
      next if method == "server/discover" && mode == "legacy-silent"
      if name = message.dig?("params", "name").try(&.as_s?)
        abort "crashed on purpose" if name == "crash"
        # Asks something back first, as old servers may.
        puts({jsonrpc: "2.0", id: 1, method: "ping"}.to_json) if name == "ask"
        puts gets if name == "ask"
      end
      answer(message).try { |text| puts text }
      STDOUT.flush
    end
  end

  # Returns the answer to *message*, or `nil` for notifications.
  def answer(message : JSON::Any) : String?
    id = message["id"]?
    method = message["method"].as_s
    @ready ||= method == "notifications/initialized" || mode == "modern"
    return unless id
    params = message["params"]? || JSON.parse("{}")
    if mode == "modern" && params.dig?("_meta", "io.modelcontextprotocol/protocolVersion") != "2026-07-28"
      return error(id, -32602, "missing _meta")
    end
    case method
    when "server/discover"
      mode == "modern" ? result(id, %({"supportedVersions": ["2026-07-28"], "capabilities": {}})) : error(id, -32601, "unknown")
    when "initialize"
      mode == "modern" ? error(id, -32601, "unknown") : result(id, %({"protocolVersion": "2025-06-18", "capabilities": {}}))
    when "tools/list"
      return error(id, -32000, "not initialized") unless @ready
      if params["cursor"]?
        result(id, {tools: [tool("b.dotted"), tool("fail"), tool("crash"), tool("ask"), tool("more"), tool("env")], nextCursor: "2"}.to_json)
      else
        bad = {name: "bad", inputSchema: {type: "object", "x-mcp-header": "Root"}}
        result(id, {tools: [tool("echo"), bad], nextCursor: "2"}.to_json)
      end
    when "tools/call" then call(id, params)
    when "resources/list"
      result(id, {resources: [{name: "notes", uri: "memo://notes", description: "Notes"}]}.to_json)
    when "resources/read"
      result(id, {contents: [{uri: params["uri"], text: "remember"}]}.to_json)
    else
      error(id, -32601, "unknown")
    end
  end

  private def call(id, params) : String
    case name = params["name"].as_s
    when "echo"     then result(id, {content: [{type: "text", text: params["arguments"].to_json}]}.to_json)
    when "b.dotted" then result(id, {content: [] of String, structuredContent: {result: [1, 2]}}.to_json)
    when "fail"     then result(id, {content: [{type: "text", text: "broken"}], isError: true}.to_json)
    when "ask"      then result(id, {content: [{type: "text", text: "0123"}, {type: "image", data: "x"}]}.to_json)
    when "more"     then result(id, {resultType: "input_required", inputRequests: {} of String => String}.to_json)
    when "env"      then result(id, {structuredContent: {pid: Process.pid, token: ENV["TOKEN"]?, secret: ENV["UTCP_SPEC_SECRET"]?}}.to_json)
    else                 error(id, -32602, "Unknown tool: #{name}")
    end
  end

  private def tool(name : String)
    {name: name, description: "Does #{name}", inputSchema: {
      type: "object", properties: {region: {type: "string", "x-mcp-header": "Region"}, n: {type: "integer"}},
    }}
  end

  private def result(id, json : String) : String
    %({"jsonrpc": "2.0", "id": #{id.to_json}, "result": #{json}})
  end

  private def error(id, code : Int32, message : String) : String
    {jsonrpc: "2.0", id: id, error: {code: code, message: message}}.to_json
  end
end

# The spec program doubles as the server, so that no other program is needed.
if mode = ENV["UTCP_FAKE_MCP"]?
  FakeMCPServer.new(mode).run
  exit
end
