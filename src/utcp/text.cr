module UTCP
  # Holds a manual, an OpenAPI specification or a fixed result as text.
  #
  # Variables inside `#content` are not replaced; those of the tools it lists are, on each call.
  struct Text
    include JSON::Serializable

    getter call_template_type : String = "text"
    getter name : String?
    getter content : String

    # Returns the URL that replaces the servers of an OpenAPI specification.
    getter base_url : String?

    # Returns the credentials for tools generated from an OpenAPI specification.
    getter auth_tools : Auth?
    getter allowed_communication_protocols : Array(String)?

    def initialize(@content : String, *, @name = nil, @base_url = nil, @auth_tools = nil, @allowed_communication_protocols = nil)
    end
  end

  # :nodoc:
  class TextProtocol < Protocol
    def literal_fields : Enumerable(String)
      {"auth_tools", "content"}
    end

    def discover(template : CallTemplate, client : Client) : Manual
      text = options(template)
      Document.manual(text.content, base_url: text.base_url, auth_tools: template.raw["auth_tools"]?)
    end

    def call(tool : Tool, template : CallTemplate, arguments : Hash(String, JSON::Any), client : Client) : JSON::Any
      JSON::Any.new(options(template).content)
    end

    private def options(template : CallTemplate) : Text
      if template.raw.has_key?("file_path")
        raise ConfigurationError.new(%(Text call templates hold their content; use call_template_type "file" for file_path))
      end
      template.options(Text)
    end
  end

  Protocol.register("text") { TextProtocol.new }
end
