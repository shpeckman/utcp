# :nodoc:
#
# Adds credentials to requests, and fetches and keeps the OAuth2 tokens for them.
class UTCP::Authenticator
  private record Token, value : String, expires_at : Time::Instant?

  # Tokens are renewed this long before they expire.
  private EXPIRY_MARGIN = 30.seconds

  # Every part of the credentials identifies the token: another issuer, secret or scope
  # must not receive it.
  @tokens = {} of {String, String, String, String?} => Token
  @lock = Mutex.new

  def apply(auth : Auth?, headers : ::HTTP::Headers, query : URI::Params) : Nil
    case auth
    when APIKeyAuth
      raise ConfigurationError.new("API key for #{auth.var_name} is empty") if auth.api_key.empty?
      case auth.location
      in .header? then Guarded::HTTP.set_header(headers, auth.var_name, auth.api_key)
      in .query?  then query[auth.var_name] = auth.api_key
      in .cookie?
        cookie = "#{auth.var_name}=#{auth.api_key}"
        Guarded::HTTP.set_header(headers, "Cookie", headers["Cookie"]?.try { |others| "#{others}; #{cookie}" } || cookie)
      end
    when BasicAuth
      headers["Authorization"] = basic(auth.username, auth.password)
    when OAuth2Auth
      Guarded::HTTP.set_header(headers, "Authorization", "Bearer #{token(auth)}")
    end
  end

  private def basic(username : String, password : String) : String
    "Basic #{Base64.strict_encode("#{username}:#{password}")}"
  end

  private def token(auth : OAuth2Auth) : String
    key = {auth.token_url, auth.client_id, auth.client_secret, auth.scope}
    @lock.synchronize do
      token = @tokens[key]?
      if token.nil? || token.expires_at.try { |time| time <= Time.instant }
        token = @tokens[key] = fetch_token(auth)
      end
      token.value
    end
  end

  # Servers accept client credentials in the body, in a header, or both.
  private def fetch_token(auth : OAuth2Auth) : Token
    uri = Guarded::URL.parse(auth.token_url)
    form = URI::Params{"grant_type" => "client_credentials"}
    auth.scope.try { |scope| form["scope"] = scope unless scope.empty? }
    headers = ::HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded", "Accept" => "application/json"}
    begin
      with_secret = URI::Params.parse(form.to_s)
      with_secret["client_id"] = auth.client_id
      with_secret["client_secret"] = auth.client_secret
      request_token(uri, headers, with_secret)
    rescue HTTPError
      headers["Authorization"] = basic(auth.client_id, auth.client_secret)
      request_token(uri, headers, form)
    end
  end

  private def request_token(uri : URI, headers : ::HTTP::Headers, form : URI::Params) : Token
    now = Time.instant
    response = Guarded::HTTP.request("POST", uri, "OAuth2 token", headers: headers, body: form.to_s)
    answer = JSON.parse(response.body).as_h?
    value = answer.try(&.["access_token"]?).try(&.as_s?)
    raise TransportError.new("#{Guarded::URL.describe(uri)} returned no access_token") unless value
    seconds = answer.try(&.["expires_in"]?).try { |any| any.as_i64? || any.as_s?.try(&.to_i64?) }
    # Without a lifetime the token is kept, as the reference implementation does.
    Token.new(value, seconds.try { |count| now + count.clamp(0, 31_536_000).seconds - EXPIRY_MARGIN })
  rescue ex : JSON::ParseException
    raise TransportError.new("#{Guarded::URL.describe(uri)} returned an invalid token response", ex)
  end
end
