module UTCP
  # :nodoc:
  #
  # Knows where JSON Schemas hold other schemas, for everything that rewrites them.
  module Schemas
    # Keywords that hold a schema by name, a list of schemas, or one schema.
    MAPS   = {"$defs", "definitions", "properties", "patternProperties", "dependentSchemas"}
    LISTS  = {"allOf", "anyOf", "oneOf", "prefixItems"}
    SINGLE = {"items", "additionalItems", "additionalProperties", "unevaluatedProperties", "unevaluatedItems",
              "contains", "propertyNames", "not", "if", "then", "else"}

    ANY = JSON::Any.new({} of String => JSON::Any)

    def self.from(source : JSON::Any) : JSON::Any
      source
    end

    def self.from(source : Nil) : JSON::Any
      ANY
    end

    def self.from(type : T.class) : JSON::Any forall T
      inline_root(JSON::Schema.document(type))
    end

    # Language models want the type of the arguments at the root, not behind a reference.
    private def self.inline_root(document : JSON::Any) : JSON::Any
      hash = document.as_h
      definitions = hash["$defs"]?.try(&.as_h) || return document
      reference = hash["$ref"]?.try(&.as_s) || return document
      name = reference.lchop("#/$defs/")
      root = definitions[name]?.try(&.as_h?) || return document

      # Types that contain themselves still need their definition.
      recursive = definitions.to_json.includes?({"$ref" => reference}.to_json[1..-2])
      definitions = definitions.reject(name) unless recursive
      root = root.merge({"$defs" => JSON::Any.new(definitions)}) unless definitions.empty?
      JSON::Any.new(root)
    end

    # Applies the block to each schema directly inside the value of *keyword*, and returns
    # the value with the results in place. Values that hold no schemas are returned as is.
    def self.map(keyword : String, value : JSON::Any, & : JSON::Any -> JSON::Any) : JSON::Any
      if MAPS.includes?(keyword) && (hash = value.as_h?)
        JSON::Any.new(hash.transform_values { |schema| yield schema })
      elsif (LISTS.includes?(keyword) || keyword == "items") && (list = value.as_a?)
        JSON::Any.new(list.map { |schema| yield schema })
      elsif SINGLE.includes?(keyword) && value.as_h?
        yield value
      else
        value
      end
    end

    # Drops keywords set to null, which the Python implementation writes for every unset one.
    #
    # This also drops a meant `const: null`, which cannot be told apart.
    def self.compact(schema : JSON::Any) : JSON::Any
      hash = schema.as_h? || return schema
      result = {} of String => JSON::Any
      hash.each do |keyword, value|
        next if value.raw.nil? && keyword != "default"
        result[keyword] = map(keyword, value) { |inner| compact(inner) }
      end
      JSON::Any.new(result)
    end
  end
end
