require "./spec_helper"

private def fake(mode = "modern", **env) : UTCP::MCP::Server
  variables = {"MCP_FAKE_SERVER" => mode}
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

private def with_recorded_server(fake : FakeMCPServer, &)
  seen = [] of HTTP::Headers
  server = HTTP::Server.new do |context|
    seen << context.request.headers.dup
    answer = fake.answer(JSON.parse(context.request.body.not_nil!))
    answer ? reply(context, answer) : reply(context, "", status: 202)
  end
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
  {"modern", "legacy"}.each do |mode|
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

  it "keeps secrets out of tools and other secrets out of the server" do
    ENV["MCP_SPEC_SECRET"] = "x"
    with_client({"s" => fake(TOKEN: "${SECRET}")}) do |client, _|
      client.tools.to_json.should_not contain("s3cret")
      result = client.call("m.s.env")
      result["token"].should eq("s3cret")
      result["secret"].raw.should be_nil
    end
  ensure
    ENV.delete("MCP_SPEC_SECRET")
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

  it "sends the credentials of the manual, unless the server has its own" do
    fake = FakeMCPServer.new("modern")
    with_recorded_server(fake) do |url, seen|
      own = UTCP::MCP::Server.new(url: url, auth_token: "${SECRET}")
      with_client({"a" => UTCP::MCP::Server.new(url: url), "b" => own}, auth: UTCP::BasicAuth.new("u", "${SECRET}")) do |client, _|
        client.tools.to_json.should_not contain("s3cret")
        client.call("m.a.echo", {region: "ø"}).should eq({"region" => "ø"})
        seen.last["Authorization"].should eq("Basic #{Base64.strict_encode("u:s3cret")}")
        seen.last["Mcp-Param-Region"].should eq("=?base64?w7g=?=")
        client.call("m.b.echo")
        seen.last["Authorization"].should eq("Bearer s3cret")
      end
    end
  end

  it "keeps remote manuals from reaching this machine" do
    ["http://localhost:1/mcp", "http://127.1/"].each do |url|
      tool = UTCP::Tool.new("t", via: UTCP::MCP.new({"s" => UTCP::MCP::Server.new(url: url)}))
      expect_raises(UTCP::SecurityError) { UTCP::Guard.reject_remote_loopback(URI.parse("https://example.com"), UTCP::Manual.new([tool]), UTCP::Client.new) }
    end
    expect_raises(UTCP::SecurityError, "HTTPS") { with_client({"s" => UTCP::MCP::Server.new(url: "http://example.com")}) { } }
  end
end
