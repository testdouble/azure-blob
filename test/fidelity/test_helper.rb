# frozen_string_literal: true

# The fidelity tests send the same requests to Azure and to the fake Azure Blob service,
# and check that both give the same answer. Run them after changing the fake, with a storage account:
#
#   AZURE_ACCOUNT_NAME=... AZURE_ACCESS_KEY=... AZURE_PRIVATE_CONTAINER=... AZURE_PUBLIC_CONTAINER=... bin/rake test_fake_fidelity
#
# The public container must allow anonymous reads of blobs. The tests write blobs under fake-fidelity/ and delete them.
require_relative "../support/fake_azure_blob"

$LOAD_PATH.unshift File.expand_path("../../lib", __dir__)
require "azure_blob"

require "minitest/autorun"
require "net/http"
require "rexml/document"
require "securerandom"
require "time"

%w[AZURE_ACCOUNT_NAME AZURE_ACCESS_KEY AZURE_PRIVATE_CONTAINER AZURE_PUBLIC_CONTAINER].each do |name|
  abort "The fidelity tests need #{name}: they compare the fake with a real storage account." if ENV[name].to_s.empty?
end

module Fidelity
  PRIVATE_CONTAINER = ENV["AZURE_PRIVATE_CONTAINER"]
  PUBLIC_CONTAINER = ENV["AZURE_PUBLIC_CONTAINER"]

  # The fake uses the name of the real account, so both answers name the same account.
  FAKE = FakeAzureBlob.start(account_name: ENV["AZURE_ACCOUNT_NAME"], containers: { PRIVATE_CONTAINER => nil, PUBLIC_CONTAINER => "blob" })
  Minitest.after_run { FAKE.stop }

  # Azure, or the fake. Sends requests signed with the Shared Key, like the gem does, and keeps the names
  # of the blobs and containers it creates so the test can delete them.
  class Target
    attr_reader :name, :account_name, :host, :created_blobs, :created_containers

    def initialize(name, account_name:, access_key:, host:)
      @name = name
      @account_name = account_name
      @host = host
      @signer = AzureBlob::SharedKeySigner.new(account_name:, access_key:, host:)
      @created_blobs = []
      @created_containers = []
    end

    def azure?
      name == :azure
    end

    # Sends a request to a path under the endpoint ("container/blob"), and returns the Net::HTTPResponse.
    # auth: :shared_key signs it, :none sends it without credentials.
    def request(method, path, query: {}, headers: {}, body: nil, auth: :shared_key)
      uri = uri(path, query)
      headers = {
        "x-ms-version": AzureBlob::API_VERSION,
        "x-ms-date": Time.now.httpdate,
        "Content-Type": "",
        "Content-Length": body.to_s.bytesize.to_s,
      }.merge(headers.transform_keys(&:to_sym))
      headers.reject! { |_name, value| value.nil? }
      headers[:Authorization] = @signer.authorization_header(uri:, verb: method, headers:) if auth == :shared_key

      record_creation(method, path, query)
      send_request(method, uri, headers, body)
    end

    # The URL of a blob, signed for the permissions.
    def signed_url(path, permissions: "r", expiry: Time.now + 300, **options)
      uri = uri(path)
      uri.query = @signer.sas_token(uri, permissions:, expiry: expiry.utc.iso8601, **options)
      uri
    end

    def uri(path, query = {})
      uri = URI.parse("#{host}/#{path}")
      uri.query = URI.encode_www_form(query) if query.any?
      uri
    end

    # A request to a URL as is, e.g. a signed URL.
    def get(uri, headers: {})
      send_request("GET", uri, { "x-ms-version": AzureBlob::API_VERSION }.merge(headers), nil)
    end

    def send_request(method, uri, headers, body)
      request = Net::HTTPGenericRequest.new(method, !body.nil?, method != "HEAD", uri, headers.transform_keys(&:to_s))
      request.body = body if body
      request["Accept-Encoding"] = "identity"
      Net::HTTP.start(uri.hostname, uri.port, use_ssl: uri.scheme == "https") { |http| http.request(request) }
    end

    # Some writes the tests use over and over.

    def put_blob(path, data, headers: {})
      request("PUT", path, headers: { "x-ms-blob-type": "BlockBlob" }.merge(headers), body: data)
    end

    def put_append_blob(path, headers: {})
      request("PUT", path, headers: { "x-ms-blob-type": "AppendBlob" }.merge(headers))
    end

    def append_block(path, data, headers: {})
      request("PUT", path, query: { comp: "appendblock" }, headers:, body: data)
    end

    def put_block(path, block_id, data)
      request("PUT", path, query: { comp: "block", blockid: block_id }, body: data)
    end

    def put_block_list(path, block_ids, headers: {})
      blocks = block_ids.map { |block_id| "<Latest>#{block_id}</Latest>" }.join
      request("PUT", path, query: { comp: "blocklist" }, headers:, body: %(<?xml version="1.0" encoding="utf-8"?><BlockList>#{blocks}</BlockList>))
    end

    def get_blob(path, headers: {})
      request("GET", path, headers:)
    end

    def head_blob(path, headers: {})
      request("HEAD", path, headers:)
    end

    private

    def record_creation(method, path, query)
      return unless method == "PUT"

      container_name, blob_name = path.split("/", 2)
      if blob_name
        @created_blobs << path unless @created_blobs.include?(path)
      elsif query[:restype] == "container"
        @created_containers << container_name unless @created_containers.include?(container_name)
      end
    end
  end

  class TestCase < Minitest::Test
    def setup
      FAKE.reset
      @prefix = "fake-fidelity/#{SecureRandom.hex(4)}"
      @azure = Target.new(:azure, account_name: ENV["AZURE_ACCOUNT_NAME"], access_key: ENV["AZURE_ACCESS_KEY"], host: "https://#{ENV["AZURE_ACCOUNT_NAME"]}.blob.core.windows.net")
      @fake = Target.new(:fake, account_name: FAKE.account_name, access_key: FAKE.access_key, host: FAKE.url)
    end

    # Deletes what the test wrote in Azure.
    def teardown
      @azure.created_blobs.each { |path| @azure.request("DELETE", path) }
      @azure.created_containers.each { |container| @azure.request("DELETE", container, query: { restype: "container" }) }
    end

    # Runs the block on Azure, then on the fake, and compares what it returns: a response, a value, or an array of them.
    def assert_same_answers(&block)
      azure_answers = Array(block.call(@azure)).map { |answer| Answer.new(answer, @azure).to_s }
      fake_answers = Array(block.call(@fake)).map { |answer| Answer.new(answer, @fake).to_s }

      assert_equal azure_answers.join("\n\n"), fake_answers.join("\n\n")
    end

    # A blob path in the private container, the same on Azure and the fake.
    def blob(name, container: PRIVATE_CONTAINER)
      "#{container}/#{@prefix}/#{name}"
    end

    # A container name for the tests that create containers.
    def new_container_name
      @new_container_name ||= "fake-fidelity-#{SecureRandom.hex(4)}"
    end

    def block_id(index)
      Base64.strict_encode64(format("%06d", index))
    end
  end

  # A response written the same way for Azure and the fake: what changes from one request to the next
  # (dates, request ids, ETags, the account name) is replaced with a placeholder.
  class Answer
    # Headers that differ on every request, or that only the network in between adds.
    IGNORED_HEADERS = %w[date x-ms-request-id connection keep-alive transfer-encoding vary]

    def initialize(response, target)
      @response = response
      @target = target
    end

    def to_s
      return @response.inspect unless @response.is_a?(Net::HTTPResponse)

      # Only the status code: Azure sends the error message as the reason phrase, but a proxy in between can change it.
      lines = [ @response.code ]
      headers = @response.each_header.to_h
      (headers.keys - IGNORED_HEADERS).sort.each do |name|
        lines << "#{name}: #{normalize_header(name, headers[name])}"
      end
      body = @response.body.to_s.dup.force_encoding(Encoding::UTF_8)
      body = body.b.inspect unless body.valid_encoding?
      lines << "" << normalize_body(body, headers["content-type"]) unless body.empty?
      lines.join("\n")
    end

    private

    def normalize_header(name, value)
      case name
      when "etag" then value.match?(/\A"0x[0-9A-F]+"\z/) ? "ETAG" : value
      when "content-length" then xml?(@response["content-type"]) ? "LENGTH" : value
      else normalize(value)
      end
    end

    def normalize_body(body, content_type)
      return normalize(body) unless xml?(content_type) && body.start_with?("<?xml", "\uFEFF<?xml", "<")

      xml_lines(REXML::Document.new(body.delete_prefix("\uFEFF")).root).join("\n")
    rescue REXML::ParseException
      normalize(body)
    end

    def xml?(content_type)
      content_type.to_s.include?("xml")
    end

    # One element per line, so a difference shows on its own line.
    def xml_lines(element, depth = 0)
      indent = "  " * depth
      name = element_name(element)
      attributes = element.attributes.map { |attribute, value| %( #{attribute}="#{normalize(value)}") }.join
      children = element.elements.to_a
      if children.empty?
        [ "#{indent}<#{name}#{attributes}>#{normalize_text(name, element.text.to_s)}</#{name}>" ]
      else
        [ "#{indent}<#{name}#{attributes}>", *children.flat_map { |child| xml_lines(child, depth + 1) }, "#{indent}</#{name}>" ]
      end
    end

    # Metadata names in lowercase: the proxy between this machine and Azure can send header names in lowercase.
    def element_name(element)
      element.parent&.name == "Metadata" ? element.name.downcase : element.name
    end

    def normalize_text(element_name, text)
      case element_name
      when "Etag" then text.match?(/\A"?0x[0-9A-F]+"?\z/) ? "ETAG" : text
      when "NextMarker", "Marker" then text.empty? ? "" : "MARKER"
      else normalize(text).gsub("\n", "\\n")
      end
    end

    def normalize(text)
      text = text.to_s
      # Azure writes the port of the endpoint in copy sources.
      text = text.gsub("#{@target.host}:443/", "#{@target.host}/")
      # The fake has the account in its path, so the account appears twice in what it signs, like with Azurite.
      text = text.gsub("/#{@target.account_name}/#{@target.account_name}/", "/#{@target.account_name}/") unless @target.azure?
      text
        .gsub(@target.host, "ENDPOINT")
        .gsub(@target.account_name, "ACCOUNT")
        .gsub(/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/, "UUID")
        .gsub(/\d{4}-\d\d-\d\dT\d\d(:|%3a|%3A)\d\d(:|%3a|%3A)\d\d(\.\d+)?Z/, "TIME")
        .gsub(/[A-Z][a-z]{2}, \d\d [A-Z][a-z]{2} \d{4} \d\d:\d\d:\d\d GMT/, "DATE")
        .gsub(/sig=[^&\s']+/, "sig=SIG")
        .gsub(/SharedKey ACCOUNT:[^\s']+/, "SharedKey ACCOUNT:SIG")
    end
  end
end
