---
title: Providing tools
description: How to describe your own tools in a manual
tags: [utcp, manuals]
---

# Providing tools

```crystal
struct WeatherArgs
  include JSON::Serializable
  getter location : String
end

tool = UTCP::Tool.new("get_weather",
  description: "Returns the current weather",
  inputs: WeatherArgs,
  via: UTCP::HTTP.new("https://example.com/weather"))

UTCP::Manual.new([tool]).to_json # serve this at /utcp
```
