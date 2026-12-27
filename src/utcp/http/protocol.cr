module UTCP
  # :nodoc:
  class HTTPProtocol < Protocol
    private record Token, value : String, expires_at : Time::Instant?

    # Tokens are renewed this long before they expire.
    private EXPIRY_MARGIN     = 30.seconds
    private DISCOVERY_TIMEOUT = 10.seconds
    private PLACEHOLDER       = /\{([^{}]+)\}/

    # Every part of the credentials identifies the token: another issuer, secret or scope
    # must not receive it.
    @tokens = {} of {String, String, String, String?} => Token
    @lock = Mutex.new

    def discover(template : CallTemplate, client : Client) : Manual
      http = template.options(HTTP)
      context = "Discovery"
      headers, query = headers(http), URI::Params.new
      uri = parse(http.url)
      Guard.ensure_secure(uri, context)
      authenticate(http.auth, headers, query)
      response = Transport.request(http.http_method.to_s, add_query(uri, query), context, headers: headers, timeout: DISCOVERY_TIMEOUT)

      # Judged by where it came from in the end: a local URL may redirect to a remote one.
      manual = Document.manual(response.body, source_url: response.uri.to_s, auth_tools: template.raw["auth_tools"]?)
      Guard.reject_remote_loopback(response.uri, manual)
      manual
    end

    def call(tool : Tool, template : CallTemplate, arguments : Hash(String, JSON::Any), client : Client) : JSON::Any
      http = template.options(HTTP)
      context = "Tool #{tool.name}"
      arguments = arguments.dup
      headers = headers(http)
      http.header_fields.try &.each do |name|
        next unless value = arguments.delete(name)
        set_header(headers, name, text(value)) unless value.raw.nil?
      end
      body = http.body_field.try { |name| arguments.delete(name) }
      body = nil if body.try(&.raw.nil?)

      uri = parse(expand(http.url, arguments))
      # Checked before any token is fetched for the request.
      Guard.ensure_secure(uri, context)
      Guard.ensure_loopback_declared(http.url, uri, context)

      query = URI::Params.new
      arguments.each { |name, value| add_parameter(query, name, value) }
      authenticate(http.auth, headers, query)

      payload = nil
      if body
        headers["Content-Type"] ||= http.content_type
        payload = encode(body, headers["Content-Type"])
      end
      result(Transport.request(http.http_method.to_s, add_query(uri, query), context, headers: headers, body: payload))
    end

    private def result(response : Transport::Response) : JSON::Any
      type = media_type(response.content_type)
      return JSON::Any.new(response.body) unless json?(type)
      return JSON::Any.new(nil) if response.body.blank?
      JSON.parse(response.body)
    rescue JSON::ParseException
      JSON::Any.new(response.body)
    end

    private def headers(http : HTTP) : ::HTTP::Headers
      headers = ::HTTP::Headers.new
      http.headers.try &.each { |name, value| set_header(headers, name, value) }
      headers
    end

    private def set_header(headers : ::HTTP::Headers, name : String, value : String) : Nil
      headers[name] = value
    rescue ex : ArgumentError
      raise SecurityError.new("Header #{name.inspect} has an invalid name or value", ex)
    end

    private def authenticate(auth : Auth?, headers : ::HTTP::Headers, query : URI::Params) : Nil
      case auth
      when APIKeyAuth
        raise ConfigurationError.new("API key for #{auth.var_name} is empty") if auth.api_key.empty?
        case auth.location
        in .header? then set_header(headers, auth.var_name, auth.api_key)
        in .query?  then query[auth.var_name] = auth.api_key
        in .cookie?
          cookie = "#{auth.var_name}=#{auth.api_key}"
          set_header(headers, "Cookie", headers["Cookie"]?.try { |others| "#{others}; #{cookie}" } || cookie)
        end
      when BasicAuth
        headers["Authorization"] = basic(auth.username, auth.password)
      when OAuth2Auth
        set_header(headers, "Authorization", "Bearer #{token(auth)}")
      end
    end

    private def basic(username : String, password : String) : String
      "Basic #{Base64.strict_encode("#{username}:#{password}")}"
    end

    private def token(auth : OAuth2Auth) : String
      key = {auth.token_url, auth.client_id, auth.client_secret, auth.scope}
      @lock.synchronize do
        token = @tokens[key]?
        if token.nil? || token.expires_at.try { |time| time <= Time.instant }
          token = @tokens[key] = fetch_token(auth)
        end
        token.value
      end
    end

    # Servers accept client credentials in the body, in a header, or both.
    private def fetch_token(auth : OAuth2Auth) : Token
      uri = parse(auth.token_url)
      form = URI::Params{"grant_type" => "client_credentials"}
      auth.scope.try { |scope| form["scope"] = scope unless scope.empty? }
      headers = ::HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded", "Accept" => "application/json"}
      begin
        with_secret = URI::Params.parse(form.to_s)
        with_secret["client_id"] = auth.client_id
        with_secret["client_secret"] = auth.client_secret
        request_token(uri, headers, with_secret)
      rescue HTTPError
        headers["Authorization"] = basic(auth.client_id, auth.client_secret)
        request_token(uri, headers, form)
      end
    end

    private def request_token(uri : URI, headers : ::HTTP::Headers, form : URI::Params) : Token
      now = Time.instant
      response = Transport.request("POST", uri, "OAuth2 token", headers: headers, body: form.to_s)
      answer = JSON.parse(response.body).as_h?
      value = answer.try(&.["access_token"]?).try(&.as_s?)
      raise TransportError.new("#{Guard.describe(uri)} returned no access_token") unless value
      seconds = answer.try(&.["expires_in"]?).try { |any| any.as_i64? || any.as_s?.try(&.to_i64?) }
      # Without a lifetime the token is kept, as the reference implementation does.
      Token.new(value, seconds.try { |count| now + count.clamp(0, 31_536_000).seconds - EXPIRY_MARGIN })
    rescue ex : JSON::ParseException
      raise TransportError.new("#{Guard.describe(uri)} returned an invalid token response", ex)
    end

    # Removes the arguments it uses.
    private def expand(url : String, arguments : Hash(String, JSON::Any)) : String
      used = [] of String
      result = url.gsub(PLACEHOLDER) do |_, match|
        name = match[1]
        value = arguments[name]?.try { |any| text(any) unless any.raw.nil? }.presence
        raise InvalidArguments.new("Missing argument #{name.inspect} for the URL") unless value
        used << name
        # Encodes every reserved character, so a value stays within its part of the URL.
        URI.encode_www_form(value, space_to_plus: false)
      end
      # Dots need no encoding, but servers and proxies resolve such segments.
      if dot_segments?(result) && !dot_segments?(url)
        raise SecurityError.new("Arguments may not add . or .. segments to the URL")
      end
      used.each { |name| arguments.delete(name) }
      result
    end

    private def dot_segments?(url : String) : Bool
      url.partition(/[?#]/)[0].split('/').any? { |segment| segment == "." || segment == ".." }
    end

    private def parse(url : String) : URI
      URI.parse(url)
    rescue ex : URI::Error
      raise ConfigurationError.new("Invalid URL #{url.partition('?')[0].inspect}", ex)
    end

    private def add_query(uri : URI, params : URI::Params) : URI
      return uri if params.empty?
      uri = uri.dup
      uri.query = {uri.query.presence, params.to_s}.reject(Nil).join('&')
      uri
    end

    # Lists repeat the parameter, the default of OpenAPI.
    private def add_parameter(params : URI::Params, name : String, value : JSON::Any) : Nil
      case raw = value.raw
      when Nil   then nil
      when Array then raw.each { |item| params.add(name, text(item)) }
      else            params.add(name, text(value))
      end
    end

    private def text(value : JSON::Any) : String
      value.as_s? || value.to_json
    end

    private def encode(body : JSON::Any, content_type : String) : String
      type = media_type(content_type)
      return body.to_json if json?(type)
      if type == "application/x-www-form-urlencoded" && (fields = body.as_h?)
        params = URI::Params.new
        fields.each { |name, value| add_parameter(params, name, value) }
        return params.to_s
      end
      text(body)
    end

    private def media_type(content_type : String) : String
      content_type.partition(';')[0].strip.downcase
    end

    private def json?(type : String) : Bool
      type == "application/json" || type.ends_with?("+json")
    end
  end

  Protocol.register("http") { HTTPProtocol.new }
end
