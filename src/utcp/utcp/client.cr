# Finds and calls the tools of registered manuals.
#
# ```
# client = UTCP::Client.new
# client.register(UTCP::HTTP.new("https://example.com/utcp"), name: "weather")
# client.call("weather.get_weather", {location: "Oslo"})
# ```
class UTCP::Client
  # Describes the outcome of registering a manual.
  record Registration,
    # The name that prefixes the tools.
    name : String,
    tools : Array(Tool),
    # The tools left out, with the reason.
    rejected : Array({Tool, String})

  private record Entry, template : CallTemplate, tools : Hash(String, Tool)

  # Returns the directory that relative paths start from.
  getter root : Path

  # Returns why manuals of the configuration are missing, by name.
  getter failures = {} of String => Exception

  @search : TagSearch
  @variables : Variables

  # Creates a client and registers the manuals of *config*, all at once.
  #
  # *config* is a `Config`, or the path of a JSON file with one.
  # Manuals that cannot be loaded are logged and listed in `#failures`. Raises
  # `ConfigurationError` when the configuration itself is at fault. Without *validate*,
  # arguments are sent to tools unchecked.
  def initialize(config : Config | String | Path = Config.new, *, @validate : Bool = true, root : String | Path = Dir.current)
    config = Config.load(config) unless config.is_a?(Config)
    @root = Path[root].expand
    @search = config.tool_search_strategy
    @variables = Variables.new(config.variables, config.load_variables_from, @root)
    @protocols = Protocol.create_all
    @entries = {} of String => Entry
    @registering = Set(String).new
    @lock = Mutex.new
    register_all(config.manual_call_templates)
  end

  # Loads the manual that *source*, a `CallTemplate` or options such as an `HTTP`, points to.
  #
  # Its tools are named `manual.tool`. Characters of *name* other than letters, digits and
  # underscores become underscores. Tools whose protocol the manual does not allow are
  # rejected; by default it only allows its own.
  def register(source, name : String? = nil) : Registration
    template = CallTemplate.from(source)
    name = (name || template.name || Random::Secure.hex(16)).gsub(/[^a-zA-Z0-9_]/, '_')
    raise ConfigurationError.new("Manual name is empty") if name.empty?
    if @lock.synchronize { @entries.has_key?(name) || !@registering.add?(name) }
      raise ConfigurationError.new("Manual #{name} is already registered")
    end
    begin
      load(template.with("name", JSON::Any.new(name)), name)
    rescue ex
      release(name)
      raise ex
    ensure
      @lock.synchronize { @registering.delete(name) }
    end
  end

  private def load(template : CallTemplate, name : String) : Registration
    protocol = protocol(template)
    resolved = @variables.resolve(template, name, protocol.literal_fields)
    manual = protocol.discover(resolved, self)

    tools = {} of String => Tool
    rejected = [] of {Tool, String}
    allowed = template.allowed_protocols
    manual.tools.each do |tool|
      # Tools reached like the manual itself must not keep the values of its variables.
      tool = tool.with(template) if tool.call_template.raw.same?(resolved.raw)
      tool = tool.rename("#{name}.#{tool.name}") unless tool.name.starts_with?("#{name}.")
      if !allowed.includes?(tool.call_template.type)
        rejected << {tool, "protocol #{tool.call_template.type} is not in allowed_communication_protocols"}
      elsif tools.has_key?(tool.name)
        rejected << {tool, "another tool has the same name"}
      else
        tools[tool.name] = tool
      end
    end
    rejected.each { |tool, reason| Log.warn { "Rejected tool #{tool.name}: #{reason}" } }

    @lock.synchronize { @entries[name] = Entry.new(template, tools) }
    Registration.new(name, tools.values, rejected)
  end

  # Removes a manual and its tools. Returns `false` when there is none named *name*.
  def deregister(name : String) : Bool
    return false unless @lock.synchronize { @entries.delete(name) }
    release(name)
    true
  end

  # Returns the tools of all registered manuals.
  def tools : Array(Tool)
    @lock.synchronize { @entries.values.flat_map(&.tools.values) }
  end

  def tool?(name : String) : Tool?
    find(name).try(&.[1])
  end

  # Returns up to *limit* tools, best match for *query* first, see `TagSearch#search`.
  def search(query : String, limit : Int32 = 10, tags : Enumerable(String)? = nil) : Array(Tool)
    @search.search(tools, query, limit, tags)
  end

  # Calls the tool *name* and returns its result; text is returned as a JSON string.
  #
  # *arguments* is anything that serializes to a JSON object. Raises `InvalidArguments`
  # when they do not fit the tool, before anything is sent.
  def call(name : String, arguments = NamedTuple.new) : JSON::Any
    prepare(name, arguments) do |protocol, tool, template, values|
      protocol.call(tool, template, values, self)
    end
  end

  # Calls the tool *name* and returns its result as *type*.
  #
  # ```
  # client.call("weather.get_weather", {location: "Oslo"}, as: Weather)
  # ```
  def call(name : String, arguments = NamedTuple.new, *, as type : T.class) : T forall T
    T.from_json(call(name, arguments).to_json)
  end

  # Calls the tool *name* and yields the parts of its result as they arrive.
  #
  # Leaving the block with `break` ends the call.
  def stream(name : String, arguments = NamedTuple.new, & : JSON::Any ->) : Nil
    prepare(name, arguments) do |protocol, tool, template, values|
      protocol.stream(tool, template, values, self) { |part| yield part }
    end
  end

  # Returns the full names of the variables that calling the tool *name* needs.
  def required_variables(name : String) : Array(String)
    entry, tool = find(name) || raise ToolNotFound.new("Tool not found: #{name}")
    @variables.required(tool.call_template, manual_name(name), protocol(tool.call_template).literal_fields)
  end

  # Releases the connections of all protocols.
  def close : Nil
    @protocols.each_value(&.close)
  end

  # :nodoc:
  def urls(template : CallTemplate) : Array(String)
    # Tools of unknown protocols cannot be called.
    @protocols[template.type]?.try(&.urls(template)) || [] of String
  end

  private def prepare(name : String, arguments, &)
    entry, tool = find(name) || raise ToolNotFound.new("Tool not found: #{name}")
    type = tool.call_template.type
    unless entry.template.allowed_protocols.includes?(type)
      raise ProtocolNotAllowed.new("Manual #{manual_name(name)} does not allow protocol #{type}")
    end

    arguments = arguments.is_a?(JSON::Any) ? arguments : JSON.parse(arguments.to_json)
    values = arguments.as_h? || raise InvalidArguments.new("Arguments of #{name} must be an object")
    if @validate && !(errors = tool.validate(arguments)).empty?
      raise InvalidArguments.new("Invalid arguments for #{name}: #{errors.join("; ")}", errors)
    end

    protocol = protocol(tool.call_template)
    template = @variables.resolve(tool.call_template, manual_name(name), protocol.literal_fields)
    yield protocol, tool, template, values
  end

  private def find(name : String) : {Entry, Tool}?
    @lock.synchronize do
      entry = @entries[manual_name(name)]? || return
      tool = entry.tools[name]? || return
      {entry, tool}
    end
  end

  private def manual_name(tool : String) : String
    tool.partition('.')[0]
  end

  private def protocol(template : CallTemplate) : Protocol
    @protocols[template.type]? || raise ConfigurationError.new(
      "No protocol registered for #{template.type.inspect}, available: #{@protocols.keys.sort!.join(", ")}")
  end

  # Tools of a manual can use other protocols than the manual itself.
  private def release(name : String) : Nil
    @protocols.each_value(&.release(name))
  end

  private def register_all(templates : Array(CallTemplate)) : Nil
    results = Channel({CallTemplate, Exception?}).new(templates.size)
    templates.each do |template|
      spawn do
        register(template)
        results.send({template, nil})
      rescue ex
        results.send({template, ex})
      end
    end

    fatal = nil
    templates.size.times do
      template, error = results.receive
      next unless error
      fatal ||= error if error.is_a?(ConfigurationError)
      name = template.name || template.type
      @failures[name] = error
      Log.error { "Cannot register manual #{name}: #{error.message}" }
    end
    return unless fatal
    close
    raise fatal
  end
end
