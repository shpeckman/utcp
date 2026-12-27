require "openssl"
require "socket"

# :nodoc:
#
# Sends requests, checking every redirect like the first URL.
module UTCP::Transport
  MAX_REDIRECTS     = 5
  MAX_RESPONSE_SIZE = 64 * 1024 * 1024
  CONNECT_TIMEOUT   = 10.seconds
  REDIRECTS         = {301, 302, 303, 307, 308}

  # The only headers known to hold no credentials. Any other may, whatever its name.
  private PORTABLE_HEADERS = {"accept", "accept-encoding", "accept-language", "content-type", "user-agent"}

  record Response, status : Int32, content_type : String, body : String, uri : URI

  # Returns the whole response. Raises `HTTPError` for a status of 400 or above.
  def self.request(method : String, uri : URI, context : String, *, headers = ::HTTP::Headers.new,
                   body : String? = nil, timeout : Time::Span = 30.seconds) : Response
    stream = open(method, uri, context, headers: headers, body: body, timeout: timeout, idle: timeout)
    begin
      stream.check
      Response.new(stream.status, stream.headers["Content-Type"]? || "", stream.text, stream.uri)
    ensure
      stream.close
    end
  end

  # Returns the response with its body unread, whatever the status. The caller closes it.
  #
  # *timeout* applies until the headers arrive, *idle* to each read of the body after that.
  def self.open(method : String, uri : URI, context : String, *, headers = ::HTTP::Headers.new, body : String? = nil,
                timeout : Time::Span = 30.seconds, idle : Time::Span? = nil, compress : Bool = true) : Stream
    Guard.ensure_secure(uri, context)
    headers = headers.dup
    headers["Accept-Encoding"] ||= compress ? COMPRESSION : "identity"
    (MAX_REDIRECTS + 1).times do
      stream = exchange(method, uri, headers, body, timeout)
      location = stream.headers["Location"]? if REDIRECTS.includes?(stream.status)
      unless location
        stream.idle_timeout = idle
        return stream
      end
      stream.close

      target = parse(location, uri)
      redirect = "#{context}, redirected by #{Guard.describe(uri)}"
      Guard.ensure_secure(target, redirect)
      if Guard.loopback?(target) && !Guard.loopback?(uri)
        raise SecurityError.new("#{redirect}: a remote server may not redirect to this machine")
      end
      if stream.status == 303
        method, body = "GET", nil
        headers.delete("Content-Type")
      end
      unless Guard.same_origin?(uri, target)
        raise SecurityError.new("#{redirect}: refusing to send the request body to another origin") if body
        headers = portable(headers)
      end
      uri = target
    end
    raise TransportError.new("#{context}: more than #{MAX_REDIRECTS} redirects")
  end

  private COMPRESSION = {{ flag?(:without_zlib) ? "identity" : "gzip, deflate" }}

  # Uses its own socket, as `HTTP::Client` cannot change timeouts once connected.
  private def self.exchange(method, uri, headers, body, timeout) : Stream
    tcp = nil
    secure = uri.scheme.try(&.downcase) == "https"
    host = uri.hostname || ""
    tcp = TCPSocket.new(host, uri.port || (secure ? 443 : 80), connect_timeout: CONNECT_TIMEOUT)
    tcp.read_timeout = timeout
    tcp.write_timeout = timeout
    tcp.sync = false
    io = secure ? OpenSSL::SSL::Socket::Client.new(tcp, sync_close: true, hostname: host.rchop('.')) : tcp

    headers = headers.dup
    headers["Host"] = uri.port.try { |port| "#{uri.host}:#{port}" } || uri.host.to_s
    headers["User-Agent"] ||= "Crystal"
    headers["Connection"] = "close"
    ::HTTP::Request.new(method, uri.request_target, headers, body).to_io(io)
    io.flush
    Stream.new(method, uri, tcp, io, receive(io))
  rescue ex
    tcp.try(&.close) rescue nil
    raise TransportError.new("#{method} #{Guard.describe(uri)} failed: #{ex.message}", ex)
  end

  private def self.receive(io : IO) : ::HTTP::Client::Response
    loop do
      response = ::HTTP::Client::Response.from_io?(io) { |answer| break answer }
      raise IO::EOFError.new("the server closed the connection") unless response
      # Interim answers, such as 103 Early Hints, precede the real one.
      return response unless response.status.informational?
    end
  end

  private def self.parse(location : String, base : URI) : URI
    base.resolve(location)
  rescue ex : URI::Error
    raise TransportError.new("#{Guard.describe(base)} redirected to an invalid URL", ex)
  end

  private def self.portable(headers : ::HTTP::Headers) : ::HTTP::Headers
    result = ::HTTP::Headers.new
    headers.each { |name, values| result[name] = values if PORTABLE_HEADERS.includes?(name.downcase) }
    result
  end
end

# :nodoc:
#
# An open response.
class UTCP::Transport::Stream
  getter status : Int32
  getter headers : ::HTTP::Headers
  getter body : IO

  # Returns the URL that answered, after redirects.
  getter uri : URI

  def initialize(@method : String, @uri, @socket : TCPSocket, @io : IO, response : ::HTTP::Client::Response)
    @status = response.status_code
    @headers = response.headers
    @body = response.body_io? || IO::Memory.new
  end

  def idle_timeout=(span : Time::Span?)
    @socket.read_timeout = span
  end

  def media_type : String
    Request.media_type(@headers["Content-Type"]? || "")
  end

  # Raises `HTTPError` for a status of 400 or above.
  def check : Nil
    raise HTTPError.new("#{@method} #{Guard.describe(@uri)}", @status, text) if @status >= 400
  end

  # Reads the whole body.
  def text : String
    buffer = IO::Memory.new
    if IO.copy(@body, buffer, MAX_RESPONSE_SIZE + 1) > MAX_RESPONSE_SIZE
      raise TransportError.new("Response of #{Guard.describe(@uri)} exceeds #{MAX_RESPONSE_SIZE} bytes")
    end
    buffer.to_s.scrub
  rescue ex : IO::Error | OpenSSL::Error | Compress::Deflate::Error | Compress::Gzip::Error
    raise TransportError.new("#{@method} #{Guard.describe(@uri)} failed: #{ex.message}", ex)
  end

  # Drops the connection without reading the rest, which may never end.
  def close : Nil
    @socket.close
  rescue IO::Error
  end
end
