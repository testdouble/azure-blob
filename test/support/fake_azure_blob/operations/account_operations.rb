# frozen_string_literal: true

require "base64"
require "rexml/document"

module FakeAzureBlob
  # List Containers and Get User Delegation Key.
  module AccountOperations
    # Azure signs user delegation SAS with keys that last at most 7 days.
    MAX_DELEGATION_KEY_LIFETIME = 7 * 24 * 60 * 60

    private

    def list_containers(request, _access)
      prefix = request.query("prefix").to_s
      names = storage.containers.keys.select { |name| name.start_with?(prefix) }.sort
      page, next_marker = page_of(names, request)

      containers = page.map do |name|
        container = storage.container(name)
        <<~XML
          <Container><Name>#{xml_escape(name)}</Name><Properties><Last-Modified>#{container.last_modified.httpdate}</Last-Modified><Etag>#{container.etag}</Etag><LeaseStatus>unlocked</LeaseStatus><LeaseState>available</LeaseState>#{public_access_xml(container)}<DefaultEncryptionScope>$account-encryption-key</DefaultEncryptionScope><DenyEncryptionScopeOverride>false</DenyEncryptionScopeOverride><HasImmutabilityPolicy>false</HasImmutabilityPolicy><HasLegalHold>false</HasLegalHold><ImmutableStorageWithVersioningEnabled>false</ImmutableStorageWithVersioningEnabled></Properties>#{metadata_xml(container.metadata, request)}</Container>
        XML
      end

      xml = %(<?xml version="1.0" encoding="utf-8"?><EnumerationResults ServiceEndpoint="#{service_endpoint(request)}">) +
        listing_parameters_xml(request) +
        "<Containers>#{containers.join.delete("\n")}</Containers>#{next_marker_xml(next_marker)}</EnumerationResults>"
      Response.new(200, { "Content-Type" => "application/xml", "Transfer-Encoding" => "chunked" }, xml)
    end

    # Only Entra ID tokens can ask for a user delegation key. The key signs SAS URLs for the token's identity.
    def get_user_delegation_key(request, access)
      raise AzureError.new("AuthenticationFailed", details: { "AuthenticationErrorDetail" => "Only authentication scheme Bearer is supported" }) unless access == :bearer

      document = REXML::Document.new(request.body)
      start = key_info_time(document, "Start")
      expiry = key_info_time(document, "Expiry")
      if expiry <= start || expiry > clock.now + MAX_DELEGATION_KEY_LIFETIME || expiry <= clock.now
        raise AzureError.new("InvalidXmlNodeValue", details: { "XmlNodeName" => "Expiry", "XmlNodeValue" => expiry.iso8601 })
      end

      fields = {
        oid: identity.principal_id(request.header("authorization").split(" ", 2).last),
        tid: Identity::TENANT_ID,
        start: start.iso8601,
        expiry: expiry.iso8601,
        service: "b",
        version: request.header("x-ms-version") || BlobService::API_VERSION,
      }
      key = authorization.user_delegation_key(**fields)

      xml = %(<?xml version="1.0" encoding="utf-8"?><UserDelegationKey>) +
        "<SignedOid>#{fields[:oid]}</SignedOid><SignedTid>#{fields[:tid]}</SignedTid>" +
        "<SignedStart>#{fields[:start]}</SignedStart><SignedExpiry>#{fields[:expiry]}</SignedExpiry>" +
        "<SignedService>#{fields[:service]}</SignedService><SignedVersion>#{fields[:version]}</SignedVersion>" +
        "<Value>#{Base64.strict_encode64(key)}</Value></UserDelegationKey>"
      Response.new(200, { "Content-Type" => "application/xml" }, xml)
    rescue REXML::ParseException
      raise AzureError.new("InvalidXmlDocument")
    end

    def key_info_time(document, name)
      value = document.elements["KeyInfo/#{name}"]&.text
      raise AzureError.new("InvalidXmlDocument") if value.nil?

      Time.iso8601(value).utc
    rescue ArgumentError
      raise AzureError.new("InvalidXmlNodeValue", details: { "XmlNodeName" => name, "XmlNodeValue" => value })
    end

    MARKER_PREFIX = "fake!"

    # One page of a listing: the names from marker on, at most maxresults of them,
    # and the marker of the next page (nil on the last page). A marker is the next name, encoded.
    def page_of(names, request)
      marker = request.query("marker").to_s
      names = names.select { |name| name >= name_in_marker(marker, request) } unless marker.empty?

      max_results = max_results(request)
      page = names.first(max_results)
      next_name = names[max_results]
      [ page, next_name && "#{MARKER_PREFIX}#{Base64.urlsafe_encode64(next_name)}" ]
    end

    def name_in_marker(marker, request)
      raise ArgumentError unless marker.start_with?(MARKER_PREFIX)

      Base64.urlsafe_decode64(marker.delete_prefix(MARKER_PREFIX))
    rescue ArgumentError
      listing = request.container_name ? "ListBlobs" : "ListContainers"
      raise AzureError.new("InvalidQueryParameterValue", details: { "QueryParameterName" => "marker", "QueryParameterValue" => marker, "Reason" => "Invalid #{listing} marker." })
    end

    # Azure lists at most 5000 names, even when asked for more.
    def max_results(request)
      value = request.query("maxresults")
      return limits[:max_list_results] if value.nil?

      number = Integer(value, 10, exception: false)
      if number.nil?
        raise AzureError.new("InvalidQueryParameterValue", details: { "QueryParameterName" => "maxresults", "QueryParameterValue" => value, "Reason" => "Not a valid integer." })
      elsif number < 1
        raise AzureError.new("OutOfRangeQueryParameterValue", details: { "QueryParameterName" => "maxresults", "QueryParameterValue" => value, "MinimumAllowed" => "1", "MaximumAllowed" => "2147483647" })
      end
      [ number, limits[:max_list_results] ].min
    end

    def service_endpoint(request)
      "http://#{request.header("host")}/#{account_name}/"
    end

    # Azure repeats the prefix, marker, maxresults and delimiter it was given. Over 5000, maxresults says 5000.
    def listing_parameters_xml(request)
      %w[prefix marker maxresults delimiter].filter_map do |name|
        value = request.query(name)
        value = max_results(request).to_s if name == "maxresults" && value
        tag = { "prefix" => "Prefix", "marker" => "Marker", "maxresults" => "MaxResults", "delimiter" => "Delimiter" }[name]
        "<#{tag}>#{xml_escape(value)}</#{tag}>" if value
      end.join
    end

    def next_marker_xml(next_marker)
      next_marker ? "<NextMarker>#{next_marker}</NextMarker>" : "<NextMarker />"
    end

    def public_access_xml(container)
      container.public_access ? "<PublicAccess>#{container.public_access}</PublicAccess>" : ""
    end

    # Metadata is listed when the request asks for it with include=metadata.
    def metadata_xml(metadata, request)
      return "" unless request.query("include").to_s.split(",").include?("metadata")

      "<Metadata>#{metadata.map { |name, value| "<#{name}>#{xml_escape(value)}</#{name}>" }.join}</Metadata>"
    end
  end
end
