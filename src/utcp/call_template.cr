module UTCP
  # Describes how to reach a manual or a tool, for any protocol.
  #
  # Holds the template as JSON, so templates of protocols that are not installed survive
  # being read and written. Use `#options` for the typed form.
  struct CallTemplate
    getter raw : Hash(String, JSON::Any)

    # Returns the protocol, such as `"http"`.
    getter type : String

    # Raises `InvalidManual` when *raw* has no `call_template_type`.
    def initialize(@raw : Hash(String, JSON::Any))
      @type = @raw["call_template_type"]?.try(&.as_s?) || raise InvalidManual.new("Call template has no call_template_type")
    end

    def self.new(pull : JSON::PullParser) : self
      new(JSON::Any.new(pull).as_h? || raise InvalidManual.new("Call template must be an object"))
    end

    # Returns the call template that *options*, such as an `HTTP`, serializes to.
    def self.from(options) : self
      from_json(options.to_json)
    end

    # :ditto:
    def self.from(template : CallTemplate) : self
      template
    end

    def name : String?
      @raw["name"]?.try(&.as_s?)
    end

    # Returns the protocols the tools of this manual may use; only its own unless configured.
    def allowed_protocols : Array(String)
      list = @raw["allowed_communication_protocols"]?.try(&.as_a?).try(&.compact_map(&.as_s?))
      list && !list.empty? ? list : [@type]
    end

    # Returns a copy with *value* under *key*.
    def with(key : String, value : JSON::Any) : self
      CallTemplate.new(@raw.merge({key => value}))
    end

    # Returns the template as *type*, such as `HTTP`.
    #
    # Raises `ConfigurationError` when it does not fit.
    def options(type : T.class) : T forall T
      T.from_json(to_json)
    rescue ex : JSON::ParseException
      reason = ex.message.to_s.lines.first?
      raise ConfigurationError.new("Invalid #{@type} call template: #{reason}", ex)
    end

    def to_json(json : JSON::Builder) : Nil
      @raw.to_json(json)
    end
  end
end
