# frozen_string_literal: true

module FakeAzureBlob
  # Create Container, Get Container Properties, Delete Container and List Blobs.
  module ContainerOperations
    # 3 to 63 lowercase letters, digits and single dashes, starting with a letter or a digit.
    CONTAINER_NAME = /\A[a-z0-9](?!.*--)[a-z0-9-]{1,61}[a-z0-9]\z/

    private

    def create_container(request, _access)
      name = request.container_name
      raise AzureError.new("InvalidResourceName") unless name.match?(CONTAINER_NAME)
      raise AzureError.new("ContainerAlreadyExists") if storage.container(name)

      public_access = request.header("x-ms-blob-public-access")
      unless public_access.nil? || %w[container blob].include?(public_access)
        raise AzureError.new("InvalidHeaderValue", details: { "HeaderName" => "x-ms-blob-public-access", "HeaderValue" => public_access })
      end

      container = storage.create_container(name, public_access:, metadata: metadata_from(request))
      Response.new(201, { "ETag" => container.etag, "Last-Modified" => container.last_modified.httpdate })
    end

    def get_container_properties(request, _access)
      container = container!(request)

      headers = {
        "Last-Modified" => container.last_modified.httpdate,
        "ETag" => container.etag,
        "x-ms-lease-status" => "unlocked",
        "x-ms-lease-state" => "available",
        "x-ms-has-immutability-policy" => "false",
        "x-ms-has-legal-hold" => "false",
        "x-ms-default-encryption-scope" => "$account-encryption-key",
        "x-ms-deny-encryption-scope-override" => "false",
        "x-ms-immutable-storage-with-versioning-enabled" => "false",
      }
      headers["x-ms-blob-public-access"] = container.public_access if container.public_access
      container.metadata.each { |name, value| headers["x-ms-meta-#{name}"] = value }
      Response.new(200, headers)
    end

    def delete_container(request, _access)
      container!(request)
      storage.delete_container(request.container_name)
      Response.new(202)
    end

    # Blobs are listed by name. With a delimiter, the names that share a "folder" are listed once as a BlobPrefix.
    def list_blobs(request, _access)
      container = container!(request)
      prefix = request.query("prefix").to_s
      delimiter = request.query("delimiter")

      entries = container.blobs.keys.select { |name| name.start_with?(prefix) }.map do |name|
        folder_end = delimiter && name.index(delimiter, prefix.length)
        folder_end ? name[0, folder_end + delimiter.length] : name
      end.uniq.sort
      page, next_marker = page_of(entries, request)

      items = page.map do |name|
        blob = container.blobs[name]
        blob ? blob_list_xml(blob, request) : "<BlobPrefix><Name>#{xml_escape(name)}</Name></BlobPrefix>"
      end

      xml = %(<?xml version="1.0" encoding="utf-8"?><EnumerationResults ServiceEndpoint="#{service_endpoint(request)}" ContainerName="#{xml_escape(container.name)}">) +
        listing_parameters_xml(request) +
        "<Blobs>#{items.join}</Blobs>#{next_marker_xml(next_marker)}</EnumerationResults>"
      Response.new(200, { "Content-Type" => "application/xml", "Transfer-Encoding" => "chunked" }, xml)
    end

    def blob_list_xml(blob, request)
      properties = {
        "Creation-Time" => blob.created_at.httpdate,
        "Last-Modified" => blob.last_modified.httpdate,
        "Etag" => unquote(blob.etag),
        "Content-Length" => blob.size,
        "Content-Type" => blob.content_type,
        "Content-Encoding" => blob.content_encoding,
        "Content-Language" => blob.content_language,
        "Content-CRC64" => nil,
        "Content-MD5" => blob.content_md5,
        "Cache-Control" => blob.cache_control,
        "Content-Disposition" => blob.content_disposition,
        "BlobType" => blob.type,
        "AccessTier" => blob.block_blob? ? "Hot" : nil,
        "AccessTierInferred" => blob.block_blob? ? "true" : nil,
        "LeaseStatus" => "unlocked",
        "LeaseState" => "available",
        "ServerEncrypted" => "true",
      }
      properties.delete("AccessTier") unless blob.block_blob?
      properties.delete("AccessTierInferred") unless blob.block_blob?
      properties_xml = properties.map { |name, value| value.nil? ? "<#{name} />" : "<#{name}>#{xml_escape(value)}</#{name}>" }.join

      tags_xml = if request.query("include").to_s.split(",").include?("tags") && blob.tags.any?
        "<Tags><TagSet>#{blob.tags.map { |key, value| "<Tag><Key>#{xml_escape(key)}</Key><Value>#{xml_escape(value)}</Value></Tag>" }.join}</TagSet></Tags>"
      end

      "<Blob><Name>#{xml_escape(blob.name)}</Name><Properties>#{properties_xml}</Properties>#{metadata_xml(blob.metadata, request)}#{tags_xml}<OrMetadata /></Blob>"
    end
  end
end
