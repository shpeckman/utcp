# :nodoc:
#
# Speaks Streamable HTTP: each message is a POST, answered with JSON or an event stream.
class UTCP::MCP::HTTPConnection < UTCP::MCP::Connection
  private MAX_RESUMES = 5
  private MAX_DELAY   = 60.seconds
  # Answers that say something about the caller or the moment, not about the era.
  private CONCLUSIVE = {401, 403, 407, 408, 429}

  getter? closed : Bool = false
  @version = MODERN
  @session : String?

  # The block adds the credentials to each request, so that tokens can be renewed.
  def initialize(url : String, @context : String, &@authorize : ::HTTP::Headers, URI::Params ->)
    @uri = Request.parse(url)
    Guard.ensure_secure(@uri, @context)
    @lock = Mutex.new
    negotiate
  end

  def request(method : String, params = Message.new, headers : ::HTTP::Headers? = nil) : Message
    session = @session
    begin
      exchange(method, params, headers)
    rescue ex : HTTPError
      # The server forgot the session and did nothing, so that asking again is safe.
      raise ex unless session && ex.status == 404
      @lock.synchronize { handshake if @session == session }
      exchange(method, params, headers)
    end
  end

  def close : Nil
    return if @closed
    @closed = true
    return unless @session
    uri, headers = prepare(nil, Message.new, nil)
    Transport.request("DELETE", uri, @context, headers: headers, timeout: 5.seconds)
  rescue ex : Error
    # Servers may refuse to end sessions.
    Log.debug { "#{@context}: cannot end the session: #{ex.message}" }
  end

  private def negotiate : Nil
    @modern = true
    id = next_id
    answer = begin
      post(id, encode("server/discover", Message.new, id), "server/discover", Message.new, nil, CONNECT_TIMEOUT)[0]
    rescue ex : HTTPError
      raise ex if ex.status >= 500 || CONCLUSIVE.includes?(ex.status)
      error_message(ex)
    end
    return if answer && modern_answer?(answer)
    @modern = false
    handshake
  end

  private def handshake : Nil
    @session = nil
    @version = LEGACY[0]
    id = next_id
    begin
      answer, headers = post(id, encode("initialize", handshake_params, id), "initialize", Message.new, nil, CONNECT_TIMEOUT)
    rescue ex : HTTPError
      raise ex unless ex.status.in?(400, 404, 405)
      raise TransportError.new("#{@context}: no Streamable HTTP endpoint; the older HTTP+SSE transport is not supported (#{ex.message})", ex)
    end
    @version = negotiated(answer || raise InvalidResponse.new("#{@context}: no answer to initialize"))
    @session = headers["Mcp-Session-Id"]?
    post(nil, encode("notifications/initialized", Message.new), "notifications/initialized", Message.new, nil, CONNECT_TIMEOUT)
  end

  private def exchange(method : String, params : Message, headers : ::HTTP::Headers?) : Message
    id = next_id
    answer = begin
      post(id, encode(method, params, id), method, params, headers, CALL_TIMEOUT)[0]
    rescue ex : HTTPError
      error = error_message(ex)
      raise ex if error.nil? || (ex.status == 404 && @session)
      error
    end
    result(answer || raise InvalidResponse.new("#{@context}: no answer to #{method}"))
  end

  # Returns the JSON-RPC error in the body, if there is one.
  private def error_message(error : HTTPError) : Message?
    message = JSON.parse(error.body).as_h?
    message if message.try(&.["error"]?).try(&.as_h?)
  rescue JSON::ParseException
  end

  # Returns the answer to the request *id*, and the headers it came with.
  private def post(id : Int64?, message : String, method : String, params : Message, extra : ::HTTP::Headers?,
                   timeout : Time::Span) : {Message?, ::HTTP::Headers}
    uri, headers = prepare(method, params, extra)
    headers["Content-Type"] = "application/json"
    headers["Accept"] = "application/json, text/event-stream"
    stream = Transport.open("POST", uri, @context, headers: headers, body: message, timeout: timeout, idle: timeout, compress: false)
    begin
      stream.check
      return {nil, stream.headers} unless id
      case type = stream.media_type
      when "text/event-stream" then {follow(stream, id, timeout), stream.headers}
      when "application/json"  then {find(JSON.parse(stream.text), id), stream.headers}
      else
        raise InvalidResponse.new("#{@context}: expected JSON or an event stream but got #{type.presence || "no content type"}")
      end
    rescue ex : JSON::ParseException
      raise InvalidResponse.new("#{@context}: invalid JSON: #{ex.message}", ex)
    ensure
      stream.close
    end
  end

  private def prepare(method : String?, params : Message, extra : ::HTTP::Headers?) : {URI, ::HTTP::Headers}
    headers = ::HTTP::Headers.new
    query = URI::Params.new
    @authorize.call(headers, query)
    headers["MCP-Protocol-Version"] = @version unless method == "initialize"
    @session.try { |session| Request.set_header(headers, "Mcp-Session-Id", session) }
    if modern? && method
      headers["Mcp-Method"] = method
      name = (params["name"]? || params["uri"]?).try(&.as_s?)
      headers["Mcp-Name"] = ParameterHeaders.encode(name) if name
      extra.try { |values| headers.merge!(values) }
    end
    {Request.add_query(@uri, query), headers}
  end

  # Reads events until the answer arrives; the server may keep the stream open after it.
  #
  # Older servers may drop the connection on purpose and expect to be asked again.
  private def follow(stream : Transport::Stream, id : Int64, timeout : Time::Span) : Message
    current = stream
    last_id = nil
    delay = 1.second
    resumes = 0
    loop do
      events = EventStream.new(current.body)
      failure = nil
      begin
        while event = events.next?
          event.id.try { |value| last_id = value }
          event.retry.try { |span| delay = span }
          # An empty event only announces an id.
          data = event.data.presence || next
          answer = find(JSON.parse(data), id)
          return answer if answer
        end
      rescue ex : IO::Error | OpenSSL::Error
        failure = ex
      end

      if modern? || last_id.presence.nil? || resumes >= MAX_RESUMES
        raise TransportError.new("#{@context}: connection lost before the answer", failure)
      end
      current.close
      resumes += 1
      sleep delay.clamp(Time::Span.zero, MAX_DELAY)
      current = resume(last_id.to_s, timeout)
    end
  ensure
    current.try(&.close)
  end

  private def resume(last_id : String, timeout : Time::Span) : Transport::Stream
    uri, headers = prepare(nil, Message.new, nil)
    headers["Accept"] = "text/event-stream"
    Request.set_header(headers, "Last-Event-ID", last_id)
    stream = Transport.open("GET", uri, @context, headers: headers, timeout: timeout, idle: timeout, compress: false)
    begin
      stream.check
      return stream if stream.media_type == "text/event-stream"
      raise InvalidResponse.new("#{@context}: cannot resume the event stream")
    rescue ex
      stream.close
      raise ex
    end
  end

  # Returns the answer to *id* in *document*, and answers requests of the server.
  private def find(document : JSON::Any, id : Int64) : Message?
    found = nil
    (document.as_a? || [document]).each do |any|
      message = any.as_h? || next
      if message.has_key?("method")
        reply(message).try { |answer| post(nil, answer, "", Message.new, nil, CONNECT_TIMEOUT) }
      elsif message["id"]?.try(&.as_i64?) == id || (message.has_key?("error") && message["id"]?.try(&.raw).nil?)
        found = message
      end
    end
    found
  end
end
