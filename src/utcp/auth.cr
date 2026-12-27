module UTCP
  # Holds the credentials a protocol sends along with a request.
  #
  # Values can reference variables, as in `"Bearer ${API_KEY}"`.
  abstract class Auth
    include JSON::Serializable

    use_json_discriminator "auth_type", {
      "api_key" => APIKeyAuth,
      "basic"   => BasicAuth,
      "oauth2"  => OAuth2Auth,
    }
  end

  # Sends a key in a header, a query parameter or a cookie.
  class APIKeyAuth < Auth
    enum Location
      Header
      Query
      Cookie
    end

    getter auth_type : String = "api_key"
    getter api_key : String
    getter var_name : String = "X-Api-Key"
    getter location : Location = Location::Header

    def initialize(@api_key, @var_name = "X-Api-Key", @location = Location::Header)
    end
  end

  # Sends a username and password as HTTP Basic credentials.
  class BasicAuth < Auth
    getter auth_type : String = "basic"
    getter username : String
    getter password : String

    def initialize(@username, @password)
    end
  end

  # Fetches a bearer token with the OAuth2 client credentials grant.
  class OAuth2Auth < Auth
    getter auth_type : String = "oauth2"
    getter token_url : String
    getter client_id : String
    getter client_secret : String
    getter scope : String?

    def initialize(@token_url, @client_id, @client_secret, @scope = nil)
    end
  end
end
