module UTCP
  # Reads variables from a file of `KEY=value` lines.
  struct DotEnv
    include JSON::Serializable

    getter variable_loader_type : String = "dotenv"

    # Returns the path, relative to the client's root directory.
    getter env_file_path : String

    def initialize(@env_file_path : String)
    end

    protected def after_initialize
      return if @variable_loader_type == "dotenv"
      raise ConfigurationError.new("Unknown variable loader #{@variable_loader_type.inspect}")
    end

    # Returns the variables in the file.
    #
    # Raises `ConfigurationError` when it cannot be read.
    def load(root : Path) : Hash(String, String)
      DotEnv.parse(::File.read(root.join(@env_file_path)))
    rescue ex : ::File::Error
      raise ConfigurationError.new("Cannot read variables: #{ex.message}", ex)
    end

    # Returns the variables in *text*.
    #
    # Supports `export`, comments, and single or double quotes on one line. Double quotes
    # allow the escapes `\n`, `\t`, `\"` and `\\`.
    def self.parse(text : String) : Hash(String, String)
      result = {} of String => String
      text.each_line do |line|
        next unless match = line.match(/\A\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*\z/)
        value = match[2]
        result[match[1]] =
          if quoted = value.match(/\A'([^']*)'/)
            quoted[1]
          elsif quoted = value.match(/\A"((?:[^"\\]|\\.)*)"/)
            quoted[1].gsub(/\\(.)/) { |_, escape| {"n" => "\n", "t" => "\t"}[escape[1]]? || escape[1] }
          else
            value.sub(/(\A|\s+)#.*\z/, "")
          end
      end
      result
    end
  end

  # :nodoc:
  #
  # Replaces `${NAME}` and `$NAME` in call templates.
  class Variables
    REFERENCE = /\$\{([a-zA-Z0-9_]+)\}|\$([a-zA-Z0-9_]+)/
    # JSON Schema's own keyword, in templates that embed schemas.
    SCHEMA_REFERENCE = /\$ref(?![a-zA-Z0-9_])/

    def initialize(values : Hash(String, String), loaders : Array(DotEnv), root : Path)
      @sources = [{} of String => String]
      loaders.each { |loader| @sources << loader.load(root) }
      # Configured values may themselves refer to loaded and environment variables.
      @sources[0] = values.transform_values { |value| replace(value, nil) }
    end

    # Variables of a manual are prefixed with its name, so that no manual can read the
    # secrets of another. There is no fallback to the plain name for the same reason.
    #
    # Names with a leading underscore are refused: `_b_KEY` in `a` would be `KEY` in `a_b`.
    def self.qualify(name : String, manual : String?) : String
      return name unless manual
      if name.starts_with?('_')
        raise SecurityError.new("Manual #{manual} references #{name}, but variables of manuals may not start with an underscore")
      end
      "#{manual.gsub("_", "__")}_#{name}"
    end

    def resolve(template : CallTemplate, manual : String, literal : Enumerable(String)) : CallTemplate
      CallTemplate.new(template.raw.to_h { |key, value| {key, literal.includes?(key) ? value : substitute(value, manual)} })
    end

    def required(template : CallTemplate, manual : String, literal : Enumerable(String)) : Array(String)
      names = Set(String).new
      template.raw.each { |key, value| collect(value, manual, names) unless literal.includes?(key) }
      names.to_a
    end

    private def substitute(value : JSON::Any, manual : String) : JSON::Any
      case raw = value.raw
      when String then JSON::Any.new(replace(raw, manual))
      when Array  then JSON::Any.new(raw.map { |item| substitute(item, manual) })
      when Hash   then JSON::Any.new(raw.transform_values { |item| substitute(item, manual) })
      else             value
      end
    end

    private def collect(value : JSON::Any, manual : String, names : Set(String)) : Nil
      case raw = value.raw
      when String
        return if raw.matches?(SCHEMA_REFERENCE)
        raw.scan(REFERENCE) { |match| names << Variables.qualify(match[1]? || match[2], manual) }
      when Array then raw.each { |item| collect(item, manual, names) }
      when Hash  then raw.each_value { |item| collect(item, manual, names) }
      end
    end

    private def replace(text : String, manual : String?) : String
      return text if !text.includes?('$') || text.matches?(SCHEMA_REFERENCE)
      text.gsub(REFERENCE) { |_, match| lookup(Variables.qualify(match[1]? || match[2], manual)) }
    end

    private def lookup(name : String) : String
      @sources.each { |source| source[name]?.try { |value| return value } }
      ENV[name]?.presence || raise VariableNotFound.new(name)
    end
  end
end
