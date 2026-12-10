# frozen_string_literal: true

module FakeAzureBlob
  # One HTTP response, before the server writes it to the connection.
  class Response
    REASONS = {
      100 => "Continue",
      200 => "OK",
      201 => "Created",
      202 => "Accepted",
      206 => "Partial Content",
      304 => "Not Modified",
      400 => "Bad Request",
      401 => "Unauthorized",
      403 => "Forbidden",
      404 => "Not Found",
      405 => "Method Not Allowed",
      409 => "Conflict",
      411 => "Length Required",
      412 => "Precondition Failed",
      413 => "Request Entity Too Large",
      416 => "Range Not Satisfiable",
      429 => "Too Many Requests",
      500 => "Internal Server Error",
      501 => "Not Implemented",
      503 => "Service Unavailable",
    }

    attr_reader :status, :headers
    attr_accessor :body, :reason

    def initialize(status, headers = {}, body = "")
      @status = status
      @headers = headers
      @body = body.b
      @reason = REASONS.fetch(status, "Unknown")
    end

    # The size of the body. A HEAD response gives the size of the blob, so it sets Content-Length itself.
    def content_length
      headers.fetch("Content-Length", body.bytesize)
    end
  end
end
