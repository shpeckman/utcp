module UTCP
  # Points to a local file with a manual, an OpenAPI specification or a fixed result.
  struct File
    include JSON::Serializable

    getter call_template_type : String = "file"
    getter name : String?

    # Returns the path, relative to `Client#root`.
    getter file_path : String

    # Returns the URL that replaces the servers of an OpenAPI specification.
    getter base_url : String?

    # Returns the credentials for tools generated from an OpenAPI specification.
    getter auth_tools : Auth?
    getter allowed_communication_protocols : Array(String)?

    def initialize(@file_path : String, *, @name = nil, @base_url = nil, @auth_tools = nil, @allowed_communication_protocols = nil)
    end
  end

  # :nodoc:
  class FileProtocol < Protocol
    def discover(template : CallTemplate, client : Client) : Manual
      file = template.options(File)
      Document.manual(read(file, client), base_url: file.base_url, auth_tools: template.raw["auth_tools"]?)
    end

    def call(tool : Tool, template : CallTemplate, arguments : Hash(String, JSON::Any), client : Client) : JSON::Any
      JSON::Any.new(read(template.options(File), client))
    end

    private def read(file : File, client : Client) : String
      ::File.read(client.root.join(file.file_path))
    rescue ex : ::File::Error
      raise TransportError.new(ex.message, ex)
    end
  end

  Protocol.register("file") { FileProtocol.new }
end
