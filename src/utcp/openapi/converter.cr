module UTCP
  module OpenAPI
    # :nodoc:
    class Converter
      private alias Object = Hash(String, JSON::Any)

      # Raised for an operation that no HTTP call template can express.
      private class Unsupported < Exception
      end

      private METHODS = {"get", "post", "put", "delete", "patch"}
      private FORM    = "application/x-www-form-urlencoded"

      # OpenAPI ignores parameters with these names: other fields describe them.
      private RESERVED_HEADERS = {"accept", "content-type", "authorization"}

      # What a 2.0 parameter holds besides its schema.
      private PARAMETER_FIELDS = {"name", "in", "required", "description", "collectionFormat", "allowEmptyValue"}

      private CLIENT_FLOWS = {"clientCredentials", "application", "authorizationCode", "accessCode"}
      private EMPTY        = Object.new

      private class Inputs
        getter properties = Object.new
        getter required = [] of JSON::Any
        getter header_fields = [] of String
        getter links = Set(String).new
        property body_field : String?
        property content_type = "application/json"

        def add(name : String, schema : JSON::Any, required : Bool) : Nil
          @properties[name] = schema
          @required << JSON::Any.new(name) if required
        end
      end

      @document : Object

      def initialize(document : JSON::Any, @source_url : String?, @base_url : String?, @auth_tools : Auth?)
        @document = document.as_h? || raise InvalidManual.new("OpenAPI specification must be an object")
        @swagger = @document.has_key?("swagger")
        @schemas = SchemaSet.new(document, @swagger || version.starts_with?("3.0"))
        @auths = {} of String => Auth?
        @placeholders = 0
      end

      def manual : Manual
        tools = [] of Tool
        skipped = 0
        object(@document["paths"]?).each do |path, value|
          unless item = @schemas.resolve(value).try(&.as_h?)
            skipped += 1
            Log.debug { "Skipped OpenAPI path #{path}: cannot resolve it" }
            next
          end
          METHODS.each do |method|
            next unless operation = item[method]?
            begin
              tools << tool(path, method, item, required(operation))
            rescue ex : Unsupported
              skipped += 1
              Log.debug { "Skipped OpenAPI operation #{method.upcase} #{path}: #{ex.message}" }
            end
          end
        end
        Log.warn { "Skipped #{skipped} OpenAPI operations or paths that cannot be called, see the debug log" } if skipped > 0
        Manual.new(tools)
      end

      private def tool(path : String, method : String, item : Object, operation : Object) : Tool
        inputs = inputs(item, operation)
        root = Object{"type" => JSON::Any.new("object"), "properties" => JSON::Any.new(inputs.properties)}
        root["required"] = JSON::Any.new(inputs.required) unless inputs.required.empty?
        @schemas.attach(root, inputs.links)

        Tool.new(
          string(operation["operationId"]?) || "#{method}_#{path}".gsub(/[\W_]+/, "_").strip('_'),
          via: HTTP.new(
            "#{server(item, operation).rstrip('/')}/#{path.lstrip('/')}",
            method: HTTP::Method.parse(method),
            content_type: inputs.content_type,
            body_field: inputs.body_field,
            header_fields: inputs.header_fields.empty? ? nil : inputs.header_fields,
            auth: auth(operation)),
          inputs: JSON::Any.new(root),
          outputs: outputs(operation),
          description: string(operation["summary"]?) || string(operation["description"]?) || "",
          tags: list(operation["tags"]?).compact_map(&.as_s?))
      end

      private def inputs(item : Object, operation : Object) : Inputs
        inputs = Inputs.new
        # Those of the operation override those of the path.
        parameters = {} of {String, String} => Object
        (list(item["parameters"]?) + list(operation["parameters"]?)).each do |value|
          parameter = required(value)
          next unless (name = string(parameter["name"]?)) && (place = string(parameter["in"]?))
          parameters[{place, name}] = parameter
        end

        form = {} of String => Object
        parameters.each do |(place, name), parameter|
          required = parameter["required"]? == true
          case place
          when "path", "query"
            inputs.add(name, parameter_schema(parameter, inputs.links), required || place == "path")
          when "header"
            next if RESERVED_HEADERS.includes?(name.downcase)
            inputs.header_fields << name
            inputs.add(name, parameter_schema(parameter, inputs.links), required)
          when "body"
            body = @schemas.translate(parameter["schema"]? || Schemas::ANY, inputs.links)
            add_body(inputs, describe(body, parameter), required)
          when "formData"
            raise Unsupported.new("file uploads are not supported") if parameter["type"]? == "file"
            form[name] = parameter
          when "cookie"
            raise Unsupported.new("cookie parameter #{name} is required") if required
          end
        end
        add_form(inputs, form, operation) unless form.empty?
        operation["requestBody"]?.try { |body| add_request_body(inputs, required(body)) }
        inputs
      end

      private def add_request_body(inputs : Inputs, body : Object) : Nil
        required = body["required"]? == true
        content = object(body["content"]?)
        type = content.each_key.find { |name| json?(name) } ||
               content.each_key.find { |name| media_type(name) == FORM } ||
               content.each_key.find(&.starts_with?("text/"))
        unless type
          return unless required
          raise Unsupported.new("body must be #{content.keys.join(" or ")}")
        end
        media = object(content[type])
        inputs.content_type = type.includes?('*') ? "application/json" : type
        schema = @schemas.translate(media["schema"]? || Schemas::ANY, inputs.links)
        add_body(inputs, describe(schema, body), required)
      end

      # 2.0 lists the fields of a form as parameters.
      private def add_form(inputs : Inputs, form : Hash(String, Object), operation : Object) : Nil
        types = list(operation["consumes"]? || @document["consumes"]?).compact_map(&.as_s?)
        if !types.empty? && types.none? { |type| media_type(type) == FORM }
          raise Unsupported.new("form must be #{types.join(" or ")}")
        end
        fields = form.transform_values { |parameter| parameter_schema(parameter, inputs.links) }
        required = form.select { |_, parameter| parameter["required"]? == true }.keys.map { |name| JSON::Any.new(name) }
        schema = Object{"type" => JSON::Any.new("object"), "properties" => JSON::Any.new(fields)}
        schema["required"] = JSON::Any.new(required) unless required.empty?
        inputs.content_type = FORM
        add_body(inputs, JSON::Any.new(schema), !required.empty?)
      end

      private def add_body(inputs : Inputs, schema : JSON::Any, required : Bool) : Nil
        name = "body"
        while inputs.properties.has_key?(name)
          name = "request_#{name}"
        end
        inputs.body_field = name
        inputs.add(name, schema, required)
      end

      private def parameter_schema(parameter : Object, links : Set(String)) : JSON::Any
        schema = parameter["schema"]? ||
                 object(parameter["content"]?).first_value?.try { |media| object(media)["schema"]? } ||
                 JSON::Any.new(parameter.reject { |key, _| PARAMETER_FIELDS.includes?(key) || !@swagger })
        describe(@schemas.translate(schema, links), parameter)
      end

      # The description of a parameter says more than that of its type.
      private def describe(schema : JSON::Any, holder : Object) : JSON::Any
        description = string(holder["description"]?) || return schema
        JSON::Any.new((schema.as_h? || EMPTY).merge({"description" => JSON::Any.new(description)}))
      end

      private def outputs(operation : Object) : JSON::Any?
        responses = object(operation["responses"]?)
        code = {"200", "201", "202", "2XX", "default"}.find { |name| responses.has_key?(name) } || return
        response = resolve(responses[code])
        content = object(response["content"]?)
        media = content.find { |type, _| json?(type) } || content.first?
        schema = response["schema"]? || media.try { |_, value| object(value)["schema"]? } || return

        links = Set(String).new
        root = @schemas.translate(schema, links).as_h?.try(&.dup) || return
        @schemas.attach(root, links)
        JSON::Any.new(root)
      end

      private def server(item : Object, operation : Object) : String
        @base_url || (@swagger ? swagger_server : declared_server(item, operation)) ||
          raise ConfigurationError.new("OpenAPI specification names no absolute server; set base_url")
      end

      private def declared_server(item : Object, operation : Object) : String?
        servers = {operation, item, @document}.each do |holder|
          found = list(holder["servers"]?)
          break found unless found.empty?
        end
        server = object(servers.try(&.first?))
        url = string(server["url"]?) || "/"
        object(server["variables"]?).each do |name, variable|
          default = object(variable)["default"]? || next
          url = url.gsub("{#{name}}", default.as_s? || default.to_json)
        end
        absolute(url)
      end

      private def swagger_server : String?
        path = string(@document["basePath"]?) || "/"
        host = string(@document["host"]?) || return absolute(path)
        schemes = list(@document["schemes"]?).compact_map(&.as_s?)
        source = @source_url.try(&.partition("://")[0])
        scheme = schemes.includes?("https") ? "https" : schemes.first? || source || "https"
        "#{scheme}://#{host}/#{path.lstrip('/')}"
      end

      # Returns `nil` for a relative URL when the specification's own is unknown.
      private def absolute(url : String) : String?
        return url if url.includes?("://")
        @source_url.try { |source| URI.parse(source).resolve(url).to_s }
      rescue URI::Error
        nil
      end

      private def auth(operation : Object) : Auth?
        # An empty list makes the operation public, whatever the global default.
        requirements = list(operation["security"]? || @document["security"]?)
        schemes = object(@swagger ? @document["securityDefinitions"]? : object(@document["components"]?)["securitySchemes"]?)
        requirements.each do |requirement|
          object(requirement).each_key do |name|
            next unless scheme = schemes[name]?
            auth = @auths.fetch(name) { @auths[name] = scheme_auth(resolve(scheme)) }
            return auth if auth
          end
        end
      end

      private def scheme_auth(scheme : Object) : Auth?
        auth = case string(scheme["type"]?).try(&.downcase)
               when "apikey"
                 location = APIKeyAuth::Location.parse?(string(scheme["in"]?) || "header") || return
                 APIKeyAuth.new(placeholder("API_KEY"), string(scheme["name"]?) || "Authorization", location)
               when "basic" then basic_auth
               when "http"
                 case string(scheme["scheme"]?).try(&.downcase)
                 when "basic"  then basic_auth
                 when "bearer" then APIKeyAuth.new("Bearer #{placeholder("API_KEY")}", "Authorization")
                 end
               when "oauth2" then oauth2_auth(scheme)
               end
        return unless auth
        @placeholders += 1
        matching_auth_tools(auth) || auth
      end

      private def basic_auth : Auth
        BasicAuth.new(placeholder("USERNAME"), placeholder("PASSWORD"))
      end

      private def oauth2_auth(scheme : Object) : Auth?
        # 2.0 has a single flow, named by the scheme itself.
        flows = scheme["flows"]? ? object(scheme["flows"]) : {string(scheme["flow"]?) || "" => JSON::Any.new(scheme)}
        CLIENT_FLOWS.each do |name|
          flow = object(flows[name]?)
          token_url = string(flow["tokenUrl"]?).try { |url| absolute(url) } || next
          scope = object(flow["scopes"]?).keys.join(' ').presence
          return OAuth2Auth.new(token_url, placeholder("CLIENT_ID"), placeholder("CLIENT_SECRET"), scope)
        end
      end

      # Credentials only go where the specification asks for that kind.
      private def matching_auth_tools(wanted : Auth) : Auth?
        given = @auth_tools
        matches = case given
                  when APIKeyAuth
                    wanted.is_a?(APIKeyAuth) && given.location == wanted.location &&
                      given.var_name.compare(wanted.var_name, case_insensitive: true) == 0
                  when BasicAuth  then wanted.is_a?(BasicAuth)
                  when OAuth2Auth then wanted.is_a?(OAuth2Auth)
                  end
        given if matches
      end

      private def placeholder(name : String) : String
        "${#{name}_#{@placeholders}}"
      end

      private def version : String
        string(@document["openapi"]?) || ""
      end

      private def json?(type : String) : Bool
        type = media_type(type)
        type == "application/json" || type.ends_with?("+json") || type == "*/*" || type == "application/*"
      end

      private def media_type(type : String) : String
        type.partition(';')[0].strip.downcase
      end

      private def resolve(value : JSON::Any) : Object
        object(@schemas.resolve(value))
      end

      # Without these parts a tool would look usable and send wrong requests.
      private def required(value : JSON::Any) : Object
        @schemas.resolve(value).try(&.as_h?) ||
          raise Unsupported.new("cannot resolve #{value.as_h?.try(&.["$ref"]?) || "an invalid part"}")
      end

      private def object(value : JSON::Any?) : Object
        value.try(&.as_h?) || EMPTY
      end

      private def list(value : JSON::Any?) : Array(JSON::Any)
        value.try(&.as_a?) || [] of JSON::Any
      end

      private def string(value : JSON::Any?) : String?
        value.try(&.as_s?).presence
      end
    end
  end
end
