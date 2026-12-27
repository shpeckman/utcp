# :nodoc:
#
# Turns call templates and arguments into requests, for every protocol based on HTTP.
module UTCP::Request
  private PLACEHOLDER = /\{([^{}]+)\}/

  record Prepared, uri : URI, headers : ::HTTP::Headers, body : String?

  # Places each argument in the headers, the body, the URL or the query, in this order.
  def self.prepare(options : HTTP | SSE, arguments : Hash(String, JSON::Any), context : String,
                   authenticator : Authenticator, content_type : String) : Prepared
    arguments = arguments.dup
    headers = headers(options.headers)
    options.header_fields.try &.each do |name|
      next unless value = arguments.delete(name)
      Guarded::HTTP.set_header(headers, name, text(value)) unless value.raw.nil?
    end
    body = options.body_field.try { |name| arguments.delete(name) }
    body = nil if body.try(&.raw.nil?)

    uri = Guarded::URL.parse(expand(options.url, arguments))
    # Checked before any token is fetched for the request.
    Guarded::URL.ensure_secure(uri, context)
    Guarded::URL.ensure_loopback_declared(options.url, uri, context)

    query = URI::Params.new
    arguments.each { |name, value| add_parameter(query, name, value) }
    authenticator.apply(options.auth, headers, query)

    payload = nil
    if body
      headers["Content-Type"] ||= content_type
      payload = encode(body, headers["Content-Type"])
    end
    Prepared.new(Guarded::URL.add_query(uri, query), headers, payload)
  end

  # Fetches the document that a manual's call template points to.
  def self.discover(options : HTTP | SSE, method : String, template : CallTemplate, client : Client, authenticator : Authenticator) : Manual
    context = "Discovery"
    headers, query = headers(options.headers), URI::Params.new
    uri = Guarded::URL.parse(options.url)
    Guarded::URL.ensure_secure(uri, context)
    authenticator.apply(options.auth, headers, query)
    response = Guarded::HTTP.request(method, Guarded::URL.add_query(uri, query), context, headers: headers, timeout: 10.seconds)

    # Judged by where it came from in the end: a local URL may redirect to a remote one.
    manual = Document.manual(response.body, source_url: response.uri.to_s, auth_tools: template.raw["auth_tools"]?)
    Guard.reject_remote_loopback(response.uri, manual, client)
    manual
  end

  def self.headers(values : Hash(String, String)?) : ::HTTP::Headers
    headers = ::HTTP::Headers.new
    values.try &.each { |name, value| Guarded::HTTP.set_header(headers, name, value) }
    headers
  end

  def self.text(value : JSON::Any) : String
    value.as_s? || value.to_json
  end

  def self.json?(type : String) : Bool
    type == "application/json" || type.ends_with?("+json")
  end

  # Removes the arguments it uses.
  private def self.expand(url : String, arguments : Hash(String, JSON::Any)) : String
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

  private def self.dot_segments?(url : String) : Bool
    url.partition(/[?#]/)[0].split('/').any? { |segment| segment == "." || segment == ".." }
  end

  # Lists repeat the parameter, the default of OpenAPI.
  private def self.add_parameter(params : URI::Params, name : String, value : JSON::Any) : Nil
    case raw = value.raw
    when Nil   then nil
    when Array then raw.each { |item| params.add(name, text(item)) }
    else            params.add(name, text(value))
    end
  end

  private def self.encode(body : JSON::Any, content_type : String) : String
    type = Guarded::HTTP.media_type(content_type)
    return body.to_json if json?(type)
    if type == "application/x-www-form-urlencoded" && (fields = body.as_h?)
      params = URI::Params.new
      fields.each { |name, value| add_parameter(params, name, value) }
      return params.to_s
    end
    text(body)
  end
end
