# frozen_string_literal: true

require "net/http"
require "rexml/document"
require "securerandom"

module FakeAzureBlob
  # Copy Blob From URL, Put Blob From URL and Copy Blob. Put Block From URL reads its source the same way.
  module CopyOperations
    LOOPBACK_HOSTS = [ "127.0.0.1", "localhost", "::1", "[::1]" ]

    private

    # One request that copies a block blob of at most 256 MiB. Azure refuses any other source with
    # 409 CannotVerifyCopySource, before reading it. Azurite copies them anyway.
    def copy_blob_from_url(request, _access)
      container = container!(request)
      existing = container.blobs[request.blob_name]
      check_blob_type(existing, "BlockBlob")
      check_conditions(request, existing)
      source = read_copy_source(request)

      if source_header(source, "x-ms-blob-type") != "BlockBlob"
        raise AzureError.new("CannotVerifyCopySource", message: "The copy source must be a block blob.")
      end
      if source.body.bytesize > limits[:copy_blob_from_url_max_size]
        raise AzureError.new("CannotVerifyCopySource", message: "The source request body for synchronous copy is too large and exceeds the maximum permissible limit (#{limits[:copy_blob_from_url_max_size] / 1024 / 1024}MB).")
      end

      blob = copy_of(source, request, type: "BlockBlob")
      store(container, blob, replacing: existing)
      headers = write_headers(blob).merge("x-ms-copy-id" => blob.copy["id"], "x-ms-copy-status" => "success", "x-ms-content-crc64" => crc64(blob.data))
      Response.new(202, headers)
    end

    # Any type of source up to 5000 MiB, written as a block blob with the properties of the request.
    # Without properties or metadata in the request, the copy keeps those of the source.
    def put_blob_from_url(request, _access)
      container = container!(request)
      existing = container.blobs[request.blob_name]
      check_blob_type(existing, "BlockBlob")
      check_conditions(request, existing)
      source = read_copy_source(request)
      if source.body.bytesize > limits[:put_blob_from_url_max_size]
        raise AzureError.new("CannotVerifyCopySource", message: "The source request body is too large and exceeds the maximum permissible limit (#{limits[:put_blob_from_url_max_size] / 1024 / 1024}MB).")
      end

      blob = new_blob(request, "BlockBlob", source.body)
      blob.content_md5 = md5(source.body)
      unless request.header("x-ms-copy-source-blob-properties").to_s.casecmp?("false")
        blob.content_type = source_header(source, "Content-Type") unless present(request.header("x-ms-blob-content-type")) || present(request.header("content-type"))
        blob.content_disposition ||= source_header(source, "Content-Disposition")
        blob.metadata = source_metadata(source) if blob.metadata.empty?
      end
      store(container, blob, replacing: existing)
      Response.new(201, write_headers(blob).merge("x-ms-content-crc64" => crc64(blob.data)))
    end

    # Copy Blob is asynchronous in Azure. The fake finishes every copy before it answers.
    def copy_blob(request, _access)
      container = container!(request)
      existing = container.blobs[request.blob_name]
      check_conditions(request, existing)
      source = read_copy_source(request)
      check_blob_type(existing, source_header(source, "x-ms-blob-type"))

      blob = copy_of(source, request, type: source_header(source, "x-ms-blob-type"))
      store(container, blob, replacing: existing)
      headers = { "ETag" => blob.etag, "Last-Modified" => blob.last_modified.httpdate, "x-ms-copy-id" => blob.copy["id"], "x-ms-copy-status" => "success" }
      Response.new(202, headers)
    end

    # The copy keeps the content properties of the source. It keeps the source metadata too,
    # unless the request sends metadata of its own.
    def copy_of(source, request, type:)
      blob = Blob.new(name: request.blob_name, type:, data: source.body, created_at: clock.now, etag: storage.next_etag)
      blob.content_type = source_header(source, "Content-Type")
      blob.content_encoding = source_header(source, "Content-Encoding")
      blob.content_language = source_header(source, "Content-Language")
      blob.content_disposition = source_header(source, "Content-Disposition")
      blob.cache_control = source_header(source, "Cache-Control")
      blob.content_md5 = source_header(source, "Content-MD5")
      blob.append_block_count = source_header(source, "x-ms-blob-committed-block-count").to_i if blob.append_blob?

      metadata = metadata_from(request)
      blob.metadata = metadata.any? ? metadata : source_metadata(source)
      blob.tags = tags_from(request)
      blob.copy = {
        "id" => SecureRandom.uuid,
        "source" => copy_source_property(request.header("x-ms-copy-source")),
        "status" => "success",
        "progress" => "#{source.body.bytesize}/#{source.body.bytesize}",
        "completion-time" => clock.now.httpdate,
      }
      blob
    end

    # Azure keeps the URL of the source without its signature, with its port, and with the escapes in lowercase.
    def copy_source_property(url)
      uri = URI.parse(url)
      query = uri.query.to_s.split("&").reject { |pair| pair.start_with?("sig=") }.join("&")
      "#{uri.scheme}://#{uri.host}:#{uri.port}#{uri.path}#{"?#{query}" unless query.empty?}".gsub(/%\h\h/, &:downcase)
    end

    # Header of the source response, whatever the case of its name.
    def source_header(source, name)
      source.headers.find { |header, _| header.casecmp?(name) }&.last
    end

    def source_metadata(source)
      source.headers.each_with_object({}) do |(name, value), metadata|
        metadata[name[10..]] = value if name.downcase.start_with?("x-ms-meta-")
      end
    end

    # Reads x-ms-copy-source with a GET, the way Azure reads a copy source: it needs a SAS or a public container.
    # A source on this fake is read without going through the network.
    # When the read fails, the copy fails with CannotVerifyCopySource and the status of the read.
    def read_copy_source(request, range: nil)
      url = request.header("x-ms-copy-source")
      uri = URI.parse(url)
      headers = { "x-ms-version" => BlobService::API_VERSION }
      headers["x-ms-range"] = range if range

      source = if local?(uri)
        call(Request.new(method: "GET", target: uri.request_uri, header_pairs: headers.to_a + [ [ "Host", "#{uri.host}:#{uri.port}" ] ]))
      else
        fetch(uri, headers)
      end
      return source if source.status.between?(200, 299)

      error_code = source_header(source, "x-ms-error-code")
      error_message = source_error_message(source) || "The copy source could not be read."
      raise AzureError.new(
        "CannotVerifyCopySource",
        status: source.status,
        message: error_message,
        headers: { "x-ms-copy-source-status-code" => source.status.to_s, "x-ms-copy-source-error-code" => error_code }.compact,
        details: { "CopySourceStatusCode" => source.status.to_s, "CopySourceErrorCode" => error_code, "CopySourceErrorMessage" => error_message }.compact,
      )
    rescue URI::InvalidURIError
      raise AzureError.new("InvalidHeaderValue", details: { "HeaderName" => "x-ms-copy-source", "HeaderValue" => url })
    end

    # The first line of the message in the error body of the source.
    def source_error_message(source)
      message = REXML::Document.new(source.body).get_text("Error/Message")&.value
      message&.lines&.first&.chomp
    rescue REXML::ParseException
      nil
    end

    def local?(uri)
      host, port = @local_address.call
      uri.port == port && (LOOPBACK_HOSTS.include?(uri.host) || uri.host == host)
    end

    def fetch(uri, headers)
      response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: uri.scheme == "https") do |http|
        http.request(Net::HTTP::Get.new(uri, headers))
      end
      Response.new(response.code.to_i, response.each_capitalized.to_h, response.body.to_s)
    rescue SystemCallError, IOError, SocketError, Timeout::Error => error
      raise AzureError.new("CannotVerifyCopySource", message: "Could not read the copy source: #{error.message}")
    end
  end
end
