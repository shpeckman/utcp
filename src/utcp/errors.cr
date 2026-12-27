module UTCP
  # Base class of every error this library raises on purpose.
  class Error < Exception
  end

  # Raised when a configuration, call template or registration is unusable.
  class ConfigurationError < Error
  end

  # Raised when a call template references a variable that has no value.
  class VariableNotFound < ConfigurationError
    # Returns the full name to define, including the manual's prefix.
    getter name : String

    def initialize(@name : String)
      super("Variable #{@name} is not defined in the configuration, its loaders or the environment")
    end
  end

  # Raised when a document is neither a UTCP manual nor an OpenAPI specification.
  class InvalidManual < Error
  end

  # Raised when no registered tool has the requested name.
  class ToolNotFound < Error
  end

  # Raised when a manual does not allow the protocol of one of its tools.
  class ProtocolNotAllowed < Error
  end

  # Raised before a call whose arguments do not fit the tool.
  class InvalidArguments < Error
    # Returns the schema violations; empty when the call template itself lacks an argument.
    getter errors : Array(JSON::Schema::Error)

    def initialize(message : String, @errors = [] of JSON::Schema::Error)
      super(message)
    end
  end

  # Raised before a call when the tool's input schema cannot be used for validation.
  class InvalidToolSchema < Error
  end

  # Raised when a request would cross a trust boundary, such as plain HTTP to a remote host.
  class SecurityError < Error
  end

  # Raised when a tool or manual cannot be reached.
  class TransportError < Error
  end

  # Raised when a server answers with a status of 400 or above.
  class HTTPError < TransportError
    getter status : Int32

    # Returns the whole response body.
    getter body : String

    def initialize(request : String, @status : Int32, @body : String)
      super("#{request} returned #{@status}: #{@body.size > 500 ? "#{@body[0, 500]}…" : @body}")
    end
  end
end
