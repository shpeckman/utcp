require "./spec_helper"

private def convert(spec : String, **options) : Array(UTCP::Tool)
  UTCP::OpenAPI.convert(json(spec), **options).tools
end

private def errors(tool : UTCP::Tool, arguments : String) : Array(String)
  tool.validate(json(arguments)).map { |error| "#{error.instance_location} #{error.keyword}" }
end

private def http(tool : UTCP::Tool) : UTCP::HTTP
  tool.call_template.options(UTCP::HTTP)
end

# Wraps one body schema and the components it uses.
private def body_tool(schema : String, components = "{}", version = "3.0.3") : UTCP::Tool
  convert(%({"openapi": "#{version}", "servers": [{"url": "https://a.com"}], "components": {"schemas": #{components}},
    "paths": {"/x": {"post": {"requestBody": {"required": true, "content": {"application/json": {"schema": #{schema}}}}}}}})).first
end

describe UTCP::OpenAPI do
  it "bundles nested and recursive references" do
    tool = body_tool(%({"$ref": "#/components/schemas/Node"}), %({
      "Node": {"type": "object", "properties": {"value": {"$ref": "#/components/schemas/a~1b"}, "next": {"$ref": "#/components/schemas/Node"}}, "required": ["value"]},
      "a/b": {"type": "integer"}, "Unused": {"type": "string"}}))
    tool.inputs["$defs"].as_h.keys.sort!.should eq(["Node", "a_1b"])
    errors(tool, %({"body": {"value": 1, "next": {"value": 2}}})).should be_empty
    errors(tool, %({"body": {"value": 1, "next": {"value": "x"}}})).should eq(["/body/next/value type"])
    errors(tool, "{}").should eq([" required"])
  end

  it "accepts anything where a reference cannot be resolved" do
    tool = body_tool(%({"properties": {"a": {"$ref": "other.yaml#/X"}, "b": {"$ref": "#/components/schemas/Missing"}}}))
    errors(tool, %({"body": {"a": 1, "b": "x"}})).should be_empty
  end

  it "translates the 3.0 dialect" do
    tool = body_tool(%({"type": "object", "required": ["id", "a"], "properties": {
      "id": {"type": "integer", "readOnly": true},
      "a": {"type": "string", "enum": ["x"], "nullable": true},
      "b": {"allOf": [{"$ref": "#/components/schemas/S"}], "nullable": true},
      "c": {"type": "number", "minimum": 0, "exclusiveMinimum": true, "example": 3},
      "d": {"type": "number", "maximum": 5, "exclusiveMaximum": false},
      "example": {"type": "string", "required": true}}}), %({"S": {"type": "string"}}))
    errors(tool, %({"body": {"a": null, "b": null, "c": 1, "d": 5, "example": "e"}})).should be_empty
    errors(tool, %({"body": {"a": "y", "b": 1, "c": 0, "d": 6}})).sort!
      .should eq(["/body/a enum", "/body/b anyOf", "/body/c exclusiveMinimum", "/body/d maximum"])
    tool.inputs["properties"]["body"]["properties"]["c"]["examples"].should eq([3])
  end

  it "leaves the 3.1 dialect alone" do
    tool = body_tool(%({"$ref": "#/components/schemas/S", "minLength": 2, "$id": "https://x.com/s"}), %({"S": {"type": ["string", "null"], "nullable": true}}), "3.1.0")
    errors(tool, %({"body": null})).should be_empty
    errors(tool, %({"body": "a"})).should eq(["/body minLength"])
  end

  it "maps parameters, letting operations override paths" do
    tool = convert(%({"openapi": "3.0.0", "servers": [{"url": "https://{env}.a.com/v1/", "variables": {"env": {"default": "eu"}}}],
      "components": {"parameters": {"Limit": {"name": "limit", "in": "query", "schema": {"type": "integer"}}}},
      "paths": {"/u/{id}": {"parameters": [{"name": "id", "in": "path", "schema": {"type": "string"}}, {"$ref": "#/components/parameters/Limit"}],
        "get": {"summary": "Get", "tags": ["u"], "parameters": [
          {"name": "id", "in": "path", "description": "The id", "schema": {"type": "integer"}},
          {"name": "X-Trace", "in": "header", "required": true, "schema": {"type": "string"}},
          {"name": "Authorization", "in": "header", "required": true, "schema": {"type": "string"}},
          {"name": "session", "in": "cookie", "schema": {"type": "string"}}]}}}})).first
    {tool.name, tool.description, tool.tags}.should eq({"get_u_id", "Get", ["u"]})
    http(tool).url.should eq("https://eu.a.com/v1/u/{id}")
    http(tool).header_fields.should eq(["X-Trace"])
    http(tool).body_field.should be_nil
    tool.inputs["properties"].as_h.keys.should eq(["id", "limit", "X-Trace"])
    tool.inputs["properties"]["id"].should eq({"type" => "integer", "description" => "The id"})
    tool.inputs["required"].should eq(["id", "X-Trace"])
  end

  it "takes whether a body is required from the body, and skips what HTTP templates cannot express" do
    tools = convert(%({"openapi": "3.0.0", "servers": [{"url": "https://a.com"}], "paths": {
      "/a": {"post": {"operationId": "optional", "requestBody": {"content": {"application/json": {"schema": {"type": "object", "required": ["x"]}}}}},
             "head": {"operationId": "head"}},
      "/b": {"post": {"operationId": "upload", "requestBody": {"required": true, "content": {"multipart/form-data": {}}}}},
      "/c": {"get": {"operationId": "cookie", "parameters": [{"name": "s", "in": "cookie", "required": true}]}},
      "/d": {"post": {"operationId": "form", "requestBody": {"content": {"application/x-www-form-urlencoded": {"schema": {}}}},
             "parameters": [{"name": "body", "in": "query", "schema": {}}]}}}}))
    tools.map(&.name).should eq(["optional", "form"])
    errors(tools[0], "{}").should be_empty
    http(tools[1]).content_type.should eq("application/x-www-form-urlencoded")
    http(tools[1]).body_field.should eq("request_body")
  end

  it "converts 2.0" do
    tools = convert(%({"swagger": "2.0", "host": "a.com", "basePath": "/v2", "schemes": ["http", "https"],
      "definitions": {"Pet": {"type": "object", "properties": {"tag": {"$ref": "#/definitions/Tag"}}}, "Tag": {"type": "string", "x-nullable": true}},
      "paths": {"/p": {
        "post": {"operationId": "add", "parameters": [{"name": "pet", "in": "body", "required": true, "schema": {"$ref": "#/definitions/Pet"}}],
                 "responses": {"200": {"schema": {"type": "array", "items": {"$ref": "#/definitions/Pet"}}}}},
        "put": {"operationId": "form", "parameters": [{"name": "n", "in": "formData", "type": "integer", "required": true}]},
        "patch": {"operationId": "upload", "parameters": [{"name": "f", "in": "formData", "type": "file"}]}}}}))
    tools.map(&.name).should eq(["add", "form"])
    http(tools[0]).url.should eq("https://a.com/v2/p")
    errors(tools[0], %({"body": {"tag": null}})).should be_empty
    errors(tools[0], %({"body": {"tag": 1}})).should_not be_empty
    tools[0].outputs["$defs"].as_h.keys.sort!.should eq(["Pet", "Tag"])
    errors(tools[1], %({"body": {"n": "x"}})).should eq(["/body/n type"])
  end

  it "maps security, one variable per scheme" do
    spec = %({"openapi": "3.0.0", "servers": [{"url": "https://a.com"}], "security": [{"bearer": []}],
      "components": {"securitySchemes": {"bearer": {"type": "http", "scheme": "bearer"}, "key": {"type": "apiKey", "in": "query", "name": "k"},
        "oauth": {"type": "oauth2", "flows": {"implicit": {}, "clientCredentials": {"tokenUrl": "/token", "scopes": {"a": "", "b": ""}}}}}},
      "paths": {"/1": {"get": {}, "post": {}, "put": {"security": []}}, "/2": {"get": {"security": [{"key": []}]}, "post": {"security": [{"oauth": ["a"]}]}}}})
    tools = convert(spec, source_url: "https://a.com/spec.json", auth_tools: UTCP::APIKeyAuth.new("mine", "K", :query))
    auths = tools.map { |tool| http(tool).auth }
    auths[0].as(UTCP::APIKeyAuth).api_key.should eq("Bearer ${API_KEY_0}")
    auths[1].as(UTCP::APIKeyAuth).api_key.should eq("Bearer ${API_KEY_0}")
    auths[2].should be_nil
    auths[3].as(UTCP::APIKeyAuth).api_key.should eq("mine")
    oauth = auths[4].as(UTCP::OAuth2Auth)
    {oauth.token_url, oauth.scope, oauth.client_id}.should eq({"https://a.com/token", "a b", "${CLIENT_ID_2}"})
  end

  it "needs an absolute server" do
    spec = %({"openapi": "3.0.0", "paths": {"/a": {"get": {}}}})
    expect_raises(UTCP::ConfigurationError, "base_url") { convert(spec) }
    http(convert(spec, base_url: "https://b.com/x").first).url.should eq("https://b.com/x/a")
    http(convert(spec, source_url: "https://c.com/docs/spec.json").first).url.should eq("https://c.com/a")
  end

  it "skips operations with parts that cannot be resolved" do
    convert(%({"openapi": "3.0.0", "servers": [{"url": "https://a.com"}], "paths": {"/a": {"get": {"$ref": "a.yaml"},
      "post": {"requestBody": {"$ref": "b.yaml"}}, "put": {"operationId": "ok"}}}})).map(&.name).should eq(["ok"])
  end

  it "survives reference circles between components" do
    convert(%({"openapi": "3.0.0", "servers": [{"url": "https://a.com"}], "components": {"parameters": {"P": {"$ref": "#/components/parameters/P"}}},
      "paths": {"/a": {"get": {"parameters": [{"$ref": "#/components/parameters/P"}]}}}})).should be_empty
  end
end

describe UTCP::Document do
  it "bounds what YAML aliases expand to" do
    levels = (1..12).map { |i| "a#{i}: &a#{i} [#{(["*a#{i - 1}"] * 10).join(", ")}]" }
    expect_raises(UTCP::InvalidManual, "aliasing") { UTCP::Document.parse("a0: &a0 x\n#{levels.join("\n")}") }
  end

  it "rejects YAML that contains itself" do
    expect_raises(UTCP::InvalidManual) { UTCP::Document.parse("a: &a [*a]") }
  end

  it "reports documents that are neither manual nor specification" do
    expect_raises(UTCP::InvalidManual) { UTCP::Document.manual("not a manual") }
    expect_raises(UTCP::InvalidManual) { UTCP::Document.manual("{}") }
    expect_raises(UTCP::InvalidManual) { UTCP::Document.manual("[1]") }
  end
end
