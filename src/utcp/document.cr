require "yaml"

module UTCP
  # :nodoc:
  #
  # Reads manuals and specifications written in JSON or YAML.
  module Document
    # YAML collections can contain themselves through aliases.
    MAX_DEPTH = 512

    def self.parse(text : String) : JSON::Any
      JSON.parse(text)
    rescue json_error : JSON::ParseException
      begin
        document = YAML.parse(text)
      rescue yaml_error : YAML::ParseException
        raise InvalidManual.new("Document is neither JSON (#{json_error.message}) nor YAML (#{yaml_error.message})", yaml_error)
      end
      raise InvalidManual.new("Document is not valid JSON: #{json_error.message}", json_error) unless document.as_h?
      convert(document)
    end

    # Converts a document into a manual, whether it is one or an OpenAPI specification.
    def self.manual(text : String, *, source_url : String? = nil, base_url : String? = nil, auth_tools : JSON::Any? = nil) : Manual
      document = parse(text)
      if OpenAPI.spec?(document)
        OpenAPI.convert(document, source_url: source_url, base_url: base_url, auth_tools: auth_tools)
      else
        Manual.parse(document)
      end
    end

    private def self.convert(value : YAML::Any, depth = 0) : JSON::Any
      raise InvalidManual.new("YAML document is nested too deeply") if depth > MAX_DEPTH
      case raw = value.raw
      in Nil, Bool, Int64, Float64, String then JSON::Any.new(raw)
      in Time                              then JSON::Any.new(time(raw))
      in Bytes                             then JSON::Any.new(Base64.strict_encode(raw))
      in Array, Set                        then JSON::Any.new(raw.map { |item| convert(item, depth + 1) }.to_a)
      in Hash
        JSON::Any.new(raw.to_h { |key, item| {key(key), convert(item, depth + 1)} })
      end
    end

    # Response codes are commonly written as unquoted integers.
    private def self.key(value : YAML::Any) : String
      case raw = value.raw
      when Array, Hash, Set, Bytes then raise InvalidManual.new("YAML mapping keys must be scalars")
      when Time                    then time(raw)
      else                              raw.to_s
      end
    end

    private def self.time(value : Time) : String
      value == value.at_beginning_of_day ? value.to_s("%F") : value.to_rfc3339
    end
  end
end
