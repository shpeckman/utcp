# :nodoc:
module UTCP::Guard
  # Raises if a manual from a remote *source* has tools that reach into this machine.
  #
  # Manuals are remote input, and name the URLs this process connects to.
  def self.reject_remote_loopback(source : URI, manual : Manual, client : Client) : Nil
    return if Guarded::URL.loopback?(source)
    manual.tools.each do |tool|
      client.urls(tool.call_template).each do |url|
        next unless Guarded::URL.loopback_template?(url) || Guarded::URL.loopback_url?(url)
        raise SecurityError.new("Manual from #{Guarded::URL.describe(source)} points tool #{tool.name} at this machine (#{url})")
      end
    end
  end
end
