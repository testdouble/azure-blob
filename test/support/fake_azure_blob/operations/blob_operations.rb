# frozen_string_literal: true

module FakeAzureBlob
  # Put Blob, Get Blob, Get Blob Properties, Delete Blob, Append Block, Get Blob Tags and Set Blob Tags.
  module BlobOperations
    private

    # Creates a block blob with the body, or an empty append blob.
    def put_blob(request, _access)
      container = container!(request)
      existing = container.blobs[request.blob_name]
      check_conditions(request, existing)

      check_blob_type(existing, request.header("x-ms-blob-type")) if %w[BlockBlob AppendBlob].include?(request.header("x-ms-blob-type"))

      blob = case request.header("x-ms-blob-type")
      when "BlockBlob"
        check_size(request.body, limits[:put_blob_max_size])
        check_md5(request.body, request.header("content-md5"))
        check_md5(request.body, request.header("x-ms-blob-content-md5"))
        new_blob(request, "BlockBlob", request.body).tap { |blob| blob.content_md5 = md5(request.body) }
      when "AppendBlob"
        raise AzureError.new("InvalidHeaderValue", details: { "HeaderName" => "Content-Length", "HeaderValue" => request.body.bytesize.to_s }) unless request.body.empty?
        check_md5(request.body, request.header("content-md5"))
        new_blob(request, "AppendBlob", "").tap { |blob| blob.content_md5 = request.header("x-ms-blob-content-md5") }
      when "PageBlob"
        raise AzureError.new("NotImplemented", status: 501, message: "The fake Azure Blob service does not implement page blobs.")
      when nil
        raise AzureError.new("MissingRequiredHeader", details: { "HeaderName" => "x-ms-blob-type" })
      else
        raise AzureError.new("InvalidHeaderValue", details: { "HeaderName" => "x-ms-blob-type", "HeaderValue" => request.header("x-ms-blob-type") })
      end

      store(container, blob, replacing: existing)
      headers = write_headers(blob)
      if blob.block_blob?
        headers["Content-MD5"] = md5(request.body)
        headers["x-ms-content-crc64"] = crc64(request.body)
      end
      Response.new(201, headers)
    end

    def get_blob(request, access)
      blob = blob!(container!(request), request.blob_name)
      check_conditions(request, blob, read: true)
      range = requested_range(request, blob.size)
      headers = read_headers(blob, request, access)

      if range
        body = blob.data.byteslice(range)
        headers["Content-Range"] = "bytes #{range.begin}-#{range.end}/#{blob.size}"
        headers["x-ms-blob-content-md5"] = blob.content_md5 if blob.content_md5
        headers["Content-MD5"] = md5(body) if request.header("x-ms-range-get-content-md5") == "true"
        Response.new(206, headers, body)
      else
        headers["Content-MD5"] = blob.content_md5 if blob.content_md5
        Response.new(200, headers, blob.data)
      end
    end

    def get_blob_properties(request, access)
      blob = blob!(container!(request), request.blob_name)
      check_conditions(request, blob, read: true)

      headers = read_headers(blob, request, access)
      headers["Content-Length"] = blob.size.to_s
      headers["Content-MD5"] = blob.content_md5 if blob.content_md5
      Response.new(200, headers)
    end

    def delete_blob(request, _access)
      container = container!(request)
      blob = blob!(container, request.blob_name)
      check_conditions(request, blob)

      container.blobs.delete(blob.name)
      container.uncommitted_blocks.delete(blob.name)
      Response.new(202, { "x-ms-delete-type-permanent" => "true" })
    end

    def append_block(request, _access)
      if request.body.empty?
        raise AzureError.new("InvalidHeaderValue", details: { "HeaderName" => "Content-Length", "HeaderValue" => "0" })
      end

      blob = blob!(container!(request), request.blob_name)
      raise AzureError.new("InvalidBlobType") unless blob.append_blob?

      check_conditions(request, blob)
      check_size(request.body, limits[:append_block_max_size])
      check_md5(request.body, request.header("content-md5"))

      # x-ms-blob-condition-appendpos lets a client retry an append without writing the block twice.
      append_position = request.header("x-ms-blob-condition-appendpos")
      raise AzureError.new("AppendPositionConditionNotMet") if append_position && append_position.to_i != blob.size

      max_size = request.header("x-ms-blob-condition-maxsize")
      if max_size && blob.size + request.body.bytesize > max_size.to_i
        raise AzureError.new("MaxBlobSizeConditionNotMet", status: 412, message: "The max blob size condition specified was not met.")
      end
      raise AzureError.new("BlockCountExceedsLimit") if blob.append_block_count >= limits[:max_append_blocks]

      offset = blob.size
      blob.data << request.body
      blob.append_block_count += 1
      touch(blob)

      headers = write_headers(blob).merge(block_checksum_headers(request, request.body))
      headers["x-ms-blob-append-offset"] = offset.to_s
      headers["x-ms-blob-committed-block-count"] = blob.append_block_count.to_s
      Response.new(201, headers)
    end

    def get_blob_tags(request, _access)
      blob = blob!(container!(request), request.blob_name)

      tags = blob.tags.map { |key, value| "<Tag><Key>#{xml_escape(key)}</Key><Value>#{xml_escape(value)}</Value></Tag>" }
      xml = %(<?xml version="1.0" encoding="utf-8"?><Tags><TagSet>#{tags.join}</TagSet></Tags>)
      Response.new(200, { "Content-Type" => "application/xml" }, xml)
    end

    def set_blob_tags(request, _access)
      blob = blob!(container!(request), request.blob_name)

      document = REXML::Document.new(request.body)
      pairs = document.get_elements("Tags/TagSet/Tag").map do |tag|
        [ tag.elements["Key"]&.text.to_s, tag.elements["Value"]&.text.to_s ]
      end
      # Azure calls a name given twice invalid XML here.
      names = pairs.map(&:first)
      raise AzureError.new("InvalidXmlDocument") if names.uniq.size < names.size

      blob.tags = tags_of(pairs)
      Response.new(204)
    rescue REXML::ParseException
      raise AzureError.new("InvalidXmlDocument")
    end

    # A blob with the properties, metadata and tags of a Put Blob request.
    # Put Blob takes the standard headers (Content-Type...), the x-ms-blob- ones win when both are sent.
    def new_blob(request, type, data)
      blob = Blob.new(name: request.blob_name, type:, data:, created_at: clock.now, etag: storage.next_etag)
      blob.content_type = present(request.header("x-ms-blob-content-type")) || present(request.header("content-type")) || "application/octet-stream"
      blob.content_encoding = present(request.header("x-ms-blob-content-encoding")) || present(request.header("content-encoding"))
      blob.content_language = present(request.header("x-ms-blob-content-language")) || present(request.header("content-language"))
      blob.cache_control = present(request.header("x-ms-blob-cache-control")) || present(request.header("cache-control"))
      blob.content_disposition = present(request.header("x-ms-blob-content-disposition"))
      blob.metadata = metadata_from(request)
      blob.tags = tags_from(request)
      blob
    end

    # Writing a blob replaces the one at the same name, and drops its uncommitted blocks.
    def store(container, blob, replacing: nil)
      blob.created_at = replacing.created_at if replacing
      container.blobs[blob.name] = blob
      container.uncommitted_blocks.delete(blob.name)
    end

    def touch(blob)
      blob.etag = storage.next_etag
      blob.last_modified = clock.now
    end

    def write_headers(blob)
      {
        "ETag" => blob.etag,
        "Last-Modified" => blob.last_modified.httpdate,
        "x-ms-request-server-encrypted" => "true",
      }
    end

    # The properties a read sends back. A signed URL can replace some of them (rsct, rscd...).
    def read_headers(blob, request, access)
      overrides = access == :sas ? request : nil
      headers = {
        "Last-Modified" => blob.last_modified.httpdate,
        "x-ms-creation-time" => blob.created_at.httpdate,
        "ETag" => blob.etag,
        "Content-Type" => overrides&.query("rsct") || blob.content_type,
        "Content-Encoding" => overrides&.query("rsce") || blob.content_encoding,
        "Content-Language" => overrides&.query("rscl") || blob.content_language,
        "Content-Disposition" => overrides&.query("rscd") || blob.content_disposition,
        "Cache-Control" => overrides&.query("rscc") || blob.cache_control,
        "x-ms-blob-type" => blob.type,
        "x-ms-lease-status" => "unlocked",
        "x-ms-lease-state" => "available",
        "x-ms-server-encrypted" => "true",
        "Accept-Ranges" => "bytes",
      }.compact
      if blob.block_blob?
        headers["x-ms-access-tier"] = "Hot"
        headers["x-ms-access-tier-inferred"] = "true"
      end
      headers["x-ms-blob-committed-block-count"] = blob.append_block_count.to_s if blob.append_blob?
      headers["x-ms-tag-count"] = blob.tags.size.to_s if blob.tags.any?
      blob.metadata.each { |name, value| headers["x-ms-meta-#{name}"] = value }
      blob.copy&.each { |name, value| headers["x-ms-copy-#{name}"] = value }
      headers
    end

    # x-ms-range (or Range) as a Range of bytes, nil to read the whole blob.
    # A range that starts past the end of the blob is refused with 416. A range that ends before it starts is ignored.
    def requested_range(request, size)
      value = request.header("x-ms-range") || request.header("range")
      match = value&.match(/\Abytes=(\d+)-(\d*)\z/)
      return unless match

      first = match[1].to_i
      return if !match[2].empty? && match[2].to_i < first
      raise AzureError.new("InvalidRange", headers: { "Content-Range" => "bytes */#{size}" }) if first >= size

      last = match[2].empty? ? size - 1 : [ match[2].to_i, size - 1 ].min
      first..last
    end

    def present(value)
      value unless value.nil? || value.empty?
    end
  end
end
