# frozen_string_literal: true

require "socket"

module FakeAzureBlob
  # One client connection. Reads HTTP/1.1 requests and writes responses on the raw socket,
  # so a fault can cut the connection anywhere: before the response, or in the middle of the body.
  class Connection
    def initialize(socket)
      @socket = socket
      @socket.binmode
    end

    # The next request on the connection. Nil when the client closed it,
    # or when it stayed idle longer than idle_timeout seconds.
    def read_request(idle_timeout: nil)
      return if idle_timeout && !@socket.wait_readable(idle_timeout)

      request_line = @socket.gets("\r\n")
      return if request_line.nil?

      method, target, _version = request_line.chomp("\r\n").split(" ", 3)
      header_pairs = []
      while (line = @socket.gets("\r\n")) && line != "\r\n"
        name, value = line.chomp("\r\n").split(":", 2)
        header_pairs << [ name.strip, value.to_s.strip ]
      end
      headers = header_pairs.to_h { |name, value| [ name.downcase, value ] }

      @socket.write("HTTP/1.1 100 Continue\r\n\r\n") if headers["expect"].to_s.casecmp?("100-continue")
      Request.new(method:, target:, header_pairs:, body: read_body(headers))
    end

    # Writes the response. body: replaces the body without changing the length announced, for a truncated answer.
    def write(request, response, body: response.body)
      chunked = response.headers["Transfer-Encoding"] == "chunked"
      head = [ "HTTP/1.1 #{response.status} #{response.reason}" ]
      response.headers.each { |name, value| head << "#{name}: #{value}" unless name == "Content-Length" }
      # Azure sends no Content-Length with 204 No Content, nor with a chunked answer.
      head << "Content-Length: #{response.content_length}" unless chunked || response.status == 204
      @socket.write(head.map(&:b).join("\r\n".b) + "\r\n\r\n".b)
      return if request.head?

      if chunked
        write_chunked(response.body, body)
      elsif !body.empty?
        @socket.write(body)
      end
    end

    # Closes the connection with a TCP reset: the client gets ECONNRESET.
    def reset
      @socket.setsockopt(Socket::Option.linger(true, 0))
      close
    end

    # Closes the connection normally: the client reads the end of the stream.
    def close
      @socket.close unless @socket.closed?
    end

    def closed?
      @socket.closed?
    end

    private

    # The whole body in one chunk. A truncated body announces the whole chunk and never ends it.
    def write_chunked(full_body, body)
      return @socket.write("0\r\n\r\n") if full_body.empty?

      @socket.write("#{full_body.bytesize.to_s(16)}\r\n".b + body)
      @socket.write("\r\n0\r\n\r\n") if body.bytesize == full_body.bytesize
    end

    def read_body(headers)
      return read_chunked_body if headers["transfer-encoding"].to_s.downcase.include?("chunked")

      length = headers["content-length"].to_i
      body = length.zero? ? "".b : @socket.read(length).to_s
      raise EOFError, "the client sent #{body.bytesize} of #{length} bytes" if body.bytesize < length

      body
    end

    def read_chunked_body
      body = "".b
      loop do
        size = @socket.gets("\r\n").to_s.split(";").first.to_i(16)
        break if size.zero?

        body << @socket.read(size).to_s
        @socket.read(2)
      end
      # Skip the trailer headers.
      while (line = @socket.gets("\r\n")) && line != "\r\n"
      end
      body
    end
  end
end
