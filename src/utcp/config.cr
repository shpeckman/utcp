module UTCP
  # Configures a `Client`, in the format shared by all UTCP implementations.
  struct Config
    include JSON::Serializable

    # Returns the variables that call templates can reference.
    #
    # Those of a manual start with its name, underscores doubled: `${KEY}` in the manual
    # `my_api` is `my__api_KEY`.
    getter variables : Hash(String, String) = {} of String => String
    getter load_variables_from : Array(DotEnv) = [] of DotEnv
    getter manual_call_templates : Array(CallTemplate) = [] of CallTemplate
    getter tool_search_strategy : TagSearch = TagSearch.new

    @[JSON::Field(ignore_serialize: true)]
    @tool_repository : JSON::Any?
    @[JSON::Field(ignore_serialize: true)]
    @post_processing : Array(JSON::Any)?

    def initialize(*, @variables = {} of String => String, @load_variables_from = [] of DotEnv,
                   @manual_call_templates = [] of CallTemplate, @tool_search_strategy = TagSearch.new)
    end

    # Returns the configuration in the JSON file at *path*.
    #
    # Raises `ConfigurationError` when it cannot be read or asks for something unsupported.
    def self.load(path : String | Path) : Config
      ::File.open(path) { |file| from_json(file) }
    rescue ex : ::File::Error | JSON::ParseException | InvalidManual
      raise ConfigurationError.new("Cannot load #{path}: #{ex.message}", ex)
    end

    # Ignoring these would silently change what tools return.
    protected def after_initialize
      type = @tool_repository.try(&.as_h?).try(&.["tool_repository_type"]?).try(&.as_s?)
      raise ConfigurationError.new("Unknown tool repository #{type.inspect}") if type && type != "in_memory"
      raise ConfigurationError.new("post_processing is not supported") unless @post_processing.nil? || @post_processing.try(&.empty?)
    end
  end
end
