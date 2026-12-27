module UTCP
  module OpenAPI
    # :nodoc:
    #
    # Rewrites the schemas of a specification as standalone JSON Schema 2020-12.
    #
    # References into the specification become references into `$defs`, translated once and
    # shared by all tools. OpenAPI 2.0 and 3.0 have their own dialect; 3.1 needs no change.
    class SchemaSet
      # Not JSON Schema, or meaningful only where the schema came from.
      private DROPPED = {"discriminator", "xml", "externalDocs", "example", "nullable", "x-nullable", "$id", "$schema"}
      private NULL    = JSON::Any.new({"type" => JSON::Any.new("null")})

      private alias Links = Set(String)

      def initialize(@document : JSON::Any, @legacy : Bool)
        @names = {} of String => String
        @pointers = {} of String => String
        @definitions = {} of String => JSON::Any
        @links = {} of String => Links
      end

      # Returns *schema* translated, noting the definitions it needs in *links*.
      def translate(schema : JSON::Any, links : Set(String)) : JSON::Any
        return schema if schema.raw.is_a?(Bool)
        hash = schema.as_h? || return Schemas::ANY
        result = {} of String => JSON::Any
        if pointer = hash["$ref"]?.try(&.as_s?)
          if name = define(pointer)
            links << name
            result["$ref"] = JSON::Any.new("#/$defs/#{name}")
          end
          # Siblings of a reference are ignored up to 3.0.
          @legacy ? copy(hash, result, "description") : keywords(hash, result, links)
        else
          keywords(hash, result, links)
        end
        nullable(hash, result)
      end

      # Adds the definitions in *links*, and those they need, to the root schema *root*.
      def attach(root : Hash(String, JSON::Any), links : Set(String)) : Nil
        return if links.empty?
        definitions = {} of String => JSON::Any
        pending = links.to_a
        while name = pending.pop?
          next if definitions.has_key?(name)
          definitions[name] = definition(name)
          pending.concat(@links[name])
        end
        root["$defs"] = JSON::Any.new(definitions)
      end

      # Follows references until something else is found.
      def resolve(value : JSON::Any) : JSON::Any?
        32.times do
          pointer = value.as_h?.try(&.["$ref"]?).try(&.as_s?) || return value
          value = lookup(pointer) || return
        end
      end

      private def keywords(hash, result, links) : Nil
        hash.each do |keyword, value|
          next if keyword == "$ref" || value.raw.nil? || DROPPED.includes?(keyword)
          result[keyword] = Schemas.map(keyword, value) { |inner| translate(inner, links) }
        end
        # Specifications in the wild use the boolean of OpenAPI parameters here.
        result.delete("required") unless result["required"]?.try(&.as_a?)
        result["type"] = JSON::Any.new("string") if result["type"]? == "file"
        if (example = hash["example"]?) && !result.has_key?("examples")
          result["examples"] = JSON::Any.new([example])
        end
        optional_read_only(result, hash)
        exclusive_bounds(result) if @legacy
      end

      # A read-only property is only required in responses, so requests must not need it.
      private def optional_read_only(result, hash) : Nil
        required = result["required"]?.try(&.as_a) || return
        properties = hash["properties"]?.try(&.as_h?) || return
        required = required.reject do |name|
          property = name.as_s?.try { |key| properties[key]? }
          property.try { |schema| resolve(schema) }.try(&.as_h?).try(&.["readOnly"]?) == true
        end
        result["required"] = JSON::Any.new(required)
      end

      # Up to 3.0 these are flags that apply to `minimum` and `maximum`.
      private def exclusive_bounds(result) : Nil
        { {"minimum", "exclusiveMinimum"}, {"maximum", "exclusiveMaximum"} }.each do |bound, flag|
          next if (exclusive = result[flag]?.try(&.as_bool?)).nil?
          result.delete(flag)
          next unless exclusive && (limit = result.delete(bound))
          result[flag] = limit
        end
      end

      private def nullable(hash, result) : JSON::Any
        schema = JSON::Any.new(result)
        return schema unless @legacy && (hash["nullable"]? == true || hash["x-nullable"]? == true)
        type = result["type"]?.try(&.as_s?)
        if type && {"$ref", "allOf", "anyOf", "oneOf", "not"}.none? { |keyword| result.has_key?(keyword) }
          result["type"] = JSON::Any.new([JSON::Any.new(type), JSON::Any.new("null")])
          if (values = result["enum"]?.try(&.as_a?)) && values.none?(&.raw.nil?)
            result["enum"] = JSON::Any.new(values + [JSON::Any.new(nil)])
          end
          schema
        elsif result.empty?
          schema
        else
          JSON::Any.new({"anyOf" => JSON::Any.new([schema, NULL])})
        end
      end

      private def copy(from, to, keyword) : Nil
        from[keyword]?.try { |value| to[keyword] = value }
      end

      # Names the definition of *pointer* without translating it: definitions refer to each
      # other in long chains and circles.
      private def define(pointer : String) : String?
        @names[pointer]? || begin
          return unless lookup(pointer)
          base = pointer.rpartition('/')[2].gsub(/[^A-Za-z0-9_.\-]/, '_').presence || "root"
          name = base
          suffix = 1
          while @pointers.has_key?(name)
            name = "#{base}_#{suffix += 1}"
          end
          @pointers[name] = pointer
          @names[pointer] = name
        end
      end

      private def definition(name : String) : JSON::Any
        @definitions[name] ||= begin
          links = @links[name] = Links.new
          translate(lookup(@pointers[name]) || Schemas::ANY, links)
        end
      end

      private def lookup(pointer : String) : JSON::Any?
        return @document if pointer == "#"
        return unless pointer.starts_with?("#/")
        pointer.lchop("#/").split('/').reduce(@document) do |node, token|
          token = URI.decode(token).gsub("~1", "/").gsub("~0", "~")
          found = case raw = node.raw
                  when Hash  then raw[token]?
                  when Array then token.to_i?.try { |index| raw[index]? }
                  end
          found || return
        end
      end
    end
  end
end
