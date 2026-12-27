require "http/client"

# Points to a manual, an OpenAPI specification or a tool on an HTTP server.
#
# `{name}` in `#url` is replaced by the argument of that name. Arguments that are neither
# there, nor the body, nor headers are sent as query parameters. Only HTTPS is allowed,
# except for loopback hosts written in the URL itself.
struct UTCP::HTTP
  include JSON::Serializable

  enum Method
    GET
    POST
    PUT
    DELETE
    PATCH

    def to_json(json : JSON::Builder) : Nil
      json.string(to_s)
    end
  end

  getter call_template_type : String = "http"
  getter name : String?
  getter url : String
  getter http_method : Method = Method::GET
  getter content_type : String = "application/json"
  getter auth : Auth?

  # Returns the credentials for tools generated from an OpenAPI specification.
  getter auth_tools : Auth?
  getter headers : Hash(String, String)?

  # Returns the argument sent as the request body; `nil` sends none.
  @[JSON::Field(emit_null: true)]
  getter body_field : String? = "body"

  # Returns the arguments sent as headers.
  getter header_fields : Array(String)?
  getter allowed_communication_protocols : Array(String)?

  def initialize(@url : String, *, method : Method = Method::GET, @name = nil, @content_type = "application/json", @auth = nil,
                 @auth_tools = nil, @headers = nil, @body_field = "body", @header_fields = nil,
                 @allowed_communication_protocols = nil)
    @http_method = method
  end
end

require "./http/guard"
require "./http/transport"
require "./http/request"
require "./http/authenticator"
require "./http/event_stream"
require "./http/protocol"
