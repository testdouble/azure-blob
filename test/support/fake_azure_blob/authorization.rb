# frozen_string_literal: true

require "base64"
require "openssl"
require "time"

module FakeAzureBlob
  # Checks the credentials of a request the way Azure does, from the Azure documentation:
  # a Shared Key signature, a signed URL (SAS) or an Entra ID token. A request with none of them is anonymous.
  #
  # The checks do not reuse any code of the gem, so a signing bug in the gem fails here too.
  class Authorization
    # Azure refuses requests dated more than 15 minutes away from its own time.
    MAX_CLOCK_SKEW = 15 * 60

    # The SAS permissions each operation accepts. Any one of the letters is enough.
    SAS_PERMISSIONS = {
      "GetBlob" => "r",
      "GetBlobProperties" => "r",
      "GetBlockList" => "r",
      "PutBlob" => "cw",
      "PutBlobFromUrl" => "cw",
      "PutBlock" => "cw",
      "PutBlockFromUrl" => "cw",
      "PutBlockList" => "cw",
      "CopyBlob" => "cw",
      "CopyBlobFromUrl" => "cw",
      "AppendBlock" => "aw",
      "DeleteBlob" => "d",
      "GetBlobTags" => "t",
      "SetBlobTags" => "t",
    }

    # Where to get a token, sent with 401 answers.
    WWW_AUTHENTICATE = "Bearer authorization_uri=https://login.microsoftonline.com/#{Identity::TENANT_ID}/oauth2/authorize resource_id=https://storage.azure.com"

    # What anonymous requests can do in a public container.
    PUBLIC_BLOB_OPERATIONS = %w[GetBlob GetBlobProperties]
    PUBLIC_CONTAINER_OPERATIONS = %w[GetBlob GetBlobProperties ListBlobs GetContainerProperties]

    def initialize(account_name:, access_key:, clock:, identity:)
      @account_name = account_name
      @access_key = Base64.decode64(access_key)
      @clock = clock
      @identity = identity
    end

    # Returns how the request authenticated: :shared_key, :bearer, :sas or :anonymous.
    # Raises AzureError when the credentials are wrong or do not allow the operation.
    def authenticate(request, operation)
      authorization = request.header("authorization")

      if authorization
        scheme, credentials = authorization.split(" ", 2)
        case scheme
        when "SharedKey"
          check_shared_key(request, credentials.to_s)
          :shared_key
        when "Bearer"
          check_bearer_token(request, credentials.to_s)
          :bearer
        else
          raise AzureError.new("InvalidAuthenticationInfo", status: 400, message: "Authentication information is not given in the correct format. Check the value of Authorization header.")
        end
      elsif request.query("sig")
        check_sas(request, operation)
        :sas
      else
        :anonymous
      end
    end

    # Anonymous requests can only read the blobs of a public container. Azure asks for credentials otherwise,
    # even when the blob or the container does not exist.
    def check_anonymous(operation, container)
      allowed = case container&.public_access
      when "container" then PUBLIC_CONTAINER_OPERATIONS
      when "blob" then PUBLIC_BLOB_OPERATIONS
      else []
      end
      return if allowed.include?(operation)

      raise AzureError.new("NoAuthenticationInformation", headers: { "WWW-Authenticate" => WWW_AUTHENTICATE })
    end

    # The user delegation key handed out for these SAS fields. Azure keeps its key secret;
    # the fake derives it from the account key, so it can check a signed URL without remembering the key.
    def user_delegation_key(oid:, tid:, start:, expiry:, service:, version:)
      OpenSSL::HMAC.digest("sha256", access_key, [ oid, tid, start, expiry, service, version ].join("\n"))
    end

    private

    attr_reader :account_name, :access_key, :clock, :identity

    # https://learn.microsoft.com/rest/api/storageservices/authorize-with-shared-key
    def check_shared_key(request, credentials)
      account, signature = credentials.split(":", 2)
      check_request_date(request)

      string_to_sign = shared_key_string_to_sign(request)
      return if account == account_name && signature == sign(string_to_sign, access_key)

      raise authentication_failed("The MAC signature found in the HTTP request '#{signature}' is not the same as any computed signature. Server used following string to sign: '#{string_to_sign}'.")
    end

    def shared_key_string_to_sign(request)
      # Since version 2015-02-21 a zero Content-Length is signed as an empty string.
      content_length = request.header("content-length")
      content_length = nil if content_length == "0"
      # The Date line stays empty when the request is dated with x-ms-date.
      date = request.header("x-ms-date") ? nil : request.header("date")

      [
        request.method,
        request.header("content-encoding"),
        request.header("content-language"),
        content_length,
        request.header("content-md5"),
        request.header("content-type"),
        date,
        request.header("if-modified-since"),
        request.header("if-match"),
        request.header("if-none-match"),
        request.header("if-unmodified-since"),
        request.header("range"),
        *canonicalized_headers(request),
        canonicalized_resource(request),
      ].join("\n")
    end

    # Every x-ms- header, lowercase, sorted by name: "x-ms-date:Wed, 10 Dec 2026 05:00:00 GMT"
    def canonicalized_headers(request)
      request.headers
        .select { |name, _| name.start_with?("x-ms-") }
        .sort
        .map { |name, value| "#{name}:#{value.strip}" }
    end

    # The account, then the path as the client sent it, then each query parameter sorted by name:
    # "/devstoreaccount1/devstoreaccount1/container\ncomp:list\nrestype:container"
    # Path style URLs already start with the account, so it appears twice, like with Azurite.
    def canonicalized_resource(request)
      parameters = request.query_values.sort.map { |name, values| "#{name}:#{values.sort.join(",")}" }
      [ "/#{account_name}#{request.path}", *parameters ].join("\n")
    end

    def check_request_date(request)
      value = request.header("x-ms-date") || request.header("date")
      unless value
        raise authentication_failed("Request date header not specified.")
      end

      date = Time.httpdate(value)
      if date < clock.now - MAX_CLOCK_SKEW
        raise authentication_failed("Request date header too old: '#{value}'")
      elsif date > clock.now + MAX_CLOCK_SKEW
        raise authentication_failed("Request date header too far in the future: '#{value}'")
      end
    rescue ArgumentError
      raise authentication_failed("The Date header in the request is incorrect.")
    end

    def check_bearer_token(request, token)
      expires_on = identity.token_expiry(token)

      if expires_on.nil?
        raise AzureError.new("InvalidAuthenticationInfo", headers: { "WWW-Authenticate" => WWW_AUTHENTICATE }, details: { "AuthenticationErrorDetail" => "Signature validation failed. Signature is invalid." })
      elsif expires_on < clock.now
        raise AzureError.new("InvalidAuthenticationInfo", headers: { "WWW-Authenticate" => WWW_AUTHENTICATE }, details: { "AuthenticationErrorDetail" => "Lifetime validation failed. The token is expired." })
      end
    end

    # https://learn.microsoft.com/rest/api/storageservices/create-service-sas
    # https://learn.microsoft.com/rest/api/storageservices/create-user-delegation-sas
    def check_sas(request, operation)
      user_delegation = !request.query("skoid").nil?
      key = user_delegation ? user_delegation_key_of(request) : access_key
      strings_to_sign = sas_resources(request).map { |resource| sas_string_to_sign(request, resource, user_delegation:) }

      unless strings_to_sign.any? { |string_to_sign| request.query("sig") == sign(string_to_sign, key) }
        raise authentication_failed("Signature did not match. String to sign used was #{strings_to_sign.first}")
      end

      check_sas_time(request, user_delegation:)

      permissions = request.query("sp").to_s
      unless SAS_PERMISSIONS.fetch(operation, "").chars.any? { |letter| permissions.include?(letter) }
        raise AzureError.new("AuthorizationPermissionMismatch")
      end
    end

    # The blob the URL was signed for: "/blob/account/container/name".
    # On a path style URL, the gem's Entra ID signer puts the account in twice: "/blob/account/account/container/name".
    # Azure never sees path style URLs, so the fake accepts that form too, to run the Entra ID tests.
    def sas_resources(request)
      blob_path = [ request.container_name, request.blob_name ].compact.join("/")
      [ "/blob/#{account_name}/#{blob_path}", "/blob/#{account_name}/#{account_name}/#{blob_path}" ]
    end

    # The fields in the order of SAS version 2020-12-06 and later, which the gem signs (2024-05-04).
    def sas_string_to_sign(request, resource, user_delegation:)
      fields = [ request.query("sp"), request.query("st"), request.query("se"), resource ]
      if user_delegation
        fields += %w[skoid sktid skt ske sks skv saoid suoid scid].map { |name| request.query(name) }
      else
        fields << request.query("si")
      end
      fields += %w[sip spr sv sr snapshot ses rscc rscd rsce rscl rsct].map { |name| request.query(name) }
      fields.join("\n")
    end

    def check_sas_time(request, user_delegation:)
      now = clock.now
      start = request.query("st") && Time.iso8601(request.query("st"))
      expiry = Time.iso8601(request.query("se").to_s)

      # Without a start time, the URL is valid from now on.
      if expiry <= (start || now)
        raise authentication_failed("Signed expiry time [#{expiry.httpdate}] must be after signed start time [#{(start || now).httpdate}]")
      elsif start && now < start
        raise authentication_failed("This request is not authorized to perform this operation using this resource type: the signed start time [#{start.httpdate}] is in the future.")
      end

      if user_delegation && now > Time.iso8601(request.query("ske").to_s)
        raise authentication_failed("Signed key expiry time has passed.")
      end
    rescue ArgumentError
      raise authentication_failed("The signed start or expiry time is not a valid ISO 8601 time.")
    end

    # Azure checks credentials before the blob service gets the request.
    def authentication_failed(detail)
      AzureError.new("AuthenticationFailed", details: { "AuthenticationErrorDetail" => detail }, early: :authentication)
    end

    def user_delegation_key_of(request)
      user_delegation_key(
        oid: request.query("skoid"),
        tid: request.query("sktid"),
        start: request.query("skt"),
        expiry: request.query("ske"),
        service: request.query("sks"),
        version: request.query("skv"),
      )
    end

    def sign(string_to_sign, key)
      Base64.strict_encode64(OpenSSL::HMAC.digest("sha256", key, string_to_sign))
    end
  end
end
