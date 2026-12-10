# frozen_string_literal: true

require "json"
require "securerandom"

module FakeAzureBlob
  # Hands out Entra ID tokens like the managed identity endpoint of an App Service (/msi/token)
  # or of a VM (/metadata/identity/oauth2/token). The blob service accepts them as Bearer tokens.
  class Identity
    TENANT_ID = "f4ce0000-0000-4000-8000-000000000001"
    # The object id of the identity when the request does not name one.
    DEFAULT_PRINCIPAL_ID = "f4ce0000-0000-4000-8000-000000000002"
    TOKEN_LIFETIME = 24 * 60 * 60

    # The secret an App Service gives in IDENTITY_HEADER. Token requests must send it back in X-IDENTITY-HEADER.
    attr_reader :header

    def initialize(clock)
      @clock = clock
      @header = SecureRandom.hex(16)
      @tokens = {}
      @mutex = Mutex.new
    end

    def token_response(request)
      if request.path == "/msi/token" && request.header("x-identity-header") != header
        return json_response(401, error: "invalid_request", error_description: "The X-IDENTITY-HEADER header is missing or wrong.")
      elsif request.path != "/msi/token" && request.header("metadata") != "true"
        return json_response(400, error: "invalid_request", error_description: "Required metadata header not specified")
      end

      principal_id = request.query("principal_id") || request.query("object_id") || request.query("client_id") || DEFAULT_PRINCIPAL_ID
      token = "fake-token-#{SecureRandom.hex(16)}"
      expires_on = clock.now + TOKEN_LIFETIME
      @mutex.synchronize { @tokens[token] = { principal_id:, expires_on: } }

      json_response(
        200,
        access_token: token,
        expires_on: expires_on.to_i.to_s,
        expires_in: TOKEN_LIFETIME.to_s,
        resource: request.query("resource"),
        token_type: "Bearer",
        client_id: principal_id,
      )
    end

    # When the token expires, or nil when the fake never handed it out.
    def token_expiry(token)
      @mutex.synchronize { @tokens[token]&.fetch(:expires_on) }
    end

    def principal_id(token)
      @mutex.synchronize { @tokens[token]&.fetch(:principal_id) }
    end

    def clear
      @mutex.synchronize { @tokens.clear }
    end

    private

    attr_reader :clock

    def json_response(status, **fields)
      Response.new(status, { "Content-Type" => "application/json; charset=utf-8" }, JSON.generate(fields))
    end
  end
end
