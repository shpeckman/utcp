require "./spec_helper"

private alias Guard = UTCP::Guard

OK = ->(context : HTTP::Server::Context) { reply(context, %({"ok": true})) }

describe UTCP::HTTP do
  it "maps arguments to path, headers, query and body" do
    with_server(OK) do |url, seen|
      via = UTCP::HTTP.new("#{url}/users/{id}?v=1", method: :post, headers: {"X-Static" => "s"}, header_fields: ["X-Arg"])
      client = client_for(via)
      client.call("m.t", {"id" => "a/b &", "X-Arg" => 5, "body" => {"n" => 1}, "q" => ["x", "y z"], "flag" => true, "none" => nil})["ok"].should eq(true)
      request = seen.first
      request.method.should eq("POST")
      request.resource.should eq("/users/a%2Fb%20%26?v=1&q=x&q=y+z&flag=true")
      request.headers["X-Static"].should eq("s")
      request.headers["X-Arg"].should eq("5")
      request.headers["Content-Type"].should eq("application/json")
      request.body.should eq(%({"n":1}))
      client.call("m.t", {id: 1, body: nil})
      seen.last.body.should be_empty
    end
  end

  it "sends forms, and keeps an argument named body when there is no body field" do
    with_server(OK) do |url, seen|
      client_for(UTCP::HTTP.new(url, method: :post, content_type: "application/x-www-form-urlencoded"))
        .call("m.t", {body: {a: "1 2", b: [1, 2]}})
      seen.last.body.should eq("a=1+2&b=1&b=2")
      client_for(UTCP::HTTP.new(url, body_field: nil)).call("m.t", {body: "x"})
      seen.last.params["body"].should eq("x")
      seen.last.body.should be_empty
    end
  end

  it "returns JSON, text and errors" do
    handler = ->(context : HTTP::Server::Context) do
      case context.request.path
      when "/text"    then reply(context, "[1]", "text/plain")
      when "/problem" then reply(context, "[1]", "application/problem+json; charset=utf-8")
      when "/broken"  then reply(context, "[1")
      when "/empty"   then reply(context, "", status: 204)
      else                 reply(context, "gone", status: 410)
      end
    end
    with_server(handler) do |url, _|
      client = client_for(UTCP::HTTP.new("#{url}/{p}"))
      client.call("m.t", {p: "text"}).should eq("[1]")
      client.call("m.t", {p: "problem"}).should eq([1])
      client.call("m.t", {p: "broken"}).should eq("[1")
      client.call("m.t", {p: "empty"}).raw.should be_nil
      error = expect_raises(UTCP::HTTPError, "returned 410: gone") { client.call("m.t", {p: "x", key: "secret"}) }
      error.status.should eq(410)
      error.message.to_s.should_not contain("secret")
    end
  end

  it "authenticates with keys and passwords from variables" do
    with_server(OK) do |url, seen|
      call = ->(auth : UTCP::Auth) do
        client = client_for(UTCP::HTTP.new(url, auth: auth), variables: {"m_KEY" => "k&1"})
        client.call("m.t")
        client.tools.to_json.should_not contain("k&1")
        seen.last
      end
      call.call(UTCP::APIKeyAuth.new("Bearer ${KEY}", "Authorization")).headers["Authorization"].should eq("Bearer k&1")
      call.call(UTCP::APIKeyAuth.new("$KEY", "appid", :query)).params["appid"].should eq("k&1")
      call.call(UTCP::APIKeyAuth.new("$KEY", "sid", :cookie)).headers["Cookie"].should eq("sid=k&1")
      call.call(UTCP::BasicAuth.new("u", "$KEY")).headers["Authorization"].should eq("Basic #{Base64.strict_encode("u:k&1")}")
    end
  end

  it "fetches, caches and renews OAuth2 tokens" do
    lifetime = 3600
    handler = ->(context : HTTP::Server::Context) do
      if context.request.path != "/token"
        reply(context, "{}")
      elsif context.request.headers["Authorization"]?
        reply(context, {access_token: "abc", expires_in: lifetime}.to_json)
      else
        reply(context, "{}", status: 401)
      end
    end
    with_server(handler) do |url, seen|
      client = client_for(UTCP::HTTP.new(url, auth: UTCP::OAuth2Auth.new("#{url}/token", "id", "secret", "read")))
      2.times { client.call("m.t") }
      seen.map(&.resource).should eq(["/token", "/token", "/", "/"])
      URI::Params.parse(seen[0].body).to_h.should eq({"grant_type" => "client_credentials", "scope" => "read", "client_id" => "id", "client_secret" => "secret"})
      seen[1].body.should_not contain("secret")
      seen[2].headers["Authorization"].should eq("Bearer abc")

      lifetime = 1
      seen.clear
      client = client_for(UTCP::HTTP.new(url, auth: UTCP::OAuth2Auth.new("#{url}/token", "id", "other")))
      2.times { client.call("m.t") }
      seen.count(&.resource.==("/token")).should eq(4)
    end
  end

  it "keeps credentials on redirects within an origin and drops them on others" do
    with_server(OK) do |other, other_seen|
      handler = ->(context : HTTP::Server::Context) do
        case context.request.path
        when "/same" then redirect(context, "/ok")
        when "/away" then redirect(context, "#{other}/ok")
        when "/post" then redirect(context, "#{other}/ok", 307)
        when "/303"  then redirect(context, "#{other}/ok", 303)
        when "/loop" then redirect(context, "/loop")
        else              reply(context, "{}")
        end
      end
      with_server(handler) do |url, seen|
        via = UTCP::HTTP.new("#{url}/{p}", method: :post, headers: {"X-Custom" => "s", "Accept" => "a/b"}, auth: UTCP::APIKeyAuth.new("k", "X-MyApp"))
        client = client_for(via)
        client.call("m.t", {p: "same"})
        seen.last.headers["X-MyApp"].should eq("k")

        client.call("m.t", {p: "away", q: "1"})
        other_seen.last.resource.should eq("/ok")
        other_seen.last.headers["X-MyApp"]?.should be_nil
        other_seen.last.headers["X-Custom"]?.should be_nil
        other_seen.last.headers["Accept"].should eq("a/b")

        count = other_seen.size
        expect_raises(UTCP::SecurityError, "body") { client.call("m.t", {p: "post", body: {a: 1}}) }
        other_seen.size.should eq(count)
        client.call("m.t", {p: "303", body: {a: 1}})
        other_seen.last.method.should eq("GET")
        other_seen.last.body.should be_empty

        seen.clear
        expect_raises(UTCP::TransportError, "redirects") { client.call("m.t", {p: "loop"}) }
        seen.size.should eq(6)
      end
    end
  end

  it "refuses insecure URLs, also after a redirect" do
    expect_raises(UTCP::SecurityError, "HTTPS") { UTCP::Client.new.register(UTCP::HTTP.new("http://example.com/utcp")) }
    expect_raises(UTCP::SecurityError, "HTTPS") { client_for(UTCP::HTTP.new("http://localhost.evil.com/")).call("m.t") }
    with_server(->(context : HTTP::Server::Context) { redirect(context, "http://169.254.169.254/latest") }) do |url, _|
      expect_raises(UTCP::SecurityError, "169.254") { client_for(UTCP::HTTP.new(url)).call("m.t") }
    end
  end

  it "stops arguments from changing where a request goes" do
    client = client_for(UTCP::HTTP.new("http://{host}:1/x"))
    {"127.0.0.1", "localhost", "127.1", "2130706433"}.each do |host|
      expect_raises(UTCP::SecurityError, "may not direct") { client.call("m.t", {host: host}) }
    end
    client = client_for(UTCP::HTTP.new("http://127.0.0.1:1/users/{id}"))
    expect_raises(UTCP::SecurityError, "segments") { client.call("m.t", {id: ".."}) }
    expect_raises(UTCP::InvalidArguments, "id") { client.call("m.t") }
    expect_raises(UTCP::InvalidArguments, "id") { client.call("m.t", {id: ""}) }
    client = client_for(UTCP::HTTP.new("http://127.0.0.1:1/", header_fields: ["X-A"]))
    expect_raises(UTCP::SecurityError, "X-A") { client.call("m.t", {"X-A": "a\r\nX-B: c"}) }
  end

  it "discovers OpenAPI specifications in YAML, with credentials for the tools" do
    spec = <<-YAML
      openapi: 3.0.0
      info: {title: Pets}
      servers: [{url: /v1}]
      security: [{key: []}]
      components:
        securitySchemes:
          key: {type: apiKey, in: header, name: X-Key}
      paths:
        /pets/{id}:
          get:
            operationId: getPet
            parameters: [{name: id, in: path, required: true, schema: {type: integer}}]
            responses:
              200: {description: ok, content: {application/json: {schema: {type: object}}}}
      YAML
    handler = ->(context : HTTP::Server::Context) do
      context.request.path == "/spec.yaml" ? reply(context, spec, "text/yaml") : reply(context, "{}")
    end
    with_server(handler) do |url, seen|
      client = UTCP::Client.new(UTCP::Config.new(variables: {"pets_SECRET" => "s3cret"}))
      template = UTCP::HTTP.new("#{url}/spec.yaml", auth_tools: UTCP::APIKeyAuth.new("${SECRET}", "x-key"))
      client.register(template, name: "pets").tools.map(&.name).should eq(["pets.getPet"])
      client.tool?("pets.getPet").try(&.outputs["type"]).should eq("object")
      client.tools.to_json.should_not contain("s3cret")
      client.call("pets.getPet", {id: 7})
      seen.last.resource.should eq("/v1/pets/7")
      seen.last.headers["X-Key"].should eq("s3cret")
      seen.first.headers["X-Key"]?.should be_nil
    end
  end
end

describe UTCP::Guard do
  it "recognizes every spelling of this machine" do
    ["localhost", "LOCALHOST.", "a.localhost", "127.0.0.1", "127.9.9.9", "127.0.0.1.", "127.1", "2130706433", "0177.0.0.1",
     "0x7f000001", "0x7f.1", "0.0.0.0", "0", "::1", "[::1]", "::", "[::ffff:127.0.0.1]", "::ffff:7f00:1", "::ffff:0:0",
     "0:0:0:0:0:0:0:1", "::1%lo"].each { |host| {host, Guard.loopback?(host)}.should eq({host, true}) }
    ["example.com", "localhost.evil.com", "127.0.0.1.evil.com", "128.0.0.1", "10.0.0.1", "1.2.3.4.5", "", "abc", "::2", "::ffff:1.2.3.4",
     "2001:db8::1", "4294967296", "127.0.0.256"].each { |host| {host, Guard.loopback?(host)}.should eq({host, false}) }
  end

  it "judges templates by the host they name literally" do
    Guard.loopback_template?("http://localhost:{port}/x").should be_true
    Guard.loopback_template?("http://user@127.0.0.1/x").should be_true
    Guard.loopback_template?("http://[::1]:80/{x}").should be_true
    Guard.loopback_template?("http://{host}/x").should be_false
    Guard.loopback_template?("http://example.com/localhost").should be_false
  end

  it "keeps remote manuals away from this machine" do
    remote, local = URI.parse("https://example.com/utcp"), URI.parse("http://localhost/utcp")
    tool = UTCP::Tool.new("t", via: UTCP::HTTP.new("http://127.0.0.1:9200/"))
    expect_raises(UTCP::SecurityError) { Guard.reject_remote_loopback(remote, UTCP::Manual.new([tool])) }
    Guard.reject_remote_loopback(local, UTCP::Manual.new([tool]))
    tool = UTCP::Tool.new("t", via: UTCP::HTTP.new("https://example.com/", auth: UTCP::OAuth2Auth.new("http://localhost/token", "i", "s")))
    expect_raises(UTCP::SecurityError) { Guard.reject_remote_loopback(remote, UTCP::Manual.new([tool])) }
  end

  it "sees through encoded hosts in remote manuals" do
    ["http://%6cocalhost:9200/t", "http://127.0.0.%31/t"].each do |url|
      tool = UTCP::Tool.new("t", via: UTCP::HTTP.new("https://example.com/", auth: UTCP::OAuth2Auth.new(url, "i", "s")))
      expect_raises(UTCP::SecurityError) { Guard.reject_remote_loopback(URI.parse("https://example.com"), UTCP::Manual.new([tool])) }
    end
  end

  it "treats default ports as the same origin" do
    Guard.same_origin?(URI.parse("https://a.com/x"), URI.parse("https://A.com:443/y")).should be_true
    Guard.same_origin?(URI.parse("https://a.com"), URI.parse("http://a.com")).should be_false
    Guard.same_origin?(URI.parse("https://a.com"), URI.parse("https://a.com:8443")).should be_false
  end
end
