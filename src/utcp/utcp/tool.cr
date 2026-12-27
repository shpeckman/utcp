# Describes one callable tool.
#
# ```
# struct WeatherArgs
#   include JSON::Serializable
#   getter location : String
# end
#
# UTCP::Tool.new("get_weather", inputs: WeatherArgs, via: UTCP::HTTP.new("https://example.com/weather"))
# ```
class UTCP::Tool
  include JSON::Serializable

  # Returns the name, prefixed with the manual's name once registered.
  getter name : String
  getter description : String = ""

  # Returns the JSON Schema of the arguments.
  getter inputs : JSON::Any = Schemas::ANY

  # Returns the JSON Schema of the result.
  getter outputs : JSON::Any = Schemas::ANY
  getter tags : Array(String) = [] of String

  # Returns the typical response size in bytes.
  getter average_response_size : Int64?

  @[JSON::Field(key: "tool_call_template")]
  getter call_template : CallTemplate

  @[JSON::Field(ignore: true)]
  @validator : JSON::Schema::Validator?

  # Creates a tool called through *via*, a `CallTemplate` or options such as an `HTTP`.
  #
  # *inputs* and *outputs* are a JSON Schema, or a type to generate one from.
  def initialize(@name : String, *, via, inputs = nil, outputs = nil, @description : String = "",
                 @tags : Array(String) = [] of String, @average_response_size : Int64? = nil)
    @call_template = CallTemplate.from(via)
    @inputs = Schemas.from(inputs)
    @outputs = Schemas.from(outputs)
  end

  # Returns the ways *arguments* violate `#inputs`; empty when they fit.
  #
  # Raises `InvalidToolSchema` when `#inputs` is not a usable schema.
  def validate(arguments : JSON::Any) : Array(JSON::Schema::Error)
    validator.validate(arguments)
  rescue ex : JSON::Schema::InvalidSchemaError | JSON::Schema::LimitError
    raise InvalidToolSchema.new("Cannot validate arguments of #{@name}: #{ex.message}", ex)
  end

  # Returns a copy named *name*.
  def rename(name : String) : Tool
    dup.tap(&.name = name)
  end

  # :nodoc:
  def with(call_template : CallTemplate) : Tool
    dup.tap(&.call_template = call_template)
  end

  protected def call_template=(@call_template : CallTemplate)
  end

  protected def name=(@name : String)
  end

  private def validator : JSON::Schema::Validator
    @validator ||= begin
      schema = Schemas.compact(@inputs)
      begin
        JSON::Schema::Validator.new(schema)
      rescue JSON::Schema::InvalidSchemaError
        # Patterns are written for JavaScript and may not compile here. The tool still
        # checks them itself. Any other defect raises again.
        JSON::Schema::Validator.new(schema, check_patterns: false)
      end
    end
  end
end
