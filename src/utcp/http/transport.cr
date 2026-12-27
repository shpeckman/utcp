module UTCP
  # :nodoc:
  #
  # Sends requests, checking every redirect like the first URL.
  module Transport
    MAX_REDIRECTS     = 5
    MAX_RESPONSE_SIZE = 64 * 1024 * 1024
    CONNECT_TIMEOUT   = 10.seconds
    REDIRECTS         = {301, 302, 303, 307, 308}

    # The only headers known to hold no credentials. Any other may, whatever its name.
    private PORTABLE_HEADERS = {"accept", "accept-language", "content-type", "user-agent"}

    record Response, status : Int32, content_type : String, body : String, uri : URI

    # Raises `HTTPError` for a status of 400 or above.
    def self.request(method : String, uri : URI, context : String, *, headers = ::HTTP::Headers.new,
                     body : String? = nil, timeout : Time::Span = 30.seconds) : Response
      Guard.ensure_secure(uri, context)
      (MAX_REDIRECTS + 1).times do
        response, location = exchange(method, uri, headers, body, timeout)
        unless location
          return response if response.status < 400
          raise HTTPError.new("#{method} #{Guard.describe(uri)}", response.status, response.body)
        end

        target = parse(location, uri)
        redirect = "#{context}, redirected by #{Guard.describe(uri)}"
        Guard.ensure_secure(target, redirect)
        if Guard.loopback?(target) && !Guard.loopback?(uri)
          raise SecurityError.new("#{redirect}: a remote server may not redirect to this machine")
        end
        if response.status == 303
          method, body = "GET", nil
          headers = headers.dup.tap(&.delete("Content-Type"))
        end
        unless Guard.same_origin?(uri, target)
          raise SecurityError.new("#{redirect}: refusing to send the request body to another origin") if body
          headers = portable(headers)
        end
        uri = target
      end
      raise TransportError.new("#{context}: more than #{MAX_REDIRECTS} redirects")
    end

    private def self.exchange(method, uri, headers, body, timeout) : {Response, String?}
      client = ::HTTP::Client.new(uri)
      client.connect_timeout = CONNECT_TIMEOUT
      client.read_timeout = timeout
      client.write_timeout = timeout
      client.exec(method, uri.request_target, headers.dup, body) do |response|
        location = response.headers["Location"]? if REDIRECTS.includes?(response.status_code)
        text = location ? "" : read(response, uri)
        {Response.new(response.status_code, response.headers["Content-Type"]? || "", text, uri), location}
      end
    rescue ex : IO::Error | OpenSSL::Error
      raise TransportError.new("#{method} #{Guard.describe(uri)} failed: #{ex.message}", ex)
    ensure
      client.try(&.close)
    end

    private def self.read(response : ::HTTP::Client::Response, uri : URI) : String
      return "" unless io = response.body_io?
      buffer = IO::Memory.new
      if IO.copy(io, buffer, MAX_RESPONSE_SIZE + 1) > MAX_RESPONSE_SIZE
        raise TransportError.new("Response of #{Guard.describe(uri)} exceeds #{MAX_RESPONSE_SIZE} bytes")
      end
      buffer.to_s.scrub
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
end
