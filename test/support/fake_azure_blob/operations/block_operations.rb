# frozen_string_literal: true

require "base64"
require "rexml/document"

module FakeAzureBlob
  # Put Block, Put Block From URL, Put Block List and Get Block List.
  # Blocks wait in the container, uncommitted, until Put Block List turns them into the blob.
  module BlockOperations
    # Block ids are base64 of at most 64 bytes.
    MAX_BLOCK_ID_SIZE = 64

    private

    def put_block(request, _access)
      container = container!(request)
      check_not_another_blob_type(container, request.blob_name)
      block_id = block_id(request, container)
      check_size(request.body, limits[:put_block_max_size])
      check_md5(request.body, request.header("content-md5"))

      container.uncommitted_blocks[request.blob_name][block_id] = request.body
      Response.new(201, { "x-ms-request-server-encrypted" => "true" }.merge(block_checksum_headers(request, request.body)))
    end

    # The block is a range of another blob (x-ms-source-range), which can be any type of blob.
    def put_block_from_url(request, _access)
      container = container!(request)
      check_not_another_blob_type(container, request.blob_name)
      block_id = block_id(request, container)
      range = request.header("x-ms-source-range")
      source = read_copy_source(request, range:)
      check_size(source.body, limits[:put_block_max_size])

      # A range that ends past the end of the source gets fewer bytes than asked for.
      first, last = range.to_s.match(/\Abytes=(\d+)-(\d+)\z/)&.captures&.map(&:to_i)
      if first && source.body.bytesize != last - first + 1
        raise AzureError.new("CannotVerifyCopySource", message: "The source request body for copy source does not match requested length to write on target.")
      end

      container.uncommitted_blocks[request.blob_name][block_id] = source.body
      Response.new(201, { "x-ms-content-crc64" => crc64(source.body), "x-ms-request-server-encrypted" => "true" })
    end

    # Each block in the list is looked up in the uncommitted blocks (Uncommitted), in the blocks of the blob
    # as it is (Committed), or in both, uncommitted first (Latest). A missing block fails the whole list.
    def put_block_list(request, _access)
      container = container!(request)
      existing = container.blobs[request.blob_name]
      check_not_another_blob_type(container, request.blob_name)
      check_conditions(request, existing)
      check_md5(request.body, request.header("content-md5"))

      uncommitted = container.uncommitted_blocks[request.blob_name]
      committed = existing ? existing.committed_blocks.to_h : {}
      blocks = block_list(request.body).map do |kind, block_id|
        data = case kind
        when "Uncommitted" then uncommitted[block_id]
        when "Committed" then committed[block_id]
        else uncommitted[block_id] || committed[block_id]
        end
        raise AzureError.new("InvalidBlockList") unless data

        [ block_id, data ]
      end
      raise AzureError.new("BlockCountExceedsLimit") if blocks.size > limits[:max_committed_blocks]

      blob = Blob.new(name: request.blob_name, type: "BlockBlob", data: blocks.map(&:last).join, created_at: clock.now, etag: storage.next_etag)
      blob.content_type = present(request.header("x-ms-blob-content-type")) || "application/octet-stream"
      blob.content_encoding = present(request.header("x-ms-blob-content-encoding"))
      blob.content_language = present(request.header("x-ms-blob-content-language"))
      blob.cache_control = present(request.header("x-ms-blob-cache-control"))
      blob.content_disposition = present(request.header("x-ms-blob-content-disposition"))
      # Azure saves this checksum without checking it: each block was checked when it was sent.
      blob.content_md5 = present(request.header("x-ms-blob-content-md5"))
      blob.metadata = metadata_from(request)
      blob.tags = tags_from(request)
      blob.committed_blocks = blocks

      store(container, blob, replacing: existing)
      Response.new(201, write_headers(blob).merge(block_checksum_headers(request, request.body)))
    end

    def get_block_list(request, _access)
      container = container!(request)
      blob = container.blobs[request.blob_name]
      uncommitted = container.uncommitted_blocks.fetch(request.blob_name, {})
      raise AzureError.new("BlobNotFound") if blob.nil? && uncommitted.empty?

      list_type = request.query("blocklisttype") || "committed"
      committed_xml = blob&.committed_blocks.to_a.map { |id, data| block_xml(id, data) }.join
      uncommitted_xml = uncommitted.map { |id, data| block_xml(id, data) }.join

      xml = +%(<?xml version="1.0" encoding="utf-8"?><BlockList>)
      xml << "<CommittedBlocks>#{committed_xml}</CommittedBlocks>" if %w[committed all].include?(list_type)
      xml << "<UncommittedBlocks>#{uncommitted_xml}</UncommittedBlocks>" if %w[uncommitted all].include?(list_type)
      xml << "</BlockList>"

      headers = { "Content-Type" => "application/xml", "Transfer-Encoding" => "chunked" }
      headers.merge!("ETag" => blob.etag, "Last-Modified" => blob.last_modified.httpdate, "x-ms-blob-content-length" => blob.size.to_s) if blob
      Response.new(200, headers, xml)
    end

    def block_xml(id, data)
      "<Block><Name>#{id}</Name><Size>#{data.bytesize}</Size></Block>"
    end

    # [ [ "Latest", "MDAwMDAw" ], ... ] from the XML body of Put Block List.
    def block_list(body)
      document = REXML::Document.new(body)
      raise AzureError.new("InvalidXmlDocument") unless document.root&.name == "BlockList"

      document.root.elements.map { |element| [ element.name, element.text.to_s ] }
    rescue REXML::ParseException
      # Azure points at the place it stopped reading. The fake points at the end of the body.
      lines = body.split("\n", -1)
      raise AzureError.new("InvalidXmlDocument", details: { "LineNumber" => lines.size.to_s, "LinePosition" => (lines.last.to_s.size + 1).to_s, "Reason" => "Error parsing Xml content" })
    end

    # Every block of a blob must have an id of the same length.
    def block_id(request, container)
      block_id = request.query("blockid")
      if block_id.nil?
        raise AzureError.new("MissingRequiredQueryParameter", status: 400, message: "A query parameter that's mandatory for this request is not specified.", details: { "QueryParameterName" => "blockid" })
      end

      decoded = Base64.strict_decode64(block_id)
      raise ArgumentError if decoded.bytesize > MAX_BLOCK_ID_SIZE

      other_ids = container.uncommitted_blocks.fetch(request.blob_name, {}).keys + container.blobs[request.blob_name]&.committed_blocks.to_a.map(&:first)
      raise AzureError.new("InvalidBlobOrBlock") if other_ids.any? { |other_id| Base64.strict_decode64(other_id).bytesize != decoded.bytesize }

      block_id
    rescue ArgumentError
      raise AzureError.new("InvalidQueryParameterValue", details: { "QueryParameterName" => "blockid", "QueryParameterValue" => block_id, "Reason" => "Not a valid base64 string." })
    end

    # Blocks only go into block blobs. Azure refuses to turn an append blob into a block blob this way.
    def check_not_another_blob_type(container, name)
      blob = container.blobs[name]
      raise AzureError.new("InvalidBlobType") if blob && !blob.block_blob?
    end
  end
end
