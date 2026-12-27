require "socket"

# :nodoc:
#
# Keeps manuals, specifications and servers from steering requests to places the user did
# not choose. Manuals are remote input: they name the URLs this process connects to.
module UTCP::Guard
  # Kept verbatim instead of parsed, as the host or port may be a placeholder.
  private ORIGIN = %r{\A\s*[A-Za-z][A-Za-z0-9+.\-]*://([^/?#\\]*)}

  # Raises unless *uri* is HTTPS, or HTTP to this machine.
  def self.ensure_secure(uri : URI, context : String) : Nil
    host = uri.host.presence
    scheme = uri.scheme.try(&.downcase)
    return if host && (scheme == "https" || (scheme == "http" && loopback?(host)))
    raise SecurityError.new("#{context}: #{describe(uri)} must use HTTPS, or HTTP to localhost")
  end

  # Raises if arguments moved a request to this machine: only the template may name it.
  def self.ensure_loopback_declared(template : String, uri : URI, context : String) : Nil
    return if !loopback?(uri) || loopback_template?(template)
    raise SecurityError.new("#{context}: arguments may not direct a request to this machine (#{describe(uri)})")
  end

  # Raises if a manual from a remote *source* has tools that reach into this machine.
  def self.reject_remote_loopback(source : URI, manual : Manual) : Nil
    return if loopback?(source)
    manual.tools.each do |tool|
      urls(tool.call_template.raw).each do |value|
        url = value.as_s?
        next unless url && (loopback_template?(url) || loopback_url?(url))
        raise SecurityError.new("Manual from #{describe(source)} points tool #{tool.name} at this machine (#{url})")
      end
    end
  end

  private def self.urls(raw : Hash(String, JSON::Any)) : Array(JSON::Any)
    urls = [raw["url"]?, raw["auth"]?.try(&.as_h?).try(&.["token_url"]?)]
    servers = raw["config"]?.try(&.as_h?).try(&.["mcpServers"]?).try(&.as_h?)
    servers.try &.each_value { |server| urls << server.as_h?.try(&.["url"]?) }
    urls.compact
  end

  def self.loopback?(uri : URI) : Bool
    uri.host.try { |host| loopback?(host) } || false
  end

  # Covers every spelling the resolver accepts, such as `127.1`, `0x7f000001`,
  # `localhost.` and `::ffff:127.0.0.1`. The unspecified address also connects locally.
  def self.loopback?(host : String) : Bool
    host = host.strip.downcase.lchop('[').rchop(']').partition('%')[0].rstrip('.')
    return true if host == "localhost" || host.ends_with?(".localhost")
    if v4 = ipv4(host)
      return local_ipv4?(v4)
    end
    return false unless v6 = Socket::IPAddress.parse_v6_fields?(host)
    return false unless v6.to_slice[0, 5].all?(&.zero?)
    case v6[5]
    when 0xffff then local_ipv4?(v6[6].to_u32 << 16 | v6[7])
    when      0 then v6[6] == 0 && v6[7] <= 1
    else             false
    end
  end

  # Returns whether *template* names this machine, whatever its placeholders become.
  def self.loopback_template?(template : String) : Bool
    return false unless authority = template.match(ORIGIN).try(&.[1])
    host = authority.rpartition('@')[2]
    host = host.starts_with?('[') ? host.partition(']')[0] : host.partition(':')[0]
    !host.includes?('{') && loopback?(host)
  end

  # Parsing decodes the host, which `loopback_template?` reads verbatim.
  private def self.loopback_url?(url : String) : Bool
    loopback?(URI.parse(url))
  rescue URI::Error
    false
  end

  def self.same_origin?(a : URI, b : URI) : Bool
    origin(a) == origin(b)
  end

  # Leaves out the query and user info, which may hold credentials.
  def self.describe(uri : URI) : String
    port = uri.port.try { |number| ":#{number}" }
    "#{uri.scheme}://#{uri.host}#{port}#{uri.path}"
  end

  private def self.origin(uri : URI) : {String?, String?, Int32?}
    scheme = uri.scheme.try(&.downcase)
    {scheme, uri.host.try(&.downcase), uri.port || URI.default_port(scheme || "")}
  end

  private def self.local_ipv4?(address : UInt32) : Bool
    address >> 24 == 127 || address == 0
  end

  # Parses like `inet_aton`: one to four decimal, octal or hexadecimal parts, the last of
  # which fills the remaining bytes.
  private def self.ipv4(host : String) : UInt32?
    parts = host.split('.')
    return if parts.size > 4
    numbers = parts.map do |part|
      number = if hex = part.lchop?("0x")
                 hex.empty? ? 0_u32 : hex.to_u32?(16)
               elsif part.size > 1 && part.starts_with?('0')
                 part.to_u32?(8)
               else
                 part.to_u32?
               end
      number || return
    end
    last = numbers.pop
    return if numbers.any? { |number| number > 255 }
    return if last.to_u64 >= 1_u64 << (8 * (4 - numbers.size))
    numbers.each_with_index.reduce(last) { |address, (number, index)| address | number << (24 - 8 * index) }
  end
end
