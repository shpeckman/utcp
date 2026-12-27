# :nodoc:
class UTCP::HTTPProtocol < UTCP::Protocol
  @authenticator = Authenticator.new

  def discover(template : CallTemplate, client : Client) : Manual
    http = template.options(HTTP)
    Request.discover(http, http.http_method.to_s, template, client, @authenticator)
  end

  def call(tool : Tool, template : CallTemplate, arguments : Hash(String, JSON::Any), client : Client) : JSON::Any
    http = template.options(HTTP)
    context = "Tool #{tool.name}"
    request = Request.prepare(http, arguments, context, @authenticator, http.content_type)
    result(Guarded::HTTP.request(http.http_method.to_s, request.uri, context, headers: request.headers, body: request.body))
  end

  private def result(response : Guarded::HTTP::Response) : JSON::Any
    return JSON::Any.new(response.body) unless Request.json?(Guarded::HTTP.media_type(response.content_type))
    return JSON::Any.new(nil) if response.body.blank?
    JSON.parse(response.body)
  rescue JSON::ParseException
    JSON::Any.new(response.body)
  end
end

UTCP::Protocol.register("http") { UTCP::HTTPProtocol.new }
