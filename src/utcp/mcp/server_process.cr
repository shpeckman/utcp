# :nodoc:
#
# Runs a server that exchanges messages, one per line, over its standard input and output.
class UTCP::MCP::ServerProcess
  alias Message = Connection::Message

  MAX_MESSAGE_SIZE = 64 * 1024 * 1024
  WRITE_TIMEOUT    = 30.seconds

  # How long to wait for an exit before the next, less polite way to ask.
  GRACE = 2.seconds

  private MAX_ERRORS = 2000
  # Shorter than `GRACE`: a child of the server may keep the error output open.
  private DRAIN = 1.second

  getter? closed : Bool = false
  @errors = ""

  # The block answers requests of the server.
  def initialize(server : Server, root : Path, &@reply : Message -> String?)
    @pending = {} of Int64 => Channel(Message?)
    @lock = Mutex.new
    @writing = Mutex.new
    @exited = Channel(Nil).new
    @drained = Channel(Nil).new
    @process = ServerProcess.start(server, root)
    @process.input.write_timeout = WRITE_TIMEOUT
    spawn read_errors
    spawn read_messages
  end

  protected def self.start(server : Server, root : Path) : ::Process
    directory = server.cwd.try { |path| root.join(path) } || root
    environment = Environment.build(server.env)
    command = server.command || ""
    program = ::Process.find_executable(command, environment["PATH"]?, directory)
    raise ConfigurationError.new("Cannot find the program #{command.inspect} of an MCP server") unless program
    begin
      ::Process.new(program, server.args, env: environment, clear_env: true, chdir: directory,
        input: :pipe, output: :pipe, error: :pipe)
    rescue ex : IO::Error | RuntimeError
      raise TransportError.new("Cannot start MCP server #{command}: #{ex.message}", ex)
    end
  end

  # Sends the request *id*. The channel receives its answer, or `nil` if the server exits.
  def post(id : Int64, message : String) : Channel(Message?)
    channel = Channel(Message?).new(1)
    accepted = @lock.synchronize do
      @pending[id] = channel unless @closed
    end
    return channel if accepted && notify(message)
    channel.send(nil) if !accepted || forget(id)
    channel
  end

  # Sends a message without an answer. Returns whether that worked.
  def notify(message : String) : Bool
    @writing.synchronize do
      @process.input << message << '\n'
      @process.input.flush
    end
    true
  rescue IO::Error
    false
  end

  # Stops waiting for the answer to the request *id*. Returns whether it was still awaited.
  def forget(id : Int64) : Bool
    !@lock.synchronize { @pending.delete(id) }.nil?
  end

  # Returns an error with what the server printed last, which explains why it exited.
  def exit_error : TransportError
    select
    when @drained.receive?
    when timeout(GRACE)
    end
    errors = @errors.strip
    TransportError.new("MCP server exited#{": #{errors}" unless errors.empty?}")
  end

  # Closing the input asks the server to exit; signals follow if it does not.
  def close : Nil
    @closed = true
    @process.input.close rescue nil
    return if exited?
    signal(:term)
    return if exited?
    signal(:kill)
    # A child of the server may still hold the output open.
    @process.output.close rescue nil
    exited?
  end

  private def exited? : Bool
    select
    when @exited.receive? then true
    when timeout(GRACE) then false
    end
  end

  private def signal(signal : Signal) : Nil
    @process.signal(signal)
  rescue RuntimeError
  end

  private def read_messages : Nil
    output = @process.output
    while line = output.gets('\n', MAX_MESSAGE_SIZE, chomp: true)
      if line.bytesize >= MAX_MESSAGE_SIZE - 1
        Log.error { "MCP server sent a message over #{MAX_MESSAGE_SIZE} bytes" }
        break
      end
      receive(line)
    end
  rescue IO::Error
  ensure
    pending = @lock.synchronize do
      @closed = true
      @pending.values.tap { @pending.clear }
    end
    pending.each(&.send(nil))
    @process.input.close rescue nil
    # `Process#wait` closes the error output, which may hold the reason for the exit.
    select
    when @drained.receive?
    when timeout(DRAIN)
    end
    @process.wait
    @exited.close
  end

  private def receive(line : String) : Nil
    document = JSON.parse(line.scrub)
    # Version 2025-03-26 allows batches.
    messages = document.as_a? || [document]
    messages.each do |any|
      message = any.as_h? || next
      if message.has_key?("method")
        @reply.call(message).try { |answer| spawn { notify(answer) } }
      elsif id = message["id"]?.try(&.as_i64?)
        @lock.synchronize { @pending.delete(id) }.try(&.send(message))
      end
    end
  rescue JSON::ParseException
    Log.debug { "MCP server printed something that is no message: #{line[0, 200]}" }
  end

  private def read_errors : Nil
    while line = @process.error.gets('\n', 4096)
      Log.debug { "MCP server: #{line.chomp}" }
      errors = @errors + line.scrub
      @errors = errors.size > MAX_ERRORS ? errors[-MAX_ERRORS..] : errors
    end
  rescue IO::Error
  ensure
    @drained.close
  end
end
