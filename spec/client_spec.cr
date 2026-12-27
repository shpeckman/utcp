require "./spec_helper"

struct WeatherArgs
  include JSON::Serializable
  getter location : String
  getter days : Int32?
end

struct Weather
  include JSON::Serializable
  getter temperature : Float64
end

class TreeArgs
  include JSON::Serializable
  getter children : Array(TreeArgs)
end

private class EchoProtocol < UTCP::Protocol
  def discover(template : UTCP::CallTemplate, client : UTCP::Client) : UTCP::Manual
    UTCP::Manual.new([UTCP::Tool.new("say", via: {call_template_type: "echo", word: "${WORD}"})])
  end

  def call(tool : UTCP::Tool, template : UTCP::CallTemplate, arguments : Hash(String, JSON::Any), client : UTCP::Client) : JSON::Any
    template.raw["word"]
  end

  def stream(tool : UTCP::Tool, template : UTCP::CallTemplate, arguments : Hash(String, JSON::Any), client : UTCP::Client, & : JSON::Any ->) : Nil
    2.times { yield template.raw["word"] }
  end
end

UTCP::Protocol.register("echo") { EchoProtocol.new }

private def text_tool(name : String, content = "hi", **options) : UTCP::Tool
  UTCP::Tool.new(name, **options, via: UTCP::Text.new(content))
end

private def text_manual(*tools : UTCP::Tool) : UTCP::Text
  UTCP::Text.new(UTCP::Manual.new(tools.to_a).to_json)
end

private def in_directory(files : Hash(String, String), &)
  directory = Path[File.tempname("utcp")]
  Dir.mkdir(directory)
  files.each { |name, content| File.write(directory / name, content) }
  begin
    yield directory
  ensure
    files.each_key { |name| File.delete(directory / name) }
    Dir.delete(directory)
  end
end

describe UTCP::Client do
  it "loads a configuration, discovers a manual and calls its tool" do
    base = ""
    handler = ->(context : HTTP::Server::Context) do
      if context.request.path == "/utcp"
        tool = UTCP::Tool.new("get_weather", inputs: WeatherArgs, via: UTCP::HTTP.new("#{base}/weather"))
        reply(context, UTCP::Manual.new([tool]).to_json)
      else
        reply(context, %({"temperature": 3.5}))
      end
    end
    with_server(handler) do |url, seen|
      base = url
      config = {manual_call_templates: [{name: "weather", call_template_type: "http", url: "#{url}/utcp", http_method: "GET"}]}
      in_directory({"utcp.json" => config.to_json}) do |directory|
        client = UTCP::Client.new(directory / "utcp.json")
        client.failures.should be_empty
        client.call("weather.get_weather", {location: "Oslo"})["temperature"].should eq(3.5)
        client.call("weather.get_weather", {location: "Oslo", days: 2}, as: Weather).temperature.should eq(3.5)
        seen.last.resource.should eq("/weather?location=Oslo&days=2")

        count = seen.size
        error = expect_raises(UTCP::InvalidArguments, "/location") { client.call("weather.get_weather", {location: 1}) }
        error.errors.map(&.keyword).should eq(["type"])
        expect_raises(UTCP::InvalidArguments) { client.call("weather.get_weather") }
        expect_raises(UTCP::InvalidArguments, "object") { client.call("weather.get_weather", [1]) }
        seen.size.should eq(count)
      end
    end
  end

  it "sends unchecked arguments without validate" do
    client = UTCP::Client.new(validate: false)
    client.register(text_manual(text_tool("t", inputs: WeatherArgs)), name: "m")
    client.call("m.t").should eq("hi")
  end

  it "rejects tools whose protocol the manual does not allow" do
    manual = %({"tools": [
      {"name": "a", "tool_call_template": {"call_template_type": "http", "url": "https://example.com"}},
      {"name": "b", "tool_call_template": {"call_template_type": "unknown", "x": 1}},
      {"name": "c", "tool_call_template": {"call_template_type": "text", "content": "c"}},
      {"name": "c", "tool_call_template": {"call_template_type": "text", "content": "again"}}]})
    client = UTCP::Client.new
    result = client.register(UTCP::Text.new(manual), name: "my-api")
    result.name.should eq("my_api")
    result.tools.map(&.name).should eq(["my_api.c"])
    result.rejected.map { |tool, _| tool.name }.should eq(["my_api.a", "my_api.b", "my_api.c"])
    client.call("my_api.c").should eq("c")

    client.register(UTCP::Text.new(manual, allowed_communication_protocols: ["unknown"]), name: "other")
    expect_raises(UTCP::ConfigurationError, "unknown") { client.call("other.b") }
  end

  it "deregisters manuals and refuses duplicates" do
    client = UTCP::Client.new
    client.register(text_manual(text_tool("t")), name: "m")
    expect_raises(UTCP::ConfigurationError, "already") { client.register(text_manual(text_tool("t")), name: "m") }
    client.tool?("m.t").should_not be_nil
    client.deregister("m").should be_true
    client.deregister("m").should be_false
    client.tool?("m.t").should be_nil
    expect_raises(UTCP::ToolNotFound) { client.call("m.t") }
  end

  it "uses registered protocols, with variables and streaming" do
    client = UTCP::Client.new(UTCP::Config.new(variables: {"my__echo_WORD" => "hello", "WORD" => "leaked"}))
    client.register({call_template_type: "echo"}, name: "my_echo")
    client.required_variables("my_echo.say").should eq(["my__echo_WORD"])
    client.call("my_echo.say").should eq("hello")
    parts = [] of JSON::Any
    client.stream("my_echo.say") { |part| parts << part }
    parts.should eq(["hello", "hello"])
    client.tools.to_json.should_not contain("hello")
  end

  it "never falls back to a variable without the manual's prefix" do
    client = UTCP::Client.new(UTCP::Config.new(variables: {"WORD" => "secret"}))
    client.register({call_template_type: "echo"}, name: "m")
    error = expect_raises(UTCP::VariableNotFound) { client.call("m.say") }
    error.name.should eq("m_WORD")
  end

  it "keeps a manual from reaching the variables of one with a longer name" do
    client = UTCP::Client.new(UTCP::Config.new(variables: {"a__b_KEY" => "secret"}))
    manual = %({"tools": [{"name": "t", "tool_call_template": {"call_template_type": "file", "file_path": "${_b_KEY}"}}]})
    client.register(UTCP::Text.new(manual, allowed_communication_protocols: ["file"]), name: "a")
    expect_raises(UTCP::SecurityError, "underscore") { client.call("a.t") }
    expect_raises(UTCP::SecurityError, "underscore") { client.required_variables("a.t") }
  end

  it "keeps going when a manual cannot be loaded" do
    config = UTCP::Config.new(manual_call_templates: [
      UTCP::CallTemplate.from(UTCP::HTTP.new("http://127.0.0.1:1/utcp", name: "down")),
      UTCP::CallTemplate.from(UTCP::Text.new(UTCP::Manual.new([text_tool("t")]).to_json, name: "up")),
    ])
    client = UTCP::Client.new(config)
    client.failures.keys.should eq(["down"])
    client.failures["down"].should be_a(UTCP::TransportError)
    client.call("up.t").should eq("hi")
  end

  it "raises for faulty configurations" do
    template = UTCP::CallTemplate.from(UTCP::HTTP.new("https://${HOST}/", name: "m"))
    expect_raises(UTCP::VariableNotFound, "m_HOST") { UTCP::Client.new(UTCP::Config.new(manual_call_templates: [template])) }
    expect_raises(UTCP::ConfigurationError) { UTCP::Client.new("/nonexistent.json") }
    in_directory({"a.json" => %({"post_processing": [{}]}), "b.json" => %({"tool_repository": {"tool_repository_type": "sql"}}),
                  "c.json" => %({"tool_repository": {"tool_repository_type": "in_memory"}, "post_processing": []})}) do |directory|
      expect_raises(UTCP::ConfigurationError, "post_processing") { UTCP::Client.new(directory / "a.json") }
      expect_raises(UTCP::ConfigurationError, "sql") { UTCP::Client.new(directory / "b.json") }
      UTCP::Client.new(directory / "c.json").tools.should be_empty
    end
  end

  it "reads manuals and results from files, and variables from dotenv" do
    manual = UTCP::Manual.new([UTCP::Tool.new("read", via: UTCP::File.new("${NAME}"))])
    in_directory({"manual.json" => manual.to_json, "data.txt" => "data", ".env" => "files_NAME=$OTHER\nOTHER=data.txt"}) do |directory|
      config = UTCP::Config.new(variables: {"files_NAME" => "$OTHER"}, load_variables_from: [UTCP::DotEnv.new(".env")])
      client = UTCP::Client.new(config, root: directory)
      client.register(UTCP::File.new("manual.json"), name: "files")
      client.call("files.read").should eq("data")
    end
  end

  it "accepts absolute paths" do
    in_directory({"data.txt" => "data", ".env" => "m_NAME=data.txt"}) do |directory|
      config = UTCP::Config.new(load_variables_from: [UTCP::DotEnv.new(File.join(directory, ".env"))])
      client = UTCP::Client.new(config)
      manual = UTCP::Manual.new([
        UTCP::Tool.new("file", via: UTCP::File.new("#{directory}/${NAME}")),
        UTCP::Tool.new("cli", via: UTCP::CLI.new("cat data.txt", working_dir: directory.to_s)),
      ])
      client.register(UTCP::Text.new(manual.to_json, allowed_communication_protocols: ["cli", "file"]), name: "m")
      client.call("m.file").should eq("data")
      client.call("m.cli").should eq("data")
    end
  end

  it "points users of the old text protocol to the file protocol" do
    expect_raises(UTCP::ConfigurationError, %("file")) do
      UTCP::Client.new.register({call_template_type: "text", file_path: "x.json"}, name: "m")
    end
  end

  it "searches by tags, then descriptions" do
    client = UTCP::Client.new
    client.register(text_manual(
      text_tool("none"), text_tool("described", description: "Current weather report"),
      text_tool("tagged", tags: ["Weather"]), text_tool("other", tags: ["Files"])), name: "m")
    client.search("weather in Oslo", limit: 2).map(&.name).should eq(["m.tagged", "m.described"])
    client.search("weather", tags: ["files"]).map(&.name).should eq(["m.other"])
  end
end

describe UTCP::Tool do
  it "generates schemas with the type at the root" do
    text_tool("t", inputs: WeatherArgs).inputs["type"].should eq("object")
    text_tool("t", inputs: WeatherArgs).inputs["$defs"]?.should be_nil
    tree = text_tool("t", inputs: TreeArgs)
    tree.inputs["type"].should eq("object")
    tree.validate(json(%({"children": [{"children": []}]}))).should be_empty
    tree.validate(json(%({"children": [{}]}))).size.should eq(1)
  end

  it "accepts the nulls the Python implementation writes" do
    tool = UTCP::Tool.from_json(%({"name": "t", "description": "", "average_response_size": null, "tags": [], "outputs": {"type": null},
      "inputs": {"$schema": null, "type": "object", "const": null, "enum": null, "items": null, "additionalProperties": null,
        "properties": {"a": {"type": "string", "pattern": null, "const": null, "default": null}, "b": {"enum": [null, 1]}}, "required": ["a"]},
      "tool_call_template": {"call_template_type": "text", "content": "x", "auth": null}}))
    tool.validate(json(%({"a": "x", "b": null}))).should be_empty
    tool.validate(json(%({"a": 1, "b": 2}))).size.should eq(2)
  end

  it "ignores patterns that cannot be compiled, but no other defect" do
    tool = text_tool("t", inputs: json(%q({"properties": {"a": {"type": "string", "pattern": "^[\\u0041]$"}}})))
    tool.validate(json(%({"a": "x"}))).should be_empty
    tool.validate(json(%({"a": 1}))).size.should eq(1)
    expect_raises(UTCP::InvalidToolSchema, "endlessly") { text_tool("t", inputs: json(%({"$ref": "#"}))).validate(json("{}")) }
    expect_raises(UTCP::InvalidToolSchema, "expensive") do
      text_tool("t", inputs: json(%({"properties": {"a": {"pattern": "^(a+)+$"}}}))).validate(json(%({"a": "#{"a" * 40}!"})))
    end
  end
end

describe UTCP::DotEnv do
  it "parses quotes, comments and exports" do
    UTCP::DotEnv.parse(<<-'ENV').should eq({"A" => "1", "B" => "x # y", "C" => "a\nb\"", "D" => "p#q", "E" => "", "F" => "$A"})
      # comment
      A=1 # one
      export B='x # y'
      C = "a\nb\"" # c
      D=p#q
      E=
      F=$A
      not a variable
      ENV
  end
end
