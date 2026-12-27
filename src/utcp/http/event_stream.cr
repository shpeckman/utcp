# :nodoc:
#
# Reads server-sent events. Lines may end in CR, LF or CRLF, wherever reads split them.
class UTCP::EventStream
  MAX_EVENT_SIZE = 16 * 1024 * 1024

  private BOM = Bytes[0xEF, 0xBB, 0xBF]

  # *data* is `nil` for blocks that only set *id* or *retry*.
  record Event, type : String, data : String?, id : String?, retry : Time::Span?

  @buffer = Bytes.new(8192)
  @unread = Bytes.empty
  @line = IO::Memory.new
  @after_cr = false
  @first = true

  def initialize(@io : IO)
  end

  # Returns the next event, or `nil` at the end. An event cut off by the end is dropped.
  #
  # Raises `IO::Error` or `OpenSSL::Error` when the connection breaks.
  def next? : Event?
    type = id = pause = data = nil
    size = 0
    while line = read_line(MAX_EVENT_SIZE - size)
      size += line.bytesize
      if line.empty?
        return Event.new(type.presence || "message", data.try(&.to_s), id, pause) if data || id || pause
        type = nil
        size = 0
        next
      end

      field, _, value = line.partition(':')
      value = value.lchop(' ')
      case field
      when "event" then type = value
      when "data"
        data ? (data << '\n') : (data = String::Builder.new)
        data << value
      when "id"    then id = value unless value.includes?('\0')
      when "retry" then pause = value.to_i64.milliseconds if value.matches?(/\A[0-9]{1,15}\z/)
      end
    end
  end

  private def read_line(limit : Int32) : String?
    @line.clear
    loop do
      if @unread.empty?
        count = @io.read(@buffer)
        return if count == 0
        @unread = @buffer[0, count]
      end
      if @after_cr
        @after_cr = false
        if @unread[0] === '\n'
          @unread += 1
          next
        end
      end

      stop = @unread.index { |byte| byte === '\n' || byte === '\r' }
      @line.write(@unread[0, stop || @unread.size])
      raise TransportError.new("Server-sent event exceeds #{MAX_EVENT_SIZE} bytes") if @line.size > limit
      unless stop
        @unread = Bytes.empty
        next
      end
      @after_cr = @unread[stop] === '\r'
      @unread += stop + 1
      return decode(@line.to_slice)
    end
  end

  private def decode(line : Bytes) : String
    line += 3 if @first && line.size >= 3 && line[0, 3] == BOM
    @first = false
    String.new(line).scrub
  end
end
