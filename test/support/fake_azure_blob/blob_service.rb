# frozen_string_literal: true

require "cgi"
require "digest"
require "securerandom"
require "time"
require_relative "operations/account_operations"
require_relative "operations/container_operations"
require_relative "operations/blob_operations"
require_relative "operations/block_operations"
require_relative "operations/copy_operations"

module FakeAzureBlob
  # Answers the Azure Blob REST API from the data in Storage.
  #
  # Each request is first named after its Azure operation ("PutBlock", "GetBlob"...), the name faults match on.
  # Then its credentials are checked, and the method named after the operation (put_block, get_blob...) answers it.
  class BlobService
    include AccountOperations
    include ContainerOperations
    include BlobOperations
    include BlockOperations
    include CopyOperations

    API_VERSION = "2024-05-04"

    # Azure's limits. Tests can lower them, e.g. to send a blob through the path for big blobs with a few bytes.
    LIMITS = {
      put_blob_max_size: 5000 * 1024 * 1024,
      put_block_max_size: 4000 * 1024 * 1024,
      append_block_max_size: 100 * 1024 * 1024,
      copy_blob_from_url_max_size: 256 * 1024 * 1024,
      put_blob_from_url_max_size: 5000 * 1024 * 1024,
      max_committed_blocks: 50_000,
      max_append_blocks: 50_000,
      max_list_results: 5000,
    }

    IDENTITY_PATHS = [ "/msi/token", "/metadata/identity/oauth2/token" ]

    TAG_CHARACTERS = /\A[a-zA-Z0-9 +\-.\/:=_]*\z/

    # Operations by [ method, restype, comp ] for the account, then for a container.
    ACCOUNT_OPERATIONS = {
      [ "GET", nil, "list" ] => "ListContainers",
      [ "POST", "service", "userdelegationkey" ] => "GetUserDelegationKey",
    }
    CONTAINER_OPERATIONS = {
      [ "PUT", "container", nil ] => "CreateContainer",
      [ "GET", "container", nil ] => "GetContainerProperties",
      [ "HEAD", "container", nil ] => "GetContainerProperties",
      [ "DELETE", "container", nil ] => "DeleteContainer",
      [ "GET", "container", "list" ] => "ListBlobs",
    }
    # Operations by [ method, comp ] for a blob.
    BLOB_OPERATIONS = {
      [ "PUT", nil ] => "PutBlob",
      [ "GET", nil ] => "GetBlob",
      [ "HEAD", nil ] => "GetBlobProperties",
      [ "DELETE", nil ] => "DeleteBlob",
      [ "PUT", "block" ] => "PutBlock",
      [ "PUT", "blocklist" ] => "PutBlockList",
      [ "GET", "blocklist" ] => "GetBlockList",
      [ "PUT", "appendblock" ] => "AppendBlock",
      [ "GET", "tags" ] => "GetBlobTags",
      [ "PUT", "tags" ] => "SetBlobTags",
    }

    # The comp values of the Azure Blob API, including the ones the fake does not implement.
    # Azure refuses any other comp with 400, and the ones the fake does not implement get 501.
    AZURE_COMPS = %w[
      acl appendblock batch block blocklist blobs copy expiry immutabilityPolicies incrementalcopy lease legalhold list
      metadata page pagelist properties query rename seal snapshot stats tags tier undelete userdelegationkey
    ]

    # Names the Azure operation of a request, or returns nil when the fake does not know it.
    def self.operation_for(request)
      return "GetToken" if IDENTITY_PATHS.include?(request.path)

      method = request.method
      comp = request.query("comp")
      restype = request.query("restype")

      if request.blob_name
        operation = BLOB_OPERATIONS[[ method, comp ]]
        request.header("x-ms-copy-source") ? copy_operation(operation, request) : operation
      elsif request.container_name
        CONTAINER_OPERATIONS[[ method, restype, comp ]]
      else
        ACCOUNT_OPERATIONS[[ method, restype, comp ]]
      end
    end

    # A request with x-ms-copy-source reads its content from another blob.
    def self.copy_operation(operation, request)
      case operation
      when "PutBlock"
        "PutBlockFromUrl"
      when "PutBlob"
        if request.header("x-ms-requires-sync").to_s.casecmp?("true")
          "CopyBlobFromUrl"
        elsif request.header("x-ms-blob-type")
          "PutBlobFromUrl"
        else
          "CopyBlob"
        end
      end
    end

    attr_reader :limits

    # local_address: a lambda returning [ host, port ] of the server, to read copy sources on this fake directly.
    def initialize(account_name:, storage:, authorization:, identity:, clock:, limits: {}, local_address: -> { [] })
      @account_name = account_name
      @storage = storage
      @authorization = authorization
      @identity = identity
      @clock = clock
      @limits = LIMITS.merge(limits)
      @local_address = local_address
    end

    def call(request)
      request.operation ||= self.class.operation_for(request)
      return identity.token_response(request) if request.operation == "GetToken"

      storage.synchronize { finish(request, perform(request)) }
    rescue AzureError => error
      error_response(request, error)
    end

    # The answer Azure gives for an error: the code in a header and in an XML body, the message in the status line.
    def error_response(request, error)
      request_id = SecureRandom.uuid
      message = "#{error.message}\nRequestId:#{request_id}\nTime:#{clock.now.iso8601(7)}"
      details = error.details.map { |name, value| "<#{name}>#{xml_escape(value)}</#{name}>" }.join
      body = %(<?xml version="1.0" encoding="utf-8"?><Error><Code>#{error.code}</Code><Message>#{xml_escape(message)}</Message>#{details}</Error>)

      response = Response.new(error.status, error.headers.dup, body)
      response.reason = error.message
      response.headers["x-ms-error-code"] = error.code
      finish(request, response, request_id:)

      if error.status == 304
        # Not Modified has no body.
        response.body = ""
      elsif request.head?
        # The answer to HEAD has no body either, and Azure sends it chunked.
        response.body = ""
        response.headers["Transfer-Encoding"] = "chunked"
      else
        response.headers["Content-Type"] = "application/xml"
      end

      case error.early
      when :authentication
        response.headers["Server"] = "Microsoft-HTTPAPI/2.0"
        response.headers.delete("x-ms-version")
      when :query
        response.headers.delete("x-ms-version")
        response.headers.delete("x-ms-error-code")
      end
      response
    end

    private

    attr_reader :account_name, :storage, :authorization, :identity, :clock

    def perform(request)
      comp = request.query("comp")
      raise AzureError.new("InvalidQueryParameterValue", early: :query) if comp && !AZURE_COMPS.include?(comp)
      unless request.operation
        raise AzureError.new("NotImplemented", status: 501, message: "The fake Azure Blob service does not implement this operation: #{request.method} #{request.target}")
      end
      if request.query("snapshot") || request.query("versionid")
        raise AzureError.new("NotImplemented", status: 501, message: "The fake Azure Blob service does not implement snapshots and versions.")
      end
      raise AzureError.new("OutOfRangeInput") if request.blob_name.to_s.size > 1024

      access = authorization.authenticate(request, request.operation)
      if access == :anonymous
        authorization.check_anonymous(request.operation, request.container_name && storage.container(request.container_name))
      end
      check_timeout(request)

      send(handler_name(request.operation), request, access)
    end

    # "PutBlockFromUrl" => :put_block_from_url
    def handler_name(operation)
      operation.gsub(/([a-z])([A-Z])/, '\1_\2').downcase.to_sym
    end

    # The headers Azure adds to every answer of the blob service.
    def finish(request, response, request_id: SecureRandom.uuid)
      response.headers["Server"] = "Windows-Azure-Blob/1.0 Microsoft-HTTPAPI/2.0"
      response.headers["x-ms-request-id"] = request_id
      response.headers["x-ms-version"] = request.header("x-ms-version") || API_VERSION
      client_request_id = request.header("x-ms-client-request-id")
      response.headers["x-ms-client-request-id"] = client_request_id if client_request_id
      response.headers["Date"] = clock.now.httpdate
      response
    end

    # The timeout parameter is the number of seconds Azure has to answer, more than 0.
    # Azure takes a few milliseconds for any request, so under 5 milliseconds it always gives up with OperationTimedOut.
    def check_timeout(request)
      timeout = request.query("timeout")
      return if timeout.nil?

      seconds = timeout_seconds(timeout)
      details = { "QueryParameterName" => "timeout", "QueryParameterValue" => timeout }
      if seconds.nil?
        raise AzureError.new("InvalidQueryParameterValue", details: details.merge("Reason" => "Not a valid int or double."), early: :query)
      elsif seconds <= 0
        raise AzureError.new("InvalidQueryParameterValue", details:, early: :query)
      elsif seconds < 0.005
        raise AzureError.new("OperationTimedOut")
      end
    end

    # Azure reads the timeout as a 32-bit integer, or else as a decimal number.
    def timeout_seconds(timeout)
      if timeout.match?(/\A[+-]?\d+\z/)
        seconds = timeout.to_i
        seconds if seconds.between?(-2**31, 2**31 - 1)
      else
        Float(timeout, exception: false)
      end
    end

    def container!(request)
      storage.container(request.container_name) || raise(AzureError.new("ContainerNotFound"))
    end

    def blob!(container, name)
      container.blobs[name] || raise(AzureError.new("BlobNotFound"))
    end

    # Content-MD5 checks the body of a request. Azure answers Md5Mismatch when it does not match.
    def check_md5(body, expected)
      return if expected.nil? || expected.empty? || expected == md5(body)

      raise AzureError.new("Md5Mismatch", details: { "UserSpecifiedMd5" => expected, "ServerCalculatedMd5" => md5(body) })
    end

    # Writing a blob over a blob of another type fails: an append blob stays an append blob.
    def check_blob_type(existing, type)
      raise AzureError.new("InvalidBlobType") if existing && existing.type != type
    end

    # Azure sends back the MD5 of a block when the client sent one, else its CRC64.
    def block_checksum_headers(request, data)
      if request.header("content-md5")
        { "Content-MD5" => md5(data) }
      else
        { "x-ms-content-crc64" => crc64(data) }
      end
    end

    def check_size(body, limit)
      raise AzureError.new("RequestBodyTooLarge", details: { "MaxLimit" => limit.to_s }) if body.bytesize > limit
    end

    # If-Match, If-None-Match, If-Modified-Since and If-Unmodified-Since, for a blob that may not exist yet.
    # A read that fails If-None-Match or If-Modified-Since gets 304 Not Modified, like in HTTP.
    def check_conditions(request, blob, read: false)
      if_match = request.header("if-match")
      if if_match && (blob.nil? || (if_match != "*" && if_match != blob.etag))
        raise AzureError.new("ConditionNotMet")
      end

      if_none_match = request.header("if-none-match")
      if if_none_match && blob && (if_none_match == "*" || if_none_match == blob.etag)
        raise AzureError.new("ConditionNotMet", status: 304) if read
        raise AzureError.new(if_none_match == "*" ? "BlobAlreadyExists" : "ConditionNotMet")
      end

      modified_since = http_date(request.header("if-modified-since"))
      if modified_since && blob && blob.last_modified.to_i <= modified_since.to_i
        raise AzureError.new("ConditionNotMet", status: read ? 304 : 412)
      end

      unmodified_since = http_date(request.header("if-unmodified-since"))
      if unmodified_since && blob && blob.last_modified.to_i > unmodified_since.to_i
        raise AzureError.new("ConditionNotMet")
      end
    end

    def http_date(value)
      value && Time.httpdate(value)
    rescue ArgumentError
      nil
    end

    # Custom metadata from the x-ms-meta- headers, with the names as the client sent them.
    # Names must be C# identifiers: letters, digits and underscores, not starting with a digit.
    def metadata_from(request)
      request.header_pairs.each_with_object({}) do |(name, value), metadata|
        next unless name.downcase.start_with?("x-ms-meta-")

        metadata_name = name[10..]
        raise AzureError.new("InvalidMetadata") unless metadata_name.match?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)

        metadata[metadata_name] = value
      end
    end

    # Tags from x-ms-tags, which is encoded like a query string: "project=azure-blob&team=storage".
    # Each pair needs exactly one =, so a value with a raw & or = makes the header invalid.
    def tags_from(request)
      value = request.header("x-ms-tags")
      return {} if value.nil? || value.empty?

      pairs = value.split("&", -1).map do |pair|
        raise AzureError.new("TagsHeaderInvalidFormat") unless pair.count("=") == 1

        pair.split("=", -1).map { |part| URI.decode_www_form_component(part) }
      end
      tags_of(pairs)
    rescue ArgumentError
      raise AzureError.new("InvalidTag")
    end

    # Azure keeps the tags sorted by name.
    def tags_of(pairs)
      names = pairs.map(&:first)
      raise AzureError.new("EmptyTagName") if names.any?(&:empty?)
      raise AzureError.new("DuplicateTagNames") if names.uniq.size < names.size

      tags = pairs.sort_by(&:first).to_h
      check_tags(tags)
      tags
    end

    # At most 10 tags, with names of up to 128 characters and values of up to 256, from a short list of characters.
    def check_tags(tags)
      raise AzureError.new("TagsTooLarge") if tags.size > 10

      tags.each do |key, value|
        raise AzureError.new("TagsTooLarge", details: { "TagName" => key }) if key.size > 128
        raise AzureError.new("TagsTooLarge", details: { "TagValue" => value }) if value.size > 256
        raise AzureError.new("InvalidTag", details: { "TagName" => key }) unless key.match?(TAG_CHARACTERS)
        raise AzureError.new("InvalidTag", details: { "TagValue" => value }) unless value.match?(TAG_CHARACTERS)
      end
    end

    def md5(data)
      Digest::MD5.base64digest(data)
    end

    def crc64(data)
      Crc64.base64digest(data)
    end

    def xml_escape(value)
      CGI.escapeHTML(value.to_s)
    end

    # ETags are quoted in headers but not in listings.
    def unquote(etag)
      etag.delete('"')
    end
  end
end
