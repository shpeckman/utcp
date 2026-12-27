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

require "./utcp/utcp/errors"
require "./utcp/utcp/schemas"
require "./utcp/utcp/document"
require "./utcp/utcp/auth"
require "./utcp/utcp/call_template"
require "./utcp/utcp/tool"
require "./utcp/utcp/manual"
require "./utcp/utcp/variables"
require "./utcp/utcp/search"
require "./utcp/utcp/config"
require "./utcp/utcp/protocol"
require "./utcp/utcp/client"
require "./utcp/utcp/environment"
require "./utcp/openapi"
require "./utcp/http"
require "./utcp/sse"
require "./utcp/text"
require "./utcp/file"
require "./utcp/cli"
require "./utcp/mcp"
