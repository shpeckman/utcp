---
title: Adding a protocol
description: How to support another call template type
tags: [protocols, extending]
---

# Adding a protocol

Subclass `UTCP::Protocol` and register it under its `call_template_type`. Each client creates its own instance.

```crystal
struct Shout
  include JSON::Serializable
  getter call_template_type : String = "shout"
  getter word : String

  def initialize(@word)
  end
end

class ShoutProtocol < UTCP::Protocol
  def discover(template : UTCP::CallTemplate, client : UTCP::Client) : UTCP::Manual
    UTCP::Manual.new([UTCP::Tool.new("shout", via: Shout.new("hey"))])
  end

  def call(tool : UTCP::Tool, template : UTCP::CallTemplate, arguments : Hash(String, JSON::Any), client : UTCP::Client) : JSON::Any
    JSON::Any.new(template.options(Shout).word.upcase)
  end
end

UTCP::Protocol.register("shout") { ShoutProtocol.new }
```

Variables in `template` are already replaced and arguments are validated. Override `#stream` to yield partial results (with `yield`, not a captured `&block`), `#literal_fields` to protect fields from variable replacement, `#urls` if the template names URLs elsewhere than in `url`, so that remote manuals cannot point them at this machine, `#release` to end what is kept for one manual, and `#close` to release everything. Raise subclasses of `UTCP::Error`.
