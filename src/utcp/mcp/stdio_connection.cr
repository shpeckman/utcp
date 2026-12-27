# :nodoc:
class UTCP::MCP::StdioConnection < UTCP::MCP::Connection
  # Old servers may ignore a request before the handshake.
  PROBE_TIMEOUT = 5.seconds

  @process : ServerProcess

  def initialize(@server : Server, @root : Path)
    @process = start
    begin
      negotiate
    rescue ex
      close
      raise ex
    end
  end

  def closed? : Bool
    @process.closed?
  end

  def close : Nil
    @process.close
  end

  def request(method : String, params = Message.new, headers : ::HTTP::Headers? = nil) : Message
    id = next_id
    channel = @process.post(id, encode(method, params, id))
    select
    when answer = channel.receive
      result(answer || raise @process.exit_error)
    when timeout(CALL_TIMEOUT)
      @process.forget(id)
      @process.notify(encode("notifications/cancelled", Message{"requestId" => JSON::Any.new(id)}))
      raise TransportError.new("MCP server did not answer #{method} within #{CALL_TIMEOUT.total_seconds.to_i} seconds")
    end
  end

  private def start : ServerProcess
    ServerProcess.new(@server, @root) { |message| reply(message) }
  end

  private def negotiate : Nil
    id = next_id
    probe = @process.post(id, encode("server/discover", Message.new, id, modern: true))
    select
    when answer = probe.receive
      if answer.nil?
        # Some servers exit on anything before the handshake.
        @process.close
        @process = start
      elsif modern_answer?(answer)
        @modern = true
        return
      end
      probe = nil
    when timeout(PROBE_TIMEOUT)
      # Either old, or still starting: the first useful answer decides.
    end
    handshake(probe)
  end

  private def handshake(probe : Channel(Message?)?) : Nil
    id = next_id
    channel = @process.post(id, encode("initialize", handshake_params, id))
    never = Channel(Message?).new
    deadline = Time.instant + CONNECT_TIMEOUT
    loop do
      select
      when answer = channel.receive
        negotiated(answer || raise @process.exit_error)
        @process.notify(encode("notifications/initialized", Message.new))
        return
      when answer = (probe || never).receive
        raise @process.exit_error unless answer
        return @modern = true if modern_answer?(answer)
        probe = nil
      when timeout({deadline - Time.instant, Time::Span.zero}.max)
        raise TransportError.new("MCP server did not answer within #{CONNECT_TIMEOUT.total_seconds.to_i} seconds")
      end
    end
  end
end
