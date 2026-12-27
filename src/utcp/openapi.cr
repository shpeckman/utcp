require "./openapi/schemas"
require "./openapi/converter"

module UTCP
  # Turns OpenAPI 2.0, 3.0 and 3.1 specifications into manuals.
  module OpenAPI
    # Returns `true` if *document* looks like an OpenAPI specification.
    def self.spec?(document : JSON::Any) : Bool
      hash = document.as_h? || return false
      {"openapi", "swagger", "paths"}.any? { |key| hash.has_key?(key) }
    end

    # Returns a manual with one HTTP tool for each operation in *document*.
    #
    # *source_url* is where the specification came from, for relative servers. *base_url*
    # replaces its servers. *auth_tools* are the credentials for operations that ask for
    # that kind; the others reference variables such as `${API_KEY_0}`, one per scheme.
    #
    # Operations that need a multipart body, a cookie or another file are left out.
    def self.convert(document : JSON::Any, *, source_url : String? = nil, base_url : String? = nil,
                     auth_tools : Auth | JSON::Any | Nil = nil) : Manual
      auth_tools = Auth.from_json(auth_tools.to_json) if auth_tools.is_a?(JSON::Any) && auth_tools.raw
      Converter.new(document, source_url, base_url, auth_tools.as?(Auth)).manual
    rescue ex : JSON::ParseException
      raise ConfigurationError.new("Invalid auth_tools: #{ex.message.to_s.lines.first?}", ex)
    end
  end
end
