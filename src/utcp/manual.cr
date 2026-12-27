module UTCP
  # Lists the tools of a provider, in the format served to clients.
  #
  # ```
  # UTCP::Manual.new([tool]).to_json # serve this, usually at /utcp
  # ```
  struct Manual
    include JSON::Serializable

    getter utcp_version : String = PROTOCOL_VERSION
    getter manual_version : String = "1.0.0"
    getter tools : Array(Tool)

    def initialize(@tools : Array(Tool), @manual_version : String = "1.0.0", @utcp_version : String = PROTOCOL_VERSION)
    end

    # Returns the manual in *document*.
    #
    # Raises `InvalidManual` when it is not one.
    def self.parse(document : JSON::Any) : Manual
      from_json(document.to_json)
    rescue ex : JSON::ParseException
      raise InvalidManual.new("Document is not a UTCP manual: #{ex.message.to_s.lines.first?}", ex)
    end
  end
end
