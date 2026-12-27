require "./spec_helper"

# Returns at most one byte per read, so that every line ending is split.
private class Trickle < IO
  def initialize(@io : IO::Memory)
  end

  def read(slice : Bytes) : Int32
    slice.empty? ? 0 : @io.read(slice[0, 1])
  end

  def write(slice : Bytes) : Nil
  end
end

private def events(text : String) : Array({String, String?, String?})
  results = [IO::Memory.new(text), Trickle.new(IO::Memory.new(text))].map do |io|
    stream = UTCP::EventStream.new(io)
    list = [] of {String, String?, String?}
    while event = stream.next?
      list << {event.type, event.data, event.id}
    end
    list
  end
  results[0].should eq(results[1])
  results[0]
end

private def feed(context : HTTP::Server::Context, text : String) : Nil
  context.response.content_type = "text/event-stream; charset=utf-8"
  context.response.print(text)
  context.response.flush
end

# Serves raw answers, one connection each, and records the requests.
private def with_raw_server(answers : Array(String), &)
  seen = [] of String
  server = TCPServer.new("127.0.0.1", 0)
  spawn do
    answers.each do |answer|
      socket = server.accept? || break
      seen << String.build { |io| while (line = socket.gets) && !line.empty?
        io.puts line
      end }
      socket << answer
      socket.close
    end
  end
  begin
    yield "http://127.0.0.1:#{server.local_address.port}", seen
  ensure
    server.close
  end
end

private HEAD = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n"

private def chunk(text : String) : String
  "#{text.bytesize.to_s(16)}\r\n#{text}\r\n"
end

describe UTCP::EventStream do
  it "reads events with any line ending" do
    ["\n", "\r", "\r\n"].each do |ending|
      text = ["\uFEFFevent: a", "data: 1", "data:2", ": note", "id: 7", "", "data", "", "ø: x", "data: ø", "", "data: cut"].join(ending)
      events(text).should eq([{"a", "1\n2", "7"}, {"message", "", nil}, {"message", "ø", nil}])
    end
  end

  it "ignores bad ids and retry times" do
    stream = UTCP::EventStream.new(IO::Memory.new("id: a\0b\nretry: 5x\n\nretry: 20\n\nid\ndata: x\n\n"))
    stream.next?.not_nil!.retry.should eq(20.milliseconds)
    stream.next?.not_nil!.id.should eq("")
    stream.next?.should be_nil
  end

  it "refuses endless events" do
    text = "data: #{"x" * (UTCP::EventStream::MAX_EVENT_SIZE + 1)}"
    expect_raises(UTCP::TransportError, "exceeds") { UTCP::EventStream.new(IO::Memory.new(text)).next? }
  end
end

describe UTCP::SSE do
  it "collects events and filters them by type" do
    handler = ->(context : HTTP::Server::Context) { feed(context, "event: a\ndata: {\"n\":1}\n\ndata: plain\n\n") }
    with_server(handler) do |url, seen|
      client_for(UTCP::SSE.new("#{url}/{id}")).call("m.t", {id: "x", q: 1}).should eq([{"n" => 1}, "plain"])
      seen.last.method.should eq("GET")
      seen.last.resource.should eq("/x?q=1")
      seen.last.headers["Accept"].should eq("text/event-stream")
      client_for(UTCP::SSE.new(url, event_type: "message")).call("m.t").should eq(["plain"])
      client_for(UTCP::SSE.new(url, body_field: "body")).call("m.t", {body: {a: 1}})
      seen.last.method.should eq("POST")
      seen.last.body.should eq(%({"a":1}))
    end
  end

  it "yields events as they arrive and can be left early" do
    release = Channel(Nil).new
    handler = ->(context : HTTP::Server::Context) do
      feed(context, "data: 1\n\n")
      release.receive?
      nil
    end
    with_server(handler) do |url, _|
      seen = [] of JSON::Any
      client = client_for(UTCP::SSE.new(url))
      client.stream("m.t") { |event| seen << event; break }
      seen.should eq([1])
      expect_raises(IO::Error, "mine") { client.stream("m.t") { raise IO::Error.new("mine") } }
      release.close
    end
  end

  it "resumes lost connections from the last event" do
    answers = [HEAD + chunk("retry: 1\nid: 5\ndata: 1\n\n"), "", HEAD + chunk("data: 2\n\n") + "0\r\n\r\n"]
    with_raw_server(answers) do |url, seen|
      client_for(UTCP::SSE.new(url)).call("m.t").should eq([1, 2])
      seen.map(&.includes?("Last-Event-ID: 5")).should eq([false, true, true])
    end
  end

  it "does not repeat requests with a body, or when told not to" do
    [UTCP::SSE.new("URL", body_field: "body"), UTCP::SSE.new("URL", reconnect: false)].each do |via|
      with_raw_server([HEAD + chunk("retry: 1\ndata: 1\n\n")] * 2) do |url, seen|
        via = UTCP::SSE.from_json(via.to_json.sub("URL", url))
        expect_raises(UTCP::TransportError, "connection lost") { client_for(via).call("m.t", {body: "x"}) }
        seen.size.should eq(1)
      end
    end
  end

  it "refuses errors and other content types" do
    handler = ->(context : HTTP::Server::Context) do
      context.request.path == "/bad" ? reply(context, "no", status: 500) : reply(context, "{}")
    end
    with_server(handler) do |url, seen|
      expect_raises(UTCP::HTTPError, "500") { client_for(UTCP::SSE.new("#{url}/bad")).call("m.t") }
      expect_raises(UTCP::InvalidResponse, "application/json") { client_for(UTCP::SSE.new(url)).call("m.t") }
      seen.size.should eq(2)
    end
  end

  it "discovers a manual" do
    manual = UTCP::Manual.new([UTCP::Tool.new("t", via: UTCP::SSE.new("https://example.com"))])
    with_server(->(context : HTTP::Server::Context) { reply(context, manual.to_json) }) do |url, _|
      UTCP::Client.new.register(UTCP::SSE.new(url), name: "s").tools.map(&.name).should eq(["s.t"])
    end
  end
end
