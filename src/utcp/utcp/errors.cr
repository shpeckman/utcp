# Base class of every error this library raises on purpose.
class UTCP::Error < Exception
end

# Raised when a configuration, call template or registration is unusable.
class UTCP::ConfigurationError < UTCP::Error
end

# Raised when a call template references a variable that has no value.
class UTCP::VariableNotFound < UTCP::ConfigurationError
  # Returns the full name to define, including the manual's prefix.
  getter name : String

  def initialize(@name : String)
    super("Variable #{@name} is not defined in the configuration, its loaders or the environment")
  end
end

# Raised when a document is neither a UTCP manual nor an OpenAPI specification.
class UTCP::InvalidManual < UTCP::Error
end

# Raised when no registered tool has the requested name.
class UTCP::ToolNotFound < UTCP::Error
end

# Raised when a manual does not allow the protocol of one of its tools.
class UTCP::ProtocolNotAllowed < UTCP::Error
end

# Raised before a call whose arguments do not fit the tool.
class UTCP::InvalidArguments < UTCP::Error
  # Returns the schema violations; empty when the call template itself lacks an argument.
  getter errors : Array(JSON::Schema::Error)

  def initialize(message : String, @errors = [] of JSON::Schema::Error)
    super(message)
  end
end

# Raised before a call when the tool's input schema cannot be used for validation.
class UTCP::InvalidToolSchema < UTCP::Error
end

# Raised when a request would cross a trust boundary, such as plain HTTP to a remote host.
class UTCP::SecurityError < UTCP::Error
end

# Raised when a tool or manual cannot be reached.
class UTCP::TransportError < UTCP::Error
end

# Raised when an MCP server reports that a tool failed, or refuses a request.
class UTCP::ToolError < UTCP::Error
  # Returns the JSON-RPC error code; `nil` when the tool itself failed.
  getter code : Int64?

  def initialize(message : String, @code : Int64? = nil)
    super(message)
  end
end

# Raised when a server answers in a way its protocol does not allow.
class UTCP::InvalidResponse < UTCP::Error
end

# Raised when a server answers with a status of 400 or above.
class UTCP::HTTPError < UTCP::TransportError
  getter status : Int32

  # Returns the whole response body.
  getter body : String

  def initialize(request : String, @status : Int32, @body : String)
    super("#{request} returned #{@status}: #{@body.size > 500 ? "#{@body[0, 500]}…" : @body}")
  end
end
