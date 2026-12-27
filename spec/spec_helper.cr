# Must come first: it may turn this program into a server.
require "../lib/mcp/spec/support/fake_mcp_server"
require "spec"
require "http/server"
require "../src/utcp"

Log.setup(:none)

record Seen, method : String, resource : String, headers : HTTP::Headers, body : String do
  def params : URI::Params
    URI::Params.parse(resource.partition('?')[2])
  end
end

# Runs a server on a free loopback port while the block runs, and records its requests.
def with_server(handler : HTTP::Server::Context ->, &)
  seen = [] of Seen
  server = HTTP::Server.new do |context|
    request = context.request
    seen << Seen.new(request.method, request.resource, request.headers.dup, request.body.try(&.gets_to_end) || "")
    handler.call(context)
  end
  address = server.bind_tcp("127.0.0.1", 0)
  spawn { server.listen }
  Fiber.yield
  begin
    yield "http://127.0.0.1:#{address.port}", seen
  ensure
    server.close
  end
end

def json(text : String) : JSON::Any
  JSON.parse(text)
end

def reply(context : HTTP::Server::Context, body : String, type = "application/json", status = 200) : Nil
  context.response.status_code = status
  context.response.content_type = type
  context.response.print(body)
end

def redirect(context : HTTP::Server::Context, location : String, status = 302) : Nil
  context.response.status_code = status
  context.response.headers["Location"] = location
end

# Returns a client with the one tool `m.t`, called through *via*.
def client_for(via, inputs = nil, variables = {} of String => String) : UTCP::Client
  manual = UTCP::Manual.new([UTCP::Tool.new("t", inputs: inputs, via: via)])
  client = UTCP::Client.new(UTCP::Config.new(variables: variables))
  client.register(UTCP::Text.new(manual.to_json, allowed_communication_protocols: ["cli", "http", "mcp", "sse", "text"]), name: "m")
  client
end
