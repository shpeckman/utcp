# Points to a tool that answers with server-sent events, or to a manual on an HTTP server.
#
# Arguments are placed as for `HTTP`. The request is a POST when there is a body, else a GET.
# `Client#stream` yields each event as it arrives; `Client#call` returns all as an array.
struct UTCP::SSE
  include JSON::Serializable

  getter call_template_type : String = "sse"
  getter name : String?
  getter url : String

  # Returns the only type of event to pass on; `nil` passes on all.
  getter event_type : String?

  # Returns whether to resume a lost connection. Requests with a body are never repeated.
  getter? reconnect : Bool = true

  # Returns the milliseconds to wait before resuming, unless the server names another time.
  getter retry_timeout : Int64 = 30_000_i64
  getter auth : Auth?
  getter headers : Hash(String, String)?

  # Returns the argument sent as the request body.
  getter body_field : String?

  # Returns the arguments sent as headers.
  getter header_fields : Array(String)?
  getter allowed_communication_protocols : Array(String)?

  def initialize(@url : String, *, @name = nil, @event_type = nil, @reconnect = true, @retry_timeout = 30_000_i64, @auth = nil,
                 @headers = nil, @body_field = nil, @header_fields = nil, @allowed_communication_protocols = nil)
  end
end

# :nodoc:
class UTCP::SSEProtocol < UTCP::Protocol
  MAX_RECONNECTS = 5
  MAX_DELAY      = 60.seconds

  @authenticator = Authenticator.new

  def discover(template : CallTemplate, client : Client) : Manual
    Request.discover(template.options(SSE), "GET", template, client, @authenticator)
  end

  def call(tool : Tool, template : CallTemplate, arguments : Hash(String, JSON::Any), client : Client) : JSON::Any
    events = [] of JSON::Any
    size = 0
    each_event(tool, template, arguments) do |data|
      size += data.bytesize
      if size > Guarded::HTTP::MAX_RESPONSE_SIZE
        raise TransportError.new("Events of #{tool.name} exceed #{Guarded::HTTP::MAX_RESPONSE_SIZE} bytes; use Client#stream")
      end
      events << parse(data)
    end
    JSON::Any.new(events)
  end

  def stream(tool : Tool, template : CallTemplate, arguments : Hash(String, JSON::Any), client : Client, & : JSON::Any ->) : Nil
    each_event(tool, template, arguments) { |data| yield parse(data) }
  end

  private def each_event(tool, template, arguments, & : String ->) : Nil
    sse = template.options(SSE)
    context = "Tool #{tool.name}"
    request = Request.prepare(sse, arguments, context, @authenticator, "application/json")
    resumable = sse.reconnect? && request.body.nil?
    delay = sse.retry_timeout.milliseconds
    last_id = nil
    reconnects = 0

    loop do
      begin
        connection = connect(request, context, last_id)
      rescue ex : TransportError
        # The first refusal is an answer; later ones are part of the outage.
        raise ex if reconnects == 0 || reconnects >= MAX_RECONNECTS
        reconnects += 1
        sleep delay.clamp(Time::Span.zero, MAX_DELAY)
        next
      end

      begin
        # How a server tells clients to stop reconnecting.
        return if connection.status == 204
        events = Guarded::EventStream.new(connection.body)
        loop do
          event = advance(events)
          case event
          in Nil then return
          in Exception
            if !resumable || reconnects >= MAX_RECONNECTS
              raise TransportError.new("#{context}: connection lost: #{event.message}", event)
            end
            break
          in Guarded::EventStream::Event
            event.id.try { |id| last_id = id }
            event.retry.try { |span| delay = span }
            data = event.data
            yield data if data && (sse.event_type.nil? || sse.event_type == event.type)
          end
        end
      ensure
        connection.close
      end
      reconnects += 1
      sleep delay.clamp(Time::Span.zero, MAX_DELAY)
    end
  end

  # Returns connection failures, to tell them from errors in the caller's block.
  private def advance(events : Guarded::EventStream) : Guarded::EventStream::Event | Exception | Nil
    events.next?
  rescue ex : IO::Error | OpenSSL::Error
    ex
  end

  private def connect(request : Request::Prepared, context : String, last_id : String?) : Guarded::HTTP::Stream
    headers = request.headers.dup
    headers["Accept"] = "text/event-stream"
    last_id.presence.try { |id| Guarded::HTTP.set_header(headers, "Last-Event-ID", id) }
    stream = Guarded::HTTP.open(request.body ? "POST" : "GET", request.uri, context, headers: headers, body: request.body, compress: false)
    begin
      stream.idle_timeout = 30.seconds
      stream.check
      unless stream.status == 204 || stream.media_type == "text/event-stream"
        raise InvalidResponse.new("#{context}: expected text/event-stream but got #{stream.media_type.presence || "no content type"}")
      end
      stream.idle_timeout = nil
      stream
    rescue ex
      stream.close
      raise ex
    end
  end

  private def parse(data : String) : JSON::Any
    JSON.parse(data)
  rescue JSON::ParseException
    JSON::Any.new(data)
  end
end

UTCP::Protocol.register("sse") { UTCP::SSEProtocol.new }
