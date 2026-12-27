require "json"
require "json-schema"
require "log"
require "uri"

# Calls tools directly over their native protocols, as described by UTCP manuals.
#
# ```
# client = UTCP::Client.new("utcp.json")
# client.call("weather.get_weather", {location: "Oslo"})
# ```
module UTCP
  VERSION = {{ `shards version "#{__DIR__}"`.chomp.stringify }}

  # Version of the UTCP specification written into new manuals.
  PROTOCOL_VERSION = "1.1.0"

  # :nodoc:
  Log = ::Log.for("utcp")
end

require "./utcp/errors"
require "./utcp/schemas"
require "./utcp/document"
require "./utcp/auth"
require "./utcp/call_template"
require "./utcp/tool"
require "./utcp/manual"
require "./utcp/variables"
require "./utcp/search"
require "./utcp/config"
require "./utcp/protocol"
require "./utcp/client"
require "./utcp/environment"
require "./utcp/openapi"
require "./utcp/http"
require "./utcp/sse"
require "./utcp/text"
require "./utcp/file"
require "./utcp/cli"
require "./utcp/mcp"
