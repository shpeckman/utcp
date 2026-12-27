# :nodoc:
#
# Talks to one MCP server.
#
# Servers come in two eras. Since 2026-07-28 each request carries its version and there is
# no session; older ones expect a handshake first. `server/discover` tells them apart.
abstract class UTCP::MCP::Connection
  alias Message = Hash(String, JSON::Any)

  MODERN = "2026-07-28"
  # The first is offered to servers that need the handshake.
  LEGACY = {"2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"}

  # Starting a server may first download it.
  CONNECT_TIMEOUT = 60.seconds
  CALL_TIMEOUT    = 5.minutes

  private UNSUPPORTED_VERSION = -32022_i64
  # Errors that only servers of the modern era return: wrong headers, missing
  # capabilities, unsupported version.
  private MODERN_ERRORS = {-32020_i64, -32021_i64, UNSUPPORTED_VERSION}
  private MAX_PAGES     = 1000
  private CLIENT_INFO   = JSON.parse({name: "utcp-crystal", version: UTCP::VERSION}.to_json)
  private EMPTY         = JSON::Any.new({} of String => JSON::Any)

  getter? modern = false
  @last_id = Atomic(Int64).new(0)

  # Returns the result. Raises `ToolError` when the server answers with an error.
  #
  # *headers* are sent along by transports that have any.
  abstract def request(method : String, params = Message.new, headers : ::HTTP::Headers? = nil) : Message
  abstract def closed? : Bool
  abstract def close : Nil

  # Returns the items under *key* from all pages of a list.
  def list(method : String, key : String) : Array(Message)
    items = [] of Message
    cursors = Set(String).new
    params = Message.new
    MAX_PAGES.times do
      page = request(method, params)
      page[key]?.try(&.as_a?).try &.each { |item| item.as_h?.try { |hash| items << hash } }
      cursor = page["nextCursor"]?.try(&.as_s?)
      # A repeated cursor would go round in circles.
      return items unless cursor && cursors.add?(cursor)
      params = Message{"cursor" => JSON::Any.new(cursor)}
    end
    items
  end

  private def next_id : Int64
    @last_id.add(1) + 1
  end

  private def encode(method : String, params : Message, id : Int64? = nil, modern : Bool = modern?) : String
    if modern && id
      params = params.merge({"_meta" => JSON::Any.new({
        "io.modelcontextprotocol/protocolVersion"    => JSON::Any.new(MODERN),
        "io.modelcontextprotocol/clientInfo"         => CLIENT_INFO,
        "io.modelcontextprotocol/clientCapabilities" => EMPTY,
      })})
    end
    JSON.build do |json|
      json.object do
        json.field "jsonrpc", "2.0"
        json.field "id", id if id
        json.field "method", method
        json.field "params", params unless params.empty?
      end
    end
  end

  private def handshake_params : Message
    Message{"protocolVersion" => JSON::Any.new(LEGACY[0]), "capabilities" => EMPTY, "clientInfo" => CLIENT_INFO}
  end

  # Returns the version that the server chose in the handshake.
  private def negotiated(answer : Message) : String
    version = result(answer)["protocolVersion"]?.try(&.as_s?)
    return version if version && LEGACY.includes?(version)
    raise unsupported([version || "none"])
  end

  # Returns whether *answer* to `server/discover` comes from a server that needs no handshake.
  private def modern_answer?(answer : Message) : Bool
    if versions = answer["result"]?.try(&.as_h?).try(&.["supportedVersions"]?).try(&.as_a?)
      return supports_modern?(versions)
    end
    error = answer["error"]?.try(&.as_h?) || return false
    code = error["code"]?.try(&.as_i64?)
    return false unless MODERN_ERRORS.includes?(code)
    raise failure(error) unless code == UNSUPPORTED_VERSION
    supports_modern?(error["data"]?.try(&.as_h?).try(&.["supported"]?).try(&.as_a?) || [] of JSON::Any)
  end

  private def supports_modern?(versions : Array(JSON::Any)) : Bool
    names = versions.compact_map(&.as_s?)
    return true if names.includes?(MODERN)
    return false if LEGACY.any? { |version| names.includes?(version) }
    raise unsupported(names)
  end

  private def unsupported(versions : Array(String)) : TransportError
    TransportError.new("MCP server speaks no common protocol version, only #{versions.join(", ")}")
  end

  private def result(answer : Message) : Message
    answer["error"]?.try(&.as_h?).try { |error| raise failure(error) }
    answer["result"]?.try(&.as_h?) || raise InvalidResponse.new("MCP server answered without a result")
  end

  private def failure(error : Message) : ToolError
    ToolError.new(error["message"]?.try(&.as_s?) || "MCP server returned an error", error["code"]?.try(&.as_i64?))
  end

  # Returns the answer to a request of the server, which older versions allow: this client
  # offers nothing but to be alive.
  private def reply(request : Message) : String?
    id = request["id"]? || return
    JSON.build do |json|
      json.object do
        json.field "jsonrpc", "2.0"
        json.field "id", id
        if request["method"]?.try(&.as_s?) == "ping"
          json.field("result") { json.object { } }
        else
          json.field("error") do
            json.object do
              json.field "code", -32601
              json.field "message", "Method not found"
            end
          end
        end
      end
    end
  end
end
