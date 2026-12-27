require "./spec_helper"

private def fake(mode = "modern", **env) : UTCP::MCP::Server
  variables = {"UTCP_FAKE_MCP" => mode}
  env.each { |name, value| variables[name.to_s] = value }
  UTCP::MCP::Server.new(Process.executable_path.not_nil!, env: variables)
end

private def with_client(servers, name = "m", **options, &)
  client = UTCP::Client.new(UTCP::Config.new(variables: {"m_SECRET" => "s3cret"}))
  begin
    yield client, client.register(UTCP::MCP.new(servers, **options), name: name)
  ensure
    client.close
  end
end

private def alive?(pid) : Bool
  Process.exists?(pid.as_i64)
end

private def serve(fake : FakeMCPServer, context : HTTP::Server::Context, message : JSON::Any) : Nil
  if fake.mode != "modern" && message["method"]? == "initialize"
    context.response.headers["Mcp-Session-Id"] = "s1"
  elsif fake.mode != "modern" && context.request.headers["Mcp-Session-Id"]? != "s1"
    return reply(context, "no session", "text/plain", 400)
  end
  answer = fake.answer(message)
  answer ? reply(context, answer) : reply(context, "", status: 202)
end

# Serves a `FakeMCPServer` over HTTP. The block may answer a request itself and return `true`.
private def with_http_server(mode : String, intercept = ->(_context : HTTP::Server::Context, _message : JSON::Any?) { false }, &)
  fake = FakeMCPServer.new(mode)
  seen = [] of {String, HTTP::Headers}
  recorder = ->(context : HTTP::Server::Context) do
    seen << {context.request.method, context.request.headers.dup}
    message = context.request.body.try(&.gets_to_end).presence.try { |text| JSON.parse(text) }
    serve(fake, context, message) unless intercept.call(context, message) || message.nil?
  end
  server = HTTP::Server.new(&recorder)
  address = server.bind_tcp("127.0.0.1", 0)
  spawn { server.listen }
  Fiber.yield
  begin
    yield "http://127.0.0.1:#{address.port}/mcp", seen
  ensure
    server.close
  end
end

describe UTCP::MCP do
  {"modern", "legacy", "legacy-exit", "legacy-silent"}.each do |mode|
    it "talks to #{mode} servers over stdio" do
      with_client({"s" => fake(mode)}) do |client, registration|
        registration.tools.map(&.name).should eq(%w(echo bad b.dotted fail crash ask more env).map { |name| "m.s.#{name}" })
        client.call("m.s.echo", {n: 1}).should eq({"n" => 1})
        client.call("m.s.b.dotted").should eq([1, 2])
        client.call("m.s.ask").should eq(["0123", {"type" => "image", "data" => "x"}])
        expect_raises(UTCP::ToolError, "broken") { client.call("m.s.fail") }.code.should be_nil
        expect_raises(UTCP::ToolError, "Unknown tool") { client.call("m.s.bad") }.code.should eq(-32602)
        expect_raises(UTCP::ToolError, "further input") { client.call("m.s.more") }
        expect_raises(UTCP::InvalidArguments) { client.call("m.s.echo", {n: "x"}) }
      end
    end
  end

  it "reuses the process, restarts it after a crash and ends it" do
    client = UTCP::Client.new
    client.register(UTCP::MCP.new({"s" => fake}), name: "m")
    first = client.call("m.s.env")["pid"]
    client.call("m.s.env")["pid"].should eq(first)
    expect_raises(UTCP::TransportError, "crashed on purpose") { client.call("m.s.crash") }
    second = client.call("m.s.env")["pid"]
    second.should_not eq(first)
    client.deregister("m").should be_true
    alive?(second).should be_false
    client.register(UTCP::MCP.new({"s" => fake}), name: "m")
    third = client.call("m.s.env")["pid"]
    client.close
    alive?(third).should be_false
  end

  it "answers concurrent calls" do
    with_client({"s" => fake}) do |client, _|
      results = Channel(JSON::Any).new
      20.times { |n| spawn { results.send(client.call("m.s.echo", {n: n})["n"]) } }
      Array.new(20) { results.receive.as_i }.sort!.should eq((0...20).to_a)
    end
  end

  it "keeps secrets out of tools and other secrets out of the server" do
    ENV["UTCP_SPEC_SECRET"] = "x"
    with_client({"s" => fake(TOKEN: "${SECRET}")}) do |client, _|
      client.tools.to_json.should_not contain("s3cret")
      result = client.call("m.s.env")
      result["token"].should eq("s3cret")
      result["secret"].raw.should be_nil
    end
  ensure
    ENV.delete("UTCP_SPEC_SECRET")
  end

  it "finds servers named like the manual or with dots" do
    with_client({"m" => fake, "a" => fake, "a.b" => fake}) do |client, registration|
      registration.rejected.should be_empty
      client.call("m.echo", {n: 1}).should eq({"n" => 1})
      client.call("m.a.b.b.dotted").should eq([1, 2])
      client.call("m.a.echo", {n: 2}).should eq({"n" => 2})
    end
  end

  it "reads resources as tools" do
    with_client({"s" => fake("legacy")}, register_resources_as_tools: true) do |client, _|
      client.tool?("m.s.resource_notes").not_nil!.description.should contain("memo://notes")
      client.call("m.s.resource_notes")["contents"][0]["text"].should eq("remember")
    end
  end

  it "keeps the servers that work" do
    broken = UTCP::MCP::Server.new("sh", ["-c", "echo no luck >&2; exit 1"])
    with_client({"x" => broken, "s" => fake}) { |_, registration| registration.tools.size.should eq(8) }
    with_server(->(context : HTTP::Server::Context) { reply(context, "who?", status: 401) }) do |url, _|
      with_client({"x" => UTCP::MCP::Server.new(url: url), "s" => fake}) { |_, registration| registration.tools.size.should eq(8) }
    end
    expect_raises(UTCP::TransportError, "no luck") { with_client({"x" => broken}) { } }
    expect_raises(UTCP::ConfigurationError, "Cannot find") { with_client({"x" => UTCP::MCP::Server.new("utcp-no-such-program")}) { } }
    old = UTCP::MCP.from_json(%({"config": {"mcpServers": {"x": {"url": "https://example.com", "transport": "sse"}}}}))
    expect_raises(UTCP::ConfigurationError, "Streamable HTTP") { UTCP::Client.new.register(old) }
  end

  it "talks to modern servers over HTTP" do
    with_http_server("modern") do |url, seen|
      server = UTCP::MCP::Server.new(url: url, headers: {"X-Key" => "${SECRET}"})
      with_client({"s" => server}) do |client, registration|
        registration.tools.map(&.name).should_not contain("m.s.bad")
        client.tools.to_json.should_not contain("s3cret")
        client.call("m.s.echo", {region: "ø", n: 1})["n"].should eq(1)
        headers = seen.last[1]
        headers["Mcp-Method"].should eq("tools/call")
        headers["Mcp-Name"].should eq("echo")
        headers["Mcp-Param-Region"].should eq("=?base64?w7g=?=")
        headers["MCP-Protocol-Version"].should eq("2026-07-28")
        headers["X-Key"].should eq("s3cret")
        expect_raises(UTCP::ToolError, "broken") { client.call("m.s.fail") }
      end
      seen.map(&.[0]).uniq!.should eq(["POST"])
    end
  end

  it "keeps, renews and ends sessions of legacy servers over HTTP" do
    expired = false
    intercept = ->(context : HTTP::Server::Context, message : JSON::Any?) do
      gone = expired && message.try(&.["method"]?) == "tools/call"
      if gone
        expired = false
        reply(context, "gone", "text/plain", 404)
      end
      gone
    end
    with_http_server("legacy", intercept) do |url, seen|
      with_client({"s" => UTCP::MCP::Server.new(url: url, auth_token: "t")}, auth: UTCP::BasicAuth.new("a", "b")) do |client, _|
        client.call("m.s.echo", {n: 1}).should eq({"n" => 1})
        seen.last[1]["MCP-Protocol-Version"].should eq("2025-06-18")
        seen.last[1]["Authorization"].should eq("Bearer t")
        seen.last[1]["Mcp-Method"]?.should be_nil
        expired = true
        client.call("m.s.echo", {n: 2}).should eq({"n" => 2})
      end
      seen.last[0].should eq("DELETE")
    end
  end

  it "reads answers from event streams, also resumed ones" do
    hold = Channel(Nil).new
    id = JSON::Any.new(nil)
    intercept = ->(context : HTTP::Server::Context, message : JSON::Any?) do
      if context.request.method == "GET"
        context.request.headers["Last-Event-ID"].should eq("e1")
        context.response.content_type = "text/event-stream"
        context.response.print(%(data: {"jsonrpc":"2.0","id":#{id.to_json},"result":{"content":[{"type":"text","text":"done"}]}}\n\n))
        context.response.flush
        # The stream may outlive the answer.
        hold.receive?
        true
      elsif message && message["method"]? == "tools/call"
        id = message["id"]
        context.response.content_type = "text/event-stream"
        context.response.print("id: e1\nretry: 1\ndata:\n\n")
        true
      else
        false
      end
    end
    with_http_server("legacy", intercept) do |url, _|
      with_client({"s" => UTCP::MCP::Server.new(url: url)}) { |client, _| client.call("m.s.echo").should eq("done") }
      hold.close
    end
  end

  it "reports refusals instead of trying older versions" do
    with_server(->(context : HTTP::Server::Context) { reply(context, "who?", status: 401) }) do |url, seen|
      expect_raises(UTCP::HTTPError, "401") { with_client({"s" => UTCP::MCP::Server.new(url: url)}) { } }
      seen.size.should eq(1)
    end
    with_server(->(context : HTTP::Server::Context) { reply(context, "", status: 405) }) do |url, _|
      expect_raises(UTCP::TransportError, "HTTP+SSE") { with_client({"s" => UTCP::MCP::Server.new(url: url)}) { } }
    end
  end

  it "keeps remote manuals from reaching this machine" do
    ["http://localhost:1/mcp", "http://127.1/"].each do |url|
      tool = UTCP::Tool.new("t", via: UTCP::MCP.new({"s" => UTCP::MCP::Server.new(url: url)}))
      expect_raises(UTCP::SecurityError) { UTCP::Guard.reject_remote_loopback(URI.parse("https://example.com"), UTCP::Manual.new([tool])) }
    end
    expect_raises(UTCP::SecurityError, "HTTPS") { with_client({"s" => UTCP::MCP::Server.new(url: "http://example.com")}) { } }
  end

  it "validates and encodes header annotations" do
    [%({"properties": {"a": {"type": "number", "x-mcp-header": "A"}}}),
     %({"properties": {"a": {"type": "string", "x-mcp-header": "a b"}}}),
     %({"properties": {"a": {"type": "string", "x-mcp-header": "A"}, "b": {"type": "string", "x-mcp-header": "a"}}}),
     %({"properties": {"a": {"type": "array", "items": {"type": "string", "x-mcp-header": "A"}}}})].each do |schema|
      UTCP::MCP::ParameterHeaders.problem(json(schema)).should_not be_nil
    end
    nested = json(%({"properties": {"a": {"properties": {"x-mcp-header": {"type": "boolean", "x-mcp-header": "Deep"}}}}}))
    UTCP::MCP::ParameterHeaders.build(nested, json(%({"a": {"x-mcp-header": true}})).as_h)["Mcp-Param-Deep"].should eq("true")
    UTCP::MCP::ParameterHeaders.build(nested, json(%({"a": null})).as_h).should be_empty
    {"us-west1" => "us-west1", " padded " => "=?base64?IHBhZGRlZCA=?=", "line1\nline2" => "=?base64?bGluZTEKbGluZTI=?=",
     "=?base64?literal?=" => "=?base64?PT9iYXNlNjQ/bGl0ZXJhbD89?="}.each do |value, encoded|
      UTCP::MCP::ParameterHeaders.encode(value).should eq(encoded)
    end
  end
end
