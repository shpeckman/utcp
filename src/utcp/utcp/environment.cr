# :nodoc:
#
# Chooses what child processes see of this process's environment, which often holds secrets.
module UTCP::Environment
  # Enough to find programs and to behave like in a terminal.
  DEFAULT = {"PATH", "HOME", "LANG", "LC_ALL", "LC_CTYPE", "USER", "LOGNAME", "SHELL", "TZ", "TERM", "TMPDIR"}

  # Returns the variables named in *inherited* and those in *extra*, which win.
  def self.build(extra : Hash(String, String)?, inherited : Enumerable(String)? = nil) : Hash(String, String)
    result = {} of String => String
    (inherited || DEFAULT).each { |name| ENV[name]?.try { |value| result[name] = value } }
    extra.try { |values| result.merge!(values) }
    if name = result.find { |key, value| key.empty? || key.includes?('=') || key.includes?('\0') || value.includes?('\0') }.try(&.[0])
      raise ConfigurationError.new("Environment variable #{name.inspect} has an invalid name or value")
    end
    result
  end
end
