# frozen_string_literal: true

require "uri"

module FakeAzureBlob
  # One HTTP request, as the server read it from the connection.
  #
  # URLs are path style, like Azurite: /account/container/blob/name?query
  class Request
    attr_reader :method, :target, :path, :query_string, :header_pairs, :body
    attr_accessor :operation

    # header_pairs keeps the names as the client sent them, in order. Metadata names keep their case this way.
    def initialize(method:, target:, header_pairs: [], body: "")
      @method = method
      @target = target
      @header_pairs = header_pairs
      @body = body
      @path, @query_string = target.split("?", 2)
      @headers = header_pairs.each_with_object({}) do |(name, value), headers|
        name = name.downcase
        headers[name] = headers.key?(name) ? "#{headers[name]},#{value}" : value
      end
    end

    # Header value by name, whatever the case of the name.
    def header(name)
      @headers[name.downcase]
    end

    def headers
      @headers
    end

    # The last value of a query parameter, decoded. Parameter names are not case sensitive.
    def query(name)
      query_values.fetch(name.downcase, []).last
    end

    # Every query parameter with all its values: { "comp" => [ "list" ] }
    def query_values
      @query_values ||= query_string.to_s.split("&").each_with_object({}) do |pair, values|
        name, value = pair.split("=", 2)
        (values[decode_query(name).downcase] ||= []) << decode_query(value.to_s)
      end
    end

    def account_name
      decode_path(segments[0])
    end

    def container_name
      decode_path(segments[1])
    end

    # Azure cleans blob names like paths: \ becomes /, the "." and ".." segments are resolved,
    # and the dots at the end of a segment are dropped. "photos\./a." is the blob "photos/a".
    def blob_name
      name = decode_path(segments[2])
      return if name.nil?

      name.tr("\\", "/").split("/", -1).each_with_object([]) do |segment, cleaned|
        case segment
        when "." then next
        when ".." then cleaned.pop
        else cleaned << segment.sub(/\.+\z/, "")
        end
      end.join("/")
    end

    def head?
      method == "HEAD"
    end

    def keep_alive?
      !header("connection").to_s.casecmp?("close")
    end

    private

    # "/account/container/a/b.txt" => [ "account", "container", "a/b.txt" ]
    def segments
      @segments ||= path.split("/", 4).drop(1)
    end

    def decode_path(segment)
      return if segment.nil? || segment.empty?

      URI.decode_uri_component(segment)
    rescue ArgumentError
      raise AzureError.new("InvalidUri", status: 400, message: "The requested URI does not represent any resource on the server.")
    end

    def decode_query(value)
      URI.decode_www_form_component(value)
    rescue ArgumentError
      raise AzureError.new("InvalidQueryParameterValue")
    end
  end
end
